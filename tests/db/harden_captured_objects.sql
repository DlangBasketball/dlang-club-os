-- ============================================================================
-- SEC-03 hardening of the production-only objects captured in 108400
-- (migration 20250420108800_harden_captured_objects.sql)
--
--   G. Grants: anon has no privilege on the 10 captured tables and is refused
--      at the table; authenticated has no TRUNCATE / REFERENCES / TRIGGER.
--   P. Restrictive platform_tenant_isolation + platform_suspension_guard exist
--      on the 10 tables.
--   S. Suspended org: its own admin reads 0 rows and cannot write.
--   X. Cross-tenant: ride_on_roster() and growth_notes_shared() answer false
--      for another club's team / athlete (true for the own club and the
--      service role).
--   F. player_min_ride_age / player_self_booking_min_age: not callable by
--      signed-in users; definer callers still work. Trigger functions: no
--      anon/authenticated EXECUTE, and the trigger still fires.
--   H. my_*_ids(): no policy applies them to anon/public; anon has no EXECUTE;
--      anonymous reads of the tables using them do not fail on the function.
--   A. Audit: growth_notes insert / update writes audit rows (note redacted).
--   R. player_self_join(): 5 calls per hour per user, the 6th is RATE_LIMITED.
--   I. Second apply of the migration changes nothing.
--
-- Fixtures: synthetic only (ids ...0f...). Every assertion prints PASS/FAIL.
-- ============================================================================
\set ON_ERROR_STOP on
set client_min_messages = notice;

create schema hco;
grant usage on schema hco to authenticated, anon, service_role;

create function hco.ok(p_cond boolean, p_msg text) returns void language plpgsql as $$
begin
  raise notice '%', case when coalesce(p_cond, false) then 'PASS — ' else 'FAIL — ' end || p_msg;
end $$;
-- Run p_sql as user p (anon when null) and return 'OK:<value>' or 'ERR:<message>'.
create function hco.run_as(p uuid, p_sql text) returns text language plpgsql as $$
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
grant execute on all functions in schema hco to authenticated, anon, service_role;

create table hco.tables (t text primary key);
insert into hco.tables values
  ('attendance_sheet_reminders'), ('growth_months'), ('growth_notes'), ('member_offers'), ('player_badges'),
  ('problem_reports'), ('ride_passengers'), ('ride_vehicles'), ('session_pulses'), ('skill_tags');

-- ===========================================================================
-- G. Grants
-- ===========================================================================
select hco.ok(not has_table_privilege('anon', 'public.' || t, p), 'anon has no ' || p || ' on ' || t)
  from hco.tables, unnest(array['select', 'insert', 'update', 'delete', 'truncate', 'references', 'trigger']) p
 order by t, p;
select hco.ok(not has_table_privilege('authenticated', 'public.' || t, p), 'authenticated has no ' || p || ' on ' || t)
  from hco.tables, unnest(array['truncate', 'references', 'trigger']) p
 order by t, p;
-- What authenticated keeps is unchanged (RLS decides): select on all 10.
select hco.ok(has_table_privilege('authenticated', 'public.' || t, 'select'), 'authenticated keeps select on ' || t)
  from hco.tables order by t;
select hco.ok(has_table_privilege('service_role', 'public.' || t, 'select,insert,update,delete'), 'service_role keeps DML on ' || t)
  from hco.tables order by t;
do $$
declare r record; v text;
begin
  for r in select t from hco.tables order by t loop
    v := hco.run_as(null, format('select count(*)::text from public.%I', r.t));
    perform hco.ok(v like 'ERR:permission denied for table%', r.t || ': anon select is refused at the table — ' || v);
  end loop;
end $$;

-- ===========================================================================
-- P. Restrictive policies
-- ===========================================================================
select hco.ok(exists (select 1 from pg_policies p
                       where p.schemaname = 'public' and p.tablename = t and p.policyname = 'platform_tenant_isolation'
                         and p.permissive = 'RESTRICTIVE' and p.cmd = 'ALL'
                         and p.qual like '%current_org_id()%' and p.with_check like '%current_org_id()%'),
              t || ': restrictive platform_tenant_isolation present')
  from hco.tables order by t;
