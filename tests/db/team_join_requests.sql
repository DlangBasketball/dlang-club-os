-- ============================================================================
-- Sign-up -> team (migration 20250420107400_team_join_requests.sql)
--
--   O. Options: suggestions by age and gender; selection teams excluded;
--      only the child's guardians (or admins) get them.
--   R. Sign-up (20250420107500): the child is on the team at once; twice is
--      a no-op; families cannot remove; selection teams refused.
--   Q. New-player queue: admin sees all; coach only their teams.
--   D. Confirm, remove, move (admin; coach of another team forwards).
--   P. Direct placement by admin, several at once; coaches refused.
--   S. Paused sign-ups refuse new requests.
--   T. Templates: staff only, own club only.
--   X. Isolation: another club sees and changes nothing.
-- SYNTHETIC DATA ONLY (ids …c8…). Every assertion prints PASS/FAIL.
-- ============================================================================
\set ON_ERROR_STOP on
set client_min_messages = notice;

create schema tj;
grant usage on schema tj to authenticated, anon, service_role;
create function tj.ok(p_cond boolean, p_msg text) returns void language plpgsql as $$
begin
  raise notice '%', case when coalesce(p_cond, false) then 'PASS — ' else 'FAIL — ' end || p_msg;
end $$;
create function tj.run_as(p uuid, p_sql text) returns text language plpgsql as $$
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
create function tj.on_team(p_team text, p_athlete text) returns boolean language sql stable as $$
  select exists (select 1 from public.team_memberships where team_id = p_team::uuid and athlete_id = p_athlete::uuid
                    and status <> 'inactive' and left_on is null);
$$;
grant execute on all functions in schema tj to authenticated, anon, service_role;

-- People ---------------------------------------------------------------------
-- admin …f1 (seed). Parent P1 (family F1: boy A1 born 2015, girl A2 born
-- 2015, boy A3 born 2011). Parent P2 (family F2: boy A4 born 2015).
-- Coach K1 coaches U12 Boys; coach K3 coaches U16. Org B admin BB.
insert into auth.users (id, email) values
  ('00000000-0000-0000-0000-0000000c8001', 'tj-parent1@example.test'), ('00000000-0000-0000-0000-0000000c8002', 'tj-parent2@example.test'),
  ('00000000-0000-0000-0000-0000000c8011', 'tj-coach1@example.test'), ('00000000-0000-0000-0000-0000000c8013', 'tj-coach3@example.test'),
  ('b0000000-0000-0000-0000-0000000c80bb', 'tj-admin-b@example.test');
update public.profiles set org_id = '00000000-0000-0000-0000-000000000001' where id in ('00000000-0000-0000-0000-0000000c8001', '00000000-0000-0000-0000-0000000c8002', '00000000-0000-0000-0000-0000000c8011', '00000000-0000-0000-0000-0000000c8013');
update public.profiles set org_id = '10000000-0000-0000-0000-000000000002' where id = 'b0000000-0000-0000-0000-0000000c80bb';
insert into public.staff_roles (org_id, profile_id, role) values
  ('00000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-0000000c8001', 'parent'), ('00000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-0000000c8002', 'parent'),
  ('00000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-0000000c8011', 'coach'), ('00000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-0000000c8013', 'coach'),
  ('10000000-0000-0000-0000-000000000002', 'b0000000-0000-0000-0000-0000000c80bb', 'admin');
insert into public.coaches (id, org_id, display_name, profile_id) values
  ('00000000-0000-0000-0000-0000000c8012', '00000000-0000-0000-0000-000000000001', 'Synthetic TJ Coach 1', '00000000-0000-0000-0000-0000000c8011'),
  ('00000000-0000-0000-0000-0000000c8014', '00000000-0000-0000-0000-000000000001', 'Synthetic TJ Coach 3', '00000000-0000-0000-0000-0000000c8013');
insert into public.families (id, org_id, name) values
  ('00000000-0000-0000-0000-0000000c80f1', '00000000-0000-0000-0000-000000000001', 'Synthetic TJ Family 1'), ('00000000-0000-0000-0000-0000000c80f2', '00000000-0000-0000-0000-000000000001', 'Synthetic TJ Family 2');
insert into public.family_members (family_id, profile_id, relation, is_primary) values
  ('00000000-0000-0000-0000-0000000c80f1', '00000000-0000-0000-0000-0000000c8001', 'guardian', true), ('00000000-0000-0000-0000-0000000c80f2', '00000000-0000-0000-0000-0000000c8002', 'guardian', true);
