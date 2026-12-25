-- ============================================================================
-- SEC-03: production-only schema captured in the repo
-- (migration 20250420108400_capture_prod_drift.sql)
--
--   E. Existence: the 10 tables (RLS on, org_id not null + indexed), the 9
--      columns on existing tables, the 54 functions, 15 triggers and 28
--      policies that production had and no earlier migration created.
--   S. Security-definer hygiene: every captured function that is security
--      definer pins search_path; anon gets nothing from the my_*_ids() helpers.
--   A. Alignment: policies and functions production rewrote now carry the
--      production definition (spot checks).
--   X. Cross-tenant denial on the captured org-scoped tables (skill_tags,
--      problem_reports, member_offers): an admin of club B reads 0 rows of
--      club A, cannot insert into club A, and updates/deletes 0 club A rows;
--      anon reads nothing.
--   R. Migration re-run is a no-op (idempotent).
--
-- Fixtures: synthetic only (ids …0e…). Every assertion prints PASS/FAIL.
-- ============================================================================
\set ON_ERROR_STOP on
set client_min_messages = notice;

create schema pdc;
grant usage on schema pdc to authenticated, anon, service_role;

create function pdc.ok(p_cond boolean, p_msg text) returns void language plpgsql as $$
begin
  raise notice '%', case when coalesce(p_cond, false) then 'PASS — ' else 'FAIL — ' end || p_msg;
end $$;
-- Run p_sql as user p (anon when null) and return 'OK:<value>' or 'ERR:<message>'.
create function pdc.run_as(p uuid, p_sql text) returns text language plpgsql as $$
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
grant execute on all functions in schema pdc to authenticated, anon, service_role;

-- ===========================================================================
-- E. Existence
-- ===========================================================================
select pdc.ok(to_regclass('public.' || t) is not null, 'table ' || t || ' exists')
  from unnest(array[
    'attendance_sheet_reminders',
    'growth_months',
    'growth_notes',
    'member_offers',
    'player_badges',
    'problem_reports',
    'ride_passengers',
    'ride_vehicles',
    'session_pulses',
    'skill_tags'
  ]) t;
select pdc.ok(c.relrowsecurity, 'RLS enabled on ' || c.relname)
  from pg_class c where c.oid in (select to_regclass('public.' || t) from unnest(array[
    'attendance_sheet_reminders',
    'growth_months',
    'growth_notes',
    'member_offers',
    'player_badges',
    'problem_reports',
    'ride_passengers',
    'ride_vehicles',
    'session_pulses',
    'skill_tags'
  ]) t);
select pdc.ok(exists (select 1 from information_schema.columns where table_schema = 'public' and table_name = t
                        and column_name = 'org_id' and is_nullable = 'NO'), t || '.org_id not null')
  from unnest(array[
    'attendance_sheet_reminders',
    'growth_months',
    'growth_notes',
    'member_offers',
    'player_badges',
    'problem_reports',
    'ride_passengers',
    'ride_vehicles',
    'session_pulses',
    'skill_tags'
  ]) t;
select pdc.ok(exists (select 1 from pg_index i join pg_attribute a on a.attrelid = i.indrelid and a.attnum = i.indkey[0]
                       where i.indrelid = to_regclass('public.' || t) and a.attname = 'org_id'), t || ' has an index led by org_id')
  from unnest(array[
    'attendance_sheet_reminders',
    'growth_months',
    'growth_notes',
    'member_offers',
    'player_badges',
    'problem_reports',
    'ride_passengers',
    'ride_vehicles',
    'session_pulses',
    'skill_tags'
  ]) t;
select pdc.ok(exists (select 1 from pg_policies where schemaname = 'public' and tablename = t), t || ' has at least one policy')
  from unnest(array[
    'attendance_sheet_reminders',
    'growth_months',
    'growth_notes',
    'member_offers',
    'player_badges',
    'problem_reports',
    'ride_passengers',
    'ride_vehicles',
    'session_pulses',
    'skill_tags'
  ]) t;