select hco.ok(exists (select 1 from pg_policies p
                       where p.schemaname = 'public' and p.tablename = t and p.policyname = 'platform_suspension_guard'
                         and p.permissive = 'RESTRICTIVE' and p.cmd = 'ALL'
                         and p.qual like '%suspended_org_ids()%' and p.with_check like '%suspended_org_ids()%'),
              t || ': restrictive platform_suspension_guard present')
  from hco.tables order by t;

-- ===========================================================================
-- Fixtures: two synthetic clubs
-- ===========================================================================
insert into public.organizations (id, name, slug) values
  ('00000000-0000-0000-0000-00000000f0a0', 'HCO Synthetic Club A', 'hco-synthetic-a'),
  ('00000000-0000-0000-0000-00000000f0b0', 'HCO Synthetic Club B', 'hco-synthetic-b');
insert into auth.users (id, email) values
  ('00000000-0000-0000-0000-00000000f0a1', 'hco-admin-a@example.test'),
  ('00000000-0000-0000-0000-00000000f0b1', 'hco-admin-b@example.test'),
  ('00000000-0000-0000-0000-00000000f0c1', 'hco-player-c@example.test');
update public.profiles set org_id = '00000000-0000-0000-0000-00000000f0a0' where id = '00000000-0000-0000-0000-00000000f0a1';
update public.profiles set org_id = '00000000-0000-0000-0000-00000000f0b0' where id = '00000000-0000-0000-0000-00000000f0b1';
insert into public.staff_roles (org_id, profile_id, role) values
  ('00000000-0000-0000-0000-00000000f0a0', '00000000-0000-0000-0000-00000000f0a1', 'admin'),
  ('00000000-0000-0000-0000-00000000f0b0', '00000000-0000-0000-0000-00000000f0b1', 'admin');

insert into public.families (id, org_id, name) values
  ('00000000-0000-0000-0000-00000000f0af', '00000000-0000-0000-0000-00000000f0a0', 'HCO Family A');
insert into public.athletes (id, org_id, family_id, first_name, last_name, dob) values
  ('00000000-0000-0000-0000-00000000f0aa', '00000000-0000-0000-0000-00000000f0a0', '00000000-0000-0000-0000-00000000f0af',
   'Synthetic', 'Player', current_date - interval '13 years');
insert into public.teams (id, org_id, name) values
  ('00000000-0000-0000-0000-00000000f0a7', '00000000-0000-0000-0000-00000000f0a0', 'HCO Team A');
insert into public.team_memberships (org_id, team_id, athlete_id) values
  ('00000000-0000-0000-0000-00000000f0a0', '00000000-0000-0000-0000-00000000f0a7', '00000000-0000-0000-0000-00000000f0aa');

insert into public.skill_tags (org_id, code, category) values
  ('00000000-0000-0000-0000-00000000f0a0', 'hco_tag_a', 'offense'),
  ('00000000-0000-0000-0000-00000000f0b0', 'hco_tag_b', 'defense');
insert into public.problem_reports (org_id, reporter_id, app, page_path, message) values
  ('00000000-0000-0000-0000-00000000f0a0', '00000000-0000-0000-0000-00000000f0a1', 'admin', '/admin', 'Synthetic report A');
insert into public.member_offers (org_id, kind, title, booking_url) values
  ('00000000-0000-0000-0000-00000000f0a0', 'camp', '{"en":"Synthetic camp A"}', 'https://example.test/a');

-- ===========================================================================
-- S. Suspended org
-- ===========================================================================
do $$
declare
  a uuid := '00000000-0000-0000-0000-00000000f0a1';
  org_a text := '00000000-0000-0000-0000-00000000f0a0';
  t text; r text;
