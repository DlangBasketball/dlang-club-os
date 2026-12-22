-- ============================================================================
-- Signup gate + platform leads hardening (migration 20250420109000)
--
--   A. platform_lead_submit: shared no-IP bucket (never skipped), per-IP
--      bucket unchanged, audit row without personal data.
--   B. The advisory lock: held by the submit transaction, and a concurrent
--      submit waits for it (dblink, second session).
--   C. Inbox RPCs (status, erase, signup switch): platform admins only;
--      club admins of ANY org (cross-tenant), coaches and anon are refused;
--      direct table writes are refused even for platform admins.
--   D. Purge: 12 months after close, 24 months if never closed.
--   E. Sport packs: suspended orgs cannot change or upgrade their packs.
--   F. provision_tenant has exactly one overload.
--
-- Fixtures (seed.sql): org A …0001 (admin …f1, coach …f3). Org B …0002
-- (seed_tenants.sql). SYNTHETIC DATA ONLY.
-- ============================================================================
\set ON_ERROR_STOP on
set client_min_messages = notice;

create schema slh;
grant usage on schema slh to authenticated, anon, service_role;

create function slh.ok(p_cond boolean, p_msg text) returns void language plpgsql as $$
begin
  raise notice '%', case when coalesce(p_cond, false) then 'PASS — ' else 'FAIL — ' end || p_msg;
end $$;

-- Run p_sql as user p (null = anon). Returns 'OK:<first column>' or 'ERR:<message>'.
create function slh.run_as(p uuid, p_sql text) returns text language plpgsql as $$
declare v_msg text; v_res text;
begin
  begin
    perform set_config('request.jwt.claim.sub', coalesce(p::text, ''), true);
    perform set_config('request.jwt.claim.role', case when p is null then 'anon' else 'authenticated' end, true);
    if p is null then execute 'set local role anon'; else execute 'set local role authenticated'; end if;
    execute p_sql into v_res;
    execute 'reset role';
    perform set_config('request.jwt.claim.sub', '', true);
    perform set_config('request.jwt.claim.role', '', true);
    return 'OK:' || coalesce(v_res, '<null>');
  exception when others then
    get stacked diagnostics v_msg = message_text;
    execute 'reset role';
    perform set_config('request.jwt.claim.sub', '', true);
    perform set_config('request.jwt.claim.role', '', true);
    return 'ERR:' || coalesce(v_msg, 'error');
  end;
end $$;

-- Run p_sql as the service role (server-only code paths).
create function slh.run_service(p_sql text) returns text language plpgsql as $$
declare v_msg text; v_res text;
begin
  begin
    perform set_config('request.jwt.claim.sub', '', true);
    perform set_config('request.jwt.claim.role', 'service_role', true);
    execute 'set local role service_role';
    execute p_sql into v_res;
    execute 'reset role';
    perform set_config('request.jwt.claim.role', '', true);
    return 'OK:' || coalesce(v_res, '<null>');
  exception when others then
    get stacked diagnostics v_msg = message_text;
    execute 'reset role';
    perform set_config('request.jwt.claim.role', '', true);
    return 'ERR:' || coalesce(v_msg, 'error');
  end;
end $$;
grant execute on all functions in schema slh to authenticated, anon, service_role;

-- ---------------------------------------------------------------------------
-- Fixtures
-- ---------------------------------------------------------------------------
insert into auth.users (id, email) values
  ('b3000000-0000-0000-0000-0000000000c1', 'slh-admin-b@example.test'),
  ('e3000000-0000-0000-0000-000000000001', 'slh-ops@example.test');
update public.profiles set org_id = '10000000-0000-0000-0000-000000000002', full_name = 'Synthetic Admin B'
 where id = 'b3000000-0000-0000-0000-0000000000c1';
insert into public.staff_roles (org_id, profile_id, role) values
  ('10000000-0000-0000-0000-000000000002', 'b3000000-0000-0000-0000-0000000000c1', 'admin');
insert into public.platform_admins (profile_id) values ('e3000000-0000-0000-0000-000000000001');
delete from public.platform_leads;

