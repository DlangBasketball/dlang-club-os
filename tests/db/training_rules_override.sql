-- ============================================================================
-- Training rules override suite (migration 20250420108300_training_rules_override.sql)
--
--   A. Series trainings in a club break / outside the season training window:
--      refused without rules_override (TRAINING_IN_BREAK /
--      TRAINING_OUTSIDE_SEASON_WINDOW), allowed with it for an admin and for
--      the team's coach.
--   B. Wrong role: a guardian and a player cannot insert events (with or
--      without override) nor flip rules_override on an existing event; a
--      coach of another team cannot insert for this team.
--   C. Cross-tenant: another club's admin cannot insert into this club's team
--      nor see its override events.
--   E. Flag integrity (S2): rules_override is only kept on a row that breaks a
--      rule (INSERT / false->true / move to a normal date reset it to false),
--      true->false always allowed, every turn-on audited by the trigger.
--   F. Trigger role guard with RLS bypassed (S3): guardian, coach of another
--      team, admin of another club -> NOT_AUTHORIZED.
--   D. Break (re-)apply: an extended / re-applied break cancels normal
--      trainings in range and leaves rules_override trainings untouched.
--   R. Migration re-run: real assertions on column, trigger, functions,
--      behaviour and data after a second apply.
--
-- Fixtures: synthetic only (ids …0f…). Org A …0001 (admin …00f1), org B …0002.
-- Every assertion prints PASS/FAIL.
-- ============================================================================
\set ON_ERROR_STOP on
set client_min_messages = notice;

create schema tro;
grant usage on schema tro to authenticated, anon, service_role;

create function tro.ok(p_cond boolean, p_msg text) returns void language plpgsql as $$
begin
  raise notice '%', case when coalesce(p_cond, false) then 'PASS — ' else 'FAIL — ' end || p_msg;
end $$;
-- Run p_sql as a signed-in user (service_role when p_service) and return
-- 'OK:<value>' or 'ERR:<message>'.
create function tro.run_as(p uuid, p_sql text, p_service boolean default false) returns text language plpgsql as $$
declare v_msg text; v_res text;
begin
  begin
    perform set_config('request.jwt.claim.sub', coalesce(p::text, ''), true);
    if p_service then execute 'set local role service_role';
    elsif p is null then execute 'set local role anon';
    else execute 'set local role authenticated'; end if;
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
-- Insert one series training for team p_team at local day current_date + p_day,
-- 17:00-18:30 club time; returns the SQL text.
create function tro.ins(p_org uuid, p_team uuid, p_day int, p_override boolean, p_title text) returns text language sql as $$
  select format($f$insert into public.events (org_id, team_id, type, title, series_id, rules_override, starts_at, ends_at)
    values (%L, %L, 'training', %L, gen_random_uuid(), %L::boolean,
            ((current_date + %s) + time '17:00') at time zone public.ta_tz(%L),
            ((current_date + %s) + time '18:30') at time zone public.ta_tz(%L))
    returning id::text$f$, p_org, p_team, p_title, p_override, p_day, p_org, p_day, p_org);
$$;
grant execute on all functions in schema tro to authenticated, anon, service_role;

-- ---------------------------------------------------------------------------
-- Fixtures
-- ---------------------------------------------------------------------------
-- 0f01 coach of team T (0f41), 0f02 coach of another team only, 0f11 guardian
-- of athlete 0f31 (on T), 0f14 player login of 0f31, b…0f91 admin of org B.
insert into auth.users (id, email) values
  ('00000000-0000-0000-0000-000000000f01', 'ro-coach1@example.test'),
  ('00000000-0000-0000-0000-000000000f02', 'ro-coach2@example.test'),
  ('00000000-0000-0000-0000-000000000f11', 'ro-g1@example.test'),
  ('00000000-0000-0000-0000-000000000f14', 'ro-player1@example.test'),
  ('b0000000-0000-0000-0000-000000000f91', 'ro-admin-b@example.test');
