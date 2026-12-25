-- ============================================================================
-- Payment reminders at 7 and 14 days (roadmap N08): public.dunning_run as the
-- billing cron calls it (service role), migration 20250420109500.
--
--  1. An invoice gets reminder 1 on day 7 and reminder 2 on day 14, exactly
--     once each: re-runs the same day and the days in between add nothing.
--  2. Two runs at the same time (two real sessions, dblink) never return the
--     same notice; a returned notice is claimed until it is marked sent, and a
--     failed e-mail is returned again on the next run.
--  3. Paid, cancelled, credited invoices and invoices with a card / TWINT /
--     SEPA payment in progress get none.
--  4. Reminders off (enabled = false, or no settings row): nothing at all.
--  5. No automatic charge: payments, autopay charges and checkout sessions are
--     untouched by any run.
-- Demo orgs get none: tests/db/demo_sandbox.sql.
-- Fixtures (seed.sql): org A 00000000-…-0001, families …061 / …062.
-- Synthetic data only. Every assertion prints PASS/FAIL.
-- ============================================================================
\set ON_ERROR_STOP on
set client_min_messages = notice;

create schema n8;

create function n8.ok(p_cond boolean, p_msg text) returns void language plpgsql as $$
begin
  raise notice '%', case when coalesce(p_cond, false) then 'PASS — ' else 'FAIL — ' end || p_msg;
end $$;

create table n8.ctx (k text primary key, v uuid);
create function n8.put(k text, v uuid) returns void language sql as $$
  insert into n8.ctx values (k, v) on conflict (k) do update set v = excluded.v $$;
create function n8.get(p text) returns uuid language sql as $$ select v from n8.ctx where k = p $$;

-- Org A only: keep the seed's own open invoices out of the way.
update public.invoices set reminders_paused = true where org_id = '00000000-0000-0000-0000-000000000001';

create function n8.invoice(p_number text, p_due date, p_family uuid default '00000000-0000-0000-0000-000000000061', p_total numeric default 100)
returns uuid language plpgsql as $$
declare v uuid;
begin
  insert into public.invoices (org_id, number, family_id, description, currency, total_chf, status, due_date, issued_at)
  values ('00000000-0000-0000-0000-000000000001', p_number, p_family, 'N08 ' || p_number, 'CHF', p_total, 'sent', p_due, p_due - 30)
  returning id into v;
  perform n8.put(p_number, v);
  return v;
end $$;

create function n8.notices(p uuid) returns int language sql as $$
  select count(*)::int from public.dunning_notices where invoice_id = p $$;

create function n8.side_effects() returns bigint language sql as $$
  select (select count(*) from public.payments where org_id = '00000000-0000-0000-0000-000000000001')
       + (select count(*) from public.autopay_charges where org_id = '00000000-0000-0000-0000-000000000001') * 1000
       + (select count(*) from public.invoice_checkout_sessions where org_id = '00000000-0000-0000-0000-000000000001') * 1000000 $$;

-- The setting the founder switches on (DLang: 5 Jan): reminders at 7 and 14 days, no fees.
insert into public.dunning_settings (org_id, enabled, level1_days, level2_days, level2_fee, level3_days, level3_fee, collection_days)
values ('00000000-0000-0000-0000-000000000001', false, 7, 14, 0, 50, 0, 80)
on conflict (org_id) do update set enabled = false, level1_days = 7, level2_days = 14, level2_fee = 0, level3_days = 50, level3_fee = 0, collection_days = 80;

create table n8.before as select n8.side_effects() as v;

-- ===========================================================================
-- 4. Reminders off
-- ===========================================================================
do $$
declare r jsonb; d date := current_date - 40; v uuid;
begin
  v := n8.invoice('N8-OFF', d);
  r := public.dunning_run('00000000-0000-0000-0000-000000000001', d + 7);
  perform n8.ok((r->>'enabled')::boolean = false and n8.notices(v) = 0, 'reminders off: an invoice 7 days late gets nothing');
  r := public.dunning_run('00000000-0000-0000-0000-000000000001', d + 30);
  perform n8.ok(n8.notices(v) = 0 and not exists (select 1 from public.dunning_cases where invoice_id = v), 'reminders off: 30 days late, still nothing');
  r := public.dunning_run('00000000-0000-0000-0000-000000000001', d + 7, true);
  perform n8.ok(exists (select 1 from jsonb_array_elements(r->'preview') x where (x->>'invoice_id')::uuid = v and (x->>'level')::int = 1)
                and n8.notices(v) = 0, 'reminders off: the dry run previews reminder 1 and writes nothing');
  r := public.dunning_run('10000000-0000-0000-0000-000000000002', current_date);
  perform n8.ok((r->>'enabled')::boolean = false, 'a club without a settings row: nothing');
  delete from public.invoices where id = v;