begin
  foreach t in array array['skill_tags', 'problem_reports', 'member_offers'] loop
    r := hco.run_as(a, format('select count(*)::text from public.%I', t));
    perform hco.ok(r = 'OK:1', t || ': club A admin reads its row while active — ' || r);
  end loop;

  update public.organizations set suspended_at = now() where id = org_a::uuid;

  foreach t in array array['skill_tags', 'problem_reports', 'member_offers'] loop
    r := hco.run_as(a, format('select count(*)::text from public.%I', t));
    perform hco.ok(r = 'OK:0', t || ': suspended club A admin reads 0 rows — ' || r);
    r := hco.run_as(a, format('with u as (update public.%I set updated_at = now() returning 1) select count(*)::text from u', t));
    perform hco.ok(r = 'OK:0' or r like 'ERR:%', t || ': suspended club A admin updates 0 rows — ' || r);
  end loop;
  r := hco.run_as(a, format($q$with i as (insert into public.skill_tags (org_id, code, category) values (%L, 'hco_susp', 'offense') returning 1) select count(*)::text from i$q$, org_a));
  perform hco.ok(r like 'ERR:%', 'skill_tags: suspended club A admin cannot insert — ' || r);
  r := hco.run_as(a, format($q$with i as (insert into public.problem_reports (org_id, reporter_id, app, page_path, message) values (%L, %L, 'admin', '/x', 'Synthetic') returning 1) select count(*)::text from i$q$, org_a, a));
  perform hco.ok(r like 'ERR:%', 'problem_reports: suspended club A admin cannot insert — ' || r);

  update public.organizations set suspended_at = null where id = org_a::uuid;
  r := hco.run_as(a, 'select count(*)::text from public.skill_tags');
  perform hco.ok(r = 'OK:1', 'skill_tags: club A admin reads again after reactivation — ' || r);
end $$;

-- ===========================================================================
-- X. Cross-tenant: ride_on_roster / growth_notes_shared
-- ===========================================================================
update public.athletes set share_self_eval = true where id = '00000000-0000-0000-0000-00000000f0aa';
do $$
declare
  a uuid := '00000000-0000-0000-0000-00000000f0a1';
  b uuid := '00000000-0000-0000-0000-00000000f0b1';
  q_roster text := $q$select public.ride_on_roster('00000000-0000-0000-0000-00000000f0a7', '00000000-0000-0000-0000-00000000f0aa')::text$q$;
  q_shared text := $q$select public.growth_notes_shared('00000000-0000-0000-0000-00000000f0aa')::text$q$;
  r text;
begin
  r := hco.run_as(a, q_roster);
  perform hco.ok(r = 'OK:true', 'ride_on_roster: club A user sees its own roster — ' || r);
  r := hco.run_as(b, q_roster);
  perform hco.ok(r = 'OK:false', 'ride_on_roster: club B user gets false for a club A team — ' || r);
  r := hco.run_as(null, q_roster);
  perform hco.ok(r like 'ERR:permission denied%', 'ride_on_roster: anon cannot call it — ' || r);

  r := hco.run_as(a, q_shared);
  perform hco.ok(r = 'OK:true', 'growth_notes_shared: club A user gets the club A answer — ' || r);
  r := hco.run_as(b, q_shared);
  perform hco.ok(r = 'OK:false', 'growth_notes_shared: club B user gets false for a club A athlete — ' || r);
  r := hco.run_as(null, q_shared);
  perform hco.ok(r like 'ERR:permission denied%', 'growth_notes_shared: anon cannot call it — ' || r);
end $$;
-- Service role (no user, role postgres here) keeps the unscoped answer.
select hco.ok(public.ride_on_roster('00000000-0000-0000-0000-00000000f0a7', '00000000-0000-0000-0000-00000000f0aa'),
              'ride_on_roster: service caller still sees the roster');
select hco.ok(public.growth_notes_shared('00000000-0000-0000-0000-00000000f0aa'),
              'growth_notes_shared: service caller still gets the answer');
