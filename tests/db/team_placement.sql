-- ============================================================================
-- Team placement (migration 20250420107300_team_placement.sql)
--
--   R. Registrations of team programmes: confirmed on insert or later joins
--      the programme's single linked team; pending does not.
--   S. Selection enrolment: division team as before; a division without a
--      team falls back to the programme's single linked team; otherwise the
--      player waits in "Needs a team".
--   Q. Queue: admin sees every gap; a coach only their teams / programmes;
--      placed players leave the queue.
--   P. Placement: admin places an enrolled player on a selection team (the
--      plain roster RPC still refuses); linking a team to a programme makes
--      later sign-ups land there; coaches place on their own team only; not
--      registered / already on team / unknown team refused.
--   T. Isolation: another club cannot read the queue or place players.
-- SYNTHETIC DATA ONLY (ids …b7…). Every assertion prints PASS/FAIL.
-- ============================================================================
\set ON_ERROR_STOP on
set client_min_messages = notice;

create schema tp;
grant usage on schema tp to authenticated, anon, service_role;
create function tp.ok(p_cond boolean, p_msg text) returns void language plpgsql as $$
begin
  raise notice '%', case when coalesce(p_cond, false) then 'PASS — ' else 'FAIL — ' end || p_msg;
end $$;
create function tp.run_as(p uuid, p_sql text) returns text language plpgsql as $$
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
create function tp.on_team(p_team text, p_athlete text) returns boolean language sql stable as $$
  select exists (select 1 from public.team_memberships where team_id = p_team::uuid and athlete_id = p_athlete::uuid
                    and status <> 'inactive' and left_on is null);
$$;
grant execute on all functions in schema tp to authenticated, anon, service_role;

-- Fixtures -------------------------------------------------------------------
-- People: admin …f1 (seed). Coach b7c1 (coach record b7c2) coaches team T1.
-- Coach b7c3 (record b7c4) coaches nothing. Org B admin b7c9.
insert into auth.users (id, email) values
  ('00000000-0000-0000-0000-0000000b7c01', 'tp-coach@example.test'),
  ('00000000-0000-0000-0000-0000000b7c03', 'tp-coach2@example.test'),
  ('b0000000-0000-0000-0000-0000000b7c09', 'tp-admin-b@example.test');
update public.profiles set org_id = '00000000-0000-0000-0000-000000000001'
 where id in ('00000000-0000-0000-0000-0000000b7c01', '00000000-0000-0000-0000-0000000b7c03');
update public.profiles set org_id = '10000000-0000-0000-0000-000000000002' where id = 'b0000000-0000-0000-0000-0000000b7c09';
insert into public.staff_roles (org_id, profile_id, role) values
  ('00000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-0000000b7c01', 'coach'),
  ('00000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-0000000b7c03', 'coach'),
  ('10000000-0000-0000-0000-000000000002', 'b0000000-0000-0000-0000-0000000b7c09', 'admin');
insert into public.coaches (id, org_id, display_name, profile_id) values
  ('00000000-0000-0000-0000-0000000b7c02', '00000000-0000-0000-0000-000000000001', 'Synthetic TP Coach', '00000000-0000-0000-0000-0000000b7c01'),
  ('00000000-0000-0000-0000-0000000b7c04', '00000000-0000-0000-0000-000000000001', 'Synthetic TP Coach 2', '00000000-0000-0000-0000-0000000b7c03');

insert into public.families (id, org_id, name) values
  ('00000000-0000-0000-0000-0000000b7f01', '00000000-0000-0000-0000-000000000001', 'Synthetic TP Family');
insert into public.athletes (id, org_id, family_id, first_name, last_name, dob, status)
select ('00000000-0000-0000-0000-0000000b7a0' || n)::uuid, '00000000-0000-0000-0000-000000000001',
       '00000000-0000-0000-0000-0000000b7f01', 'Synth', 'Tpkid' || n, '2013-01-01', 'active'
  from generate_series(1, 9) n;