select pdc.ok(exists (select 1 from information_schema.columns where table_schema = 'public'
                        and table_name = split_part(k, '.', 1) and column_name = split_part(k, '.', 2)), 'column ' || k || ' exists')
  from unnest(array[
    'athletes.share_self_eval',
    'billing_entities.accepts_online_payments',
    'events.enable_carpool',
    'events.enable_roll_call',
    'events.rsvp_deadline',
    'program_divisions.genders',
    'program_packages.division_ids',
    'programs.billing_activity',
    'team_absence_reports.source'
  ]) k;
select pdc.ok(exists (select 1 from information_schema.columns where table_schema = 'public' and table_name = 'events'
                        and column_name = 'enable_carpool' and is_nullable = 'NO' and column_default = 'true'),
              'events.enable_carpool not null default true (production)');
select pdc.ok(exists (select 1 from information_schema.columns where table_schema = 'public' and table_name = 'events'
                        and column_name = 'rsvp_deadline' and is_nullable = 'YES' and data_type = 'timestamp with time zone'),
              'events.rsvp_deadline timestamptz, nullable (production)');

select pdc.ok(to_regprocedure('public.' || s) is not null, 'function ' || s || ' exists')
  from unnest(array[
    'attendance_apply_replies(uuid,integer,text,uuid)',
    'attendance_reply_counts(uuid[])',
    'attendance_sheet_reminders_claim(integer)',
    'billing_entity_set_online_payments(uuid,boolean)',
    'game_day(uuid)',
    'gc_hold_hours_for(text)',
    'growth_age(date,date)',
    'growth_bypass_month(uuid,date)',
    'growth_install_default_tags()',
    'growth_is_family_of(uuid)',
    'growth_is_staff_of(uuid)',
    'growth_notes_shared(uuid)',
    'growth_open_month(uuid,date,uuid)',
    'growth_publish(uuid,uuid,text,uuid,text)',
    'growth_save_pulse(uuid,uuid,date,text,smallint,smallint,smallint,text)',
    'growth_save_wrapup(uuid,uuid,text,uuid,text)',
    'growth_season(date)',
    'growth_set_note_sharing(boolean)',
    'growth_submit_mirror(uuid,uuid,uuid,uuid,text)',
    'growth_tag_ok(uuid,uuid)',
    'member_offers_check_program()',
    'my_coach_program_ids()',
    'my_coach_team_ids()',
    'my_coached_athlete_ids()',
    'my_guarded_athlete_ids()',
    'my_guarded_family_ids()',
    'my_guardian_program_ids()',
    'my_guardian_team_ids()',
    'my_linked_athlete_ids(text)',
    'my_readable_event_ids()',
    'my_viewer_session_ids()',
    'player_app_can_pair(uuid)',
    'player_app_unlink(uuid)',
    'player_can_ride_alone(uuid)',
    'player_min_ride_age(uuid)',
    'player_self_booking_min_age(uuid)',
    'player_self_join(text,jsonb)',
    'program_applications_team_rules()',
    'ride_can_view(uuid)',
    'ride_cancel_vehicle(uuid)',
    'ride_claim_seat(uuid,uuid)',
    'ride_event_open(events)',
    'ride_game(uuid)',
    'ride_offer(uuid,integer,text)',
    'ride_on_roster(uuid,uuid)',
    'ride_release_seat(uuid,uuid)',
    'ride_rsvp_guard()',
    'ride_rsvp_release()',
    'ride_set_van(uuid,boolean,integer,text,timestamp with time zone)',
    'selection_division_allows(uuid,date,text)',
    'selection_division_fits(uuid,date,text,date)',
    'selection_fitting_division(uuid,date,text)',
    'session_context()',
    'ta_reply_to_absence()'
  ]) s;