update public.profiles set org_id = '00000000-0000-0000-0000-000000000001'
 where id in ('00000000-0000-0000-0000-000000000f01', '00000000-0000-0000-0000-000000000f02',
              '00000000-0000-0000-0000-000000000f11', '00000000-0000-0000-0000-000000000f14');
update public.profiles set org_id = '10000000-0000-0000-0000-000000000002' where id = 'b0000000-0000-0000-0000-000000000f91';
insert into public.staff_roles (org_id, profile_id, role) values
  ('00000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-000000000f01', 'coach'),
  ('00000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-000000000f02', 'coach'),
  ('10000000-0000-0000-0000-000000000002', 'b0000000-0000-0000-0000-000000000f91', 'admin');
insert into public.coaches (id, org_id, display_name, profile_id) values
  ('00000000-0000-0000-0000-000000000f51', '00000000-0000-0000-0000-000000000001', 'Synthetic RO Coach One', '00000000-0000-0000-0000-000000000f01'),
  ('00000000-0000-0000-0000-000000000f52', '00000000-0000-0000-0000-000000000001', 'Synthetic RO Coach Two', '00000000-0000-0000-0000-000000000f02');
insert into public.families (id, org_id, name) values
  ('00000000-0000-0000-0000-000000000f21', '00000000-0000-0000-0000-000000000001', 'Synthetic RO FA');
insert into public.family_members (family_id, profile_id, relation, is_primary) values
  ('00000000-0000-0000-0000-000000000f21', '00000000-0000-0000-0000-000000000f11', 'guardian', true);
insert into public.athletes (id, org_id, family_id, first_name, last_name, dob, status, player_profile_id) values
  ('00000000-0000-0000-0000-000000000f31', '00000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-000000000f21',
   'Synth', 'Roone', '2014-01-01', 'active', '00000000-0000-0000-0000-000000000f14');
-- Season: training window day +10 .. day +100; break day +40 .. day +50.
insert into public.seasons (id, org_id, name, starts_on, ends_on, training_starts_on, training_ends_on) values
  ('00000000-0000-0000-0000-000000000f61', '00000000-0000-0000-0000-000000000001', 'RO synthetic season',
   current_date, current_date + 120, current_date + 10, current_date + 100);
insert into public.teams (id, org_id, season_id, name, sport) values
  ('00000000-0000-0000-0000-000000000f41', '00000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-000000000f61', 'RO Team', 'basketball'),
  ('00000000-0000-0000-0000-000000000f42', '00000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-000000000f61', 'RO Other Team', 'basketball'),
  ('b0000000-0000-0000-0000-000000000f94', '10000000-0000-0000-0000-000000000002', null, 'RO B Team', 'basketball');
insert into public.team_coaches (team_id, coach_id, org_id, role) values
  ('00000000-0000-0000-0000-000000000f41', '00000000-0000-0000-0000-000000000f51', '00000000-0000-0000-0000-000000000001', 'head'),
  ('00000000-0000-0000-0000-000000000f42', '00000000-0000-0000-0000-000000000f52', '00000000-0000-0000-0000-000000000001', 'head');
insert into public.team_memberships (org_id, team_id, athlete_id, status, joined_on) values
  ('00000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-000000000f41', '00000000-0000-0000-0000-000000000f31', 'active', current_date - 30);
insert into public.club_training_breaks (id, org_id, season_id, label, starts_on, ends_on) values
  ('00000000-0000-0000-0000-000000000f71', '00000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-000000000f61',
   'Synthetic winter break', current_date + 40, current_date + 50);

select tro.ok(exists (select 1 from information_schema.columns where table_schema = 'public' and table_name = 'events'
                         and column_name = 'rules_override' and is_nullable = 'NO' and column_default = 'false'),
              'events.rules_override exists, not null, default false');

-- ===========================================================================
-- A. Admin and team coach
-- ===========================================================================
do $$
declare
  v_org  constant uuid := '00000000-0000-0000-0000-000000000001';
  v_team constant uuid := '00000000-0000-0000-0000-000000000f41';
  v_adm  constant uuid := '00000000-0000-0000-0000-0000000000f1';
  v_c1   constant uuid := '00000000-0000-0000-0000-000000000f01';
  r text;
