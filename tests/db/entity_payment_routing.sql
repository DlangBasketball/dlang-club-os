-- ============================================================================
-- Entity payment routing + finance per entity (migration 20250420108500).
--
-- Org A (…0001): the seeded default entity plays the association (bank /
-- QR-bill only); a second entity plays the Sàrl (card / TWINT). Org B =
-- Riverside (10000000-…0002). Fixture users of org A: admin …f1, finance …f2,
-- coach …f3, guardian …f4, family …061, athlete …071. Synthetic data only.
-- Every assertion prints PASS/FAIL.
-- ============================================================================
\set ON_ERROR_STOP on
set client_min_messages = notice;

create schema epr;
grant usage on schema epr to authenticated, anon;

create function epr.ok(p_cond boolean, p_msg text) returns void language plpgsql as $$
begin
  raise notice '%', case when coalesce(p_cond, false) then 'PASS — ' else 'FAIL — ' end || p_msg;
end $$;

create function epr.run_as(p uuid, p_sql text) returns text language plpgsql as $$
declare v_msg text; v_res text;
begin
  begin
    perform set_config('request.jwt.claim.sub', coalesce(p::text, ''), true);
    if p is null then execute 'set local role anon'; else execute 'set local role authenticated'; end if;
    execute p_sql into v_res;
    execute 'reset role';
    perform set_config('request.jwt.claim.sub', '', true);
    return 'OK:' || coalesce(v_res, '<null>');
  exception when others then
    get stacked diagnostics v_msg = message_text;
    execute 'reset role';
    perform set_config('request.jwt.claim.sub', '', true);
    return 'ERR:' || coalesce(v_msg, 'error');
  end;
end $$;
grant execute on all functions in schema epr to authenticated, anon;

-- Finance user of org B.
insert into auth.users (id, email) values ('b0000000-0000-0000-0000-0000000000e9', 'finance-epr@riverside.test')
on conflict do nothing;
update public.profiles set org_id = '10000000-0000-0000-0000-000000000002'
 where id = 'b0000000-0000-0000-0000-0000000000e9';
insert into public.staff_roles (org_id, profile_id, role) values
  ('10000000-0000-0000-0000-000000000002', 'b0000000-0000-0000-0000-0000000000e9', 'finance')
on conflict do nothing;

do $$
declare
  c_org_a  constant uuid := '00000000-0000-0000-0000-000000000001';
  c_org_b  constant uuid := '10000000-0000-0000-0000-000000000002';
  c_admin  constant uuid := '00000000-0000-0000-0000-0000000000f1';
  c_fin    constant uuid := '00000000-0000-0000-0000-0000000000f2';
  c_coach  constant uuid := '00000000-0000-0000-0000-0000000000f3';
  c_parent constant uuid := '00000000-0000-0000-0000-0000000000f4';
  c_fin_b  constant uuid := 'b0000000-0000-0000-0000-0000000000e9';
  c_fam    constant uuid := '00000000-0000-0000-0000-000000000061';
  c_ath    constant uuid := '00000000-0000-0000-0000-000000000071';
  v_assoc uuid; v_sarl uuid; v_inv_club uuid; v_inv_camp uuid; v_inv_b uuid; v text; ok boolean; n int;
  v_ent_b uuid;
