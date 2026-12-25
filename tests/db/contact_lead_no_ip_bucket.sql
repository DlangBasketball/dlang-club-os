-- ============================================================================
-- Club contact leads: shared no-IP bucket + advisory lock (migration
-- 20250420109100, security review SF-1)
--
--   A. Without an IP hash (null or blank) a request lands in ONE shared bucket
--      per club (3 per 10 minutes, 10 per day); it is never unlimited.
--   B. The bucket is per club (cross-tenant: org B is not affected by org A);
--      hashed IPs are not affected by the no-IP bucket; per-IP limits unchanged.
--   C. The advisory lock: held per club by the submit transaction; a
--      concurrent submit for the SAME club waits, another club does not.
--   D. Still server-only: anon, parents, coaches and admins (any org) cannot
--      call it; RLS on contact_leads unchanged (same-org admin only).
--
-- Fixtures (seed.sql): org A …0001 (admin …f1, finance …f2, coach …f3,
-- parent …f4). Org B …0002 (seed_tenants.sql). SYNTHETIC DATA ONLY.
-- ============================================================================
\set ON_ERROR_STOP on
set client_min_messages = notice;

create schema cnb;
grant usage on schema cnb to authenticated, anon, service_role;

create function cnb.ok(p_cond boolean, p_msg text) returns void language plpgsql as $$
begin
  raise notice '%', case when coalesce(p_cond, false) then 'PASS — ' else 'FAIL — ' end || p_msg;
end $$;

-- Run p_sql as user p (null = anon). Returns 'OK:<first column>' or 'ERR:<message>'.
create function cnb.run_as(p uuid, p_sql text) returns text language plpgsql as $$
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
create function cnb.run_service(p_sql text) returns text language plpgsql as $$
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

-- Submit one synthetic lead for org p_org with IP hash p_hash (null = none).
create function cnb.submit(p_org uuid, p_hash text, p_n int) returns text language sql as $$
  select cnb.run_service(format(
    'select public.contact_lead_submit(%L, %L, %L, null, %L, %L, true, %L, %L, %L)::text',
    p_org, 'Synthetic Lead ' || p_n, 'lead' || p_n || '@example.test', 'Synthetic question', 'camp', '/club', 'fr', p_hash));
$$;
grant execute on all functions in schema cnb to authenticated, anon, service_role;

insert into auth.users (id, email) values ('b4000000-0000-0000-0000-0000000000c1', 'cnb-admin-b@example.test');
update public.profiles set org_id = '10000000-0000-0000-0000-000000000002', full_name = 'Synthetic Admin B'
 where id = 'b4000000-0000-0000-0000-0000000000c1';
insert into public.staff_roles (org_id, profile_id, role) values
  ('10000000-0000-0000-0000-000000000002', 'b4000000-0000-0000-0000-0000000000c1', 'admin');
delete from public.contact_leads;

-- ===========================================================================
-- A + B. Shared no-IP bucket per club; per-IP buckets unchanged
-- ===========================================================================
do $$
declare v text; i int;
  org_a constant uuid := '00000000-0000-0000-0000-000000000001';
  org_b constant uuid := '10000000-0000-0000-0000-000000000002';
