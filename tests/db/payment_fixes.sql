-- ============================================================================
-- Payment fixes (migration 20250420108000): checkout-session table RLS and
-- org guard (PAY-10), RF fallback reference lookup (PAY-15).
--
-- Fixture identities (seed): org A …0001 (admin …f1, finance …f2, coach …f3,
-- parent …f4), invoice …091 (org A, family …061). Org B = Riverside
-- 10000000-…0002; its finance user is created here. Synthetic data only.
-- Every assertion prints PASS/FAIL.
-- ============================================================================
\set ON_ERROR_STOP on
set client_min_messages = notice;

create schema pf;
grant usage on schema pf to authenticated, anon;

create function pf.ok(p_cond boolean, p_msg text) returns void language plpgsql as $$
begin
  raise notice '%', case when coalesce(p_cond, false) then 'PASS — ' else 'FAIL — ' end || p_msg;
end $$;

create function pf.as_user(p uuid) returns void language plpgsql as $$
begin
  perform set_config('request.jwt.claim.sub', coalesce(p::text, ''), true);
  if p is null then execute 'set local role anon'; else execute 'set local role authenticated'; end if;
end $$;

create function pf.as_super() returns void language plpgsql as $$
begin
  execute 'reset role';
  perform set_config('request.jwt.claim.sub', '', true);
end $$;
grant execute on all functions in schema pf to authenticated, anon;

insert into auth.users (id, email) values ('b0000000-0000-0000-0000-0000000000c9', 'finance-pf@riverside.test')
on conflict do nothing;
update public.profiles set org_id = '10000000-0000-0000-0000-000000000002'
 where id = 'b0000000-0000-0000-0000-0000000000c9';
insert into public.staff_roles (org_id, profile_id, role) values
  ('10000000-0000-0000-0000-000000000002', 'b0000000-0000-0000-0000-0000000000c9', 'finance')
on conflict do nothing;

do $$
declare
  c_inv    constant uuid := '00000000-0000-0000-0000-000000000091';
  c_org_a  constant uuid := '00000000-0000-0000-0000-000000000001';
  c_org_b  constant uuid := '10000000-0000-0000-0000-000000000002';
  c_admin  constant uuid := '00000000-0000-0000-0000-0000000000f1';
  c_fin    constant uuid := '00000000-0000-0000-0000-0000000000f2';
  c_coach  constant uuid := '00000000-0000-0000-0000-0000000000f3';
  c_parent constant uuid := '00000000-0000-0000-0000-0000000000f4';
  c_other  constant uuid := 'b0000000-0000-0000-0000-0000000000c9';
  n int; ok boolean; v_number text; v_rf text; v_found uuid;