begin
  select id into v_assoc from public.billing_entities where org_id = c_org_a and is_default;
  -- Leave only the default entity online before the scenario starts.
  update public.billing_entities set accepts_online_payments = false where org_id = c_org_a and id <> v_assoc;
  update public.billing_entities set accepts_online_payments = true where id = v_assoc;

  -- 1. A second entity never silently becomes a second online collector.
  insert into public.billing_entities (org_id, name, legal_name, street, building_number, postal_code, city, country, iban)
  values (c_org_a, 'EPR Academy', 'EPR Academy Sàrl', 'Rue Synthétique', '2', '1000', 'Lausanne', 'CH', 'CH9300762011623852957')
  returning id into v_sarl;
  perform epr.ok((select not accepts_online_payments from public.billing_entities where id = v_sarl),
                 'a new entity starts as bank / QR-bill only while another entity takes card payments');
  ok := false;
  begin
    update public.billing_entities set accepts_online_payments = true where id = v_sarl;
  exception when others then ok := sqlerrm like 'ONLINE_ENTITY_EXISTS%';
  end;
  perform epr.ok(ok, 'switching a second entity online is refused (ONLINE_ENTITY_EXISTS)');

  -- Association: bank only; Sàrl: online. Camps routed to the Sàrl.
  update public.billing_entities set accepts_online_payments = false where id = v_assoc;
  update public.billing_entities set accepts_online_payments = true where id = v_sarl;
  perform epr.ok((select accepts_online_payments from public.billing_entities where id = v_sarl), 'the Sàrl takes card / TWINT after the association is switched off');
  insert into public.billing_entity_routes (org_id, activity, billing_entity_id) values (c_org_a, 'camp', v_sarl)
  on conflict (org_id, activity) do update set billing_entity_id = excluded.billing_entity_id;

  -- Admin uses the production RPC; it hits the same guard.
  v := epr.run_as(c_admin, format($q$select public.billing_entity_set_online_payments(%L, true)::text$q$, v_assoc));
  perform epr.ok(v like 'ERR:%ONLINE_ENTITY_EXISTS%', 'admin RPC cannot put a second entity online (' || left(v, 50) || ')');
  v := epr.run_as(c_fin_b, format($q$select public.billing_entity_set_online_payments(%L, false)::text$q$, v_sarl));
  perform epr.ok(v like 'ERR:%', 'cross-tenant: another club cannot change the online flag (' || left(v, 40) || ')');

  -- 2. Connected account of org A; invoices of both entities.
  update public.organizations set payment_settings = jsonb_set(coalesce(payment_settings, '{}'::jsonb), '{stripe}',
         jsonb_build_object('account_id', 'acct_test_sarl', 'charges_enabled', true)) where id = c_org_a;
  insert into public.invoices (org_id, number, family_id, athlete_id, description, total_chf, status, due_date, activity)
  values (c_org_a, 'EPR-CL-1', c_fam, c_ath, 'Synthetic membership', 500, 'sent', current_date + 30, 'club_membership')
  returning id into v_inv_club;
  insert into public.invoices (org_id, number, family_id, athlete_id, description, total_chf, status, due_date, activity)
  values (c_org_a, 'EPR-CA-1', c_fam, c_ath, 'Synthetic camp', 300, 'sent', current_date + 30, 'camp')
  returning id into v_inv_camp;
  perform epr.ok((select billing_entity_id = v_assoc from public.invoices where id = v_inv_club), 'membership invoice is issued by the association');
  perform epr.ok((select billing_entity_id = v_sarl from public.invoices where id = v_inv_camp), 'camp invoice is issued by the Sàrl');
  perform epr.ok((select (billing_entity_snapshot->>'accepts_online_payments')::boolean from public.invoices where id = v_inv_camp),
                 'the snapshot records that the Sàrl took card payments at issue');

  perform epr.ok(public.invoice_online_account(v_inv_camp, c_org_a) = 'acct_test_sarl', 'Sàrl invoice is routed to the connected account');
  perform epr.ok(public.invoice_online_account(v_inv_club, c_org_a) is null, 'association invoice has no online account (QR-bill only)');
  perform epr.ok(public.invoice_online_account(v_inv_camp, c_org_b) is null, 'cross-tenant: the invoice does not resolve under another org');

  -- 3. Checkout session rows: only on the routed account.
  ok := false;
  begin
    insert into public.invoice_checkout_sessions (org_id, invoice_id, stripe_session_id, stripe_account_id, amount_minor, currency, url, expires_at)
    values (c_org_a, v_inv_club, 'cs_test_epr_club', 'acct_test_sarl', 50000, 'CHF', 'https://checkout.example.test/c', now() + interval '1 hour');
  exception when others then ok := sqlerrm like 'ENTITY_OFFLINE_ONLY%';
  end;
  perform epr.ok(ok, 'server refuses a checkout session for an association invoice (ENTITY_OFFLINE_ONLY)');
  ok := false;
  begin
    insert into public.invoice_checkout_sessions (org_id, invoice_id, stripe_session_id, stripe_account_id, amount_minor, currency, url, expires_at)
    values (c_org_a, v_inv_camp, 'cs_test_epr_plat', null, 30000, 'CHF', 'https://checkout.example.test/p', now() + interval '1 hour');
  exception when others then ok := sqlerrm like 'ENTITY_OFFLINE_ONLY%';
  end;
  perform epr.ok(ok, 'a session without the club account (platform fallback) is refused');
  insert into public.invoice_checkout_sessions (org_id, invoice_id, stripe_session_id, stripe_account_id, amount_minor, currency, url, expires_at)
  values (c_org_a, v_inv_camp, 'cs_test_epr_camp', 'acct_test_sarl', 30000, 'CHF', 'https://checkout.example.test/s', now() + interval '1 hour');
  perform epr.ok(true, 'a checkout session for the Sàrl invoice on the Sàrl account is stored');

  -- Clients still cannot call the resolver.
  v := epr.run_as(c_admin, format($q$select public.invoice_online_account(%L, %L)$q$, v_inv_camp, c_org_a));
  perform epr.ok(v like 'ERR:%permission denied%', 'invoice_online_account is not callable by signed-in users (' || left(v, 40) || ')');
  v := epr.run_as(null, format($q$select public.invoice_online_account(%L, %L)$q$, v_inv_camp, c_org_a));
  perform epr.ok(v like 'ERR:%', 'invoice_online_account is not callable by anon');

  -- 4. Ambiguous owner: if both entities were online, nobody is charged online.
  alter table public.billing_entities disable trigger trg_billing_entities_online_guard;
  update public.billing_entities set accepts_online_payments = true where id = v_assoc;
  alter table public.billing_entities enable trigger trg_billing_entities_online_guard;
  perform epr.ok(public.invoice_online_account(v_inv_camp, c_org_a) is null, 'two online entities on one account: card is refused for all');
  update public.billing_entities set accepts_online_payments = false where id = v_assoc;

  -- Snapshot said offline at issue -> stays offline even if the flag flips later.
  update public.billing_entities set accepts_online_payments = false where id = v_sarl;
  insert into public.invoices (org_id, number, family_id, athlete_id, description, total_chf, status, due_date, activity)
  values (c_org_a, 'EPR-CA-2', c_fam, c_ath, 'Synthetic camp 2', 100, 'sent', current_date + 30, 'camp')
  returning id into v;
  update public.billing_entities set accepts_online_payments = true where id = v_sarl;
  perform epr.ok(public.invoice_online_account(v::uuid, c_org_a) is null, 'an invoice issued while its entity was bank-only stays bank-only');

  -- No connected account -> nothing is online.
  update public.organizations set payment_settings = payment_settings - 'stripe' where id = c_org_a;
  perform epr.ok(public.invoice_online_account(v_inv_camp, c_org_a) is null, 'no connected account: no online payment');
  update public.organizations set payment_settings = jsonb_set(coalesce(payment_settings, '{}'::jsonb), '{stripe}',
         jsonb_build_object('account_id', 'acct_test_sarl', 'charges_enabled', true)) where id = c_org_a;

  -- 5. A Stripe payment on the association invoice is booked AND flagged.
  insert into public.payments (org_id, invoice_id, amount_chf, currency, method, status, paid_at, stripe_payment_intent_id, stripe_account_id)
  values (c_org_a, v_inv_club, 100, 'CHF', 'card', 'succeeded', now(), 'pi_test_epr_club', 'acct_test_sarl');
  perform epr.ok((select count(*) = 1 from public.payments where stripe_payment_intent_id = 'pi_test_epr_club'), 'the money is booked (never refused)');
  perform epr.ok((select count(*) = 1 from public.data_review_flags where entity_id = v_inv_club and reason_code = 'PAYMENT_ENTITY_MISMATCH'),
                 'a PAYMENT_ENTITY_MISMATCH review flag is raised');
  insert into public.payments (org_id, invoice_id, amount_chf, currency, method, status, paid_at, stripe_payment_intent_id, stripe_account_id)
  values (c_org_a, v_inv_camp, 300, 'CHF', 'twint', 'succeeded', now(), 'pi_test_epr_camp', 'acct_test_sarl');
  perform epr.ok((select count(*) = 0 from public.data_review_flags where entity_id = v_inv_camp and reason_code = 'PAYMENT_ENTITY_MISMATCH'),
                 'a Sàrl payment on the Sàrl account raises no flag');
  insert into public.payments (org_id, invoice_id, amount_chf, currency, method, status, paid_at)
  values (c_org_a, v_inv_club, 50, 'CHF', 'qr_bill', 'succeeded', now());

  -- 6. Finance report per entity.
  v := epr.run_as(c_fin, format($q$select entity_name || '|' || currency || '|' || invoice_count || '|' || invoiced || '|' || collected || '|' || open
                             from public.finance_entity_report(current_date - 1, current_date + 1) where billing_entity_id = %L and currency = 'CHF'$q$, v_sarl));
  perform epr.ok(v = 'OK:EPR Academy|CHF|2|400.00|300.00|100.00', 'Sàrl: 2 invoices, 400 invoiced, 300 collected, 100 open (' || v || ')');
  v := epr.run_as(c_fin, format($q$select (collected >= 150 and invoiced >= 500)::text from public.finance_entity_report(current_date - 1, current_date + 1)
                             where billing_entity_id = %L and currency = 'CHF'$q$, v_assoc));
  perform epr.ok(v = 'OK:true', 'association: collected includes the flagged card payment and the QR-bill payment (' || v || ')');
  v := epr.run_as(c_admin, $q$select count(*)::text from public.finance_entity_report(current_date - 1, current_date + 1)$q$);
  perform epr.ok(v like 'OK:%' and v <> 'OK:0', 'admin can run the report');
  v := epr.run_as(c_coach, $q$select count(*)::text from public.finance_entity_report(current_date - 1, current_date + 1)$q$);
  perform epr.ok(v like 'ERR:%NOT_AUTHORIZED%', 'coach cannot run the finance report');
  v := epr.run_as(c_parent, $q$select count(*)::text from public.finance_entity_report(current_date - 1, current_date + 1)$q$);
  perform epr.ok(v like 'ERR:%NOT_AUTHORIZED%', 'guardian cannot run the finance report');
  v := epr.run_as(null, $q$select count(*)::text from public.finance_entity_report(current_date - 1, current_date + 1)$q$);
  perform epr.ok(v like 'ERR:%', 'anon cannot run the finance report');
  v := epr.run_as(c_fin_b, format($q$select count(*)::text from public.finance_entity_report(current_date - 1, current_date + 1)
                                 where billing_entity_id in (%L, %L)$q$, v_assoc, v_sarl));
  perform epr.ok(v = 'OK:0', 'cross-tenant: another club''s finance sees none of these entities (' || v || ')');
  v := epr.run_as(c_fin, $q$select count(*)::text from public.finance_entity_report(current_date, current_date - 5)$q$);
  perform epr.ok(v like 'ERR:%INVALID_RANGE%', 'an inverted period is refused');

  -- 7. Single-entity org: the org account is used without extra set-up.
  update public.organizations set payment_settings = jsonb_set(coalesce(payment_settings, '{}'::jsonb), '{stripe}',
         jsonb_build_object('account_id', 'acct_test_river', 'charges_enabled', true)) where id = c_org_b;
  insert into public.families (org_id, name) values (c_org_b, 'EPR Synthetic B') returning id into v_ent_b;
  insert into public.invoices (org_id, number, family_id, description, total_chf, status, due_date)
  values (c_org_b, 'EPR-B-1', v_ent_b, 'Synthetic B', 10, 'sent', current_date + 5)
  returning id into v_inv_b;
  select count(*) into n from public.billing_entities where org_id = c_org_b;
  perform epr.ok(n = 1 and public.invoice_online_account(v_inv_b, c_org_b) = 'acct_test_river',
                 'single-entity club: invoices use the club''s own connected account');
end $$;
