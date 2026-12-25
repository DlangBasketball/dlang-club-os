-- ============================================================================
-- Audit 2026-12-20 wave 2 (migration 20250420108200):
--   OPS-21  apply_stripe_payment idempotent per PaymentIntent AND per charge;
--           unique positive row per charge; refunds unaffected; service only;
--           cross-tenant account mismatch refused.
--   OPS-27  media / photo consent can never be required (trigger); other
--           forms unaffected; seed media form is optional; cross-tenant
--           admin cannot touch another club's form.
--
-- Fixture identities (seed): org A …0001 (admin …f1, finance …f2, parent …f4),
-- invoice …091 INV-2026-0211 (org A, CHF 1490). Org B = Riverside
-- 10000000-…0002; its admin is created here. Synthetic data only.
-- Every assertion prints PASS/FAIL.
-- ============================================================================
\set ON_ERROR_STOP on
set client_min_messages = notice;

create schema w2;
grant usage on schema w2 to authenticated, anon;

create function w2.ok(p_cond boolean, p_msg text) returns void language plpgsql as $$
begin
  raise notice '%', case when coalesce(p_cond, false) then 'PASS — ' else 'FAIL — ' end || p_msg;
end $$;

create function w2.as_user(p uuid) returns void language plpgsql as $$
begin
  perform set_config('request.jwt.claim.sub', coalesce(p::text, ''), true);
  if p is null then execute 'set local role anon'; else execute 'set local role authenticated'; end if;
end $$;

create function w2.as_super() returns void language plpgsql as $$
begin
  execute 'reset role';
  perform set_config('request.jwt.claim.sub', '', true);
end $$;
grant execute on all functions in schema w2 to authenticated, anon;

insert into auth.users (id, email) values ('b0000000-0000-0000-0000-0000000000d9', 'admin-w2@riverside.test')
on conflict do nothing;
update public.profiles set org_id = '10000000-0000-0000-0000-000000000002'
 where id = 'b0000000-0000-0000-0000-0000000000d9';
insert into public.staff_roles (org_id, profile_id, role) values
  ('10000000-0000-0000-0000-000000000002', 'b0000000-0000-0000-0000-0000000000d9', 'admin'),
  ('10000000-0000-0000-0000-000000000002', 'b0000000-0000-0000-0000-0000000000d9', 'finance')
on conflict do nothing;

-- ---------------------------------------------------------------------------
-- OPS-21
-- ---------------------------------------------------------------------------
do $$
declare
  c_inv   constant uuid := '00000000-0000-0000-0000-000000000091';
  v1 jsonb; v2 jsonb; v3 jsonb; n int; ok boolean; v_pay uuid;
begin
  perform w2.ok(exists (select 1 from pg_indexes where schemaname = 'public' and indexname = 'payments_stripe_charge_uidx'),
                'unique index on payments(stripe_charge_id) for positive rows exists');

  -- Replay: checkout.session.completed and payment_intent.succeeded for the same PI and charge.
  v1 := public.apply_stripe_payment(c_inv, 1490, 'pi_w2_same', 'ch_w2_same', 'twint', 'CHF');
  v2 := public.apply_stripe_payment(c_inv, 1490, 'pi_w2_same', 'ch_w2_same', 'twint', 'CHF');
  select count(*) into n from public.payments where stripe_payment_intent_id = 'pi_w2_same';
  perform w2.ok((v1->>'duplicate')::boolean = false and (v2->>'duplicate')::boolean and n = 1,
                'both webhook events for one PaymentIntent record ONE payment row');
  perform w2.ok((select count(*) from public.audit_logs where action = 'STRIPE_PAYMENT' and new_data->>'payment_intent' = 'pi_w2_same') = 1,
                'one STRIPE_PAYMENT audit row, not two');

  -- Same charge reported under another PI id (e.g. a re-created intent): still one row.
  v3 := public.apply_stripe_payment(c_inv, 1490, 'pi_w2_other', 'ch_w2_same', 'twint', 'CHF');
  select count(*) into n from public.payments where stripe_charge_id = 'ch_w2_same' and amount_chf > 0;
  perform w2.ok((v3->>'duplicate')::boolean and n = 1, 'a charge already recorded is a duplicate even under another PI id');

  -- The index itself refuses a second positive row for the charge (race safety net).
  ok := false;
  begin
    insert into public.payments (org_id, invoice_id, amount_chf, currency, method, status, stripe_charge_id)
    values ('00000000-0000-0000-0000-000000000001', c_inv, 1, 'CHF', 'card', 'succeeded', 'ch_w2_same');
  exception when unique_violation then ok := true;
  end;
  perform w2.ok(ok, 'a second positive payment row for the same charge is refused by the index');

  -- Refund (negative row on the same charge) is not blocked.
  select id into v_pay from public.payments where stripe_payment_intent_id = 'pi_w2_same' and amount_chf > 0;
  perform public.apply_stripe_refund('pi_w2_same', 're_w2_1', 500, 'CHF');
  perform w2.ok((select count(*) from public.payments where stripe_charge_id = 'ch_w2_same' or stripe_refund_id = 're_w2_1') >= 2
                and exists (select 1 from public.payments where stripe_refund_id = 're_w2_1' and amount_chf < 0),
                'a refund on the same charge is still recorded (negative row)');

  -- Two genuinely different payments stay two rows.
  perform public.apply_stripe_payment(c_inv, 10, 'pi_w2_second', 'ch_w2_second', 'card', 'CHF');
  perform w2.ok((select count(*) from public.payments where invoice_id = c_inv and amount_chf > 0 and stripe_payment_intent_id like 'pi_w2_%') = 2,
                'a different PaymentIntent with a different charge is a second payment');

  -- Cross-tenant: a connected account that is not the invoice club's is refused.
  ok := false;
  begin
    perform public.apply_stripe_payment(c_inv, 5, 'pi_w2_foreign', 'ch_w2_foreign', 'card', 'CHF', 'acct_w2_other_club');
  exception when others then ok := sqlerrm like '%ACCOUNT_MISMATCH%';
  end;
  perform w2.ok(ok and not exists (select 1 from public.payments where stripe_payment_intent_id = 'pi_w2_foreign'),
                'cross-tenant: another club''s connected account cannot pay this invoice');