select pdc.ok(exists (select 1 from pg_trigger t where not t.tgisinternal
                        and t.tgrelid = to_regclass('public.' || split_part(k, '.', 1)) and t.tgname = split_part(k, '.', 2)),
              'trigger ' || k || ' exists')
  from unnest(array[
    'event_rsvps.trg_event_rsvps_absence',
    'event_rsvps.trg_event_rsvps_ride_guard',
    'event_rsvps.trg_event_rsvps_ride_release',
    'growth_months.trg_growth_months_updated_at',
    'growth_notes.trg_growth_notes_updated_at',
    'member_offers.trg_member_offers_program',
    'member_offers.trg_member_offers_updated',
    'problem_reports.trg_problem_reports_updated_at',
    'program_applications.trg_program_applications_team_rules',
    'ride_passengers.trg_audit_ride_passengers',
    'ride_passengers.trg_ride_passengers_updated',
    'ride_vehicles.trg_audit_ride_vehicles',
    'ride_vehicles.trg_ride_vehicles_updated',
    'session_pulses.trg_session_pulses_updated_at',
    'skill_tags.trg_skill_tags_updated_at'
  ]) k;

select pdc.ok(exists (select 1 from pg_policies where schemaname = 'public'
                        and tablename = split_part(k, '.', 1) and policyname = split_part(k, '.', 2)), 'policy ' || k || ' exists')
  from unnest(array[
    'attendance_sheet_reminders.attendance_sheet_reminders_no_delete',
    'attendance_sheet_reminders.attendance_sheet_reminders_no_insert',
    'attendance_sheet_reminders.attendance_sheet_reminders_no_update',
    'attendance_sheet_reminders.attendance_sheet_reminders_select',
    'event_rsvps.event_rsvps_player_insert',
    'event_rsvps.event_rsvps_player_update',
    'growth_months.growth_months_delete',
    'growth_months.growth_months_select',
    'growth_notes.growth_notes_select',
    'member_offers.member_offers_delete',
    'member_offers.member_offers_insert',
    'member_offers.member_offers_select',
    'member_offers.member_offers_update',
    'player_badges.player_badges_select',
    'problem_reports.problem_reports_delete',
    'problem_reports.problem_reports_insert',
    'problem_reports.problem_reports_select',
    'problem_reports.problem_reports_update',
    'ride_passengers.ride_passengers_select',
    'ride_vehicles.ride_vehicles_select',
    'session_pulses.session_pulses_delete',
    'session_pulses.session_pulses_insert',
    'session_pulses.session_pulses_select',
    'session_pulses.session_pulses_update',
    'skill_tags.skill_tags_delete',
    'skill_tags.skill_tags_insert',
    'skill_tags.skill_tags_select',
    'skill_tags.skill_tags_update'
  ]) k;