begin
  perform cnb.ok((public.contact_lead_limits() ->> 'no_ip_10min')::int = 3 and (public.contact_lead_limits() ->> 'no_ip_day')::int = 10
                 and (public.contact_lead_limits() ->> 'per_ip_10min')::int = 3 and (public.contact_lead_limits() ->> 'per_ip_day')::int = 10
                 and (public.contact_lead_limits() ->> 'per_org_hour')::int = 100, 'limits: per-IP unchanged, no-IP bucket 3 / 10 min, 10 / day');

  for i in 1..3 loop
    v := cnb.submit(org_a, null, i);
    perform cnb.ok(v like 'OK:%' and v <> 'OK:<null>', 'org A no-IP submission ' || i || ' accepted (' || v || ')');
  end loop;
  v := cnb.submit(org_a, null, 4);
  perform cnb.ok(v like '%RATE_LIMITED%', '4th no-IP submission in 10 minutes refused: shared bucket (' || v || ')');
  v := cnb.submit(org_a, '   ', 5);
  perform cnb.ok(v like '%RATE_LIMITED%', 'a blank IP hash counts as no IP (' || v || ')');
  perform cnb.ok((select count(*) from public.contact_leads where org_id = org_a and ip_hash is null) = 3, 'only 3 no-IP rows stored for org A');
  perform cnb.ok(not exists (select 1 from public.contact_leads where ip_hash is not null and btrim(ip_hash) = ''), 'no blank hash is ever stored');

  -- Cross-tenant: org B has its own bucket.
  v := cnb.submit(org_b, null, 6);
  perform cnb.ok(v like 'OK:%', 'org B no-IP bucket is separate from org A (' || v || ')');

  -- Hashed IPs are not affected by the no-IP bucket; per-IP limit still 3.
  for i in 1..3 loop
    v := cnb.submit(org_a, 'hash-cnb-1', 10 + i);
    perform cnb.ok(v like 'OK:%', 'hashed IP submission ' || i || ' accepted while the no-IP bucket is full');
  end loop;
  v := cnb.submit(org_a, 'hash-cnb-1', 14);
  perform cnb.ok(v like '%RATE_LIMITED%', 'per-IP bucket still applies (' || v || ')');
  v := cnb.submit(org_a, '  hash-cnb-1  ', 15);
  perform cnb.ok(v like '%RATE_LIMITED%', 'surrounding blanks do not create a new IP bucket (' || v || ')');

  -- Daily cap: no-IP rows older than 10 minutes but within a day still count.
  update public.contact_leads set created_at = now() - interval '2 hours' where org_id = org_a and ip_hash is null;
  insert into public.contact_leads (org_id, name, email, message, consent_contact, created_at)
  select org_a, 'Synthetic Old', 'old@example.test', 'Synthetic', true, now() - interval '3 hours' from generate_series(1, 7);
  v := cnb.submit(org_a, null, 20);
  perform cnb.ok(v like '%RATE_LIMITED%', 'no-IP daily cap (10) applies (' || v || ')');
  -- Older than a day: free again.
  update public.contact_leads set created_at = now() - interval '25 hours' where org_id = org_a and ip_hash is null;
  v := cnb.submit(org_a, null, 21);
  perform cnb.ok(v like 'OK:%', 'rows older than a day leave the bucket (' || v || ')');

  -- Club hourly cap still applies on the no-IP path.
  insert into public.contact_leads (org_id, name, email, message, consent_contact, ip_hash)
  select org_b, 'Synthetic Bulk', 'bulk@example.test', 'Synthetic', true, 'bulk-' || g from generate_series(1, 100) g;
  v := cnb.submit(org_b, null, 22);
  perform cnb.ok(v like '%RATE_LIMITED%', 'club hourly cap applies to no-IP requests (' || v || ')');
  delete from public.contact_leads where org_id = org_b and name = 'Synthetic Bulk';
end $$;

-- ===========================================================================
-- C. Advisory lock (per club)
-- ===========================================================================
do $$
declare v text; v_key bigint := hashtext('contact_lead_submit:00000000-0000-0000-0000-000000000001');
begin
  v := cnb.submit('00000000-0000-0000-0000-000000000001', 'hash-lock', 30);
  perform cnb.ok(v like 'OK:%', 'submit inside a transaction');
  perform cnb.ok(exists (select 1 from pg_locks
                          where locktype = 'advisory' and pid = pg_backend_pid() and granted
                            and objsubid = 1
                            and ((classid::bigint << 32) | objid::bigint) = (v_key & x'FFFFFFFFFFFFFFFF'::bigint)),
                 'submit holds pg_advisory_xact_lock(hashtext(''contact_lead_submit:<org>'')) until commit');
end $$;