do $$
declare r text;
begin
  perform set_config('request.jwt.claim.sub', '', true);
  set local role service_role;
  r := public.ride_on_roster('00000000-0000-0000-0000-00000000f0a7', '00000000-0000-0000-0000-00000000f0aa')::text
       || '/' || public.growth_notes_shared('00000000-0000-0000-0000-00000000f0aa')::text;
  reset role;
  perform hco.ok(r = 'true/true', 'service_role keeps the unscoped answer of both lookups — ' || r);
end $$;

-- ===========================================================================
-- F. Org-setting lookups and trigger functions
-- ===========================================================================
select hco.ok(not has_function_privilege(r, 'public.' || f, 'execute'), r || ' cannot execute ' || f)
  from unnest(array['player_min_ride_age(uuid)', 'player_self_booking_min_age(uuid)']) f,
       unnest(array['anon', 'authenticated']) r;
select hco.ok(has_function_privilege('service_role', 'public.' || f, 'execute'), 'service_role can execute ' || f)
  from unnest(array['player_min_ride_age(uuid)', 'player_self_booking_min_age(uuid)']) f;
do $$
declare r text;
begin
  r := hco.run_as('00000000-0000-0000-0000-00000000f0b1',
                  $q$select public.player_min_ride_age('00000000-0000-0000-0000-00000000f0a0')::text$q$);
  perform hco.ok(r like 'ERR:permission denied%', 'club B user cannot read club A min ride age directly — ' || r);
  -- The definer caller still evaluates it (runs as the owner).
  r := hco.run_as('00000000-0000-0000-0000-00000000f0a1',
                  $q$select public.player_can_ride_alone('00000000-0000-0000-0000-00000000f0aa')::text$q$);
  perform hco.ok(r = 'OK:false', 'player_can_ride_alone (definer caller of player_min_ride_age) still works — ' || r);
end $$;

select hco.ok(not has_function_privilege(r, 'public.' || f, 'execute'), r || ' cannot execute trigger function ' || f)
  from unnest(array['member_offers_check_program()', 'program_applications_team_rules()', 'ride_rsvp_guard()',
                    'ride_rsvp_release()', 'ta_reply_to_absence()', 'billing_link_activity_trigger()']) f,
       unnest(array['anon', 'authenticated']) r;
-- The trigger still fires for a signed-in admin without EXECUTE.
insert into public.programs (id, org_id, name, slug, kind)
values ('00000000-0000-0000-0000-00000000f0bb', '00000000-0000-0000-0000-00000000f0b0', 'HCO Program B', 'hco-program-b', 'camp');
do $$
declare r text;
begin
  r := hco.run_as('00000000-0000-0000-0000-00000000f0a1', $q$
    with i as (insert into public.member_offers (org_id, kind, title, booking_url, program_id)
               values ('00000000-0000-0000-0000-00000000f0a0', 'camp', '{"en":"hop"}', 'https://example.test/h',
                       '00000000-0000-0000-0000-00000000f0bb') returning 1)
    select count(*)::text from i$q$);
  perform hco.ok(r like 'ERR:CROSS_ORG_REFERENCE%', 'member_offers_check_program trigger still fires without EXECUTE — ' || r);
end $$;

-- ===========================================================================
-- H. my_*_ids() helpers
-- ===========================================================================
select hco.ok(not exists (select 1 from pg_policies
                           where (coalesce(qual, '') || ' ' || coalesce(with_check, '')) ~ 'my_[a-z_]+_ids\('
                             and roles && array['public', 'anon']::name[]),
              'no policy applies a my_*_ids() helper to anon/public');
select hco.ok((select count(*) from pg_policies
                where schemaname = 'public' and roles = array['authenticated']::name[]
                  and (coalesce(qual, '') || ' ' || coalesce(with_check, '')) ~ 'my_[a-z_]+_ids\(') >= 106,
              'the 99 re-scoped + 7 existing helper policies apply to authenticated');