begin
  r := tro.run_as(v_adm, tro.ins(v_org, v_team, 45, false, 'RO admin break plain'));
  perform tro.ok(r like 'ERR:TRAINING_IN_BREAK%', 'admin: series training in a break refused without override — ' || r);
  r := tro.run_as(v_adm, tro.ins(v_org, v_team, 45, true, 'RO admin break override'));
  perform tro.ok(r like 'OK:%', 'admin: series training in a break allowed with override — ' || r);
  r := tro.run_as(v_adm, tro.ins(v_org, v_team, 5, false, 'RO admin early plain'));
  perform tro.ok(r like 'ERR:TRAINING_OUTSIDE_SEASON_WINDOW%', 'admin: before the training window refused without override — ' || r);
  r := tro.run_as(v_adm, tro.ins(v_org, v_team, 105, true, 'RO admin late override'));
  perform tro.ok(r like 'OK:%', 'admin: after the training window allowed with override — ' || r);

  r := tro.run_as(v_c1, tro.ins(v_org, v_team, 46, false, 'RO coach break plain'));
  perform tro.ok(r like 'ERR:TRAINING_IN_BREAK%', 'team coach: in a break refused without override — ' || r);
  r := tro.run_as(v_c1, tro.ins(v_org, v_team, 46, true, 'RO coach break override'));
  perform tro.ok(r like 'OK:%', 'team coach: in a break allowed with override — ' || r);
  r := tro.run_as(v_c1, tro.ins(v_org, v_team, 110, false, 'RO coach late plain'));
  perform tro.ok(r like 'ERR:TRAINING_OUTSIDE_SEASON_WINDOW%', 'team coach: after the window refused without override — ' || r);
  r := tro.run_as(v_c1, tro.ins(v_org, v_team, 3, true, 'RO coach early override'));
  perform tro.ok(r like 'OK:%', 'team coach: before the window allowed with override — ' || r);

  -- Moving an override training inside the break keeps it allowed.
  r := tro.run_as(v_c1, $q$update public.events set starts_at = starts_at + interval '1 day', ends_at = ends_at + interval '1 day'
                           where title = 'RO coach break override' returning id::text$q$);
  perform tro.ok(r like 'OK:%' and r <> 'OK:<null>', 'team coach moves an override training inside the break — ' || r);
  -- Normal training inside the window still works.
  r := tro.run_as(v_c1, tro.ins(v_org, v_team, 60, false, 'RO coach normal'));
  perform tro.ok(r like 'OK:%', 'team coach: normal series training in the window — ' || r);
  perform tro.ok((select count(*) = 4 from public.events where rules_override and title like 'RO %'),
                 'four override trainings stored with rules_override = true');
  perform tro.ok((select not rules_override from public.events where title = 'RO coach normal'),
                 'normal training keeps rules_override = false');
end $$;

-- ===========================================================================
-- B. Wrong roles
-- ===========================================================================
do $$
declare
  v_org  constant uuid := '00000000-0000-0000-0000-000000000001';
  v_team constant uuid := '00000000-0000-0000-0000-000000000f41';
  r text;