insert into public.athletes (id, org_id, family_id, first_name, last_name, dob, gender, status) values
  ('00000000-0000-0000-0000-0000000c80a1', '00000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-0000000c80f1', 'Synth', 'Tjboy',   '2015-05-01', 'Male',   'active'),
  ('00000000-0000-0000-0000-0000000c80a2', '00000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-0000000c80f1', 'Synth', 'Tjgirl',  '2015-06-01', 'Female', 'active'),
  ('00000000-0000-0000-0000-0000000c80a3', '00000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-0000000c80f1', 'Synth', 'Tjolder', '2011-02-01', 'Male',   'active'),
  ('00000000-0000-0000-0000-0000000c80a4', '00000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-0000000c80f2', 'Synth', 'Tjother', '2015-03-01', 'Male',   'active');

-- Teams: U12 Boys (K1), U12 Girls, U16 Boys (K3), U10 Mixed, a selection team.
insert into public.teams (id, org_id, name, sport, age_group, gender) values
  ('00000000-0000-0000-0000-0000000c80e1', '00000000-0000-0000-0000-000000000001', 'TJ U12 Boys',  'basketball', 'U12', 'Boys'),
  ('00000000-0000-0000-0000-0000000c80e2', '00000000-0000-0000-0000-000000000001', 'TJ U12 Girls', 'basketball', 'U12', 'Girls'),
  ('00000000-0000-0000-0000-0000000c80e3', '00000000-0000-0000-0000-000000000001', 'TJ U16 Boys',  'basketball', 'U16', 'Boys'),
  ('00000000-0000-0000-0000-0000000c80e4', '00000000-0000-0000-0000-000000000001', 'TJ U10 Mixed', 'basketball', 'U10', 'Mixed'),
  ('00000000-0000-0000-0000-0000000c80e5', '00000000-0000-0000-0000-000000000001', 'TJ Selection', 'basketball', 'U12', 'Boys');
insert into public.programs (id, org_id, slug, name, kind, price_chf, is_public, is_active, status, selection_enabled)
values ('00000000-0000-0000-0000-0000000c80b1', '00000000-0000-0000-0000-000000000001', 'tj-sel', 'TJ Selection programme', 'selection', 0, false, true, 'published', true);
insert into public.program_divisions (id, org_id, program_id, name, team_id, sort)
values ('00000000-0000-0000-0000-0000000c80d1', '00000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-0000000c80b1', 'TJ D', '00000000-0000-0000-0000-0000000c80e5', 1);
insert into public.team_coaches (team_id, coach_id, org_id, role) values
  ('00000000-0000-0000-0000-0000000c80e1', '00000000-0000-0000-0000-0000000c8012', '00000000-0000-0000-0000-000000000001', 'head'), ('00000000-0000-0000-0000-0000000c80e3', '00000000-0000-0000-0000-0000000c8014', '00000000-0000-0000-0000-000000000001', 'head');
insert into public.events (id, org_id, team_id, type, starts_at, ends_at) values
  ('00000000-0000-0000-0000-0000000c80c1', '00000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-0000000c80e1', 'training', now() + interval '2 days', now() + interval '2 days 90 minutes'),
  ('00000000-0000-0000-0000-0000000c80c3', '00000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-0000000c80e3', 'training', now() + interval '3 days', now() + interval '3 days 90 minutes');

-- ===========================================================================
-- O. Options
-- ===========================================================================
do $$
declare r text;
begin
  r := tj.run_as('00000000-0000-0000-0000-0000000c8001', $q$select string_agg(name || ':' || suggested::text, ',' order by fit desc, name)
                                    from public.team_join_options('00000000-0000-0000-0000-0000000c80a1') where fit > 0$q$);
  perform tj.ok(r = 'OK:TJ U12 Boys:true,TJ U16 Boys:false', 'boy born 2015: U12 Boys suggested, U16 possible, girls / U10 / selection not offered as fits (' || r || ')');
  r := tj.run_as('00000000-0000-0000-0000-0000000c8001', $q$select string_agg(name, ',') from public.team_join_options('00000000-0000-0000-0000-0000000c80a2') where suggested$q$);
  perform tj.ok(r = 'OK:TJ U12 Girls', 'girl born 2015: U12 Girls suggested (' || r || ')');
  r := tj.run_as('00000000-0000-0000-0000-0000000c8001', $q$select count(*)::text from public.team_join_options('00000000-0000-0000-0000-0000000c80a1') where name = 'TJ Selection'$q$);
  perform tj.ok(r = 'OK:0', 'selection teams are not requestable');
  r := tj.run_as('00000000-0000-0000-0000-0000000c8002', $q$select count(*)::text from public.team_join_options('00000000-0000-0000-0000-0000000c80a1')$q$);
  perform tj.ok(r = 'OK:0', 'another parent gets no options for my child');