end $$;

update public.dunning_settings set enabled = true where org_id = '00000000-0000-0000-0000-000000000001';

-- ===========================================================================
-- 1. Day 7 and day 14, exactly once each
-- ===========================================================================
do $$
declare r jsonb; d date := current_date - 40; v uuid; i int;
begin
  v := n8.invoice('N8-A', d);
  r := public.dunning_run('00000000-0000-0000-0000-000000000001', d + 6);
  perform n8.ok(n8.notices(v) = 0, 'day 6: no reminder yet');
  r := public.dunning_run('00000000-0000-0000-0000-000000000001', d + 7);
  perform n8.ok(n8.notices(v) = 1 and exists (select 1 from public.dunning_notices where invoice_id = v and level = 1),
                'day 7: reminder 1');
  perform n8.ok(exists (select 1 from jsonb_array_elements(r->'notices') x where (x->>'invoice_id')::uuid = v and (x->>'level')::int = 1),
                'day 7: the run returns it for e-mailing');
  perform public.dunning_mark_sent((select id from public.dunning_notices where invoice_id = v and level = 1), '00000000-0000-0000-0000-000000000001', true);
  r := public.dunning_run('00000000-0000-0000-0000-000000000001', d + 7);
  perform n8.ok(n8.notices(v) = 1 and not exists (select 1 from jsonb_array_elements(r->'notices') x where (x->>'invoice_id')::uuid = v),
                'day 7 again (re-run): nothing new, nothing re-sent');
  for i in 8..13 loop
    r := public.dunning_run('00000000-0000-0000-0000-000000000001', d + i);
  end loop;
  perform n8.ok(n8.notices(v) = 1, 'days 8 to 13: still one reminder');
  r := public.dunning_run('00000000-0000-0000-0000-000000000001', d + 14);
  perform n8.ok(n8.notices(v) = 2 and exists (select 1 from public.dunning_notices where invoice_id = v and level = 2),
                'day 14: reminder 2');
  perform n8.ok(public.invoice_amount_due(v) = 100, 'no fee added (founder setting: fees 0)');
  perform public.dunning_mark_sent((select id from public.dunning_notices where invoice_id = v and level = 2), '00000000-0000-0000-0000-000000000001', true);
  r := public.dunning_run('00000000-0000-0000-0000-000000000001', d + 14);
  r := public.dunning_run('00000000-0000-0000-0000-000000000001', d + 20);
  perform n8.ok(n8.notices(v) = 2, 'day 14 again and day 20: no third reminder');

  -- An invoice already 14 days late on the first run gets ONE reminder (the friendly one) that day.
  v := n8.invoice('N8-B', current_date - 14);
  r := public.dunning_run('00000000-0000-0000-0000-000000000001', current_date);
  r := public.dunning_run('00000000-0000-0000-0000-000000000001', current_date);
  perform n8.ok(n8.notices(v) = 1 and (select level from public.dunning_notices where invoice_id = v) = 1,
                '14 days late on the first run: exactly one reminder that day (level 1)');
end $$;

-- ===========================================================================
-- 2. Claims: a notice is handed to one run only; a failed e-mail is retried
-- ===========================================================================
do $$
declare r1 jsonb; r2 jsonb; v uuid := n8.get('N8-B'); n uuid;
begin
  -- N8-B's notice was returned by the first run above and not marked yet:
  -- the second run of the same day did not return it again.
  r2 := public.dunning_run('00000000-0000-0000-0000-000000000001', current_date);
  perform n8.ok(not exists (select 1 from jsonb_array_elements(r2->'notices') x where (x->>'invoice_id')::uuid = v),
                'a notice claimed by a run is not returned to another run');
  n := (select id from public.dunning_notices where invoice_id = v);
  perform public.dunning_mark_sent(n, '00000000-0000-0000-0000-000000000001', false);
  r1 := public.dunning_run('00000000-0000-0000-0000-000000000001', current_date);
  perform n8.ok(exists (select 1 from jsonb_array_elements(r1->'notices') x where (x->>'notice_id')::uuid = n),
                'failed e-mail: the claim is released and the next run retries it');
  perform public.dunning_mark_sent(n, '00000000-0000-0000-0000-000000000001', true);
  r1 := public.dunning_run('00000000-0000-0000-0000-000000000001', current_date);
  perform n8.ok(not exists (select 1 from jsonb_array_elements(r1->'notices') x where (x->>'notice_id')::uuid = n)
                and n8.notices(v) = 1, 'sent: never returned again');
  -- A claim left by a crashed run expires after 30 minutes.
  update public.dunning_notices set sent_at = null, send_claimed_at = now() - interval '31 minutes' where id = n;
  r1 := public.dunning_run('00000000-0000-0000-0000-000000000001', current_date);
  perform n8.ok(exists (select 1 from jsonb_array_elements(r1->'notices') x where (x->>'notice_id')::uuid = n),
                'a stale claim (crashed run) is picked up again after 30 minutes');
  perform public.dunning_mark_sent(n, '00000000-0000-0000-0000-000000000001', true);