begin
  r := tro.run_as('00000000-0000-0000-0000-000000000f11', tro.ins(v_org, v_team, 45, true, 'RO guardian override'));
  perform tro.ok(r like 'ERR:%', 'guardian cannot insert an override training — ' || r);
  r := tro.run_as('00000000-0000-0000-0000-000000000f11', tro.ins(v_org, v_team, 60, false, 'RO guardian plain'));
  perform tro.ok(r like 'ERR:%', 'guardian cannot insert any training — ' || r);
  r := tro.run_as('00000000-0000-0000-0000-000000000f14', tro.ins(v_org, v_team, 45, true, 'RO player override'));
  perform tro.ok(r like 'ERR:%', 'player cannot insert an override training — ' || r);
  r := tro.run_as('00000000-0000-0000-0000-000000000f11',
        $q$update public.events set rules_override = true where title = 'RO coach normal' returning id::text$q$);
  perform tro.ok(r = 'OK:<null>' or r like 'ERR:%', 'guardian cannot flip rules_override — ' || r);
  perform tro.ok((select not rules_override from public.events where title = 'RO coach normal'), 'rules_override unchanged after the guardian attempt');
  r := tro.run_as('00000000-0000-0000-0000-000000000f02', tro.ins(v_org, v_team, 45, true, 'RO other coach override'));
  perform tro.ok(r like 'ERR:%', 'coach of another team cannot insert for this team — ' || r);
  r := tro.run_as(null, tro.ins(v_org, v_team, 45, true, 'RO anon override'));
  perform tro.ok(r like 'ERR:%', 'anonymous cannot insert — ' || r);
  perform tro.ok((select count(*) = 0 from public.events where title in
                   ('RO guardian override', 'RO guardian plain', 'RO player override', 'RO other coach override', 'RO anon override')),
                 'no event stored by a wrong role');
end $$;

-- ===========================================================================
-- F. Trigger role guard on its own: inserts run as the table owner (RLS
-- bypassed) with a JWT subject, so only the trigger decides.
-- ===========================================================================
create function tro.direct(p_sub uuid, p_sql text) returns text language plpgsql as $$
declare r text; v_msg text;
begin
  perform set_config('request.jwt.claim.sub', p_sub::text, true);
  begin
    execute p_sql into r;
    r := 'OK:' || coalesce(r, '<null>');
  exception when others then
    get stacked diagnostics v_msg = message_text; r := 'ERR:' || v_msg;
  end;
  perform set_config('request.jwt.claim.sub', '', true);
  return r;
end $$;
do $$
declare r text;
  v_org  constant uuid := '00000000-0000-0000-0000-000000000001';
  v_team constant uuid := '00000000-0000-0000-0000-000000000f41';
begin
  r := tro.direct('00000000-0000-0000-0000-000000000f11', tro.ins(v_org, v_team, 45, true, 'RO guard guardian'));
  perform tro.ok(r like 'ERR:NOT_AUTHORIZED%', 'RLS bypassed: guardian refused by the trigger — ' || r);
  r := tro.direct('00000000-0000-0000-0000-000000000f02', tro.ins(v_org, v_team, 45, true, 'RO guard other coach'));
  perform tro.ok(r like 'ERR:NOT_AUTHORIZED%', 'RLS bypassed: coach of another team refused by the trigger — ' || r);
  r := tro.direct('b0000000-0000-0000-0000-000000000f91', tro.ins(v_org, v_team, 45, true, 'RO guard other org admin'));
  perform tro.ok(r like 'ERR:NOT_AUTHORIZED%', 'RLS bypassed: admin of another club refused by the trigger — ' || r);
  r := tro.direct('00000000-0000-0000-0000-000000000f02',
        $q$update public.events set rules_override = true where title = 'RO admin break override' returning id::text$q$);
  perform tro.ok(r = 'OK:<null>' or r like 'OK:%', 'RLS bypassed: true->true by another coach is no turn-on (no check needed) — ' || r);
  r := tro.direct('00000000-0000-0000-0000-000000000f02', tro.ins(v_org, v_team, 45, false, 'RO guard other coach plain'));
  perform tro.ok(r like 'ERR:TRAINING_IN_BREAK%', 'RLS bypassed: without override the break rule still applies — ' || r);
  r := tro.direct('00000000-0000-0000-0000-0000000000f1', tro.ins(v_org, v_team, 47, true, 'RO guard own admin'));
  perform tro.ok(r like 'OK:%', 'RLS bypassed: own admin allowed by the trigger — ' || r);
  delete from public.events where title = 'RO guard own admin';
  delete from public.audit_logs where action = 'events.rules_override' and target_id not in (select id from public.events);
  perform tro.ok((select count(*) = 0 from public.events where title like 'RO guard %'), 'no row stored by a refused caller');
end $$;