do $$
declare v text; w text; v_conn text := 'dbname=' || current_database() || ' user=postgres password=postgres host=localhost port=' || current_setting('port');
begin
  begin
    create extension if not exists dblink;
  exception when others then
    raise notice 'SKIP — dblink not available: %', sqlerrm;
    return;
  end;
  perform pg_advisory_xact_lock(hashtext('contact_lead_submit:00000000-0000-0000-0000-000000000001'));
  begin
    perform dblink_connect('cnb_peer', v_conn);
  exception when others then
    raise notice 'SKIP — dblink cannot connect: %', sqlerrm;
    return;
  end;
  begin
    perform * from dblink('cnb_peer', $r$
      set lock_timeout = '300ms';
      set request.jwt.claim.role = 'service_role';
      set role service_role;
      select public.contact_lead_submit('00000000-0000-0000-0000-000000000001', 'Synthetic Peer', 'peer@example.test', null,
                                        'Synthetic', 'camp', true, null, null, 'hash-peer-a')::text
    $r$) as t(id text);
    v := 'OK';
  exception when others then
    v := 'ERR:' || sqlerrm;
  end;
  -- Another club is not blocked by org A's lock.
  begin
    perform * from dblink('cnb_peer', $r$
      set lock_timeout = '300ms';
      set request.jwt.claim.role = 'service_role';
      set role service_role;
      select public.contact_lead_submit('10000000-0000-0000-0000-000000000002', 'Synthetic Peer B', 'peerb@example.test', null,
                                        'Synthetic', 'camp', true, null, null, 'hash-peer-b')::text
    $r$) as t(id text);
    w := 'OK';
  exception when others then
    w := 'ERR:' || sqlerrm;
  end;
  perform dblink_disconnect('cnb_peer');
  perform cnb.ok(v like '%lock timeout%', 'a concurrent submit for the same club waits on the lock (' || v || ')');
  perform cnb.ok(not exists (select 1 from public.contact_leads where ip_hash = 'hash-peer-a'), 'the blocked submit stored nothing');
  perform cnb.ok(w = 'OK', 'a submit for another club is not blocked by the lock (' || w || ')');
end $$;

-- ===========================================================================
-- D. Server-only; RLS unchanged
-- ===========================================================================
do $$
declare v text;
  admin_a constant uuid := '00000000-0000-0000-0000-0000000000f1';
  coach_a constant uuid := '00000000-0000-0000-0000-0000000000f3';
  parent_a constant uuid := '00000000-0000-0000-0000-0000000000f4';
  admin_b constant uuid := 'b4000000-0000-0000-0000-0000000000c1';
  q constant text := $q$select public.contact_lead_submit('00000000-0000-0000-0000-000000000001', 'X', 'x@example.test', null, 'Synthetic', 'camp', true)::text$q$;
begin
  v := cnb.run_as(null, q);
  perform cnb.ok(v like 'ERR:%', 'anon cannot call contact_lead_submit (' || v || ')');
  v := cnb.run_as(parent_a, q);
  perform cnb.ok(v like 'ERR:%', 'parent cannot call contact_lead_submit');
  v := cnb.run_as(coach_a, q);
  perform cnb.ok(v like 'ERR:%', 'coach cannot call contact_lead_submit');
  v := cnb.run_as(admin_a, q);
  perform cnb.ok(v like 'ERR:%', 'same-org admin cannot call contact_lead_submit (server only)');
  v := cnb.run_as(admin_b, q);
  perform cnb.ok(v like 'ERR:%', 'other-org admin cannot call contact_lead_submit');
  perform cnb.ok(not has_function_privilege('anon', 'public.contact_lead_submit(uuid, text, text, text, text, text, boolean, text, text, text, uuid)', 'execute')
                 and not has_function_privilege('authenticated', 'public.contact_lead_submit(uuid, text, text, text, text, text, boolean, text, text, text, uuid)', 'execute')
                 and has_function_privilege('service_role', 'public.contact_lead_submit(uuid, text, text, text, text, text, boolean, text, text, text, uuid)', 'execute'),
                 'grants: service role only');
  perform cnb.ok((select count(*) from pg_proc where proname = 'contact_lead_submit' and pronamespace = 'public'::regnamespace) = 1,
                 'contact_lead_submit has exactly one overload');
  perform cnb.ok((select prosecdef and proconfig @> array['search_path=public'] from pg_proc
                   where proname = 'contact_lead_submit' and pronamespace = 'public'::regnamespace), 'security definer with a fixed search_path');

  v := cnb.run_as(admin_a, $q$select (count(*) filter (where org_id <> '00000000-0000-0000-0000-000000000001'))::text || '/' || count(*)::text from public.contact_leads$q$);
  perform cnb.ok(v like 'OK:0/%' and v <> 'OK:0/0', 'admin A sees org A leads only (' || v || ')');
  v := cnb.run_as(admin_b, $q$select count(*)::text from public.contact_leads where org_id = '00000000-0000-0000-0000-000000000001'$q$);
  perform cnb.ok(v = 'OK:0', 'admin B cannot see org A leads (cross-tenant)');
  v := cnb.run_as(coach_a, $q$select count(*)::text from public.contact_leads$q$);
  perform cnb.ok(v = 'OK:0', 'coach does not see leads (wrong role)');
  v := cnb.run_as(parent_a, $q$select count(*)::text from public.contact_leads$q$);
  perform cnb.ok(v = 'OK:0', 'parent does not see leads (wrong role)');
end $$;