end $$;

-- Only the service role may call it.
do $$
declare ok boolean;
begin
  perform w2.as_user('00000000-0000-0000-0000-0000000000f2');  -- finance of org A
  ok := false;
  begin
    perform public.apply_stripe_payment('00000000-0000-0000-0000-000000000091', 1, 'pi_w2_client', 'ch_w2_client');
  exception when insufficient_privilege then ok := true;
            when others then ok := sqlerrm like '%FORBIDDEN%';
  end;
  perform w2.as_super();
  perform w2.ok(ok and not exists (select 1 from public.payments where stripe_payment_intent_id = 'pi_w2_client'),
                'a signed-in user (even finance) cannot record a Stripe payment');
end $$;

do $$
declare n int;
begin
  perform w2.as_user('b0000000-0000-0000-0000-0000000000d9');  -- org B finance/admin
  select count(*) into n from public.payments where stripe_payment_intent_id like 'pi_w2_%';
  perform w2.as_super();
  perform w2.ok(n = 0, 'cross-tenant: another club''s finance user sees none of these payments');
end $$;

-- ---------------------------------------------------------------------------
-- OPS-27
-- ---------------------------------------------------------------------------
do $$
declare ok boolean; v_id uuid;
begin
  perform w2.ok(not exists (select 1 from public.consent_forms where key = 'media' and is_required),
                'seeded media consent is optional');

  ok := false;
  begin
    update public.consent_forms set is_required = true
     where org_id = '00000000-0000-0000-0000-000000000001' and key = 'media';
  exception when others then ok := sqlerrm like '%MEDIA_CONSENT_OPTIONAL%';
  end;
  perform w2.ok(ok, 'media consent cannot be switched to required');

  insert into public.consent_forms (org_id, key, title, body, version, is_required, is_active)
  values ('00000000-0000-0000-0000-000000000001', 'Photo_Consent', 'Synthetic photo', 'Synthetic wording body', 7, true, true)
  returning id into v_id;
  perform w2.ok((select not is_required from public.consent_forms where id = v_id),
                'a new photo-consent version sent as required is stored as optional (case-insensitive key)');

  insert into public.consent_forms (org_id, key, title, body, version)
  values ('00000000-0000-0000-0000-000000000001', 'media', 'Synthetic media v9', 'Synthetic wording body', 9)
  returning id into v_id;
  perform w2.ok((select not is_required from public.consent_forms where id = v_id),
                'a media form inserted with the column default (required) is stored as optional');

  insert into public.consent_forms (org_id, key, title, body, version, is_required, is_active)
  values ('00000000-0000-0000-0000-000000000001', 'w2_terms', 'Synthetic terms', 'Synthetic wording body', 1, true, true)
  returning id into v_id;
  perform w2.ok(v_id is not null, 'other consent forms can still be required');

  -- Renaming a required form to a media key is refused too.
  ok := false;
  begin
    update public.consent_forms set key = 'media_release' where id = v_id;
  exception when others then ok := sqlerrm like '%MEDIA_CONSENT_OPTIONAL%';
  end;
  perform w2.ok(ok, 'a required form cannot be re-keyed as media consent');
end $$;

-- Cross-tenant: org B's admin cannot change org A's consent forms.
do $$
declare n int;
begin
  perform w2.as_user('b0000000-0000-0000-0000-0000000000d9');
  update public.consent_forms set is_active = false where org_id = '00000000-0000-0000-0000-000000000001' and key = 'w2_terms';
  get diagnostics n = row_count;
  perform w2.as_super();
  perform w2.ok(n = 0 and (select is_active from public.consent_forms where key = 'w2_terms'),
                'cross-tenant: another club''s admin cannot change this club''s consent forms');
end $$;

drop schema w2 cascade;