-- ===========================================================================
-- A. Submit: shared no-IP bucket, per-IP bucket, audit without personal data
-- ===========================================================================
do $$
declare v text; i int;
begin
  for i in 1..2 loop
    v := slh.run_service($q$select public.platform_lead_submit('Synthetic NoIp', 'noip@example.test', 'NoIp FC', true)::text$q$);
    perform slh.ok(v like 'OK:%' and v <> 'OK:<null>', 'no-IP submission ' || i || ' accepted (' || v || ')');
  end loop;
  v := slh.run_service($q$select public.platform_lead_submit('Synthetic NoIp', 'noip3@example.test', 'NoIp FC', true)::text$q$);
  perform slh.ok(v like '%RATE_LIMITED%', '3rd no-IP submission in 10 minutes refused: shared bucket (' || v || ')');
  v := slh.run_service($q$select public.platform_lead_submit('Synthetic NoIp', 'noip4@example.test', 'NoIp FC', true, p_ip_hash => '   ')::text$q$);
  perform slh.ok(v like '%RATE_LIMITED%', 'a blank IP hash counts as no IP (' || v || ')');
  perform slh.ok((select count(*) from public.platform_leads where ip_hash is null) = 2, 'only 2 no-IP rows stored');

  v := slh.run_service($q$select public.platform_lead_submit('Synthetic Ip', 'ip@example.test', 'Ip FC', true, p_ip_hash => 'hash-a')::text$q$);
  perform slh.ok(v like 'OK:%', 'a hashed IP is not affected by the no-IP bucket');
  for i in 1..2 loop
    v := slh.run_service($q$select public.platform_lead_submit('Synthetic Ip', 'ip@example.test', 'Ip FC', true, p_ip_hash => 'hash-a')::text$q$);
  end loop;
  v := slh.run_service($q$select public.platform_lead_submit('Synthetic Ip', 'ip@example.test', 'Ip FC', true, p_ip_hash => 'hash-a')::text$q$);
  perform slh.ok(v like '%RATE_LIMITED%', 'per-IP bucket still applies (' || v || ')');

  -- Older no-IP rows (outside 10 minutes, inside a day) still count for the daily cap.
  update public.platform_leads set created_at = now() - interval '2 hours' where ip_hash is null;
  insert into public.platform_leads (name, email, organization, consent_contact, created_at)
  select 'Synthetic Old', 'old@example.test', 'Old FC', true, now() - interval '3 hours' from generate_series(1, 3);
  v := slh.run_service($q$select public.platform_lead_submit('Synthetic NoIp', 'noip5@example.test', 'NoIp FC', true)::text$q$);
  perform slh.ok(v like '%RATE_LIMITED%', 'no-IP daily cap (5) applies (' || v || ')');
  -- Anonymised rows do not use up the bucket.
  update public.platform_leads set anonymised_at = now() where ip_hash is null;
  v := slh.run_service($q$select public.platform_lead_submit('Synthetic NoIp', 'noip6@example.test', 'NoIp FC', true)::text$q$);
  perform slh.ok(v like 'OK:%', 'anonymised rows are not counted in the no-IP bucket (' || v || ')');

  perform slh.ok(exists (select 1 from public.platform_audit_log where action = 'platform_lead.insert'), 'lead insert audited');
  perform slh.ok(not exists (select 1 from public.platform_audit_log where action like 'platform_lead.%'
                              and (details::text like '%example.test%' or details::text like '%Synthetic%' or details::text like '%hash-a%')),
                 'audit log holds no personal data');
end $$;

-- ===========================================================================
-- B. Advisory lock
-- ===========================================================================
do $$
declare v text; v_key bigint := hashtext('platform_lead_submit');
begin
  v := slh.run_service($q$select public.platform_lead_submit('Synthetic Lock', 'lock@example.test', 'Lock FC', true, p_ip_hash => 'hash-lock')::text$q$);
  perform slh.ok(v like 'OK:%', 'submit inside a transaction');
  perform slh.ok(exists (select 1 from pg_locks
                          where locktype = 'advisory' and pid = pg_backend_pid() and granted
                            and objsubid = 1
                            and ((classid::bigint << 32) | objid::bigint) = (v_key & x'FFFFFFFFFFFFFFFF'::bigint)),
                 'submit holds pg_advisory_xact_lock(hashtext(''platform_lead_submit'')) until commit');
end $$;