-- Programmes: P1 team programme with one linked team T1; P2 selection with
-- divisions D1 (team T2) and D2 (no team); P3 team programme with no team;
-- P4 selection, one division without a team, linked team T4.
insert into public.programs (id, org_id, slug, name, kind, price_chf, is_public, is_active, status, selection_enabled) values
  ('00000000-0000-0000-0000-0000000b7b01', '00000000-0000-0000-0000-000000000001', 'tp-p1', 'TP Team programme', 'recurring_team', 0, false, true, 'published', false),
  ('00000000-0000-0000-0000-0000000b7b02', '00000000-0000-0000-0000-000000000001', 'tp-p2', 'TP Selection', 'selection', 0, false, true, 'published', true),
  ('00000000-0000-0000-0000-0000000b7b03', '00000000-0000-0000-0000-000000000001', 'tp-p3', 'TP Unlinked programme', 'recurring_team', 0, false, true, 'published', false),
  ('00000000-0000-0000-0000-0000000b7b04', '00000000-0000-0000-0000-000000000001', 'tp-p4', 'TP Selection linked', 'selection', 0, false, true, 'published', true);
insert into public.teams (id, org_id, name, sport, program_id) values
  ('00000000-0000-0000-0000-0000000b7e01', '00000000-0000-0000-0000-000000000001', 'TP Team 1', 'basketball', '00000000-0000-0000-0000-0000000b7b01'),
  ('00000000-0000-0000-0000-0000000b7e02', '00000000-0000-0000-0000-000000000001', 'TP Selection team', 'basketball', null),
  ('00000000-0000-0000-0000-0000000b7e03', '00000000-0000-0000-0000-000000000001', 'TP Free team', 'basketball', null),
  ('00000000-0000-0000-0000-0000000b7e04', '00000000-0000-0000-0000-000000000001', 'TP Linked selection team', 'basketball', '00000000-0000-0000-0000-0000000b7b04');
insert into public.program_divisions (id, org_id, program_id, name, team_id, sort) values
  ('00000000-0000-0000-0000-0000000b7d01', '00000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-0000000b7b02', 'TP D1', '00000000-0000-0000-0000-0000000b7e02', 1),
  ('00000000-0000-0000-0000-0000000b7d02', '00000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-0000000b7b02', 'TP D2', null, 2),
  ('00000000-0000-0000-0000-0000000b7d04', '00000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-0000000b7b04', 'TP All', null, 1);
insert into public.team_coaches (team_id, coach_id, org_id, role) values
  ('00000000-0000-0000-0000-0000000b7e01', '00000000-0000-0000-0000-0000000b7c02', '00000000-0000-0000-0000-000000000001', 'head');

-- ===========================================================================
-- R. Registrations
-- ===========================================================================
do $$
begin
  insert into public.registrations (org_id, athlete_id, program_id, status) values
    ('00000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-0000000b7a01', '00000000-0000-0000-0000-0000000b7b01', 'confirmed');
  perform tp.ok(tp.on_team('00000000-0000-0000-0000-0000000b7e01', '00000000-0000-0000-0000-0000000b7a01'),
                'confirmed on sign-up (free / staff): player joins the programme team');
  insert into public.registrations (org_id, athlete_id, program_id, status) values
    ('00000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-0000000b7a02', '00000000-0000-0000-0000-0000000b7b01', 'pending');
  perform tp.ok(tp.on_team('00000000-0000-0000-0000-0000000b7e01', '00000000-0000-0000-0000-0000000b7a02'),
                'club team: a pending (unpaid) sign-up is enrolled and on the team at once');
  update public.registrations set status = 'confirmed'
   where athlete_id = '00000000-0000-0000-0000-0000000b7a02' and program_id = '00000000-0000-0000-0000-0000000b7b01';
  perform tp.ok(tp.on_team('00000000-0000-0000-0000-0000000b7e01', '00000000-0000-0000-0000-0000000b7a02'),
                'confirming again changes nothing: still on the team');
  insert into public.registrations (org_id, athlete_id, program_id, status) values
    ('00000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-0000000b7a04', '00000000-0000-0000-0000-0000000b7b03', 'confirmed');
  perform tp.ok(not exists (select 1 from public.team_memberships where athlete_id = '00000000-0000-0000-0000-0000000b7a04'),
                'programme without a team: nobody is guessed');