-- ===========================================================================
-- E. Flag integrity (S2)
-- ===========================================================================
do $$
declare r text;
  v_org  constant uuid := '00000000-0000-0000-0000-000000000001';
  v_team constant uuid := '00000000-0000-0000-0000-000000000f41';
  v_c1   constant uuid := '00000000-0000-0000-0000-000000000f01';
begin
  -- Override asked on a date within the rules: stored as a normal event.
  r := tro.run_as('00000000-0000-0000-0000-0000000000f1', tro.ins(v_org, v_team, 61, true, 'RO admin pointless override'));
  perform tro.ok(r like 'OK:%', 'admin: override on an in-rules date accepted — ' || r);
  perform tro.ok((select not rules_override from public.events where title = 'RO admin pointless override'),
                 'INSERT: rules_override reset to false when no rule is broken');
  -- Coach flips a normal in-rules event to true: reset (not refused).
  r := tro.run_as(v_c1, $q$update public.events set rules_override = true where title = 'RO coach normal' returning id::text$q$);
  perform tro.ok(r like 'OK:%' and r <> 'OK:<null>', 'coach false->true on an in-rules event: update succeeds — ' || r);
  perform tro.ok((select not rules_override from public.events where title = 'RO coach normal'),
                 'UPDATE false->true on an in-rules event: reset to false (silently)');
  -- Coach turns an override on through an update when the date breaks a rule:
  -- insert in-rules, then move it into the break with the flag in one update.
  r := tro.run_as(v_c1, tro.ins(v_org, v_team, 63, false, 'RO coach late flip on'));
  r := tro.run_as(v_c1, $q$update public.events set rules_override = true, starts_at = starts_at - interval '15 days',
                             ends_at = ends_at - interval '15 days' where title = 'RO coach late flip on' returning id::text$q$);
  perform tro.ok(r like 'OK:%' and r <> 'OK:<null>', 'coach false->true while moving into the break — ' || r);
  perform tro.ok((select rules_override from public.events where title = 'RO coach late flip on'), 'UPDATE false->true kept when the row breaks a rule');
  -- true -> false always allowed (also in a break).
  r := tro.run_as(v_c1, $q$update public.events set rules_override = false where title = 'RO coach late flip on' returning id::text$q$);
  perform tro.ok(r like 'OK:%' and r <> 'OK:<null>', 'coach true->false in a break allowed — ' || r);
  perform tro.ok((select not rules_override from public.events where title = 'RO coach late flip on'), 'flag is false after true->false');
  -- Moving an override event to an in-rules date clears the flag.
  r := tro.run_as(v_c1, tro.ins(v_org, v_team, 49, true, 'RO coach move out'));
  r := tro.run_as(v_c1, $q$update public.events set starts_at = starts_at + interval '21 days', ends_at = ends_at + interval '21 days'
                           where title = 'RO coach move out' returning id::text$q$);
  perform tro.ok(r like 'OK:%' and r <> 'OK:<null>', 'coach moves an override event out of the break — ' || r);
  perform tro.ok((select not rules_override from public.events where title = 'RO coach move out'), 'moved to an in-rules date: flag reset to false');
  -- Audit: one row per turned-on event, none for the reset ones, no personal data.
  perform tro.ok((select count(*) from public.audit_logs where action = 'events.rules_override')
                 = (select count(*) from public.events where title in ('RO admin break override', 'RO admin late override',
                      'RO coach break override', 'RO coach early override', 'RO coach late flip on', 'RO coach move out')),
                 'one audit row per turn-on (6), via the trigger');
  perform tro.ok(not exists (select 1 from public.audit_logs a join public.events e on e.id = a.target_id
                              where a.action = 'events.rules_override' and e.title in ('RO admin pointless override', 'RO coach normal')),
                 'no audit row for a reset (in-rules) override');
  perform tro.ok((select bool_and(new_data ?& array['op', 'team_id', 'date', 'reason'] and actor_id is not null
                                  and (select count(*) from jsonb_object_keys(new_data)) = 5)
                    from public.audit_logs where action = 'events.rules_override'),
                 'audit rows carry op/team/date/reason/break label and the actor only');
  perform tro.ok((select new_data->>'reason' = 'break' and new_data->>'break_label' = 'Synthetic winter break' and new_data->>'op' = 'update'
                    from public.audit_logs a join public.events e on e.id = a.target_id
                   where a.action = 'events.rules_override' and e.title = 'RO coach late flip on'),
                 'update turn-on audited with reason break and the break label');
  perform tro.ok((select new_data->>'reason' = 'outside_window' from public.audit_logs a join public.events e on e.id = a.target_id
                   where a.action = 'events.rules_override' and e.title = 'RO admin late override'),
                 'outside-window turn-on audited with its reason');