-- A second session cannot pass the count while another submission holds the lock.
do $$
declare v text; v_conn text := 'dbname=' || current_database() || ' user=postgres password=postgres host=localhost port=' || current_setting('port');
begin
  begin
    create extension if not exists dblink;
  exception when others then
    raise notice 'SKIP — dblink not available: %', sqlerrm;
    return;
  end;
  perform pg_advisory_xact_lock(hashtext('platform_lead_submit'));
  begin
    perform dblink_connect('slh_peer', v_conn);
  exception when others then
    raise notice 'SKIP — dblink cannot connect: %', sqlerrm;
    return;
  end;
  begin
    perform * from dblink('slh_peer', $r$
      set lock_timeout = '300ms';
      set request.jwt.claim.role = 'service_role';
      set role service_role;
      select public.platform_lead_submit('Synthetic Peer', 'peer@example.test', 'Peer FC', true, p_ip_hash => 'hash-peer')::text
    $r$) as t(id text);
    v := 'OK';
  exception when others then
    v := 'ERR:' || sqlerrm;
  end;
  perform dblink_disconnect('slh_peer');
  perform slh.ok(v like '%lock timeout%', 'a concurrent submit waits on the lock (' || v || ')');
  perform slh.ok(not exists (select 1 from public.platform_leads where ip_hash = 'hash-peer'), 'the blocked submit stored nothing');
end $$;

-- ===========================================================================
-- C. Inbox RPCs: platform admins only
-- ===========================================================================
do $$
declare v text; v_lead uuid; v_lead2 uuid;
  ops constant uuid := 'e3000000-0000-0000-0000-000000000001';
  admin_a constant uuid := '00000000-0000-0000-0000-0000000000f1';
  coach_a constant uuid := '00000000-0000-0000-0000-0000000000f3';
  admin_b constant uuid := 'b3000000-0000-0000-0000-0000000000c1';