end $$;

-- ===========================================================================
-- S. Selection enrolment
-- ===========================================================================
do $$
begin
  insert into public.program_applications (id, org_id, program_id, division_id, athlete_id, family_id, status, source) values
    ('00000000-0000-0000-0000-0000000b7901', '00000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-0000000b7b02',
     '00000000-0000-0000-0000-0000000b7d01', '00000000-0000-0000-0000-0000000b7a07', '00000000-0000-0000-0000-0000000b7f01', 'accepted', 'admin'),
    ('00000000-0000-0000-0000-0000000b7902', '00000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-0000000b7b02',
     '00000000-0000-0000-0000-0000000b7d02', '00000000-0000-0000-0000-0000000b7a03', '00000000-0000-0000-0000-0000000b7f01', 'accepted', 'admin'),
    ('00000000-0000-0000-0000-0000000b7904', '00000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-0000000b7b04',
     '00000000-0000-0000-0000-0000000b7d04', '00000000-0000-0000-0000-0000000b7a08', '00000000-0000-0000-0000-0000000b7f01', 'accepted', 'admin');
  perform public.selection_enroll_internal('00000000-0000-0000-0000-0000000b7901');
  perform public.selection_enroll_internal('00000000-0000-0000-0000-0000000b7902');
  perform public.selection_enroll_internal('00000000-0000-0000-0000-0000000b7904');
  perform tp.ok(tp.on_team('00000000-0000-0000-0000-0000000b7e02', '00000000-0000-0000-0000-0000000b7a07'),
                'enrolled in a division with a team: on that team (unchanged)');
  perform tp.ok(tp.on_team('00000000-0000-0000-0000-0000000b7e04', '00000000-0000-0000-0000-0000000b7a08'),
                'division without a team: falls back to the programme''s linked team');
  perform tp.ok((select status = 'enrolled' from public.program_applications where id = '00000000-0000-0000-0000-0000000b7902')
                and not exists (select 1 from public.team_memberships where athlete_id = '00000000-0000-0000-0000-0000000b7a03'),
                'no clear team: enrolled, waits for staff');
  perform tp.ok(exists (select 1 from public.registrations where athlete_id = '00000000-0000-0000-0000-0000000b7a03'
                          and program_id = '00000000-0000-0000-0000-0000000b7b02' and status = 'confirmed'),
                'enrolment still confirms the programme registration');
end $$;

-- ===========================================================================
-- Q. Queue
-- ===========================================================================
do $$
declare r text;
begin
  r := tp.run_as('00000000-0000-0000-0000-0000000000f1',
    $q$select string_agg(last_name || ':' || source || ':' || coalesce(suggested_team_id::text, '-'), ',' order by last_name)
         from public.team_placement_queue() where last_name like 'Tpkid%'$q$);
  perform tp.ok(r = 'OK:Tpkid3:selection:-,Tpkid4:registration:-', 'admin: "Needs a team" lists the two gaps (' || r || ')');
  r := tp.run_as('00000000-0000-0000-0000-0000000b7c01',
    $q$select count(*)::text from public.team_placement_queue() where last_name like 'Tpkid%'$q$);
  perform tp.ok(r = 'OK:0', 'coach of T1: no gaps in their programme, others hidden (' || r || ')');
  -- A sign-up left pending before club teams stopped waiting for payment
  -- (legacy row: the enrol-now trigger did not exist yet).
  alter table public.registrations disable trigger trg_registrations_zz_team_enrol_now;
  insert into public.registrations (org_id, athlete_id, program_id, status) values
    ('00000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-0000000b7a06', '00000000-0000-0000-0000-0000000b7b01', 'pending');
  alter table public.registrations enable trigger trg_registrations_zz_team_enrol_now;
  r := tp.run_as('00000000-0000-0000-0000-0000000b7c01',
    $q$select string_agg(last_name || ':' || status || ':' || coalesce(suggested_team_id::text, '-'), ',') from public.team_placement_queue()
        where last_name like 'Tpkid%'$q$);
  perform tp.ok(r = 'OK:Tpkid6:pending:00000000-0000-0000-0000-0000000b7e01', 'coach sees a pending sign-up of their programme with the suggested team (' || r || ')');
  r := tp.run_as('00000000-0000-0000-0000-0000000b7c03',
    $q$select count(*)::text from public.team_placement_queue() where last_name like 'Tpkid%'$q$);
  perform tp.ok(r = 'OK:0', 'unassigned coach: sees nothing (' || r || ')');
  r := tp.run_as('00000000-0000-0000-0000-0000000b7c03',
    $q$select count(*)::text from public.team_placement_queue('00000000-0000-0000-0000-0000000b7b01')$q$);
  perform tp.ok(r = 'OK:0', 'unassigned coach: programme filter does not widen access (' || r || ')');