-- ===========================================================================
-- S. Security-definer hygiene
-- ===========================================================================
select pdc.ok(not p.prosecdef or exists (select 1 from unnest(coalesce(p.proconfig, '{}')) c where c like 'search_path=%'),
              'security definer ' || p.oid::regprocedure::text || ' sets search_path')
  from pg_proc p
 where p.oid in (select to_regprocedure('public.' || s) from unnest(array[
    'attendance_apply_replies(uuid,integer,text,uuid)',
    'attendance_reply_counts(uuid[])',
    'attendance_sheet_reminders_claim(integer)',
    'billing_entity_set_online_payments(uuid,boolean)',
    'game_day(uuid)',
    'gc_hold_hours_for(text)',
    'growth_age(date,date)',
    'growth_bypass_month(uuid,date)',
    'growth_install_default_tags()',
    'growth_is_family_of(uuid)',
    'growth_is_staff_of(uuid)',
    'growth_notes_shared(uuid)',
    'growth_open_month(uuid,date,uuid)',
    'growth_publish(uuid,uuid,text,uuid,text)',
    'growth_save_pulse(uuid,uuid,date,text,smallint,smallint,smallint,text)',
    'growth_save_wrapup(uuid,uuid,text,uuid,text)',
    'growth_season(date)',
    'growth_set_note_sharing(boolean)',
    'growth_submit_mirror(uuid,uuid,uuid,uuid,text)',
    'growth_tag_ok(uuid,uuid)',
    'member_offers_check_program()',
    'my_coach_program_ids()',
    'my_coach_team_ids()',
    'my_coached_athlete_ids()',
    'my_guarded_athlete_ids()',
    'my_guarded_family_ids()',
    'my_guardian_program_ids()',
    'my_guardian_team_ids()',
    'my_linked_athlete_ids(text)',
    'my_readable_event_ids()',
    'my_viewer_session_ids()',
    'player_app_can_pair(uuid)',
    'player_app_unlink(uuid)',
    'player_can_ride_alone(uuid)',
    'player_min_ride_age(uuid)',
    'player_self_booking_min_age(uuid)',
    'player_self_join(text,jsonb)',
    'program_applications_team_rules()',
    'ride_can_view(uuid)',
    'ride_cancel_vehicle(uuid)',
    'ride_claim_seat(uuid,uuid)',
    'ride_event_open(events)',
    'ride_game(uuid)',
    'ride_offer(uuid,integer,text)',
    'ride_on_roster(uuid,uuid)',
    'ride_release_seat(uuid,uuid)',
    'ride_rsvp_guard()',
    'ride_rsvp_release()',
    'ride_set_van(uuid,boolean,integer,text,timestamp with time zone)',
    'selection_division_allows(uuid,date,text)',
    'selection_division_fits(uuid,date,text,date)',
    'selection_fitting_division(uuid,date,text)',
    'session_context()',
    'ta_reply_to_absence()'
  ]) s);
select pdc.ok(not has_function_privilege('anon', to_regprocedure('public.' || s), 'execute'), 'anon cannot execute ' || s)
  from unnest(array['billing_entity_set_online_payments(uuid,boolean)', 'attendance_sheet_reminders_claim(integer)',
                    'growth_publish(uuid,uuid,text,uuid,text)']) s
 where to_regprocedure('public.' || s) is not null;
-- The my_*_ids() RLS helpers must give anon nothing: 108400 left them
-- executable by anon (empty array); 20250420108800 revokes anon EXECUTE
-- (permission denied). Either way no row id leaks.
do $$
declare s text; r text;
begin
  foreach s in array array['my_coach_team_ids()', 'my_coach_program_ids()', 'my_coached_athlete_ids()',
                           'my_guarded_athlete_ids()', 'my_guarded_family_ids()', 'my_guardian_program_ids()',
                           'my_guardian_team_ids()', 'my_viewer_session_ids()', 'my_linked_athlete_ids(''view'')',
                           'my_readable_event_ids()'] loop
    r := pdc.run_as(null, 'select coalesce(cardinality(public.' || s || '), 0)::text');
    perform pdc.ok(r = 'OK:0' or r like 'ERR:permission denied for function%', 'anon gets nothing from ' || s || ' — ' || r);
  end loop;
end $$;

-- ===========================================================================
-- A. Alignment with production (spot checks)
-- ===========================================================================
select pdc.ok((select qual from pg_policies where schemaname = 'public' and tablename = 'athletes' and policyname = 'athletes_select')
                like '%my_guarded_athlete_ids()%', 'athletes_select carries the production (memoised) expression');
select pdc.ok((select count(*) from pg_policies where schemaname = 'public'
                 and (coalesce(qual, '') || coalesce(with_check, '')) like '%( SELECT current_org_id() AS current_org_id)%') >= 500,
              'production initplan form of current_org_id() is used by the aligned policies');
select pdc.ok(pg_get_functiondef('public.gc_attach(uuid,text,uuid,text)'::regprocedure) like '%gc_hold_hours_for(relation)%',
              'gc_attach uses the production per-relation hold hours');