end $$;

-- ===========================================================================
-- R. Sign-up: the child is on the team at once (new player, not yet confirmed)
-- ===========================================================================
do $$
declare r text;
begin
  r := tj.run_as('00000000-0000-0000-0000-0000000c8001', $q$select public.team_join_request('00000000-0000-0000-0000-0000000c80a1', '00000000-0000-0000-0000-0000000c80e1')::text$q$);
  perform tj.ok(r like 'OK:%' and r <> 'OK:<null>', 'parent signs up for U12 Boys (' || left(r, 40) || ')');
  perform tj.ok(tj.on_team('00000000-0000-0000-0000-0000000c80e1', '00000000-0000-0000-0000-0000000c80a1'), 'child is on the team at once');
  r := tj.run_as('00000000-0000-0000-0000-0000000c8001', $q$select status || ':' || team_name from public.my_team_requests() where athlete_id = '00000000-0000-0000-0000-0000000c80a1'$q$);
  perform tj.ok(r = 'OK:pending:TJ U12 Boys', 'family sees the team; club confirmation still open (' || r || ')');
  r := tj.run_as('00000000-0000-0000-0000-0000000c8001', $q$select count(*)::text from public.events where id = '00000000-0000-0000-0000-0000000c80c1'$q$);
  perform tj.ok(r = 'OK:1', 'team calendar visible at once (' || r || ')');
  r := tj.run_as('00000000-0000-0000-0000-0000000c8001', $q$select public.team_join_request('00000000-0000-0000-0000-0000000c80a1', '00000000-0000-0000-0000-0000000c80e1')::text$q$);
  perform tj.ok((select count(*) = 1 from public.team_join_requests where athlete_id = '00000000-0000-0000-0000-0000000c80a1')
                and (select count(*) = 1 from public.team_memberships where athlete_id = '00000000-0000-0000-0000-0000000c80a1'),
                'signing up twice changes nothing (one place, one row)');
  r := tj.run_as('00000000-0000-0000-0000-0000000c8002', $q$select public.team_join_request('00000000-0000-0000-0000-0000000c80a1', '00000000-0000-0000-0000-0000000c80e1')::text$q$);
  perform tj.ok(r like 'ERR:%NOT_AUTHORIZED%', 'another parent cannot sign up my child');
  r := tj.run_as('00000000-0000-0000-0000-0000000c8001', $q$select public.team_join_request('00000000-0000-0000-0000-0000000c80a1', '00000000-0000-0000-0000-0000000c80e5')::text$q$);
  perform tj.ok(r like 'ERR:%TEAM_NOT_FOUND%', 'selection team refused (coach decides there)');
  r := tj.run_as('00000000-0000-0000-0000-0000000c8001', $q$insert into public.team_join_requests (org_id, athlete_id, team_id) values ('00000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-0000000c80a2', '00000000-0000-0000-0000-0000000c80e2') returning 1$q$);
  perform tj.ok(r like 'ERR:%', 'no direct insert through the API');
  r := tj.run_as('00000000-0000-0000-0000-0000000c8001', $q$select public.team_join_request('00000000-0000-0000-0000-0000000c80a2', '00000000-0000-0000-0000-0000000c80e2')::text$q$);
  r := tj.run_as('00000000-0000-0000-0000-0000000c8001', $q$select public.team_join_request('00000000-0000-0000-0000-0000000c80a3', '00000000-0000-0000-0000-0000000c80e1')::text$q$);
  r := tj.run_as('00000000-0000-0000-0000-0000000c8002', $q$select public.team_join_request('00000000-0000-0000-0000-0000000c80a4', '00000000-0000-0000-0000-0000000c80e1')::text$q$);
  r := tj.run_as('00000000-0000-0000-0000-0000000c8002', $q$select count(*)::text from public.team_join_requests$q$);
  perform tj.ok(r = 'OK:1', 'a parent reads only their own children''s sign-ups (' || r || ')');
  r := tj.run_as('00000000-0000-0000-0000-0000000c8001', $q$select public.team_join_request('00000000-0000-0000-0000-0000000c80a3', '00000000-0000-0000-0000-0000000c80e3')::text$q$);
  perform tj.ok(tj.on_team('00000000-0000-0000-0000-0000000c80e1', '00000000-0000-0000-0000-0000000c80a3') and tj.on_team('00000000-0000-0000-0000-0000000c80e3', '00000000-0000-0000-0000-0000000c80a3'),
                'a child may join a second team');
  r := tj.run_as('00000000-0000-0000-0000-0000000c8001', format($q$select public.team_join_cancel('%s')::text$q$,
       (select id from public.team_join_requests where athlete_id = '00000000-0000-0000-0000-0000000c80a3' and team_id = '00000000-0000-0000-0000-0000000c80e3')));
  perform tj.ok(r like 'ERR:%NOT_AUTHORIZED%', 'families do not remove players; staff do');
