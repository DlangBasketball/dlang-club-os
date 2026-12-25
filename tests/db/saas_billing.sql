-- ============================================================================
-- SaaS billing: org_entitlements, dunning, write guard, webhook ledger
-- (migration 20250420109600, roadmap N22)
--
-- Proves:
--   * enforcement OFF (default): every org has full access whatever its status
--     (nothing changes until the operator switches it on);
--   * enforcement ON: trial running / ended, active, past_due grace (< 14 d),
--     read-only (14-60 d), suspended (>= 60 d), canceled, internal (never
--     gated), operator suspension; the dunning clock trigger;
--   * the write guard refuses new events and invoices while read-only, and
--     existing rows stay readable and updatable; it is inert when OFF;
--   * org_entitlements: own org (admin, finance, coach, parent) gets a row,
--     another club's admin gets none (cross-tenant denial), anon is refused,
--     the internal helper is not callable by clients;
--   * webhook idempotency: a Stripe event id is stored once (unique), clients
--     cannot read or write the ledger;
--   * console: MRR excludes internal and demo orgs (is_demo read through
--     to_jsonb, with or without the column);
--   * platform_set_billing_source: platform admins only, audit-logged.
--
-- Fixtures (seed): org A 00000000-…0001 DLang (admin …f1, finance …f2, coach
-- …f3, parent …f4); org B 10000000-…0002. Created here: org B admin, operator.
-- ============================================================================
\set ON_ERROR_STOP on
set client_min_messages = notice;

create schema sb;
grant usage on schema sb to authenticated, anon;

create function sb.ok(p_cond boolean, p_msg text) returns void language plpgsql as $$
begin
  raise notice '%', case when coalesce(p_cond, false) then 'PASS — ' else 'FAIL — ' end || p_msg;
end $$;

-- Run p_sql as user p (null = anon). Returns 'OK:<first column>' or 'ERR:<message>'.
create function sb.run_as(p uuid, p_sql text) returns text language plpgsql as $$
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
grant execute on all functions in schema sb to authenticated, anon;

-- Access level of an org right now (as the database owner = service caller).
create function sb.access(p_org uuid) returns text language sql as $$
  select access || '/' || reason from public.org_entitlements(p_org);
$$;

insert into auth.users (id, email) values ('b0000000-0000-0000-0000-0000000000c1', 'admin-sb@riverside.test')
on conflict do nothing;
update public.profiles set org_id = '10000000-0000-0000-0000-000000000002'
 where id = 'b0000000-0000-0000-0000-0000000000c1';
insert into public.staff_roles (org_id, profile_id, role) values
  ('10000000-0000-0000-0000-000000000002', 'b0000000-0000-0000-0000-0000000000c1', 'admin');
insert into auth.users (id, email) values ('00000000-0000-0000-0000-00000000cb01', 'operator-sb@platform.test');
insert into public.platform_admins (profile_id) values ('00000000-0000-0000-0000-00000000cb01');

do $$
declare
  a  constant uuid := '00000000-0000-0000-0000-000000000001';
  b  constant uuid := '10000000-0000-0000-0000-000000000002';
  a_admin   constant uuid := '00000000-0000-0000-0000-0000000000f1';
  a_finance constant uuid := '00000000-0000-0000-0000-0000000000f2';
  a_coach   constant uuid := '00000000-0000-0000-0000-0000000000f3';
  a_parent  constant uuid := '00000000-0000-0000-0000-0000000000f4';
  b_admin   constant uuid := 'b0000000-0000-0000-0000-0000000000c1';
  op        constant uuid := '00000000-0000-0000-0000-00000000cb01';
  v text;
  n int;
  e uuid;