select pdc.ok(pg_get_functiondef('public.ta_sheet_json(uuid)'::regprocedure) like '%''reply''%',
              'ta_sheet_json returns the production reply field');
select pdc.ok(public.is_player_of_athlete(null) = false, 'is_player_of_athlete(null) is false, not null (production)');
select pdc.ok(pg_get_constraintdef(oid) like '%''self''%', conname || ' accepts relation self (production)')
  from pg_constraint where conname in ('guardian_consent_requests_relation_chk', 'participant_bookers_relation_chk');

-- ===========================================================================
-- X. Cross-tenant denial on captured tables
-- ===========================================================================
insert into public.organizations (id, name, slug) values
  ('00000000-0000-0000-0000-00000000e0a0', 'PDC Synthetic Club A', 'pdc-synthetic-a'),
  ('00000000-0000-0000-0000-00000000e0b0', 'PDC Synthetic Club B', 'pdc-synthetic-b');
insert into auth.users (id, email) values
  ('00000000-0000-0000-0000-00000000e0a1', 'pdc-admin-a@example.test'),
  ('00000000-0000-0000-0000-00000000e0b1', 'pdc-admin-b@example.test');
update public.profiles set org_id = '00000000-0000-0000-0000-00000000e0a0' where id = '00000000-0000-0000-0000-00000000e0a1';
update public.profiles set org_id = '00000000-0000-0000-0000-00000000e0b0' where id = '00000000-0000-0000-0000-00000000e0b1';
insert into public.staff_roles (org_id, profile_id, role) values
  ('00000000-0000-0000-0000-00000000e0a0', '00000000-0000-0000-0000-00000000e0a1', 'admin'),
  ('00000000-0000-0000-0000-00000000e0b0', '00000000-0000-0000-0000-00000000e0b1', 'admin');

insert into public.skill_tags (org_id, code, category) values
  ('00000000-0000-0000-0000-00000000e0a0', 'pdc_tag_a', 'offense'),
  ('00000000-0000-0000-0000-00000000e0b0', 'pdc_tag_b', 'defense');
insert into public.problem_reports (org_id, reporter_id, app, page_path, message) values
  ('00000000-0000-0000-0000-00000000e0a0', '00000000-0000-0000-0000-00000000e0a1', 'admin', '/admin', 'Synthetic report A'),
  ('00000000-0000-0000-0000-00000000e0b0', '00000000-0000-0000-0000-00000000e0b1', 'admin', '/admin', 'Synthetic report B');
insert into public.member_offers (org_id, kind, title, booking_url) values
  ('00000000-0000-0000-0000-00000000e0a0', 'camp', '{"en":"Synthetic camp A"}', 'https://example.test/a'),
  ('00000000-0000-0000-0000-00000000e0b0', 'camp', '{"en":"Synthetic camp B"}', 'https://example.test/b');

do $$
declare
  a uuid := '00000000-0000-0000-0000-00000000e0a1';
  b uuid := '00000000-0000-0000-0000-00000000e0b1';
  org_a text := '00000000-0000-0000-0000-00000000e0a0';
  t text; r text;
