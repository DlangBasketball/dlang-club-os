-- ============================================================================
-- Payment routing hardening (migration 20250420108900, security review of 108500).
--
-- Org A (…0001): the seeded default entity plays the association (bank /
-- QR-bill only), a second entity plays the Sàrl (card / TWINT). Org B =
-- Riverside (10000000-…0002). Fixture users of org A: finance …f2, family …061,
-- athlete …071. Synthetic data only. Every assertion prints PASS/FAIL.
-- ============================================================================
\set ON_ERROR_STOP on
set client_min_messages = notice;

create schema prh;
grant usage on schema prh to authenticated, anon;

create function prh.ok(p_cond boolean, p_msg text) returns void language plpgsql as $$
begin
  raise notice '%', case when coalesce(p_cond, false) then 'PASS — ' else 'FAIL — ' end || p_msg;
end $$;

create function prh.run_as(p uuid, p_sql text) returns text language plpgsql as $$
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
grant execute on all functions in schema prh to authenticated, anon;

do $$
declare
  c_org_a  constant uuid := '00000000-0000-0000-0000-000000000001';
  c_org_b  constant uuid := '10000000-0000-0000-0000-000000000002';
  c_fin    constant uuid := '00000000-0000-0000-0000-0000000000f2';
  c_fam    constant uuid := '00000000-0000-0000-0000-000000000061';
  c_ath    constant uuid := '00000000-0000-0000-0000-000000000071';
  d        constant date := current_date;
  v_assoc uuid; v_sarl uuid; v_ent_b uuid; v_fam_b uuid;
  v_inv_club uuid; v_inv_camp uuid; v_inv_b uuid; v_inv uuid;
  v_plan_club uuid; v_plan_camp uuid; v_i_club uuid; v_i_club2 uuid; v_i_camp uuid; v_m uuid;
  w jsonb; j jsonb; v text; n int; ok boolean; v_key bigint;