end $$;

-- ===========================================================================
-- Q. "New player" notices: admin all; coach own teams; parents none
-- ===========================================================================
do $$
declare r text;
begin
  r := tj.run_as('00000000-0000-0000-0000-0000000000f1', $q$select count(*)::text from public.team_join_queue() where last_name like 'Tj%'$q$);
  perform tj.ok(r = 'OK:5', 'admin sees every new player (' || r || ')');
  r := tj.run_as('00000000-0000-0000-0000-0000000c8011', $q$select string_agg(last_name, ',' order by last_name) from public.team_join_queue()$q$);
  perform tj.ok(r = 'OK:Tjboy,Tjolder,Tjother', 'coach of U12 Boys sees only that team (' || r || ')');
  r := tj.run_as('00000000-0000-0000-0000-0000000c8013', $q$select string_agg(last_name, ',') from public.team_join_queue()$q$);
  perform tj.ok(r = 'OK:Tjolder', 'coach of U16 sees only U16 (' || r || ')');
  r := tj.run_as('00000000-0000-0000-0000-0000000c8001', $q$select count(*)::text from public.team_join_queue()$q$);
  perform tj.ok(r = 'OK:0', 'parents get no staff queue');
  r := tj.run_as('00000000-0000-0000-0000-0000000c8011', $q$select public.team_join_pending_count()::text$q$);
  perform tj.ok(r = 'OK:3', 'coach badge counts own teams only (' || r || ')');
end $$;