begin
  foreach t in array array['skill_tags', 'problem_reports', 'member_offers'] loop
    r := pdc.run_as(a, format('select count(*) from public.%I', t));
    perform pdc.ok(r = 'OK:1', t || ': club A admin reads exactly its own row — ' || r);
    r := pdc.run_as(b, format('select count(*) from public.%I where org_id = %L', t, org_a));
    perform pdc.ok(r = 'OK:0', t || ': club B admin reads 0 club A rows — ' || r);
    r := pdc.run_as(null, format('select count(*) from public.%I', t));
    perform pdc.ok(r = 'OK:0' or r like 'ERR:%', t || ': anon reads nothing — ' || r);
    r := pdc.run_as(b, format('with u as (update public.%I set updated_at = now() where org_id = %L returning 1) select count(*) from u', t, org_a));
    perform pdc.ok(r = 'OK:0' or r like 'ERR:%', t || ': club B admin updates 0 club A rows — ' || r);
    r := pdc.run_as(b, format('with d as (delete from public.%I where org_id = %L returning 1) select count(*) from d', t, org_a));
    perform pdc.ok(r = 'OK:0' or r like 'ERR:%', t || ': club B admin deletes 0 club A rows — ' || r);
  end loop;

  r := pdc.run_as(b, format($q$with i as (insert into public.skill_tags (org_id, code, category) values (%L, 'pdc_hop', 'offense') returning 1) select count(*) from i$q$, org_a));
  perform pdc.ok(r like 'ERR:%', 'skill_tags: club B admin cannot insert into club A — ' || r);
  r := pdc.run_as(b, format($q$with i as (insert into public.problem_reports (org_id, reporter_id, app, page_path, message) values (%L, %L, 'admin', '/x', 'Synthetic hop') returning 1) select count(*) from i$q$, org_a, b));
  perform pdc.ok(r like 'ERR:%', 'problem_reports: club B admin cannot insert into club A — ' || r);
  r := pdc.run_as(b, format($q$with i as (insert into public.member_offers (org_id, kind, title, booking_url) values (%L, 'camp', '{"en":"hop"}', 'https://example.test/h') returning 1) select count(*) from i$q$, org_a));
  perform pdc.ok(r like 'ERR:%', 'member_offers: club B admin cannot insert into club A — ' || r);
  r := pdc.run_as(b, format('with u as (update public.skill_tags set org_id = %L where org_id <> %L returning 1) select count(*) from u', org_a, org_a));
  perform pdc.ok(r like 'ERR:%' or r = 'OK:0', 'skill_tags: club B admin cannot move its row into club A — ' || r);
end $$;

select pdc.ok((select count(*) from public.skill_tags where org_id = '00000000-0000-0000-0000-00000000e0a0') = 1
          and (select count(*) from public.problem_reports where org_id = '00000000-0000-0000-0000-00000000e0a0') = 1
          and (select count(*) from public.member_offers where org_id = '00000000-0000-0000-0000-00000000e0a0') = 1,
              'club A rows untouched after the club B attempts');

-- ===========================================================================
-- R. Re-run of the migration is a no-op
-- ===========================================================================
create temp table pdc_before as
  select 'policy' k, tablename || '.' || policyname n, md5(coalesce(qual, '') || '|' || coalesce(with_check, '')) h
    from pg_policies where schemaname = 'public'
  union all
  select 'function', p.oid::regprocedure::text, md5(p.prosrc) from pg_proc p where p.pronamespace = 'public'::regnamespace;
\i supabase/migrations/20250420108400_capture_prod_drift.sql
set client_min_messages = notice;
select pdc.ok(not exists (
  (select * from pdc_before)
  except
  (select 'policy', tablename || '.' || policyname, md5(coalesce(qual, '') || '|' || coalesce(with_check, ''))
     from pg_policies where schemaname = 'public'
   union all
   select 'function', p.oid::regprocedure::text, md5(p.prosrc) from pg_proc p where p.pronamespace = 'public'::regnamespace)
  -- Functions a LATER migration redefines on purpose: re-applying this one
  -- restores its own body, which is expected (20250420108600 installs the
  -- skill tags from the org's sport pack).
  except
  (select 'function', 'growth_install_default_tags()', h from pdc_before where n = 'growth_install_default_tags()')
  -- 20250420108800 (SEC-03 hardening) adds an org filter to ride_on_roster /
  -- growth_notes_shared and a rate limit to player_self_join on purpose.
  except
  (select 'function', n, h from pdc_before
    where n in ('ride_on_roster(uuid,uuid)', 'growth_notes_shared(uuid)', 'player_self_join(text,jsonb)'))),
  'second apply of the migration changes no policy or function');
select pdc.ok((select count(*) from public.skill_tags where code like 'pdc_tag_%') = 2, 'second apply keeps the data');