begin
  -- ---- schema & defaults -----------------------------------------------------
  perform sb.ok(exists (select 1 from information_schema.columns where table_name = 'subscriptions' and column_name = 'billing_source'),
                'subscriptions.billing_source exists');
  perform sb.ok(not public.billing_enforcement_enabled(), 'billing enforcement is OFF by default');
  perform sb.ok(public.platform_setting_int('dunning_grace_days', 0) = 14 and public.platform_setting_int('dunning_suspend_days', 0) = 60,
                'dunning windows: 14 days grace, suspended after 60 days');

  -- ---- customer zero / no subscription ------------------------------------
  perform sb.ok(sb.access(a) = 'full/no_subscription', 'org A without a subscription row: full (' || sb.access(a) || ')');
  insert into public.subscriptions (org_id, plan_code, status, currency, billing_interval, billing_source)
  values (a, 'academy', 'canceled', 'CHF', 'month', 'internal');
  insert into public.subscriptions (org_id, plan_code, status, currency, billing_interval, trial_ends_at)
  values (b, 'club', 'trialing', 'USD', 'month', now() - interval '1 day');

  -- ---- enforcement OFF: nothing changes ---------------------------------------
  perform sb.ok(sb.access(b) = 'full/trial_ended', 'OFF: an ended trial keeps full access (' || sb.access(b) || ')');
  insert into public.events (org_id, title, starts_at, ends_at) values (b, 'sb off', now() + interval '1 day', now() + interval '1 day 1 hour')
  returning id into e;
  perform sb.ok(e is not null, 'OFF: write guard inert (event created for an ended trial)');

  -- ---- enforcement ON ----------------------------------------------------------
  update public.platform_settings set value = 'true'::jsonb where key = 'billing_enforcement_enabled';
  perform sb.ok(public.billing_enforcement_enabled(), 'enforcement switched on');

  perform sb.ok(sb.access(a) = 'full/internal', 'internal (customer zero) with status canceled: full (' || sb.access(a) || ')');
  perform sb.ok(public.org_subscription_is_live(a), 'internal subscription is live for feature gating');

  perform sb.ok(sb.access(b) = 'read_only/trial_ended', 'trial ended: read-only (' || sb.access(b) || ')');
  update public.subscriptions set trial_ends_at = now() + interval '9 days 2 hours' where org_id = b;
  perform sb.ok(sb.access(b) = 'full/trial', 'trial running: full (' || sb.access(b) || ')');
  select trial_days_left into n from public.org_entitlements(b);
  perform sb.ok(n = 10, 'trial days left rounded up (' || n || ')');

  update public.subscriptions set status = 'active', trial_ends_at = null where org_id = b;
  perform sb.ok(sb.access(b) = 'full/active', 'active: full');

  -- dunning clock
  update public.subscriptions set status = 'past_due' where org_id = b;
  perform sb.ok((select past_due_since is not null and past_due_since > now() - interval '1 minute' from public.subscriptions where org_id = b),
                'past_due starts the dunning clock');
  perform sb.ok(sb.access(b) = 'grace/past_due', 'past_due day 0: grace, full access (' || sb.access(b) || ')');
  perform sb.ok((select can_write from public.org_entitlements(b)), 'grace: can write');
  update public.subscriptions set past_due_since = now() - interval '13 days 23 hours' where org_id = b;
  perform sb.ok(sb.access(b) = 'grace/past_due', 'past_due day 13: still grace');
  update public.subscriptions set past_due_since = now() - interval '20 days' where org_id = b;
  perform sb.ok(sb.access(b) = 'read_only/past_due', 'past_due day 20: read-only (' || sb.access(b) || ')');
  perform sb.ok(not (select can_write from public.org_entitlements(b)), 'read-only: cannot write');
  update public.subscriptions set status = 'unpaid' where org_id = b;
  perform sb.ok((select past_due_since < now() - interval '19 days' from public.subscriptions where org_id = b),
                'past_due -> unpaid keeps the dunning clock');
  update public.subscriptions set past_due_since = now() - interval '61 days' where org_id = b;
  perform sb.ok(sb.access(b) = 'suspended/past_due', 'past_due day 61: suspended (' || sb.access(b) || ')');
  perform sb.ok((select suspended_at is null from public.organizations where id = b),
                'billing suspension does not set organizations.suspended_at (parents and coaches keep RLS read access)');

  -- ---- write guard ------------------------------------------------------------
  begin
    insert into public.events (org_id, title, starts_at, ends_at) values (b, 'sb blocked', now() + interval '2 days', now() + interval '2 days 1 hour');
    perform sb.ok(false, 'suspended: new event refused');
  exception when others then
    perform sb.ok(sqlerrm = 'ORG_READ_ONLY', 'suspended: new event refused (' || sqlerrm || ')');
  end;
  update public.subscriptions set past_due_since = now() - interval '20 days' where org_id = b;
  begin
    insert into public.events (org_id, title, starts_at, ends_at) values (b, 'sb blocked', now() + interval '2 days', now() + interval '2 days 1 hour');
    perform sb.ok(false, 'read-only: new event refused');
  exception when others then
    perform sb.ok(sqlerrm = 'ORG_READ_ONLY', 'read-only: new event refused (' || sqlerrm || ')');
  end;
  begin
    insert into public.invoices (org_id, number, family_id, total_chf, due_date) values (b, 'SB-1', gen_random_uuid(), 10, current_date + 30);
    perform sb.ok(false, 'read-only: new invoice refused');
  exception when others then
    perform sb.ok(sqlerrm = 'ORG_READ_ONLY', 'read-only: new invoice refused (' || sqlerrm || ')');
  end;
  update public.events set notes = 'still editable' where id = e;
  perform sb.ok((select notes = 'still editable' from public.events where id = e), 'read-only: existing rows stay readable and updatable (no delete)');
  insert into public.events (org_id, title, starts_at, ends_at) values (a, 'sb internal', now() + interval '3 days', now() + interval '3 days 1 hour');
  perform sb.ok(true, 'another org (internal) is not affected by B''s read-only state');

  update public.subscriptions set status = 'active' where org_id = b;
  perform sb.ok((select past_due_since is null from public.subscriptions where org_id = b), 'payment (active) clears the dunning clock');
  perform sb.ok(sb.access(b) = 'full/active', 'paid again: full');
  insert into public.events (org_id, title, starts_at, ends_at) values (b, 'sb ok', now() + interval '4 days', now() + interval '4 days 1 hour');
  perform sb.ok(true, 'paid again: events can be created');

  update public.subscriptions set status = 'canceled' where org_id = b;
  perform sb.ok(sb.access(b) = 'read_only/canceled', 'canceled: read-only, data kept');
  update public.organizations set suspended_at = now(), suspended_reason = 'sb test' where id = b;
  perform sb.ok(sb.access(b) = 'suspended/platform_suspended', 'operator suspension: suspended');
  update public.organizations set suspended_at = null, suspended_reason = null where id = b;

  -- ---- who may call org_entitlements -------------------------------------------
  v := sb.run_as(a_admin, $q$select count(*)::text from public.org_entitlements('00000000-0000-0000-0000-000000000001')$q$);
  perform sb.ok(v = 'OK:1', 'org A admin reads its own entitlements (' || v || ')');
  v := sb.run_as(a_finance, $q$select access from public.org_entitlements('00000000-0000-0000-0000-000000000001')$q$);
  perform sb.ok(v = 'OK:full', 'org A finance reads its own entitlements (' || v || ')');
  v := sb.run_as(a_coach, $q$select count(*)::text from public.org_entitlements('00000000-0000-0000-0000-000000000001')$q$);
  perform sb.ok(v = 'OK:1', 'org A coach reads its own (banner / read-only state) (' || v || ')');
  v := sb.run_as(a_parent, $q$select count(*)::text from public.org_entitlements('00000000-0000-0000-0000-000000000001')$q$);
  perform sb.ok(v = 'OK:1', 'org A parent reads its own (' || v || ')');
  v := sb.run_as(b_admin, $q$select count(*)::text from public.org_entitlements('00000000-0000-0000-0000-000000000001')$q$);
  perform sb.ok(v = 'OK:0', 'CROSS-TENANT: org B admin gets no row for org A (' || v || ')');
  v := sb.run_as(a_admin, $q$select count(*)::text from public.org_entitlements('10000000-0000-0000-0000-000000000002')$q$);
  perform sb.ok(v = 'OK:0', 'CROSS-TENANT: org A admin gets no row for org B (' || v || ')');
  v := sb.run_as(null, $q$select count(*)::text from public.org_entitlements('00000000-0000-0000-0000-000000000001')$q$);
  perform sb.ok(v like 'ERR:%permission denied%', 'anon cannot call org_entitlements (' || v || ')');
  v := sb.run_as(b_admin, $q$select count(*)::text from public.org_billing_access('00000000-0000-0000-0000-000000000001', now())$q$);
  perform sb.ok(v like 'ERR:%permission denied%', 'the internal org_billing_access is not callable by clients (' || v || ')');
  v := sb.run_as(op, $q$select count(*)::text from public.org_entitlements('10000000-0000-0000-0000-000000000002')$q$);
  perform sb.ok(v = 'OK:1', 'platform admin reads any org (' || v || ')');

  -- ---- clients cannot change billing state --------------------------------------
  v := sb.run_as(b_admin, $q$update public.subscriptions set status = 'active', billing_source = 'internal' where org_id = '10000000-0000-0000-0000-000000000002' returning status$q$);
  perform sb.ok(v like 'ERR:%' or v = 'OK:<null>', 'club admin cannot update its own subscription (' || v || ')');
  perform sb.ok((select billing_source = 'stripe' and status = 'canceled' from public.subscriptions where org_id = b), 'subscription unchanged after the attempt');
  v := sb.run_as(b_admin, $q$update public.platform_settings set value = 'false'::jsonb where key = 'billing_enforcement_enabled' returning key$q$);
  perform sb.ok(v like 'ERR:%' or v = 'OK:<null>', 'club admin cannot switch enforcement (' || v || ')');

  -- ---- platform_set_billing_source -----------------------------------------------
  v := sb.run_as(b_admin, $q$select public.platform_set_billing_source('10000000-0000-0000-0000-000000000002', 'internal')::text$q$);
  perform sb.ok(v like 'ERR:%FORBIDDEN%', 'club admin cannot make itself internal (' || v || ')');
  v := sb.run_as(op, $q$select public.platform_set_billing_source('10000000-0000-0000-0000-000000000002', 'manual')->>'billing_source'$q$);
  perform sb.ok(v = 'OK:manual', 'platform admin sets manual billing (' || v || ')');
  perform sb.ok(exists (select 1 from public.platform_audit_log where org_id = b and action = 'subscription.billing_source'), 'billing source change audit-logged');
  v := sb.run_as(op, $q$select public.platform_set_billing_source('10000000-0000-0000-0000-000000000002', 'bogus')::text$q$);
  perform sb.ok(v like 'ERR:%INVALID_SOURCE%', 'invalid billing source rejected');

  -- ---- webhook idempotency ledger ---------------------------------------------------
  insert into public.billing_events (id, type, payload) values ('evt_sb_1', 'invoice.payment_failed', '{}'::jsonb);
  begin
    insert into public.billing_events (id, type, payload) values ('evt_sb_1', 'invoice.payment_failed', '{}'::jsonb);
    perform sb.ok(false, 'the same Stripe event id is stored once');
  exception when unique_violation then
    perform sb.ok(true, 'the same Stripe event id is stored once (23505 -> the webhook acknowledges a duplicate)');
  end;
  v := sb.run_as(b_admin, $q$select count(*)::text from public.billing_events$q$);
  perform sb.ok(v in ('OK:0') or v like 'ERR:%', 'club admin cannot read the billing ledger (' || v || ')');
  v := sb.run_as(b_admin, $q$insert into public.billing_events (id, type) values ('evt_sb_forged', 'x') returning id$q$);
  perform sb.ok(v like 'ERR:%', 'club admin cannot forge a ledger row (' || v || ')');

  -- ---- console MRR -----------------------------------------------------------------
  update public.subscriptions set status = 'active', billing_source = 'stripe', billing_interval = 'month' where org_id = b;
  update public.subscriptions set status = 'active' where org_id = a;
  v := sb.run_as(op, $q$select string_agg(org_id::text || '=' || mrr::text || ':' || coalesce(access, '-'), ',' order by org_id) from public.platform_tenant_overview() where org_id in ('00000000-0000-0000-0000-000000000001', '10000000-0000-0000-0000-000000000002')$q$);
  perform sb.ok(v = 'OK:00000000-0000-0000-0000-000000000001=0:full,10000000-0000-0000-0000-000000000002=499.00:full',
                'console: internal org has no MRR, B counts list price (' || v || ')');
  v := sb.run_as(b_admin, $q$select count(*)::text from public.platform_tenant_overview()$q$);
  perform sb.ok(v like 'ERR:%FORBIDDEN%', 'console overview is platform-only (' || v || ')');
end $$;

-- is_demo is added by another wave-2 migration; simulate it here.
alter table public.organizations add column if not exists is_demo boolean not null default false;
update public.organizations set is_demo = true where id = '10000000-0000-0000-0000-000000000002';
do $$
declare v text;
begin
  v := sb.run_as('00000000-0000-0000-0000-00000000cb01', $q$select mrr::text || ':' || is_demo::text from public.platform_tenant_overview() where org_id = '10000000-0000-0000-0000-000000000002'$q$);
  perform sb.ok(v = 'OK:0:true', 'console: a demo org is excluded from MRR once organizations.is_demo exists (' || v || ')');
end $$;

select 'PASS — saas_billing suite completed';