end $$;

-- ===========================================================================
-- C. Cross-tenant
-- ===========================================================================
do $$
declare r text;
begin
  r := tro.run_as('b0000000-0000-0000-0000-000000000f91',
        tro.ins('00000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-000000000f41', 45, true, 'RO cross org A'));
  perform tro.ok(r like 'ERR:%', 'other club admin cannot insert into this club — ' || r);
  r := tro.run_as('b0000000-0000-0000-0000-000000000f91',
        tro.ins('10000000-0000-0000-0000-000000000002', '00000000-0000-0000-0000-000000000f41', 45, true, 'RO cross org B'));
  perform tro.ok(r like 'ERR:%', 'other club admin cannot attach own-org event to this club''s team — ' || r);
  r := tro.run_as('b0000000-0000-0000-0000-000000000f91', $q$select count(*)::text from public.events where rules_override$q$);
  perform tro.ok(r = 'OK:0', 'other club admin sees no override trainings of this club — ' || r);
  r := tro.run_as('b0000000-0000-0000-0000-000000000f91',
        tro.ins('10000000-0000-0000-0000-000000000002', 'b0000000-0000-0000-0000-000000000f94', 45, true, 'RO B own override'));
  perform tro.ok(r like 'OK:%' and (select not rules_override from public.events where title = 'RO B own override'),
                 'other club admin writes in their own club; flag reset there (no window / break breached) — ' || r);
  perform tro.ok((select count(*) = 0 from public.events where title in ('RO cross org A', 'RO cross org B')), 'no cross-tenant row stored');
end $$;

-- ===========================================================================
-- D. Break (re-)apply leaves override trainings untouched
-- ===========================================================================
do $$
declare j jsonb; r text; v_normal uuid; v_off uuid;
begin
  -- Normal training on day +52 (just after the winter break).
  r := tro.run_as('00000000-0000-0000-0000-000000000f01',
        tro.ins('00000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-000000000f41', 52, false, 'RO coach normal 52'));
  perform tro.ok(r like 'OK:%', 'coach books a normal training after the break — ' || r);
  select id into v_normal from public.events where title = 'RO coach normal 52';
  select id into v_off from public.events where title = 'RO coach late flip on';
  -- Admin extends the winter break to day +55: re-applied over the whole range.
  r := tro.run_as('00000000-0000-0000-0000-0000000000f1',
        $q$select public.training_break_save('00000000-0000-0000-0000-000000000f71', 'Synthetic winter break', current_date + 40, current_date + 55,
              '00000000-0000-0000-0000-000000000f61')::text$q$);
  j := case when r like 'OK:%' then substr(r, 4)::jsonb else jsonb_build_object('error', r) end;
  perform tro.ok(j->'cancelled' @> to_jsonb(array[v_normal]) and j->'cancelled' @> to_jsonb(array[v_off]),
                 'extended break cancels the normal training and the one switched back to normal — ' || j::text);
  perform tro.ok(not exists (select 1 from jsonb_array_elements_text(j->'cancelled') x join public.events e on e.id = x::uuid where e.rules_override),
                 'no override training in the cancelled list');
  perform tro.ok((select bool_and(status = 'scheduled') from public.events where rules_override and team_id = '00000000-0000-0000-0000-000000000f41'),
                 'every override training is still scheduled');
  r := tro.run_as(null, $q$select public.ta_apply_break('00000000-0000-0000-0000-000000000f71')::text$q$, true);
  perform tro.ok(r like 'OK:%' and (substr(r, 4)::jsonb->'cancelled') = '[]'::jsonb, 'service role re-apply cancels nothing more — ' || r);
  update public.club_training_breaks set label = 'Synthetic winter break (renamed)' where id = '00000000-0000-0000-0000-000000000f71';
  perform tro.ok((select bool_and(status = 'scheduled') from public.events where rules_override and team_id = '00000000-0000-0000-0000-000000000f41'),
                 'override trainings still scheduled after a direct break update (trigger path)');
  perform tro.ok((select count(*) = 0 from public.audit_logs where action = 'event.cancel_break'
                    and target_id in (select id from public.events where rules_override)),
                 'no break-cancel audit row for an override training');
  r := tro.run_as('00000000-0000-0000-0000-000000000f01', $q$select public.ta_apply_break('00000000-0000-0000-0000-000000000f71')::text$q$);
  perform tro.ok(r like 'ERR:%', 'ta_apply_break is not callable by a signed-in coach — ' || r);