begin
  -- Set-up: association bank-only, Sàrl online, one connected account.
  select id into v_assoc from public.billing_entities where org_id = c_org_a and is_default;
  update public.billing_entities set accepts_online_payments = false where org_id = c_org_a;
  insert into public.billing_entities (org_id, name, legal_name, street, building_number, postal_code, city, country, iban)
  values (c_org_a, 'PRH Academy', 'PRH Academy Sàrl', 'Rue Synthétique', '3', '1000', 'Lausanne', 'CH', 'CH9300762011623852957')
  returning id into v_sarl;
  update public.billing_entities set accepts_online_payments = true where id = v_sarl;
  insert into public.billing_entity_routes (org_id, activity, billing_entity_id) values (c_org_a, 'camp', v_sarl)
  on conflict (org_id, activity) do update set billing_entity_id = excluded.billing_entity_id;
  update public.organizations set payment_settings = jsonb_set(coalesce(payment_settings, '{}'::jsonb), '{stripe}',
         jsonb_build_object('account_id', 'acct_test_sarl', 'charges_enabled', true)) where id = c_org_a;

  insert into public.invoices (org_id, number, family_id, athlete_id, description, total_chf, status, due_date, activity)
  values (c_org_a, 'PRH-CL-1', c_fam, c_ath, 'Synthetic membership', 400, 'sent', d + 30, 'club_membership')
  returning id into v_inv_club;
  insert into public.invoices (org_id, number, family_id, athlete_id, description, total_chf, status, due_date, activity)
  values (c_org_a, 'PRH-CA-1', c_fam, c_ath, 'Synthetic camp', 200, 'sent', d + 30, 'camp')
  returning id into v_inv_camp;
  perform prh.ok(public.invoice_online_account(v_inv_club, c_org_a) is null
                 and public.invoice_online_account(v_inv_camp, c_org_a) = 'acct_test_sarl',
                 'set-up: association invoice bank-only, Sàrl invoice on the connected account');

  -- ==========================================================================
  -- S1. Autopay never charges a bank-only invoice.
  -- ==========================================================================
  insert into public.payment_plan_settings (org_id, enabled) values (c_org_a, true) on conflict (org_id) do nothing;
  update public.payment_plan_settings set enabled = true, autopay_enabled = true where org_id = c_org_a;
  update public.autopay_mandates set status = 'revoked' where family_id = c_fam and status = 'active';
  insert into public.autopay_mandates (org_id, family_id, status, enabled, stripe_account_id, stripe_customer_id,
                                       stripe_payment_method_id, consent_version, consent_text)
  values (c_org_a, c_fam, 'active', true, 'acct_test_sarl', 'cus_prh1', 'pm_prh1', '1', 'Synthetic consent text for autopay tests.')
  returning id into v_m;

  insert into public.payment_plans (org_id, family_id, invoice_id, kind, currency, amount_total, installment_count, start_date, autopay)
  values (c_org_a, c_fam, v_inv_club, 'installments', 'CHF', 400, 2, d, true) returning id into v_plan_club;
  insert into public.payment_plan_installments (org_id, plan_id, seq, due_date, amount, currency, invoice_id, status)
  values (c_org_a, v_plan_club, 1, d, 200, 'CHF', v_inv_club, 'invoiced') returning id into v_i_club;
  insert into public.payment_plan_installments (org_id, plan_id, seq, due_date, amount, currency, invoice_id, status)
  values (c_org_a, v_plan_club, 2, d + 1, 200, 'CHF', v_inv_club, 'invoiced') returning id into v_i_club2;
  insert into public.payment_plans (org_id, family_id, invoice_id, kind, currency, amount_total, installment_count, start_date, autopay)
  values (c_org_a, c_fam, v_inv_camp, 'installments', 'CHF', 200, 1, d, true) returning id into v_plan_camp;
  insert into public.payment_plan_installments (org_id, plan_id, seq, due_date, amount, currency, invoice_id, status)
  values (c_org_a, v_plan_camp, 1, d, 200, 'CHF', v_inv_camp, 'invoiced') returning id into v_i_camp;

  w := public.plans_cron_work(c_org_a, d);
  perform prh.ok(not exists (select 1 from jsonb_array_elements(w->'charges') x where (x->>'installment_id')::uuid in (v_i_club, v_i_club2)),
                 'cron work list: no autopay charge for an association (bank-only) instalment');
  perform prh.ok(exists (select 1 from jsonb_array_elements(w->'charges') x where (x->>'installment_id')::uuid = v_i_camp),
                 'cron work list: the Sàrl instalment is still charged by autopay');
  perform prh.ok(exists (select 1 from jsonb_array_elements(w->'remind_before') x where (x->>'installment_id')::uuid = v_i_club2),
                 'bank-only instalment with a saved card gets the QR-bill reminder before the due date');
  perform prh.ok(not exists (select 1 from jsonb_array_elements(w->'charges') x where x ? 'online'),
                 'work rows keep their previous shape (no extra key)');

  j := public.autopay_begin_charge(v_i_club, d);
  perform prh.ok(j is null, 'autopay_begin_charge refuses a bank-only instalment');
  perform prh.ok(not exists (select 1 from public.autopay_charges where installment_id = v_i_club)
                 and (select autopay_status is null and autopay_attempts = 0 from public.payment_plan_installments where id = v_i_club),
                 'nothing is claimed for it (no charge row, no attempt, no status)');
  j := public.autopay_begin_charge(v_i_camp, d);
  perform prh.ok(j is not null and j->>'idempotency_key' = 'autopay:' || v_i_camp || ':1', 'the Sàrl instalment is claimed as before');

  -- An instalment left 'failed' by an earlier attempt still gets overdue reminders once it is bank-only.
  update public.payment_plan_installments set due_date = d - 2, autopay_status = 'failed', autopay_next_on = d + 5 where id = v_i_club;
  w := public.plans_cron_work(c_org_a, d);
  perform prh.ok(exists (select 1 from jsonb_array_elements(w->'overdue') x where (x->>'installment_id')::uuid = v_i_club),
                 'a bank-only instalment stuck in "failed" gets the overdue (QR-bill) reminder');
  perform prh.ok(public.autopay_begin_charge(v_i_club, d + 6) is null, 'and is never retried by autopay');

  -- Service only, unchanged.
  v := prh.run_as(c_fin, format($q$select public.autopay_begin_charge(%L)::text$q$, v_i_club));
  perform prh.ok(v like 'ERR:%', 'autopay_begin_charge stays service-only (' || left(v, 40) || ')');
  v := prh.run_as(c_fin, format($q$select public.plans_cron_work(%L)::text$q$, c_org_a));
  perform prh.ok(v like 'ERR:%', 'plans_cron_work stays service-only');

  -- ==========================================================================
  -- S3. Single-entity org: an invoice without an entity follows that entity.
  -- ==========================================================================
  update public.organizations set payment_settings = jsonb_set(coalesce(payment_settings, '{}'::jsonb), '{stripe}',
         jsonb_build_object('account_id', 'acct_test_river', 'charges_enabled', true)) where id = c_org_b;
  select count(*) into n from public.billing_entities where org_id = c_org_b;
  select id into v_ent_b from public.billing_entities where org_id = c_org_b limit 1;
  insert into public.families (org_id, name) values (c_org_b, 'PRH Synthetic B') returning id into v_fam_b;
  insert into public.invoices (org_id, number, family_id, description, total_chf, status, due_date)
  values (c_org_b, 'PRH-B-1', v_fam_b, 'Synthetic B', 10, 'sent', d + 5)
  returning id into v_inv_b;
  -- A legacy invoice issued before entities existed.
  perform set_config('session_replication_role', 'replica', true);
  update public.invoices set billing_entity_id = null, billing_entity_snapshot = null where id = v_inv_b;
  perform set_config('session_replication_role', 'origin', true);
  perform prh.ok(n = 1 and public.invoice_online_account(v_inv_b, c_org_b) = 'acct_test_river',
                 'single online entity: a legacy invoice without an entity uses the club account');
  update public.billing_entities set accepts_online_payments = false where id = v_ent_b;
  perform prh.ok(public.invoice_online_account(v_inv_b, c_org_b) is null,
                 'single entity switched to bank-only: a legacy invoice without an entity is bank-only too');
  update public.billing_entities set accepts_online_payments = true where id = v_ent_b;
  perform prh.ok(public.invoice_online_account(v_inv_b, c_org_b) = 'acct_test_river', 'switched back online: card again');
  perform prh.ok(public.invoice_online_account(v_inv_b, c_org_a) is null, 'cross-tenant: org B invoice never resolves under org A');
  -- Two entities and a legacy invoice: still bank-only (unchanged rule).
  insert into public.invoices (org_id, number, family_id, athlete_id, description, total_chf, status, due_date)
  values (c_org_a, 'PRH-LEG-1', c_fam, c_ath, 'Synthetic legacy', 10, 'sent', d + 5) returning id into v_inv;
  perform set_config('session_replication_role', 'replica', true);
  update public.invoices set billing_entity_id = null, billing_entity_snapshot = null where id = v_inv;
  perform set_config('session_replication_role', 'origin', true);
  perform prh.ok(public.invoice_online_account(v_inv, c_org_a) is null, 'two entities: a legacy invoice without an entity stays bank-only');

  -- ==========================================================================
  -- N5. Platform-account (or any Stripe) payments on bank-only invoices are flagged.
  -- ==========================================================================
  insert into public.invoices (org_id, number, family_id, athlete_id, description, total_chf, status, due_date, activity)
  values (c_org_a, 'PRH-CL-2', c_fam, c_ath, 'Synthetic membership 2', 100, 'sent', d + 30, 'club_membership')
  returning id into v_inv;
  insert into public.payments (org_id, invoice_id, amount_chf, currency, method, status, paid_at, stripe_payment_intent_id, stripe_account_id)
  values (c_org_a, v_inv, 100, 'CHF', 'card', 'succeeded', now(), 'pi_test_prh_plat_club', null);
  perform prh.ok((select count(*) = 1 from public.payments where stripe_payment_intent_id = 'pi_test_prh_plat_club'), 'platform payment on a bank-only invoice is booked');
  perform prh.ok((select (details->>'platform_account')::boolean and (details->>'bank_only_invoice')::boolean
                    from public.data_review_flags where entity_id = v_inv and reason_code = 'PAYMENT_ENTITY_MISMATCH'),
                 'and flagged PAYMENT_ENTITY_MISMATCH (platform account, bank-only invoice)');

  insert into public.invoices (org_id, number, family_id, athlete_id, description, total_chf, status, due_date, activity)
  values (c_org_a, 'PRH-CA-2', c_fam, c_ath, 'Synthetic camp 2', 100, 'sent', d + 30, 'camp')
  returning id into v_inv;
  insert into public.payments (org_id, invoice_id, amount_chf, currency, method, status, paid_at, stripe_payment_intent_id, stripe_account_id)
  values (c_org_a, v_inv, 100, 'CHF', 'twint', 'succeeded', now(), 'pi_test_prh_plat_camp', null);
  perform prh.ok((select count(*) = 1 from public.data_review_flags where entity_id = v_inv and reason_code = 'PAYMENT_ENTITY_MISMATCH'),
                 'a platform-account payment on a Sàrl invoice is flagged too (not the club account)');

  insert into public.invoices (org_id, number, family_id, athlete_id, description, total_chf, status, due_date, activity)
  values (c_org_a, 'PRH-CA-3', c_fam, c_ath, 'Synthetic camp 3', 100, 'sent', d + 30, 'camp')
  returning id into v_inv;
  insert into public.payments (org_id, invoice_id, amount_chf, currency, method, status, paid_at, stripe_payment_intent_id, stripe_account_id)
  values (c_org_a, v_inv, 100, 'CHF', 'card', 'succeeded', now(), 'pi_test_prh_ok', 'acct_test_sarl');
  insert into public.payments (org_id, invoice_id, amount_chf, currency, method, status, paid_at)
  values (c_org_a, v_inv_club, 10, 'CHF', 'qr_bill', 'succeeded', now());
  perform prh.ok(not exists (select 1 from public.data_review_flags where entity_id = v_inv and reason_code = 'PAYMENT_ENTITY_MISMATCH'),
                 'a Sàrl payment on the club account is not flagged');
  perform prh.ok(not exists (select 1 from public.data_review_flags where entity_id = v_inv_club and reason_code = 'PAYMENT_ENTITY_MISMATCH'),
                 'a QR-bill payment on the association invoice is not flagged');
  v := prh.run_as(c_fin, $q$select count(*)::text from public.data_review_flags where reason_code = 'PAYMENT_ENTITY_MISMATCH'$q$);
  perform prh.ok(v like 'OK:%' and v <> 'OK:0', 'finance of org A sees the flags (' || v || ')');
  v := prh.run_as('b0000000-0000-0000-0000-0000000000b1',
                  $q$select count(*)::text from public.data_review_flags where reason_code = 'PAYMENT_ENTITY_MISMATCH'$q$);
  perform prh.ok(v = 'OK:0' or v like 'ERR:%', 'cross-tenant: org B sees none of them (' || v || ')');

  -- ==========================================================================
  -- N6. Switching an entity online takes the per-org advisory lock.
  -- ==========================================================================
  update public.billing_entities set accepts_online_payments = false where id = v_sarl;
  update public.billing_entities set accepts_online_payments = true where id = v_sarl;
  v_key := hashtext('billing_entities_online:' || c_org_a::text)::bigint;
  perform prh.ok(exists (select 1 from pg_locks l where l.locktype = 'advisory' and l.pid = pg_backend_pid() and l.granted
                           and l.objsubid = 1
                           and ((l.classid::bigint << 32) | l.objid::bigint) = v_key),
                 'switching online holds the per-org advisory lock until commit');
  ok := false;
  begin
    update public.billing_entities set accepts_online_payments = true where id = v_assoc;
  exception when others then ok := sqlerrm like 'ONLINE_ENTITY_EXISTS%';
  end;
  perform prh.ok(ok, 'a second online entity is still refused');
end $$;