end $$;

-- Two real sessions at the same time (dblink).
select n8.invoice('N8-C1', current_date - 7) is not null, n8.invoice('N8-C2', current_date - 7) is not null,
       n8.invoice('N8-C3', current_date - 14, '00000000-0000-0000-0000-000000000062') is not null;

do $$
declare v_conn text; r1 jsonb; r2 jsonb; ids1 uuid[]; ids2 uuid[];
begin
  begin
    create extension if not exists dblink;
    v_conn := format('dbname=%s host=localhost port=%s user=%s password=postgres', current_database(), current_setting('port'), current_user);
    perform dblink_connect('n8_c1', v_conn);
    perform dblink_connect('n8_c2', v_conn);
  exception when others then
    raise notice 'INFO — concurrency check skipped (no second session: %)', sqlerrm;
    return;
  end;
  perform dblink_exec('n8_c1', 'begin');
  select x::jsonb into r1 from dblink('n8_c1', format('select public.dunning_run(%L, %L)::text', '00000000-0000-0000-0000-000000000001', current_date)) as t(x text);
  -- Session 2 runs while session 1 still holds its rows (not committed).
  perform dblink_send_query('n8_c2', format('select public.dunning_run(%L, %L)::text', '00000000-0000-0000-0000-000000000001', current_date));
  perform pg_sleep(0.3);
  perform dblink_exec('n8_c1', 'commit');
  select x::jsonb into r2 from dblink_get_result('n8_c2', false) as t(x text);
  perform dblink_disconnect('n8_c1');
  perform dblink_disconnect('n8_c2');
  ids1 := array(select (x->>'notice_id')::uuid from jsonb_array_elements(r1->'notices') x);
  ids2 := array(select (x->>'notice_id')::uuid from jsonb_array_elements(coalesce(r2->'notices', '[]')) x);
  perform n8.ok(cardinality(ids1) >= 3, 'concurrent run 1 returns the three new notices (' || cardinality(ids1) || ')');
  perform n8.ok(not (ids1 && ids2), 'concurrent run 2 returns none of them (no double e-mail; got ' || cardinality(ids2) || ')');
  perform n8.ok(n8.notices(n8.get('N8-C1')) = 1 and n8.notices(n8.get('N8-C2')) = 1 and n8.notices(n8.get('N8-C3')) = 1,
                'concurrent runs: one notice per invoice');
end $$;