begin
  select id into v_lead from public.platform_leads where ip_hash = 'hash-a' limit 1;
  select id into v_lead2 from public.platform_leads where ip_hash = 'hash-a' and id <> v_lead limit 1;

  -- Status
  v := slh.run_as(admin_a, format('select public.platform_lead_set_status(%L, %L)::text', v_lead, 'contacted'));
  perform slh.ok(v like '%FORBIDDEN%', 'club admin (org A) cannot set a lead status (' || v || ')');
  v := slh.run_as(admin_b, format('select public.platform_lead_set_status(%L, %L)::text', v_lead, 'contacted'));
  perform slh.ok(v like '%FORBIDDEN%', 'club admin (org B) cannot set a lead status (' || v || ')');
  v := slh.run_as(coach_a, format('select public.platform_lead_set_status(%L, %L)::text', v_lead, 'contacted'));
  perform slh.ok(v like '%FORBIDDEN%', 'coach cannot set a lead status');
  v := slh.run_as(null, format('select public.platform_lead_set_status(%L, %L)::text', v_lead, 'contacted'));
  perform slh.ok(v like 'ERR:%', 'anon cannot set a lead status');
  v := slh.run_service(format('select public.platform_lead_set_status(%L, %L)::text', v_lead, 'contacted'));
  perform slh.ok(v like '%FORBIDDEN%', 'service role without a platform admin cannot use the inbox RPC');
  perform slh.ok((select status from public.platform_leads where id = v_lead) = 'new', 'status unchanged after refusals');

  v := slh.run_as(ops, format('select public.platform_lead_set_status(%L, %L)::text', v_lead, 'contacted'));
  perform slh.ok(v like 'OK:%' and (select status from public.platform_leads where id = v_lead) = 'contacted', 'platform admin sets contacted');
  perform slh.ok((select handled_by from public.platform_leads where id = v_lead) = ops, 'handled_by recorded');
  v := slh.run_as(ops, format('select public.platform_lead_set_status(%L, %L)::text', v_lead, 'won'));
  perform slh.ok(v like '%INVALID_STATUS%', 'unknown status refused');
  v := slh.run_as(ops, format('select public.platform_lead_set_status(%L, %L)::text', gen_random_uuid(), 'closed'));
  perform slh.ok(v like '%NOT_FOUND%', 'unknown lead refused');
  v := slh.run_as(ops, format('select public.platform_lead_set_status(%L, %L)::text', v_lead, 'closed'));
  perform slh.ok((select closed_at is not null from public.platform_leads where id = v_lead), 'closing sets closed_at');
  v := slh.run_as(ops, format('select public.platform_lead_set_status(%L, %L)::text', v_lead, 'new'));
  perform slh.ok((select closed_at is null from public.platform_leads where id = v_lead), 'reopening clears closed_at');
  perform slh.ok(exists (select 1 from public.platform_audit_log where action = 'platform_lead.update' and actor_id = ops
                          and details->>'lead_id' = v_lead::text and details->>'new_status' = 'contacted'),
                 'status change audited with the actor');

  -- Direct writes are closed, even for platform admins
  v := slh.run_as(ops, format('update public.platform_leads set status = %L where id = %L returning id::text', 'closed', v_lead));
  perform slh.ok(v like 'ERR:%', 'platform admin cannot update the table directly (' || v || ')');
  v := slh.run_as(ops, format('delete from public.platform_leads where id = %L returning id::text', v_lead));
  perform slh.ok(v like 'ERR:%', 'platform admin cannot delete from the table directly');
  v := slh.run_as(admin_b, 'select count(*)::text from public.platform_leads');
  perform slh.ok(v = 'OK:0', 'club admin (org B) reads no leads');

  -- Erase: anonymise
  v := slh.run_as(admin_b, format('select public.platform_lead_erase(%L, %L)::text', v_lead, 'anonymise'));
  perform slh.ok(v like '%FORBIDDEN%', 'club admin (org B) cannot anonymise a lead');
  v := slh.run_as(admin_a, format('select public.platform_lead_erase(%L, %L)::text', v_lead, 'delete'));
  perform slh.ok(v like '%FORBIDDEN%', 'club admin (org A) cannot delete a lead');
  perform slh.ok(exists (select 1 from public.platform_leads where id = v_lead and name = 'Synthetic Ip'), 'lead intact after refusals');
  v := slh.run_as(ops, format('select public.platform_lead_erase(%L, %L)::text', v_lead, 'shred'));
  perform slh.ok(v like '%INVALID_MODE%', 'unknown erase mode refused');
  v := slh.run_as(ops, format('select public.platform_lead_erase(%L, %L)::text', v_lead, 'anonymise'));
  perform slh.ok(v like 'OK:%', 'platform admin anonymises (' || v || ')');
  perform slh.ok((select name = 'Erased' and email = 'erased@invalid.invalid' and phone is null and message is null
                         and ip_hash is null and anonymised_at is not null and organization = 'Ip FC'
                    from public.platform_leads where id = v_lead), 'personal fields cleared, club name kept');
  perform slh.ok(exists (select 1 from public.platform_audit_log where action = 'platform_lead.update' and actor_id = ops
                          and details->>'lead_id' = v_lead::text and (details->>'anonymised')::boolean),
                 'anonymisation audited');

  -- Erase: delete
  v := slh.run_as(ops, format('select public.platform_lead_erase(%L, %L)::text', v_lead2, 'delete'));
  perform slh.ok(v like 'OK:%' and not exists (select 1 from public.platform_leads where id = v_lead2), 'platform admin deletes a lead');
  perform slh.ok(exists (select 1 from public.platform_audit_log where action = 'platform_lead.delete' and actor_id = ops
                          and details->>'lead_id' = v_lead2::text), 'deletion audited');
  v := slh.run_as(ops, format('select public.platform_lead_erase(%L, %L)::text', v_lead2, 'delete'));
  perform slh.ok(v like '%NOT_FOUND%', 'deleting twice reports not found');

  -- Signup switch
  v := slh.run_as(admin_a, 'select public.platform_set_public_signup(true)::text');
  perform slh.ok(v like '%FORBIDDEN%', 'club admin cannot open signup');
  v := slh.run_as(admin_b, 'select public.platform_set_public_signup(true)::text');
  perform slh.ok(v like '%FORBIDDEN%' and not public.public_signup_enabled(), 'club admin (org B) cannot open signup');
  v := slh.run_as(null, 'select public.platform_set_public_signup(true)::text');
  perform slh.ok(v like 'ERR:%', 'anon cannot open signup');
  v := slh.run_as(ops, 'select public.platform_set_public_signup(true)::text');
  perform slh.ok(v = 'OK:true' and public.public_signup_enabled(), 'platform admin opens signup');
  perform slh.ok(exists (select 1 from public.platform_audit_log where action = 'platform_setting.update' and actor_id = ops
                          and details->>'key' = 'public_signup_enabled' and details->'new' = 'true'::jsonb), 'switch audited with the actor');
  v := slh.run_as(ops, 'select public.platform_set_public_signup(false)::text');
  perform slh.ok(v = 'OK:false' and not public.public_signup_enabled(), 'platform admin closes signup');
  v := slh.run_as(ops, 'select public.platform_set_public_signup(null)::text');
  perform slh.ok(v like '%INVALID_VALUE%', 'null refused');