begin
  -- 20250420108500: a session must name the account the invoice is routed to
  -- (org A has one billing entity, so the org's connected account).
  update public.organizations set payment_settings = jsonb_set(coalesce(payment_settings, '{}'::jsonb), '{stripe}',
         jsonb_build_object('account_id', 'acct_test_pf', 'charges_enabled', true)) where id = c_org_a;
  -- Service-role style insert (superuser here) with the invoice's org.
  insert into public.invoice_checkout_sessions (org_id, invoice_id, stripe_session_id, stripe_account_id, amount_minor, currency, url, expires_at)
  values (c_org_a, c_inv, 'cs_test_pf_1', 'acct_test_pf', 149000, 'CHF', 'https://checkout.example.test/pay/cs_test_pf_1', now() + interval '1 hour');
  perform pf.ok(true, 'server can record a checkout session for the invoice''s org');

  -- Org guard: another org's id on org A's invoice is refused.
  ok := false;
  begin
    insert into public.invoice_checkout_sessions (org_id, invoice_id, stripe_session_id, stripe_account_id, amount_minor, currency, url, expires_at)
    values (c_org_b, c_inv, 'cs_test_pf_x', 'acct_test_pf', 100, 'CHF', 'https://checkout.example.test/x', now() + interval '1 hour');
  exception when others then ok := sqlerrm like '%CROSS_ORG_REFERENCE%';
  end;
  perform pf.ok(ok, 'cross-tenant: a session row cannot point at another club''s invoice');

  -- Duplicate session id rejected (one row per Stripe session).
  ok := false;
  begin
    insert into public.invoice_checkout_sessions (org_id, invoice_id, stripe_session_id, stripe_account_id, amount_minor, currency, url, expires_at)
    values (c_org_a, c_inv, 'cs_test_pf_1', 'acct_test_pf', 100, 'CHF', 'https://checkout.example.test/y', now() + interval '1 hour');
  exception when unique_violation then ok := true;
  end;
  perform pf.ok(ok, 'a Stripe session id is stored once');

  -- Amount / currency / status checks.
  ok := false;
  begin
    insert into public.invoice_checkout_sessions (org_id, invoice_id, stripe_session_id, stripe_account_id, amount_minor, currency, url, expires_at)
    values (c_org_a, c_inv, 'cs_test_pf_0', 'acct_test_pf', 0, 'CHF', 'https://checkout.example.test/z', now() + interval '1 hour');
  exception when check_violation then ok := true;
  end;
  perform pf.ok(ok, 'a zero-amount session is refused');

  -- RLS: read by admin / finance of the same club only.
  perform pf.as_user(c_admin);
  select count(*) into n from public.invoice_checkout_sessions;
  perform pf.as_super();
  perform pf.ok(n = 1, 'admin of the club reads its checkout sessions (' || n || ')');
  perform pf.as_user(c_fin);
  select count(*) into n from public.invoice_checkout_sessions;
  perform pf.as_super();
  perform pf.ok(n = 1, 'finance of the club reads its checkout sessions');
  perform pf.as_user(c_coach);
  select count(*) into n from public.invoice_checkout_sessions;
  perform pf.as_super();
  perform pf.ok(n = 0, 'coach cannot read checkout sessions');
  perform pf.as_user(c_parent);
  select count(*) into n from public.invoice_checkout_sessions;
  perform pf.as_super();
  perform pf.ok(n = 0, 'guardian cannot read checkout sessions (URLs stay server-side)');
  perform pf.as_user(c_other);
  select count(*) into n from public.invoice_checkout_sessions;
  perform pf.as_super();
  perform pf.ok(n = 0, 'cross-tenant: another club''s finance cannot read them');
  perform pf.as_user(null);
  begin
    select count(*) into n from public.invoice_checkout_sessions;
  exception when insufficient_privilege then n := 0;
  end;
  perform pf.as_super();
  perform pf.ok(n = 0, 'anon cannot read checkout sessions');

  -- No client writes, not even for admin / finance.
  perform pf.as_user(c_fin);
  ok := false;
  begin
    insert into public.invoice_checkout_sessions (org_id, invoice_id, stripe_session_id, stripe_account_id, amount_minor, currency, url, expires_at)
    values (c_org_a, c_inv, 'cs_test_pf_2', 'acct_test_pf', 100, 'CHF', 'https://checkout.example.test/2', now() + interval '1 hour');
  exception when insufficient_privilege then ok := true;
  end;
  perform pf.as_super();
  perform pf.ok(ok, 'finance cannot insert a session row from the client');
  perform pf.as_user(c_admin);
  update public.invoice_checkout_sessions set status = 'expired' where stripe_session_id = 'cs_test_pf_1';
  delete from public.invoice_checkout_sessions where stripe_session_id = 'cs_test_pf_1';
  perform pf.as_super();
  perform pf.ok((select status from public.invoice_checkout_sessions where stripe_session_id = 'cs_test_pf_1') = 'open',
                'admin cannot update or delete a session row from the client');

  -- PAY-15: the RF reference derived from the invoice number finds the invoice.
  select number into v_number from public.invoices where id = c_inv;
  v_rf := public.scor_reference(v_number);
  v_found := public.find_invoice_by_reference(c_org_a, v_rf);
  perform pf.ok(v_found = c_inv, 'RF fallback reference (' || v_rf || ') finds the invoice');
  v_found := public.find_invoice_by_reference(c_org_a, lower(substr(v_rf, 1, 4) || ' ' || substr(v_rf, 5)));
  perform pf.ok(v_found = c_inv, 'RF fallback match ignores spaces and case');
  v_found := public.find_invoice_by_reference(c_org_b, v_rf);
  perform pf.ok(v_found is null, 'cross-tenant: the RF reference does not resolve in another club');
  v_found := public.find_invoice_by_reference(c_org_a, 'RF00' || regexp_replace(v_number, '[^0-9A-Za-z]', '', 'g'));
  perform pf.ok(v_found is null, 'an RF reference with wrong check digits does not match');
  -- The stored reference still matches as before.
  v_found := public.find_invoice_by_reference(c_org_a, (select payment_reference from public.invoices where id = c_inv));
  perform pf.ok(v_found = c_inv, 'the stored payment reference still matches');
end $$;