-- ===========================================================================
-- 3. Paid, cancelled, credited, payment in progress: none
-- ===========================================================================
do $$
declare r jsonb; d date := current_date - 9; v_paid uuid; v_paid_status uuid; v_cancel uuid; v_credit uuid; v_open uuid; v_async uuid; v_pending uuid; v_expired uuid; inv public.invoices;
begin
  v_paid := n8.invoice('N8-PAID', d);
  insert into public.payments (org_id, invoice_id, amount_chf, currency, method, status, paid_at)
  values ('00000000-0000-0000-0000-000000000001', v_paid, 100, 'CHF', 'qr_bill', 'succeeded', now());
  v_paid_status := n8.invoice('N8-PAID2', d);
  update public.invoices set status = 'paid', paid_at = now() where id = v_paid_status;
  v_cancel := n8.invoice('N8-CANCEL', d);
  update public.invoices set status = 'cancelled', cancelled_at = now(), cancel_reason = 'test' where id = v_cancel;
  v_credit := n8.invoice('N8-CREDIT', d);
  select * into inv from public.invoices where id = v_credit;
  perform public.money_add_adjustment(inv, 'credit_note', 100, 'family support (test)', null);
  -- Card / TWINT sessions exist only for an entity that takes online payments.
  update public.billing_entities set accepts_online_payments = is_default where org_id = '00000000-0000-0000-0000-000000000001';
  update public.organizations set payment_settings = jsonb_set(coalesce(payment_settings, '{}'), '{stripe}', '{"account_id": "acct_test_n8"}')
   where id = '00000000-0000-0000-0000-000000000001';
  v_open := n8.invoice('N8-CARD-OPEN', d);
  insert into public.invoice_checkout_sessions (org_id, invoice_id, stripe_session_id, stripe_account_id, amount_minor, currency, url, status, expires_at)
  values ('00000000-0000-0000-0000-000000000001', v_open, 'cs_test_n8_open', 'acct_test_n8', 10000, 'CHF', 'https://checkout.stripe.test/n8', 'open', now() + interval '1 hour');
  v_async := n8.invoice('N8-SEPA', d);
  insert into public.invoice_checkout_sessions (org_id, invoice_id, stripe_session_id, stripe_account_id, amount_minor, currency, url, status, expires_at)
  values ('00000000-0000-0000-0000-000000000001', v_async, 'cs_test_n8_async', 'acct_test_n8', 10000, 'CHF', 'https://checkout.stripe.test/n8b', 'complete', now() - interval '1 hour');
  v_pending := n8.invoice('N8-PENDING', d);
  insert into public.payments (org_id, invoice_id, amount_chf, currency, method, status)
  values ('00000000-0000-0000-0000-000000000001', v_pending, 100, 'CHF', 'twint', 'pending');
  v_expired := n8.invoice('N8-CARD-EXPIRED', d);
  insert into public.invoice_checkout_sessions (org_id, invoice_id, stripe_session_id, stripe_account_id, amount_minor, currency, url, status, expires_at)
  values ('00000000-0000-0000-0000-000000000001', v_expired, 'cs_test_n8_expired', 'acct_test_n8', 10000, 'CHF', 'https://checkout.stripe.test/n8c', 'expired', now() - interval '1 day');

  delete from n8.before;
  insert into n8.before select n8.side_effects();

  r := public.dunning_run('00000000-0000-0000-0000-000000000001', current_date);
  perform n8.ok(n8.notices(v_paid) = 0, 'paid in full (status not yet updated): none');
  perform n8.ok(n8.notices(v_paid_status) = 0, 'paid: none');
  perform n8.ok(n8.notices(v_cancel) = 0, 'cancelled: none');
  perform n8.ok(n8.notices(v_credit) = 0, 'credited in full (credit note): none');
  perform n8.ok(n8.notices(v_open) = 0, 'card / TWINT checkout open right now: none');
  perform n8.ok(n8.notices(v_async) = 0, 'delayed method (SEPA) completed, waiting for the bank: none');
  perform n8.ok(n8.notices(v_pending) = 0, 'pending payment row: none');
  perform n8.ok((r->>'skipped_card_in_progress')::int >= 3, 'the run reports the payments in progress it skipped');
  perform n8.ok(n8.notices(v_expired) = 1, 'checkout expired without payment: the reminder goes out');

  -- 5. No automatic charge
  perform n8.ok(n8.side_effects() = (select v from n8.before),
                'no automatic charge: no payment, autopay charge or checkout session created by any run');
end $$;

-- Cross-tenant: another club cannot run or mark this club's reminders.
do $$
declare v text; n uuid := (select id from public.dunning_notices where invoice_id = n8.get('N8-A') and level = 1);
begin
  perform set_config('request.jwt.claim.sub', 'b0000000-0000-0000-0000-0000000000b1', true);
  insert into auth.users (id, email) values ('b0000000-0000-0000-0000-0000000000b1', 'admin@riverside.test') on conflict do nothing;
  update public.profiles set org_id = '10000000-0000-0000-0000-000000000002' where id = 'b0000000-0000-0000-0000-0000000000b1';
  insert into public.staff_roles (org_id, profile_id, role) values ('10000000-0000-0000-0000-000000000002', 'b0000000-0000-0000-0000-0000000000b1', 'finance') on conflict do nothing;
  begin
    set local role authenticated;
    perform public.dunning_mark_sent(n, '00000000-0000-0000-0000-000000000001', false);
    v := 'OK';
  exception when others then
    v := 'ERR:' || sqlerrm;
  end;
  reset role;
  perform n8.ok(v like 'ERR:%NOT_AUTHORIZED%', 'another club''s finance cannot release a claim (' || v || ')');
  begin
    set local role authenticated;
    v := (select count(*)::text from public.dunning_notices where org_id = '00000000-0000-0000-0000-000000000001');
  exception when others then
    v := 'ERR:' || sqlerrm;
  end;
  reset role;
  perform n8.ok(v = '0', 'another club''s finance sees none of these notices (' || v || ')');
end $$;