select hco.ok(not has_function_privilege('anon', 'public.' || s, 'execute')
              and has_function_privilege('authenticated', 'public.' || s, 'execute')
              and has_function_privilege('service_role', 'public.' || s, 'execute'),
              'anon cannot execute ' || s || ', authenticated and service_role can')
  from unnest(array['my_coach_program_ids()', 'my_coach_team_ids()', 'my_coached_athlete_ids()',
                    'my_guarded_athlete_ids()', 'my_guarded_family_ids()', 'my_guardian_program_ids()',
                    'my_guardian_team_ids()', 'my_linked_athlete_ids(text)', 'my_readable_event_ids()',
                    'my_viewer_session_ids()']) s;
-- Anonymous reads of tables whose policies use the helpers never reach a
-- my_*_ids() helper: 0 rows, or an error that is NOT about those helpers (the
-- CI stub has no Supabase default EXECUTE grants, so some other RLS helpers
-- are refused to anon here exactly as before this migration).
do $$
declare r record; v text;
begin
  for r in
    select distinct tablename from pg_policies
     where schemaname = 'public' and (coalesce(qual, '') || ' ' || coalesce(with_check, '')) ~ 'my_[a-z_]+_ids\('
     order by tablename
  loop
    v := hco.run_as(null, format('select count(*)::text from public.%I', r.tablename));
    perform hco.ok(v = 'OK:0' or (v like 'ERR:%' and v !~ 'my_[a-z_]+_ids'),
                   r.tablename || ': anon read gives no row and never hits a my_*_ids() helper — ' || v);
  end loop;
end $$;

-- ===========================================================================
-- A. Audit trail on growth_notes
-- ===========================================================================
insert into public.growth_months (id, org_id, athlete_id, month)
values ('00000000-0000-0000-0000-00000000f0d1', '00000000-0000-0000-0000-00000000f0a0',
        '00000000-0000-0000-0000-00000000f0aa', date_trunc('month', current_date)::date);
select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-00000000f0a1', false);
insert into public.growth_notes (month_id, org_id, athlete_id, note)
values ('00000000-0000-0000-0000-00000000f0d1', '00000000-0000-0000-0000-00000000f0a0',
        '00000000-0000-0000-0000-00000000f0aa', 'Synthetic coach note');
update public.growth_notes set note = 'Synthetic coach note, edited' where month_id = '00000000-0000-0000-0000-00000000f0d1';
select set_config('request.jwt.claim.sub', '', false);
select hco.ok(exists (select 1 from public.audit_logs
                       where target_table = 'growth_notes' and action = 'INSERT'
                         and org_id = '00000000-0000-0000-0000-00000000f0a0'
                         and actor_id = '00000000-0000-0000-0000-00000000f0a1'
                         and new_data->>'month_id' = '00000000-0000-0000-0000-00000000f0d1'),
              'growth_notes insert writes an audit row (org, actor, month)');
select hco.ok((select new_data->>'note' from public.audit_logs
                where target_table = 'growth_notes' and action = 'INSERT'
                  and new_data->>'month_id' = '00000000-0000-0000-0000-00000000f0d1') = '[redacted]',
              'growth_notes audit row carries no note text');
select hco.ok(exists (select 1 from public.audit_logs
                       where target_table = 'growth_notes' and action = 'UPDATE'
                         and new_data->>'month_id' = '00000000-0000-0000-0000-00000000f0d1'
                         and new_data->'_changed_sensitive' ? 'note'
                         and old_data->>'note' = '[redacted]' and new_data->>'note' = '[redacted]'),
              'growth_notes update is audited as a sensitive change, text redacted');
select hco.ok(exists (select 1 from public.audit_logs
                       where target_table = 'growth_months' and action = 'INSERT'
                         and target_id = '00000000-0000-0000-0000-00000000f0d1'),
              'growth_months insert writes an audit row');