-- ===========================================================================
-- D. Confirm / Remove / Move
-- ===========================================================================
do $$
declare r text; v_req uuid; inv_before int;
begin
  inv_before := (select count(*) from public.invoices where org_id = '00000000-0000-0000-0000-000000000001');
  select id into v_req from public.team_join_requests where athlete_id = '00000000-0000-0000-0000-0000000c80a1' and status = 'pending';
  r := tj.run_as('00000000-0000-0000-0000-0000000c8013', format($q$select public.team_join_decide('%s', 'confirm')::text$q$, v_req));
  perform tj.ok(r like 'ERR:%NOT_AUTHORIZED%', 'coach of another team cannot confirm');
  r := tj.run_as('00000000-0000-0000-0000-0000000c8011', format($q$select public.team_join_decide('%s', 'confirm')::text$q$, v_req));
  perform tj.ok(r like 'OK:%"state": "approved"%' and tj.on_team('00000000-0000-0000-0000-0000000c80e1', '00000000-0000-0000-0000-0000000c80a1'), 'coach confirms: still on the roster (' || left(r, 70) || ')');
  perform tj.ok((select count(*) from public.invoices where org_id = '00000000-0000-0000-0000-000000000001') = inv_before, 'confirming creates no invoice');
  r := tj.run_as('00000000-0000-0000-0000-0000000c8001', $q$select status from public.my_team_requests() where athlete_id = '00000000-0000-0000-0000-0000000c80a1'$q$);
  perform tj.ok(r = 'OK:approved', 'family view: confirmed');
  r := tj.run_as('00000000-0000-0000-0000-0000000c8011', format($q$select public.team_join_decide('%s', 'confirm')::text$q$, v_req));
  perform tj.ok(r like 'ERR:%ALREADY_DECIDED%', 'cannot decide twice');

  -- remove
  select id into v_req from public.team_join_requests where athlete_id = '00000000-0000-0000-0000-0000000c80a4' and status = 'pending';
  r := tj.run_as('00000000-0000-0000-0000-0000000c8011', format($q$select public.team_join_decide('%s', 'remove', null, 'Team full')::text$q$, v_req));
  perform tj.ok(r like 'OK:%"state": "declined"%' and not tj.on_team('00000000-0000-0000-0000-0000000c80e1', '00000000-0000-0000-0000-0000000c80a4'), 'remove: off the team');
  r := tj.run_as('00000000-0000-0000-0000-0000000c8002', $q$select status || ':' || coalesce(decision_note, '') from public.my_team_requests()$q$);
  perform tj.ok(r = 'OK:declined:Team full', 'parent sees the removal and the note (' || r || ')');

  -- move by a coach to a team they do not coach: placed there, confirmation left to that team
  select id into v_req from public.team_join_requests where athlete_id = '00000000-0000-0000-0000-0000000c80a3' and team_id = '00000000-0000-0000-0000-0000000c80e3' and status = 'pending';
  r := tj.run_as('00000000-0000-0000-0000-0000000c8013', format($q$select public.team_join_decide('%s', 'move', '00000000-0000-0000-0000-0000000c80e4')::text$q$, v_req));
  perform tj.ok(r like 'OK:%"state": "forwarded"%' and tj.on_team('00000000-0000-0000-0000-0000000c80e4', '00000000-0000-0000-0000-0000000c80a3')
                and not tj.on_team('00000000-0000-0000-0000-0000000c80e3', '00000000-0000-0000-0000-0000000c80a3')
                and (select team_id = '00000000-0000-0000-0000-0000000c80e4' and status = 'pending' from public.team_join_requests where id = v_req),
                'coach moves to a team they do not coach: moved, still to confirm (' || left(r, 60) || ')');
  r := tj.run_as('00000000-0000-0000-0000-0000000000f1', $q$select string_agg(team_name || ':' || coalesce(moved_from_team, '-'), ',') from public.team_join_queue() where last_name = 'Tjolder' and team_name = 'TJ U10 Mixed'$q$);
  perform tj.ok(r = 'OK:TJ U10 Mixed:TJ U16 Boys', 'admin sees it with where it came from (' || r || ')');
  r := tj.run_as('00000000-0000-0000-0000-0000000000f1', format($q$select public.team_join_decide('%s', 'move', '00000000-0000-0000-0000-0000000c80e3')::text$q$, v_req));
  perform tj.ok(r like 'OK:%"state": "moved"%' and tj.on_team('00000000-0000-0000-0000-0000000c80e3', '00000000-0000-0000-0000-0000000c80a3') and not tj.on_team('00000000-0000-0000-0000-0000000c80e4', '00000000-0000-0000-0000-0000000c80a3'),
                'admin moves: on the other team, confirmed (' || left(r, 60) || ')');
end $$;

-- ===========================================================================
-- P. Direct placement
-- ===========================================================================
do $$
declare r text;
begin
  r := tj.run_as('00000000-0000-0000-0000-0000000c8011', $q$select public.team_place_direct('00000000-0000-0000-0000-0000000c80e4', array['00000000-0000-0000-0000-0000000c80a2'::uuid])::text$q$);
  perform tj.ok(r like 'ERR:%NOT_AUTHORIZED%', 'coaches cannot place directly');
  r := tj.run_as('00000000-0000-0000-0000-0000000000f1', $q$select public.team_place_direct('00000000-0000-0000-0000-0000000c80e2', array['00000000-0000-0000-0000-0000000c80a2'::uuid, '00000000-0000-0000-0000-0000000c80a4'::uuid, '00000000-0000-0000-0000-0000000c80a1'::uuid])::text$q$);
  perform tj.ok(r like 'OK:%' and tj.on_team('00000000-0000-0000-0000-0000000c80e2', '00000000-0000-0000-0000-0000000c80a2') and tj.on_team('00000000-0000-0000-0000-0000000c80e2', '00000000-0000-0000-0000-0000000c80a4'),
                'admin places several children at once (' || left(r, 80) || ')');
  perform tj.ok((select status = 'approved' from public.team_join_requests where athlete_id = '00000000-0000-0000-0000-0000000c80a2' order by created_at desc limit 1),
                'the open request of a placed child is closed as approved');
  r := tj.run_as('00000000-0000-0000-0000-0000000000f1', $q$select public.team_place_direct('00000000-0000-0000-0000-0000000c80e5', array['00000000-0000-0000-0000-0000000c80a2'::uuid])::text$q$);
  perform tj.ok(r like 'ERR:%SELECTION_ROSTER_MANAGED%', 'selection team refused for direct placement');