end $$;

-- ===========================================================================
-- D. Purge
-- ===========================================================================
do $$
declare v text;
  ops constant uuid := 'e3000000-0000-0000-0000-000000000001';
  admin_a constant uuid := '00000000-0000-0000-0000-0000000000f1';
begin
  delete from public.platform_leads;
  insert into public.platform_leads (name, email, organization, consent_contact, status, created_at, closed_at, source) values
    ('Synthetic P1', 'p1@example.test', 'P FC', true, 'closed',    now() - interval '30 months', now() - interval '13 months', 'purge-closed-old'),
    ('Synthetic P2', 'p2@example.test', 'P FC', true, 'closed',    now() - interval '30 months', now() - interval '11 months', 'keep-closed-recent'),
    ('Synthetic P3', 'p3@example.test', 'P FC', true, 'new',       now() - interval '25 months', null,                         'purge-open-old'),
    ('Synthetic P4', 'p4@example.test', 'P FC', true, 'contacted', now() - interval '23 months', null,                         'keep-open-recent'),
    ('Synthetic P5', 'p5@example.test', 'P FC', true, 'qualified', now() - interval '1 day',     null,                         'keep-new');

  v := slh.run_as(admin_a, 'select public.platform_leads_purge()::text');
  perform slh.ok(v like '%FORBIDDEN%', 'club admin cannot purge (' || v || ')');
  v := slh.run_as(null, 'select public.platform_leads_purge()::text');
  perform slh.ok(v like 'ERR:%', 'anon cannot purge');
  perform slh.ok((select count(*) from public.platform_leads) = 5, 'nothing purged by refused callers');

  v := slh.run_service('select public.platform_leads_purge()::text');
  perform slh.ok(v = 'OK:2', 'service role (cron) purges 2 leads (' || v || ')');
  perform slh.ok((select string_agg(source, ',' order by source) from public.platform_leads) = 'keep-closed-recent,keep-new,keep-open-recent',
                 'closed > 12 months and never closed > 24 months removed, the rest kept');
  perform slh.ok(exists (select 1 from public.platform_audit_log where action = 'platform_lead.purge' and details->>'deleted' = '2'), 'purge audited');
  v := slh.run_as(ops, 'select public.platform_leads_purge()::text');
  perform slh.ok(v = 'OK:0', 'platform admin may run the purge (nothing left to purge)');
end $$;

-- ===========================================================================
-- E. Suspended orgs cannot change their sport packs
-- ===========================================================================
do $$
declare v text;
  admin_a constant uuid := '00000000-0000-0000-0000-0000000000f1';
  org_a constant uuid := '00000000-0000-0000-0000-000000000001';
begin
  update public.organizations set suspended_at = now(), suspended_reason = 'synthetic test' where id = org_a;
  v := slh.run_as(admin_a, $q$select public.set_org_sport_packs(array['basketball','football'], 'basketball')::text$q$);
  perform slh.ok(v like '%ORG_SUSPENDED%', 'suspended org: set_org_sport_packs refused (' || v || ')');
  v := slh.run_as(admin_a, $q$select public.upgrade_org_sport_pack('basketball')::text$q$);
  perform slh.ok(v like '%ORG_SUSPENDED%', 'suspended org: upgrade_org_sport_pack refused (' || v || ')');
  perform slh.ok(not exists (select 1 from public.org_sport_packs where org_id = org_a and pack_code = 'football'), 'selection unchanged');

  update public.organizations set suspended_at = null, suspended_reason = null where id = org_a;
  v := slh.run_as(admin_a, $q$select public.set_org_sport_packs(array['basketball','football'], 'basketball')->>'primary'$q$);
  perform slh.ok(v = 'OK:basketball', 'reactivated org saves again (' || v || ')');
  v := slh.run_as(admin_a, $q$select public.upgrade_org_sport_pack('basketball')::text$q$);
  perform slh.ok(v = 'OK:1', 'reactivated org can upgrade');
end $$;

-- ===========================================================================
-- F. provision_tenant has exactly one overload (rollout check)
-- ===========================================================================
do $$
begin
  perform slh.ok((select count(*) from pg_proc p join pg_namespace n on n.oid = p.pronamespace
                   where n.nspname = 'public' and p.proname = 'provision_tenant') = 1,
                 'provision_tenant has exactly one overload');
end $$;