end $$;

-- ===========================================================================
-- P. Placement
-- ===========================================================================
do $$
declare r text;
  adm uuid := '00000000-0000-0000-0000-0000000000f1';
begin
  r := tp.run_as(adm, $q$select public.team_member_add('00000000-0000-0000-0000-0000000b7e02', '00000000-0000-0000-0000-0000000b7a03')::text$q$);
  perform tp.ok(r like 'ERR:%SELECTION_ROSTER_MANAGED%', 'plain roster add still refuses a selection team (' || left(r, 60) || ')');
  r := tp.run_as(adm, $q$select public.team_place_player('00000000-0000-0000-0000-0000000b7e02', '00000000-0000-0000-0000-0000000b7a03',
                                                          '00000000-0000-0000-0000-0000000b7b02')::text$q$);
  perform tp.ok(r like 'OK:%membership_id%' and tp.on_team('00000000-0000-0000-0000-0000000b7e02', '00000000-0000-0000-0000-0000000b7a03'),
                'admin places an enrolled player on the selection team (' || left(r, 60) || ')');
  r := tp.run_as(adm, $q$select public.team_place_player('00000000-0000-0000-0000-0000000b7e02', '00000000-0000-0000-0000-0000000b7a03',
                                                          '00000000-0000-0000-0000-0000000b7b02')::text$q$);
  perform tp.ok(r like 'ERR:%ALREADY_ON_TEAM%', 'placing twice is refused');
  r := tp.run_as(adm, $q$select public.team_place_player('00000000-0000-0000-0000-0000000b7e02', '00000000-0000-0000-0000-0000000b7a04',
                                                          '00000000-0000-0000-0000-0000000b7b03')::text$q$);
  perform tp.ok(r like 'ERR:%SELECTION_ROSTER_MANAGED%', 'a selection team takes only players of its own programme');
  r := tp.run_as(adm, $q$select public.team_place_player('00000000-0000-0000-0000-0000000b7e03', '00000000-0000-0000-0000-0000000b7a09',
                                                          '00000000-0000-0000-0000-0000000b7b03')::text$q$);
  perform tp.ok(r like 'ERR:%NOT_REGISTERED%', 'a player not signed up for the programme is refused');

  r := tp.run_as(adm, $q$select public.team_place_player('00000000-0000-0000-0000-0000000b7e03', '00000000-0000-0000-0000-0000000b7a04',
                                                          '00000000-0000-0000-0000-0000000b7b03', true)::text$q$);
  perform tp.ok(r like 'OK:%"linked": true%' and tp.on_team('00000000-0000-0000-0000-0000000b7e03', '00000000-0000-0000-0000-0000000b7a04'),
                'admin places and links the team to the programme (' || left(r, 90) || ')');
  perform tp.ok((select program_id = '00000000-0000-0000-0000-0000000b7b03' from public.teams where id = '00000000-0000-0000-0000-0000000b7e03'),
                'team now linked');
  insert into public.registrations (org_id, athlete_id, program_id, status) values
    ('00000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-0000000b7a05', '00000000-0000-0000-0000-0000000b7b03', 'confirmed');
  perform tp.ok(tp.on_team('00000000-0000-0000-0000-0000000b7e03', '00000000-0000-0000-0000-0000000b7a05'),
                'next sign-up of the linked programme lands on the team by itself');

  r := tp.run_as('00000000-0000-0000-0000-0000000b7c03',
    $q$select public.team_place_player('00000000-0000-0000-0000-0000000b7e01', '00000000-0000-0000-0000-0000000b7a06',
                                       '00000000-0000-0000-0000-0000000b7b01')::text$q$);
  perform tp.ok(r like 'ERR:%NOT_AUTHORIZED%', 'coach of another team cannot place (' || left(r, 60) || ')');
  r := tp.run_as('00000000-0000-0000-0000-0000000b7c01',
    $q$select public.team_place_player('00000000-0000-0000-0000-0000000b7e01', '00000000-0000-0000-0000-0000000b7a06',
                                       '00000000-0000-0000-0000-0000000b7b01')::text$q$);
  perform tp.ok(r like 'OK:%' and tp.on_team('00000000-0000-0000-0000-0000000b7e01', '00000000-0000-0000-0000-0000000b7a06'),
                'team coach places a pending sign-up on their own team (' || left(r, 60) || ')');
  r := tp.run_as('00000000-0000-0000-0000-0000000b7c01',
    $q$select public.team_place_player('00000000-0000-0000-0000-0000000b7e03', '00000000-0000-0000-0000-0000000b7a04',
                                       '00000000-0000-0000-0000-0000000b7b03')::text$q$);
  perform tp.ok(r like 'ERR:%NOT_AUTHORIZED%', 'coach cannot place on a team they do not coach');
  r := tp.run_as('00000000-0000-0000-0000-0000000b7c01',
    $q$select public.team_place_player('00000000-0000-0000-0000-0000000b7e01', '00000000-0000-0000-0000-0000000b7a05',
                                       '00000000-0000-0000-0000-0000000b7b03')::text$q$);
  perform tp.ok(r like 'ERR:%NOT_AUTHORIZED%' and not tp.on_team('00000000-0000-0000-0000-0000000b7e01', '00000000-0000-0000-0000-0000000b7a05'),
                'coach cannot pull a child of another programme onto their own team (' || left(r, 60) || ')');

  r := tp.run_as(adm, $q$select count(*)::text from public.team_placement_queue() where last_name like 'Tpkid%'$q$);
  perform tp.ok(r = 'OK:0', 'queue empty once everyone is placed (' || r || ')');
  perform tp.ok(exists (select 1 from public.audit_logs where action = 'roster.placed_by_staff'), 'placements are audited');
