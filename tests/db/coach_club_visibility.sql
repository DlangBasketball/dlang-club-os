-- ============================================================================
-- Coaches see the club's team schedules (migration 20250420107600)
--
--   V. Default: any coach sees every team's events.
--   H. Head coaches keep the club view even when switched off.
--   A. Admin switches an assistant off: own team + covered events + club-wide
--      events only. Switched back on: everything again.
--   R. Only admins can flip the switch; it is audited.
--   P. Parents unchanged: only their child's team.
--   X. Isolation: another club's admin cannot flip it or see the events.
-- SYNTHETIC DATA ONLY (ids …c9…). Every assertion prints PASS/FAIL.
-- ============================================================================
\set ON_ERROR_STOP on
set client_min_messages = notice;

create schema cv;
grant usage on schema cv to authenticated, anon, service_role;
create function cv.ok(p_cond boolean, p_msg text) returns void language plpgsql as $$
begin
  raise notice '%', case when coalesce(p_cond, false) then 'PASS — ' else 'FAIL — ' end || p_msg;
end $$;
create function cv.run_as(p uuid, p_sql text) returns text language plpgsql as $$
declare v_msg text; v_res text;
begin
  begin
    perform set_config('request.jwt.claim.sub', coalesce(p::text, ''), true);
    execute 'set local role authenticated';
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
-- Event ids a user can read, sorted, as text.
create function cv.seen(p uuid) returns text language sql as $$
  select cv.run_as(p, $q$select coalesce(string_agg(right(id::text, 2), ',' order by id), '') from public.events where id::text like '00000000-0000-0000-0000-0000000c9e%'$q$);
$$;
grant execute on all functions in schema cv to authenticated, anon, service_role;

-- People: admin …f1 (seed). Head coach HK (team T1), assistant AK (team T2,
-- assistant), parent P (child on T1). Org B admin BB.
insert into auth.users (id, email) values
  ('00000000-0000-0000-0000-0000000c9001', 'cv-head@example.test'), ('00000000-0000-0000-0000-0000000c9002', 'cv-asst@example.test'),
  ('00000000-0000-0000-0000-0000000c9003', 'cv-parent@example.test'), ('b0000000-0000-0000-0000-0000000c90bb', 'cv-admin-b@example.test');
update public.profiles set org_id = '00000000-0000-0000-0000-000000000001' where id in ('00000000-0000-0000-0000-0000000c9001', '00000000-0000-0000-0000-0000000c9002', '00000000-0000-0000-0000-0000000c9003');
update public.profiles set org_id = '10000000-0000-0000-0000-000000000002' where id = 'b0000000-0000-0000-0000-0000000c90bb';
insert into public.staff_roles (org_id, profile_id, role) values
  ('00000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-0000000c9001', 'coach'),
  ('00000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-0000000c9002', 'coach'),
  ('00000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-0000000c9003', 'parent'),
  ('10000000-0000-0000-0000-000000000002', 'b0000000-0000-0000-0000-0000000c90bb', 'admin');
insert into public.coaches (id, org_id, display_name, profile_id) values
  ('00000000-0000-0000-0000-0000000c9c01', '00000000-0000-0000-0000-000000000001', 'Synthetic CV Head', '00000000-0000-0000-0000-0000000c9001'),
  ('00000000-0000-0000-0000-0000000c9c02', '00000000-0000-0000-0000-000000000001', 'Synthetic CV Assistant', '00000000-0000-0000-0000-0000000c9002');
insert into public.teams (id, org_id, name, sport, age_group) values
  ('00000000-0000-0000-0000-0000000c9d01', '00000000-0000-0000-0000-000000000001', 'CV Team 1', 'basketball', 'U12'),
  ('00000000-0000-0000-0000-0000000c9d02', '00000000-0000-0000-0000-000000000001', 'CV Team 2', 'basketball', 'U14'),
  ('00000000-0000-0000-0000-0000000c9d03', '00000000-0000-0000-0000-000000000001', 'CV Team 3', 'basketball', 'U16');
insert into public.team_coaches (team_id, coach_id, org_id, role) values
  ('00000000-0000-0000-0000-0000000c9d01', '00000000-0000-0000-0000-0000000c9c01', '00000000-0000-0000-0000-000000000001', 'head'),
  ('00000000-0000-0000-0000-0000000c9d02', '00000000-0000-0000-0000-0000000c9c02', '00000000-0000-0000-0000-000000000001', 'assistant');
insert into public.families (id, org_id, name) values ('00000000-0000-0000-0000-0000000c90f1', '00000000-0000-0000-0000-000000000001', 'Synthetic CV Family');
insert into public.family_members (family_id, profile_id, relation, is_primary) values ('00000000-0000-0000-0000-0000000c90f1', '00000000-0000-0000-0000-0000000c9003', 'guardian', true);
insert into public.athletes (id, org_id, family_id, first_name, last_name, dob, status) values
  ('00000000-0000-0000-0000-0000000c90a1', '00000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-0000000c90f1', 'Synth', 'Cvkid', '2015-05-01', 'active');
insert into public.team_memberships (org_id, team_id, athlete_id, status) values
  ('00000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-0000000c9d01', '00000000-0000-0000-0000-0000000c90a1', 'active');