select hco.ok(exists (select 1 from pg_trigger
                       where tgrelid = ('public.' || t)::regclass and not tgisinternal
                         and tgfoid = 'public.audit_trigger()'::regprocedure),
              t || ' has the audit trigger')
  from unnest(array['growth_notes', 'growth_months', 'session_pulses', 'player_badges', 'problem_reports']) t;

-- ===========================================================================
-- R. player_self_join rate limit
-- ===========================================================================
do $$
declare
  c uuid := '00000000-0000-0000-0000-00000000f0c1';
  q text := format($q$select public.player_self_join('hco-synthetic-a', %L::jsonb)::text$q$, jsonb_build_object(
    'first_name', 'Synthetic', 'last_name', 'Selfjoin', 'gender', 'female',
    'dob', (current_date - interval '14 years')::date::text,
    'guardian_name', 'Synthetic Guardian', 'guardian_email', 'hco-guardian@example.test'));
  r text; i int;
begin
  for i in 1..5 loop
    r := hco.run_as(c, q);
    perform hco.ok(r like 'OK:%"ok": true%', 'player_self_join call ' || i || ' of 5 within the hour succeeds — ' || left(r, 120));
  end loop;
  r := hco.run_as(c, q);
  perform hco.ok(r = 'ERR:RATE_LIMITED', 'player_self_join call 6 within the hour is RATE_LIMITED — ' || r);
  perform hco.ok((select count(*) from public.audit_logs where actor_id = c and action = 'participant.self_join') = 5,
                 'exactly 5 self-join audit rows written');
  -- Older calls fall out of the window.
  update public.audit_logs set created_at = now() - interval '61 minutes'
   where actor_id = c and action = 'participant.self_join';
  r := hco.run_as(c, q);
  perform hco.ok(r like 'OK:%"ok": true%', 'player_self_join works again after the hour — ' || left(r, 120));
  -- The limit is per user: another user is not affected by C's calls.
  r := hco.run_as('00000000-0000-0000-0000-00000000f0a1', q);
  perform hco.ok(r not like '%RATE_LIMITED%', 'another user is not rate limited by C — ' || r);
end $$;

-- ===========================================================================
-- I. Second apply is a no-op
-- ===========================================================================
create temp table hco_before as
  select 'policy' k, schemaname || '.' || tablename || '.' || policyname n,
         md5(permissive || roles::text || cmd || coalesce(qual, '') || '|' || coalesce(with_check, '')) h
    from pg_policies
  union all
  select 'function', p.oid::regprocedure::text, md5(p.prosrc || coalesce(p.proacl::text, ''))
    from pg_proc p where p.pronamespace = 'public'::regnamespace
  union all
  select 'table', c.relname, md5(coalesce(c.relacl::text, ''))
    from pg_class c where c.relnamespace = 'public'::regnamespace and c.relkind = 'r'
  union all
  select 'trigger', tgrelid::regclass::text || '.' || tgname, md5(pg_get_triggerdef(oid))
    from pg_trigger where not tgisinternal;
\i supabase/migrations/20250420108800_harden_captured_objects.sql
set client_min_messages = notice;
create temp table hco_after as
  select 'policy' k, schemaname || '.' || tablename || '.' || policyname n,
         md5(permissive || roles::text || cmd || coalesce(qual, '') || '|' || coalesce(with_check, '')) h
    from pg_policies
  union all
  select 'function', p.oid::regprocedure::text, md5(p.prosrc || coalesce(p.proacl::text, ''))
    from pg_proc p where p.pronamespace = 'public'::regnamespace
  union all
  select 'table', c.relname, md5(coalesce(c.relacl::text, ''))
    from pg_class c where c.relnamespace = 'public'::regnamespace and c.relkind = 'r'
  union all
  select 'trigger', tgrelid::regclass::text || '.' || tgname, md5(pg_get_triggerdef(oid))
    from pg_trigger where not tgisinternal;
select hco.ok(not exists ((select * from hco_before except select * from hco_after)
                          union all
                          (select * from hco_after except select * from hco_before)),
              'second apply of the migration changes no policy, function, grant or trigger');