end $$;

-- ===========================================================================
-- T. Isolation
-- ===========================================================================
do $$
declare r text; b uuid := 'b0000000-0000-0000-0000-0000000b7c09';
begin
  r := tp.run_as(b, $q$select count(*)::text from public.team_placement_queue() where last_name like 'Tpkid%'$q$);
  perform tp.ok(r = 'OK:0', 'other club: queue shows none of club A''s players (' || r || ')');
  insert into public.registrations (org_id, athlete_id, program_id, status) values
    ('00000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-0000000b7a09', '00000000-0000-0000-0000-0000000b7b03', 'pending');
  r := tp.run_as(b, $q$select public.team_place_player('00000000-0000-0000-0000-0000000b7e03', '00000000-0000-0000-0000-0000000b7a09',
                                                        '00000000-0000-0000-0000-0000000b7b03')::text$q$);
  perform tp.ok(r like 'ERR:%TEAM_NOT_FOUND%', 'other club admin cannot place on club A''s team (' || left(r, 60) || ')');
  r := tp.run_as(null, $q$select count(*)::text from public.team_placement_queue()$q$);
  perform tp.ok(r = 'OK:0', 'anonymous: nothing');
  r := tp.run_as(b, $q$select public.tp_place_internal('00000000-0000-0000-0000-0000000b7e03', '00000000-0000-0000-0000-0000000b7a09', 'x')::text$q$);
  perform tp.ok(r like 'ERR:%permission denied%', 'internal placement is not callable by clients');
end $$;