-- Events: e1 team 1, e2 team 2, e3 team 3, e4 team 3 (assistant covers), e5 club-wide.
insert into public.events (id, org_id, team_id, type, title, starts_at, ends_at) values
  ('00000000-0000-0000-0000-0000000c9e01', '00000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-0000000c9d01', 'training', null, now() + interval '1 day', now() + interval '1 day 90 minutes'),
  ('00000000-0000-0000-0000-0000000c9e02', '00000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-0000000c9d02', 'training', null, now() + interval '2 day', now() + interval '2 day 90 minutes'),
  ('00000000-0000-0000-0000-0000000c9e03', '00000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-0000000c9d03', 'game', null, now() + interval '3 day', now() + interval '3 day 90 minutes'),
  ('00000000-0000-0000-0000-0000000c9e04', '00000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-0000000c9d03', 'game', null, now() + interval '4 day', now() + interval '4 day 90 minutes'),
  ('00000000-0000-0000-0000-0000000c9e05', '00000000-0000-0000-0000-000000000001', null, 'meeting', 'Club meeting', now() + interval '5 day', now() + interval '5 day 60 minutes');
insert into public.event_coach_assignments (org_id, event_id, coach_id, role, status) values
  ('00000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-0000000c9e04', '00000000-0000-0000-0000-0000000c9c02', 'substitute', 'approved');

\echo '== V. Default: every coach sees every team'
select cv.ok(cv.seen('00000000-0000-0000-0000-0000000c9001') = 'OK:01,02,03,04,05', 'head coach sees all five events');
select cv.ok(cv.seen('00000000-0000-0000-0000-0000000c9002') = 'OK:01,02,03,04,05', 'assistant sees all five events by default');
select cv.ok(cv.run_as('00000000-0000-0000-0000-0000000c9002', 'select public.coach_sees_club_teams()::text') = 'OK:true', 'assistant: club view on by default');

\echo '== R. Only admins flip the switch'
select cv.ok(cv.run_as('00000000-0000-0000-0000-0000000c9001', $$select public.coach_set_club_visibility('00000000-0000-0000-0000-0000000c9c02', false)::text$$) like 'ERR:%', 'a coach cannot switch others off');
select cv.ok(cv.run_as('00000000-0000-0000-0000-0000000c9003', $$select public.coach_set_club_visibility('00000000-0000-0000-0000-0000000c9c02', false)::text$$) like 'ERR:%', 'a parent cannot switch coaches off');
select cv.ok(cv.run_as('00000000-0000-0000-0000-0000000000f1', $$select (public.coach_set_club_visibility('00000000-0000-0000-0000-0000000c9c02', false)->>'sees_all_teams')$$) = 'OK:false', 'admin switches the assistant off');
select cv.ok(exists (select 1 from public.audit_logs where action = 'coach.club_visibility' and target_id = '00000000-0000-0000-0000-0000000c9c02'), 'the switch is audited');

\echo '== A. Assistant switched off'
select cv.ok(cv.seen('00000000-0000-0000-0000-0000000c9002') = 'OK:02,04,05', 'assistant now sees own team, the covered game and the club event only');
select cv.ok(cv.run_as('00000000-0000-0000-0000-0000000c9002', 'select public.coach_sees_club_teams()::text') = 'OK:false', 'assistant: club view off');

\echo '== H. Head coaches keep the club view'
select cv.ok(cv.run_as('00000000-0000-0000-0000-0000000000f1', $$select (public.coach_set_club_visibility('00000000-0000-0000-0000-0000000c9c01', false)->>'is_head')$$) = 'OK:true', 'admin can store off for a head coach (reported as head)');
select cv.ok(cv.seen('00000000-0000-0000-0000-0000000c9001') = 'OK:01,02,03,04,05', 'head coach still sees every team');

\echo '== A2. Back on'
select cv.ok(cv.run_as('00000000-0000-0000-0000-0000000000f1', $$select (public.coach_set_club_visibility('00000000-0000-0000-0000-0000000c9c02', true)->>'sees_all_teams')$$) = 'OK:true', 'admin switches the assistant back on');
select cv.ok(cv.seen('00000000-0000-0000-0000-0000000c9002') = 'OK:01,02,03,04,05', 'assistant sees every team again');

\echo '== P. Parents unchanged'
select cv.ok(cv.seen('00000000-0000-0000-0000-0000000c9003') = 'OK:01,05', 'parent sees only the child''s team and the club event');

\echo '== X. Isolation'
select cv.ok(cv.run_as('b0000000-0000-0000-0000-0000000c90bb', $$select public.coach_set_club_visibility('00000000-0000-0000-0000-0000000c9c02', false)::text$$) like 'ERR:%', 'another club''s admin cannot switch our coach');
select cv.ok((select sees_all_teams from public.coaches where id = '00000000-0000-0000-0000-0000000c9c02'), 'our coach is unchanged after the foreign attempt');
select cv.ok(cv.seen('b0000000-0000-0000-0000-0000000c90bb') = 'OK:', 'another club''s admin sees none of our events');
select cv.ok(cv.run_as(null, 'select public.coach_sees_club_teams()::text') = 'OK:false', 'no user: no club view');
select cv.ok(not has_function_privilege('anon', 'public.coach_sees_club_teams()', 'execute'), 'anonymous visitors cannot call the check');
select cv.ok(not has_function_privilege('anon', 'public.coach_set_club_visibility(uuid, boolean)', 'execute'), 'anonymous visitors cannot call the switch');