end $$;

-- ===========================================================================
-- S. Pause
-- ===========================================================================
do $$
declare r text;
begin
  update public.app_settings set settings = coalesce(settings, '{}'::jsonb) || '{"parent_signups_paused": true}' where org_id = '00000000-0000-0000-0000-000000000001';
  r := tj.run_as('00000000-0000-0000-0000-0000000c8002', $q$select public.team_join_request('00000000-0000-0000-0000-0000000c80a4', '00000000-0000-0000-0000-0000000c80e4')::text$q$);
  perform tj.ok(r like 'ERR:%SIGNUPS_PAUSED%', 'paused: new parent requests refused (' || left(r, 50) || ')');
  update public.app_settings set settings = settings - 'parent_signups_paused' where org_id = '00000000-0000-0000-0000-000000000001';
end $$;

-- ===========================================================================
-- T. Templates
-- ===========================================================================
do $$
declare r text;
begin
  r := tj.run_as('00000000-0000-0000-0000-0000000c8011', $q$insert into public.lesson_plan_templates (org_id, name, objectives, created_by)
                                    values ('00000000-0000-0000-0000-000000000001', 'Shooting basics', 'Form shooting', '00000000-0000-0000-0000-0000000c8011') returning name$q$);
  perform tj.ok(r = 'OK:Shooting basics', 'coach saves a template');
  r := tj.run_as('00000000-0000-0000-0000-0000000c8013', $q$select count(*)::text from public.lesson_plan_templates where name = 'Shooting basics'$q$);
  perform tj.ok(r = 'OK:1', 'other coaches of the club can use it');
  r := tj.run_as('00000000-0000-0000-0000-0000000c8013', $q$with d as (delete from public.lesson_plan_templates where name = 'Shooting basics' returning 1) select count(*)::text from d$q$);
  perform tj.ok(r = 'OK:0', 'only the author or an admin can delete it');
  r := tj.run_as('00000000-0000-0000-0000-0000000c8001', $q$select count(*)::text from public.lesson_plan_templates$q$);
  perform tj.ok(r = 'OK:0', 'parents cannot read templates');
  r := tj.run_as('b0000000-0000-0000-0000-0000000c80bb', $q$select count(*)::text from public.lesson_plan_templates$q$);
  perform tj.ok(r = 'OK:0', 'another club cannot read templates');
end $$;

-- ===========================================================================
-- X. Isolation
-- ===========================================================================
do $$
declare r text; bb uuid := 'b0000000-0000-0000-0000-0000000c80bb'; v_req uuid;
begin
  r := tj.run_as('00000000-0000-0000-0000-0000000c8002', $q$select public.team_join_request('00000000-0000-0000-0000-0000000c80a4', '00000000-0000-0000-0000-0000000c80e4')::text$q$);
  select id into v_req from public.team_join_requests where athlete_id = '00000000-0000-0000-0000-0000000c80a4' and status = 'pending';
  r := tj.run_as(bb, $q$select count(*)::text from public.team_join_queue()$q$);
  perform tj.ok(r = 'OK:0', 'other club: empty queue');
  r := tj.run_as(bb, format($q$select public.team_join_decide('%s', 'approve')::text$q$, v_req));
  perform tj.ok(r like 'ERR:%REQUEST_NOT_FOUND%', 'other club cannot decide');
  r := tj.run_as(bb, $q$select public.team_place_direct('00000000-0000-0000-0000-0000000c80e4', array['00000000-0000-0000-0000-0000000c80a4'::uuid])::text$q$);
  perform tj.ok(r like 'ERR:%TEAM_NOT_FOUND%', 'other club cannot place on our team');
  r := tj.run_as(bb, $q$select count(*)::text from public.team_join_requests$q$);
  perform tj.ok(r = 'OK:0', 'other club reads no requests');
  r := tj.run_as(bb, $q$select count(*)::text from public.team_join_options('00000000-0000-0000-0000-0000000c80a4')$q$);
  perform tj.ok(r = 'OK:0', 'other club gets no options for our child');
  r := tj.run_as(null, $q$select count(*)::text from public.team_join_queue()$q$);
  perform tj.ok(r = 'OK:0', 'anonymous: nothing');
end $$;