end $$;

-- ===========================================================================
-- R. Migration re-run (idempotent) with real assertions
-- ===========================================================================
create table tro.before as
  select (select count(*) from public.events where rules_override) as ovr,
         (select count(*) from public.events) as evs,
         (select count(*) from public.audit_logs where action = 'events.rules_override') as aud;
\ir ../../supabase/migrations/20250420108300_training_rules_override.sql
do $$
declare r text;
begin
  perform tro.ok((select count(*) = 1 from information_schema.columns where table_schema = 'public' and table_name = 'events'
                   and column_name = 'rules_override' and is_nullable = 'NO' and column_default = 'false' and data_type = 'boolean'),
                 're-run: one rules_override column, boolean not null default false');
  perform tro.ok((select count(*) = 1 from pg_trigger where tgrelid = 'public.events'::regclass and tgname = 'trg_events_training_window'
                   and pg_get_triggerdef(oid) like '%rules_override%' and pg_get_triggerdef(oid) like 'CREATE TRIGGER % BEFORE INSERT OR UPDATE OF%'),
                 're-run: exactly one window trigger, also on rules_override');
  perform tro.ok((select prosrc like '%coach_coaches_team(new.team_id)%' and prosrc like '%current_org_id()%' and prosrc like '%events.rules_override%'
                    from pg_proc where oid = 'public.events_training_window_guard()'::regprocedure),
                 're-run: guard has the org/team role check and the audit');
  perform tro.ok((select prosrc like '%e.rules_override%' from pg_proc where oid = 'public.ta_apply_break(uuid)'::regprocedure),
                 're-run: ta_apply_break skips override events');
  perform tro.ok(not has_function_privilege('authenticated', 'public.ta_apply_break(uuid)', 'execute')
                 and not has_function_privilege('anon', 'public.ta_apply_break(uuid)', 'execute')
                 and has_function_privilege('service_role', 'public.ta_apply_break(uuid)', 'execute'),
                 're-run: ta_apply_break executable by service_role only');
  perform tro.ok((select ovr = (select count(*) from public.events where rules_override)
                     and evs = (select count(*) from public.events)
                     and aud = (select count(*) from public.audit_logs where action = 'events.rules_override') from tro.before),
                 're-run: no data changed (events, override flags, audit rows)');
  r := tro.run_as('00000000-0000-0000-0000-0000000000f1',
        tro.ins('00000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-000000000f41', 44, false, 'RO rerun plain'));
  perform tro.ok(r like 'ERR:TRAINING_IN_BREAK%', 're-run: break still enforced without override — ' || r);
  r := tro.run_as('00000000-0000-0000-0000-0000000000f1',
        tro.ins('00000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-000000000f41', 44, true, 'RO rerun override'));
  perform tro.ok(r like 'OK:%' and (select rules_override from public.events where title = 'RO rerun override'), 're-run: override still works — ' || r);
  perform tro.ok((select count(*) = 4 + 1 from public.events where rules_override and org_id = '00000000-0000-0000-0000-000000000001'),
                 're-run: override rows of org A = 4 from A + 1 new');
end $$;
