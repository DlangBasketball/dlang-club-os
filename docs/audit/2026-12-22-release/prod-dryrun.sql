-- ============================================================================
-- Release 2026-12-22: PRODUCTION DRY RUN (changes nothing).
--
-- The release migrations, concatenated in lexical order, inside
--   begin; set local lock_timeout = '5s'; ... rollback;
-- Generated from supabase/migrations (do not edit by hand; see RUNBOOK.md §3).
--
-- How the summary survives the rollback: the numbers are written with
-- setval() into session TEMP sequences created and committed BEFORE "begin". setval is not
-- transactional, so the values are still there after "rollback", and the LAST
-- statement of this file is one SELECT that returns them (the HTTP query
-- runner returns only the last result set).
--
-- Requirements: send the whole file as ONE request on ONE session, and the
-- runner must NOT wrap it in its own transaction (if the final select fails
-- with "relation ... does not exist", it did: use psql instead:
--   psql "$PROD_DB_URL" -X -v ON_ERROR_STOP=1 -f docs/audit/2026-12-22-release/prod-dryrun.sql).
-- Any error inside the migrations aborts the request with that error: that is
-- a failed dry run (nothing is changed either way).
--
-- Expected summary on production (see RUNBOOK.md §3 for the meaning):
--   completed = 1, new_tables_before = 0, new_tables_after = 12,
--   provision_tenant_overloads = 1, my_ids_policies_public_before = 99,
--   my_ids_policies_public_after = 0, policies_delta = 38,
--   anon_exec_my_ids_helpers_after = 0, sport_packs_after = 10,
--   public_signup_enabled_after = 0
-- Migrations: 20250420108400 20250420108500 20250420108600 20250420108700 20250420108800 20250420108900 20250420109000 20250420109100
-- ============================================================================

drop sequence if exists pg_temp.dry_completed;
drop sequence if exists pg_temp.dry_new_tables_before;
drop sequence if exists pg_temp.dry_new_tables_after;
drop sequence if exists pg_temp.dry_provision_overloads;
drop sequence if exists pg_temp.dry_myids_before;
drop sequence if exists pg_temp.dry_myids_after;
drop sequence if exists pg_temp.dry_policies_before;
drop sequence if exists pg_temp.dry_policies_after;
drop sequence if exists pg_temp.dry_anon_helpers_after;
drop sequence if exists pg_temp.dry_sport_packs_after;
drop sequence if exists pg_temp.dry_signup_after;
create temp sequence dry_completed minvalue -1 start -1;
create temp sequence dry_new_tables_before minvalue -1 start -1;
create temp sequence dry_new_tables_after minvalue -1 start -1;
create temp sequence dry_provision_overloads minvalue -1 start -1;
create temp sequence dry_myids_before minvalue -1 start -1;
create temp sequence dry_myids_after minvalue -1 start -1;
create temp sequence dry_policies_before minvalue -1 start -1;
create temp sequence dry_policies_after minvalue -1 start -1;
create temp sequence dry_anon_helpers_after minvalue -1 start -1;
create temp sequence dry_sport_packs_after minvalue -1 start -1;
create temp sequence dry_signup_after minvalue -1 start -1;
-- Commit the sequences on their own. When the whole file arrives as ONE
-- simple-query message, the statements above would otherwise be folded into
-- the transaction below and undone by its rollback. (psql may warn "there is
-- no transaction in progress": harmless.)
commit;

begin;
set local lock_timeout = '5s';
set local statement_timeout = '120s';

select setval('pg_temp.dry_new_tables_before',
         (select count(*) from pg_class where relnamespace = 'public'::regnamespace and relname = any (array['sport_packs','sport_pack_positions','sport_pack_stats','sport_pack_session_types','sport_pack_rubric_skills','sport_pack_season_phases','sport_pack_events','sport_pack_levels','sport_pack_terms','org_sport_packs','platform_settings','platform_leads']::name[])), true),
       setval('pg_temp.dry_myids_before',
         (select count(*) from pg_policies where (coalesce(qual, '') || coalesce(with_check, '')) ~ 'my_[a-z_]+_ids\(' and roles && array['public', 'anon']::name[]), true),
       setval('pg_temp.dry_policies_before', (select count(*) from pg_policies), true);

-- ======================================================================
-- >>> 20250420108400_capture_prod_drift.sql
-- ======================================================================
-- ============================================================================
-- SEC-03: capture production-only schema (drift) in the repo
--
-- Production had objects that no repo migration created (found by comparing
-- the public-schema catalog of production with a fresh apply of every repo
-- migration; see docs/audit/2026-12-20/fixes/SEC-03-drift.md):
--   1. 9 columns on existing tables (events.rsvp_deadline, events.enable_carpool,
--      events.enable_roll_call, ...) and 4 check constraints on them;
--   2. 54 functions (my_*_ids() policy helpers, carpool ride_*, growth_*,
--      player self-join, game_day, ...), captured verbatim with
--      pg_get_functiondef, plus their production EXECUTE grants;
--   3. 10 tables (attendance_sheet_reminders, growth_months, growth_notes,
--      member_offers, player_badges, problem_reports, ride_passengers,
--      ride_vehicles, session_pulses, skill_tags) with constraints, indexes,
--      RLS, policies and production grants;
--   4. 15 triggers;
--   5. 28 policies (26 on the new tables, 2 on event_rsvps);
--   6. 4 functions whose production body is newer than the repo body;
--   7. 2 check constraints production widened (relation 'self');
--   8. 638 policies production rewrote for performance (initplan
--      "(select f())" wrappers and the memoised my_*_ids() arrays). They are
--      aligned with ALTER POLICY (same name, command and roles).
--
-- Rules: additive and idempotent; production definitions verbatim; nothing is
-- dropped (step 7 swaps a CHECK constraint only where its definition differs
-- from production, so it is a no-op on production). Applying this file to
-- production must change nothing; verify with a BEGIN ... ROLLBACK dry run and
-- the catalog diff before any apply. Grants: production runs Postgres 17, the
-- repo test database Postgres 16, so the MAINTAIN table privilege is left as it
-- is (neither granted nor revoked).
-- ============================================================================

set check_function_bodies = off;

-- 1. Columns on existing tables ------------------------------------------------
alter table public.athletes add column if not exists share_self_eval boolean default true not null;
alter table public.billing_entities add column if not exists accepts_online_payments boolean default true not null;
alter table public.events add column if not exists enable_carpool boolean default true not null;
alter table public.events add column if not exists enable_roll_call boolean default true not null;
alter table public.events add column if not exists rsvp_deadline timestamp with time zone;
alter table public.program_divisions add column if not exists genders text[];
alter table public.program_packages add column if not exists division_ids uuid[];
alter table public.programs add column if not exists billing_activity text;
alter table public.team_absence_reports add column if not exists source text default 'report'::text not null;

-- 2. Production-only functions (verbatim) ---------------------------------------
-- attendance_apply_replies(p_event uuid, p_expected_version integer, p_others text, p_request_id uuid)
CREATE OR REPLACE FUNCTION public.attendance_apply_replies(p_event uuid, p_expected_version integer, p_others text DEFAULT NULL::text, p_request_id uuid DEFAULT NULL::uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_ev   public.events%rowtype;
  s      public.team_attendance_sheets%rowtype;
  m      public.team_attendance_marks%rowtype;
  v_prev jsonb;
  v_new  text;
  v_n    integer := 0;
  v_version integer;
begin
  if p_others is not null and p_others <> 'present' then raise exception 'INVALID_STATUS' using errcode = 'P0001'; end if;
  v_ev := public.ta_event_for_write(p_event);
  v_prev := public.ta_replay(p_request_id, 'apply_replies');
  if v_prev is not null then return v_prev; end if;
  s := public.ta_lock_sheet(p_event);
  v_prev := public.ta_replay(p_request_id, 'apply_replies');
  if v_prev is not null then return v_prev; end if;
  if v_ev.status = 'cancelled' then raise exception 'EVENT_CANCELLED' using errcode = 'P0001'; end if;
  if s.status = 'final' then raise exception 'SHEET_FINAL' using errcode = 'P0001'; end if;
  if p_expected_version is distinct from s.version then
    return jsonb_build_object('ok', false, 'code', 'VERSION_CONFLICT', 'version', s.version);
  end if;
  for m in select * from public.team_attendance_marks where sheet_id = s.id and status = 'unmarked' for update loop
    v_new := case
      when public.ta_active_report(p_event, m.athlete_id) is not null then 'excused'
      when exists (select 1 from public.event_rsvps r where r.event_id = p_event and r.athlete_id = m.athlete_id
                      and r.status::text = 'not_going') then 'excused'
      when exists (select 1 from public.event_rsvps r where r.event_id = p_event and r.athlete_id = m.athlete_id
                      and r.status::text = 'going') then 'present'
      else p_others end;
    continue when v_new is null;
    update public.team_attendance_marks set status = v_new, rev = rev + 1, updated_by = auth.uid(), marked_at = now()
     where id = m.id;
    perform public.ta_write_history(m, 'unmarked', v_new, case when s.status = 'reopened' then 'reopened' else 'draft' end,
                                    null, p_request_id);
    v_n := v_n + 1;
  end loop;
  v_version := s.version;
  if v_n > 0 then
    update public.team_attendance_sheets
       set version = version + 1, submitted_by = coalesce(submitted_by, auth.uid()), submitted_at = coalesce(submitted_at, now())
     where id = s.id returning version into v_version;
  end if;
  return public.ta_remember(p_request_id, 'apply_replies', s.id,
    jsonb_build_object('ok', true, 'version', v_version, 'changed', v_n));
end;
$function$;

-- attendance_reply_counts(p_events uuid[])
CREATE OR REPLACE FUNCTION public.attendance_reply_counts(p_events uuid[])
 RETURNS TABLE(event_id uuid, roster integer, going integer, not_going integer, no_reply integer)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  with ev as (
    select e.* from public.events e
     where e.id = any(coalesce(p_events, '{}'::uuid[])) and e.org_id = public.current_org_id()
       and e.team_id is not null and (public.is_admin() or public.coach_can_run_event(e.id))
     limit 100
  ), ro as (
    select ev.id as event_id, r.athlete_id
      from ev cross join lateral public.ta_roster_on(ev.team_id, (ev.starts_at at time zone public.ta_tz(ev.org_id))::date) r
  ), st as (
    select ro.event_id, ro.athlete_id,
           case when exists (select 1 from public.team_absence_reports x where x.event_id = ro.event_id and x.athlete_id = ro.athlete_id
                               and x.status in ('reported', 'acknowledged')) then 'not_going'
                else (select rv.status::text from public.event_rsvps rv where rv.event_id = ro.event_id and rv.athlete_id = ro.athlete_id) end as reply
      from ro
  )
  select ev.id,
         (select count(*)::int from st where st.event_id = ev.id),
         (select count(*)::int from st where st.event_id = ev.id and st.reply = 'going'),
         (select count(*)::int from st where st.event_id = ev.id and st.reply = 'not_going'),
         (select count(*)::int from st where st.event_id = ev.id and (st.reply is null or st.reply = 'maybe'))
    from ev;
$function$;

-- attendance_sheet_reminders_claim(p_limit integer)
CREATE OR REPLACE FUNCTION public.attendance_sheet_reminders_claim(p_limit integer DEFAULT 500)
 RETURNS TABLE(org_id uuid, profile_id uuid, event_id uuid, team_name text, starts_at timestamp with time zone)
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  return query
  with due as (
    select distinct e.org_id, c.profile_id, e.id as event_id, t.name as team_name, e.starts_at
      from public.events e
      join public.teams t on t.id = e.team_id
      join public.team_coaches tc on tc.team_id = e.team_id and tc.role in ('head', 'assistant')
      join public.coaches c on c.id = tc.coach_id and c.is_active and c.profile_id is not null
     where e.status <> 'cancelled' and e.type::text = any(public.ta_sheet_types())
       and e.ends_at < now() - interval '8 hours' and e.ends_at > now() - interval '7 days'
       and public.ta_event_tracked(e.id)
       and not exists (select 1 from public.team_attendance_sheets s where s.event_id = e.id and s.status = 'final')
       and not exists (select 1 from public.attendance_sheet_reminders x where x.event_id = e.id and x.profile_id = c.profile_id)
     limit greatest(1, least(coalesce(p_limit, 500), 2000))
  ), ins as (
    insert into public.attendance_sheet_reminders (org_id, event_id, profile_id)
    select d.org_id, d.event_id, d.profile_id from due d
    on conflict do nothing
    returning attendance_sheet_reminders.event_id, attendance_sheet_reminders.profile_id
  )
  select d.org_id, d.profile_id, d.event_id, d.team_name, d.starts_at
    from due d join ins on ins.event_id = d.event_id and ins.profile_id = d.profile_id;
end;
$function$;

-- billing_entity_set_online_payments(p_entity uuid, p_accepts boolean)
CREATE OR REPLACE FUNCTION public.billing_entity_set_online_payments(p_entity uuid, p_accepts boolean)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_org uuid := public.current_org_id();
  e public.billing_entities;
begin
  if v_org is null or not public.is_admin() then raise exception 'NOT_AUTHORIZED' using errcode = 'P0001'; end if;
  if p_entity is null or p_accepts is null then raise exception 'INVALID_VALUE' using errcode = 'P0001'; end if;
  update public.billing_entities
     set accepts_online_payments = p_accepts
   where id = p_entity and org_id = v_org
  returning * into e;
  if not found then raise exception 'BILLING_ENTITY_NOT_FOUND' using errcode = 'P0002'; end if;
  return jsonb_build_object('id', e.id, 'accepts_online_payments', e.accepts_online_payments);
end $function$;

-- game_day(p_event uuid)
CREATE OR REPLACE FUNCTION public.game_day(p_event uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare e public.events; v_staff boolean; v_mine uuid[]; v_me uuid := auth.uid(); v_self uuid := public.current_player_athlete_id();
begin
  e := public.ride_game(p_event);
  if e.id is null or not public.ride_can_view(e.id) then raise exception 'NOT_FOUND' using errcode = 'P0001'; end if;
  v_staff := public.can_manage_event(e.id);
  v_mine := public.my_guarded_athlete_ids();
  return jsonb_build_object(
    'event', jsonb_build_object(
      'id', e.id, 'team_id', e.team_id, 'type', e.type, 'title', e.title, 'opponent', e.opponent, 'home_away', e.home_away,
      'starts_at', e.starts_at, 'ends_at', e.ends_at, 'status', e.status,
      'enable_roll_call', e.enable_roll_call, 'rsvp_deadline', e.rsvp_deadline, 'enable_carpool', e.enable_carpool,
      'open', public.ride_event_open(e),
      'rsvp_open', public.ride_event_open(e) and e.enable_roll_call and (e.rsvp_deadline is null or e.rsvp_deadline > now())),
    'can_manage', v_staff,
    'can_ride_alone', v_self is not null and public.player_can_ride_alone(v_self),
    'min_ride_age', public.player_min_ride_age(e.org_id),
    'roster', coalesce((
      select jsonb_agg(jsonb_build_object(
               'athlete_id', a.id, 'name', a.first_name, 'status', r.status,
               'mine', a.id = any (v_mine), 'self', a.player_profile_id = v_me,
               'by_player', coalesce(r.responded_by = a.player_profile_id, false),
               'vehicle_id', p.vehicle_id) order by a.first_name)
        from public.team_memberships tm
        join public.athletes a on a.id = tm.athlete_id and a.archived_at is null
        left join public.event_rsvps r on r.event_id = e.id and r.athlete_id = a.id
        left join public.ride_passengers p on p.event_id = e.id and p.athlete_id = a.id
       where tm.team_id = e.team_id and tm.status <> 'inactive'), '[]'::jsonb),
    'vehicles', coalesce((
      select jsonb_agg(jsonb_build_object(
               'id', v.id, 'kind', v.kind, 'seats_total', v.seats_total,
               'driver', case when v.kind = 'parent' then split_part(coalesce(pr.full_name, ''), ' ', 1) end,
               'departure_location', v.departure_location, 'departs_at', v.departs_at, 'pickup_note', v.pickup_note,
               'mine', v.driver_profile_id = v_me, 'own_family', v.family_id is not null and exists (
                   select 1 from public.family_members fm where fm.family_id = v.family_id and fm.profile_id = v_me),
               'family_id', v.family_id,
               'riders', coalesce((select jsonb_agg(jsonb_build_object('athlete_id', a.id, 'name', a.first_name) order by p.created_at)
                                     from public.ride_passengers p join public.athletes a on a.id = p.athlete_id
                                    where p.vehicle_id = v.id), '[]'::jsonb))
             order by (v.kind = 'team_van') desc, v.created_at)
        from public.ride_vehicles v
        left join public.profiles pr on pr.id = v.driver_profile_id
       where v.event_id = e.id and v.status = 'active'), '[]'::jsonb)
  );
end $function$;

-- gc_hold_hours_for(p_relation text)
CREATE OR REPLACE FUNCTION public.gc_hold_hours_for(p_relation text)
 RETURNS integer
 LANGUAGE sql
 IMMUTABLE
 SET search_path TO 'public'
AS $function$
  select case when p_relation = 'self' then 48 else public.gc_hold_hours() end
$function$;

-- growth_age(p_dob date, p_on date)
CREATE OR REPLACE FUNCTION public.growth_age(p_dob date, p_on date)
 RETURNS integer
 LANGUAGE sql
 IMMUTABLE
AS $function$
  select extract(year from age(p_on, p_dob))::int;
$function$;

-- growth_bypass_month(p_org uuid, p_month date)
CREATE OR REPLACE FUNCTION public.growth_bypass_month(p_org uuid, p_month date)
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_n integer;
begin
  if not (public.is_service_caller() or (p_org = public.current_org_id() and public.is_admin())) then
    raise exception 'NOT_AUTHORIZED';
  end if;
  update public.growth_months set status = 'awaiting_coach', player_skipped = true
   where org_id = p_org and month = date_trunc('month', p_month)::date and status = 'awaiting_player';
  get diagnostics v_n = row_count;
  return v_n;
end $function$;

-- growth_install_default_tags()
CREATE OR REPLACE FUNCTION public.growth_install_default_tags()
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_org uuid := public.current_org_id(); v_n integer;
begin
  if v_org is null or not public.is_admin() then raise exception 'NOT_AUTHORIZED'; end if;
  insert into public.skill_tags (org_id, code, category, sort_order)
  select v_org, t.code, t.category, t.ord
    from (values
      ('dribbling', 'offense', 1), ('finishing', 'offense', 2), ('shooting', 'offense', 3), ('passing', 'offense', 4),
      ('on_ball_defense', 'defense', 5), ('help_defense', 'defense', 6), ('rebounding', 'defense', 7), ('transition_defense', 'defense', 8),
      ('effort', 'iq_mindset', 9), ('communication', 'iq_mindset', 10), ('spacing', 'iq_mindset', 11), ('composure', 'iq_mindset', 12)
    ) as t(code, category, ord)
  on conflict (org_id, code) where code is not null do nothing;
  get diagnostics v_n = row_count;
  return v_n;
end $function$;

-- growth_is_family_of(p_athlete uuid)
CREATE OR REPLACE FUNCTION public.growth_is_family_of(p_athlete uuid)
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select exists (
    select 1 from public.athletes a
     where a.id = p_athlete and a.org_id = public.current_org_id()
       and (p_athlete = public.current_player_athlete_id() or p_athlete = any (public.my_guarded_athlete_ids()))
  );
$function$;

-- growth_is_staff_of(p_athlete uuid)
CREATE OR REPLACE FUNCTION public.growth_is_staff_of(p_athlete uuid)
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select exists (
    select 1 from public.athletes a
     where a.id = p_athlete and a.org_id = public.current_org_id()
       and (public.is_admin() or p_athlete = any (public.my_coached_athlete_ids()))
  );
$function$;

-- growth_notes_shared(p_athlete uuid)
CREATE OR REPLACE FUNCTION public.growth_notes_shared(p_athlete uuid)
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select coalesce((select a.share_self_eval or public.growth_age(a.dob, current_date) < 15
                     from public.athletes a where a.id = p_athlete), false);
$function$;

-- growth_open_month(p_org uuid, p_month date, p_team uuid)
CREATE OR REPLACE FUNCTION public.growth_open_month(p_org uuid, p_month date, p_team uuid DEFAULT NULL::uuid)
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_n integer; v_month date := date_trunc('month', p_month)::date;
begin
  if not (public.is_service_caller() or (p_org = public.current_org_id() and public.is_admin())) then
    raise exception 'NOT_AUTHORIZED';
  end if;
  insert into public.growth_months (org_id, athlete_id, month)
  select distinct p_org, tm.athlete_id, v_month
    from public.team_memberships tm
    join public.teams t on t.id = tm.team_id and t.org_id = p_org
    join public.athletes a on a.id = tm.athlete_id and a.org_id = p_org
   where (p_team is null or tm.team_id = p_team)
     and a.archived_at is null and a.status not in ('erased', 'archived')
     and (tm.left_on is null or tm.left_on >= v_month)
  on conflict (athlete_id, month) do nothing;
  get diagnostics v_n = row_count;
  return v_n;
end $function$;

-- growth_publish(p_month_id uuid, p_glow uuid, p_glow_text text, p_grow uuid, p_grow_text text)
CREATE OR REPLACE FUNCTION public.growth_publish(p_month_id uuid, p_glow uuid, p_glow_text text, p_grow uuid, p_grow_text text)
 RETURNS text[]
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v public.growth_months;
  v_season text;
  v_new text[] := '{}';
  v_streak integer;
begin
  select * into v from public.growth_months where id = p_month_id for update;
  if not found or not public.growth_is_staff_of(v.athlete_id) then raise exception 'NOT_FOUND'; end if;
  if v.status = 'published' then raise exception 'CLOSED'; end if;
  if not (public.growth_tag_ok(v.org_id, p_glow) and public.growth_tag_ok(v.org_id, p_grow)) or p_glow = p_grow then
    raise exception 'INVALID_TAGS';
  end if;

  update public.growth_months
     set glow_tag_id = p_glow, glow_text = nullif(left(btrim(coalesce(p_glow_text, '')), 500), ''),
         grow_tag_id = p_grow, grow_text = nullif(left(btrim(coalesce(p_grow_text, '')), 500), ''),
         player_skipped = (v.status = 'awaiting_player') or v.player_skipped,
         status = 'published', published_at = now(), published_by = auth.uid(),
         coach_id = coalesce(public.current_coach_id(), coach_id),
         superpower_confirmed = p_glow in (coalesce(v.strength_1_id, '00000000-0000-0000-0000-000000000000'::uuid),
                                           coalesce(v.strength_2_id, '00000000-0000-0000-0000-000000000000'::uuid)),
         locked_in_focus = coalesce(p_grow = v.weakness_id, false),
         drill_exercise_id = (select t.drill_exercise_id from public.skill_tags t where t.id = p_grow)
   where id = p_month_id
   returning * into v;

  v_season := public.growth_season(v.month);

  -- LEVEL_UP: this month's Glow was a Grow in an earlier published month.
  if exists (select 1 from public.growth_months p
              where p.athlete_id = v.athlete_id and p.status = 'published' and p.month < v.month and p.grow_tag_id = v.glow_tag_id) then
    insert into public.player_badges (org_id, athlete_id, code, season, month_id)
    values (v.org_id, v.athlete_id, 'level_up', v_season, v.id)
    on conflict (athlete_id, code, season) do nothing;
    if found then v_new := array_append(v_new, 'level_up'); end if;
  end if;

  -- MIRROR_MASTER: the player's weakness matched the coach's Grow 3 months in a row.
  select count(*) into v_streak from (
    select p.month, p.locked_in_focus from public.growth_months p
     where p.athlete_id = v.athlete_id and p.status = 'published' and p.month <= v.month and p.month > v.month - interval '3 months'
  ) s where s.locked_in_focus;
  if v_streak >= 3 then
    insert into public.player_badges (org_id, athlete_id, code, season, month_id)
    values (v.org_id, v.athlete_id, 'mirror_master', v_season, v.id)
    on conflict (athlete_id, code, season) do nothing;
    if found then v_new := array_append(v_new, 'mirror_master'); end if;
  end if;

  -- IRON_STREAK: the player answered the Mirror Check themselves 4 months in a row.
  select count(*) into v_streak from public.growth_months p
   where p.athlete_id = v.athlete_id and p.month <= v.month and p.month > v.month - interval '4 months'
     and p.player_submitted_at is not null and not p.player_skipped;
  if v_streak >= 4 then
    insert into public.player_badges (org_id, athlete_id, code, season, month_id)
    values (v.org_id, v.athlete_id, 'iron_streak', v_season, v.id)
    on conflict (athlete_id, code, season) do nothing;
    if found then v_new := array_append(v_new, 'iron_streak'); end if;
  end if;

  return v_new;
end $function$;

-- growth_save_pulse(p_athlete uuid, p_event uuid, p_date date, p_type text, p_effort smallint, p_focus smallint, p_execution smallint, p_cue text)
CREATE OR REPLACE FUNCTION public.growth_save_pulse(p_athlete uuid, p_event uuid, p_date date, p_type text, p_effort smallint, p_focus smallint, p_execution smallint, p_cue text)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_org uuid := public.current_org_id(); v_id uuid;
begin
  if not public.growth_is_staff_of(p_athlete) then raise exception 'NOT_AUTHORIZED'; end if;
  if p_event is not null and not exists (select 1 from public.events e where e.id = p_event and e.org_id = v_org) then
    raise exception 'EVENT_NOT_FOUND';
  end if;
  if p_event is not null then
    select id into v_id from public.session_pulses where event_id = p_event and athlete_id = p_athlete;
  end if;
  if v_id is null then
    insert into public.session_pulses (org_id, athlete_id, coach_id, event_id, session_date, session_type, effort, focus, execution, quick_cue, created_by)
    values (v_org, p_athlete, public.current_coach_id(), p_event, coalesce(p_date, current_date), coalesce(p_type, 'training'),
            p_effort, p_focus, p_execution, nullif(btrim(p_cue), ''), auth.uid())
    returning id into v_id;
  else
    update public.session_pulses
       set effort = p_effort, focus = p_focus, execution = p_execution,
           quick_cue = nullif(btrim(p_cue), ''), session_type = coalesce(p_type, session_type),
           coach_id = coalesce(public.current_coach_id(), coach_id)
     where id = v_id;
  end if;
  return v_id;
end $function$;

-- growth_save_wrapup(p_month_id uuid, p_glow uuid, p_glow_text text, p_grow uuid, p_grow_text text)
CREATE OR REPLACE FUNCTION public.growth_save_wrapup(p_month_id uuid, p_glow uuid, p_glow_text text, p_grow uuid, p_grow_text text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v public.growth_months;
begin
  select * into v from public.growth_months where id = p_month_id for update;
  if not found or not public.growth_is_staff_of(v.athlete_id) then raise exception 'NOT_FOUND'; end if;
  if v.status = 'published' then raise exception 'CLOSED'; end if;
  if (p_glow is not null and not public.growth_tag_ok(v.org_id, p_glow)) or (p_grow is not null and not public.growth_tag_ok(v.org_id, p_grow)) then
    raise exception 'INVALID_TAGS';
  end if;
  update public.growth_months
     set glow_tag_id = p_glow, glow_text = nullif(left(btrim(coalesce(p_glow_text, '')), 500), ''),
         grow_tag_id = p_grow, grow_text = nullif(left(btrim(coalesce(p_grow_text, '')), 500), ''),
         coach_id = coalesce(public.current_coach_id(), coach_id)
   where id = p_month_id;
end $function$;

-- growth_season(p_month date)
CREATE OR REPLACE FUNCTION public.growth_season(p_month date)
 RETURNS text
 LANGUAGE sql
 IMMUTABLE
AS $function$
  select case when extract(month from p_month) >= 8
              then to_char(p_month, 'YYYY') || '-' || to_char((p_month + interval '1 year'), 'YY')
              else to_char((p_month - interval '1 year'), 'YYYY') || '-' || to_char(p_month, 'YY') end;
$function$;

-- growth_set_note_sharing(p_share boolean)
CREATE OR REPLACE FUNCTION public.growth_set_note_sharing(p_share boolean)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_athlete uuid := public.current_player_athlete_id(); v_dob date;
begin
  if v_athlete is null then raise exception 'NOT_AUTHORIZED'; end if;
  select dob into v_dob from public.athletes where id = v_athlete;
  if public.growth_age(v_dob, current_date) < 15 then raise exception 'TOO_YOUNG'; end if;
  update public.athletes set share_self_eval = coalesce(p_share, true) where id = v_athlete;
end $function$;

-- growth_submit_mirror(p_month_id uuid, p_strength_1 uuid, p_strength_2 uuid, p_weakness uuid, p_note text)
CREATE OR REPLACE FUNCTION public.growth_submit_mirror(p_month_id uuid, p_strength_1 uuid, p_strength_2 uuid, p_weakness uuid, p_note text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v public.growth_months;
begin
  select * into v from public.growth_months where id = p_month_id for update;
  if not found or v.org_id is distinct from public.current_org_id() or not public.growth_is_family_of(v.athlete_id) then
    raise exception 'NOT_FOUND';
  end if;
  if v.status <> 'awaiting_player' then raise exception 'CLOSED'; end if;
  if not (public.growth_tag_ok(v.org_id, p_strength_1) and public.growth_tag_ok(v.org_id, p_strength_2) and public.growth_tag_ok(v.org_id, p_weakness))
     or p_strength_1 = p_strength_2 or p_weakness in (p_strength_1, p_strength_2) then
    raise exception 'INVALID_TAGS';
  end if;
  update public.growth_months
     set strength_1_id = p_strength_1, strength_2_id = p_strength_2, weakness_id = p_weakness,
         player_submitted_at = now(), player_submitted_by = auth.uid(), player_skipped = false, status = 'awaiting_coach'
   where id = p_month_id;
  if nullif(btrim(coalesce(p_note, '')), '') is not null then
    insert into public.growth_notes (month_id, org_id, athlete_id, note)
    values (p_month_id, v.org_id, v.athlete_id, left(btrim(p_note), 280))
    on conflict (month_id) do update set note = excluded.note;
  end if;
end $function$;

-- growth_tag_ok(p_org uuid, p_tag uuid)
CREATE OR REPLACE FUNCTION public.growth_tag_ok(p_org uuid, p_tag uuid)
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select p_tag is not null and exists (select 1 from public.skill_tags t where t.id = p_tag and t.org_id = p_org and t.is_active);
$function$;

-- member_offers_check_program()
CREATE OR REPLACE FUNCTION public.member_offers_check_program()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  if new.program_id is not null
     and not exists (select 1 from public.programs p where p.id = new.program_id and p.org_id = new.org_id) then
    raise exception 'CROSS_ORG_REFERENCE: program_id' using errcode = 'P0001';
  end if;
  return new;
end $function$;

-- my_coach_program_ids()
CREATE OR REPLACE FUNCTION public.my_coach_program_ids()
 RETURNS uuid[]
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select coalesce(array_agg(distinct ps.program_id), '{}'::uuid[])
    from public.program_sessions ps
   where ps.coach_id = public.current_coach_id();
$function$;

-- my_coach_team_ids()
CREATE OR REPLACE FUNCTION public.my_coach_team_ids()
 RETURNS uuid[]
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select coalesce(array_agg(distinct tc.team_id), '{}'::uuid[])
    from public.team_coaches tc
   where tc.coach_id = public.current_coach_id();
$function$;

-- my_coached_athlete_ids()
CREATE OR REPLACE FUNCTION public.my_coached_athlete_ids()
 RETURNS uuid[]
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  with c as (select public.current_coach_id() as id)
  select coalesce(array_agg(distinct x.athlete_id), '{}'::uuid[]) from (
    select r.athlete_id from public.registrations r
      join public.program_sessions ps on ps.program_id = r.program_id, c
     where ps.coach_id = c.id and r.status::text in ('confirmed', 'completed')
    union
    select b.athlete_id from public.training_bookings b, c where b.coach_id = c.id
    union
    select m.athlete_id from public.attendance_marks m
      join public.attendance_sessions s on s.id = m.attendance_session_id, c
     where s.coach_id = c.id
    union
    select tm.athlete_id from public.team_memberships tm
      join public.team_coaches tc on tc.team_id = tm.team_id, c
     where tc.coach_id = c.id
  ) x
  where x.athlete_id is not null;
$function$;

-- my_guarded_athlete_ids()
CREATE OR REPLACE FUNCTION public.my_guarded_athlete_ids()
 RETURNS uuid[]
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select coalesce(array_agg(distinct a.id), '{}'::uuid[])
    from public.athletes a
    join public.family_members fm on fm.family_id = a.family_id
   where public.mode_allows_scope('guardian')
     and fm.profile_id = auth.uid()
     and a.org_id = public.current_org_id();
$function$;

-- my_guarded_family_ids()
CREATE OR REPLACE FUNCTION public.my_guarded_family_ids()
 RETURNS uuid[]
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select coalesce(array_agg(distinct fm.family_id), '{}'::uuid[])
    from public.family_members fm
    join public.families f on f.id = fm.family_id
   where public.mode_allows_scope('guardian')
     and fm.profile_id = auth.uid()
     and f.org_id = public.current_org_id();
$function$;

-- my_guardian_program_ids()
CREATE OR REPLACE FUNCTION public.my_guardian_program_ids()
 RETURNS uuid[]
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select coalesce(array_agg(distinct r.program_id), '{}'::uuid[])
    from public.registrations r
    join public.athletes a on a.id = r.athlete_id
    join public.family_members fm on fm.family_id = a.family_id
   where fm.profile_id = auth.uid() and a.org_id = public.current_org_id();
$function$;

-- my_guardian_team_ids()
CREATE OR REPLACE FUNCTION public.my_guardian_team_ids()
 RETURNS uuid[]
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select coalesce(array_agg(distinct tm.team_id), '{}'::uuid[])
    from public.team_memberships tm
    join public.athletes a on a.id = tm.athlete_id
    join public.family_members fm on fm.family_id = a.family_id
   where tm.status <> 'inactive' and fm.profile_id = auth.uid()
     and tm.org_id = public.current_org_id();
$function$;

-- my_linked_athlete_ids(p_permission text)
CREATE OR REPLACE FUNCTION public.my_linked_athlete_ids(p_permission text)
 RETURNS uuid[]
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select coalesce(array_agg(distinct l.athlete_id), '{}'::uuid[])
    from public.athlete_guardian_links l
    join public.athletes a on a.id = l.athlete_id
   where auth.uid() is not null
     and public.mode_allows_scope('guardian')
     and l.profile_id = auth.uid() and l.status = 'active'
     and l.org_id = public.current_org_id() and a.org_id = l.org_id
     and a.archived_at is null and a.merged_into_id is null and a.status not in ('erased', 'archived')
     and case p_permission
           when 'view' then true
           when 'register' then l.can_register
           when 'pay' then l.can_pay
           when 'medical' then l.can_see_medical
           when 'emails' then l.receives_emails
           when 'edit_profile' then l.can_edit_profile
           when 'consent' then l.can_consent and public.org_carer_consent_enabled(l.org_id)
           else false end;
$function$;

-- my_readable_event_ids()
CREATE OR REPLACE FUNCTION public.my_readable_event_ids()
 RETURNS uuid[]
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  with u as (
    select public.is_finance() as fin, public.has_role('coach') as coach,
           public.is_any_guardian() as any_guardian, public.my_guardian_team_ids() as teams,
           public.current_org_id() as org
  )
  select coalesce(array_agg(e.id), '{}'::uuid[])
    from public.events e, u
   where e.org_id = u.org
     and (u.fin or u.coach
          or (e.team_id is not null and e.team_id = any(u.teams))
          or (e.team_id is null and u.any_guardian));
$function$;

-- my_viewer_session_ids()
CREATE OR REPLACE FUNCTION public.my_viewer_session_ids()
 RETURNS uuid[]
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  with u as (
    select public.my_guarded_athlete_ids() as kids, public.current_player_athlete_id() as me,
           public.current_org_id() as org
  )
  select coalesce(array_agg(distinct b.session_id), '{}'::uuid[])
    from public.training_bookings b, u
   where b.org_id = u.org
     and (b.athlete_id = any(u.kids) or b.athlete_id = u.me);
$function$;

-- player_app_can_pair(p_athlete uuid)
CREATE OR REPLACE FUNCTION public.player_app_can_pair(p_athlete uuid)
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select exists (
    select 1 from public.athletes a
      join public.family_members fm on fm.family_id = a.family_id and fm.profile_id = auth.uid()
     where a.id = p_athlete and a.org_id = public.current_org_id() and a.archived_at is null
       and a.status not in ('archived', 'erased'));
$function$;

-- player_app_unlink(p_athlete uuid)
CREATE OR REPLACE FUNCTION public.player_app_unlink(p_athlete uuid)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_prev uuid; v_org uuid;
begin
  if not coalesce(public.player_app_can_pair(p_athlete), false) then raise exception 'NOT_AUTHORIZED' using errcode = '42501'; end if;
  select player_profile_id, org_id into v_prev, v_org from public.athletes where id = p_athlete for update;
  if v_prev is null then return null; end if;
  update public.athletes set player_profile_id = null, player_linked_at = null where id = p_athlete;
  perform public.ca_audit(v_org, 'player.unlink', 'athletes', p_athlete, jsonb_build_object('profile_id', v_prev, 'by', 'guardian'));
  return v_prev;
end $function$;

-- player_can_ride_alone(p_athlete uuid)
CREATE OR REPLACE FUNCTION public.player_can_ride_alone(p_athlete uuid)
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select coalesce((
    select a.dob is not null
       and a.dob <= (current_date - make_interval(years => public.player_min_ride_age(a.org_id)))::date
      from public.athletes a
     where a.id = p_athlete and a.id = public.current_player_athlete_id()), false);
$function$;

-- player_min_ride_age(p_org uuid)
CREATE OR REPLACE FUNCTION public.player_min_ride_age(p_org uuid)
 RETURNS integer
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select coalesce((
    select case when (s.settings->>'player_min_ride_age') ~ '^[0-9]{1,2}$' then (s.settings->>'player_min_ride_age')::integer end
      from public.app_settings s where s.org_id = p_org), 10);
$function$;

-- player_self_booking_min_age(p_org uuid)
CREATE OR REPLACE FUNCTION public.player_self_booking_min_age(p_org uuid)
 RETURNS integer
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select coalesce((
    select case when (s.settings->>'player_self_booking_min_age') ~ '^[0-9]{1,2}$'
                then (s.settings->>'player_self_booking_min_age')::integer end
      from public.app_settings s where s.org_id = p_org), 12);
$function$;

-- player_self_join(p_org_slug text, p_payload jsonb)
CREATE OR REPLACE FUNCTION public.player_self_join(p_org_slug text, p_payload jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_me     uuid := auth.uid();
  v_org    uuid;
  v_cur    uuid;
  v_first  text := btrim(coalesce(p_payload->>'first_name', ''));
  v_last   text := btrim(coalesce(p_payload->>'last_name', ''));
  v_gender text := lower(nullif(btrim(coalesce(p_payload->>'gender', '')), ''));
  v_gname  text := btrim(coalesce(p_payload->>'guardian_name', ''));
  v_gemail citext := nullif(lower(btrim(coalesce(p_payload->>'guardian_email', ''))), '');
  v_gphone text := nullif(btrim(coalesce(p_payload->>'guardian_phone', '')), '');
  v_dob    date;
  v_age    int;
  v_ath    uuid;
  v_fam    uuid;
  v_req    uuid;
begin
  if v_me is null then raise exception 'NOT_AUTHENTICATED' using errcode = '42501'; end if;
  v_org := public.gc_org_from_slug(p_org_slug);
  if v_org is null then raise exception 'CLUB_NOT_FOUND' using errcode = 'P0002'; end if;

  -- Already this club's player: reuse the record (idempotent).
  select a.id into v_ath from public.athletes a
   where a.org_id = v_org and a.player_profile_id = v_me and a.archived_at is null limit 1;

  if v_ath is null then
    -- Parents and staff book through their own app, never as a self-booking player.
    if exists (select 1 from public.family_members fm join public.families f on f.id = fm.family_id
                where fm.profile_id = v_me and f.org_id = v_org)
       or exists (select 1 from public.staff_roles where profile_id = v_me and org_id = v_org) then
      raise exception 'ADULT_ACCOUNT' using errcode = 'P0001';
    end if;
    select org_id into v_cur from public.profiles where id = v_me;
    if v_cur is not null and v_cur <> v_org then raise exception 'OTHER_CLUB' using errcode = 'P0001'; end if;

    if length(v_first) = 0 or length(v_first) > 80 or length(v_last) = 0 or length(v_last) > 80 then
      raise exception 'NAME_REQUIRED' using errcode = 'P0001';
    end if;
    v_dob := public.participant_read_dob(p_payload, v_org);
    v_age := extract(year from age(public.ta_today(v_org), v_dob))::int;
    if v_age < public.player_self_booking_min_age(v_org) then raise exception 'TOO_YOUNG' using errcode = 'P0001'; end if;
    if v_age >= 18 then raise exception 'ADULT_AGE' using errcode = 'P0001'; end if;
    if v_gender is null or v_gender not in ('male', 'female') then raise exception 'INVALID_SEX' using errcode = 'P0001'; end if;

    -- A child already known to the club is never claimed by a self sign-up
    -- (the parent sets up the phone from their app instead).
    if exists (select 1 from public.participant_matches(v_org, v_first, v_last, v_dob, v_me)) then
      raise exception 'ALREADY_IN_CLUB' using errcode = 'P0001';
    end if;
  end if;

  if length(v_gname) = 0 or length(v_gname) > 140 then raise exception 'GUARDIAN_NAME_REQUIRED' using errcode = 'P0001'; end if;
  if v_gemail is null or length(v_gemail) > 254 or v_gemail !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' then
    raise exception 'GUARDIAN_EMAIL_REQUIRED' using errcode = 'P0001';
  end if;
  if v_gphone is not null and length(v_gphone) > 40 then raise exception 'TOO_LONG' using errcode = 'P0001'; end if;
  if v_gemail = public.gc_auth_email() or v_gemail = (select email from public.profiles where id = v_me) then
    raise exception 'GUARDIAN_IS_BOOKER' using errcode = 'P0001';
  end if;

  if v_ath is null then
    update public.profiles set org_id = v_org where id = v_me and org_id is null;
    -- Holding guest family with NO members until the guardian consents.
    insert into public.families (org_id, name, contact_name, contact_email, phone, membership_status)
    values (v_org, left(v_gname, 120), v_gname, v_gemail, v_gphone, 'guest')
    returning id into v_fam;
    insert into public.athletes (org_id, family_id, first_name, last_name, dob, gender, status)
    values (v_org, v_fam, v_first, v_last, v_dob, v_gender, 'active')
    returning id into v_ath;
    if not public.ta_link_player(v_ath, v_me, v_org) then raise exception 'LINK_FAILED' using errcode = 'P0001'; end if;
    insert into public.participant_bookers (org_id, athlete_id, profile_id, scope, relation, display_name, display_dob)
    values (v_org, v_ath, v_me, 'status_only', 'self', left(v_first || ' ' || v_last, 170), v_dob)
    on conflict (athlete_id, profile_id) do update set relation = 'self';
  elsif not exists (select 1 from public.participant_bookers where athlete_id = v_ath and profile_id = v_me) then
    -- A player linked by their parent (QR) books for themselves: the guardian still consents per booking.
    insert into public.participant_bookers (org_id, athlete_id, profile_id, scope, relation, display_name, display_dob)
    select v_org, a.id, v_me, 'status_only', 'self', left(a.first_name || ' ' || a.last_name, 170), a.dob
      from public.athletes a where a.id = v_ath
    on conflict (athlete_id, profile_id) do nothing;
  end if;

  perform public.gc_expire_due(null);
  select id into v_req from public.guardian_consent_requests
   where org_id = v_org and athlete_id = v_ath and booker_profile_id = v_me and status = 'pending';
  if v_req is null then
    insert into public.guardian_consent_requests
      (org_id, athlete_id, booker_profile_id, guardian_name, guardian_email, guardian_phone, relation, existing_child)
    -- A player whose family already has guardians (set up by QR): the request goes to them.
    values (v_org, v_ath, v_me, v_gname, v_gemail, v_gphone, 'self',
            exists (select 1 from public.family_members fm join public.athletes a on a.family_id = fm.family_id where a.id = v_ath))
    returning id into v_req;
  else
    update public.guardian_consent_requests
       set guardian_name = v_gname, guardian_email = v_gemail, guardian_phone = v_gphone
     where id = v_req and token_hash is null;
  end if;

  insert into public.audit_logs (org_id, actor_id, action, target_table, target_id, new_data)
  values (v_org, v_me, 'participant.self_join', 'athletes', v_ath, jsonb_build_object('consent_request_id', v_req));

  return jsonb_build_object('ok', true, 'athlete_id', v_ath, 'consent_request_id', v_req);
end $function$;

-- program_applications_team_rules()
CREATE OR REPLACE FUNCTION public.program_applications_team_rules()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  ath   public.athletes;
  v_div uuid;
  v_ids uuid[];
begin
  -- Families and the public page: own age group or playing up; never down, gender rule kept.
  if tg_op = 'INSERT' and new.source in ('parent', 'public')
     and exists (select 1 from public.program_divisions where program_id = new.program_id and is_active) then
    select * into ath from public.athletes where id = new.athlete_id;
    if new.division_id is null or not public.selection_division_allows(new.division_id, ath.dob, ath.gender) then
      v_div := public.selection_fitting_division(new.program_id, ath.dob, ath.gender);
      if v_div is null then raise exception 'NO_DIVISION_FOR_PLAYER' using errcode = 'P0001'; end if;
      new.division_id := v_div;
    end if;
  end if;
  -- The package must be sold for the division.
  if new.package_id is not null and new.division_id is not null
     and (tg_op = 'INSERT' or new.package_id is distinct from old.package_id or new.division_id is distinct from old.division_id) then
    select division_ids into v_ids from public.program_packages where id = new.package_id;
    if v_ids is not null and not (new.division_id = any(v_ids)) then
      raise exception 'PACKAGE_NOT_FOR_DIVISION' using errcode = 'P0001';
    end if;
  end if;
  return new;
end $function$;

-- ride_can_view(p_event uuid)
CREATE OR REPLACE FUNCTION public.ride_can_view(p_event uuid)
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select exists (
    select 1 from public.events e
     where e.id = p_event and e.org_id = public.current_org_id() and e.team_id is not null
       and (public.can_manage_event(e.id)
            or public.guardian_has_athlete_on_team(e.team_id)
            or exists (select 1 from public.team_memberships tm
                        where tm.team_id = e.team_id and tm.status <> 'inactive'
                          and tm.athlete_id = public.current_player_athlete_id())));
$function$;

-- ride_cancel_vehicle(p_vehicle uuid)
CREATE OR REPLACE FUNCTION public.ride_cancel_vehicle(p_vehicle uuid)
 RETURNS uuid[]
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v public.ride_vehicles; v_ids uuid[];
begin
  select * into v from public.ride_vehicles where id = p_vehicle for update;
  if v.id is null or v.org_id is distinct from public.current_org_id() or v.status <> 'active' then
    raise exception 'NOT_FOUND' using errcode = 'P0001';
  end if;
  if not (coalesce(v.driver_profile_id = auth.uid(), false) or public.can_manage_event(v.event_id)) then
    raise exception 'NOT_AUTHORIZED' using errcode = '42501';
  end if;
  select coalesce(array_agg(athlete_id), '{}') into v_ids from public.ride_passengers where vehicle_id = v.id;
  delete from public.ride_passengers where vehicle_id = v.id;
  update public.ride_vehicles set status = 'cancelled' where id = v.id;
  return v_ids;
end $function$;

-- ride_claim_seat(p_vehicle uuid, p_athlete uuid)
CREATE OR REPLACE FUNCTION public.ride_claim_seat(p_vehicle uuid, p_athlete uuid)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v public.ride_vehicles; e public.events; v_fam uuid; v_taken integer; v_cur uuid;
begin
  select * into v from public.ride_vehicles where id = p_vehicle for update;
  if v.id is null or v.org_id is distinct from public.current_org_id() then raise exception 'NOT_FOUND' using errcode = 'P0001'; end if;
  e := public.ride_game(v.event_id);
  if e.id is null then raise exception 'NOT_FOUND' using errcode = 'P0001'; end if;
  if not coalesce(public.is_guardian_of_athlete(p_athlete) or public.can_manage_event(e.id), false) then
    if not coalesce(public.is_player_of_athlete(p_athlete), false) then
      raise exception 'NOT_AUTHORIZED' using errcode = '42501';
    end if;
    -- The player themselves: team van only, and only from the club's minimum age.
    if v.kind <> 'team_van' then raise exception 'NOT_AUTHORIZED' using errcode = '42501'; end if;
    if not coalesce(public.player_can_ride_alone(p_athlete), false) then raise exception 'TOO_YOUNG' using errcode = 'P0001'; end if;
  end if;
  if not public.ride_on_roster(e.team_id, p_athlete) then raise exception 'NOT_ON_TEAM' using errcode = 'P0001'; end if;
  if not public.ride_event_open(e) or not e.enable_carpool then raise exception 'CLOSED' using errcode = 'P0001'; end if;
  if v.status <> 'active' then raise exception 'NOT_FOUND' using errcode = 'P0001'; end if;
  if not exists (select 1 from public.event_rsvps where event_id = e.id and athlete_id = p_athlete and status = 'going') then
    raise exception 'NOT_GOING' using errcode = 'P0001';
  end if;
  select family_id into v_fam from public.athletes where id = p_athlete;
  if v.kind = 'parent' and v.family_id = v_fam then raise exception 'OWN_CAR' using errcode = 'P0001'; end if;

  select vehicle_id into v_cur from public.ride_passengers where event_id = e.id and athlete_id = p_athlete for update;
  if v_cur = v.id then return v.id; end if;
  select count(*) into v_taken from public.ride_passengers where vehicle_id = v.id;
  if v_taken >= v.seats_total then raise exception 'FULL' using errcode = 'P0001'; end if;
  if v_cur is not null then
    delete from public.ride_passengers where event_id = e.id and athlete_id = p_athlete;
  end if;
  begin
    insert into public.ride_passengers (org_id, event_id, vehicle_id, athlete_id, claimed_by)
    values (v.org_id, e.id, v.id, p_athlete, auth.uid());
  exception when unique_violation then
    raise exception 'ALREADY_SEATED' using errcode = 'P0001';
  end;
  return v.id;
end $function$;

-- ride_event_open(e events)
CREATE OR REPLACE FUNCTION public.ride_event_open(e events)
 RETURNS boolean
 LANGUAGE sql
 STABLE
AS $function$
  select e.id is not null and e.status = 'scheduled' and e.starts_at > now();
$function$;

-- ride_game(p_event uuid)
CREATE OR REPLACE FUNCTION public.ride_game(p_event uuid)
 RETURNS events
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select e.* from public.events e
   where e.id = p_event and e.org_id = public.current_org_id()
     and e.team_id is not null and e.type in ('game', 'tournament');
$function$;

-- ride_offer(p_event uuid, p_seats integer, p_note text)
CREATE OR REPLACE FUNCTION public.ride_offer(p_event uuid, p_seats integer, p_note text)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare e public.events; v_fam uuid; v public.ride_vehicles; v_taken integer;
begin
  e := public.ride_game(p_event);
  if e.id is null then raise exception 'NOT_FOUND' using errcode = 'P0001'; end if;
  if not public.ride_event_open(e) or not e.enable_carpool then raise exception 'CLOSED' using errcode = 'P0001'; end if;
  if p_seats is null or p_seats not between 1 and 6 then raise exception 'INVALID_SEATS' using errcode = 'P0001'; end if;
  select a.family_id into v_fam
    from public.athletes a
    join public.family_members fm on fm.family_id = a.family_id and fm.profile_id = auth.uid()
    join public.team_memberships tm on tm.athlete_id = a.id and tm.team_id = e.team_id and tm.status <> 'inactive'
   where a.org_id = e.org_id and a.id = any (public.my_guarded_athlete_ids())
   limit 1;
  if v_fam is null then raise exception 'NOT_AUTHORIZED' using errcode = '42501'; end if;

  select * into v from public.ride_vehicles
   where event_id = e.id and kind = 'parent' and driver_profile_id = auth.uid() and status = 'active' for update;
  if v.id is not null then
    select count(*) into v_taken from public.ride_passengers where vehicle_id = v.id;
    if p_seats < v_taken then raise exception 'BELOW_RIDERS' using errcode = 'P0001'; end if;
    update public.ride_vehicles set seats_total = p_seats, pickup_note = nullif(left(btrim(coalesce(p_note, '')), 300), '')
     where id = v.id;
    return v.id;
  end if;
  insert into public.ride_vehicles (org_id, event_id, kind, driver_profile_id, family_id, seats_total, pickup_note, created_by)
  values (e.org_id, e.id, 'parent', auth.uid(), v_fam, p_seats, nullif(left(btrim(coalesce(p_note, '')), 300), ''), auth.uid())
  returning id into v.id;
  return v.id;
end $function$;

-- ride_on_roster(p_team uuid, p_athlete uuid)
CREATE OR REPLACE FUNCTION public.ride_on_roster(p_team uuid, p_athlete uuid)
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select exists (select 1 from public.team_memberships
                  where team_id = p_team and athlete_id = p_athlete and status <> 'inactive');
$function$;

-- ride_release_seat(p_event uuid, p_athlete uuid)
CREATE OR REPLACE FUNCTION public.ride_release_seat(p_event uuid, p_athlete uuid)
 RETURNS boolean
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare e public.events; p public.ride_passengers; v public.ride_vehicles;
begin
  e := public.ride_game(p_event);
  if e.id is null then raise exception 'NOT_FOUND' using errcode = 'P0001'; end if;
  select * into p from public.ride_passengers where event_id = e.id and athlete_id = p_athlete for update;
  if p.id is null then return false; end if;
  select * into v from public.ride_vehicles where id = p.vehicle_id;
  if not coalesce(public.is_guardian_of_athlete(p_athlete) or public.can_manage_event(e.id)
          or coalesce(v.driver_profile_id = auth.uid(), false)
          or (v.kind = 'team_van' and public.is_player_of_athlete(p_athlete)), false) then
    raise exception 'NOT_AUTHORIZED' using errcode = '42501';
  end if;
  delete from public.ride_passengers where id = p.id;
  return true;
end $function$;

-- ride_rsvp_guard()
CREATE OR REPLACE FUNCTION public.ride_rsvp_guard()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare e public.events;
begin
  if public.is_service_caller() then return new; end if;
  select * into e from public.events where id = new.event_id;
  if e.id is null or public.can_manage_event(e.id) then return new; end if;
  if not e.enable_roll_call then raise exception 'ROLL_CALL_OFF' using errcode = 'P0001'; end if;
  if e.rsvp_deadline is not null and e.rsvp_deadline < now() then raise exception 'RSVP_CLOSED' using errcode = 'P0001'; end if;
  return new;
end $function$;

-- ride_rsvp_release()
CREATE OR REPLACE FUNCTION public.ride_rsvp_release()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  if tg_op = 'DELETE' then
    delete from public.ride_passengers where event_id = old.event_id and athlete_id = old.athlete_id;
    return old;
  end if;
  if new.status <> 'going' then
    delete from public.ride_passengers where event_id = new.event_id and athlete_id = new.athlete_id;
  end if;
  return new;
end $function$;

-- ride_set_van(p_event uuid, p_enabled boolean, p_capacity integer, p_location text, p_departs_at timestamp with time zone)
CREATE OR REPLACE FUNCTION public.ride_set_van(p_event uuid, p_enabled boolean, p_capacity integer, p_location text, p_departs_at timestamp with time zone)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare e public.events; v public.ride_vehicles; v_taken integer;
begin
  e := public.ride_game(p_event);
  if e.id is null then raise exception 'NOT_FOUND' using errcode = 'P0001'; end if;
  if not public.can_manage_event(e.id) then raise exception 'NOT_AUTHORIZED' using errcode = '42501'; end if;
  select * into v from public.ride_vehicles where event_id = e.id and kind = 'team_van' and status = 'active' for update;
  if not coalesce(p_enabled, false) then
    if v.id is not null then
      delete from public.ride_passengers where vehicle_id = v.id;
      update public.ride_vehicles set status = 'cancelled' where id = v.id;
    end if;
    return null;
  end if;
  if p_capacity is null or p_capacity not between 1 and 30 then raise exception 'INVALID_SEATS' using errcode = 'P0001'; end if;
  if v.id is not null then
    select count(*) into v_taken from public.ride_passengers where vehicle_id = v.id;
    if p_capacity < v_taken then raise exception 'BELOW_RIDERS' using errcode = 'P0001'; end if;
    update public.ride_vehicles
       set seats_total = p_capacity, departure_location = nullif(left(btrim(coalesce(p_location, '')), 160), ''), departs_at = p_departs_at
     where id = v.id;
    return v.id;
  end if;
  insert into public.ride_vehicles (org_id, event_id, kind, seats_total, departure_location, departs_at, created_by)
  values (e.org_id, e.id, 'team_van', p_capacity, nullif(left(btrim(coalesce(p_location, '')), 160), ''), p_departs_at, auth.uid())
  returning id into v.id;
  return v.id;
end $function$;

-- selection_division_allows(p_division uuid, p_dob date, p_gender text)
CREATE OR REPLACE FUNCTION public.selection_division_allows(p_division uuid, p_dob date, p_gender text)
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select exists (
    select 1 from public.program_divisions d
     where d.id = p_division and d.is_active and p_dob is not null
       -- not older than the age group (no playing down)
       and (d.min_birth_year is null or extract(year from p_dob)::int >= d.min_birth_year)
       -- at most one age group up (two birth years younger than the group)
       and (d.max_birth_year is null or extract(year from p_dob)::int <= d.max_birth_year + 2)
       and (d.genders is null or lower(coalesce(p_gender, '')) = any(d.genders)));
$function$;

-- selection_division_fits(p_division uuid, p_dob date, p_gender text, p_today date)
CREATE OR REPLACE FUNCTION public.selection_division_fits(p_division uuid, p_dob date, p_gender text, p_today date DEFAULT CURRENT_DATE)
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select exists (
    select 1 from public.program_divisions d
     where d.id = p_division and d.is_active and p_dob is not null
       and (d.min_birth_year is null or extract(year from p_dob)::int >= d.min_birth_year)
       and (d.max_birth_year is null or extract(year from p_dob)::int <= d.max_birth_year)
       and (d.age_under is null or extract(year from age(coalesce(d.age_cutoff, p_today), p_dob))::int < d.age_under)
       and (d.genders is null or lower(coalesce(p_gender, '')) = any(d.genders)));
$function$;

-- selection_fitting_division(p_program uuid, p_dob date, p_gender text)
CREATE OR REPLACE FUNCTION public.selection_fitting_division(p_program uuid, p_dob date, p_gender text)
 RETURNS uuid
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select d.id from public.program_divisions d
   where d.program_id = p_program and public.selection_division_fits(d.id, p_dob, p_gender)
   order by d.sort, lower(d.name)
   limit 1;
$function$;

-- session_context()
CREATE OR REPLACE FUNCTION public.session_context()
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select case when auth.uid() is null then null else (
    select jsonb_build_object(
             'full_name', p.full_name, 'org_id', p.org_id, 'email', p.email,
             'onboarding_completed_at', p.onboarding_completed_at,
             'roles', coalesce((select jsonb_agg(distinct sr.role::text) from public.staff_roles sr
                                 where sr.profile_id = p.id and sr.org_id = p.org_id), '[]'::jsonb),
             'has_family', p.org_id is not null and exists (
                 select 1 from public.family_members fm join public.families f on f.id = fm.family_id
                  where fm.profile_id = p.id and f.org_id = p.org_id),
             'is_player', p.org_id is not null and coalesce(public.is_player(), false))
      from public.profiles p where p.id = auth.uid()) end;
$function$;

-- ta_reply_to_absence()
CREATE OR REPLACE FUNCTION public.ta_reply_to_absence()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_ev   public.events%rowtype;
  v_kind text;
  v_rep  public.team_absence_reports%rowtype;
begin
  select * into v_ev from public.events where id = new.event_id;
  if not found or v_ev.team_id is null or not (v_ev.type::text = any(public.ta_sheet_types()))
     or v_ev.status not in ('scheduled', 'postponed') or v_ev.ends_at < now() then
    return new;
  end if;
  select * into v_rep from public.team_absence_reports
   where event_id = new.event_id and athlete_id = new.athlete_id and status in ('reported', 'acknowledged')
   limit 1;
  if new.status::text = 'not_going' then
    if v_rep.id is not null then
      if v_rep.source = 'reply' then
        update public.team_absence_reports set reason = nullif(btrim(coalesce(new.note, '')), ''), updated_at = now()
         where id = v_rep.id;
      end if;
      return new;
    end if;
    if public.is_guardian_of_athlete(new.athlete_id) then v_kind := 'guardian';
    elsif public.is_player_of_athlete(new.athlete_id) then v_kind := 'player';
    else return new; -- a coach set the reply: no family report
    end if;
    insert into public.team_absence_reports (org_id, event_id, athlete_id, reported_by, reporter_kind, reason, reason_category,
                                             event_starts_at, source)
    values (v_ev.org_id, new.event_id, new.athlete_id, coalesce(new.responded_by, auth.uid()), v_kind,
            left(nullif(btrim(coalesce(new.note, '')), ''), 500), 'other', v_ev.starts_at, 'reply');
  elsif v_rep.id is not null and v_rep.source = 'reply' then
    update public.team_absence_reports set status = 'withdrawn', withdrawn_at = now(), updated_at = now()
     where id = v_rep.id;
  end if;
  return new;
end $function$;

-- 2b. EXECUTE grants as in production
revoke execute on function public.attendance_apply_replies(uuid,integer,text,uuid) from public, anon;
grant execute on function public.attendance_apply_replies(uuid,integer,text,uuid) to authenticated;
grant execute on function public.attendance_apply_replies(uuid,integer,text,uuid) to service_role;
revoke execute on function public.attendance_reply_counts(uuid[]) from public, anon;
grant execute on function public.attendance_reply_counts(uuid[]) to authenticated;
grant execute on function public.attendance_reply_counts(uuid[]) to service_role;
revoke execute on function public.attendance_sheet_reminders_claim(integer) from public, anon, authenticated;
grant execute on function public.attendance_sheet_reminders_claim(integer) to service_role;
revoke execute on function public.billing_entity_set_online_payments(uuid,boolean) from public, anon;
grant execute on function public.billing_entity_set_online_payments(uuid,boolean) to authenticated;
grant execute on function public.billing_entity_set_online_payments(uuid,boolean) to service_role;
revoke execute on function public.game_day(uuid) from public, anon;
grant execute on function public.game_day(uuid) to authenticated;
grant execute on function public.game_day(uuid) to service_role;
revoke execute on function public.gc_hold_hours_for(text) from public, anon;
grant execute on function public.gc_hold_hours_for(text) to authenticated;
grant execute on function public.gc_hold_hours_for(text) to service_role;
grant execute on function public.growth_age(date,date) to anon;
grant execute on function public.growth_age(date,date) to authenticated;
grant execute on function public.growth_age(date,date) to public;
grant execute on function public.growth_age(date,date) to service_role;
revoke execute on function public.growth_bypass_month(uuid,date) from public, anon;
grant execute on function public.growth_bypass_month(uuid,date) to authenticated;
grant execute on function public.growth_bypass_month(uuid,date) to service_role;
revoke execute on function public.growth_install_default_tags() from public, anon;
grant execute on function public.growth_install_default_tags() to authenticated;
grant execute on function public.growth_install_default_tags() to service_role;
revoke execute on function public.growth_is_family_of(uuid) from public, anon;
grant execute on function public.growth_is_family_of(uuid) to authenticated;
grant execute on function public.growth_is_family_of(uuid) to service_role;
revoke execute on function public.growth_is_staff_of(uuid) from public, anon;
grant execute on function public.growth_is_staff_of(uuid) to authenticated;
grant execute on function public.growth_is_staff_of(uuid) to service_role;
revoke execute on function public.growth_notes_shared(uuid) from public, anon;
grant execute on function public.growth_notes_shared(uuid) to authenticated;
grant execute on function public.growth_notes_shared(uuid) to service_role;
revoke execute on function public.growth_open_month(uuid,date,uuid) from public, anon;
grant execute on function public.growth_open_month(uuid,date,uuid) to authenticated;
grant execute on function public.growth_open_month(uuid,date,uuid) to service_role;
revoke execute on function public.growth_publish(uuid,uuid,text,uuid,text) from public, anon;
grant execute on function public.growth_publish(uuid,uuid,text,uuid,text) to authenticated;
grant execute on function public.growth_publish(uuid,uuid,text,uuid,text) to service_role;
revoke execute on function public.growth_save_pulse(uuid,uuid,date,text,smallint,smallint,smallint,text) from public, anon;
grant execute on function public.growth_save_pulse(uuid,uuid,date,text,smallint,smallint,smallint,text) to authenticated;
grant execute on function public.growth_save_pulse(uuid,uuid,date,text,smallint,smallint,smallint,text) to service_role;
revoke execute on function public.growth_save_wrapup(uuid,uuid,text,uuid,text) from public, anon;
grant execute on function public.growth_save_wrapup(uuid,uuid,text,uuid,text) to authenticated;
grant execute on function public.growth_save_wrapup(uuid,uuid,text,uuid,text) to service_role;
grant execute on function public.growth_season(date) to anon;
grant execute on function public.growth_season(date) to authenticated;
grant execute on function public.growth_season(date) to public;
grant execute on function public.growth_season(date) to service_role;
revoke execute on function public.growth_set_note_sharing(boolean) from public, anon;
grant execute on function public.growth_set_note_sharing(boolean) to authenticated;
grant execute on function public.growth_set_note_sharing(boolean) to service_role;
revoke execute on function public.growth_submit_mirror(uuid,uuid,uuid,uuid,text) from public, anon;
grant execute on function public.growth_submit_mirror(uuid,uuid,uuid,uuid,text) to authenticated;
grant execute on function public.growth_submit_mirror(uuid,uuid,uuid,uuid,text) to service_role;
revoke execute on function public.growth_tag_ok(uuid,uuid) from public, anon, authenticated;
grant execute on function public.growth_tag_ok(uuid,uuid) to service_role;
revoke execute on function public.member_offers_check_program() from public, anon;
grant execute on function public.member_offers_check_program() to authenticated;
grant execute on function public.member_offers_check_program() to service_role;
revoke execute on function public.my_coach_program_ids() from public;
grant execute on function public.my_coach_program_ids() to anon;
grant execute on function public.my_coach_program_ids() to authenticated;
grant execute on function public.my_coach_program_ids() to service_role;
revoke execute on function public.my_coach_team_ids() from public;
grant execute on function public.my_coach_team_ids() to anon;
grant execute on function public.my_coach_team_ids() to authenticated;
grant execute on function public.my_coach_team_ids() to service_role;
revoke execute on function public.my_coached_athlete_ids() from public;
grant execute on function public.my_coached_athlete_ids() to anon;
grant execute on function public.my_coached_athlete_ids() to authenticated;
grant execute on function public.my_coached_athlete_ids() to service_role;
revoke execute on function public.my_guarded_athlete_ids() from public;
grant execute on function public.my_guarded_athlete_ids() to anon;
grant execute on function public.my_guarded_athlete_ids() to authenticated;
grant execute on function public.my_guarded_athlete_ids() to service_role;
revoke execute on function public.my_guarded_family_ids() from public;
grant execute on function public.my_guarded_family_ids() to anon;
grant execute on function public.my_guarded_family_ids() to authenticated;
grant execute on function public.my_guarded_family_ids() to service_role;
revoke execute on function public.my_guardian_program_ids() from public;
grant execute on function public.my_guardian_program_ids() to anon;
grant execute on function public.my_guardian_program_ids() to authenticated;
grant execute on function public.my_guardian_program_ids() to service_role;
revoke execute on function public.my_guardian_team_ids() from public;
grant execute on function public.my_guardian_team_ids() to anon;
grant execute on function public.my_guardian_team_ids() to authenticated;
grant execute on function public.my_guardian_team_ids() to service_role;
revoke execute on function public.my_linked_athlete_ids(text) from public;
grant execute on function public.my_linked_athlete_ids(text) to anon;
grant execute on function public.my_linked_athlete_ids(text) to authenticated;
grant execute on function public.my_linked_athlete_ids(text) to service_role;
revoke execute on function public.my_readable_event_ids() from public;
grant execute on function public.my_readable_event_ids() to anon;
grant execute on function public.my_readable_event_ids() to authenticated;
grant execute on function public.my_readable_event_ids() to service_role;
revoke execute on function public.my_viewer_session_ids() from public;
grant execute on function public.my_viewer_session_ids() to anon;
grant execute on function public.my_viewer_session_ids() to authenticated;
grant execute on function public.my_viewer_session_ids() to service_role;
revoke execute on function public.player_app_can_pair(uuid) from public, anon;
grant execute on function public.player_app_can_pair(uuid) to authenticated;
grant execute on function public.player_app_can_pair(uuid) to service_role;
revoke execute on function public.player_app_unlink(uuid) from public, anon;
grant execute on function public.player_app_unlink(uuid) to authenticated;
grant execute on function public.player_app_unlink(uuid) to service_role;
revoke execute on function public.player_can_ride_alone(uuid) from public, anon;
grant execute on function public.player_can_ride_alone(uuid) to authenticated;
grant execute on function public.player_can_ride_alone(uuid) to service_role;
revoke execute on function public.player_min_ride_age(uuid) from public, anon;
grant execute on function public.player_min_ride_age(uuid) to authenticated;
grant execute on function public.player_min_ride_age(uuid) to service_role;
revoke execute on function public.player_self_booking_min_age(uuid) from public, anon;
grant execute on function public.player_self_booking_min_age(uuid) to authenticated;
grant execute on function public.player_self_booking_min_age(uuid) to service_role;
revoke execute on function public.player_self_join(text,jsonb) from public, anon;
grant execute on function public.player_self_join(text,jsonb) to authenticated;
grant execute on function public.player_self_join(text,jsonb) to service_role;
revoke execute on function public.program_applications_team_rules() from public, anon, authenticated;
grant execute on function public.program_applications_team_rules() to service_role;
revoke execute on function public.ride_can_view(uuid) from public, anon;
grant execute on function public.ride_can_view(uuid) to authenticated;
grant execute on function public.ride_can_view(uuid) to service_role;
revoke execute on function public.ride_cancel_vehicle(uuid) from public, anon;
grant execute on function public.ride_cancel_vehicle(uuid) to authenticated;
grant execute on function public.ride_cancel_vehicle(uuid) to service_role;
revoke execute on function public.ride_claim_seat(uuid,uuid) from public, anon;
grant execute on function public.ride_claim_seat(uuid,uuid) to authenticated;
grant execute on function public.ride_claim_seat(uuid,uuid) to service_role;
revoke execute on function public.ride_event_open(events) from public, anon;
grant execute on function public.ride_event_open(events) to authenticated;
grant execute on function public.ride_event_open(events) to service_role;
revoke execute on function public.ride_game(uuid) from public, anon;
grant execute on function public.ride_game(uuid) to authenticated;
grant execute on function public.ride_game(uuid) to service_role;
revoke execute on function public.ride_offer(uuid,integer,text) from public, anon;
grant execute on function public.ride_offer(uuid,integer,text) to authenticated;
grant execute on function public.ride_offer(uuid,integer,text) to service_role;
revoke execute on function public.ride_on_roster(uuid,uuid) from public, anon;
grant execute on function public.ride_on_roster(uuid,uuid) to authenticated;
grant execute on function public.ride_on_roster(uuid,uuid) to service_role;
revoke execute on function public.ride_release_seat(uuid,uuid) from public, anon;
grant execute on function public.ride_release_seat(uuid,uuid) to authenticated;
grant execute on function public.ride_release_seat(uuid,uuid) to service_role;
revoke execute on function public.ride_rsvp_guard() from public, anon, authenticated;
grant execute on function public.ride_rsvp_guard() to service_role;
revoke execute on function public.ride_rsvp_release() from public, anon, authenticated;
grant execute on function public.ride_rsvp_release() to service_role;
revoke execute on function public.ride_set_van(uuid,boolean,integer,text,timestamp with time zone) from public, anon;
grant execute on function public.ride_set_van(uuid,boolean,integer,text,timestamp with time zone) to authenticated;
grant execute on function public.ride_set_van(uuid,boolean,integer,text,timestamp with time zone) to service_role;
revoke execute on function public.selection_division_allows(uuid,date,text) from public, anon, authenticated;
grant execute on function public.selection_division_allows(uuid,date,text) to service_role;
revoke execute on function public.selection_division_fits(uuid,date,text,date) from public, anon, authenticated;
grant execute on function public.selection_division_fits(uuid,date,text,date) to service_role;
revoke execute on function public.selection_fitting_division(uuid,date,text) from public, anon, authenticated;
grant execute on function public.selection_fitting_division(uuid,date,text) to service_role;
revoke execute on function public.session_context() from public, anon;
grant execute on function public.session_context() to authenticated;
grant execute on function public.session_context() to service_role;
revoke execute on function public.ta_reply_to_absence() from public, anon, authenticated;
grant execute on function public.ta_reply_to_absence() to service_role;

-- 3. Production-only tables -----------------------------------------------------
create table if not exists public.attendance_sheet_reminders (
  id uuid default gen_random_uuid() not null,
  org_id uuid not null,
  event_id uuid not null,
  profile_id uuid not null,
  sent_at timestamp with time zone default now() not null,
  created_at timestamp with time zone default now() not null,
  updated_at timestamp with time zone default now() not null
);
create table if not exists public.growth_months (
  id uuid default gen_random_uuid() not null,
  org_id uuid not null,
  athlete_id uuid not null,
  month date not null,
  status text default 'awaiting_player'::text not null,
  player_skipped boolean default false not null,
  strength_1_id uuid,
  strength_2_id uuid,
  weakness_id uuid,
  player_submitted_at timestamp with time zone,
  player_submitted_by uuid,
  coach_id uuid,
  glow_tag_id uuid,
  glow_text text,
  grow_tag_id uuid,
  grow_text text,
  drill_exercise_id uuid,
  superpower_confirmed boolean default false not null,
  locked_in_focus boolean default false not null,
  published_at timestamp with time zone,
  published_by uuid,
  created_at timestamp with time zone default now() not null,
  updated_at timestamp with time zone default now() not null
);
create table if not exists public.growth_notes (
  month_id uuid not null,
  org_id uuid not null,
  athlete_id uuid not null,
  note text not null,
  created_at timestamp with time zone default now() not null,
  updated_at timestamp with time zone default now() not null
);
create table if not exists public.member_offers (
  id uuid default gen_random_uuid() not null,
  org_id uuid not null,
  kind text not null,
  status text default 'active'::text not null,
  booking_kind text default 'product'::text not null,
  sort integer default 0 not null,
  title jsonb not null,
  summary jsonb default '{}'::jsonb not null,
  location text,
  ages text,
  hours text,
  price_from numeric(10,2),
  price_unit text,
  currency text,
  booking_url text not null,
  wc_product_id integer,
  program_id uuid,
  image_url text,
  image_alt jsonb default '{}'::jsonb not null,
  image_focal_x integer default 50 not null,
  image_focal_y integer default 50 not null,
  sessions jsonb default '[]'::jsonb not null,
  verified_on date,
  created_at timestamp with time zone default now() not null,
  updated_at timestamp with time zone default now() not null
);
create table if not exists public.player_badges (
  id uuid default gen_random_uuid() not null,
  org_id uuid not null,
  athlete_id uuid not null,
  code text not null,
  season text not null,
  month_id uuid,
  unlocked_at timestamp with time zone default now() not null
);
create table if not exists public.problem_reports (
  id uuid default gen_random_uuid() not null,
  org_id uuid not null,
  reporter_id uuid default auth.uid() not null,
  app text not null,
  page_path text not null,
  device text,
  message text not null,
  status text default 'open'::text not null,
  resolved_at timestamp with time zone,
  resolved_by uuid,
  created_at timestamp with time zone default now() not null,
  updated_at timestamp with time zone default now() not null
);
create table if not exists public.ride_passengers (
  id uuid default gen_random_uuid() not null,
  org_id uuid not null,
  event_id uuid not null,
  vehicle_id uuid not null,
  athlete_id uuid not null,
  claimed_by uuid,
  created_at timestamp with time zone default now() not null,
  updated_at timestamp with time zone default now() not null
);
create table if not exists public.ride_vehicles (
  id uuid default gen_random_uuid() not null,
  org_id uuid not null,
  event_id uuid not null,
  kind text not null,
  driver_profile_id uuid,
  family_id uuid,
  seats_total smallint not null,
  departure_location text,
  departs_at timestamp with time zone,
  pickup_note text,
  status text default 'active'::text not null,
  created_by uuid,
  created_at timestamp with time zone default now() not null,
  updated_at timestamp with time zone default now() not null
);
create table if not exists public.session_pulses (
  id uuid default gen_random_uuid() not null,
  org_id uuid not null,
  athlete_id uuid not null,
  coach_id uuid,
  event_id uuid,
  session_date date not null,
  session_type text default 'training'::text not null,
  effort smallint not null,
  focus smallint not null,
  execution smallint not null,
  quick_cue text,
  created_by uuid,
  created_at timestamp with time zone default now() not null,
  updated_at timestamp with time zone default now() not null
);
create table if not exists public.skill_tags (
  id uuid default gen_random_uuid() not null,
  org_id uuid not null,
  code text,
  custom_label text,
  category text not null,
  sort_order smallint default 0 not null,
  drill_exercise_id uuid,
  is_active boolean default true not null,
  created_at timestamp with time zone default now() not null,
  updated_at timestamp with time zone default now() not null
);

-- 3a. Primary keys, unique and check constraints
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'attendance_sheet_reminders_pkey' and conrelid = 'public.attendance_sheet_reminders'::regclass) then
    alter table public.attendance_sheet_reminders add constraint attendance_sheet_reminders_pkey PRIMARY KEY (id);
  end if;
end $$;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'growth_months_pkey' and conrelid = 'public.growth_months'::regclass) then
    alter table public.growth_months add constraint growth_months_pkey PRIMARY KEY (id);
  end if;
end $$;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'growth_notes_pkey' and conrelid = 'public.growth_notes'::regclass) then
    alter table public.growth_notes add constraint growth_notes_pkey PRIMARY KEY (month_id);
  end if;
end $$;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'member_offers_pkey' and conrelid = 'public.member_offers'::regclass) then
    alter table public.member_offers add constraint member_offers_pkey PRIMARY KEY (id);
  end if;
end $$;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'player_badges_pkey' and conrelid = 'public.player_badges'::regclass) then
    alter table public.player_badges add constraint player_badges_pkey PRIMARY KEY (id);
  end if;
end $$;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'problem_reports_pkey' and conrelid = 'public.problem_reports'::regclass) then
    alter table public.problem_reports add constraint problem_reports_pkey PRIMARY KEY (id);
  end if;
end $$;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'ride_passengers_pkey' and conrelid = 'public.ride_passengers'::regclass) then
    alter table public.ride_passengers add constraint ride_passengers_pkey PRIMARY KEY (id);
  end if;
end $$;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'ride_vehicles_pkey' and conrelid = 'public.ride_vehicles'::regclass) then
    alter table public.ride_vehicles add constraint ride_vehicles_pkey PRIMARY KEY (id);
  end if;
end $$;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'session_pulses_pkey' and conrelid = 'public.session_pulses'::regclass) then
    alter table public.session_pulses add constraint session_pulses_pkey PRIMARY KEY (id);
  end if;
end $$;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'skill_tags_pkey' and conrelid = 'public.skill_tags'::regclass) then
    alter table public.skill_tags add constraint skill_tags_pkey PRIMARY KEY (id);
  end if;
end $$;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'attendance_sheet_reminders_event_id_profile_id_key' and conrelid = 'public.attendance_sheet_reminders'::regclass) then
    alter table public.attendance_sheet_reminders add constraint attendance_sheet_reminders_event_id_profile_id_key UNIQUE (event_id, profile_id);
  end if;
end $$;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'growth_months_athlete_id_month_key' and conrelid = 'public.growth_months'::regclass) then
    alter table public.growth_months add constraint growth_months_athlete_id_month_key UNIQUE (athlete_id, month);
  end if;
end $$;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'player_badges_athlete_id_code_season_key' and conrelid = 'public.player_badges'::regclass) then
    alter table public.player_badges add constraint player_badges_athlete_id_code_season_key UNIQUE (athlete_id, code, season);
  end if;
end $$;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'ride_passengers_one_seat' and conrelid = 'public.ride_passengers'::regclass) then
    alter table public.ride_passengers add constraint ride_passengers_one_seat UNIQUE (event_id, athlete_id);
  end if;
end $$;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'growth_months_glow_text_check' and conrelid = 'public.growth_months'::regclass) then
    alter table public.growth_months add constraint growth_months_glow_text_check CHECK (((glow_text IS NULL) OR (length(glow_text) <= 500)));
  end if;
end $$;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'growth_months_grow_text_check' and conrelid = 'public.growth_months'::regclass) then
    alter table public.growth_months add constraint growth_months_grow_text_check CHECK (((grow_text IS NULL) OR (length(grow_text) <= 500)));
  end if;
end $$;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'growth_months_month_check' and conrelid = 'public.growth_months'::regclass) then
    alter table public.growth_months add constraint growth_months_month_check CHECK ((EXTRACT(day FROM month) = (1)::numeric));
  end if;
end $$;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'growth_months_status_check' and conrelid = 'public.growth_months'::regclass) then
    alter table public.growth_months add constraint growth_months_status_check CHECK ((status = ANY (ARRAY['awaiting_player'::text, 'awaiting_coach'::text, 'published'::text])));
  end if;
end $$;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'growth_notes_note_check' and conrelid = 'public.growth_notes'::regclass) then
    alter table public.growth_notes add constraint growth_notes_note_check CHECK (((length(btrim(note)) >= 1) AND (length(btrim(note)) <= 280)));
  end if;
end $$;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'member_offers_booking_kind_check' and conrelid = 'public.member_offers'::regclass) then
    alter table public.member_offers add constraint member_offers_booking_kind_check CHECK ((booking_kind = ANY (ARRAY['product'::text, 'enquiry'::text, 'waitlist'::text, 'partner'::text])));
  end if;
end $$;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'member_offers_booking_url_check' and conrelid = 'public.member_offers'::regclass) then
    alter table public.member_offers add constraint member_offers_booking_url_check CHECK ((booking_url ~ '^https://[^\s]+$'::text));
  end if;
end $$;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'member_offers_currency_check' and conrelid = 'public.member_offers'::regclass) then
    alter table public.member_offers add constraint member_offers_currency_check CHECK (((currency IS NULL) OR (currency ~ '^[A-Z]{3}$'::text)));
  end if;
end $$;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'member_offers_image_alt_check' and conrelid = 'public.member_offers'::regclass) then
    alter table public.member_offers add constraint member_offers_image_alt_check CHECK ((jsonb_typeof(image_alt) = 'object'::text));
  end if;
end $$;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'member_offers_image_focal_x_check' and conrelid = 'public.member_offers'::regclass) then
    alter table public.member_offers add constraint member_offers_image_focal_x_check CHECK (((image_focal_x >= 0) AND (image_focal_x <= 100)));
  end if;
end $$;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'member_offers_image_focal_y_check' and conrelid = 'public.member_offers'::regclass) then
    alter table public.member_offers add constraint member_offers_image_focal_y_check CHECK (((image_focal_y >= 0) AND (image_focal_y <= 100)));
  end if;
end $$;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'member_offers_image_url_check' and conrelid = 'public.member_offers'::regclass) then
    alter table public.member_offers add constraint member_offers_image_url_check CHECK (((image_url IS NULL) OR (image_url ~ '^https://[^\s]+$'::text)));
  end if;
end $$;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'member_offers_kind_check' and conrelid = 'public.member_offers'::regclass) then
    alter table public.member_offers add constraint member_offers_kind_check CHECK ((kind = ANY (ARRAY['camp'::text, 'training'::text])));
  end if;
end $$;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'member_offers_price_from_check' and conrelid = 'public.member_offers'::regclass) then
    alter table public.member_offers add constraint member_offers_price_from_check CHECK (((price_from IS NULL) OR (price_from >= (0)::numeric)));
  end if;
end $$;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'member_offers_price_unit_check' and conrelid = 'public.member_offers'::regclass) then
    alter table public.member_offers add constraint member_offers_price_unit_check CHECK (((price_unit IS NULL) OR (price_unit = ANY (ARRAY['athlete'::text, 'session'::text, 'day'::text]))));
  end if;
end $$;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'member_offers_sessions_check' and conrelid = 'public.member_offers'::regclass) then
    alter table public.member_offers add constraint member_offers_sessions_check CHECK ((jsonb_typeof(sessions) = 'array'::text));
  end if;
end $$;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'member_offers_status_check' and conrelid = 'public.member_offers'::regclass) then
    alter table public.member_offers add constraint member_offers_status_check CHECK ((status = ANY (ARRAY['active'::text, 'coming_soon'::text, 'hidden'::text])));
  end if;
end $$;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'member_offers_summary_check' and conrelid = 'public.member_offers'::regclass) then
    alter table public.member_offers add constraint member_offers_summary_check CHECK ((jsonb_typeof(summary) = 'object'::text));
  end if;
end $$;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'member_offers_title_check' and conrelid = 'public.member_offers'::regclass) then
    alter table public.member_offers add constraint member_offers_title_check CHECK (((jsonb_typeof(title) = 'object'::text) AND (COALESCE(btrim((title ->> 'en'::text)), ''::text) <> ''::text)));
  end if;
end $$;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'member_offers_wc_product_id_check' and conrelid = 'public.member_offers'::regclass) then
    alter table public.member_offers add constraint member_offers_wc_product_id_check CHECK (((wc_product_id IS NULL) OR (wc_product_id > 0)));
  end if;
end $$;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'player_badges_code_check' and conrelid = 'public.player_badges'::regclass) then
    alter table public.player_badges add constraint player_badges_code_check CHECK ((code = ANY (ARRAY['mirror_master'::text, 'iron_streak'::text, 'level_up'::text])));
  end if;
end $$;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'player_badges_season_check' and conrelid = 'public.player_badges'::regclass) then
    alter table public.player_badges add constraint player_badges_season_check CHECK ((season ~ '^\d{4}-\d{2}$'::text));
  end if;
end $$;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'problem_reports_app_check' and conrelid = 'public.problem_reports'::regclass) then
    alter table public.problem_reports add constraint problem_reports_app_check CHECK ((app = ANY (ARRAY['parent'::text, 'coach'::text, 'admin'::text, 'other'::text])));
  end if;
end $$;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'problem_reports_device_check' and conrelid = 'public.problem_reports'::regclass) then
    alter table public.problem_reports add constraint problem_reports_device_check CHECK (((device IS NULL) OR (char_length(device) <= 120)));
  end if;
end $$;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'problem_reports_message_check' and conrelid = 'public.problem_reports'::regclass) then
    alter table public.problem_reports add constraint problem_reports_message_check CHECK (((char_length(btrim(message)) >= 3) AND (char_length(btrim(message)) <= 2000)));
  end if;
end $$;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'problem_reports_page_path_check' and conrelid = 'public.problem_reports'::regclass) then
    alter table public.problem_reports add constraint problem_reports_page_path_check CHECK (((char_length(page_path) >= 1) AND (char_length(page_path) <= 300)));
  end if;
end $$;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'problem_reports_status_check' and conrelid = 'public.problem_reports'::regclass) then
    alter table public.problem_reports add constraint problem_reports_status_check CHECK ((status = ANY (ARRAY['open'::text, 'resolved'::text])));
  end if;
end $$;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'ride_vehicles_departure_location_check' and conrelid = 'public.ride_vehicles'::regclass) then
    alter table public.ride_vehicles add constraint ride_vehicles_departure_location_check CHECK (((departure_location IS NULL) OR ((length(btrim(departure_location)) >= 1) AND (length(btrim(departure_location)) <= 160))));
  end if;
end $$;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'ride_vehicles_kind_check' and conrelid = 'public.ride_vehicles'::regclass) then
    alter table public.ride_vehicles add constraint ride_vehicles_kind_check CHECK ((kind = ANY (ARRAY['team_van'::text, 'parent'::text])));
  end if;
end $$;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'ride_vehicles_kind_chk' and conrelid = 'public.ride_vehicles'::regclass) then
    alter table public.ride_vehicles add constraint ride_vehicles_kind_chk CHECK ((((kind = 'team_van'::text) AND ((seats_total >= 1) AND (seats_total <= 30))) OR ((kind = 'parent'::text) AND ((seats_total >= 1) AND (seats_total <= 6)) AND (driver_profile_id IS NOT NULL) AND (family_id IS NOT NULL))));
  end if;
end $$;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'ride_vehicles_pickup_note_check' and conrelid = 'public.ride_vehicles'::regclass) then
    alter table public.ride_vehicles add constraint ride_vehicles_pickup_note_check CHECK (((pickup_note IS NULL) OR (length(pickup_note) <= 300)));
  end if;
end $$;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'ride_vehicles_status_check' and conrelid = 'public.ride_vehicles'::regclass) then
    alter table public.ride_vehicles add constraint ride_vehicles_status_check CHECK ((status = ANY (ARRAY['active'::text, 'cancelled'::text])));
  end if;
end $$;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'session_pulses_effort_check' and conrelid = 'public.session_pulses'::regclass) then
    alter table public.session_pulses add constraint session_pulses_effort_check CHECK (((effort >= 1) AND (effort <= 3)));
  end if;
end $$;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'session_pulses_execution_check' and conrelid = 'public.session_pulses'::regclass) then
    alter table public.session_pulses add constraint session_pulses_execution_check CHECK (((execution >= 1) AND (execution <= 3)));
  end if;
end $$;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'session_pulses_focus_check' and conrelid = 'public.session_pulses'::regclass) then
    alter table public.session_pulses add constraint session_pulses_focus_check CHECK (((focus >= 1) AND (focus <= 3)));
  end if;
end $$;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'session_pulses_quick_cue_check' and conrelid = 'public.session_pulses'::regclass) then
    alter table public.session_pulses add constraint session_pulses_quick_cue_check CHECK (((quick_cue IS NULL) OR (length(quick_cue) <= 140)));
  end if;
end $$;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'session_pulses_session_type_check' and conrelid = 'public.session_pulses'::regclass) then
    alter table public.session_pulses add constraint session_pulses_session_type_check CHECK ((session_type = ANY (ARRAY['training'::text, 'game'::text])));
  end if;
end $$;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'skill_tags_category_check' and conrelid = 'public.skill_tags'::regclass) then
    alter table public.skill_tags add constraint skill_tags_category_check CHECK ((category = ANY (ARRAY['offense'::text, 'defense'::text, 'iq_mindset'::text])));
  end if;
end $$;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'skill_tags_code_check' and conrelid = 'public.skill_tags'::regclass) then
    alter table public.skill_tags add constraint skill_tags_code_check CHECK (((code IS NULL) OR (code ~ '^[a-z][a-z0-9_]{1,39}$'::text)));
  end if;
end $$;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'skill_tags_custom_label_check' and conrelid = 'public.skill_tags'::regclass) then
    alter table public.skill_tags add constraint skill_tags_custom_label_check CHECK (((custom_label IS NULL) OR ((length(btrim(custom_label)) >= 1) AND (length(btrim(custom_label)) <= 60))));
  end if;
end $$;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'skill_tags_label_chk' and conrelid = 'public.skill_tags'::regclass) then
    alter table public.skill_tags add constraint skill_tags_label_chk CHECK (((code IS NOT NULL) OR (custom_label IS NOT NULL)));
  end if;
end $$;
-- 3b. Foreign keys
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'attendance_sheet_reminders_event_id_fkey' and conrelid = 'public.attendance_sheet_reminders'::regclass) then
    alter table public.attendance_sheet_reminders add constraint attendance_sheet_reminders_event_id_fkey FOREIGN KEY (event_id) REFERENCES events(id) ON DELETE CASCADE;
  end if;
end $$;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'attendance_sheet_reminders_org_id_fkey' and conrelid = 'public.attendance_sheet_reminders'::regclass) then
    alter table public.attendance_sheet_reminders add constraint attendance_sheet_reminders_org_id_fkey FOREIGN KEY (org_id) REFERENCES organizations(id) ON DELETE CASCADE;
  end if;
end $$;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'attendance_sheet_reminders_profile_id_fkey' and conrelid = 'public.attendance_sheet_reminders'::regclass) then
    alter table public.attendance_sheet_reminders add constraint attendance_sheet_reminders_profile_id_fkey FOREIGN KEY (profile_id) REFERENCES profiles(id) ON DELETE CASCADE;
  end if;
end $$;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'growth_months_athlete_id_fkey' and conrelid = 'public.growth_months'::regclass) then
    alter table public.growth_months add constraint growth_months_athlete_id_fkey FOREIGN KEY (athlete_id) REFERENCES athletes(id) ON DELETE CASCADE;
  end if;
end $$;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'growth_months_coach_id_fkey' and conrelid = 'public.growth_months'::regclass) then
    alter table public.growth_months add constraint growth_months_coach_id_fkey FOREIGN KEY (coach_id) REFERENCES coaches(id) ON DELETE SET NULL;
  end if;
end $$;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'growth_months_drill_exercise_id_fkey' and conrelid = 'public.growth_months'::regclass) then
    alter table public.growth_months add constraint growth_months_drill_exercise_id_fkey FOREIGN KEY (drill_exercise_id) REFERENCES exercises(id) ON DELETE SET NULL;
  end if;
end $$;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'growth_months_glow_tag_id_fkey' and conrelid = 'public.growth_months'::regclass) then
    alter table public.growth_months add constraint growth_months_glow_tag_id_fkey FOREIGN KEY (glow_tag_id) REFERENCES skill_tags(id) ON DELETE SET NULL;
  end if;
end $$;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'growth_months_grow_tag_id_fkey' and conrelid = 'public.growth_months'::regclass) then
    alter table public.growth_months add constraint growth_months_grow_tag_id_fkey FOREIGN KEY (grow_tag_id) REFERENCES skill_tags(id) ON DELETE SET NULL;
  end if;
end $$;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'growth_months_org_id_fkey' and conrelid = 'public.growth_months'::regclass) then
    alter table public.growth_months add constraint growth_months_org_id_fkey FOREIGN KEY (org_id) REFERENCES organizations(id) ON DELETE CASCADE;
  end if;
end $$;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'growth_months_player_submitted_by_fkey' and conrelid = 'public.growth_months'::regclass) then
    alter table public.growth_months add constraint growth_months_player_submitted_by_fkey FOREIGN KEY (player_submitted_by) REFERENCES profiles(id) ON DELETE SET NULL;
  end if;
end $$;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'growth_months_published_by_fkey' and conrelid = 'public.growth_months'::regclass) then
    alter table public.growth_months add constraint growth_months_published_by_fkey FOREIGN KEY (published_by) REFERENCES profiles(id) ON DELETE SET NULL;
  end if;
end $$;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'growth_months_strength_1_id_fkey' and conrelid = 'public.growth_months'::regclass) then
    alter table public.growth_months add constraint growth_months_strength_1_id_fkey FOREIGN KEY (strength_1_id) REFERENCES skill_tags(id) ON DELETE SET NULL;
  end if;
end $$;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'growth_months_strength_2_id_fkey' and conrelid = 'public.growth_months'::regclass) then
    alter table public.growth_months add constraint growth_months_strength_2_id_fkey FOREIGN KEY (strength_2_id) REFERENCES skill_tags(id) ON DELETE SET NULL;
  end if;
end $$;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'growth_months_weakness_id_fkey' and conrelid = 'public.growth_months'::regclass) then
    alter table public.growth_months add constraint growth_months_weakness_id_fkey FOREIGN KEY (weakness_id) REFERENCES skill_tags(id) ON DELETE SET NULL;
  end if;
end $$;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'growth_notes_athlete_id_fkey' and conrelid = 'public.growth_notes'::regclass) then
    alter table public.growth_notes add constraint growth_notes_athlete_id_fkey FOREIGN KEY (athlete_id) REFERENCES athletes(id) ON DELETE CASCADE;
  end if;
end $$;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'growth_notes_month_id_fkey' and conrelid = 'public.growth_notes'::regclass) then
    alter table public.growth_notes add constraint growth_notes_month_id_fkey FOREIGN KEY (month_id) REFERENCES growth_months(id) ON DELETE CASCADE;
  end if;
end $$;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'growth_notes_org_id_fkey' and conrelid = 'public.growth_notes'::regclass) then
    alter table public.growth_notes add constraint growth_notes_org_id_fkey FOREIGN KEY (org_id) REFERENCES organizations(id) ON DELETE CASCADE;
  end if;
end $$;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'member_offers_org_id_fkey' and conrelid = 'public.member_offers'::regclass) then
    alter table public.member_offers add constraint member_offers_org_id_fkey FOREIGN KEY (org_id) REFERENCES organizations(id) ON DELETE CASCADE;
  end if;
end $$;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'member_offers_program_id_fkey' and conrelid = 'public.member_offers'::regclass) then
    alter table public.member_offers add constraint member_offers_program_id_fkey FOREIGN KEY (program_id) REFERENCES programs(id) ON DELETE SET NULL;
  end if;
end $$;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'player_badges_athlete_id_fkey' and conrelid = 'public.player_badges'::regclass) then
    alter table public.player_badges add constraint player_badges_athlete_id_fkey FOREIGN KEY (athlete_id) REFERENCES athletes(id) ON DELETE CASCADE;
  end if;
end $$;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'player_badges_month_id_fkey' and conrelid = 'public.player_badges'::regclass) then
    alter table public.player_badges add constraint player_badges_month_id_fkey FOREIGN KEY (month_id) REFERENCES growth_months(id) ON DELETE SET NULL;
  end if;
end $$;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'player_badges_org_id_fkey' and conrelid = 'public.player_badges'::regclass) then
    alter table public.player_badges add constraint player_badges_org_id_fkey FOREIGN KEY (org_id) REFERENCES organizations(id) ON DELETE CASCADE;
  end if;
end $$;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'problem_reports_org_id_fkey' and conrelid = 'public.problem_reports'::regclass) then
    alter table public.problem_reports add constraint problem_reports_org_id_fkey FOREIGN KEY (org_id) REFERENCES organizations(id) ON DELETE CASCADE;
  end if;
end $$;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'problem_reports_reporter_id_fkey' and conrelid = 'public.problem_reports'::regclass) then
    alter table public.problem_reports add constraint problem_reports_reporter_id_fkey FOREIGN KEY (reporter_id) REFERENCES profiles(id) ON DELETE CASCADE;
  end if;
end $$;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'problem_reports_resolved_by_fkey' and conrelid = 'public.problem_reports'::regclass) then
    alter table public.problem_reports add constraint problem_reports_resolved_by_fkey FOREIGN KEY (resolved_by) REFERENCES profiles(id) ON DELETE SET NULL;
  end if;
end $$;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'ride_passengers_athlete_id_fkey' and conrelid = 'public.ride_passengers'::regclass) then
    alter table public.ride_passengers add constraint ride_passengers_athlete_id_fkey FOREIGN KEY (athlete_id) REFERENCES athletes(id) ON DELETE CASCADE;
  end if;
end $$;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'ride_passengers_claimed_by_fkey' and conrelid = 'public.ride_passengers'::regclass) then
    alter table public.ride_passengers add constraint ride_passengers_claimed_by_fkey FOREIGN KEY (claimed_by) REFERENCES profiles(id) ON DELETE SET NULL;
  end if;
end $$;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'ride_passengers_event_id_fkey' and conrelid = 'public.ride_passengers'::regclass) then
    alter table public.ride_passengers add constraint ride_passengers_event_id_fkey FOREIGN KEY (event_id) REFERENCES events(id) ON DELETE CASCADE;
  end if;
end $$;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'ride_passengers_org_id_fkey' and conrelid = 'public.ride_passengers'::regclass) then
    alter table public.ride_passengers add constraint ride_passengers_org_id_fkey FOREIGN KEY (org_id) REFERENCES organizations(id) ON DELETE CASCADE;
  end if;
end $$;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'ride_passengers_vehicle_id_fkey' and conrelid = 'public.ride_passengers'::regclass) then
    alter table public.ride_passengers add constraint ride_passengers_vehicle_id_fkey FOREIGN KEY (vehicle_id) REFERENCES ride_vehicles(id) ON DELETE CASCADE;
  end if;
end $$;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'ride_vehicles_created_by_fkey' and conrelid = 'public.ride_vehicles'::regclass) then
    alter table public.ride_vehicles add constraint ride_vehicles_created_by_fkey FOREIGN KEY (created_by) REFERENCES profiles(id) ON DELETE SET NULL;
  end if;
end $$;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'ride_vehicles_driver_profile_id_fkey' and conrelid = 'public.ride_vehicles'::regclass) then
    alter table public.ride_vehicles add constraint ride_vehicles_driver_profile_id_fkey FOREIGN KEY (driver_profile_id) REFERENCES profiles(id) ON DELETE CASCADE;
  end if;
end $$;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'ride_vehicles_event_id_fkey' and conrelid = 'public.ride_vehicles'::regclass) then
    alter table public.ride_vehicles add constraint ride_vehicles_event_id_fkey FOREIGN KEY (event_id) REFERENCES events(id) ON DELETE CASCADE;
  end if;
end $$;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'ride_vehicles_family_id_fkey' and conrelid = 'public.ride_vehicles'::regclass) then
    alter table public.ride_vehicles add constraint ride_vehicles_family_id_fkey FOREIGN KEY (family_id) REFERENCES families(id) ON DELETE CASCADE;
  end if;
end $$;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'ride_vehicles_org_id_fkey' and conrelid = 'public.ride_vehicles'::regclass) then
    alter table public.ride_vehicles add constraint ride_vehicles_org_id_fkey FOREIGN KEY (org_id) REFERENCES organizations(id) ON DELETE CASCADE;
  end if;
end $$;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'session_pulses_athlete_id_fkey' and conrelid = 'public.session_pulses'::regclass) then
    alter table public.session_pulses add constraint session_pulses_athlete_id_fkey FOREIGN KEY (athlete_id) REFERENCES athletes(id) ON DELETE CASCADE;
  end if;
end $$;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'session_pulses_coach_id_fkey' and conrelid = 'public.session_pulses'::regclass) then
    alter table public.session_pulses add constraint session_pulses_coach_id_fkey FOREIGN KEY (coach_id) REFERENCES coaches(id) ON DELETE SET NULL;
  end if;
end $$;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'session_pulses_created_by_fkey' and conrelid = 'public.session_pulses'::regclass) then
    alter table public.session_pulses add constraint session_pulses_created_by_fkey FOREIGN KEY (created_by) REFERENCES profiles(id) ON DELETE SET NULL;
  end if;
end $$;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'session_pulses_event_id_fkey' and conrelid = 'public.session_pulses'::regclass) then
    alter table public.session_pulses add constraint session_pulses_event_id_fkey FOREIGN KEY (event_id) REFERENCES events(id) ON DELETE SET NULL;
  end if;
end $$;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'session_pulses_org_id_fkey' and conrelid = 'public.session_pulses'::regclass) then
    alter table public.session_pulses add constraint session_pulses_org_id_fkey FOREIGN KEY (org_id) REFERENCES organizations(id) ON DELETE CASCADE;
  end if;
end $$;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'skill_tags_drill_exercise_id_fkey' and conrelid = 'public.skill_tags'::regclass) then
    alter table public.skill_tags add constraint skill_tags_drill_exercise_id_fkey FOREIGN KEY (drill_exercise_id) REFERENCES exercises(id) ON DELETE SET NULL;
  end if;
end $$;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'skill_tags_org_id_fkey' and conrelid = 'public.skill_tags'::regclass) then
    alter table public.skill_tags add constraint skill_tags_org_id_fkey FOREIGN KEY (org_id) REFERENCES organizations(id) ON DELETE CASCADE;
  end if;
end $$;
-- 3c. Indexes
CREATE INDEX IF NOT EXISTS idx_attendance_sheet_reminders_org ON public.attendance_sheet_reminders USING btree (org_id, sent_at DESC);
CREATE INDEX IF NOT EXISTS growth_months_org_month_idx ON public.growth_months USING btree (org_id, month, status);
CREATE INDEX IF NOT EXISTS growth_notes_athlete_idx ON public.growth_notes USING btree (athlete_id);
CREATE INDEX IF NOT EXISTS growth_notes_org_idx ON public.growth_notes USING btree (org_id);
CREATE INDEX IF NOT EXISTS member_offers_org_idx ON public.member_offers USING btree (org_id, kind, sort);
CREATE INDEX IF NOT EXISTS member_offers_program_idx ON public.member_offers USING btree (program_id) WHERE (program_id IS NOT NULL);
CREATE INDEX IF NOT EXISTS player_badges_athlete_idx ON public.player_badges USING btree (athlete_id);
CREATE INDEX IF NOT EXISTS player_badges_org_idx ON public.player_badges USING btree (org_id);
CREATE INDEX IF NOT EXISTS problem_reports_org_idx ON public.problem_reports USING btree (org_id);
CREATE INDEX IF NOT EXISTS problem_reports_org_status_idx ON public.problem_reports USING btree (org_id, status, created_at DESC);
CREATE INDEX IF NOT EXISTS problem_reports_reporter_idx ON public.problem_reports USING btree (reporter_id);
CREATE INDEX IF NOT EXISTS ride_passengers_athlete_idx ON public.ride_passengers USING btree (athlete_id);
CREATE INDEX IF NOT EXISTS ride_passengers_org_idx ON public.ride_passengers USING btree (org_id);
CREATE INDEX IF NOT EXISTS ride_passengers_vehicle_idx ON public.ride_passengers USING btree (vehicle_id);
CREATE INDEX IF NOT EXISTS ride_vehicles_event_idx ON public.ride_vehicles USING btree (event_id);
CREATE UNIQUE INDEX IF NOT EXISTS ride_vehicles_one_offer_uidx ON public.ride_vehicles USING btree (event_id, driver_profile_id) WHERE ((kind = 'parent'::text) AND (status = 'active'::text));
CREATE UNIQUE INDEX IF NOT EXISTS ride_vehicles_one_van_uidx ON public.ride_vehicles USING btree (event_id) WHERE ((kind = 'team_van'::text) AND (status = 'active'::text));
CREATE INDEX IF NOT EXISTS ride_vehicles_org_idx ON public.ride_vehicles USING btree (org_id);
CREATE INDEX IF NOT EXISTS session_pulses_athlete_date_idx ON public.session_pulses USING btree (athlete_id, session_date DESC);
CREATE UNIQUE INDEX IF NOT EXISTS session_pulses_event_athlete_uidx ON public.session_pulses USING btree (event_id, athlete_id) WHERE (event_id IS NOT NULL);
CREATE INDEX IF NOT EXISTS session_pulses_org_idx ON public.session_pulses USING btree (org_id);
CREATE UNIQUE INDEX IF NOT EXISTS skill_tags_org_code_uidx ON public.skill_tags USING btree (org_id, code) WHERE (code IS NOT NULL);
CREATE INDEX IF NOT EXISTS skill_tags_org_idx ON public.skill_tags USING btree (org_id, sort_order);
-- 3d. Row level security and grants as in production
alter table public.attendance_sheet_reminders enable row level security;
revoke select, insert, update, delete, truncate, references, trigger on table public.attendance_sheet_reminders from public;
revoke select, insert, update, delete, truncate, references, trigger on table public.attendance_sheet_reminders from anon;
grant select, insert, update, delete, truncate, references, trigger on table public.attendance_sheet_reminders to authenticated;
grant select, insert, update, delete, truncate, references, trigger on table public.attendance_sheet_reminders to service_role;
alter table public.growth_months enable row level security;
revoke select, insert, update, delete, truncate, references, trigger on table public.growth_months from public;
grant select, insert, update, delete, truncate, references, trigger on table public.growth_months to anon;
grant select, insert, update, delete, truncate, references, trigger on table public.growth_months to authenticated;
grant select, insert, update, delete, truncate, references, trigger on table public.growth_months to service_role;
alter table public.growth_notes enable row level security;
revoke select, insert, update, delete, truncate, references, trigger on table public.growth_notes from public;
grant select, insert, update, delete, truncate, references, trigger on table public.growth_notes to anon;
grant select, insert, update, delete, truncate, references, trigger on table public.growth_notes to authenticated;
grant select, insert, update, delete, truncate, references, trigger on table public.growth_notes to service_role;
alter table public.member_offers enable row level security;
revoke select, insert, update, delete, truncate, references, trigger on table public.member_offers from public;
revoke select, insert, update, delete, truncate, references, trigger on table public.member_offers from anon;
grant select, insert, update, delete, truncate, references, trigger on table public.member_offers to authenticated;
grant select, insert, update, delete, truncate, references, trigger on table public.member_offers to service_role;
alter table public.player_badges enable row level security;
revoke select, insert, update, delete, truncate, references, trigger on table public.player_badges from public;
grant select, insert, update, delete, truncate, references, trigger on table public.player_badges to anon;
grant select, insert, update, delete, truncate, references, trigger on table public.player_badges to authenticated;
grant select, insert, update, delete, truncate, references, trigger on table public.player_badges to service_role;
alter table public.problem_reports enable row level security;
revoke select, insert, update, delete, truncate, references, trigger on table public.problem_reports from public;
grant select, insert, update, delete, truncate, references, trigger on table public.problem_reports to anon;
grant select, insert, update, delete, truncate, references, trigger on table public.problem_reports to authenticated;
grant select, insert, update, delete, truncate, references, trigger on table public.problem_reports to service_role;
alter table public.ride_passengers enable row level security;
alter table public.ride_passengers force row level security;
revoke select, insert, update, delete, truncate, references, trigger on table public.ride_passengers from public;
revoke insert, update, delete, truncate on table public.ride_passengers from anon;
grant select, references, trigger on table public.ride_passengers to anon;
revoke insert, update, delete, truncate on table public.ride_passengers from authenticated;
grant select, references, trigger on table public.ride_passengers to authenticated;
grant select, insert, update, delete, truncate, references, trigger on table public.ride_passengers to service_role;
alter table public.ride_vehicles enable row level security;
alter table public.ride_vehicles force row level security;
revoke select, insert, update, delete, truncate, references, trigger on table public.ride_vehicles from public;
revoke insert, update, delete, truncate on table public.ride_vehicles from anon;
grant select, references, trigger on table public.ride_vehicles to anon;
revoke insert, update, delete, truncate on table public.ride_vehicles from authenticated;
grant select, references, trigger on table public.ride_vehicles to authenticated;
grant select, insert, update, delete, truncate, references, trigger on table public.ride_vehicles to service_role;
alter table public.session_pulses enable row level security;
revoke select, insert, update, delete, truncate, references, trigger on table public.session_pulses from public;
grant select, insert, update, delete, truncate, references, trigger on table public.session_pulses to anon;
grant select, insert, update, delete, truncate, references, trigger on table public.session_pulses to authenticated;
grant select, insert, update, delete, truncate, references, trigger on table public.session_pulses to service_role;
alter table public.skill_tags enable row level security;
revoke select, insert, update, delete, truncate, references, trigger on table public.skill_tags from public;
grant select, insert, update, delete, truncate, references, trigger on table public.skill_tags to anon;
grant select, insert, update, delete, truncate, references, trigger on table public.skill_tags to authenticated;
grant select, insert, update, delete, truncate, references, trigger on table public.skill_tags to service_role;

-- 1b. Check constraints on the production-only columns of existing tables
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'program_divisions_genders_chk' and conrelid = 'public.program_divisions'::regclass) then
    alter table public.program_divisions add constraint program_divisions_genders_chk CHECK (((genders IS NULL) OR (((cardinality(genders) >= 1) AND (cardinality(genders) <= 3)) AND (genders <@ ARRAY['female'::text, 'male'::text, 'other'::text]))));
  end if;
end $$;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'program_packages_division_ids_chk' and conrelid = 'public.program_packages'::regclass) then
    alter table public.program_packages add constraint program_packages_division_ids_chk CHECK (((division_ids IS NULL) OR ((cardinality(division_ids) >= 1) AND (cardinality(division_ids) <= 50))));
  end if;
end $$;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'programs_billing_activity_chk' and conrelid = 'public.programs'::regclass) then
    alter table public.programs add constraint programs_billing_activity_chk CHECK (((billing_activity IS NULL) OR is_billing_activity(billing_activity)));
  end if;
end $$;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'team_absence_reports_source_chk' and conrelid = 'public.team_absence_reports'::regclass) then
    alter table public.team_absence_reports add constraint team_absence_reports_source_chk CHECK ((source = ANY (ARRAY['report'::text, 'reply'::text])));
  end if;
end $$;

-- 5. Production-only policies ---------------------------------------------------
do $$ begin
  if not exists (select 1 from pg_policies where schemaname = 'public' and tablename = 'attendance_sheet_reminders' and policyname = 'attendance_sheet_reminders_no_delete') then
    create policy attendance_sheet_reminders_no_delete on public.attendance_sheet_reminders as permissive for delete to authenticated
      using (false);
  end if;
end $$;
do $$ begin
  if not exists (select 1 from pg_policies where schemaname = 'public' and tablename = 'attendance_sheet_reminders' and policyname = 'attendance_sheet_reminders_no_insert') then
    create policy attendance_sheet_reminders_no_insert on public.attendance_sheet_reminders as permissive for insert to authenticated
      with check (false);
  end if;
end $$;
do $$ begin
  if not exists (select 1 from pg_policies where schemaname = 'public' and tablename = 'attendance_sheet_reminders' and policyname = 'attendance_sheet_reminders_no_update') then
    create policy attendance_sheet_reminders_no_update on public.attendance_sheet_reminders as permissive for update to authenticated
      using (false)
      with check (false);
  end if;
end $$;
do $$ begin
  if not exists (select 1 from pg_policies where schemaname = 'public' and tablename = 'attendance_sheet_reminders' and policyname = 'attendance_sheet_reminders_select') then
    create policy attendance_sheet_reminders_select on public.attendance_sheet_reminders as permissive for select to authenticated
      using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (( SELECT is_admin() AS is_admin) OR (profile_id = ( SELECT auth.uid() AS uid)))));
  end if;
end $$;
do $$ begin
  if not exists (select 1 from pg_policies where schemaname = 'public' and tablename = 'event_rsvps' and policyname = 'event_rsvps_player_insert') then
    create policy event_rsvps_player_insert on public.event_rsvps as permissive for insert to public
      with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (athlete_id = ( SELECT current_player_athlete_id() AS current_player_athlete_id)) AND COALESCE((event_id = ANY (( SELECT my_readable_event_ids() AS my_readable_event_ids)::uuid[])), false) AND (responded_by = ( SELECT auth.uid() AS uid))));
  end if;
end $$;
do $$ begin
  if not exists (select 1 from pg_policies where schemaname = 'public' and tablename = 'event_rsvps' and policyname = 'event_rsvps_player_update') then
    create policy event_rsvps_player_update on public.event_rsvps as permissive for update to public
      using ((athlete_id = ( SELECT current_player_athlete_id() AS current_player_athlete_id)))
      with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (athlete_id = ( SELECT current_player_athlete_id() AS current_player_athlete_id)) AND COALESCE((event_id = ANY (( SELECT my_readable_event_ids() AS my_readable_event_ids)::uuid[])), false) AND (responded_by = ( SELECT auth.uid() AS uid))));
  end if;
end $$;
do $$ begin
  if not exists (select 1 from pg_policies where schemaname = 'public' and tablename = 'growth_months' and policyname = 'growth_months_delete') then
    create policy growth_months_delete on public.growth_months as permissive for delete to authenticated
      using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
  end if;
end $$;
do $$ begin
  if not exists (select 1 from pg_policies where schemaname = 'public' and tablename = 'growth_months' and policyname = 'growth_months_select') then
    create policy growth_months_select on public.growth_months as permissive for select to authenticated
      using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (( SELECT is_admin() AS is_admin) OR COALESCE((athlete_id = ANY (( SELECT my_coached_athlete_ids() AS my_coached_athlete_ids)::uuid[])), false) OR ((status = ANY (ARRAY['published'::text, 'awaiting_player'::text])) AND ((athlete_id = ( SELECT current_player_athlete_id() AS current_player_athlete_id)) OR COALESCE((athlete_id = ANY (( SELECT my_guarded_athlete_ids() AS my_guarded_athlete_ids)::uuid[])), false) OR COALESCE((athlete_id = ANY (( SELECT my_linked_athlete_ids('view'::text) AS my_linked_athlete_ids)::uuid[])), false))))));
  end if;
end $$;
do $$ begin
  if not exists (select 1 from pg_policies where schemaname = 'public' and tablename = 'growth_notes' and policyname = 'growth_notes_select') then
    create policy growth_notes_select on public.growth_notes as permissive for select to authenticated
      using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (( SELECT is_admin() AS is_admin) OR COALESCE((athlete_id = ANY (( SELECT my_coached_athlete_ids() AS my_coached_athlete_ids)::uuid[])), false) OR (athlete_id = ( SELECT current_player_athlete_id() AS current_player_athlete_id)) OR (COALESCE((athlete_id = ANY (( SELECT my_guarded_athlete_ids() AS my_guarded_athlete_ids)::uuid[])), false) AND growth_notes_shared(athlete_id)))));
  end if;
end $$;
do $$ begin
  if not exists (select 1 from pg_policies where schemaname = 'public' and tablename = 'member_offers' and policyname = 'member_offers_delete') then
    create policy member_offers_delete on public.member_offers as permissive for delete to public
      using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
  end if;
end $$;
do $$ begin
  if not exists (select 1 from pg_policies where schemaname = 'public' and tablename = 'member_offers' and policyname = 'member_offers_insert') then
    create policy member_offers_insert on public.member_offers as permissive for insert to public
      with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
  end if;
end $$;
do $$ begin
  if not exists (select 1 from pg_policies where schemaname = 'public' and tablename = 'member_offers' and policyname = 'member_offers_select') then
    create policy member_offers_select on public.member_offers as permissive for select to public
      using ((org_id = ( SELECT current_org_id() AS current_org_id)));
  end if;
end $$;
do $$ begin
  if not exists (select 1 from pg_policies where schemaname = 'public' and tablename = 'member_offers' and policyname = 'member_offers_update') then
    create policy member_offers_update on public.member_offers as permissive for update to public
      using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)))
      with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
  end if;
end $$;
do $$ begin
  if not exists (select 1 from pg_policies where schemaname = 'public' and tablename = 'player_badges' and policyname = 'player_badges_select') then
    create policy player_badges_select on public.player_badges as permissive for select to authenticated
      using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (( SELECT is_admin() AS is_admin) OR COALESCE((athlete_id = ANY (( SELECT my_coached_athlete_ids() AS my_coached_athlete_ids)::uuid[])), false) OR (athlete_id = ( SELECT current_player_athlete_id() AS current_player_athlete_id)) OR COALESCE((athlete_id = ANY (( SELECT my_guarded_athlete_ids() AS my_guarded_athlete_ids)::uuid[])), false))));
  end if;
end $$;
do $$ begin
  if not exists (select 1 from pg_policies where schemaname = 'public' and tablename = 'problem_reports' and policyname = 'problem_reports_delete') then
    create policy problem_reports_delete on public.problem_reports as permissive for delete to authenticated
      using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
  end if;
end $$;
do $$ begin
  if not exists (select 1 from pg_policies where schemaname = 'public' and tablename = 'problem_reports' and policyname = 'problem_reports_insert') then
    create policy problem_reports_insert on public.problem_reports as permissive for insert to authenticated
      with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (reporter_id = ( SELECT auth.uid() AS uid)) AND (status = 'open'::text) AND (resolved_at IS NULL) AND (resolved_by IS NULL)));
  end if;
end $$;
do $$ begin
  if not exists (select 1 from pg_policies where schemaname = 'public' and tablename = 'problem_reports' and policyname = 'problem_reports_select') then
    create policy problem_reports_select on public.problem_reports as permissive for select to authenticated
      using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ((reporter_id = ( SELECT auth.uid() AS uid)) OR ( SELECT is_admin() AS is_admin))));
  end if;
end $$;
do $$ begin
  if not exists (select 1 from pg_policies where schemaname = 'public' and tablename = 'problem_reports' and policyname = 'problem_reports_update') then
    create policy problem_reports_update on public.problem_reports as permissive for update to authenticated
      using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)))
      with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
  end if;
end $$;
do $$ begin
  if not exists (select 1 from pg_policies where schemaname = 'public' and tablename = 'ride_passengers' and policyname = 'ride_passengers_select') then
    create policy ride_passengers_select on public.ride_passengers as permissive for select to authenticated
      using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ride_can_view(event_id)));
  end if;
end $$;
do $$ begin
  if not exists (select 1 from pg_policies where schemaname = 'public' and tablename = 'ride_vehicles' and policyname = 'ride_vehicles_select') then
    create policy ride_vehicles_select on public.ride_vehicles as permissive for select to authenticated
      using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ride_can_view(event_id)));
  end if;
end $$;
do $$ begin
  if not exists (select 1 from pg_policies where schemaname = 'public' and tablename = 'session_pulses' and policyname = 'session_pulses_delete') then
    create policy session_pulses_delete on public.session_pulses as permissive for delete to authenticated
      using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (( SELECT is_admin() AS is_admin) OR COALESCE((athlete_id = ANY (( SELECT my_coached_athlete_ids() AS my_coached_athlete_ids)::uuid[])), false))));
  end if;
end $$;
do $$ begin
  if not exists (select 1 from pg_policies where schemaname = 'public' and tablename = 'session_pulses' and policyname = 'session_pulses_insert') then
    create policy session_pulses_insert on public.session_pulses as permissive for insert to authenticated
      with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (( SELECT is_admin() AS is_admin) OR COALESCE((athlete_id = ANY (( SELECT my_coached_athlete_ids() AS my_coached_athlete_ids)::uuid[])), false)) AND (EXISTS ( SELECT 1
   FROM athletes a
  WHERE ((a.id = session_pulses.athlete_id) AND (a.org_id = session_pulses.org_id))))));
  end if;
end $$;
do $$ begin
  if not exists (select 1 from pg_policies where schemaname = 'public' and tablename = 'session_pulses' and policyname = 'session_pulses_select') then
    create policy session_pulses_select on public.session_pulses as permissive for select to authenticated
      using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (( SELECT is_admin() AS is_admin) OR COALESCE((athlete_id = ANY (( SELECT my_coached_athlete_ids() AS my_coached_athlete_ids)::uuid[])), false))));
  end if;
end $$;
do $$ begin
  if not exists (select 1 from pg_policies where schemaname = 'public' and tablename = 'session_pulses' and policyname = 'session_pulses_update') then
    create policy session_pulses_update on public.session_pulses as permissive for update to authenticated
      using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (( SELECT is_admin() AS is_admin) OR COALESCE((athlete_id = ANY (( SELECT my_coached_athlete_ids() AS my_coached_athlete_ids)::uuid[])), false))))
      with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (( SELECT is_admin() AS is_admin) OR COALESCE((athlete_id = ANY (( SELECT my_coached_athlete_ids() AS my_coached_athlete_ids)::uuid[])), false))));
  end if;
end $$;
do $$ begin
  if not exists (select 1 from pg_policies where schemaname = 'public' and tablename = 'skill_tags' and policyname = 'skill_tags_delete') then
    create policy skill_tags_delete on public.skill_tags as permissive for delete to authenticated
      using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
  end if;
end $$;
do $$ begin
  if not exists (select 1 from pg_policies where schemaname = 'public' and tablename = 'skill_tags' and policyname = 'skill_tags_insert') then
    create policy skill_tags_insert on public.skill_tags as permissive for insert to authenticated
      with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
  end if;
end $$;
do $$ begin
  if not exists (select 1 from pg_policies where schemaname = 'public' and tablename = 'skill_tags' and policyname = 'skill_tags_select') then
    create policy skill_tags_select on public.skill_tags as permissive for select to authenticated
      using ((org_id = ( SELECT current_org_id() AS current_org_id)));
  end if;
end $$;
do $$ begin
  if not exists (select 1 from pg_policies where schemaname = 'public' and tablename = 'skill_tags' and policyname = 'skill_tags_update') then
    create policy skill_tags_update on public.skill_tags as permissive for update to authenticated
      using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)))
      with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
  end if;
end $$;

-- 4. Production-only triggers ---------------------------------------------------
CREATE OR REPLACE TRIGGER trg_event_rsvps_absence AFTER INSERT OR UPDATE OF status, note ON public.event_rsvps FOR EACH ROW EXECUTE FUNCTION ta_reply_to_absence();
CREATE OR REPLACE TRIGGER trg_event_rsvps_ride_guard BEFORE INSERT OR UPDATE ON public.event_rsvps FOR EACH ROW EXECUTE FUNCTION ride_rsvp_guard();
CREATE OR REPLACE TRIGGER trg_event_rsvps_ride_release AFTER INSERT OR DELETE OR UPDATE ON public.event_rsvps FOR EACH ROW EXECUTE FUNCTION ride_rsvp_release();
CREATE OR REPLACE TRIGGER trg_growth_months_updated_at BEFORE UPDATE ON public.growth_months FOR EACH ROW EXECUTE FUNCTION set_updated_at();
CREATE OR REPLACE TRIGGER trg_growth_notes_updated_at BEFORE UPDATE ON public.growth_notes FOR EACH ROW EXECUTE FUNCTION set_updated_at();
CREATE OR REPLACE TRIGGER trg_member_offers_program BEFORE INSERT OR UPDATE ON public.member_offers FOR EACH ROW EXECUTE FUNCTION member_offers_check_program();
CREATE OR REPLACE TRIGGER trg_member_offers_updated BEFORE UPDATE ON public.member_offers FOR EACH ROW EXECUTE FUNCTION set_updated_at();
CREATE OR REPLACE TRIGGER trg_problem_reports_updated_at BEFORE UPDATE ON public.problem_reports FOR EACH ROW EXECUTE FUNCTION set_updated_at();
CREATE OR REPLACE TRIGGER trg_program_applications_team_rules BEFORE INSERT OR UPDATE OF package_id, division_id ON public.program_applications FOR EACH ROW EXECUTE FUNCTION program_applications_team_rules();
CREATE OR REPLACE TRIGGER trg_audit_ride_passengers AFTER INSERT OR DELETE OR UPDATE ON public.ride_passengers FOR EACH ROW EXECUTE FUNCTION audit_trigger();
CREATE OR REPLACE TRIGGER trg_ride_passengers_updated BEFORE UPDATE ON public.ride_passengers FOR EACH ROW EXECUTE FUNCTION set_updated_at();
CREATE OR REPLACE TRIGGER trg_audit_ride_vehicles AFTER INSERT OR DELETE OR UPDATE ON public.ride_vehicles FOR EACH ROW EXECUTE FUNCTION audit_trigger();
CREATE OR REPLACE TRIGGER trg_ride_vehicles_updated BEFORE UPDATE ON public.ride_vehicles FOR EACH ROW EXECUTE FUNCTION set_updated_at();
CREATE OR REPLACE TRIGGER trg_session_pulses_updated_at BEFORE UPDATE ON public.session_pulses FOR EACH ROW EXECUTE FUNCTION set_updated_at();
CREATE OR REPLACE TRIGGER trg_skill_tags_updated_at BEFORE UPDATE ON public.skill_tags FOR EACH ROW EXECUTE FUNCTION set_updated_at();

-- 6. Functions whose production body differs from the repo (production wins) -----
-- billing_link_activity_trigger()
CREATE OR REPLACE FUNCTION public.billing_link_activity_trigger()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_activity text := tg_argv[0]; v_prog text;
begin
  if new.invoice_id is null then return new; end if;
  if tg_op = 'UPDATE' and new.invoice_id is not distinct from old.invoice_id then return new; end if;
  if tg_table_name = 'registrations' then
    v_activity := public.billing_derive_activity(new.org_id, new.program_id, new.id, null, null, null);
  elsif tg_table_name = 'program_applications' then
    select billing_activity into v_prog from public.programs where id = new.program_id;
    v_activity := coalesce(v_prog, v_activity);
  end if;
  perform public.billing_link_invoice_activity(new.invoice_id, v_activity);
  return new;
end $function$;

-- gc_attach(p_request uuid, p_kind text, p_item uuid, p_token_hash text)
CREATE OR REPLACE FUNCTION public.gc_attach(p_request uuid, p_kind text, p_item uuid, p_token_hash text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  if p_token_hash is null or p_token_hash !~ '^[0-9a-f]{64}$' then raise exception 'TOKEN_REQUIRED' using errcode = 'P0001'; end if;
  update public.guardian_consent_requests
     set registration_ids = case when p_kind = 'registration' then array_append(registration_ids, p_item) else registration_ids end,
         booking_ids = case when p_kind = 'booking' then array_append(booking_ids, p_item) else booking_ids end,
         token_hash = p_token_hash, token_issued_at = now(),
         expires_at = coalesce(expires_at, now() + make_interval(hours => public.gc_hold_hours_for(relation))),
         consent_forms = public.gc_consent_forms(org_id)
   where id = p_request and status = 'pending';
  if not found then raise exception 'CONSENT_NOT_PENDING' using errcode = 'P0001'; end if;
end $function$;

-- is_player_of_athlete(p_athlete uuid)
CREATE OR REPLACE FUNCTION public.is_player_of_athlete(p_athlete uuid)
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select coalesce(p_athlete is not null and p_athlete = public.current_player_athlete_id(), false);
$function$;

-- ta_sheet_json(p_event uuid)
CREATE OR REPLACE FUNCTION public.ta_sheet_json(p_event uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_ev    public.events%rowtype;
  s       public.team_attendance_sheets%rowtype;
  v_team  text;
  v_tz    text;
  v_marks jsonb;
  v_admin boolean := public.is_admin();
  v_tc    boolean;
  v_sub   boolean;
begin
  select * into v_ev from public.events where id = p_event;
  select name into v_team from public.teams where id = v_ev.team_id;
  if v_team is null and v_ev.training_session_id is not null then
    select ts.name into v_team from public.training_sessions x join public.training_services ts on ts.id = x.service_id
     where x.id = v_ev.training_session_id;
  end if;
  v_tz := public.ta_tz(v_ev.org_id);
  v_tc := v_ev.team_id is not null and public.coach_coaches_team(v_ev.team_id);
  v_sub := not v_tc and public.coach_can_run_event(p_event);
  select * into s from public.team_attendance_sheets where event_id = p_event;

  if s.id is not null then
    select coalesce(jsonb_agg(jsonb_build_object(
             'mark_id', m.id, 'athlete_id', m.athlete_id, 'first_name', a.first_name, 'last_name', a.last_name,
             'jersey_number', coalesce(tm.jersey_number, pp.jersey_number), 'position', coalesce(tm.position, pp.position),
             'photo_path', case when public.athlete_has_media_consent(a.org_id, a.id) then a.photo_path end,
             'is_guest', m.is_guest, 'status', m.status, 'finalized_status', m.finalized_status, 'rev', m.rev,
             'note', m.note, 'updated_by', m.updated_by, 'updated_by_name', up.full_name, 'updated_at', m.updated_at,
             'reported_absence_ack', m.reported_absence_ack,
             'reply', (select rv.status::text from public.event_rsvps rv where rv.event_id = p_event and rv.athlete_id = m.athlete_id),
             'reported_absence', (select jsonb_build_object('report_id', r.id, 'reason', r.reason, 'reason_category', r.reason_category,
                                                            'status', r.status, 'needs_review', r.needs_review,
                                                            'reporter_kind', r.reporter_kind, 'created_at', r.created_at)
                                    from public.team_absence_reports r
                                   where r.event_id = p_event and r.athlete_id = m.athlete_id and r.status in ('reported', 'acknowledged')
                                   limit 1))
             order by m.is_guest, a.last_name, a.first_name), '[]'::jsonb)
      into v_marks
      from public.team_attendance_marks m
      join public.athletes a on a.id = m.athlete_id
      left join public.team_memberships tm on tm.id = m.membership_id and tm.team_id = s.team_id
      left join lateral (select p.jersey_number, p.position from public.team_membership_periods p
                          where p.team_id = s.team_id and p.athlete_id = m.athlete_id
                            and s.roster_date between p.joined_on and p.left_on limit 1) pp on tm.id is null
      left join public.profiles up on up.id = m.updated_by
     where m.sheet_id = s.id;
  else
    -- No sheet yet: preview of the roster of the event date (not saved).
    select coalesce(jsonb_agg(jsonb_build_object(
             'mark_id', null, 'athlete_id', r.athlete_id, 'first_name', a.first_name, 'last_name', a.last_name,
             'jersey_number', r.jersey_number, 'position', r.player_position,
             'photo_path', case when public.athlete_has_media_consent(a.org_id, a.id) then a.photo_path end,
             'is_guest', false, 'status', 'unmarked', 'finalized_status', null, 'rev', 0, 'note', null,
             'updated_by', null, 'updated_by_name', null, 'updated_at', null, 'reported_absence_ack', false,
             'reply', (select rv.status::text from public.event_rsvps rv where rv.event_id = p_event and rv.athlete_id = r.athlete_id),
             'reported_absence', (select jsonb_build_object('report_id', x.id, 'reason', x.reason, 'reason_category', x.reason_category,
                                                            'status', x.status, 'needs_review', x.needs_review,
                                                            'reporter_kind', x.reporter_kind, 'created_at', x.created_at)
                                    from public.team_absence_reports x
                                   where x.event_id = p_event and x.athlete_id = r.athlete_id and x.status in ('reported', 'acknowledged')
                                   limit 1))
             order by a.last_name, a.first_name), '[]'::jsonb)
      into v_marks
      from (select ro.athlete_id, ro.jersey_number, ro.player_position
              from public.ta_roster_on(v_ev.team_id, (v_ev.starts_at at time zone v_tz)::date) ro
             where v_ev.team_id is not null
            union all
            select br.athlete_id, null::smallint, null::text
              from public.bk_event_roster(v_ev.id) br
             where v_ev.team_id is null) r
      join public.athletes a on a.id = r.athlete_id;
  end if;

  return jsonb_build_object(
    'event', jsonb_build_object('id', v_ev.id, 'team_id', v_ev.team_id, 'team_name', v_team, 'type', v_ev.type,
                                'title', v_ev.title, 'training_session_id', v_ev.training_session_id, 'starts_at', v_ev.starts_at, 'ends_at', v_ev.ends_at,
                                'status', v_ev.status, 'cancel_reason', v_ev.cancel_reason, 'timezone', v_tz,
                                'local_date', (v_ev.starts_at at time zone v_tz)::date,
                                'ended', v_ev.ends_at < now(), 'tracked', public.ta_event_tracked(v_ev.id),
                                'location_name', coalesce((select name from public.venues where id = v_ev.venue_id), v_ev.location_name, v_ev.location_text)),
    'sheet', case when s.id is null then null else jsonb_build_object(
                'id', s.id, 'status', s.status, 'version', s.version, 'roster_date', s.roster_date,
                'led_by_coach_id', s.led_by_coach_id,
                'led_by_name', (select display_name from public.coaches where id = s.led_by_coach_id),
                'finalized_at', s.finalized_at, 'finalized_by', s.finalized_by, 'first_finalized_at', s.first_finalized_at,
                'reopened_at', s.reopened_at, 'finalize_count', s.finalize_count, 'correction_count', s.correction_count) end,
    'access', jsonb_build_object('is_admin', v_admin, 'is_team_coach', v_tc, 'is_substitute', v_sub,
                                 'can_edit', v_ev.status <> 'cancelled' and coalesce(s.status, 'draft') in ('draft', 'reopened'),
                                 'can_correct', s.status = 'final',
                                 'can_resolve_requests', v_admin or v_tc),
    'marks', v_marks,
    'counts', jsonb_build_object(
       'total', jsonb_array_length(v_marks),
       'unmarked', (select count(*) from jsonb_array_elements(v_marks) x where x->>'status' = 'unmarked'),
       'present', (select count(*) from jsonb_array_elements(v_marks) x where x->>'status' = 'present'),
       'late', (select count(*) from jsonb_array_elements(v_marks) x where x->>'status' = 'late'),
       'excused', (select count(*) from jsonb_array_elements(v_marks) x where x->>'status' = 'excused'),
       'unexcused', (select count(*) from jsonb_array_elements(v_marks) x where x->>'status' = 'unexcused'),
       'guests', (select count(*) from jsonb_array_elements(v_marks) x where (x->>'is_guest')::boolean),
       'reported_absences', (select count(*) from jsonb_array_elements(v_marks) x where x->'reported_absence' <> 'null'::jsonb)));
end;
$function$;

-- 7. Check constraints production widened. Swapped only where the definition
--    differs from production (no-op on production; data is never touched).
do $$ begin
  if exists (select 1 from pg_constraint where conname = 'guardian_consent_requests_relation_chk' and conrelid = 'public.guardian_consent_requests'::regclass
             and pg_get_constraintdef(oid) <> 'CHECK ((relation = ANY (ARRAY[''nephew_niece''::text, ''friends_child''::text, ''other''::text, ''self''::text])))') then
    alter table public.guardian_consent_requests drop constraint guardian_consent_requests_relation_chk;
  end if;
  if not exists (select 1 from pg_constraint where conname = 'guardian_consent_requests_relation_chk' and conrelid = 'public.guardian_consent_requests'::regclass) then
    alter table public.guardian_consent_requests add constraint guardian_consent_requests_relation_chk CHECK ((relation = ANY (ARRAY['nephew_niece'::text, 'friends_child'::text, 'other'::text, 'self'::text])));
  end if;
end $$;
do $$ begin
  if exists (select 1 from pg_constraint where conname = 'participant_bookers_relation_chk' and conrelid = 'public.participant_bookers'::regclass
             and pg_get_constraintdef(oid) <> 'CHECK ((relation = ANY (ARRAY[''nephew_niece''::text, ''friends_child''::text, ''other''::text, ''self''::text])))') then
    alter table public.participant_bookers drop constraint participant_bookers_relation_chk;
  end if;
  if not exists (select 1 from pg_constraint where conname = 'participant_bookers_relation_chk' and conrelid = 'public.participant_bookers'::regclass) then
    alter table public.participant_bookers add constraint participant_bookers_relation_chk CHECK ((relation = ANY (ARRAY['nephew_niece'::text, 'friends_child'::text, 'other'::text, 'self'::text])));
  end if;
end $$;

-- 8. Policies production rewrote (same name, command and roles; production
--    USING / WITH CHECK expressions).
alter policy ai_assistant_addons_delete on public.ai_assistant_addons to public
  using (( SELECT is_platform_admin() AS is_platform_admin));
alter policy ai_assistant_addons_insert on public.ai_assistant_addons to public
  with check (( SELECT is_platform_admin() AS is_platform_admin));
alter policy ai_assistant_addons_select on public.ai_assistant_addons to public
  using ((( SELECT is_platform_admin() AS is_platform_admin) OR ((org_id = ( SELECT current_org_id() AS current_org_id)) AND ((scope = 'org'::text) OR ( SELECT is_admin() AS is_admin) OR ((scope = 'family'::text) AND COALESCE((family_id = ANY (( SELECT my_guarded_family_ids() AS my_guarded_family_ids)::uuid[])), false))))));
alter policy ai_assistant_addons_update on public.ai_assistant_addons to public
  using (( SELECT is_platform_admin() AS is_platform_admin))
  with check (( SELECT is_platform_admin() AS is_platform_admin));
alter policy ai_queries_insert on public.ai_queries to public
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (actor_id = ( SELECT auth.uid() AS uid))));
alter policy ai_queries_select on public.ai_queries to public
  using (((actor_id = ( SELECT auth.uid() AS uid)) OR ((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin))));
alter policy alumni_delete on public.alumni to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND alumni_staff_can()));
alter policy alumni_insert on public.alumni to public
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND alumni_staff_can()));
alter policy alumni_select on public.alumni to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND alumni_staff_can()));
alter policy alumni_update on public.alumni to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND alumni_staff_can()))
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND alumni_staff_can()));
alter policy alumni_contacts_delete on public.alumni_contacts to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND alumni_staff_can()));
alter policy alumni_contacts_insert on public.alumni_contacts to public
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND alumni_staff_can()));
alter policy alumni_contacts_select on public.alumni_contacts to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND alumni_staff_can()));
alter policy alumni_contacts_update on public.alumni_contacts to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND alumni_staff_can()))
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND alumni_staff_can()));
alter policy alumni_placements_delete on public.alumni_placements to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND alumni_staff_can()));
alter policy alumni_placements_insert on public.alumni_placements to public
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND alumni_staff_can()));
alter policy alumni_placements_select on public.alumni_placements to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND alumni_staff_can()));
alter policy alumni_placements_update on public.alumni_placements to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND alumni_staff_can()))
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND alumni_staff_can()));
alter policy app_settings_admin_write on public.app_settings to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)))
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy app_settings_select on public.app_settings to public
  using ((org_id = ( SELECT current_org_id() AS current_org_id)));
alter policy application_tournaments_select on public.application_tournaments to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (EXISTS ( SELECT 1
   FROM program_applications a
  WHERE (a.id = application_tournaments.application_id)))));
alter policy applied_discounts_select on public.applied_discounts to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (( SELECT is_finance() AS is_finance) OR ((family_id IS NOT NULL) AND COALESCE((family_id = ANY (( SELECT my_guarded_family_ids() AS my_guarded_family_ids)::uuid[])), false)))));
alter policy assessment_items_delete on public.assessment_items to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND development_can_edit_template(template_id)));
alter policy assessment_items_insert on public.assessment_items to public
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND development_can_edit_template(template_id)));
alter policy assessment_items_select on public.assessment_items to public
  using ((org_id = ( SELECT current_org_id() AS current_org_id)));
alter policy assessment_items_update on public.assessment_items to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND development_can_edit_template(template_id)))
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND development_can_edit_template(template_id)));
alter policy assessment_templates_delete on public.assessment_templates to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (( SELECT is_admin() AS is_admin) OR (( SELECT has_role('coach'::app_role) AS has_role) AND (created_by = ( SELECT auth.uid() AS uid))))));
alter policy assessment_templates_insert on public.assessment_templates to public
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT development_is_staff() AS development_is_staff)));
alter policy assessment_templates_select on public.assessment_templates to public
  using ((org_id = ( SELECT current_org_id() AS current_org_id)));
alter policy assessment_templates_update on public.assessment_templates to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (( SELECT is_admin() AS is_admin) OR (( SELECT has_role('coach'::app_role) AS has_role) AND (created_by = ( SELECT auth.uid() AS uid))))))
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (( SELECT is_admin() AS is_admin) OR (( SELECT has_role('coach'::app_role) AS has_role) AND (created_by = ( SELECT auth.uid() AS uid))))));
alter policy athlete_change_requests_select on public.athlete_change_requests to public
  using ((((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)) OR (requested_by = ( SELECT auth.uid() AS uid)) OR participant_can_manage(athlete_id)));
alter policy athlete_guardian_links_select on public.athlete_guardian_links to public
  using (((profile_id = ( SELECT auth.uid() AS uid)) OR COALESCE((athlete_id = ANY (( SELECT my_guarded_athlete_ids() AS my_guarded_athlete_ids)::uuid[])), false) OR ((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin))));
alter policy athlete_identifiers_delete on public.athlete_identifiers to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy athlete_identifiers_select on public.athlete_identifiers to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy athlete_identifiers_update on public.athlete_identifiers to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)))
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin) AND (ahv_cipher IS NULL)));
alter policy athlete_link_invitations_select on public.athlete_link_invitations to public
  using (((invited_by = ( SELECT auth.uid() AS uid)) OR COALESCE((athlete_id = ANY (( SELECT my_guarded_athlete_ids() AS my_guarded_athlete_ids)::uuid[])), false) OR ((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin))));
alter policy athlete_link_requests_select on public.athlete_link_requests to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy medical_admin_write on public.athlete_medical to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)))
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy medical_guardian_write on public.athlete_medical to public
  using ((COALESCE((athlete_id = ANY (( SELECT my_guarded_athlete_ids() AS my_guarded_athlete_ids)::uuid[])), false) AND guardian_can_see_medical(athlete_id)))
  with check ((COALESCE((athlete_id = ANY (( SELECT my_guarded_athlete_ids() AS my_guarded_athlete_ids)::uuid[])), false) AND guardian_can_see_medical(athlete_id)));
alter policy medical_select on public.athlete_medical to public
  using (((( SELECT is_admin() AS is_admin) AND (org_id = ( SELECT current_org_id() AS current_org_id))) OR guardian_can_see_medical(athlete_id)));
alter policy athlete_merges_select on public.athlete_merges to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy sponsorship_entries_select on public.athlete_sponsorship_entries to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_finance() AS is_finance)));
alter policy atp_delete on public.athlete_training_profiles to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy atp_insert on public.athlete_training_profiles to public
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (( SELECT is_admin() AS is_admin) OR COALESCE((athlete_id = ANY (( SELECT my_coached_athlete_ids() AS my_coached_athlete_ids)::uuid[])), false))));
alter policy atp_select on public.athlete_training_profiles to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (( SELECT is_admin() AS is_admin) OR COALESCE((athlete_id = ANY (( SELECT my_guarded_athlete_ids() AS my_guarded_athlete_ids)::uuid[])), false) OR COALESCE((athlete_id = ANY (( SELECT my_coached_athlete_ids() AS my_coached_athlete_ids)::uuid[])), false))));
alter policy atp_update on public.athlete_training_profiles to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (( SELECT is_admin() AS is_admin) OR COALESCE((athlete_id = ANY (( SELECT my_coached_athlete_ids() AS my_coached_athlete_ids)::uuid[])), false))))
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (( SELECT is_admin() AS is_admin) OR COALESCE((athlete_id = ANY (( SELECT my_coached_athlete_ids() AS my_coached_athlete_ids)::uuid[])), false))));
alter policy athletes_admin_write on public.athletes to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)))
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy athletes_guardian_write on public.athletes to public
  using (COALESCE((id = ANY (( SELECT my_guarded_athlete_ids() AS my_guarded_athlete_ids)::uuid[])), false))
  with check (COALESCE((family_id = ANY (( SELECT my_guarded_family_ids() AS my_guarded_family_ids)::uuid[])), false));
alter policy athletes_link_select on public.athletes to public
  using (COALESCE((id = ANY (( SELECT my_linked_athlete_ids('view'::text) AS my_linked_athlete_ids)::uuid[])), false));
alter policy athletes_select on public.athletes to public
  using ((((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)) OR COALESCE((id = ANY (( SELECT my_guarded_athlete_ids() AS my_guarded_athlete_ids)::uuid[])), false) OR COALESCE((id = ANY (( SELECT my_coached_athlete_ids() AS my_coached_athlete_ids)::uuid[])), false)));
alter policy attendance_correction_requests_select on public.attendance_correction_requests to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (( SELECT is_admin() AS is_admin) OR COALESCE((team_id = ANY (( SELECT my_coach_team_ids() AS my_coach_team_ids)::uuid[])), false) OR COALESCE((athlete_id = ANY (( SELECT my_guarded_athlete_ids() AS my_guarded_athlete_ids)::uuid[])), false))));
alter policy attendance_followups_select on public.attendance_followups to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (( SELECT is_admin() AS is_admin) OR coach_can_run_event(event_id))));
alter policy att_marks_select on public.attendance_marks to public
  using ((( SELECT is_admin() AS is_admin) OR coach_leads_attendance_session(attendance_session_id)));
alter policy att_marks_write on public.attendance_marks to public
  using ((( SELECT is_admin() AS is_admin) OR coach_leads_attendance_session(attendance_session_id)))
  with check ((( SELECT is_admin() AS is_admin) OR coach_leads_attendance_session(attendance_session_id)));
alter policy attendance_no_show_alerts_select on public.attendance_no_show_alerts to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (( SELECT is_admin() AS is_admin) OR (guardian_profile_id = ( SELECT auth.uid() AS uid)) OR ta_is_event_staff(event_id))));
alter policy att_sessions_select on public.attendance_sessions to public
  using ((( SELECT is_finance() AS is_finance) OR (coach_id = ( SELECT current_coach_id() AS current_coach_id)) OR COALESCE((program_id = ANY (( SELECT my_guardian_program_ids() AS my_guardian_program_ids)::uuid[])), false)));
alter policy att_sessions_write on public.attendance_sessions to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (( SELECT is_admin() AS is_admin) OR (coach_id = ( SELECT current_coach_id() AS current_coach_id)))))
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (( SELECT is_admin() AS is_admin) OR (coach_id = ( SELECT current_coach_id() AS current_coach_id)))));
alter policy audit_logs_select on public.audit_logs to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy autopay_charges_select on public.autopay_charges to public
  using ((is_finance_of(org_id) OR ((org_id = ( SELECT current_org_id() AS current_org_id)) AND COALESCE((family_id = ANY (( SELECT my_guarded_family_ids() AS my_guarded_family_ids)::uuid[])), false))));
alter policy autopay_mandates_select on public.autopay_mandates to public
  using ((is_finance_of(org_id) OR ((org_id = ( SELECT current_org_id() AS current_org_id)) AND COALESCE((family_id = ANY (( SELECT my_guarded_family_ids() AS my_guarded_family_ids)::uuid[])), false))));
alter policy billing_entities_delete on public.billing_entities to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin) AND (NOT (EXISTS ( SELECT 1
   FROM invoices i
  WHERE (i.billing_entity_id = billing_entities.id))))));
alter policy billing_entities_insert on public.billing_entities to public
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy billing_entities_select on public.billing_entities to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_finance() AS is_finance)));
alter policy billing_entities_update on public.billing_entities to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)))
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy billing_entity_routes_delete on public.billing_entity_routes to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy billing_entity_routes_insert on public.billing_entity_routes to public
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy billing_entity_routes_select on public.billing_entity_routes to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_finance() AS is_finance)));
alter policy billing_entity_routes_update on public.billing_entity_routes to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)))
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy billing_events_select on public.billing_events to public
  using (( SELECT is_platform_admin() AS is_platform_admin));
alter policy billing_payers_delete on public.billing_payers to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy billing_payers_insert on public.billing_payers to public
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_finance() AS is_finance)));
alter policy billing_payers_select on public.billing_payers to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (( SELECT is_finance() AS is_finance) OR ((profile_id IS NOT NULL) AND (profile_id = ( SELECT auth.uid() AS uid))))));
alter policy billing_payers_update on public.billing_payers to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_finance() AS is_finance)))
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_finance() AS is_finance)));
alter policy booking_notifications_select on public.booking_notifications to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_finance() AS is_finance)));
alter policy bop_select on public.booking_order_participants to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_finance() AS is_finance)));
alter policy booking_orders_select on public.booking_orders to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_finance() AS is_finance)));
alter policy cft_delete on public.calendar_feed_tokens to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (profile_id = ( SELECT auth.uid() AS uid))));
alter policy cft_insert on public.calendar_feed_tokens to public
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (profile_id = ( SELECT auth.uid() AS uid)) AND (revoked_at IS NULL)));
alter policy cft_select on public.calendar_feed_tokens to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (profile_id = ( SELECT auth.uid() AS uid))));
alter policy cft_update on public.calendar_feed_tokens to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (profile_id = ( SELECT auth.uid() AS uid))))
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (profile_id = ( SELECT auth.uid() AS uid))));
alter policy camp_age_groups_delete on public.camp_age_groups to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy camp_age_groups_insert on public.camp_age_groups to public
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy camp_age_groups_select on public.camp_age_groups to public
  using ((org_id = ( SELECT current_org_id() AS current_org_id)));
alter policy camp_age_groups_update on public.camp_age_groups to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)))
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy camp_editions_delete on public.camp_editions to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy camp_editions_insert on public.camp_editions to public
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy camp_editions_select on public.camp_editions to public
  using ((org_id = ( SELECT current_org_id() AS current_org_id)));
alter policy camp_editions_update on public.camp_editions to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)))
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy camp_price_options_delete on public.camp_price_options to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy camp_price_options_insert on public.camp_price_options to public
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy camp_price_options_select on public.camp_price_options to public
  using ((org_id = ( SELECT current_org_id() AS current_org_id)));
alter policy camp_price_options_update on public.camp_price_options to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)))
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy camp_time_slots_delete on public.camp_time_slots to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy camp_time_slots_insert on public.camp_time_slots to public
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy camp_time_slots_select on public.camp_time_slots to public
  using ((org_id = ( SELECT current_org_id() AS current_org_id)));
alter policy camp_time_slots_update on public.camp_time_slots to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)))
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy carpool_matches_select on public.carpool_matches to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND carpool_can_view(event_id)));
alter policy carpool_offers_delete on public.carpool_offers to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ((profile_id = ( SELECT auth.uid() AS uid)) OR ( SELECT is_admin() AS is_admin))));
alter policy carpool_offers_insert on public.carpool_offers to public
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (profile_id = ( SELECT auth.uid() AS uid)) AND COALESCE((family_id = ANY (( SELECT my_guarded_family_ids() AS my_guarded_family_ids)::uuid[])), false) AND carpool_guardian_on_roster(event_id)));
alter policy carpool_offers_select on public.carpool_offers to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND carpool_can_view(event_id)));
alter policy carpool_offers_update on public.carpool_offers to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ((profile_id = ( SELECT auth.uid() AS uid)) OR ( SELECT is_admin() AS is_admin))))
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ((profile_id = ( SELECT auth.uid() AS uid)) OR ( SELECT is_admin() AS is_admin))));
alter policy carpool_requests_delete on public.carpool_requests to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ((profile_id = ( SELECT auth.uid() AS uid)) OR ( SELECT is_admin() AS is_admin))));
alter policy carpool_requests_insert on public.carpool_requests to public
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (profile_id = ( SELECT auth.uid() AS uid)) AND COALESCE((family_id = ANY (( SELECT my_guarded_family_ids() AS my_guarded_family_ids)::uuid[])), false) AND carpool_guardian_on_roster(event_id)));
alter policy carpool_requests_select on public.carpool_requests to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND carpool_can_view(event_id)));
alter policy carpool_requests_update on public.carpool_requests to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ((profile_id = ( SELECT auth.uid() AS uid)) OR ( SELECT is_admin() AS is_admin))))
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ((profile_id = ( SELECT auth.uid() AS uid)) OR ( SELECT is_admin() AS is_admin))));
alter policy club_admin_settings_delete on public.club_admin_settings to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy club_admin_settings_insert on public.club_admin_settings to public
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy club_admin_settings_select on public.club_admin_settings to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_finance() AS is_finance)));
alter policy club_admin_settings_update on public.club_admin_settings to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)))
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy club_alert_dismissals_delete on public.club_alert_dismissals to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (profile_id = ( SELECT auth.uid() AS uid))));
alter policy club_alert_dismissals_insert on public.club_alert_dismissals to public
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (profile_id = ( SELECT auth.uid() AS uid)) AND (EXISTS ( SELECT 1
   FROM club_alerts a
  WHERE (a.id = club_alert_dismissals.alert_id)))));
alter policy club_alert_dismissals_select on public.club_alert_dismissals to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (profile_id = ( SELECT auth.uid() AS uid))));
alter policy club_alert_dismissals_update on public.club_alert_dismissals to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (profile_id = ( SELECT auth.uid() AS uid))))
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (profile_id = ( SELECT auth.uid() AS uid))));
alter policy club_alerts_delete on public.club_alerts to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (( SELECT is_admin() AS is_admin) OR (created_by = ( SELECT auth.uid() AS uid)))));
alter policy club_alerts_insert on public.club_alerts to public
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (created_by = ( SELECT auth.uid() AS uid)) AND (dispatched_at IS NULL) AND (( SELECT is_admin() AS is_admin) OR ((audience = ANY (ARRAY['team'::text, 'program'::text, 'camp_edition'::text])) AND msg_scope_staff(team_id, program_id, camp_edition_id)))));
alter policy club_alerts_select on public.club_alerts to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (( SELECT is_admin() AS is_admin) OR (created_by = ( SELECT auth.uid() AS uid)) OR ((cancelled_at IS NULL) AND (starts_at <= now()) AND club_alert_for_me(audience, team_id, program_id, camp_edition_id)))));
alter policy club_alerts_update on public.club_alerts to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (( SELECT is_admin() AS is_admin) OR (created_by = ( SELECT auth.uid() AS uid)))))
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (( SELECT is_admin() AS is_admin) OR ((created_by = ( SELECT auth.uid() AS uid)) AND (audience = ANY (ARRAY['team'::text, 'program'::text, 'camp_edition'::text])) AND msg_scope_staff(team_id, program_id, camp_edition_id)))));
alter policy club_approval_messages_delete on public.club_approval_messages to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy club_approval_messages_select on public.club_approval_messages to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND club_request_visible(approval_id)));
alter policy club_approval_requests_delete on public.club_approval_requests to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy club_approval_requests_select on public.club_approval_requests to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (club_request_can_review(org_id, subject_kind, assigned_coach_ids) OR COALESCE((family_id = ANY (( SELECT my_guarded_family_ids() AS my_guarded_family_ids)::uuid[])), false))));
alter policy club_events_delete on public.club_events to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy club_events_insert on public.club_events to public
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy club_events_select on public.club_events to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (( SELECT is_admin() AS is_admin) OR (audience = 'everyone'::text) OR ((audience = 'staff'::text) AND ( SELECT is_staff() AS is_staff)) OR ((audience = 'parents'::text) AND ( SELECT is_any_guardian() AS is_any_guardian)))));
alter policy club_events_update on public.club_events to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)))
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy club_training_breaks_delete on public.club_training_breaks to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy club_training_breaks_insert on public.club_training_breaks to public
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy club_training_breaks_select on public.club_training_breaks to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (( SELECT is_staff() AS is_staff) OR ( SELECT is_any_guardian() AS is_any_guardian) OR ( SELECT is_player() AS is_player))));
alter policy club_training_breaks_update on public.club_training_breaks to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)))
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy coach_overrides_delete on public.coach_assignment_overrides to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy coach_overrides_insert on public.coach_assignment_overrides to public
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy coach_overrides_select on public.coach_assignment_overrides to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy coach_avail_select on public.coach_availability to public
  using ((org_id = ( SELECT current_org_id() AS current_org_id)));
alter policy coach_avail_write on public.coach_availability to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (( SELECT is_admin() AS is_admin) OR (coach_id = ( SELECT current_coach_id() AS current_coach_id)))))
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (( SELECT is_admin() AS is_admin) OR (coach_id = ( SELECT current_coach_id() AS current_coach_id)))));
alter policy cat_delete on public.coach_availability_templates to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (( SELECT is_admin() AS is_admin) OR (coach_id = ( SELECT current_coach_id() AS current_coach_id)))));
alter policy cat_insert on public.coach_availability_templates to public
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (( SELECT is_admin() AS is_admin) OR (coach_id = ( SELECT current_coach_id() AS current_coach_id)))));
alter policy cat_select on public.coach_availability_templates to public
  using ((org_id = ( SELECT current_org_id() AS current_org_id)));
alter policy cat_update on public.coach_availability_templates to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (( SELECT is_admin() AS is_admin) OR (coach_id = ( SELECT current_coach_id() AS current_coach_id)))))
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (( SELECT is_admin() AS is_admin) OR (coach_id = ( SELECT current_coach_id() AS current_coach_id)))));
alter policy coach_pay_rates_delete on public.coach_pay_rates to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_finance() AS is_finance)));
alter policy coach_pay_rates_insert on public.coach_pay_rates to public
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_finance() AS is_finance)));
alter policy coach_pay_rates_select on public.coach_pay_rates to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (( SELECT is_finance() AS is_finance) OR (coach_id = ( SELECT current_coach_id() AS current_coach_id)))));
alter policy coach_pay_rates_update on public.coach_pay_rates to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_finance() AS is_finance)))
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_finance() AS is_finance)));
alter policy coach_payouts_insert on public.coach_payouts to public
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_finance() AS is_finance)));
alter policy coach_payouts_select on public.coach_payouts to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (( SELECT is_finance() AS is_finance) OR (coach_id = ( SELECT current_coach_id() AS current_coach_id)))));
alter policy coach_payouts_update on public.coach_payouts to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_finance() AS is_finance)))
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_finance() AS is_finance)));
alter policy coaches_admin_write on public.coaches to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)))
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy coaches_select on public.coaches to public
  using ((org_id = ( SELECT current_org_id() AS current_org_id)));
alter policy committee_decisions_delete on public.committee_decisions to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND can_access_committee(committee_id)));
alter policy committee_decisions_insert on public.committee_decisions to public
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND can_access_committee(committee_id)));
alter policy committee_decisions_select on public.committee_decisions to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND can_access_committee(committee_id)));
alter policy committee_decisions_update on public.committee_decisions to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND can_access_committee(committee_id)))
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND can_access_committee(committee_id)));
alter policy committee_documents_delete on public.committee_documents to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND can_access_committee(committee_id)));
alter policy committee_documents_insert on public.committee_documents to public
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND can_access_committee(committee_id)));
alter policy committee_documents_select on public.committee_documents to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND can_access_committee(committee_id)));
alter policy committee_documents_update on public.committee_documents to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND can_access_committee(committee_id)))
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND can_access_committee(committee_id)));
alter policy committee_meeting_attendees_delete on public.committee_meeting_attendees to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND can_access_meeting(meeting_id)));
alter policy committee_meeting_attendees_insert on public.committee_meeting_attendees to public
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND can_access_meeting(meeting_id)));
alter policy committee_meeting_attendees_select on public.committee_meeting_attendees to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND can_access_meeting(meeting_id)));
alter policy committee_meeting_attendees_update on public.committee_meeting_attendees to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND can_access_meeting(meeting_id)))
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND can_access_meeting(meeting_id)));
alter policy committee_meetings_delete on public.committee_meetings to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND can_access_committee(committee_id)));
alter policy committee_meetings_insert on public.committee_meetings to public
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND can_access_committee(committee_id)));
alter policy committee_meetings_select on public.committee_meetings to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND can_access_committee(committee_id)));
alter policy committee_meetings_update on public.committee_meetings to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND can_access_committee(committee_id)))
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND can_access_committee(committee_id)));
alter policy committee_members_delete on public.committee_members to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy committee_members_insert on public.committee_members to public
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy committee_members_select on public.committee_members to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND can_access_committee(committee_id)));
alter policy committee_members_update on public.committee_members to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)))
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy committee_votes_delete on public.committee_votes to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND can_access_meeting(meeting_id)));
alter policy committee_votes_insert on public.committee_votes to public
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND can_access_meeting(meeting_id)));
alter policy committee_votes_select on public.committee_votes to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND can_access_meeting(meeting_id)));
alter policy committee_votes_update on public.committee_votes to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND can_access_meeting(meeting_id)))
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND can_access_meeting(meeting_id)));
alter policy committees_delete on public.committees to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy committees_insert on public.committees to public
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy committees_select on public.committees to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (( SELECT is_admin() AS is_admin) OR is_committee_member(id))));
alter policy committees_update on public.committees to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)))
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy consent_acc_insert on public.consent_acceptances to public
  with check ((COALESCE((athlete_id = ANY (( SELECT my_guarded_athlete_ids() AS my_guarded_athlete_ids)::uuid[])), false) OR ( SELECT is_admin() AS is_admin)));
alter policy consent_acc_select on public.consent_acceptances to public
  using ((( SELECT is_admin() AS is_admin) OR COALESCE((athlete_id = ANY (( SELECT my_guarded_athlete_ids() AS my_guarded_athlete_ids)::uuid[])), false) OR COALESCE((athlete_id = ANY (( SELECT my_coached_athlete_ids() AS my_coached_athlete_ids)::uuid[])), false)));
alter policy consent_forms_admin_write on public.consent_forms to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)))
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy consent_forms_select on public.consent_forms to public
  using ((org_id = ( SELECT current_org_id() AS current_org_id)));
alter policy contact_lead_replies_delete on public.contact_lead_replies to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy contact_lead_replies_insert on public.contact_lead_replies to public
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin) AND (author_id = ( SELECT auth.uid() AS uid))));
alter policy contact_lead_replies_select on public.contact_lead_replies to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy contact_lead_replies_update on public.contact_lead_replies to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)))
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy contact_leads_delete on public.contact_leads to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy contact_leads_select on public.contact_leads to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy contact_leads_update on public.contact_leads to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)))
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy contract_templates_delete on public.contract_templates to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin) AND (NOT (EXISTS ( SELECT 1
   FROM contracts c
  WHERE (c.template_id = contract_templates.id))))));
alter policy contract_templates_insert on public.contract_templates to public
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy contract_templates_select on public.contract_templates to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy contract_templates_update on public.contract_templates to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)))
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy contracts_insert on public.contracts to public
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy contracts_select on public.contracts to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (( SELECT is_admin() AS is_admin) OR COALESCE((family_id = ANY (( SELECT my_guarded_family_ids() AS my_guarded_family_ids)::uuid[])), false))));
alter policy contracts_update on public.contracts to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)))
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy credit_packages_delete on public.credit_packages to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy credit_packages_insert on public.credit_packages to public
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy credit_packages_select on public.credit_packages to public
  using ((org_id = ( SELECT current_org_id() AS current_org_id)));
alter policy credit_packages_update on public.credit_packages to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)))
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy deletion_requests_insert on public.deletion_requests to public
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (( SELECT is_admin() AS is_admin) OR COALESCE((family_id = ANY (( SELECT my_guarded_family_ids() AS my_guarded_family_ids)::uuid[])), false))));
alter policy deletion_requests_select on public.deletion_requests to public
  using ((( SELECT is_admin() AS is_admin) OR COALESCE((family_id = ANY (( SELECT my_guarded_family_ids() AS my_guarded_family_ids)::uuid[])), false)));
alter policy deletion_requests_update on public.deletion_requests to public
  using (( SELECT is_admin() AS is_admin))
  with check (( SELECT is_admin() AS is_admin));
alter policy dev_settings_delete on public.development_settings to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy dev_settings_insert on public.development_settings to public
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy dev_settings_select on public.development_settings to public
  using ((org_id = ( SELECT current_org_id() AS current_org_id)));
alter policy dev_settings_update on public.development_settings to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)))
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy discounts_delete on public.discounts to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy discounts_family_support_delete on public.discounts to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_finance() AS is_finance) AND (rule = 'family_support'::text)));
alter policy discounts_family_support_insert on public.discounts to public
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_finance() AS is_finance) AND (rule = 'family_support'::text)));
alter policy discounts_family_support_update on public.discounts to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_finance() AS is_finance) AND (rule = 'family_support'::text)))
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_finance() AS is_finance) AND (rule = 'family_support'::text)));
alter policy discounts_insert on public.discounts to public
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy discounts_select on public.discounts to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_finance() AS is_finance)));
alter policy discounts_update on public.discounts to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)))
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy documents_select on public.documents to public
  using ((( SELECT is_admin() AS is_admin) OR ((athlete_id IS NOT NULL) AND COALESCE((athlete_id = ANY (( SELECT my_guarded_athlete_ids() AS my_guarded_athlete_ids)::uuid[])), false)) OR ((family_id IS NOT NULL) AND COALESCE((family_id = ANY (( SELECT my_guarded_family_ids() AS my_guarded_family_ids)::uuid[])), false)) OR ((program_id IS NOT NULL) AND (EXISTS ( SELECT 1
   FROM registrations r
  WHERE ((r.program_id = documents.program_id) AND COALESCE((r.athlete_id = ANY (( SELECT my_guarded_athlete_ids() AS my_guarded_athlete_ids)::uuid[])), false))))) OR ((athlete_id IS NULL) AND (family_id IS NULL) AND (program_id IS NULL) AND (org_id = ( SELECT current_org_id() AS current_org_id)))));
alter policy documents_write on public.documents to public
  using ((( SELECT is_admin() AS is_admin) OR ((athlete_id IS NOT NULL) AND COALESCE((athlete_id = ANY (( SELECT my_guarded_athlete_ids() AS my_guarded_athlete_ids)::uuid[])), false))))
  with check ((( SELECT is_admin() AS is_admin) OR ((athlete_id IS NOT NULL) AND COALESCE((athlete_id = ANY (( SELECT my_guarded_athlete_ids() AS my_guarded_athlete_ids)::uuid[])), false))));
alter policy donations_delete on public.donations to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy donations_insert on public.donations to public
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_finance() AS is_finance)));
alter policy donations_select on public.donations to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_finance() AS is_finance)));
alter policy donations_update on public.donations to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_finance() AS is_finance)))
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_finance() AS is_finance)));
alter policy dsar_requests_requester_select on public.dsar_requests to public
  using (((requester_profile_id = ( SELECT auth.uid() AS uid)) AND (org_id = ( SELECT current_org_id() AS current_org_id))));
alter policy email_logs_insert on public.email_logs to public
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_finance() AS is_finance)));
alter policy email_logs_select on public.email_logs to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_finance() AS is_finance)));
alter policy email_logs_update on public.email_logs to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_finance() AS is_finance)))
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_finance() AS is_finance)));
alter policy equipment_checkouts_delete on public.equipment_checkouts to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy equipment_checkouts_insert on public.equipment_checkouts to public
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy equipment_checkouts_select on public.equipment_checkouts to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (( SELECT is_finance() AS is_finance) OR coach_holds_checkout(coach_id, team_id))));
alter policy equipment_checkouts_update on public.equipment_checkouts to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)))
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy equipment_items_delete on public.equipment_items to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy equipment_items_insert on public.equipment_items to public
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy equipment_items_select on public.equipment_items to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (( SELECT is_finance() AS is_finance) OR ( SELECT has_role('coach'::app_role) AS has_role))));
alter policy equipment_items_update on public.equipment_items to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)))
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy equipment_maintenance_delete on public.equipment_maintenance to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy equipment_maintenance_insert on public.equipment_maintenance to public
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy equipment_maintenance_select on public.equipment_maintenance to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (( SELECT is_finance() AS is_finance) OR ( SELECT has_role('coach'::app_role) AS has_role))));
alter policy equipment_maintenance_update on public.equipment_maintenance to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)))
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy evaluation_scores_delete on public.evaluation_scores to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND development_can_write_evaluation(evaluation_id)));
alter policy evaluation_scores_insert on public.evaluation_scores to public
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND development_can_write_evaluation(evaluation_id)));
alter policy evaluation_scores_select on public.evaluation_scores to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND development_can_read_evaluation(evaluation_id)));
alter policy evaluation_scores_update on public.evaluation_scores to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND development_can_write_evaluation(evaluation_id)))
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND development_can_write_evaluation(evaluation_id)));
alter policy evaluations_delete on public.evaluations to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (( SELECT is_admin() AS is_admin) OR (COALESCE((athlete_id = ANY (( SELECT my_coached_athlete_ids() AS my_coached_athlete_ids)::uuid[])), false) AND ((coach_id = ( SELECT current_coach_id() AS current_coach_id)) OR (created_by = ( SELECT auth.uid() AS uid)))))));
alter policy evaluations_insert on public.evaluations to public
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (( SELECT is_admin() AS is_admin) OR COALESCE((athlete_id = ANY (( SELECT my_coached_athlete_ids() AS my_coached_athlete_ids)::uuid[])), false))));
alter policy evaluations_select on public.evaluations to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (( SELECT is_admin() AS is_admin) OR COALESCE((athlete_id = ANY (( SELECT my_coached_athlete_ids() AS my_coached_athlete_ids)::uuid[])), false) OR (shared_with_family AND COALESCE((athlete_id = ANY (( SELECT my_guarded_athlete_ids() AS my_guarded_athlete_ids)::uuid[])), false)))));
alter policy evaluations_update on public.evaluations to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (( SELECT is_admin() AS is_admin) OR (COALESCE((athlete_id = ANY (( SELECT my_coached_athlete_ids() AS my_coached_athlete_ids)::uuid[])), false) AND ((coach_id = ( SELECT current_coach_id() AS current_coach_id)) OR (created_by = ( SELECT auth.uid() AS uid)))))))
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (( SELECT is_admin() AS is_admin) OR COALESCE((athlete_id = ANY (( SELECT my_coached_athlete_ids() AS my_coached_athlete_ids)::uuid[])), false))));
alter policy event_athlete_stats_select on public.event_athlete_stats to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (( SELECT is_finance() AS is_finance) OR coach_coaches_team(event_team(event_id)) OR COALESCE((athlete_id = ANY (( SELECT my_guarded_athlete_ids() AS my_guarded_athlete_ids)::uuid[])), false))));
alter policy event_athlete_stats_write on public.event_athlete_stats to public
  using (can_manage_event(event_id))
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND can_manage_event(event_id)));
alter policy event_coach_assignments_select on public.event_coach_assignments to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (( SELECT is_admin() AS is_admin) OR (coach_id = ( SELECT current_coach_id() AS current_coach_id)) OR ta_is_event_staff(event_id))));
alter policy event_rsvps_guardian_insert on public.event_rsvps to public
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND COALESCE((athlete_id = ANY (( SELECT my_guarded_athlete_ids() AS my_guarded_athlete_ids)::uuid[])), false) AND COALESCE((event_id = ANY (( SELECT my_readable_event_ids() AS my_readable_event_ids)::uuid[])), false) AND (responded_by = ( SELECT auth.uid() AS uid))));
alter policy event_rsvps_guardian_update on public.event_rsvps to public
  using (COALESCE((athlete_id = ANY (( SELECT my_guarded_athlete_ids() AS my_guarded_athlete_ids)::uuid[])), false))
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND COALESCE((athlete_id = ANY (( SELECT my_guarded_athlete_ids() AS my_guarded_athlete_ids)::uuid[])), false) AND COALESCE((event_id = ANY (( SELECT my_readable_event_ids() AS my_readable_event_ids)::uuid[])), false) AND (responded_by = ( SELECT auth.uid() AS uid))));
alter policy event_rsvps_select on public.event_rsvps to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (( SELECT is_finance() AS is_finance) OR coach_coaches_team(event_team(event_id)) OR COALESCE((athlete_id = ANY (( SELECT my_guarded_athlete_ids() AS my_guarded_athlete_ids)::uuid[])), false))));
alter policy event_rsvps_staff_write on public.event_rsvps to public
  using (can_manage_event(event_id))
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND can_manage_event(event_id)));
alter policy events_player_select on public.events to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_player() AS is_player) AND player_sees_event(id)));
alter policy events_select on public.events to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (( SELECT is_finance() AS is_finance) OR (( SELECT has_role('coach'::app_role) AS has_role) AND ((team_id IS NULL) OR ( SELECT coach_sees_club_teams() AS coach_sees_club_teams) OR coach_coaches_team(team_id) OR coach_has_event_assignment(id))) OR ((team_id IS NOT NULL) AND COALESCE((team_id = ANY (( SELECT my_guardian_team_ids() AS my_guardian_team_ids)::uuid[])), false)) OR ((team_id IS NULL) AND (training_session_id IS NULL) AND ( SELECT is_any_guardian() AS is_any_guardian)) OR ((training_session_id IS NOT NULL) AND COALESCE((training_session_id = ANY (( SELECT my_viewer_session_ids() AS my_viewer_session_ids)::uuid[])), false)))));
alter policy events_write on public.events to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (( SELECT is_admin() AS is_admin) OR COALESCE((team_id = ANY (( SELECT my_coach_team_ids() AS my_coach_team_ids)::uuid[])), false))))
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (( SELECT is_admin() AS is_admin) OR COALESCE((team_id = ANY (( SELECT my_coach_team_ids() AS my_coach_team_ids)::uuid[])), false))));
alter policy exercises_delete on public.exercises to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (( SELECT is_admin() AS is_admin) OR (( SELECT has_role('coach'::app_role) AS has_role) AND (created_by = ( SELECT auth.uid() AS uid))))));
alter policy exercises_insert on public.exercises to public
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT development_is_staff() AS development_is_staff)));
alter policy exercises_select on public.exercises to public
  using ((org_id = ( SELECT current_org_id() AS current_org_id)));
alter policy exercises_update on public.exercises to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (( SELECT is_admin() AS is_admin) OR (( SELECT has_role('coach'::app_role) AS has_role) AND (created_by = ( SELECT auth.uid() AS uid))))))
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (( SELECT is_admin() AS is_admin) OR (( SELECT has_role('coach'::app_role) AS has_role) AND (created_by = ( SELECT auth.uid() AS uid))))));
alter policy expense_categories_delete on public.expense_categories to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_finance() AS is_finance)));
alter policy expense_categories_insert on public.expense_categories to public
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_finance() AS is_finance)));
alter policy expense_categories_select on public.expense_categories to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_finance() AS is_finance)));
alter policy expense_categories_update on public.expense_categories to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_finance() AS is_finance)))
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_finance() AS is_finance)));
alter policy expense_suppliers_delete on public.expense_suppliers to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_finance() AS is_finance)));
alter policy expense_suppliers_insert on public.expense_suppliers to public
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_finance() AS is_finance)));
alter policy expense_suppliers_select on public.expense_suppliers to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_finance() AS is_finance)));
alter policy expense_suppliers_update on public.expense_suppliers to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_finance() AS is_finance)))
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_finance() AS is_finance)));
alter policy expenses_insert on public.expenses to public
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_finance() AS is_finance) AND (deleted_at IS NULL)));
alter policy expenses_select on public.expenses to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_finance() AS is_finance)));
alter policy expenses_update on public.expenses to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_finance() AS is_finance) AND (deleted_at IS NULL)))
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_finance() AS is_finance)));
alter policy facility_allocations_delete on public.facility_allocations to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy facility_allocations_insert on public.facility_allocations to public
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy facility_allocations_select on public.facility_allocations to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (( SELECT is_finance() AS is_finance) OR ( SELECT has_role('coach'::app_role) AS has_role))));
alter policy facility_allocations_update on public.facility_allocations to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)))
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy facility_rentals_delete on public.facility_rentals to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy facility_rentals_insert on public.facility_rentals to public
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_finance() AS is_finance)));
alter policy facility_rentals_select on public.facility_rentals to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_finance() AS is_finance)));
alter policy facility_rentals_update on public.facility_rentals to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_finance() AS is_finance)))
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_finance() AS is_finance)));
alter policy families_admin_write on public.families to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_finance() AS is_finance)))
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_finance() AS is_finance)));
alter policy families_guardian_update on public.families to public
  using (COALESCE((id = ANY (( SELECT my_guarded_family_ids() AS my_guarded_family_ids)::uuid[])), false))
  with check (COALESCE((id = ANY (( SELECT my_guarded_family_ids() AS my_guarded_family_ids)::uuid[])), false));
alter policy families_select on public.families to public
  using ((( SELECT is_finance() AS is_finance) OR COALESCE((id = ANY (( SELECT my_guarded_family_ids() AS my_guarded_family_ids)::uuid[])), false)));
alter policy family_consent_events_insert on public.family_consent_events to public
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (profile_id = ( SELECT auth.uid() AS uid)) AND (COALESCE((family_id = ANY (( SELECT my_guarded_family_ids() AS my_guarded_family_ids)::uuid[])), false) OR ( SELECT is_admin() AS is_admin))));
alter policy family_consent_events_select on public.family_consent_events to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (( SELECT is_admin() AS is_admin) OR COALESCE((family_id = ANY (( SELECT my_guarded_family_ids() AS my_guarded_family_ids)::uuid[])), false))));
alter policy family_credit_select on public.family_credit_entries to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (( SELECT is_finance() AS is_finance) OR COALESCE((family_id = ANY (( SELECT my_guarded_family_ids() AS my_guarded_family_ids)::uuid[])), false))));
alter policy family_members_admin_write on public.family_members to public
  using ((( SELECT is_admin() AS is_admin) AND family_in_current_org(family_id)))
  with check ((( SELECT is_admin() AS is_admin) AND family_in_current_org(family_id) AND profile_in_current_org(profile_id)));
alter policy family_members_select on public.family_members to public
  using (((profile_id = ( SELECT auth.uid() AS uid)) OR COALESCE((family_id = ANY (( SELECT my_guarded_family_ids() AS my_guarded_family_ids)::uuid[])), false) OR (( SELECT is_admin() AS is_admin) AND family_in_current_org(family_id))));
alter policy feature_addon_prices_delete on public.feature_addon_prices to public
  using (( SELECT is_platform_admin() AS is_platform_admin));
alter policy feature_addon_prices_insert on public.feature_addon_prices to public
  with check (( SELECT is_platform_admin() AS is_platform_admin));
alter policy feature_addon_prices_select on public.feature_addon_prices to public
  using ((is_active OR ( SELECT is_platform_admin() AS is_platform_admin)));
alter policy feature_addon_prices_update on public.feature_addon_prices to public
  using (( SELECT is_platform_admin() AS is_platform_admin))
  with check (( SELECT is_platform_admin() AS is_platform_admin));
alter policy form_assignments_delete on public.form_assignments to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy form_assignments_insert on public.form_assignments to public
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy form_assignments_select on public.form_assignments to public
  using ((org_id = ( SELECT current_org_id() AS current_org_id)));
alter policy form_assignments_update on public.form_assignments to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)))
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy form_reminders_delete on public.form_reminders to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy form_reminders_insert on public.form_reminders to public
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy form_reminders_select on public.form_reminders to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy form_submissions_insert on public.form_submissions to public
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (submitted_by = ( SELECT auth.uid() AS uid)) AND (( SELECT is_admin() AS is_admin) OR COALESCE((athlete_id = ANY (( SELECT my_guarded_athlete_ids() AS my_guarded_athlete_ids)::uuid[])), false))));
alter policy form_submissions_select on public.form_submissions to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (( SELECT is_admin() AS is_admin) OR COALESCE((athlete_id = ANY (( SELECT my_guarded_athlete_ids() AS my_guarded_athlete_ids)::uuid[])), false))));
alter policy form_submissions_update on public.form_submissions to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)))
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy form_versions_insert on public.form_versions to public
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy form_versions_select on public.form_versions to public
  using ((org_id = ( SELECT current_org_id() AS current_org_id)));
alter policy forms_delete on public.forms to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin) AND (current_version_id IS NULL) AND (NOT (EXISTS ( SELECT 1
   FROM form_versions v
  WHERE (v.form_id = forms.id))))));
alter policy forms_insert on public.forms to public
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy forms_select on public.forms to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (( SELECT is_admin() AS is_admin) OR (status = 'published'::text))));
alter policy forms_update on public.forms to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)))
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy fundraising_campaigns_delete on public.fundraising_campaigns to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy fundraising_campaigns_insert on public.fundraising_campaigns to public
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_finance() AS is_finance)));
alter policy fundraising_campaigns_select on public.fundraising_campaigns to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_finance() AS is_finance)));
alter policy fundraising_campaigns_update on public.fundraising_campaigns to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_finance() AS is_finance)))
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_finance() AS is_finance)));
alter policy game_results_select on public.game_results to public
  using (COALESCE((event_id = ANY (( SELECT my_readable_event_ids() AS my_readable_event_ids)::uuid[])), false));
alter policy game_results_write on public.game_results to public
  using (can_manage_event(event_id))
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND can_manage_event(event_id)));
alter policy guardian_consent_requests_select on public.guardian_consent_requests to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy incident_reports_delete on public.incident_reports to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy incident_reports_insert on public.incident_reports to public
  with check ((can_write_incident(athlete_id, org_id) AND (reported_by = ( SELECT auth.uid() AS uid))));
alter policy incident_reports_update on public.incident_reports to public
  using ((can_write_incident(athlete_id, org_id) AND (( SELECT is_admin() AS is_admin) OR (status = 'open'::text))))
  with check (can_write_incident(athlete_id, org_id));
alter policy invitations_admin_all on public.invitations to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)))
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy invitations_invitee_select on public.invitations to public
  using ((email = ( SELECT current_user_email() AS current_user_email)));
alter policy invoice_adjustments_select on public.invoice_adjustments to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (( SELECT is_finance() AS is_finance) OR (EXISTS ( SELECT 1
   FROM invoices i
  WHERE ((i.id = invoice_adjustments.invoice_id) AND COALESCE((i.family_id = ANY (( SELECT my_guarded_family_ids() AS my_guarded_family_ids)::uuid[])), false)))))));
alter policy invoice_items_finance_write on public.invoice_items to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_finance() AS is_finance)))
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_finance() AS is_finance)));
alter policy invoice_items_select on public.invoice_items to public
  using (((EXISTS ( SELECT 1
   FROM invoices i
  WHERE ((i.id = invoice_items.invoice_id) AND (( SELECT is_finance() AS is_finance) OR COALESCE((i.family_id = ANY (( SELECT my_guarded_family_ids() AS my_guarded_family_ids)::uuid[])), false))))) OR is_invoice_payer(invoice_id)));
alter policy invoice_number_counters_select on public.invoice_number_counters to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_finance() AS is_finance)));
alter policy invoice_number_series_delete on public.invoice_number_series to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy invoice_number_series_insert on public.invoice_number_series to public
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy invoice_number_series_select on public.invoice_number_series to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_finance() AS is_finance)));
alter policy invoice_number_series_update on public.invoice_number_series to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)))
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy invoices_finance_write on public.invoices to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_finance() AS is_finance)))
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_finance() AS is_finance)));
alter policy invoices_select on public.invoices to public
  using ((( SELECT is_finance() AS is_finance) OR ((status <> 'draft'::invoice_status) AND COALESCE((family_id = ANY (( SELECT my_guarded_family_ids() AS my_guarded_family_ids)::uuid[])), false) AND ((payer_profile_id = ( SELECT auth.uid() AS uid)) OR ((payer_profile_id IS NULL) AND (COALESCE(payer_kind, 'family'::text) <> ALL (ARRAY['sponsor'::text, 'other'::text]))))) OR is_invoice_payer(id)));
alter policy kit_assignments_delete on public.kit_assignments to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy kit_assignments_insert on public.kit_assignments to public
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy kit_assignments_select on public.kit_assignments to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (( SELECT is_admin() AS is_admin) OR COALESCE((team_id = ANY (( SELECT my_coach_team_ids() AS my_coach_team_ids)::uuid[])), false) OR COALESCE((athlete_id = ANY (( SELECT my_guarded_athlete_ids() AS my_guarded_athlete_ids)::uuid[])), false))));
alter policy kit_assignments_update on public.kit_assignments to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)))
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy lesson_plans_delete on public.lesson_plans to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (( SELECT is_admin() AS is_admin) OR ((coach_id IS NOT NULL) AND (coach_id = ( SELECT current_coach_id() AS current_coach_id))))));
alter policy lesson_plans_insert on public.lesson_plans to public
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND can_plan_lesson(program_session_id, event_id) AND (author_id = ( SELECT auth.uid() AS uid)) AND (( SELECT is_admin() AS is_admin) OR (coach_id = ( SELECT current_coach_id() AS current_coach_id)))));
alter policy lesson_plans_update on public.lesson_plans to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (( SELECT is_admin() AS is_admin) OR ((coach_id IS NOT NULL) AND (coach_id = ( SELECT current_coach_id() AS current_coach_id))))))
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND can_plan_lesson(program_session_id, event_id) AND (( SELECT is_admin() AS is_admin) OR (coach_id = ( SELECT current_coach_id() AS current_coach_id)))));
alter policy media_assets_delete on public.media_assets to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy media_assets_insert on public.media_assets to public
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy media_assets_select on public.media_assets to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (( SELECT is_finance() AS is_finance) OR ( SELECT has_role('coach'::app_role) AS has_role))));
alter policy media_assets_update on public.media_assets to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)))
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy member_card_brands_delete on public.member_card_brands to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy member_card_brands_insert on public.member_card_brands to public
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy member_card_brands_select on public.member_card_brands to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_finance() AS is_finance)));
alter policy member_card_brands_update on public.member_card_brands to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)))
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy member_cards_select on public.member_cards to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (( SELECT is_admin() AS is_admin) OR COALESCE((athlete_id = ANY (( SELECT my_guarded_athlete_ids() AS my_guarded_athlete_ids)::uuid[])), false))));
alter policy membership_payers_select on public.membership_payers to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (( SELECT is_finance() AS is_finance) OR (payer_profile_id = ( SELECT auth.uid() AS uid)) OR ((payer_kind = 'family'::text) AND (family_id IS NOT NULL) AND COALESCE((family_id = ANY (( SELECT my_guarded_family_ids() AS my_guarded_family_ids)::uuid[])), false)))));
alter policy membership_types_delete on public.membership_types to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy membership_types_insert on public.membership_types to public
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy membership_types_select on public.membership_types to public
  using ((org_id = ( SELECT current_org_id() AS current_org_id)));
alter policy membership_types_update on public.membership_types to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)))
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy memberships_delete on public.memberships to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy memberships_insert on public.memberships to public
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy memberships_select on public.memberships to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (( SELECT is_finance() AS is_finance) OR COALESCE((family_id = ANY (( SELECT my_guarded_family_ids() AS my_guarded_family_ids)::uuid[])), false))));
alter policy memberships_update on public.memberships to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)))
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy messaging_settings_delete on public.messaging_settings to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy messaging_settings_insert on public.messaging_settings to public
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy messaging_settings_select on public.messaging_settings to public
  using ((org_id = ( SELECT current_org_id() AS current_org_id)));
alter policy messaging_settings_update on public.messaging_settings to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)))
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy msg_attachments_delete on public.msg_attachments to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy msg_attachments_insert on public.msg_attachments to public
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (uploaded_by = ( SELECT auth.uid() AS uid)) AND msg_can_post(conversation_id) AND (EXISTS ( SELECT 1
   FROM msg_messages m
  WHERE ((m.id = msg_attachments.message_id) AND (m.conversation_id = msg_attachments.conversation_id) AND (m.sender_id = ( SELECT auth.uid() AS uid)))))));
alter policy msg_attachments_select on public.msg_attachments to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND msg_can_read(conversation_id) AND (( SELECT is_admin() AS is_admin) OR (EXISTS ( SELECT 1
   FROM msg_messages m
  WHERE ((m.id = msg_attachments.message_id) AND (m.hidden_at IS NULL)))))));
alter policy msg_conversations_select on public.msg_conversations to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND msg_can_read(id)));
alter policy msg_messages_insert on public.msg_messages to public
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (sender_id = ( SELECT auth.uid() AS uid)) AND (hidden_at IS NULL) AND (hidden_by IS NULL) AND msg_can_post(conversation_id)));
alter policy msg_messages_select on public.msg_messages to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND msg_can_read(conversation_id) AND ((hidden_at IS NULL) OR ( SELECT is_admin() AS is_admin) OR (sender_id = ( SELECT auth.uid() AS uid)))));
alter policy msg_messages_update on public.msg_messages to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)))
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy msg_participants_delete on public.msg_participants to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy msg_participants_select on public.msg_participants to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND msg_can_read(conversation_id)));
alter policy msg_participants_update on public.msg_participants to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (profile_id = ( SELECT auth.uid() AS uid))))
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (profile_id = ( SELECT auth.uid() AS uid))));
alter policy msg_read_state_delete on public.msg_read_state to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (profile_id = ( SELECT auth.uid() AS uid))));
alter policy msg_read_state_insert on public.msg_read_state to public
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (profile_id = ( SELECT auth.uid() AS uid)) AND msg_can_read(conversation_id)));
alter policy msg_read_state_select on public.msg_read_state to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (profile_id = ( SELECT auth.uid() AS uid))));
alter policy msg_read_state_update on public.msg_read_state to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (profile_id = ( SELECT auth.uid() AS uid))))
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (profile_id = ( SELECT auth.uid() AS uid))));
alter policy msg_reports_delete on public.msg_reports to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy msg_reports_insert on public.msg_reports to public
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (reporter_id = ( SELECT auth.uid() AS uid)) AND (status = 'open'::text) AND msg_can_read(conversation_id) AND (EXISTS ( SELECT 1
   FROM msg_messages m
  WHERE ((m.id = msg_reports.message_id) AND (m.conversation_id = msg_reports.conversation_id))))));
alter policy msg_reports_select on public.msg_reports to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ((reporter_id = ( SELECT auth.uid() AS uid)) OR ( SELECT is_admin() AS is_admin))));
alter policy msg_reports_update on public.msg_reports to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)))
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy notification_preferences_delete on public.notification_preferences to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (profile_id = ( SELECT auth.uid() AS uid))));
alter policy notification_preferences_insert on public.notification_preferences to public
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (profile_id = ( SELECT auth.uid() AS uid))));
alter policy notification_preferences_select on public.notification_preferences to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (profile_id = ( SELECT auth.uid() AS uid))));
alter policy notification_preferences_update on public.notification_preferences to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (profile_id = ( SELECT auth.uid() AS uid))))
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (profile_id = ( SELECT auth.uid() AS uid))));
alter policy notifications_admin_write on public.notifications to public
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_finance() AS is_finance)));
alter policy notifications_mark_read on public.notifications to public
  using ((recipient_id = ( SELECT auth.uid() AS uid)))
  with check ((recipient_id = ( SELECT auth.uid() AS uid)));
alter policy notifications_select on public.notifications to public
  using (((recipient_id = ( SELECT auth.uid() AS uid)) OR ((recipient_id IS NULL) AND (org_id = ( SELECT current_org_id() AS current_org_id))) OR ( SELECT is_admin() AS is_admin)));
alter policy npa_delete on public.nutrition_plan_assignments to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (( SELECT is_admin() AS is_admin) OR COALESCE((athlete_id = ANY (( SELECT my_coached_athlete_ids() AS my_coached_athlete_ids)::uuid[])), false))));
alter policy npa_insert on public.nutrition_plan_assignments to public
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (( SELECT is_admin() AS is_admin) OR COALESCE((athlete_id = ANY (( SELECT my_coached_athlete_ids() AS my_coached_athlete_ids)::uuid[])), false))));
alter policy npa_select on public.nutrition_plan_assignments to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (( SELECT is_admin() AS is_admin) OR COALESCE((athlete_id = ANY (( SELECT my_coached_athlete_ids() AS my_coached_athlete_ids)::uuid[])), false) OR COALESCE((athlete_id = ANY (( SELECT my_guarded_athlete_ids() AS my_guarded_athlete_ids)::uuid[])), false))));
alter policy npa_update on public.nutrition_plan_assignments to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (( SELECT is_admin() AS is_admin) OR COALESCE((athlete_id = ANY (( SELECT my_coached_athlete_ids() AS my_coached_athlete_ids)::uuid[])), false))))
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (( SELECT is_admin() AS is_admin) OR COALESCE((athlete_id = ANY (( SELECT my_coached_athlete_ids() AS my_coached_athlete_ids)::uuid[])), false))));
alter policy nutrition_plan_meals_delete on public.nutrition_plan_meals to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND development_can_edit_nutrition(plan_id)));
alter policy nutrition_plan_meals_insert on public.nutrition_plan_meals to public
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND development_can_edit_nutrition(plan_id)));
alter policy nutrition_plan_meals_select on public.nutrition_plan_meals to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND development_can_read_nutrition(plan_id)));
alter policy nutrition_plan_meals_update on public.nutrition_plan_meals to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND development_can_edit_nutrition(plan_id)))
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND development_can_edit_nutrition(plan_id)));
alter policy nutrition_plans_delete on public.nutrition_plans to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND development_can_edit_nutrition(id)));
alter policy nutrition_plans_insert on public.nutrition_plans to public
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (( SELECT is_admin() AS is_admin) OR (( SELECT has_role('coach'::app_role) AS has_role) AND ((athlete_id IS NULL) OR COALESCE((athlete_id = ANY (( SELECT my_coached_athlete_ids() AS my_coached_athlete_ids)::uuid[])), false))))));
alter policy nutrition_plans_select on public.nutrition_plans to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND development_nutrition_visible(id, athlete_id)));
alter policy nutrition_plans_update on public.nutrition_plans to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND development_can_edit_nutrition(id)))
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (( SELECT is_admin() AS is_admin) OR (( SELECT has_role('coach'::app_role) AS has_role) AND ((athlete_id IS NULL) OR COALESCE((athlete_id = ANY (( SELECT my_coached_athlete_ids() AS my_coached_athlete_ids)::uuid[])), false))))));
alter policy offline_payment_requests_select on public.offline_payment_requests to authenticated
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (( SELECT is_finance() AS is_finance) OR ( SELECT is_admin() AS is_admin))));
alter policy ops_customers_delete on public.ops_customers to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy ops_customers_insert on public.ops_customers to public
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_finance() AS is_finance)));
alter policy ops_customers_select on public.ops_customers to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_finance() AS is_finance)));
alter policy ops_customers_update on public.ops_customers to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_finance() AS is_finance)))
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_finance() AS is_finance)));
alter policy ops_invoice_lines_select on public.ops_invoice_lines to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_finance() AS is_finance)));
alter policy ops_invoices_insert on public.ops_invoices to public
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_finance() AS is_finance)));
alter policy ops_invoices_select on public.ops_invoices to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_finance() AS is_finance)));
alter policy ops_invoices_update on public.ops_invoices to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_finance() AS is_finance)))
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_finance() AS is_finance)));
alter policy org_feature_grants_delete on public.org_feature_grants to public
  using (( SELECT is_platform_admin() AS is_platform_admin));
alter policy org_feature_grants_insert on public.org_feature_grants to public
  with check (( SELECT is_platform_admin() AS is_platform_admin));
alter policy org_feature_grants_select on public.org_feature_grants to public
  using ((( SELECT is_platform_admin() AS is_platform_admin) OR ((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_finance() AS is_finance))));
alter policy org_feature_grants_update on public.org_feature_grants to public
  using (( SELECT is_platform_admin() AS is_platform_admin))
  with check (( SELECT is_platform_admin() AS is_platform_admin));
alter policy org_memberships_delete on public.org_memberships to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin) AND (profile_id <> ( SELECT auth.uid() AS uid))));
alter policy org_memberships_select on public.org_memberships to public
  using (((profile_id = ( SELECT auth.uid() AS uid)) OR ((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin))));
alter policy org_memberships_update on public.org_memberships to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin) AND (profile_id <> ( SELECT auth.uid() AS uid))))
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin) AND (profile_id <> ( SELECT auth.uid() AS uid))));
alter policy org_platform_select on public.organizations to public
  using (( SELECT is_platform_admin() AS is_platform_admin));
alter policy org_select on public.organizations to public
  using ((id = ( SELECT current_org_id() AS current_org_id)));
alter policy org_update on public.organizations to public
  using (((id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy participant_bookers_delete on public.participant_bookers to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy participant_bookers_select on public.participant_bookers to public
  using (((profile_id = ( SELECT auth.uid() AS uid)) OR ((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin))));
alter policy payment_plan_installments_select on public.payment_plan_installments to public
  using ((EXISTS ( SELECT 1
   FROM payment_plans p
  WHERE ((p.id = payment_plan_installments.plan_id) AND (((p.org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_finance() AS is_finance)) OR COALESCE((p.family_id = ANY (( SELECT my_guarded_family_ids() AS my_guarded_family_ids)::uuid[])), false))))));
alter policy payment_plan_settings_select on public.payment_plan_settings to public
  using ((org_id = ( SELECT current_org_id() AS current_org_id)));
alter policy payment_plans_select on public.payment_plans to public
  using ((((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_finance() AS is_finance)) OR (COALESCE((family_id = ANY (( SELECT my_guarded_family_ids() AS my_guarded_family_ids)::uuid[])), false) AND ((invoice_id IS NULL) OR (EXISTS ( SELECT 1
   FROM invoices i
  WHERE (i.id = payment_plans.invoice_id)))))));
alter policy payment_receipts_select on public.payment_receipts to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_finance() AS is_finance)));
alter policy payments_finance_write on public.payments to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_finance() AS is_finance)))
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_finance() AS is_finance)));
alter policy payments_select on public.payments to public
  using ((( SELECT is_finance() AS is_finance) OR (EXISTS ( SELECT 1
   FROM invoices i
  WHERE ((i.id = payments.invoice_id) AND COALESCE((i.family_id = ANY (( SELECT my_guarded_family_ids() AS my_guarded_family_ids)::uuid[])), false)))) OR ((invoice_id IS NOT NULL) AND is_invoice_payer(invoice_id))));
alter policy person_deletions_select on public.person_deletions to authenticated
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy placement_status_history_select on public.placement_status_history to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (EXISTS ( SELECT 1
   FROM placement_targets p
  WHERE ((p.id = placement_status_history.placement_id) AND journey_can_read(p.athlete_id))))));
alter policy placement_targets_delete on public.placement_targets to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND journey_can_write(athlete_id)));
alter policy placement_targets_insert on public.placement_targets to public
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND journey_can_write(athlete_id)));
alter policy placement_targets_select on public.placement_targets to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND journey_can_read(athlete_id)));
alter policy placement_targets_update on public.placement_targets to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND journey_can_write(athlete_id)))
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND journey_can_write(athlete_id)));
alter policy plan_prices_platform_write on public.plan_prices to public
  using (( SELECT is_platform_admin() AS is_platform_admin))
  with check (( SELECT is_platform_admin() AS is_platform_admin));
alter policy plan_prices_public_select on public.plan_prices to public
  using ((( SELECT is_platform_admin() AS is_platform_admin) OR (EXISTS ( SELECT 1
   FROM plans p
  WHERE ((p.code = plan_prices.plan_code) AND p.is_public AND p.is_active)))));
alter policy plans_platform_write on public.plans to public
  using (( SELECT is_platform_admin() AS is_platform_admin))
  with check (( SELECT is_platform_admin() AS is_platform_admin));
alter policy plans_public_select on public.plans to public
  using (((is_public AND is_active) OR ( SELECT is_platform_admin() AS is_platform_admin)));
alter policy platform_admins_select on public.platform_admins to public
  using (( SELECT is_platform_admin() AS is_platform_admin));
alter policy platform_audit_select on public.platform_audit_log to public
  using (( SELECT is_platform_admin() AS is_platform_admin));
alter policy platform_features_delete on public.platform_features to public
  using (( SELECT is_platform_admin() AS is_platform_admin));
alter policy platform_features_insert on public.platform_features to public
  with check (( SELECT is_platform_admin() AS is_platform_admin));
alter policy platform_features_select on public.platform_features to public
  using ((is_active OR ( SELECT is_platform_admin() AS is_platform_admin)));
alter policy platform_features_update on public.platform_features to public
  using (( SELECT is_platform_admin() AS is_platform_admin))
  with check (( SELECT is_platform_admin() AS is_platform_admin));
alter policy player_season_reviews_delete on public.player_season_reviews to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND journey_can_write(athlete_id)));
alter policy player_season_reviews_insert on public.player_season_reviews to public
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND journey_can_write(athlete_id)));
alter policy player_season_reviews_select on public.player_season_reviews to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (journey_can_write(athlete_id) OR (shared_with_family AND COALESCE((athlete_id = ANY (( SELECT my_guarded_athlete_ids() AS my_guarded_athlete_ids)::uuid[])), false)))));
alter policy player_season_reviews_update on public.player_season_reviews to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND journey_can_write(athlete_id)))
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND journey_can_write(athlete_id)));
alter policy profiles_admin_write on public.profiles to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy profiles_select on public.profiles to public
  using (((id = ( SELECT auth.uid() AS uid)) OR ((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin))));
alter policy profiles_update_self on public.profiles to public
  using ((id = ( SELECT auth.uid() AS uid)))
  with check ((id = ( SELECT auth.uid() AS uid)));
alter policy program_applications_select on public.program_applications to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (( SELECT is_finance() AS is_finance) OR COALESCE((family_id = ANY (( SELECT my_guarded_family_ids() AS my_guarded_family_ids)::uuid[])), false) OR selection_coach_reviews(program_id, division_id))));
alter policy program_coaches_delete on public.program_coaches to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy program_coaches_insert on public.program_coaches to public
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy program_coaches_select on public.program_coaches to public
  using ((org_id = ( SELECT current_org_id() AS current_org_id)));
alter policy program_coaches_update on public.program_coaches to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)))
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy program_divisions_delete on public.program_divisions to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy program_divisions_insert on public.program_divisions to public
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy program_divisions_select on public.program_divisions to public
  using ((org_id = ( SELECT current_org_id() AS current_org_id)));
alter policy program_divisions_update on public.program_divisions to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)))
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy program_packages_delete on public.program_packages to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy program_packages_insert on public.program_packages to public
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy program_packages_select on public.program_packages to public
  using ((org_id = ( SELECT current_org_id() AS current_org_id)));
alter policy program_packages_update on public.program_packages to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)))
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy program_sessions_select on public.program_sessions to public
  using ((( SELECT is_finance() AS is_finance) OR (coach_id = ( SELECT current_coach_id() AS current_coach_id)) OR COALESCE((program_id = ANY (( SELECT my_guardian_program_ids() AS my_guardian_program_ids)::uuid[])), false)));
alter policy program_sessions_write on public.program_sessions to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (( SELECT is_admin() AS is_admin) OR (coach_id = ( SELECT current_coach_id() AS current_coach_id)))))
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (( SELECT is_admin() AS is_admin) OR (coach_id = ( SELECT current_coach_id() AS current_coach_id)))));
alter policy program_slug_redirects_delete on public.program_slug_redirects to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy program_slug_redirects_insert on public.program_slug_redirects to public
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy program_slug_redirects_select on public.program_slug_redirects to public
  using ((org_id = ( SELECT current_org_id() AS current_org_id)));
alter policy program_slug_redirects_update on public.program_slug_redirects to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)))
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy program_tournaments_delete on public.program_tournaments to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy program_tournaments_insert on public.program_tournaments to public
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy program_tournaments_select on public.program_tournaments to public
  using ((org_id = ( SELECT current_org_id() AS current_org_id)));
alter policy program_tournaments_update on public.program_tournaments to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)))
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy programs_admin_write on public.programs to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)))
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy programs_select on public.programs to public
  using (((is_public AND (status = 'published'::text)) OR (org_id = ( SELECT current_org_id() AS current_org_id))));
alter policy push_subscriptions_delete on public.push_subscriptions to public
  using (((profile_id = ( SELECT auth.uid() AS uid)) AND (org_id = ( SELECT current_org_id() AS current_org_id))));
alter policy push_subscriptions_insert on public.push_subscriptions to public
  with check (((profile_id = ( SELECT auth.uid() AS uid)) AND (org_id = ( SELECT current_org_id() AS current_org_id))));
alter policy push_subscriptions_select on public.push_subscriptions to public
  using (((profile_id = ( SELECT auth.uid() AS uid)) AND (org_id = ( SELECT current_org_id() AS current_org_id))));
alter policy push_subscriptions_update on public.push_subscriptions to public
  using (((profile_id = ( SELECT auth.uid() AS uid)) AND (org_id = ( SELECT current_org_id() AS current_org_id))))
  with check (((profile_id = ( SELECT auth.uid() AS uid)) AND (org_id = ( SELECT current_org_id() AS current_org_id))));
alter policy recurring_plan_pauses_select on public.recurring_plan_pauses to public
  using ((is_finance_of(org_id) OR (EXISTS ( SELECT 1
   FROM payment_plans p
  WHERE ((p.id = recurring_plan_pauses.plan_id) AND COALESCE((p.family_id = ANY (( SELECT my_guarded_family_ids() AS my_guarded_family_ids)::uuid[])), false))))));
alter policy refund_policies_select on public.refund_policies to public
  using ((org_id = ( SELECT current_org_id() AS current_org_id)));
alter policy refund_requests_select on public.refund_requests to public
  using ((is_finance_of(org_id) OR ((org_id = ( SELECT current_org_id() AS current_org_id)) AND COALESCE((family_id = ANY (( SELECT my_guarded_family_ids() AS my_guarded_family_ids)::uuid[])), false))));
alter policy registration_answers_delete on public.registration_answers to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy registration_answers_insert on public.registration_answers to public
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy registration_answers_select on public.registration_answers to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (( SELECT is_admin() AS is_admin) OR COALESCE((athlete_id = ANY (( SELECT my_guarded_athlete_ids() AS my_guarded_athlete_ids)::uuid[])), false))));
alter policy registration_answers_update on public.registration_answers to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)))
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy registration_form_configs_delete on public.registration_form_configs to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy registration_form_configs_insert on public.registration_form_configs to public
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy registration_form_configs_select on public.registration_form_configs to public
  using ((org_id = ( SELECT current_org_id() AS current_org_id)));
alter policy registration_form_configs_update on public.registration_form_configs to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)))
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy registrations_guardian_cancel on public.registrations to public
  using (COALESCE((athlete_id = ANY (( SELECT my_guarded_athlete_ids() AS my_guarded_athlete_ids)::uuid[])), false))
  with check (COALESCE((athlete_id = ANY (( SELECT my_guarded_athlete_ids() AS my_guarded_athlete_ids)::uuid[])), false));
alter policy registrations_guardian_insert on public.registrations to public
  with check ((COALESCE((athlete_id = ANY (( SELECT my_guarded_athlete_ids() AS my_guarded_athlete_ids)::uuid[])), false) OR ( SELECT is_finance() AS is_finance)));
alter policy registrations_select on public.registrations to public
  using ((( SELECT is_finance() AS is_finance) OR COALESCE((athlete_id = ANY (( SELECT my_guarded_athlete_ids() AS my_guarded_athlete_ids)::uuid[])), false) OR COALESCE((program_id = ANY (( SELECT my_coach_program_ids() AS my_coach_program_ids)::uuid[])), false)));
alter policy registrations_staff_write on public.registrations to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_finance() AS is_finance)))
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_finance() AS is_finance)));
alter policy scout_profiles_select on public.scout_profiles to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND journey_can_read(athlete_id)));
alter policy seasons_admin_write on public.seasons to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)))
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy seasons_select on public.seasons to public
  using ((org_id = ( SELECT current_org_id() AS current_org_id)));
alter policy shop_order_items_select on public.shop_order_items to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (EXISTS ( SELECT 1
   FROM shop_orders o
  WHERE ((o.id = shop_order_items.order_id) AND (( SELECT is_finance() AS is_finance) OR (o.profile_id = ( SELECT auth.uid() AS uid)) OR ((o.family_id IS NOT NULL) AND COALESCE((o.family_id = ANY (( SELECT my_guarded_family_ids() AS my_guarded_family_ids)::uuid[])), false))))))));
alter policy shop_orders_select on public.shop_orders to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (( SELECT is_finance() AS is_finance) OR (profile_id = ( SELECT auth.uid() AS uid)) OR ((family_id IS NOT NULL) AND COALESCE((family_id = ANY (( SELECT my_guarded_family_ids() AS my_guarded_family_ids)::uuid[])), false)))));
alter policy shop_variants_delete on public.shop_product_variants to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy shop_variants_insert on public.shop_product_variants to public
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy shop_variants_select on public.shop_product_variants to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (( SELECT is_finance() AS is_finance) OR (is_active AND (EXISTS ( SELECT 1
   FROM shop_products p
  WHERE ((p.id = shop_product_variants.product_id) AND p.is_active)))))));
alter policy shop_variants_update on public.shop_product_variants to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)))
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy shop_products_delete on public.shop_products to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy shop_products_insert on public.shop_products to public
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy shop_products_select on public.shop_products to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (( SELECT is_finance() AS is_finance) OR is_active)));
alter policy shop_products_update on public.shop_products to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)))
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy shop_movements_select on public.shop_stock_movements to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_finance() AS is_finance)));
alter policy site_form_submissions_delete on public.site_form_submissions to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy site_form_submissions_select on public.site_form_submissions to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy site_form_submissions_update on public.site_form_submissions to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)))
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy site_import_map_delete on public.site_import_map to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy site_import_map_insert on public.site_import_map to public
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy site_import_map_select on public.site_import_map to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy site_import_map_update on public.site_import_map to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)))
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy site_page_versions_delete on public.site_page_versions to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy site_page_versions_insert on public.site_page_versions to public
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy site_page_versions_select on public.site_page_versions to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy site_pages_delete on public.site_pages to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy site_pages_insert on public.site_pages to public
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy site_pages_select on public.site_pages to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy site_pages_update on public.site_pages to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)))
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy site_posts_delete on public.site_posts to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy site_posts_insert on public.site_posts to public
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy site_posts_select on public.site_posts to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy site_posts_update on public.site_posts to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)))
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy site_redirects_delete on public.site_redirects to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy site_redirects_insert on public.site_redirects to public
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy site_redirects_select on public.site_redirects to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy site_redirects_update on public.site_redirects to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)))
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy site_settings_delete on public.site_settings to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy site_settings_insert on public.site_settings to public
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy site_settings_select on public.site_settings to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy site_settings_update on public.site_settings to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)))
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy sponsor_deliverables_delete on public.sponsor_deliverables to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy sponsor_deliverables_insert on public.sponsor_deliverables to public
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_finance() AS is_finance)));
alter policy sponsor_deliverables_select on public.sponsor_deliverables to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_finance() AS is_finance)));
alter policy sponsor_deliverables_update on public.sponsor_deliverables to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_finance() AS is_finance)))
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_finance() AS is_finance)));
alter policy sponsors_delete on public.sponsors to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy sponsors_insert on public.sponsors to public
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_finance() AS is_finance)));
alter policy sponsors_select on public.sponsors to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_finance() AS is_finance)));
alter policy sponsors_update on public.sponsors to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_finance() AS is_finance)))
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_finance() AS is_finance)));
alter policy sports_delete on public.sports to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy sports_insert on public.sports to public
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy sports_select on public.sports to public
  using ((org_id = ( SELECT current_org_id() AS current_org_id)));
alter policy sports_update on public.sports to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)))
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy staff_cert_reminders_delete on public.staff_certificate_reminders to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy staff_cert_reminders_select on public.staff_certificate_reminders to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy staff_certificates_delete on public.staff_certificates to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy staff_certificates_insert on public.staff_certificates to public
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (( SELECT is_admin() AS is_admin) OR (coach_id = ( SELECT current_coach_id() AS current_coach_id)))));
alter policy staff_certificates_select on public.staff_certificates to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (( SELECT is_admin() AS is_admin) OR (coach_id = ( SELECT current_coach_id() AS current_coach_id)))));
alter policy staff_certificates_update on public.staff_certificates to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (( SELECT is_admin() AS is_admin) OR (coach_id = ( SELECT current_coach_id() AS current_coach_id)))))
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (( SELECT is_admin() AS is_admin) OR (coach_id = ( SELECT current_coach_id() AS current_coach_id)))));
alter policy staff_roles_admin_all on public.staff_roles to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)))
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy staff_roles_select on public.staff_roles to public
  using (((profile_id = ( SELECT auth.uid() AS uid)) OR ((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin))));
alter policy sst_delete on public.staff_shift_templates to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy sst_insert on public.staff_shift_templates to public
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy sst_select on public.staff_shift_templates to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (( SELECT is_finance() AS is_finance) OR (profile_id = ( SELECT auth.uid() AS uid)))));
alter policy sst_update on public.staff_shift_templates to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)))
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy staff_time_breaks_select on public.staff_time_breaks to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (( SELECT is_finance() AS is_finance) OR (EXISTS ( SELECT 1
   FROM staff_time_entries e
  WHERE ((e.id = staff_time_breaks.time_entry_id) AND (e.profile_id = ( SELECT auth.uid() AS uid))))))));
alter policy staff_time_entries_select on public.staff_time_entries to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (( SELECT is_finance() AS is_finance) OR (profile_id = ( SELECT auth.uid() AS uid)))));
alter policy staff_timesheets_select on public.staff_timesheets to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (( SELECT is_finance() AS is_finance) OR (profile_id = ( SELECT auth.uid() AS uid)))));
alter policy subprocessors_select on public.subprocessors to public
  using ((( SELECT is_admin() AS is_admin) AND ((org_id IS NULL) OR (org_id = ( SELECT current_org_id() AS current_org_id)))));
alter policy subscriptions_select on public.subscriptions to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) OR ( SELECT is_platform_admin() AS is_platform_admin)));
alter policy team_absence_reports_select on public.team_absence_reports to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (ta_can_run(event_id) OR COALESCE((athlete_id = ANY (( SELECT my_guarded_athlete_ids() AS my_guarded_athlete_ids)::uuid[])), false) OR is_player_of_athlete(athlete_id))));
alter policy led_by_repairs_admin_select on public.team_attendance_led_by_repairs to authenticated
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy team_attendance_mark_history_select on public.team_attendance_mark_history to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ta_can_run(event_id)));
alter policy team_attendance_marks_select on public.team_attendance_marks to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ta_can_run(event_id)));
alter policy team_attendance_sheets_select on public.team_attendance_sheets to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ta_can_run(event_id)));
alter policy team_coaches_admin_write on public.team_coaches to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)))
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy team_coaches_select on public.team_coaches to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (( SELECT is_finance() AS is_finance) OR ( SELECT has_role('coach'::app_role) AS has_role) OR COALESCE((team_id = ANY (( SELECT my_guardian_team_ids() AS my_guardian_team_ids)::uuid[])), false))));
alter policy team_membership_periods_select on public.team_membership_periods to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (( SELECT is_finance() AS is_finance) OR COALESCE((team_id = ANY (( SELECT my_coach_team_ids() AS my_coach_team_ids)::uuid[])), false) OR COALESCE((athlete_id = ANY (( SELECT my_guarded_athlete_ids() AS my_guarded_athlete_ids)::uuid[])), false) OR is_player_of_athlete(athlete_id))));
alter policy team_memberships_select on public.team_memberships to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (( SELECT is_finance() AS is_finance) OR COALESCE((team_id = ANY (( SELECT my_coach_team_ids() AS my_coach_team_ids)::uuid[])), false) OR COALESCE((athlete_id = ANY (( SELECT my_guarded_athlete_ids() AS my_guarded_athlete_ids)::uuid[])), false))));
alter policy team_memberships_write on public.team_memberships to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (( SELECT is_admin() AS is_admin) OR COALESCE((team_id = ANY (( SELECT my_coach_team_ids() AS my_coach_team_ids)::uuid[])), false))))
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (( SELECT is_admin() AS is_admin) OR COALESCE((team_id = ANY (( SELECT my_coach_team_ids() AS my_coach_team_ids)::uuid[])), false))));
alter policy teams_admin_write on public.teams to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)))
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy teams_player_select on public.teams to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND player_on_team(id)));
alter policy teams_select on public.teams to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (( SELECT is_finance() AS is_finance) OR ( SELECT has_role('coach'::app_role) AS has_role) OR COALESCE((id = ANY (( SELECT my_guardian_team_ids() AS my_guardian_team_ids)::uuid[])), false))));
alter policy tenant_domains_platform_write on public.tenant_domains to public
  using (( SELECT is_platform_admin() AS is_platform_admin))
  with check (( SELECT is_platform_admin() AS is_platform_admin));
alter policy tenant_domains_select on public.tenant_domains to public
  using ((( SELECT is_platform_admin() AS is_platform_admin) OR ((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin))));
alter policy blackouts_delete on public.training_blackouts to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (( SELECT is_admin() AS is_admin) OR ((coach_id IS NOT NULL) AND (coach_id = ( SELECT current_coach_id() AS current_coach_id))))));
alter policy blackouts_insert on public.training_blackouts to public
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (( SELECT is_admin() AS is_admin) OR ((coach_id IS NOT NULL) AND (coach_id = ( SELECT current_coach_id() AS current_coach_id))))));
alter policy blackouts_select on public.training_blackouts to public
  using ((org_id = ( SELECT current_org_id() AS current_org_id)));
alter policy blackouts_update on public.training_blackouts to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (( SELECT is_admin() AS is_admin) OR ((coach_id IS NOT NULL) AND (coach_id = ( SELECT current_coach_id() AS current_coach_id))))))
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (( SELECT is_admin() AS is_admin) OR ((coach_id IS NOT NULL) AND (coach_id = ( SELECT current_coach_id() AS current_coach_id))))));
alter policy tbe_select on public.training_booking_entitlements to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_finance() AS is_finance)));
alter policy bookings_guardian_insert on public.training_bookings to public
  with check ((COALESCE((athlete_id = ANY (( SELECT my_guarded_athlete_ids() AS my_guarded_athlete_ids)::uuid[])), false) OR ( SELECT is_finance() AS is_finance)));
alter policy bookings_select on public.training_bookings to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (( SELECT is_finance() AS is_finance) OR COALESCE((athlete_id = ANY (( SELECT my_guarded_athlete_ids() AS my_guarded_athlete_ids)::uuid[])), false))));
alter policy bookings_write on public.training_bookings to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (( SELECT is_finance() AS is_finance) OR COALESCE((athlete_id = ANY (( SELECT my_guarded_athlete_ids() AS my_guarded_athlete_ids)::uuid[])), false))))
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (( SELECT is_finance() AS is_finance) OR COALESCE((athlete_id = ANY (( SELECT my_guarded_athlete_ids() AS my_guarded_athlete_ids)::uuid[])), false))));
alter policy credit_adj_select on public.training_credit_adjustments to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_finance() AS is_finance)));
alter policy credits_admin_write on public.training_credits to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)))
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy credits_select on public.training_credits to public
  using ((( SELECT is_finance() AS is_finance) OR COALESCE((athlete_id = ANY (( SELECT my_guarded_athlete_ids() AS my_guarded_athlete_ids)::uuid[])), false)));
alter policy tpp_delete on public.training_package_purchases to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy tpp_insert on public.training_package_purchases to public
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy tpp_select on public.training_package_purchases to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (( SELECT is_finance() AS is_finance) OR COALESCE((athlete_id = ANY (( SELECT my_guarded_athlete_ids() AS my_guarded_athlete_ids)::uuid[])), false))));
alter policy tpp_update on public.training_package_purchases to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_finance() AS is_finance)))
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_finance() AS is_finance)));
alter policy tpa_delete on public.training_plan_assignments to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (( SELECT is_admin() AS is_admin) OR COALESCE((athlete_id = ANY (( SELECT my_coached_athlete_ids() AS my_coached_athlete_ids)::uuid[])), false))));
alter policy tpa_insert on public.training_plan_assignments to public
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (( SELECT is_admin() AS is_admin) OR COALESCE((athlete_id = ANY (( SELECT my_coached_athlete_ids() AS my_coached_athlete_ids)::uuid[])), false))));
alter policy tpa_select on public.training_plan_assignments to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (( SELECT is_admin() AS is_admin) OR COALESCE((athlete_id = ANY (( SELECT my_coached_athlete_ids() AS my_coached_athlete_ids)::uuid[])), false) OR COALESCE((athlete_id = ANY (( SELECT my_guarded_athlete_ids() AS my_guarded_athlete_ids)::uuid[])), false))));
alter policy tpa_update on public.training_plan_assignments to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (( SELECT is_admin() AS is_admin) OR COALESCE((athlete_id = ANY (( SELECT my_coached_athlete_ids() AS my_coached_athlete_ids)::uuid[])), false))))
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (( SELECT is_admin() AS is_admin) OR COALESCE((athlete_id = ANY (( SELECT my_coached_athlete_ids() AS my_coached_athlete_ids)::uuid[])), false))));
alter policy tpc_delete on public.training_plan_completions to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (( SELECT is_admin() AS is_admin) OR COALESCE((athlete_id = ANY (( SELECT my_coached_athlete_ids() AS my_coached_athlete_ids)::uuid[])), false) OR COALESCE((athlete_id = ANY (( SELECT my_guarded_athlete_ids() AS my_guarded_athlete_ids)::uuid[])), false))));
alter policy tpc_insert on public.training_plan_completions to public
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (( SELECT is_admin() AS is_admin) OR COALESCE((athlete_id = ANY (( SELECT my_coached_athlete_ids() AS my_coached_athlete_ids)::uuid[])), false) OR COALESCE((athlete_id = ANY (( SELECT my_guarded_athlete_ids() AS my_guarded_athlete_ids)::uuid[])), false))));
alter policy tpc_select on public.training_plan_completions to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (( SELECT is_admin() AS is_admin) OR COALESCE((athlete_id = ANY (( SELECT my_coached_athlete_ids() AS my_coached_athlete_ids)::uuid[])), false) OR COALESCE((athlete_id = ANY (( SELECT my_guarded_athlete_ids() AS my_guarded_athlete_ids)::uuid[])), false))));
alter policy tpc_update on public.training_plan_completions to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (( SELECT is_admin() AS is_admin) OR COALESCE((athlete_id = ANY (( SELECT my_coached_athlete_ids() AS my_coached_athlete_ids)::uuid[])), false) OR COALESCE((athlete_id = ANY (( SELECT my_guarded_athlete_ids() AS my_guarded_athlete_ids)::uuid[])), false))))
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (( SELECT is_admin() AS is_admin) OR COALESCE((athlete_id = ANY (( SELECT my_coached_athlete_ids() AS my_coached_athlete_ids)::uuid[])), false) OR COALESCE((athlete_id = ANY (( SELECT my_guarded_athlete_ids() AS my_guarded_athlete_ids)::uuid[])), false))));
alter policy training_plan_items_delete on public.training_plan_items to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND development_can_edit_plan(plan_id)));
alter policy training_plan_items_insert on public.training_plan_items to public
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND development_can_edit_plan(plan_id)));
alter policy training_plan_items_select on public.training_plan_items to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND development_can_read_plan(plan_id)));
alter policy training_plan_items_update on public.training_plan_items to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND development_can_edit_plan(plan_id)))
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND development_can_edit_plan(plan_id)));
alter policy training_plans_delete on public.training_plans to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (( SELECT is_admin() AS is_admin) OR (( SELECT has_role('coach'::app_role) AS has_role) AND (created_by = ( SELECT auth.uid() AS uid))))));
alter policy training_plans_insert on public.training_plans to public
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT development_is_staff() AS development_is_staff)));
alter policy training_plans_select on public.training_plans to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (( SELECT development_is_staff() AS development_is_staff) OR development_guardian_has_plan(id))));
alter policy training_plans_update on public.training_plans to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (( SELECT is_admin() AS is_admin) OR (( SELECT has_role('coach'::app_role) AS has_role) AND (created_by = ( SELECT auth.uid() AS uid))))))
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (( SELECT is_admin() AS is_admin) OR (( SELECT has_role('coach'::app_role) AS has_role) AND (created_by = ( SELECT auth.uid() AS uid))))));
alter policy training_service_coaches_delete on public.training_service_coaches to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy training_service_coaches_insert on public.training_service_coaches to public
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy training_service_coaches_select on public.training_service_coaches to public
  using ((org_id = ( SELECT current_org_id() AS current_org_id)));
alter policy training_service_coaches_update on public.training_service_coaches to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)))
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy training_services_admin_write on public.training_services to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)))
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy training_services_select on public.training_services to public
  using ((org_id = ( SELECT current_org_id() AS current_org_id)));
alter policy training_sessions_select on public.training_sessions to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (( SELECT is_finance() AS is_finance) OR (coach_id = ( SELECT current_coach_id() AS current_coach_id)) OR COALESCE((id = ANY (( SELECT my_viewer_session_ids() AS my_viewer_session_ids)::uuid[])), false))));
alter policy usage_snapshots_select on public.usage_snapshots to public
  using ((( SELECT is_platform_admin() AS is_platform_admin) OR ((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin))));
alter policy user_active_modes_select on public.user_active_modes to authenticated
  using ((profile_id = ( SELECT auth.uid() AS uid)));
alter policy venue_closures_delete on public.venue_closures to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy venue_closures_insert on public.venue_closures to public
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy venue_closures_select on public.venue_closures to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (( SELECT is_finance() AS is_finance) OR ( SELECT has_role('coach'::app_role) AS has_role))));
alter policy venue_closures_update on public.venue_closures to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)))
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy venue_spaces_admin_write on public.venue_spaces to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)))
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy venue_spaces_select on public.venue_spaces to public
  using ((org_id = ( SELECT current_org_id() AS current_org_id)));
alter policy venues_admin_write on public.venues to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)))
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy venues_select on public.venues to public
  using ((org_id = ( SELECT current_org_id() AS current_org_id)));
alter policy waitlist_entries_delete on public.waitlist_entries to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy waitlist_entries_insert on public.waitlist_entries to public
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (( SELECT is_admin() AS is_admin) OR (COALESCE((family_id = ANY (( SELECT my_guarded_family_ids() AS my_guarded_family_ids)::uuid[])), false) AND (status = 'waiting'::text) AND (offer_token_hash IS NULL) AND (offered_at IS NULL) AND (registration_id IS NULL) AND (invoice_id IS NULL) AND (booking_id IS NULL)))));
alter policy waitlist_entries_select on public.waitlist_entries to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (( SELECT is_admin() AS is_admin) OR COALESCE((family_id = ANY (( SELECT my_guarded_family_ids() AS my_guarded_family_ids)::uuid[])), false))));
alter policy waitlist_entries_update on public.waitlist_entries to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)))
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy website_import_map_delete on public.website_import_map to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy website_import_map_insert on public.website_import_map to public
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy website_import_map_select on public.website_import_map to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy website_import_map_update on public.website_import_map to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)))
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy website_news_delete on public.website_news to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy website_news_insert on public.website_news to public
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy website_news_select on public.website_news to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy website_news_update on public.website_news to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)))
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy website_settings_delete on public.website_settings to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy website_settings_insert on public.website_settings to public
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy website_settings_select on public.website_settings to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy website_settings_update on public.website_settings to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)))
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy website_webhook_deliveries_delete on public.website_webhook_deliveries to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy website_webhook_deliveries_select on public.website_webhook_deliveries to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND ( SELECT is_admin() AS is_admin)));
alter policy wellness_delete on public.wellness_checkins to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (( SELECT is_admin() AS is_admin) OR COALESCE((athlete_id = ANY (( SELECT my_guarded_athlete_ids() AS my_guarded_athlete_ids)::uuid[])), false))));
alter policy wellness_insert on public.wellness_checkins to public
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (( SELECT is_admin() AS is_admin) OR COALESCE((athlete_id = ANY (( SELECT my_coached_athlete_ids() AS my_coached_athlete_ids)::uuid[])), false) OR COALESCE((athlete_id = ANY (( SELECT my_guarded_athlete_ids() AS my_guarded_athlete_ids)::uuid[])), false))));
alter policy wellness_select on public.wellness_checkins to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (( SELECT is_admin() AS is_admin) OR COALESCE((athlete_id = ANY (( SELECT my_coached_athlete_ids() AS my_coached_athlete_ids)::uuid[])), false) OR COALESCE((athlete_id = ANY (( SELECT my_guarded_athlete_ids() AS my_guarded_athlete_ids)::uuid[])), false))));
alter policy wellness_update on public.wellness_checkins to public
  using (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (( SELECT is_admin() AS is_admin) OR COALESCE((athlete_id = ANY (( SELECT my_coached_athlete_ids() AS my_coached_athlete_ids)::uuid[])), false) OR COALESCE((athlete_id = ANY (( SELECT my_guarded_athlete_ids() AS my_guarded_athlete_ids)::uuid[])), false))))
  with check (((org_id = ( SELECT current_org_id() AS current_org_id)) AND (( SELECT is_admin() AS is_admin) OR COALESCE((athlete_id = ANY (( SELECT my_coached_athlete_ids() AS my_coached_athlete_ids)::uuid[])), false) OR COALESCE((athlete_id = ANY (( SELECT my_guarded_athlete_ids() AS my_guarded_athlete_ids)::uuid[])), false))));

reset check_function_bodies;

-- ======================================================================
-- >>> 20250420108500_entity_payment_routing.sql
-- ======================================================================
-- ============================================================================
-- Entity payment routing (PAY-17/18 interim, founder decision 2026-12-22),
-- finance report per legal entity (PAY-19).
--
-- Rule: an organisation has ONE Stripe connected account
-- (organizations.payment_settings.stripe.account_id). Card / TWINT (Stripe) is
-- offered for an invoice only when its issuing billing entity accepts online
-- payments (billing_entities.accepts_online_payments, a production column
-- captured in 20250420108400). Every other invoice is paid by bank transfer /
-- Swiss QR-bill to that entity's own IBAN. At most one entity of an org may
-- accept online payments, because the single Stripe account belongs to one
-- legal person; two entities on one account would commingle their money.
--
-- Contents (all additive and idempotent):
--   1. billing_entities_online_guard: a new entity never silently becomes a
--      second online collector; switching a second one on is refused.
--   2. billing_entity_snapshot_of(): the snapshot also records
--      accepts_online_payments at issue (base: the production definition).
--   3. invoice_online_account(p_invoice, p_org): the connected account that may
--      charge the invoice, or null (service role only).
--   4. invoice_checkout_sessions: a session row must name that account.
--   5. payments: a Stripe payment on an invoice that is not routed to that
--      account raises a data-review flag (never blocks booking the money).
--   6. finance_entity_report(p_from, p_to): totals per entity and currency
--      (admin / finance of the caller's org).
--
-- Production definitions replaced here, captured 2026-12-22 (pg_get_functiondef):
--   billing_entity_snapshot_of(uuid): identical to 20250420103500 l.371
--   (md5 2a9690c6f543ba89d4a540c07b8020ad). Rollback = that body.
-- ============================================================================

-- 1. One online collector per org -------------------------------------------
create or replace function public.billing_entities_online_guard()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if not new.accepts_online_payments then return new; end if;
  if tg_op = 'UPDATE' and old.accepts_online_payments and new.org_id = old.org_id then return new; end if;
  if exists (select 1 from public.billing_entities e
              where e.org_id = new.org_id and e.id <> new.id and e.accepts_online_payments) then
    if tg_op = 'INSERT' then
      -- The column defaults to true; a second entity starts as bank / QR-bill only.
      new.accepts_online_payments := false;
      return new;
    end if;
    raise exception 'ONLINE_ENTITY_EXISTS: another billing entity of this organisation already takes card and TWINT payments'
      using errcode = 'P0001';
  end if;
  return new;
end $$;

drop trigger if exists trg_billing_entities_online_guard on public.billing_entities;
create trigger trg_billing_entities_online_guard
  before insert or update of accepts_online_payments, org_id on public.billing_entities
  for each row execute function public.billing_entities_online_guard();

-- 2. Snapshot carries the online flag ------------------------------------------
create or replace function public.billing_entity_snapshot_of(p_entity uuid)
returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
           'id', e.id, 'name', e.name, 'legal_name', e.legal_name, 'street', e.street,
           'building_number', e.building_number, 'address_extra', e.address_extra, 'postal_code', e.postal_code,
           'city', e.city, 'country', e.country, 'vat_number', e.vat_number,
           'iban', nullif(replace(coalesce(e.iban, ''), ' ', ''), ''),
           'qr_iban', nullif(replace(coalesce(e.qr_iban, ''), ' ', ''), ''),
           'email', e.email, 'phone', e.phone,
           'accepts_online_payments', e.accepts_online_payments,
           'captured_at', now())
    from public.billing_entities e where e.id = p_entity
$$;

-- 3. Which connected account may charge this invoice --------------------------
-- Card / TWINT only when ALL hold:
--   * the org has a connected account;
--   * the invoice has an issuing entity that accepts online payments now, and
--     did at issue (snapshot flag absent on older snapshots = not recorded);
--   * no other entity of the org also accepts online payments (ambiguous
--     owner of the single account -> nobody is charged online);
--   * an invoice without an entity: only in an org with at most one entity.
create or replace function public.invoice_online_account(p_invoice uuid, p_org uuid)
returns text language sql stable security definer set search_path = public as $$
  with i as (
    select i.billing_entity_id, i.billing_entity_snapshot as snap
      from public.invoices i where i.id = p_invoice and i.org_id = p_org
  ), o as (
    select nullif(btrim(o.payment_settings->'stripe'->>'account_id'), '') as acct,
           (select count(*) from public.billing_entities e where e.org_id = o.id) as n_entities,
           (select count(*) from public.billing_entities e where e.org_id = o.id and e.accepts_online_payments) as n_online
      from public.organizations o where o.id = p_org
  )
  select case
           when o.acct is null then null
           when i.billing_entity_id is null then case when o.n_entities <= 1 then o.acct end
           when o.n_online <> 1 then null
           when exists (select 1 from public.billing_entities e
                         where e.id = i.billing_entity_id and e.org_id = p_org and e.accepts_online_payments)
                and coalesce((i.snap->>'accepts_online_payments')::boolean, true)
             then o.acct
         end
    from i cross join o
$$;
revoke all on function public.invoice_online_account(uuid, uuid) from public, anon, authenticated;
grant execute on function public.invoice_online_account(uuid, uuid) to service_role;

-- 4. Checkout sessions only on the routed account ----------------------------
create or replace function public.invoice_checkout_sessions_route_guard()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if new.stripe_account_id is null
     or new.stripe_account_id is distinct from public.invoice_online_account(new.invoice_id, new.org_id) then
    raise exception 'ENTITY_OFFLINE_ONLY: this invoice is paid by bank transfer / QR-bill only' using errcode = 'P0001';
  end if;
  return new;
end $$;

-- Name sorts after trg_invoice_checkout_sessions_guard, so the org guard runs first.
drop trigger if exists trg_invoice_checkout_sessions_route on public.invoice_checkout_sessions;
create trigger trg_invoice_checkout_sessions_route
  before insert on public.invoice_checkout_sessions
  for each row execute function public.invoice_checkout_sessions_route_guard();

-- 5. Flag a Stripe payment that arrived on an invoice not routed online -------
create or replace function public.payments_entity_route_flag()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if new.stripe_account_id is null or coalesce(new.amount_chf, 0) <= 0 or new.invoice_id is null then return new; end if;
  begin
    if new.stripe_account_id is distinct from public.invoice_online_account(new.invoice_id, new.org_id) then
      insert into public.data_review_flags (org_id, entity_table, entity_id, reason_code, details)
      values (new.org_id, 'invoices', new.invoice_id, 'PAYMENT_ENTITY_MISMATCH',
              jsonb_build_object('payment_id', new.id, 'method', new.method::text))
      on conflict do nothing;
    end if;
  exception when others then
    -- A flag must never stop money from being booked.
    raise warning 'payments_entity_route_flag: %', sqlerrm;
  end;
  return new;
end $$;

drop trigger if exists trg_payments_entity_route_flag on public.payments;
create trigger trg_payments_entity_route_flag
  after insert on public.payments
  for each row execute function public.payments_entity_route_flag();

-- 6. Finance report per legal entity (PAY-19) ----------------------------------
-- Period = [p_from, p_to] as calendar days in the org's time zone.
--   invoiced  : totals of invoices issued in the period (not draft / cancelled / void)
--   adjusted  : signed credit / debit notes on those invoices
--   collected : succeeded payments dated in the period (any invoice)
--   refunded  : refund rows dated in the period (positive number)
--   open      : what is still due today on the invoices issued in the period
create or replace function public.finance_entity_report(p_from date, p_to date)
returns table (
  billing_entity_id uuid, entity_name text, accepts_online_payments boolean, currency text,
  invoice_count bigint, invoiced numeric, adjusted numeric, collected numeric, refunded numeric, open numeric
) language plpgsql stable security definer set search_path = public as $$
declare
  v_org uuid := public.current_org_id();
  v_tz text;
begin
  if v_org is null or not public.is_finance() then raise exception 'NOT_AUTHORIZED' using errcode = 'P0001'; end if;
  if p_from is null or p_to is null or p_to < p_from or p_to - p_from > 3660 then
    raise exception 'INVALID_RANGE' using errcode = 'P0001';
  end if;
  select coalesce(nullif(o.timezone, ''), 'Europe/Zurich') into v_tz from public.organizations o where o.id = v_org;
  return query
  with inv as (
    select i.id, i.billing_entity_id as ent, coalesce(i.currency, 'CHF') as cur,
           coalesce(i.total_chf, 0) as total, coalesce(i.adjustments_total, 0) as adj, i.status::text as status,
           (coalesce(i.issued_at, i.created_at) at time zone v_tz)::date as day
      from public.invoices i
     where i.org_id = v_org and i.status::text not in ('draft', 'cancelled', 'void')
  ), issued as (
    select inv.*, public.invoice_net_paid(inv.id) as net_paid from inv where inv.day between p_from and p_to
  ), pay as (
    select inv.ent, coalesce(p.currency, inv.cur) as cur,
           sum(case when p.status::text = 'succeeded' and p.amount_chf > 0 then p.amount_chf else 0 end) as collected,
           sum(case when p.status::text in ('refunded', 'partially_refunded') and p.amount_chf < 0 then -p.amount_chf else 0 end) as refunded
      from public.payments p join inv on inv.id = p.invoice_id
     where p.org_id = v_org and p.voided_at is null
       and (coalesce(p.paid_at, p.created_at) at time zone v_tz)::date between p_from and p_to
     group by 1, 2
  ), iss as (
    select ent, cur, count(*) as n, sum(total) as invoiced, sum(adj) as adjusted,
           sum(case when status in ('paid', 'written_off') then 0 else greatest(total + adj - net_paid, 0) end) as open
      from issued group by 1, 2
  ), keys as (
    select ent, cur from iss union select ent, cur from pay
  )
  select k.ent, coalesce(e.name, '')::text, coalesce(e.accepts_online_payments, false), k.cur,
         coalesce(iss.n, 0), coalesce(iss.invoiced, 0), coalesce(iss.adjusted, 0),
         coalesce(pay.collected, 0), coalesce(pay.refunded, 0), coalesce(iss.open, 0)
    from keys k
    left join iss on iss.ent is not distinct from k.ent and iss.cur = k.cur
    left join pay on pay.ent is not distinct from k.ent and pay.cur = k.cur
    left join public.billing_entities e on e.id = k.ent and e.org_id = v_org
   order by e.is_default desc nulls last, e.name nulls last, k.cur;
end $$;
revoke all on function public.finance_entity_report(date, date) from public, anon;
grant execute on function public.finance_entity_report(date, date) to authenticated, service_role;

-- Trigger functions are never called directly by clients.
revoke all on function public.billing_entities_online_guard() from public, anon, authenticated;
revoke all on function public.invoice_checkout_sessions_route_guard() from public, anon, authenticated;
revoke all on function public.payments_entity_route_flag() from public, anon, authenticated;

-- ======================================================================
-- >>> 20250420108600_sport_packs.sql
-- ======================================================================
-- ============================================================================
-- Sport packs v1: versioned sport data, chosen per org (roadmap X10 / L11)
--
-- WHAT THIS ADDS
--   * sport_packs              global, read-only catalogue (code + version)
--   * sport_pack_positions     positions (team sports; none for individual sports)
--   * sport_pack_stats         stat definitions (key, label key, type, aggregation)
--   * sport_pack_session_types session / game types (training, game, meet, class ...)
--   * sport_pack_rubric_skills evaluation rubric skills (scale on sport_packs)
--   * sport_pack_season_phases default season shape (months, Swiss calendar)
--   * sport_pack_events        events / disciplines (swim events, track events, apparatus)
--   * sport_pack_levels        progression ladders (belts, gymnastics levels, tennis stages)
--   * sport_pack_terms         terminology (athlete/player/student, team/squad/class,
--                              coach/instructor/teacher, game/match/meet/competition)
--   * org_sport_packs          the packs an org uses, each pinned to a version;
--                              exactly one primary pack drives terminology
--   * set_org_sport_packs() / upgrade_org_sport_pack()  admin RPCs
--   * get_public_sport_pack()  public-safe primary pack + terminology (tenant shell)
--   * provision_tenant(..., p_sport_packs text[]) seeds the chosen packs
--   * growth_install_default_tags() installs skill tags from the org's primary pack
--     (basketball rows are exactly the previous hard-coded defaults)
--   * seeds 10 packs: basketball, football, volleyball, handball, tennis,
--     swimming, athletics, martial arts, dance & gymnastics, school/multi-sport
--
-- LABELS: every row carries label_key (message catalogs, en/fr/de/it/es) and a
-- `labels` jsonb fallback ({"en": "..."} or more locales) used when the
-- catalog does not know the key. A new pack (or version) is data only: insert
-- the rows as the database owner / service role; no deploy needed.
--
-- SECURITY
--   * Catalogue tables: RLS on, SELECT for anon + authenticated, no client
--     writes (no INSERT/UPDATE/DELETE grants, no write policies).
--   * org_sport_packs: org members read their own org's rows; only admins of
--     that org write; restrictive tenant-isolation + suspension guards.
--   * Pack selection never takes an org id from the client: current_org_id().
--
-- Additive and idempotent.
-- ============================================================================

-- ---------------------------------------------------------------------------
-- 1. Catalogue
-- ---------------------------------------------------------------------------
create table if not exists public.sport_packs (
  id               uuid primary key default gen_random_uuid(),
  code             text not null check (code ~ '^[a-z][a-z0-9_]{1,31}$'),
  version          integer not null check (version >= 1),
  name_key         text not null check (length(name_key) <= 120),
  description_key  text check (description_key is null or length(description_key) <= 120),
  labels           jsonb not null default '{}'::jsonb check (jsonb_typeof(labels) = 'object'),
  kind             text not null default 'team' check (kind in ('team', 'individual', 'multi')),
  result_format    text not null default 'score' check (result_format in ('score', 'sets', 'time', 'mark', 'bout', 'judged')),
  has_positions    boolean not null default false,
  rubric_scale_min smallint not null default 1,
  rubric_scale_max smallint not null default 5,
  rubric_scale_key text not null default 'sportPacks.scale',
  sort_order       integer not null default 0,
  is_active        boolean not null default true,
  released_at      timestamptz not null default now(),
  created_at       timestamptz not null default now(),
  updated_at       timestamptz not null default now(),
  constraint sport_packs_code_version_key unique (code, version),
  constraint sport_packs_scale_chk check (rubric_scale_min >= 0 and rubric_scale_max > rubric_scale_min and rubric_scale_max <= 10)
);
drop trigger if exists trg_sport_packs_updated on public.sport_packs;
create trigger trg_sport_packs_updated before update on public.sport_packs
  for each row execute function public.set_updated_at();

-- Shared shape of the child tables.
do $$
declare
  t text;
begin
  foreach t in array array['sport_pack_positions', 'sport_pack_stats', 'sport_pack_session_types',
                           'sport_pack_rubric_skills', 'sport_pack_season_phases', 'sport_pack_events',
                           'sport_pack_levels'] loop
    execute format($f$
      create table if not exists public.%1$I (
        id          uuid primary key default gen_random_uuid(),
        pack_id     uuid not null references public.sport_packs(id) on delete cascade,
        key         text not null check (key ~ '^[a-z0-9][a-z0-9_]{0,47}$'),
        label_key   text not null check (length(label_key) between 1 and 120),
        labels      jsonb not null default '{}'::jsonb check (jsonb_typeof(labels) = 'object'),
        sort_order  smallint not null default 0,
        created_at  timestamptz not null default now(),
        constraint %1$s_pack_key unique (pack_id, key)
      )$f$, t);
  end loop;
end $$;

alter table public.sport_pack_stats add column if not exists value_type  text not null default 'integer';
alter table public.sport_pack_stats add column if not exists aggregation text not null default 'sum';
alter table public.sport_pack_stats add column if not exists unit        text;
alter table public.sport_pack_session_types add column if not exists is_competition       boolean not null default false;
alter table public.sport_pack_session_types add column if not exists default_duration_min smallint;
alter table public.sport_pack_rubric_skills add column if not exists category           text not null default 'technical';
alter table public.sport_pack_rubric_skills add column if not exists skill_tag_category text;
alter table public.sport_pack_season_phases add column if not exists start_month smallint not null default 1;
alter table public.sport_pack_season_phases add column if not exists end_month   smallint not null default 12;
alter table public.sport_pack_events add column if not exists measure    text not null default 'time';
alter table public.sport_pack_events add column if not exists distance_m integer;

do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'sport_pack_stats_type_chk') then
    alter table public.sport_pack_stats add constraint sport_pack_stats_type_chk
      check (value_type in ('integer', 'decimal', 'duration', 'distance', 'percentage', 'boolean'));
  end if;
  if not exists (select 1 from pg_constraint where conname = 'sport_pack_stats_agg_chk') then
    alter table public.sport_pack_stats add constraint sport_pack_stats_agg_chk
      check (aggregation in ('sum', 'avg', 'max', 'min', 'last', 'count'));
  end if;
  if not exists (select 1 from pg_constraint where conname = 'sport_pack_stats_unit_chk') then
    alter table public.sport_pack_stats add constraint sport_pack_stats_unit_chk
      check (unit is null or length(unit) <= 12);
  end if;
  if not exists (select 1 from pg_constraint where conname = 'sport_pack_session_types_dur_chk') then
    alter table public.sport_pack_session_types add constraint sport_pack_session_types_dur_chk
      check (default_duration_min is null or default_duration_min between 5 and 1440);
  end if;
  if not exists (select 1 from pg_constraint where conname = 'sport_pack_rubric_skills_cat_chk') then
    alter table public.sport_pack_rubric_skills add constraint sport_pack_rubric_skills_cat_chk
      check (category in ('technical', 'tactical', 'physical', 'mindset', 'artistic'));
  end if;
  -- Mirrors skill_tags_category_check (20250420108400): the growth module groups tags this way.
  if not exists (select 1 from pg_constraint where conname = 'sport_pack_rubric_skills_tag_chk') then
    alter table public.sport_pack_rubric_skills add constraint sport_pack_rubric_skills_tag_chk
      check (skill_tag_category is null or skill_tag_category in ('offense', 'defense', 'iq_mindset'));
  end if;
  if not exists (select 1 from pg_constraint where conname = 'sport_pack_season_phases_month_chk') then
    alter table public.sport_pack_season_phases add constraint sport_pack_season_phases_month_chk
      check (start_month between 1 and 12 and end_month between 1 and 12);
  end if;
  if not exists (select 1 from pg_constraint where conname = 'sport_pack_events_measure_chk') then
    alter table public.sport_pack_events add constraint sport_pack_events_measure_chk
      check (measure in ('time', 'distance', 'height', 'score', 'sets'));
  end if;
  if not exists (select 1 from pg_constraint where conname = 'sport_pack_events_distance_chk') then
    alter table public.sport_pack_events add constraint sport_pack_events_distance_chk
      check (distance_m is null or distance_m between 1 and 100000);
  end if;
end $$;

create table if not exists public.sport_pack_terms (
  id          uuid primary key default gen_random_uuid(),
  pack_id     uuid not null references public.sport_packs(id) on delete cascade,
  term_key    text not null check (term_key in ('organization', 'athlete', 'coach', 'program', 'session', 'season',
                                                'family', 'guardian', 'group', 'competition')),
  -- Catalog word: termPresets.<word_key>.{one,other}. one_en/other_en are the
  -- English forms (stored org terminology is English; the UI localises it).
  word_key    text not null check (word_key ~ '^[a-z][a-zA-Z0-9_]{1,39}$'),
  one_en      text not null check (length(one_en) between 1 and 40),
  other_en    text not null check (length(other_en) between 1 and 40),
  created_at  timestamptz not null default now(),
  constraint sport_pack_terms_pack_key unique (pack_id, term_key)
);

-- RLS: read-only catalogue for everyone (no personal data); no client writes.
do $$
declare
  t text;
begin
  foreach t in array array['sport_packs', 'sport_pack_positions', 'sport_pack_stats', 'sport_pack_session_types',
                           'sport_pack_rubric_skills', 'sport_pack_season_phases', 'sport_pack_events',
                           'sport_pack_levels', 'sport_pack_terms'] loop
    execute format('alter table public.%I enable row level security', t);
    execute format('drop policy if exists %I on public.%I', t || '_read', t);
    execute format('create policy %I on public.%I for select to anon, authenticated using (true)', t || '_read', t);
    execute format('revoke all on public.%I from public, anon, authenticated', t);
    execute format('grant select on public.%I to anon, authenticated', t);
    execute format('grant all on public.%I to service_role', t);
  end loop;
end $$;

-- ---------------------------------------------------------------------------
-- 2. Org selection
-- ---------------------------------------------------------------------------
create table if not exists public.org_sport_packs (
  id            uuid primary key default gen_random_uuid(),
  org_id        uuid not null references public.organizations(id) on delete cascade,
  pack_code     text not null,
  pack_version  integer not null,
  is_primary    boolean not null default false,
  created_by    uuid references public.profiles(id) on delete set null,
  created_at    timestamptz not null default now(),
  updated_at    timestamptz not null default now(),
  constraint org_sport_packs_pack_fk foreign key (pack_code, pack_version)
    references public.sport_packs(code, version) on update cascade on delete restrict,
  constraint org_sport_packs_org_pack_key unique (org_id, pack_code)
);
create index if not exists idx_org_sport_packs_org on public.org_sport_packs(org_id);
create index if not exists idx_org_sport_packs_pack on public.org_sport_packs(pack_code, pack_version);
create unique index if not exists uniq_org_sport_packs_primary on public.org_sport_packs(org_id) where is_primary;
drop trigger if exists trg_org_sport_packs_updated on public.org_sport_packs;
create trigger trg_org_sport_packs_updated before update on public.org_sport_packs
  for each row execute function public.set_updated_at();
drop trigger if exists trg_audit_org_sport_packs on public.org_sport_packs;
create trigger trg_audit_org_sport_packs after insert or update or delete on public.org_sport_packs
  for each row execute function public.audit_trigger();

-- A new pin (insert or version change) must name an active pack version.
-- Existing pins stay valid when a version is later retired.
create or replace function public.org_sport_packs_active_guard()
returns trigger language plpgsql set search_path = public as $$
begin
  if tg_op = 'INSERT' or new.pack_version is distinct from old.pack_version or new.pack_code is distinct from old.pack_code then
    if not exists (select 1 from public.sport_packs sp
                    where sp.code = new.pack_code and sp.version = new.pack_version and sp.is_active) then
      raise exception 'SPORT_PACK_INACTIVE' using errcode = 'P0001';
    end if;
  end if;
  return new;
end $$;
drop trigger if exists trg_org_sport_packs_active on public.org_sport_packs;
create trigger trg_org_sport_packs_active before insert or update on public.org_sport_packs
  for each row execute function public.org_sport_packs_active_guard();

alter table public.org_sport_packs enable row level security;
drop policy if exists org_sport_packs_select on public.org_sport_packs;
create policy org_sport_packs_select on public.org_sport_packs for select
  using (org_id = public.current_org_id());
drop policy if exists org_sport_packs_insert on public.org_sport_packs;
create policy org_sport_packs_insert on public.org_sport_packs for insert
  with check (org_id = public.current_org_id() and public.is_admin());
drop policy if exists org_sport_packs_update on public.org_sport_packs;
create policy org_sport_packs_update on public.org_sport_packs for update
  using (org_id = public.current_org_id() and public.is_admin())
  with check (org_id = public.current_org_id() and public.is_admin());
drop policy if exists org_sport_packs_delete on public.org_sport_packs;
create policy org_sport_packs_delete on public.org_sport_packs for delete
  using (org_id = public.current_org_id() and public.is_admin());
-- Same restrictive guards as every tenant table (20250420091700 §9).
drop policy if exists platform_tenant_isolation on public.org_sport_packs;
create policy platform_tenant_isolation on public.org_sport_packs as restrictive for all
  using (org_id = (select public.current_org_id()))
  with check (org_id = (select public.current_org_id()));
drop policy if exists platform_suspension_guard on public.org_sport_packs;
create policy platform_suspension_guard on public.org_sport_packs as restrictive for all
  using (not coalesce(org_id = any ((select public.suspended_org_ids())::uuid[]), false))
  with check (not coalesce(org_id = any ((select public.suspended_org_ids())::uuid[]), false));
revoke all on public.org_sport_packs from public, anon;
grant select, insert, update, delete on public.org_sport_packs to authenticated;
grant all on public.org_sport_packs to service_role;

-- ---------------------------------------------------------------------------
-- 3. Helpers and RPCs
-- ---------------------------------------------------------------------------
-- Latest active version of a pack (null when none).
create or replace function public.sport_pack_latest_version(p_code text)
returns integer language sql stable set search_path = public as $$
  select max(version) from public.sport_packs where code = p_code and is_active;
$$;

-- Legacy organizations.sport values (signup lists, branding editor) -> pack code.
create or replace function public.sport_pack_code_for_sport(p_sport text)
returns text language sql immutable set search_path = public as $$
  select case lower(btrim(coalesce(p_sport, '')))
    when 'basketball'   then 'basketball'
    when 'football'     then 'football'
    when 'soccer'       then 'football'
    when 'volleyball'   then 'volleyball'
    when 'handball'     then 'handball'
    when 'tennis'       then 'tennis'
    when 'swimming'     then 'swimming'
    when 'athletics'    then 'athletics'
    when 'track'        then 'athletics'
    when 'martial_arts' then 'martial_arts'
    when 'martial-arts' then 'martial_arts'
    when 'gymnastics'   then 'dance_gymnastics'
    when 'dance'        then 'dance_gymnastics'
    when 'multi'        then 'multi_sport'
    when 'multi_sport'  then 'multi_sport'
    when 'school'       then 'multi_sport'
    else null
  end;
$$;

-- Replace the caller's org selection (admins only). Kept codes keep their
-- pinned version; new codes get the latest active version. Upgrades are a
-- separate, explicit step (upgrade_org_sport_pack).
create or replace function public.set_org_sport_packs(p_codes text[], p_primary text default null)
returns jsonb language plpgsql volatile security definer set search_path = public as $$
declare
  v_org     uuid := public.current_org_id();
  v_codes   text[];
  v_primary text;
  v_code    text;
  v_ver     integer;
begin
  if auth.uid() is null or v_org is null or not public.is_admin() then
    raise exception 'NOT_AUTHORIZED' using errcode = 'P0001';
  end if;
  select coalesce(array_agg(distinct lower(btrim(c))), '{}') into v_codes
    from unnest(coalesce(p_codes, '{}'::text[])) c where btrim(coalesce(c, '')) <> '';
  if cardinality(v_codes) < 1 or cardinality(v_codes) > 10 then
    raise exception 'INVALID_SPORT_PACKS' using errcode = 'P0001';
  end if;
  v_primary := lower(btrim(coalesce(p_primary, '')));
  if v_primary = '' then
    v_primary := lower(btrim(p_codes[1]));
  end if;
  if not v_primary = any (v_codes) then
    raise exception 'INVALID_PRIMARY_PACK' using errcode = 'P0001';
  end if;

  -- Serialise concurrent saves for the same org.
  perform pg_advisory_xact_lock(hashtext('set_org_sport_packs:' || v_org::text));

  foreach v_code in array v_codes loop
    if not exists (select 1 from public.org_sport_packs where org_id = v_org and pack_code = v_code) then
      v_ver := public.sport_pack_latest_version(v_code);
      if v_ver is null then
        raise exception 'UNKNOWN_SPORT_PACK' using errcode = 'P0001';
      end if;
    end if;
  end loop;

  delete from public.org_sport_packs where org_id = v_org and not (pack_code = any (v_codes));
  update public.org_sport_packs set is_primary = false where org_id = v_org and is_primary and pack_code <> v_primary;
  foreach v_code in array v_codes loop
    insert into public.org_sport_packs (org_id, pack_code, pack_version, is_primary, created_by)
    values (v_org, v_code, public.sport_pack_latest_version(v_code), v_code = v_primary, auth.uid())
    on conflict (org_id, pack_code) do update set is_primary = excluded.is_primary
      where public.org_sport_packs.is_primary is distinct from excluded.is_primary;
  end loop;

  return jsonb_build_object('org_id', v_org, 'packs', to_jsonb(v_codes), 'primary', v_primary);
end $$;

-- Opt-in upgrade of one pack to its latest active version (admins only).
create or replace function public.upgrade_org_sport_pack(p_code text)
returns integer language plpgsql volatile security definer set search_path = public as $$
declare
  v_org uuid := public.current_org_id();
  v_ver integer;
begin
  if auth.uid() is null or v_org is null or not public.is_admin() then
    raise exception 'NOT_AUTHORIZED' using errcode = 'P0001';
  end if;
  v_ver := public.sport_pack_latest_version(lower(btrim(coalesce(p_code, ''))));
  if v_ver is null then
    raise exception 'UNKNOWN_SPORT_PACK' using errcode = 'P0001';
  end if;
  update public.org_sport_packs set pack_version = v_ver
   where org_id = v_org and pack_code = lower(btrim(p_code)) and pack_version < v_ver;
  return v_ver;
end $$;

-- Public-safe: which pack (code, version) an org's shell uses and its
-- terminology words. Contains no personal or billing data.
create or replace function public.get_public_sport_pack(p_org uuid)
returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
           'code', o.pack_code,
           'version', o.pack_version,
           'terms', coalesce((select jsonb_object_agg(t.term_key, jsonb_build_object('word', t.word_key, 'one', t.one_en, 'other', t.other_en))
                                from public.sport_pack_terms t where t.pack_id = sp.id), '{}'::jsonb))
    from public.org_sport_packs o
    join public.sport_packs sp on sp.code = o.pack_code and sp.version = o.pack_version
   where o.org_id = p_org and o.is_primary
   limit 1;
$$;

revoke all on function public.set_org_sport_packs(text[], text) from public, anon;
revoke all on function public.upgrade_org_sport_pack(text) from public, anon;
revoke all on function public.get_public_sport_pack(uuid) from public;
grant execute on function public.set_org_sport_packs(text[], text) to authenticated, service_role;
grant execute on function public.upgrade_org_sport_pack(text) to authenticated, service_role;
grant execute on function public.get_public_sport_pack(uuid) to anon, authenticated, service_role;
grant execute on function public.sport_pack_latest_version(text) to anon, authenticated, service_role;
grant execute on function public.sport_pack_code_for_sport(text) to anon, authenticated, service_role;

-- ---------------------------------------------------------------------------
-- 4. Seed packs (version 1). Labels: src/messages/*.json -> sportPacks.*,
--    termPresets.*; basketball positions reuse participants.positions.*.
-- ---------------------------------------------------------------------------

-- basketball v1
insert into public.sport_packs (code, version, name_key, description_key, labels, kind, result_format, has_positions, sort_order)
values ('basketball', 1, 'sportPacks.packs.basketball.name', 'sportPacks.packs.basketball.description', jsonb_build_object('en', jsonb_build_object('name', 'Basketball', 'description', 'Positions, box-score stats, games, tournaments, camps and private training.')), 'team', 'score', true, 10)
on conflict (code, version) do nothing;
insert into public.sport_pack_positions (pack_id, key, label_key, labels, sort_order)
select sp.id, v.key, v.label_key, v.labels, v.sort_order
  from public.sport_packs sp, (values
    ('point_guard', 'participants.positions.point_guard', jsonb_build_object('en', 'Point guard'), 1),
    ('shooting_guard', 'participants.positions.shooting_guard', jsonb_build_object('en', 'Shooting guard'), 2),
    ('small_forward', 'participants.positions.small_forward', jsonb_build_object('en', 'Small forward'), 3),
    ('power_forward', 'participants.positions.power_forward', jsonb_build_object('en', 'Power forward'), 4),
    ('center', 'participants.positions.center', jsonb_build_object('en', 'Center'), 5)
  ) as v(key, label_key, labels, sort_order)
 where sp.code = 'basketball' and sp.version = 1
on conflict do nothing;
insert into public.sport_pack_stats (pack_id, key, label_key, labels, value_type, aggregation, unit, sort_order)
select sp.id, v.key, v.label_key, v.labels, v.value_type, v.aggregation, v.unit, v.sort_order
  from public.sport_packs sp, (values
    ('points', 'sportPacks.stats.points', jsonb_build_object('en', 'Points'), 'integer', 'sum', null::text, 1),
    ('rebounds', 'sportPacks.stats.rebounds', jsonb_build_object('en', 'Rebounds'), 'integer', 'sum', null::text, 2),
    ('assists', 'sportPacks.stats.assists', jsonb_build_object('en', 'Assists'), 'integer', 'sum', null::text, 3),
    ('steals', 'sportPacks.stats.steals', jsonb_build_object('en', 'Steals'), 'integer', 'sum', null::text, 4),
    ('blocks', 'sportPacks.stats.blocks', jsonb_build_object('en', 'Blocks'), 'integer', 'sum', null::text, 5),
    ('turnovers', 'sportPacks.stats.turnovers', jsonb_build_object('en', 'Turnovers'), 'integer', 'sum', null::text, 6),
    ('personal_fouls', 'sportPacks.stats.personal_fouls', jsonb_build_object('en', 'Personal fouls'), 'integer', 'sum', null::text, 7),
    ('minutes_played', 'sportPacks.stats.minutes_played', jsonb_build_object('en', 'Minutes played'), 'integer', 'sum', 'min', 8),
    ('field_goals_made', 'sportPacks.stats.field_goals_made', jsonb_build_object('en', 'Field goals made'), 'integer', 'sum', null::text, 9),
    ('field_goals_attempted', 'sportPacks.stats.field_goals_attempted', jsonb_build_object('en', 'Field goals attempted'), 'integer', 'sum', null::text, 10),
    ('three_pointers_made', 'sportPacks.stats.three_pointers_made', jsonb_build_object('en', '3-pointers made'), 'integer', 'sum', null::text, 11),
    ('three_pointers_attempted', 'sportPacks.stats.three_pointers_attempted', jsonb_build_object('en', '3-pointers attempted'), 'integer', 'sum', null::text, 12),
    ('free_throws_made', 'sportPacks.stats.free_throws_made', jsonb_build_object('en', 'Free throws made'), 'integer', 'sum', null::text, 13),
    ('free_throws_attempted', 'sportPacks.stats.free_throws_attempted', jsonb_build_object('en', 'Free throws attempted'), 'integer', 'sum', null::text, 14)
  ) as v(key, label_key, labels, value_type, aggregation, unit, sort_order)
 where sp.code = 'basketball' and sp.version = 1
on conflict do nothing;
insert into public.sport_pack_session_types (pack_id, key, label_key, labels, is_competition, default_duration_min, sort_order)
select sp.id, v.key, v.label_key, v.labels, v.is_competition, v.default_duration_min, v.sort_order
  from public.sport_packs sp, (values
    ('training', 'sportPacks.sessionTypes.training', jsonb_build_object('en', 'Training'), false, 90, 1),
    ('game', 'sportPacks.sessionTypes.game', jsonb_build_object('en', 'Game'), true, 120, 2),
    ('tournament', 'sportPacks.sessionTypes.tournament', jsonb_build_object('en', 'Tournament'), true, 480, 3),
    ('friendly', 'sportPacks.sessionTypes.friendly', jsonb_build_object('en', 'Friendly'), true, 120, 4),
    ('camp', 'sportPacks.sessionTypes.camp', jsonb_build_object('en', 'Camp'), false, 360, 5),
    ('private_lesson', 'sportPacks.sessionTypes.private_lesson', jsonb_build_object('en', 'Private lesson'), false, 60, 6),
    ('conditioning', 'sportPacks.sessionTypes.conditioning', jsonb_build_object('en', 'Strength and conditioning'), false, 60, 7),
    ('video_session', 'sportPacks.sessionTypes.video_session', jsonb_build_object('en', 'Video session'), false, 45, 8)
  ) as v(key, label_key, labels, is_competition, default_duration_min, sort_order)
 where sp.code = 'basketball' and sp.version = 1
on conflict do nothing;
insert into public.sport_pack_rubric_skills (pack_id, key, label_key, labels, category, skill_tag_category, sort_order)
select sp.id, v.key, v.label_key, v.labels, v.category, v.skill_tag_category, v.sort_order
  from public.sport_packs sp, (values
    ('dribbling', 'sportPacks.skills.dribbling', jsonb_build_object('en', 'Dribbling'), 'technical', 'offense', 1),
    ('finishing', 'sportPacks.skills.finishing', jsonb_build_object('en', 'Finishing'), 'technical', 'offense', 2),
    ('shooting', 'sportPacks.skills.shooting', jsonb_build_object('en', 'Shooting'), 'technical', 'offense', 3),
    ('passing', 'sportPacks.skills.passing', jsonb_build_object('en', 'Passing'), 'technical', 'offense', 4),
    ('on_ball_defense', 'sportPacks.skills.on_ball_defense', jsonb_build_object('en', 'On-ball defense'), 'technical', 'defense', 5),
    ('help_defense', 'sportPacks.skills.help_defense', jsonb_build_object('en', 'Help defense'), 'tactical', 'defense', 6),
    ('rebounding', 'sportPacks.skills.rebounding', jsonb_build_object('en', 'Rebounding'), 'technical', 'defense', 7),
    ('transition_defense', 'sportPacks.skills.transition_defense', jsonb_build_object('en', 'Transition defense'), 'tactical', 'defense', 8),
    ('effort', 'sportPacks.skills.effort', jsonb_build_object('en', 'Effort'), 'mindset', 'iq_mindset', 9),
    ('communication', 'sportPacks.skills.communication', jsonb_build_object('en', 'Communication'), 'mindset', 'iq_mindset', 10),
    ('spacing', 'sportPacks.skills.spacing', jsonb_build_object('en', 'Spacing'), 'tactical', 'iq_mindset', 11),
    ('composure', 'sportPacks.skills.composure', jsonb_build_object('en', 'Composure'), 'mindset', 'iq_mindset', 12)
  ) as v(key, label_key, labels, category, skill_tag_category, sort_order)
 where sp.code = 'basketball' and sp.version = 1
on conflict do nothing;
insert into public.sport_pack_season_phases (pack_id, key, label_key, labels, start_month, end_month, sort_order)
select sp.id, v.key, v.label_key, v.labels, v.start_month, v.end_month, v.sort_order
  from public.sport_packs sp, (values
    ('preseason', 'sportPacks.phases.preseason', jsonb_build_object('en', 'Pre-season'), 8, 9, 1),
    ('regular_season', 'sportPacks.phases.regular_season', jsonb_build_object('en', 'Regular season'), 10, 3, 2),
    ('playoffs', 'sportPacks.phases.playoffs', jsonb_build_object('en', 'Playoffs'), 4, 5, 3),
    ('off_season', 'sportPacks.phases.off_season', jsonb_build_object('en', 'Off-season'), 6, 6, 4),
    ('summer_camps', 'sportPacks.phases.summer_camps', jsonb_build_object('en', 'Summer camps'), 7, 8, 5)
  ) as v(key, label_key, labels, start_month, end_month, sort_order)
 where sp.code = 'basketball' and sp.version = 1
on conflict do nothing;
insert into public.sport_pack_terms (pack_id, term_key, word_key, one_en, other_en)
select sp.id, v.term_key, v.word_key, v.one_en, v.other_en
  from public.sport_packs sp, (values
    ('group', 'team', 'Team', 'Teams'),
    ('competition', 'game', 'Game', 'Games')
  ) as v(term_key, word_key, one_en, other_en)
 where sp.code = 'basketball' and sp.version = 1
on conflict do nothing;

-- football v1
insert into public.sport_packs (code, version, name_key, description_key, labels, kind, result_format, has_positions, sort_order)
values ('football', 1, 'sportPacks.packs.football.name', 'sportPacks.packs.football.description', jsonb_build_object('en', jsonb_build_object('name', 'Football (soccer)', 'description', 'Positions, goals and cards, matches, autumn and spring rounds.')), 'team', 'score', true, 20)
on conflict (code, version) do nothing;
insert into public.sport_pack_positions (pack_id, key, label_key, labels, sort_order)
select sp.id, v.key, v.label_key, v.labels, v.sort_order
  from public.sport_packs sp, (values
    ('goalkeeper', 'sportPacks.positions.football.goalkeeper', jsonb_build_object('en', 'Goalkeeper'), 1),
    ('center_back', 'sportPacks.positions.football.center_back', jsonb_build_object('en', 'Center back'), 2),
    ('full_back', 'sportPacks.positions.football.full_back', jsonb_build_object('en', 'Full back'), 3),
    ('defensive_midfielder', 'sportPacks.positions.football.defensive_midfielder', jsonb_build_object('en', 'Defensive midfielder'), 4),
    ('central_midfielder', 'sportPacks.positions.football.central_midfielder', jsonb_build_object('en', 'Central midfielder'), 5),
    ('attacking_midfielder', 'sportPacks.positions.football.attacking_midfielder', jsonb_build_object('en', 'Attacking midfielder'), 6),
    ('winger', 'sportPacks.positions.football.winger', jsonb_build_object('en', 'Winger'), 7),
    ('striker', 'sportPacks.positions.football.striker', jsonb_build_object('en', 'Striker'), 8)
  ) as v(key, label_key, labels, sort_order)
 where sp.code = 'football' and sp.version = 1
on conflict do nothing;
insert into public.sport_pack_stats (pack_id, key, label_key, labels, value_type, aggregation, unit, sort_order)
select sp.id, v.key, v.label_key, v.labels, v.value_type, v.aggregation, v.unit, v.sort_order
  from public.sport_packs sp, (values
    ('goals', 'sportPacks.stats.goals', jsonb_build_object('en', 'Goals'), 'integer', 'sum', null::text, 1),
    ('assists', 'sportPacks.stats.assists', jsonb_build_object('en', 'Assists'), 'integer', 'sum', null::text, 2),
    ('shots', 'sportPacks.stats.shots', jsonb_build_object('en', 'Shots'), 'integer', 'sum', null::text, 3),
    ('shots_on_target', 'sportPacks.stats.shots_on_target', jsonb_build_object('en', 'Shots on target'), 'integer', 'sum', null::text, 4),
    ('minutes_played', 'sportPacks.stats.minutes_played', jsonb_build_object('en', 'Minutes played'), 'integer', 'sum', 'min', 5),
    ('yellow_cards', 'sportPacks.stats.yellow_cards', jsonb_build_object('en', 'Yellow cards'), 'integer', 'sum', null::text, 6),
    ('red_cards', 'sportPacks.stats.red_cards', jsonb_build_object('en', 'Red cards'), 'integer', 'sum', null::text, 7),
    ('saves', 'sportPacks.stats.saves', jsonb_build_object('en', 'Saves'), 'integer', 'sum', null::text, 8),
    ('clean_sheets', 'sportPacks.stats.clean_sheets', jsonb_build_object('en', 'Clean sheets'), 'integer', 'sum', null::text, 9)
  ) as v(key, label_key, labels, value_type, aggregation, unit, sort_order)
 where sp.code = 'football' and sp.version = 1
on conflict do nothing;
insert into public.sport_pack_session_types (pack_id, key, label_key, labels, is_competition, default_duration_min, sort_order)
select sp.id, v.key, v.label_key, v.labels, v.is_competition, v.default_duration_min, v.sort_order
  from public.sport_packs sp, (values
    ('training', 'sportPacks.sessionTypes.training', jsonb_build_object('en', 'Training'), false, 90, 1),
    ('match', 'sportPacks.sessionTypes.match', jsonb_build_object('en', 'Match'), true, 120, 2),
    ('tournament', 'sportPacks.sessionTypes.tournament', jsonb_build_object('en', 'Tournament'), true, 480, 3),
    ('friendly', 'sportPacks.sessionTypes.friendly', jsonb_build_object('en', 'Friendly'), true, 120, 4),
    ('camp', 'sportPacks.sessionTypes.camp', jsonb_build_object('en', 'Camp'), false, 360, 5),
    ('conditioning', 'sportPacks.sessionTypes.conditioning', jsonb_build_object('en', 'Strength and conditioning'), false, 60, 6),
    ('video_session', 'sportPacks.sessionTypes.video_session', jsonb_build_object('en', 'Video session'), false, 45, 7)
  ) as v(key, label_key, labels, is_competition, default_duration_min, sort_order)
 where sp.code = 'football' and sp.version = 1
on conflict do nothing;
insert into public.sport_pack_rubric_skills (pack_id, key, label_key, labels, category, skill_tag_category, sort_order)
select sp.id, v.key, v.label_key, v.labels, v.category, v.skill_tag_category, v.sort_order
  from public.sport_packs sp, (values
    ('first_touch', 'sportPacks.skills.first_touch', jsonb_build_object('en', 'First touch'), 'technical', 'offense', 1),
    ('passing', 'sportPacks.skills.passing', jsonb_build_object('en', 'Passing'), 'technical', 'offense', 2),
    ('finishing', 'sportPacks.skills.finishing', jsonb_build_object('en', 'Finishing'), 'technical', 'offense', 3),
    ('one_v_one', 'sportPacks.skills.one_v_one', jsonb_build_object('en', '1v1 play'), 'technical', 'offense', 4),
    ('defense', 'sportPacks.skills.defense', jsonb_build_object('en', 'Defense'), 'tactical', 'defense', 5),
    ('positioning', 'sportPacks.skills.positioning', jsonb_build_object('en', 'Positioning'), 'tactical', 'defense', 6),
    ('decision_making', 'sportPacks.skills.decision_making', jsonb_build_object('en', 'Decision-making'), 'tactical', 'iq_mindset', 7),
    ('speed', 'sportPacks.skills.speed', jsonb_build_object('en', 'Speed'), 'physical', null::text, 8),
    ('endurance', 'sportPacks.skills.endurance', jsonb_build_object('en', 'Endurance'), 'physical', null::text, 9),
    ('teamwork', 'sportPacks.skills.teamwork', jsonb_build_object('en', 'Teamwork'), 'mindset', 'iq_mindset', 10)
  ) as v(key, label_key, labels, category, skill_tag_category, sort_order)
 where sp.code = 'football' and sp.version = 1
on conflict do nothing;
insert into public.sport_pack_season_phases (pack_id, key, label_key, labels, start_month, end_month, sort_order)
select sp.id, v.key, v.label_key, v.labels, v.start_month, v.end_month, v.sort_order
  from public.sport_packs sp, (values
    ('preseason', 'sportPacks.phases.preseason', jsonb_build_object('en', 'Pre-season'), 7, 7, 1),
    ('first_round', 'sportPacks.phases.first_round', jsonb_build_object('en', 'First half of the season'), 8, 11, 2),
    ('winter_break', 'sportPacks.phases.winter_break', jsonb_build_object('en', 'Winter break'), 12, 2, 3),
    ('second_round', 'sportPacks.phases.second_round', jsonb_build_object('en', 'Second half of the season'), 3, 6, 4),
    ('summer_camps', 'sportPacks.phases.summer_camps', jsonb_build_object('en', 'Summer camps'), 7, 8, 5)
  ) as v(key, label_key, labels, start_month, end_month, sort_order)
 where sp.code = 'football' and sp.version = 1
on conflict do nothing;
insert into public.sport_pack_terms (pack_id, term_key, word_key, one_en, other_en)
select sp.id, v.term_key, v.word_key, v.one_en, v.other_en
  from public.sport_packs sp, (values
    ('athlete', 'player', 'Player', 'Players'),
    ('program', 'team', 'Team', 'Teams'),
    ('group', 'team', 'Team', 'Teams'),
    ('competition', 'match', 'Match', 'Matches')
  ) as v(term_key, word_key, one_en, other_en)
 where sp.code = 'football' and sp.version = 1
on conflict do nothing;

-- volleyball v1
insert into public.sport_packs (code, version, name_key, description_key, labels, kind, result_format, has_positions, sort_order)
values ('volleyball', 1, 'sportPacks.packs.volleyball.name', 'sportPacks.packs.volleyball.description', jsonb_build_object('en', jsonb_build_object('name', 'Volleyball', 'description', 'Positions including libero, set-based matches, indoor and beach seasons.')), 'team', 'sets', true, 30)
on conflict (code, version) do nothing;
insert into public.sport_pack_positions (pack_id, key, label_key, labels, sort_order)
select sp.id, v.key, v.label_key, v.labels, v.sort_order
  from public.sport_packs sp, (values
    ('setter', 'sportPacks.positions.volleyball.setter', jsonb_build_object('en', 'Setter'), 1),
    ('outside_hitter', 'sportPacks.positions.volleyball.outside_hitter', jsonb_build_object('en', 'Outside hitter'), 2),
    ('opposite', 'sportPacks.positions.volleyball.opposite', jsonb_build_object('en', 'Opposite'), 3),
    ('middle_blocker', 'sportPacks.positions.volleyball.middle_blocker', jsonb_build_object('en', 'Middle blocker'), 4),
    ('libero', 'sportPacks.positions.volleyball.libero', jsonb_build_object('en', 'Libero'), 5)
  ) as v(key, label_key, labels, sort_order)
 where sp.code = 'volleyball' and sp.version = 1
on conflict do nothing;
insert into public.sport_pack_stats (pack_id, key, label_key, labels, value_type, aggregation, unit, sort_order)
select sp.id, v.key, v.label_key, v.labels, v.value_type, v.aggregation, v.unit, v.sort_order
  from public.sport_packs sp, (values
    ('attack_points', 'sportPacks.stats.attack_points', jsonb_build_object('en', 'Attack points'), 'integer', 'sum', null::text, 1),
    ('aces', 'sportPacks.stats.aces', jsonb_build_object('en', 'Aces'), 'integer', 'sum', null::text, 2),
    ('block_points', 'sportPacks.stats.block_points', jsonb_build_object('en', 'Block points'), 'integer', 'sum', null::text, 3),
    ('digs', 'sportPacks.stats.digs', jsonb_build_object('en', 'Digs'), 'integer', 'sum', null::text, 4),
    ('good_receptions', 'sportPacks.stats.good_receptions', jsonb_build_object('en', 'Good receptions'), 'integer', 'sum', null::text, 5),
    ('service_errors', 'sportPacks.stats.service_errors', jsonb_build_object('en', 'Service errors'), 'integer', 'sum', null::text, 6),
    ('sets_played', 'sportPacks.stats.sets_played', jsonb_build_object('en', 'Sets played'), 'integer', 'sum', null::text, 7)
  ) as v(key, label_key, labels, value_type, aggregation, unit, sort_order)
 where sp.code = 'volleyball' and sp.version = 1
on conflict do nothing;
insert into public.sport_pack_session_types (pack_id, key, label_key, labels, is_competition, default_duration_min, sort_order)
select sp.id, v.key, v.label_key, v.labels, v.is_competition, v.default_duration_min, v.sort_order
  from public.sport_packs sp, (values
    ('training', 'sportPacks.sessionTypes.training', jsonb_build_object('en', 'Training'), false, 90, 1),
    ('match', 'sportPacks.sessionTypes.match', jsonb_build_object('en', 'Match'), true, 120, 2),
    ('tournament', 'sportPacks.sessionTypes.tournament', jsonb_build_object('en', 'Tournament'), true, 480, 3),
    ('friendly', 'sportPacks.sessionTypes.friendly', jsonb_build_object('en', 'Friendly'), true, 120, 4),
    ('camp', 'sportPacks.sessionTypes.camp', jsonb_build_object('en', 'Camp'), false, 360, 5),
    ('conditioning', 'sportPacks.sessionTypes.conditioning', jsonb_build_object('en', 'Strength and conditioning'), false, 60, 6)
  ) as v(key, label_key, labels, is_competition, default_duration_min, sort_order)
 where sp.code = 'volleyball' and sp.version = 1
on conflict do nothing;
insert into public.sport_pack_rubric_skills (pack_id, key, label_key, labels, category, skill_tag_category, sort_order)
select sp.id, v.key, v.label_key, v.labels, v.category, v.skill_tag_category, v.sort_order
  from public.sport_packs sp, (values
    ('volley_serve', 'sportPacks.skills.volley_serve', jsonb_build_object('en', 'Serve'), 'technical', 'offense', 1),
    ('reception', 'sportPacks.skills.reception', jsonb_build_object('en', 'Reception'), 'technical', 'defense', 2),
    ('setting', 'sportPacks.skills.setting', jsonb_build_object('en', 'Setting'), 'technical', 'offense', 3),
    ('attack', 'sportPacks.skills.attack', jsonb_build_object('en', 'Attack'), 'technical', 'offense', 4),
    ('block', 'sportPacks.skills.block', jsonb_build_object('en', 'Block'), 'technical', 'defense', 5),
    ('defense', 'sportPacks.skills.defense', jsonb_build_object('en', 'Defense'), 'technical', 'defense', 6),
    ('positioning', 'sportPacks.skills.positioning', jsonb_build_object('en', 'Positioning'), 'tactical', 'iq_mindset', 7),
    ('vertical_jump', 'sportPacks.skills.vertical_jump', jsonb_build_object('en', 'Vertical jump'), 'physical', null::text, 8),
    ('teamwork', 'sportPacks.skills.teamwork', jsonb_build_object('en', 'Teamwork'), 'mindset', 'iq_mindset', 9)
  ) as v(key, label_key, labels, category, skill_tag_category, sort_order)
 where sp.code = 'volleyball' and sp.version = 1
on conflict do nothing;
insert into public.sport_pack_season_phases (pack_id, key, label_key, labels, start_month, end_month, sort_order)
select sp.id, v.key, v.label_key, v.labels, v.start_month, v.end_month, v.sort_order
  from public.sport_packs sp, (values
    ('preseason', 'sportPacks.phases.preseason', jsonb_build_object('en', 'Pre-season'), 8, 9, 1),
    ('regular_season', 'sportPacks.phases.regular_season', jsonb_build_object('en', 'Regular season'), 10, 3, 2),
    ('playoffs', 'sportPacks.phases.playoffs', jsonb_build_object('en', 'Playoffs'), 3, 4, 3),
    ('beach_season', 'sportPacks.phases.beach_season', jsonb_build_object('en', 'Beach season'), 5, 8, 4)
  ) as v(key, label_key, labels, start_month, end_month, sort_order)
 where sp.code = 'volleyball' and sp.version = 1
on conflict do nothing;
insert into public.sport_pack_terms (pack_id, term_key, word_key, one_en, other_en)
select sp.id, v.term_key, v.word_key, v.one_en, v.other_en
  from public.sport_packs sp, (values
    ('athlete', 'player', 'Player', 'Players'),
    ('program', 'team', 'Team', 'Teams'),
    ('group', 'team', 'Team', 'Teams'),
    ('competition', 'match', 'Match', 'Matches')
  ) as v(term_key, word_key, one_en, other_en)
 where sp.code = 'volleyball' and sp.version = 1
on conflict do nothing;

-- handball v1
insert into public.sport_packs (code, version, name_key, description_key, labels, kind, result_format, has_positions, sort_order)
values ('handball', 1, 'sportPacks.packs.handball.name', 'sportPacks.packs.handball.description', jsonb_build_object('en', jsonb_build_object('name', 'Handball', 'description', 'Positions, goals, 7-meter throws and 2-minute suspensions.')), 'team', 'score', true, 40)
on conflict (code, version) do nothing;
insert into public.sport_pack_positions (pack_id, key, label_key, labels, sort_order)
select sp.id, v.key, v.label_key, v.labels, v.sort_order
  from public.sport_packs sp, (values
    ('goalkeeper', 'sportPacks.positions.handball.goalkeeper', jsonb_build_object('en', 'Goalkeeper'), 1),
    ('left_wing', 'sportPacks.positions.handball.left_wing', jsonb_build_object('en', 'Left wing'), 2),
    ('left_back', 'sportPacks.positions.handball.left_back', jsonb_build_object('en', 'Left back'), 3),
    ('center_back', 'sportPacks.positions.handball.center_back', jsonb_build_object('en', 'Center back'), 4),
    ('right_back', 'sportPacks.positions.handball.right_back', jsonb_build_object('en', 'Right back'), 5),
    ('right_wing', 'sportPacks.positions.handball.right_wing', jsonb_build_object('en', 'Right wing'), 6),
    ('pivot', 'sportPacks.positions.handball.pivot', jsonb_build_object('en', 'Line player'), 7)
  ) as v(key, label_key, labels, sort_order)
 where sp.code = 'handball' and sp.version = 1
on conflict do nothing;
insert into public.sport_pack_stats (pack_id, key, label_key, labels, value_type, aggregation, unit, sort_order)
select sp.id, v.key, v.label_key, v.labels, v.value_type, v.aggregation, v.unit, v.sort_order
  from public.sport_packs sp, (values
    ('goals', 'sportPacks.stats.goals', jsonb_build_object('en', 'Goals'), 'integer', 'sum', null::text, 1),
    ('shot_attempts', 'sportPacks.stats.shot_attempts', jsonb_build_object('en', 'Shot attempts'), 'integer', 'sum', null::text, 2),
    ('assists', 'sportPacks.stats.assists', jsonb_build_object('en', 'Assists'), 'integer', 'sum', null::text, 3),
    ('seven_meter_goals', 'sportPacks.stats.seven_meter_goals', jsonb_build_object('en', '7-meter goals'), 'integer', 'sum', null::text, 4),
    ('saves', 'sportPacks.stats.saves', jsonb_build_object('en', 'Saves'), 'integer', 'sum', null::text, 5),
    ('turnovers', 'sportPacks.stats.turnovers', jsonb_build_object('en', 'Turnovers'), 'integer', 'sum', null::text, 6),
    ('two_minute_suspensions', 'sportPacks.stats.two_minute_suspensions', jsonb_build_object('en', '2-minute suspensions'), 'integer', 'sum', null::text, 7),
    ('minutes_played', 'sportPacks.stats.minutes_played', jsonb_build_object('en', 'Minutes played'), 'integer', 'sum', 'min', 8)
  ) as v(key, label_key, labels, value_type, aggregation, unit, sort_order)
 where sp.code = 'handball' and sp.version = 1
on conflict do nothing;
insert into public.sport_pack_session_types (pack_id, key, label_key, labels, is_competition, default_duration_min, sort_order)
select sp.id, v.key, v.label_key, v.labels, v.is_competition, v.default_duration_min, v.sort_order
  from public.sport_packs sp, (values
    ('training', 'sportPacks.sessionTypes.training', jsonb_build_object('en', 'Training'), false, 90, 1),
    ('match', 'sportPacks.sessionTypes.match', jsonb_build_object('en', 'Match'), true, 120, 2),
    ('tournament', 'sportPacks.sessionTypes.tournament', jsonb_build_object('en', 'Tournament'), true, 480, 3),
    ('friendly', 'sportPacks.sessionTypes.friendly', jsonb_build_object('en', 'Friendly'), true, 120, 4),
    ('camp', 'sportPacks.sessionTypes.camp', jsonb_build_object('en', 'Camp'), false, 360, 5),
    ('conditioning', 'sportPacks.sessionTypes.conditioning', jsonb_build_object('en', 'Strength and conditioning'), false, 60, 6),
    ('video_session', 'sportPacks.sessionTypes.video_session', jsonb_build_object('en', 'Video session'), false, 45, 7)
  ) as v(key, label_key, labels, is_competition, default_duration_min, sort_order)
 where sp.code = 'handball' and sp.version = 1
on conflict do nothing;
insert into public.sport_pack_rubric_skills (pack_id, key, label_key, labels, category, skill_tag_category, sort_order)
select sp.id, v.key, v.label_key, v.labels, v.category, v.skill_tag_category, v.sort_order
  from public.sport_packs sp, (values
    ('throwing_technique', 'sportPacks.skills.throwing_technique', jsonb_build_object('en', 'Throwing technique'), 'technical', 'offense', 1),
    ('passing', 'sportPacks.skills.passing', jsonb_build_object('en', 'Passing'), 'technical', 'offense', 2),
    ('one_v_one', 'sportPacks.skills.one_v_one', jsonb_build_object('en', '1v1 play'), 'technical', 'offense', 3),
    ('defense', 'sportPacks.skills.defense', jsonb_build_object('en', 'Defense'), 'tactical', 'defense', 4),
    ('positioning', 'sportPacks.skills.positioning', jsonb_build_object('en', 'Positioning'), 'tactical', 'defense', 5),
    ('decision_making', 'sportPacks.skills.decision_making', jsonb_build_object('en', 'Decision-making'), 'tactical', 'iq_mindset', 6),
    ('speed', 'sportPacks.skills.speed', jsonb_build_object('en', 'Speed'), 'physical', null::text, 7),
    ('strength', 'sportPacks.skills.strength', jsonb_build_object('en', 'Strength'), 'physical', null::text, 8),
    ('teamwork', 'sportPacks.skills.teamwork', jsonb_build_object('en', 'Teamwork'), 'mindset', 'iq_mindset', 9)
  ) as v(key, label_key, labels, category, skill_tag_category, sort_order)
 where sp.code = 'handball' and sp.version = 1
on conflict do nothing;
insert into public.sport_pack_season_phases (pack_id, key, label_key, labels, start_month, end_month, sort_order)
select sp.id, v.key, v.label_key, v.labels, v.start_month, v.end_month, v.sort_order
  from public.sport_packs sp, (values
    ('preseason', 'sportPacks.phases.preseason', jsonb_build_object('en', 'Pre-season'), 7, 8, 1),
    ('first_round', 'sportPacks.phases.first_round', jsonb_build_object('en', 'First half of the season'), 9, 12, 2),
    ('second_round', 'sportPacks.phases.second_round', jsonb_build_object('en', 'Second half of the season'), 1, 5, 3),
    ('off_season', 'sportPacks.phases.off_season', jsonb_build_object('en', 'Off-season'), 6, 6, 4)
  ) as v(key, label_key, labels, start_month, end_month, sort_order)
 where sp.code = 'handball' and sp.version = 1
on conflict do nothing;
insert into public.sport_pack_terms (pack_id, term_key, word_key, one_en, other_en)
select sp.id, v.term_key, v.word_key, v.one_en, v.other_en
  from public.sport_packs sp, (values
    ('athlete', 'player', 'Player', 'Players'),
    ('program', 'team', 'Team', 'Teams'),
    ('group', 'team', 'Team', 'Teams'),
    ('competition', 'match', 'Match', 'Matches')
  ) as v(term_key, word_key, one_en, other_en)
 where sp.code = 'handball' and sp.version = 1
on conflict do nothing;

-- tennis v1
insert into public.sport_packs (code, version, name_key, description_key, labels, kind, result_format, has_positions, sort_order)
values ('tennis', 1, 'sportPacks.packs.tennis.name', 'sportPacks.packs.tennis.description', jsonb_build_object('en', jsonb_build_object('name', 'Tennis', 'description', 'Individual sport: lessons, matches in sets, red-orange-green stages.')), 'individual', 'sets', false, 50)
on conflict (code, version) do nothing;
insert into public.sport_pack_stats (pack_id, key, label_key, labels, value_type, aggregation, unit, sort_order)
select sp.id, v.key, v.label_key, v.labels, v.value_type, v.aggregation, v.unit, v.sort_order
  from public.sport_packs sp, (values
    ('sets_won', 'sportPacks.stats.sets_won', jsonb_build_object('en', 'Sets won'), 'integer', 'sum', null::text, 1),
    ('games_won', 'sportPacks.stats.games_won', jsonb_build_object('en', 'Games won'), 'integer', 'sum', null::text, 2),
    ('aces', 'sportPacks.stats.aces', jsonb_build_object('en', 'Aces'), 'integer', 'sum', null::text, 3),
    ('double_faults', 'sportPacks.stats.double_faults', jsonb_build_object('en', 'Double faults'), 'integer', 'sum', null::text, 4),
    ('first_serve_pct', 'sportPacks.stats.first_serve_pct', jsonb_build_object('en', 'First serves in (%)'), 'percentage', 'avg', '%', 5),
    ('winners', 'sportPacks.stats.winners', jsonb_build_object('en', 'Winners'), 'integer', 'sum', null::text, 6),
    ('unforced_errors', 'sportPacks.stats.unforced_errors', jsonb_build_object('en', 'Unforced errors'), 'integer', 'sum', null::text, 7),
    ('break_points_won', 'sportPacks.stats.break_points_won', jsonb_build_object('en', 'Break points won'), 'integer', 'sum', null::text, 8)
  ) as v(key, label_key, labels, value_type, aggregation, unit, sort_order)
 where sp.code = 'tennis' and sp.version = 1
on conflict do nothing;
insert into public.sport_pack_session_types (pack_id, key, label_key, labels, is_competition, default_duration_min, sort_order)
select sp.id, v.key, v.label_key, v.labels, v.is_competition, v.default_duration_min, v.sort_order
  from public.sport_packs sp, (values
    ('group_lesson', 'sportPacks.sessionTypes.group_lesson', jsonb_build_object('en', 'Group lesson'), false, 60, 1),
    ('private_lesson', 'sportPacks.sessionTypes.private_lesson', jsonb_build_object('en', 'Private lesson'), false, 60, 2),
    ('match', 'sportPacks.sessionTypes.match', jsonb_build_object('en', 'Match'), true, 120, 3),
    ('tournament', 'sportPacks.sessionTypes.tournament', jsonb_build_object('en', 'Tournament'), true, 480, 4),
    ('camp', 'sportPacks.sessionTypes.camp', jsonb_build_object('en', 'Camp'), false, 360, 5),
    ('conditioning', 'sportPacks.sessionTypes.conditioning', jsonb_build_object('en', 'Strength and conditioning'), false, 60, 6)
  ) as v(key, label_key, labels, is_competition, default_duration_min, sort_order)
 where sp.code = 'tennis' and sp.version = 1
on conflict do nothing;
insert into public.sport_pack_rubric_skills (pack_id, key, label_key, labels, category, skill_tag_category, sort_order)
select sp.id, v.key, v.label_key, v.labels, v.category, v.skill_tag_category, v.sort_order
  from public.sport_packs sp, (values
    ('forehand', 'sportPacks.skills.forehand', jsonb_build_object('en', 'Forehand'), 'technical', null::text, 1),
    ('backhand', 'sportPacks.skills.backhand', jsonb_build_object('en', 'Backhand'), 'technical', null::text, 2),
    ('tennis_serve', 'sportPacks.skills.tennis_serve', jsonb_build_object('en', 'Serve'), 'technical', null::text, 3),
    ('return', 'sportPacks.skills.return', jsonb_build_object('en', 'Return of serve'), 'technical', null::text, 4),
    ('net_play', 'sportPacks.skills.net_play', jsonb_build_object('en', 'Net play'), 'technical', null::text, 5),
    ('footwork', 'sportPacks.skills.footwork', jsonb_build_object('en', 'Footwork'), 'physical', null::text, 6),
    ('decision_making', 'sportPacks.skills.decision_making', jsonb_build_object('en', 'Decision-making'), 'tactical', null::text, 7),
    ('endurance', 'sportPacks.skills.endurance', jsonb_build_object('en', 'Endurance'), 'physical', null::text, 8),
    ('focus', 'sportPacks.skills.focus', jsonb_build_object('en', 'Focus under pressure'), 'mindset', null::text, 9)
  ) as v(key, label_key, labels, category, skill_tag_category, sort_order)
 where sp.code = 'tennis' and sp.version = 1
on conflict do nothing;
insert into public.sport_pack_season_phases (pack_id, key, label_key, labels, start_month, end_month, sort_order)
select sp.id, v.key, v.label_key, v.labels, v.start_month, v.end_month, v.sort_order
  from public.sport_packs sp, (values
    ('indoor_season', 'sportPacks.phases.indoor_season', jsonb_build_object('en', 'Indoor season'), 10, 4, 1),
    ('outdoor_season', 'sportPacks.phases.outdoor_season', jsonb_build_object('en', 'Outdoor season'), 4, 9, 2),
    ('summer_camps', 'sportPacks.phases.summer_camps', jsonb_build_object('en', 'Summer camps'), 7, 8, 3)
  ) as v(key, label_key, labels, start_month, end_month, sort_order)
 where sp.code = 'tennis' and sp.version = 1
on conflict do nothing;
insert into public.sport_pack_events (pack_id, key, label_key, labels, measure, distance_m, sort_order)
select sp.id, v.key, v.label_key, v.labels, v.measure, v.distance_m, v.sort_order
  from public.sport_packs sp, (values
    ('singles', 'sportPacks.events.singles', jsonb_build_object('en', 'Singles'), 'sets', null::integer, 1),
    ('doubles', 'sportPacks.events.doubles', jsonb_build_object('en', 'Doubles'), 'sets', null::integer, 2),
    ('mixed_doubles', 'sportPacks.events.mixed_doubles', jsonb_build_object('en', 'Mixed doubles'), 'sets', null::integer, 3)
  ) as v(key, label_key, labels, measure, distance_m, sort_order)
 where sp.code = 'tennis' and sp.version = 1
on conflict do nothing;
insert into public.sport_pack_levels (pack_id, key, label_key, labels, sort_order)
select sp.id, v.key, v.label_key, v.labels, v.sort_order
  from public.sport_packs sp, (values
    ('red_stage', 'sportPacks.levels.red_stage', jsonb_build_object('en', 'Red stage'), 1),
    ('orange_stage', 'sportPacks.levels.orange_stage', jsonb_build_object('en', 'Orange stage'), 2),
    ('green_stage', 'sportPacks.levels.green_stage', jsonb_build_object('en', 'Green stage'), 3),
    ('yellow_ball', 'sportPacks.levels.yellow_ball', jsonb_build_object('en', 'Full court (yellow ball)'), 4)
  ) as v(key, label_key, labels, sort_order)
 where sp.code = 'tennis' and sp.version = 1
on conflict do nothing;
insert into public.sport_pack_terms (pack_id, term_key, word_key, one_en, other_en)
select sp.id, v.term_key, v.word_key, v.one_en, v.other_en
  from public.sport_packs sp, (values
    ('athlete', 'player', 'Player', 'Players'),
    ('session', 'lesson', 'Lesson', 'Lessons'),
    ('group', 'squad', 'Squad', 'Squads'),
    ('competition', 'match', 'Match', 'Matches')
  ) as v(term_key, word_key, one_en, other_en)
 where sp.code = 'tennis' and sp.version = 1
on conflict do nothing;

-- swimming v1
insert into public.sport_packs (code, version, name_key, description_key, labels, kind, result_format, has_positions, sort_order)
values ('swimming', 1, 'sportPacks.packs.swimming.name', 'sportPacks.packs.swimming.description', jsonb_build_object('en', jsonb_build_object('name', 'Swimming', 'description', 'Individual sport: events and times, meets, short- and long-course seasons.')), 'individual', 'time', false, 60)
on conflict (code, version) do nothing;
insert into public.sport_pack_stats (pack_id, key, label_key, labels, value_type, aggregation, unit, sort_order)
select sp.id, v.key, v.label_key, v.labels, v.value_type, v.aggregation, v.unit, v.sort_order
  from public.sport_packs sp, (values
    ('race_time', 'sportPacks.stats.race_time', jsonb_build_object('en', 'Time'), 'duration', 'min', 's', 1),
    ('reaction_time', 'sportPacks.stats.reaction_time', jsonb_build_object('en', 'Reaction time'), 'duration', 'min', 's', 2),
    ('split_50', 'sportPacks.stats.split_50', jsonb_build_object('en', '50 m split'), 'duration', 'last', 's', 3),
    ('stroke_rate', 'sportPacks.stats.stroke_rate', jsonb_build_object('en', 'Stroke rate (per minute)'), 'decimal', 'avg', '/min', 4),
    ('aquatics_points', 'sportPacks.stats.aquatics_points', jsonb_build_object('en', 'World Aquatics points'), 'integer', 'max', null::text, 5)
  ) as v(key, label_key, labels, value_type, aggregation, unit, sort_order)
 where sp.code = 'swimming' and sp.version = 1
on conflict do nothing;
insert into public.sport_pack_session_types (pack_id, key, label_key, labels, is_competition, default_duration_min, sort_order)
select sp.id, v.key, v.label_key, v.labels, v.is_competition, v.default_duration_min, v.sort_order
  from public.sport_packs sp, (values
    ('training', 'sportPacks.sessionTypes.training', jsonb_build_object('en', 'Training'), false, 90, 1),
    ('dryland', 'sportPacks.sessionTypes.dryland', jsonb_build_object('en', 'Dryland training'), false, 45, 2),
    ('meet', 'sportPacks.sessionTypes.meet', jsonb_build_object('en', 'Meet'), true, 360, 3),
    ('time_trial', 'sportPacks.sessionTypes.time_trial', jsonb_build_object('en', 'Time trial'), false, 90, 4),
    ('camp', 'sportPacks.sessionTypes.camp', jsonb_build_object('en', 'Camp'), false, 360, 5)
  ) as v(key, label_key, labels, is_competition, default_duration_min, sort_order)
 where sp.code = 'swimming' and sp.version = 1
on conflict do nothing;
insert into public.sport_pack_rubric_skills (pack_id, key, label_key, labels, category, skill_tag_category, sort_order)
select sp.id, v.key, v.label_key, v.labels, v.category, v.skill_tag_category, v.sort_order
  from public.sport_packs sp, (values
    ('freestyle', 'sportPacks.skills.freestyle', jsonb_build_object('en', 'Freestyle'), 'technical', null::text, 1),
    ('backstroke', 'sportPacks.skills.backstroke', jsonb_build_object('en', 'Backstroke'), 'technical', null::text, 2),
    ('breaststroke', 'sportPacks.skills.breaststroke', jsonb_build_object('en', 'Breaststroke'), 'technical', null::text, 3),
    ('butterfly', 'sportPacks.skills.butterfly', jsonb_build_object('en', 'Butterfly'), 'technical', null::text, 4),
    ('starts', 'sportPacks.skills.starts', jsonb_build_object('en', 'Starts'), 'technical', null::text, 5),
    ('turns', 'sportPacks.skills.turns', jsonb_build_object('en', 'Turns'), 'technical', null::text, 6),
    ('endurance', 'sportPacks.skills.endurance', jsonb_build_object('en', 'Endurance'), 'physical', null::text, 7),
    ('coachability', 'sportPacks.skills.coachability', jsonb_build_object('en', 'Coachability'), 'mindset', null::text, 8)
  ) as v(key, label_key, labels, category, skill_tag_category, sort_order)
 where sp.code = 'swimming' and sp.version = 1
on conflict do nothing;
insert into public.sport_pack_season_phases (pack_id, key, label_key, labels, start_month, end_month, sort_order)
select sp.id, v.key, v.label_key, v.labels, v.start_month, v.end_month, v.sort_order
  from public.sport_packs sp, (values
    ('short_course', 'sportPacks.phases.short_course', jsonb_build_object('en', 'Short-course season (25 m)'), 9, 3, 1),
    ('long_course', 'sportPacks.phases.long_course', jsonb_build_object('en', 'Long-course season (50 m)'), 4, 8, 2)
  ) as v(key, label_key, labels, start_month, end_month, sort_order)
 where sp.code = 'swimming' and sp.version = 1
on conflict do nothing;
insert into public.sport_pack_events (pack_id, key, label_key, labels, measure, distance_m, sort_order)
select sp.id, v.key, v.label_key, v.labels, v.measure, v.distance_m, v.sort_order
  from public.sport_packs sp, (values
    ('free_50', 'sportPacks.events.free_50', jsonb_build_object('en', '50 m freestyle'), 'time', 50, 1),
    ('free_100', 'sportPacks.events.free_100', jsonb_build_object('en', '100 m freestyle'), 'time', 100, 2),
    ('free_200', 'sportPacks.events.free_200', jsonb_build_object('en', '200 m freestyle'), 'time', 200, 3),
    ('free_400', 'sportPacks.events.free_400', jsonb_build_object('en', '400 m freestyle'), 'time', 400, 4),
    ('free_800', 'sportPacks.events.free_800', jsonb_build_object('en', '800 m freestyle'), 'time', 800, 5),
    ('free_1500', 'sportPacks.events.free_1500', jsonb_build_object('en', '1500 m freestyle'), 'time', 1500, 6),
    ('back_50', 'sportPacks.events.back_50', jsonb_build_object('en', '50 m backstroke'), 'time', 50, 7),
    ('back_100', 'sportPacks.events.back_100', jsonb_build_object('en', '100 m backstroke'), 'time', 100, 8),
    ('back_200', 'sportPacks.events.back_200', jsonb_build_object('en', '200 m backstroke'), 'time', 200, 9),
    ('breast_50', 'sportPacks.events.breast_50', jsonb_build_object('en', '50 m breaststroke'), 'time', 50, 10),
    ('breast_100', 'sportPacks.events.breast_100', jsonb_build_object('en', '100 m breaststroke'), 'time', 100, 11),
    ('breast_200', 'sportPacks.events.breast_200', jsonb_build_object('en', '200 m breaststroke'), 'time', 200, 12),
    ('fly_50', 'sportPacks.events.fly_50', jsonb_build_object('en', '50 m butterfly'), 'time', 50, 13),
    ('fly_100', 'sportPacks.events.fly_100', jsonb_build_object('en', '100 m butterfly'), 'time', 100, 14),
    ('fly_200', 'sportPacks.events.fly_200', jsonb_build_object('en', '200 m butterfly'), 'time', 200, 15),
    ('im_200', 'sportPacks.events.im_200', jsonb_build_object('en', '200 m individual medley'), 'time', 200, 16),
    ('im_400', 'sportPacks.events.im_400', jsonb_build_object('en', '400 m individual medley'), 'time', 400, 17)
  ) as v(key, label_key, labels, measure, distance_m, sort_order)
 where sp.code = 'swimming' and sp.version = 1
on conflict do nothing;
insert into public.sport_pack_levels (pack_id, key, label_key, labels, sort_order)
select sp.id, v.key, v.label_key, v.labels, v.sort_order
  from public.sport_packs sp, (values
    ('water_confidence', 'sportPacks.levels.water_confidence', jsonb_build_object('en', 'Water confidence'), 1),
    ('learn_to_swim', 'sportPacks.levels.learn_to_swim', jsonb_build_object('en', 'Learn to swim'), 2),
    ('stroke_development', 'sportPacks.levels.stroke_development', jsonb_build_object('en', 'Stroke development'), 3),
    ('competitive_squad', 'sportPacks.levels.competitive_squad', jsonb_build_object('en', 'Competitive squad'), 4)
  ) as v(key, label_key, labels, sort_order)
 where sp.code = 'swimming' and sp.version = 1
on conflict do nothing;
insert into public.sport_pack_terms (pack_id, term_key, word_key, one_en, other_en)
select sp.id, v.term_key, v.word_key, v.one_en, v.other_en
  from public.sport_packs sp, (values
    ('athlete', 'swimmer', 'Swimmer', 'Swimmers'),
    ('program', 'squad', 'Squad', 'Squads'),
    ('group', 'squad', 'Squad', 'Squads'),
    ('competition', 'meet', 'Meet', 'Meets')
  ) as v(term_key, word_key, one_en, other_en)
 where sp.code = 'swimming' and sp.version = 1
on conflict do nothing;

-- athletics v1
insert into public.sport_packs (code, version, name_key, description_key, labels, kind, result_format, has_positions, sort_order)
values ('athletics', 1, 'sportPacks.packs.athletics.name', 'sportPacks.packs.athletics.description', jsonb_build_object('en', jsonb_build_object('name', 'Athletics (track and field)', 'description', 'Running, jumping and throwing events with times and marks, indoor and outdoor seasons.')), 'individual', 'mark', false, 70)
on conflict (code, version) do nothing;
insert into public.sport_pack_stats (pack_id, key, label_key, labels, value_type, aggregation, unit, sort_order)
select sp.id, v.key, v.label_key, v.labels, v.value_type, v.aggregation, v.unit, v.sort_order
  from public.sport_packs sp, (values
    ('race_time', 'sportPacks.stats.race_time', jsonb_build_object('en', 'Time'), 'duration', 'min', 's', 1),
    ('field_mark', 'sportPacks.stats.field_mark', jsonb_build_object('en', 'Distance or height'), 'distance', 'max', 'm', 2),
    ('reaction_time', 'sportPacks.stats.reaction_time', jsonb_build_object('en', 'Reaction time'), 'duration', 'min', 's', 3),
    ('wind', 'sportPacks.stats.wind', jsonb_build_object('en', 'Wind reading (m/s)'), 'decimal', 'last', 'm/s', 4),
    ('combined_points', 'sportPacks.stats.combined_points', jsonb_build_object('en', 'Combined-event points'), 'integer', 'max', null::text, 5)
  ) as v(key, label_key, labels, value_type, aggregation, unit, sort_order)
 where sp.code = 'athletics' and sp.version = 1
on conflict do nothing;
insert into public.sport_pack_session_types (pack_id, key, label_key, labels, is_competition, default_duration_min, sort_order)
select sp.id, v.key, v.label_key, v.labels, v.is_competition, v.default_duration_min, v.sort_order
  from public.sport_packs sp, (values
    ('training', 'sportPacks.sessionTypes.training', jsonb_build_object('en', 'Training'), false, 90, 1),
    ('meet', 'sportPacks.sessionTypes.meet', jsonb_build_object('en', 'Meet'), true, 360, 2),
    ('time_trial', 'sportPacks.sessionTypes.time_trial', jsonb_build_object('en', 'Time trial'), false, 90, 3),
    ('camp', 'sportPacks.sessionTypes.camp', jsonb_build_object('en', 'Camp'), false, 360, 4),
    ('conditioning', 'sportPacks.sessionTypes.conditioning', jsonb_build_object('en', 'Strength and conditioning'), false, 60, 5)
  ) as v(key, label_key, labels, is_competition, default_duration_min, sort_order)
 where sp.code = 'athletics' and sp.version = 1
on conflict do nothing;
insert into public.sport_pack_rubric_skills (pack_id, key, label_key, labels, category, skill_tag_category, sort_order)
select sp.id, v.key, v.label_key, v.labels, v.category, v.skill_tag_category, v.sort_order
  from public.sport_packs sp, (values
    ('sprint_technique', 'sportPacks.skills.sprint_technique', jsonb_build_object('en', 'Sprint technique'), 'technical', null::text, 1),
    ('block_starts', 'sportPacks.skills.block_starts', jsonb_build_object('en', 'Block starts'), 'technical', null::text, 2),
    ('hurdles', 'sportPacks.skills.hurdles', jsonb_build_object('en', 'Hurdles'), 'technical', null::text, 3),
    ('jumping', 'sportPacks.skills.jumping', jsonb_build_object('en', 'Jumps'), 'technical', null::text, 4),
    ('throwing_events', 'sportPacks.skills.throwing_events', jsonb_build_object('en', 'Throws'), 'technical', null::text, 5),
    ('speed', 'sportPacks.skills.speed', jsonb_build_object('en', 'Speed'), 'physical', null::text, 6),
    ('endurance', 'sportPacks.skills.endurance', jsonb_build_object('en', 'Endurance'), 'physical', null::text, 7),
    ('strength', 'sportPacks.skills.strength', jsonb_build_object('en', 'Strength'), 'physical', null::text, 8),
    ('coachability', 'sportPacks.skills.coachability', jsonb_build_object('en', 'Coachability'), 'mindset', null::text, 9)
  ) as v(key, label_key, labels, category, skill_tag_category, sort_order)
 where sp.code = 'athletics' and sp.version = 1
on conflict do nothing;
insert into public.sport_pack_season_phases (pack_id, key, label_key, labels, start_month, end_month, sort_order)
select sp.id, v.key, v.label_key, v.labels, v.start_month, v.end_month, v.sort_order
  from public.sport_packs sp, (values
    ('indoor_season', 'sportPacks.phases.indoor_season', jsonb_build_object('en', 'Indoor season'), 12, 3, 1),
    ('outdoor_season', 'sportPacks.phases.outdoor_season', jsonb_build_object('en', 'Outdoor season'), 4, 9, 2),
    ('off_season', 'sportPacks.phases.off_season', jsonb_build_object('en', 'Off-season'), 10, 11, 3)
  ) as v(key, label_key, labels, start_month, end_month, sort_order)
 where sp.code = 'athletics' and sp.version = 1
on conflict do nothing;
insert into public.sport_pack_events (pack_id, key, label_key, labels, measure, distance_m, sort_order)
select sp.id, v.key, v.label_key, v.labels, v.measure, v.distance_m, v.sort_order
  from public.sport_packs sp, (values
    ('run_60', 'sportPacks.events.run_60', jsonb_build_object('en', '60 m'), 'time', 60, 1),
    ('run_100', 'sportPacks.events.run_100', jsonb_build_object('en', '100 m'), 'time', 100, 2),
    ('run_200', 'sportPacks.events.run_200', jsonb_build_object('en', '200 m'), 'time', 200, 3),
    ('run_400', 'sportPacks.events.run_400', jsonb_build_object('en', '400 m'), 'time', 400, 4),
    ('run_800', 'sportPacks.events.run_800', jsonb_build_object('en', '800 m'), 'time', 800, 5),
    ('run_1500', 'sportPacks.events.run_1500', jsonb_build_object('en', '1500 m'), 'time', 1500, 6),
    ('run_5000', 'sportPacks.events.run_5000', jsonb_build_object('en', '5000 m'), 'time', 5000, 7),
    ('hurdles_100', 'sportPacks.events.hurdles_100', jsonb_build_object('en', '100 m hurdles'), 'time', 100, 8),
    ('hurdles_110', 'sportPacks.events.hurdles_110', jsonb_build_object('en', '110 m hurdles'), 'time', 110, 9),
    ('hurdles_400', 'sportPacks.events.hurdles_400', jsonb_build_object('en', '400 m hurdles'), 'time', 400, 10),
    ('relay_4x100', 'sportPacks.events.relay_4x100', jsonb_build_object('en', '4 × 100 m relay'), 'time', 400, 11),
    ('cross_country', 'sportPacks.events.cross_country', jsonb_build_object('en', 'Cross-country'), 'time', null::integer, 12),
    ('high_jump', 'sportPacks.events.high_jump', jsonb_build_object('en', 'High jump'), 'height', null::integer, 13),
    ('pole_vault', 'sportPacks.events.pole_vault', jsonb_build_object('en', 'Pole vault'), 'height', null::integer, 14),
    ('long_jump', 'sportPacks.events.long_jump', jsonb_build_object('en', 'Long jump'), 'distance', null::integer, 15),
    ('triple_jump', 'sportPacks.events.triple_jump', jsonb_build_object('en', 'Triple jump'), 'distance', null::integer, 16),
    ('shot_put', 'sportPacks.events.shot_put', jsonb_build_object('en', 'Shot put'), 'distance', null::integer, 17),
    ('discus', 'sportPacks.events.discus', jsonb_build_object('en', 'Discus throw'), 'distance', null::integer, 18),
    ('javelin', 'sportPacks.events.javelin', jsonb_build_object('en', 'Javelin throw'), 'distance', null::integer, 19)
  ) as v(key, label_key, labels, measure, distance_m, sort_order)
 where sp.code = 'athletics' and sp.version = 1
on conflict do nothing;
insert into public.sport_pack_terms (pack_id, term_key, word_key, one_en, other_en)
select sp.id, v.term_key, v.word_key, v.one_en, v.other_en
  from public.sport_packs sp, (values
    ('group', 'group', 'Group', 'Groups'),
    ('competition', 'meet', 'Meet', 'Meets')
  ) as v(term_key, word_key, one_en, other_en)
 where sp.code = 'athletics' and sp.version = 1
on conflict do nothing;

-- martial_arts v1
insert into public.sport_packs (code, version, name_key, description_key, labels, kind, result_format, has_positions, sort_order)
values ('martial_arts', 1, 'sportPacks.packs.martial_arts.name', 'sportPacks.packs.martial_arts.description', jsonb_build_object('en', jsonb_build_object('name', 'Martial arts', 'description', 'Belts and gradings, classes, bouts and forms.')), 'individual', 'bout', false, 80)
on conflict (code, version) do nothing;
insert into public.sport_pack_stats (pack_id, key, label_key, labels, value_type, aggregation, unit, sort_order)
select sp.id, v.key, v.label_key, v.labels, v.value_type, v.aggregation, v.unit, v.sort_order
  from public.sport_packs sp, (values
    ('bouts_fought', 'sportPacks.stats.bouts_fought', jsonb_build_object('en', 'Bouts fought'), 'integer', 'sum', null::text, 1),
    ('bouts_won', 'sportPacks.stats.bouts_won', jsonb_build_object('en', 'Bouts won'), 'integer', 'sum', null::text, 2),
    ('points_scored', 'sportPacks.stats.points_scored', jsonb_build_object('en', 'Points scored'), 'integer', 'sum', null::text, 3),
    ('medals', 'sportPacks.stats.medals', jsonb_build_object('en', 'Medals'), 'integer', 'sum', null::text, 4),
    ('kata_score', 'sportPacks.stats.kata_score', jsonb_build_object('en', 'Kata score'), 'decimal', 'max', null::text, 5)
  ) as v(key, label_key, labels, value_type, aggregation, unit, sort_order)
 where sp.code = 'martial_arts' and sp.version = 1
on conflict do nothing;
insert into public.sport_pack_session_types (pack_id, key, label_key, labels, is_competition, default_duration_min, sort_order)
select sp.id, v.key, v.label_key, v.labels, v.is_competition, v.default_duration_min, v.sort_order
  from public.sport_packs sp, (values
    ('class', 'sportPacks.sessionTypes.class', jsonb_build_object('en', 'Class'), false, 60, 1),
    ('grading', 'sportPacks.sessionTypes.grading', jsonb_build_object('en', 'Grading'), false, 120, 2),
    ('competition', 'sportPacks.sessionTypes.competition', jsonb_build_object('en', 'Competition'), true, 480, 3),
    ('camp', 'sportPacks.sessionTypes.camp', jsonb_build_object('en', 'Camp'), false, 360, 4),
    ('private_lesson', 'sportPacks.sessionTypes.private_lesson', jsonb_build_object('en', 'Private lesson'), false, 60, 5)
  ) as v(key, label_key, labels, is_competition, default_duration_min, sort_order)
 where sp.code = 'martial_arts' and sp.version = 1
on conflict do nothing;
insert into public.sport_pack_rubric_skills (pack_id, key, label_key, labels, category, skill_tag_category, sort_order)
select sp.id, v.key, v.label_key, v.labels, v.category, v.skill_tag_category, v.sort_order
  from public.sport_packs sp, (values
    ('stances', 'sportPacks.skills.stances', jsonb_build_object('en', 'Stances'), 'technical', null::text, 1),
    ('strikes', 'sportPacks.skills.strikes', jsonb_build_object('en', 'Strikes'), 'technical', null::text, 2),
    ('kicks', 'sportPacks.skills.kicks', jsonb_build_object('en', 'Kicks'), 'technical', null::text, 3),
    ('throws', 'sportPacks.skills.throws', jsonb_build_object('en', 'Throws and takedowns'), 'technical', null::text, 4),
    ('forms', 'sportPacks.skills.forms', jsonb_build_object('en', 'Forms (kata)'), 'technical', null::text, 5),
    ('coordination', 'sportPacks.skills.coordination', jsonb_build_object('en', 'Motor coordination'), 'physical', null::text, 6),
    ('focus', 'sportPacks.skills.focus', jsonb_build_object('en', 'Focus under pressure'), 'mindset', null::text, 7),
    ('respect_discipline', 'sportPacks.skills.respect_discipline', jsonb_build_object('en', 'Respect and discipline'), 'mindset', null::text, 8)
  ) as v(key, label_key, labels, category, skill_tag_category, sort_order)
 where sp.code = 'martial_arts' and sp.version = 1
on conflict do nothing;
insert into public.sport_pack_season_phases (pack_id, key, label_key, labels, start_month, end_month, sort_order)
select sp.id, v.key, v.label_key, v.labels, v.start_month, v.end_month, v.sort_order
  from public.sport_packs sp, (values
    ('training_year', 'sportPacks.phases.training_year', jsonb_build_object('en', 'Training year'), 9, 6, 1),
    ('competition_season', 'sportPacks.phases.competition_season', jsonb_build_object('en', 'Competition season'), 10, 5, 2),
    ('summer_camps', 'sportPacks.phases.summer_camps', jsonb_build_object('en', 'Summer camps'), 7, 8, 3)
  ) as v(key, label_key, labels, start_month, end_month, sort_order)
 where sp.code = 'martial_arts' and sp.version = 1
on conflict do nothing;
insert into public.sport_pack_levels (pack_id, key, label_key, labels, sort_order)
select sp.id, v.key, v.label_key, v.labels, v.sort_order
  from public.sport_packs sp, (values
    ('belt_white', 'sportPacks.levels.belt_white', jsonb_build_object('en', 'White belt'), 1),
    ('belt_yellow', 'sportPacks.levels.belt_yellow', jsonb_build_object('en', 'Yellow belt'), 2),
    ('belt_orange', 'sportPacks.levels.belt_orange', jsonb_build_object('en', 'Orange belt'), 3),
    ('belt_green', 'sportPacks.levels.belt_green', jsonb_build_object('en', 'Green belt'), 4),
    ('belt_blue', 'sportPacks.levels.belt_blue', jsonb_build_object('en', 'Blue belt'), 5),
    ('belt_brown', 'sportPacks.levels.belt_brown', jsonb_build_object('en', 'Brown belt'), 6),
    ('belt_black', 'sportPacks.levels.belt_black', jsonb_build_object('en', 'Black belt'), 7)
  ) as v(key, label_key, labels, sort_order)
 where sp.code = 'martial_arts' and sp.version = 1
on conflict do nothing;
insert into public.sport_pack_terms (pack_id, term_key, word_key, one_en, other_en)
select sp.id, v.term_key, v.word_key, v.one_en, v.other_en
  from public.sport_packs sp, (values
    ('athlete', 'student', 'Student', 'Students'),
    ('coach', 'instructor', 'Instructor', 'Instructors'),
    ('program', 'class', 'Class', 'Classes'),
    ('group', 'class', 'Class', 'Classes'),
    ('competition', 'competition', 'Competition', 'Competitions')
  ) as v(term_key, word_key, one_en, other_en)
 where sp.code = 'martial_arts' and sp.version = 1
on conflict do nothing;

-- dance_gymnastics v1
insert into public.sport_packs (code, version, name_key, description_key, labels, kind, result_format, has_positions, sort_order)
values ('dance_gymnastics', 1, 'sportPacks.packs.dance_gymnastics.name', 'sportPacks.packs.dance_gymnastics.description', jsonb_build_object('en', jsonb_build_object('name', 'Dance and gymnastics', 'description', 'Levels, apparatus and routines, judged scores, shows and competitions.')), 'individual', 'judged', false, 90)
on conflict (code, version) do nothing;
insert into public.sport_pack_stats (pack_id, key, label_key, labels, value_type, aggregation, unit, sort_order)
select sp.id, v.key, v.label_key, v.labels, v.value_type, v.aggregation, v.unit, v.sort_order
  from public.sport_packs sp, (values
    ('execution_score', 'sportPacks.stats.execution_score', jsonb_build_object('en', 'Execution score (E)'), 'decimal', 'max', null::text, 1),
    ('difficulty_score', 'sportPacks.stats.difficulty_score', jsonb_build_object('en', 'Difficulty score (D)'), 'decimal', 'max', null::text, 2),
    ('total_score', 'sportPacks.stats.total_score', jsonb_build_object('en', 'Total score'), 'decimal', 'max', null::text, 3),
    ('placing', 'sportPacks.stats.placing', jsonb_build_object('en', 'Placing'), 'integer', 'min', null::text, 4),
    ('medals', 'sportPacks.stats.medals', jsonb_build_object('en', 'Medals'), 'integer', 'sum', null::text, 5)
  ) as v(key, label_key, labels, value_type, aggregation, unit, sort_order)
 where sp.code = 'dance_gymnastics' and sp.version = 1
on conflict do nothing;
insert into public.sport_pack_session_types (pack_id, key, label_key, labels, is_competition, default_duration_min, sort_order)
select sp.id, v.key, v.label_key, v.labels, v.is_competition, v.default_duration_min, v.sort_order
  from public.sport_packs sp, (values
    ('class', 'sportPacks.sessionTypes.class', jsonb_build_object('en', 'Class'), false, 60, 1),
    ('rehearsal', 'sportPacks.sessionTypes.rehearsal', jsonb_build_object('en', 'Rehearsal'), false, 90, 2),
    ('competition', 'sportPacks.sessionTypes.competition', jsonb_build_object('en', 'Competition'), true, 480, 3),
    ('performance', 'sportPacks.sessionTypes.performance', jsonb_build_object('en', 'Show'), true, 120, 4),
    ('camp', 'sportPacks.sessionTypes.camp', jsonb_build_object('en', 'Camp'), false, 360, 5),
    ('private_lesson', 'sportPacks.sessionTypes.private_lesson', jsonb_build_object('en', 'Private lesson'), false, 60, 6)
  ) as v(key, label_key, labels, is_competition, default_duration_min, sort_order)
 where sp.code = 'dance_gymnastics' and sp.version = 1
on conflict do nothing;
insert into public.sport_pack_rubric_skills (pack_id, key, label_key, labels, category, skill_tag_category, sort_order)
select sp.id, v.key, v.label_key, v.labels, v.category, v.skill_tag_category, v.sort_order
  from public.sport_packs sp, (values
    ('execution', 'sportPacks.skills.execution', jsonb_build_object('en', 'Execution'), 'technical', null::text, 1),
    ('flexibility', 'sportPacks.skills.flexibility', jsonb_build_object('en', 'Flexibility'), 'physical', null::text, 2),
    ('balance', 'sportPacks.skills.balance', jsonb_build_object('en', 'Balance'), 'physical', null::text, 3),
    ('strength', 'sportPacks.skills.strength', jsonb_build_object('en', 'Strength'), 'physical', null::text, 4),
    ('coordination', 'sportPacks.skills.coordination', jsonb_build_object('en', 'Motor coordination'), 'physical', null::text, 5),
    ('musicality', 'sportPacks.skills.musicality', jsonb_build_object('en', 'Musicality'), 'artistic', null::text, 6),
    ('choreography', 'sportPacks.skills.choreography', jsonb_build_object('en', 'Choreography'), 'artistic', null::text, 7),
    ('stage_presence', 'sportPacks.skills.stage_presence', jsonb_build_object('en', 'Stage presence'), 'artistic', null::text, 8)
  ) as v(key, label_key, labels, category, skill_tag_category, sort_order)
 where sp.code = 'dance_gymnastics' and sp.version = 1
on conflict do nothing;
insert into public.sport_pack_season_phases (pack_id, key, label_key, labels, start_month, end_month, sort_order)
select sp.id, v.key, v.label_key, v.labels, v.start_month, v.end_month, v.sort_order
  from public.sport_packs sp, (values
    ('training_year', 'sportPacks.phases.training_year', jsonb_build_object('en', 'Training year'), 9, 6, 1),
    ('competition_season', 'sportPacks.phases.competition_season', jsonb_build_object('en', 'Competition season'), 3, 6, 2),
    ('show_season', 'sportPacks.phases.show_season', jsonb_build_object('en', 'Year-end shows'), 5, 6, 3),
    ('summer_camps', 'sportPacks.phases.summer_camps', jsonb_build_object('en', 'Summer camps'), 7, 8, 4)
  ) as v(key, label_key, labels, start_month, end_month, sort_order)
 where sp.code = 'dance_gymnastics' and sp.version = 1
on conflict do nothing;
insert into public.sport_pack_events (pack_id, key, label_key, labels, measure, distance_m, sort_order)
select sp.id, v.key, v.label_key, v.labels, v.measure, v.distance_m, v.sort_order
  from public.sport_packs sp, (values
    ('floor', 'sportPacks.events.floor', jsonb_build_object('en', 'Floor exercise'), 'score', null::integer, 1),
    ('vault', 'sportPacks.events.vault', jsonb_build_object('en', 'Vault'), 'score', null::integer, 2),
    ('beam', 'sportPacks.events.beam', jsonb_build_object('en', 'Balance beam'), 'score', null::integer, 3),
    ('uneven_bars', 'sportPacks.events.uneven_bars', jsonb_build_object('en', 'Uneven bars'), 'score', null::integer, 4),
    ('pommel_horse', 'sportPacks.events.pommel_horse', jsonb_build_object('en', 'Pommel horse'), 'score', null::integer, 5),
    ('rings', 'sportPacks.events.rings', jsonb_build_object('en', 'Rings'), 'score', null::integer, 6),
    ('parallel_bars', 'sportPacks.events.parallel_bars', jsonb_build_object('en', 'Parallel bars'), 'score', null::integer, 7),
    ('high_bar', 'sportPacks.events.high_bar', jsonb_build_object('en', 'High bar'), 'score', null::integer, 8),
    ('solo_routine', 'sportPacks.events.solo_routine', jsonb_build_object('en', 'Solo routine'), 'score', null::integer, 9),
    ('duo_routine', 'sportPacks.events.duo_routine', jsonb_build_object('en', 'Duo routine'), 'score', null::integer, 10),
    ('group_routine', 'sportPacks.events.group_routine', jsonb_build_object('en', 'Group routine'), 'score', null::integer, 11)
  ) as v(key, label_key, labels, measure, distance_m, sort_order)
 where sp.code = 'dance_gymnastics' and sp.version = 1
on conflict do nothing;
insert into public.sport_pack_levels (pack_id, key, label_key, labels, sort_order)
select sp.id, v.key, v.label_key, v.labels, v.sort_order
  from public.sport_packs sp, (values
    ('level_1', 'sportPacks.levels.level_1', jsonb_build_object('en', 'Level 1'), 1),
    ('level_2', 'sportPacks.levels.level_2', jsonb_build_object('en', 'Level 2'), 2),
    ('level_3', 'sportPacks.levels.level_3', jsonb_build_object('en', 'Level 3'), 3),
    ('level_4', 'sportPacks.levels.level_4', jsonb_build_object('en', 'Level 4'), 4),
    ('level_5', 'sportPacks.levels.level_5', jsonb_build_object('en', 'Level 5'), 5),
    ('level_6', 'sportPacks.levels.level_6', jsonb_build_object('en', 'Level 6'), 6)
  ) as v(key, label_key, labels, sort_order)
 where sp.code = 'dance_gymnastics' and sp.version = 1
on conflict do nothing;
insert into public.sport_pack_terms (pack_id, term_key, word_key, one_en, other_en)
select sp.id, v.term_key, v.word_key, v.one_en, v.other_en
  from public.sport_packs sp, (values
    ('program', 'class', 'Class', 'Classes'),
    ('group', 'class', 'Class', 'Classes'),
    ('competition', 'competition', 'Competition', 'Competitions')
  ) as v(term_key, word_key, one_en, other_en)
 where sp.code = 'dance_gymnastics' and sp.version = 1
on conflict do nothing;

-- multi_sport v1
insert into public.sport_packs (code, version, name_key, description_key, labels, kind, result_format, has_positions, sort_order)
values ('multi_sport', 1, 'sportPacks.packs.multi_sport.name', 'sportPacks.packs.multi_sport.description', jsonb_build_object('en', jsonb_build_object('name', 'School and multi-sport academy', 'description', 'Students, classes and terms, PE lessons, fitness tests and school competitions.')), 'multi', 'score', false, 100)
on conflict (code, version) do nothing;
insert into public.sport_pack_stats (pack_id, key, label_key, labels, value_type, aggregation, unit, sort_order)
select sp.id, v.key, v.label_key, v.labels, v.value_type, v.aggregation, v.unit, v.sort_order
  from public.sport_packs sp, (values
    ('shuttle_run_level', 'sportPacks.stats.shuttle_run_level', jsonb_build_object('en', 'Shuttle run level'), 'decimal', 'max', null::text, 1),
    ('sprint_30m', 'sportPacks.stats.sprint_30m', jsonb_build_object('en', '30 m sprint'), 'duration', 'min', 's', 2),
    ('standing_long_jump', 'sportPacks.stats.standing_long_jump', jsonb_build_object('en', 'Standing long jump'), 'distance', 'max', 'm', 3),
    ('points', 'sportPacks.stats.points', jsonb_build_object('en', 'Points'), 'integer', 'sum', null::text, 4),
    ('medals', 'sportPacks.stats.medals', jsonb_build_object('en', 'Medals'), 'integer', 'sum', null::text, 5)
  ) as v(key, label_key, labels, value_type, aggregation, unit, sort_order)
 where sp.code = 'multi_sport' and sp.version = 1
on conflict do nothing;
insert into public.sport_pack_session_types (pack_id, key, label_key, labels, is_competition, default_duration_min, sort_order)
select sp.id, v.key, v.label_key, v.labels, v.is_competition, v.default_duration_min, v.sort_order
  from public.sport_packs sp, (values
    ('pe_lesson', 'sportPacks.sessionTypes.pe_lesson', jsonb_build_object('en', 'PE lesson'), false, 45, 1),
    ('training', 'sportPacks.sessionTypes.training', jsonb_build_object('en', 'Training'), false, 90, 2),
    ('open_practice', 'sportPacks.sessionTypes.open_practice', jsonb_build_object('en', 'Open practice'), false, 90, 3),
    ('tournament', 'sportPacks.sessionTypes.tournament', jsonb_build_object('en', 'Tournament'), true, 480, 4),
    ('competition', 'sportPacks.sessionTypes.competition', jsonb_build_object('en', 'Competition'), true, 480, 5),
    ('camp', 'sportPacks.sessionTypes.camp', jsonb_build_object('en', 'Camp'), false, 360, 6)
  ) as v(key, label_key, labels, is_competition, default_duration_min, sort_order)
 where sp.code = 'multi_sport' and sp.version = 1
on conflict do nothing;
insert into public.sport_pack_rubric_skills (pack_id, key, label_key, labels, category, skill_tag_category, sort_order)
select sp.id, v.key, v.label_key, v.labels, v.category, v.skill_tag_category, v.sort_order
  from public.sport_packs sp, (values
    ('coordination', 'sportPacks.skills.coordination', jsonb_build_object('en', 'Motor coordination'), 'physical', null::text, 1),
    ('speed', 'sportPacks.skills.speed', jsonb_build_object('en', 'Speed'), 'physical', null::text, 2),
    ('endurance', 'sportPacks.skills.endurance', jsonb_build_object('en', 'Endurance'), 'physical', null::text, 3),
    ('strength', 'sportPacks.skills.strength', jsonb_build_object('en', 'Strength'), 'physical', null::text, 4),
    ('balance', 'sportPacks.skills.balance', jsonb_build_object('en', 'Balance'), 'physical', null::text, 5),
    ('teamwork', 'sportPacks.skills.teamwork', jsonb_build_object('en', 'Teamwork'), 'mindset', null::text, 6),
    ('fair_play', 'sportPacks.skills.fair_play', jsonb_build_object('en', 'Fair play'), 'mindset', null::text, 7),
    ('effort', 'sportPacks.skills.effort', jsonb_build_object('en', 'Effort'), 'mindset', null::text, 8),
    ('coachability', 'sportPacks.skills.coachability', jsonb_build_object('en', 'Coachability'), 'mindset', null::text, 9)
  ) as v(key, label_key, labels, category, skill_tag_category, sort_order)
 where sp.code = 'multi_sport' and sp.version = 1
on conflict do nothing;
insert into public.sport_pack_season_phases (pack_id, key, label_key, labels, start_month, end_month, sort_order)
select sp.id, v.key, v.label_key, v.labels, v.start_month, v.end_month, v.sort_order
  from public.sport_packs sp, (values
    ('autumn_semester', 'sportPacks.phases.autumn_semester', jsonb_build_object('en', 'Autumn semester'), 8, 1, 1),
    ('spring_semester', 'sportPacks.phases.spring_semester', jsonb_build_object('en', 'Spring semester'), 2, 7, 2),
    ('summer_camps', 'sportPacks.phases.summer_camps', jsonb_build_object('en', 'Summer camps'), 7, 8, 3)
  ) as v(key, label_key, labels, start_month, end_month, sort_order)
 where sp.code = 'multi_sport' and sp.version = 1
on conflict do nothing;
insert into public.sport_pack_terms (pack_id, term_key, word_key, one_en, other_en)
select sp.id, v.term_key, v.word_key, v.one_en, v.other_en
  from public.sport_packs sp, (values
    ('athlete', 'student', 'Student', 'Students'),
    ('coach', 'teacher', 'Teacher', 'Teachers'),
    ('program', 'class', 'Class', 'Classes'),
    ('session', 'lesson', 'Lesson', 'Lessons'),
    ('season', 'term', 'Term', 'Terms'),
    ('group', 'class', 'Class', 'Classes'),
    ('competition', 'competition', 'Competition', 'Competitions')
  ) as v(term_key, word_key, one_en, other_en)
 where sp.code = 'multi_sport' and sp.version = 1
on conflict do nothing;

-- ---------------------------------------------------------------------------
-- 5. Backfill: every existing org whose organizations.sport maps to a pack
--    gets that pack (latest version) as its primary pack. Orgs with no or an
--    unmapped sport get none and keep the platform default terminology.
--    The basketball pack changes no platform term, so basketball clubs see
--    exactly the same words as before.
-- ---------------------------------------------------------------------------
insert into public.org_sport_packs (org_id, pack_code, pack_version, is_primary)
select o.id, m.code, public.sport_pack_latest_version(m.code), true
  from public.organizations o
  cross join lateral (select public.sport_pack_code_for_sport(o.sport) as code) m
 where m.code is not null
   and public.sport_pack_latest_version(m.code) is not null
   and not exists (select 1 from public.org_sport_packs x where x.org_id = o.id)
on conflict (org_id, pack_code) do nothing;

-- ---------------------------------------------------------------------------
-- 6. Provisioning accepts the chosen packs (new trailing parameter).
--    The 8-argument signature is dropped first so calls stay unambiguous.
-- ---------------------------------------------------------------------------
drop function if exists public.provision_tenant(text, text, text, text, text, text, text, text);

create or replace function public.provision_tenant(p_name text, p_slug text, p_sport text, p_country text, p_currency text, p_locale text default 'en'::text, p_full_name text default null::text, p_plan text default 'club'::text, p_sport_packs text[] default null::text[])
 returns jsonb
 language plpgsql
 security definer
 set search_path to 'public'
as $function$
declare
  v_uid      uuid := auth.uid();
  v_name     text := btrim(coalesce(p_name, ''));
  v_slug     text := lower(btrim(coalesce(p_slug, '')));
  v_sport    text := lower(btrim(coalesce(p_sport, '')));
  v_country  text := upper(btrim(coalesce(p_country, '')));
  v_currency text := upper(btrim(coalesce(p_currency, '')));
  v_locale   text := lower(btrim(coalesce(p_locale, '')));
  v_full     text := nullif(btrim(coalesce(p_full_name, '')), '');
  v_tz       text;
  v_langs    text[];
  v_plan     public.plans%rowtype;
  v_org      uuid;
  v_trial    timestamptz;
  v_packs    text[];
  v_pack     text;
begin
  -- --- Caller ---------------------------------------------------------------
  if v_uid is null then
    raise exception 'AUTH_REQUIRED' using errcode = '28000';
  end if;
  if not exists (select 1 from public.profiles where id = v_uid) then
    raise exception 'PROFILE_MISSING';
  end if;
  -- A person who already belongs to a club (any staff role, guardian link or
  -- coach record) cannot spin up a tenant with the same login. This also caps
  -- self-signup at one tenant per account.
  if exists (select 1 from public.staff_roles where profile_id = v_uid)
     or exists (select 1 from public.family_members where profile_id = v_uid)
     or exists (select 1 from public.coaches where profile_id = v_uid) then
    raise exception 'ALREADY_MEMBER';
  end if;

  -- --- Input validation ---------------------------------------------------
  if char_length(v_name) < 2 or char_length(v_name) > 120 then
    raise exception 'INVALID_NAME';
  end if;
  if v_name ~ '[<>{}\\]' then
    raise exception 'INVALID_NAME';
  end if;
  if v_slug !~ '^[a-z0-9](?:[a-z0-9-]{1,46}[a-z0-9])$' or v_slug ~ '--' then
    raise exception 'INVALID_SLUG';
  end if;
  if public.is_reserved_slug(v_slug) then
    raise exception 'SLUG_RESERVED';
  end if;
  if v_sport !~ '^[a-z][a-z0-9_]{1,31}$' then
    raise exception 'INVALID_SPORT';
  end if;
  if v_country !~ '^[A-Z]{2}$' then
    raise exception 'INVALID_COUNTRY';
  end if;
  if v_currency not in ('CHF', 'EUR', 'USD') then
    raise exception 'INVALID_CURRENCY';
  end if;
  -- No language given: the country's first language.
  v_langs := public.country_default_languages(v_country);
  if v_locale = '' then v_locale := v_langs[1]; end if;
  if v_locale !~ '^[a-z]{2}(-[a-z]{2})?$' then
    raise exception 'INVALID_LOCALE';
  end if;
  v_locale := coalesce(public.canonical_language_tag(v_locale), v_locale);
  -- The chosen language first, then the country's languages.
  v_langs := array[v_locale] || array(select u.l from unnest(v_langs) with ordinality u(l, n) where u.l <> v_locale order by u.n);
  v_tz := public.country_default_timezone(v_country);
  if v_full is not null and char_length(v_full) > 120 then
    raise exception 'INVALID_FULL_NAME';
  end if;

  -- Sport packs: the chosen ones, else the pack matching the sport (if any).
  -- The first pack is the primary one (terminology).
  select coalesce(array_agg(x.c order by x.n), '{}') into v_packs
    from (select distinct on (lower(btrim(c))) lower(btrim(c)) as c, n
            from unnest(coalesce(p_sport_packs, '{}'::text[])) with ordinality u(c, n)
           where btrim(coalesce(c, '')) <> ''
           order by lower(btrim(c)), n) x;
  if cardinality(v_packs) = 0 and public.sport_pack_code_for_sport(v_sport) is not null then
    v_packs := array[public.sport_pack_code_for_sport(v_sport)];
  end if;
  if cardinality(v_packs) > 10 then
    raise exception 'INVALID_SPORT_PACK';
  end if;
  foreach v_pack in array v_packs loop
    if public.sport_pack_latest_version(v_pack) is null then
      raise exception 'INVALID_SPORT_PACK';
    end if;
  end loop;

  select * into v_plan from public.plans
   where code = coalesce(nullif(btrim(p_plan), ''), 'club')
     and is_active and is_public and not is_custom;
  if not found then
    raise exception 'INVALID_PLAN';
  end if;

  -- Serialise concurrent signups racing for the same slug.
  perform pg_advisory_xact_lock(hashtext('provision_tenant:' || v_slug));
  if exists (select 1 from public.organizations where lower(slug) = v_slug) then
    raise exception 'SLUG_TAKEN';
  end if;

  -- --- Create the tenant --------------------------------------------------
  -- Same time zone, language and plan in organizations, app_settings and
  -- subscriptions (SCALE-09).
  insert into public.organizations (name, slug, country, currency, sport, timezone, default_locale, supported_locales, plan)
  values (v_name, v_slug, v_country, v_currency, v_sport, v_tz, v_locale, v_langs, v_plan.code)
  returning id into v_org;

  insert into public.app_settings (org_id, currency, default_locale, enabled_locales, timezone)
  values (v_org, v_currency, v_locale, v_langs, v_tz)
  on conflict (org_id) do update
     set currency = excluded.currency, default_locale = excluded.default_locale,
         enabled_locales = excluded.enabled_locales, timezone = excluded.timezone;

  -- Re-home the signing-up profile into the new org and make it the admin.
  update public.profiles
     set org_id = v_org,
         full_name = coalesce(v_full, full_name),
         locale = v_locale,
         onboarding_completed_at = coalesce(onboarding_completed_at, now())
   where id = v_uid;

  insert into public.staff_roles (org_id, profile_id, role)
  values (v_org, v_uid, 'admin')
  on conflict (org_id, profile_id, role) do nothing;

  v_trial := now() + make_interval(days => v_plan.trial_days);
  insert into public.subscriptions (org_id, plan_code, status, currency, billing_interval, trial_ends_at)
  values (v_org, v_plan.code, 'trialing', v_currency, 'month', v_trial);

  insert into public.org_sport_packs (org_id, pack_code, pack_version, is_primary, created_by)
  select v_org, u.c, public.sport_pack_latest_version(u.c), u.n = 1, v_uid
    from unnest(v_packs) with ordinality u(c, n);

  insert into public.platform_audit_log (actor_id, action, org_id, details)
  values (v_uid, 'tenant.provisioned', v_org,
          jsonb_build_object('slug', v_slug, 'sport', v_sport, 'country', v_country,
                             'currency', v_currency, 'plan', v_plan.code, 'sport_packs', to_jsonb(v_packs),
                             'locale', v_locale, 'timezone', v_tz));

  return jsonb_build_object(
    'org_id', v_org,
    'slug', v_slug,
    'plan', v_plan.code,
    'sport_packs', to_jsonb(v_packs),
    'trial_ends_at', v_trial
  );
end;
$function$;

revoke all on function public.provision_tenant(text, text, text, text, text, text, text, text, text[]) from public, anon;
grant execute on function public.provision_tenant(text, text, text, text, text, text, text, text, text[]) to authenticated, service_role;

-- ---------------------------------------------------------------------------
-- 7. Growth skill tags come from the org's primary pack rubric (rows with a
--    skill_tag_category). Without a pack: the basketball pack, whose rows are
--    exactly the previous hard-coded list (same codes, categories, order).
-- ---------------------------------------------------------------------------
create or replace function public.growth_install_default_tags()
 returns integer
 language plpgsql
 security definer
 set search_path to 'public'
as $function$
declare
  v_org  uuid := public.current_org_id();
  v_pack uuid;
  v_n    integer;
begin
  if v_org is null or not public.is_admin() then raise exception 'NOT_AUTHORIZED'; end if;
  select sp.id into v_pack
    from public.org_sport_packs o
    join public.sport_packs sp on sp.code = o.pack_code and sp.version = o.pack_version
   where o.org_id = v_org and o.is_primary;
  if v_pack is null then
    select sp.id into v_pack from public.sport_packs sp
     where sp.code = 'basketball' and sp.version = public.sport_pack_latest_version('basketball');
  end if;
  insert into public.skill_tags (org_id, code, category, sort_order)
  select v_org, r.key, r.skill_tag_category, (row_number() over (order by r.sort_order, r.key))::smallint
    from public.sport_pack_rubric_skills r
   where r.pack_id = v_pack and r.skill_tag_category is not null
  on conflict (org_id, code) where code is not null do nothing;
  get diagnostics v_n = row_count;
  return v_n;
end $function$;
revoke execute on function public.growth_install_default_tags() from public, anon;
grant execute on function public.growth_install_default_tags() to authenticated, service_role;

-- ======================================================================
-- >>> 20250420108700_signup_gate.sql
-- ======================================================================
-- ============================================================================
-- Signup gate + platform leads (roadmap N13; founder decision 2026-12-22:
-- close public club signup on production until we are ready to sell)
--
-- WHAT THIS ADDS
--   * platform_settings          global key/value settings for the SaaS operator.
--                                public_signup_enabled = false by default.
--   * public_signup_enabled()    boolean, callable by anyone (no data exposed)
--   * provision_tenant()         refuses with SIGNUP_CLOSED while the setting is
--                                off, except for platform admins
--   * platform_leads             "Book a demo" requests from /signup while closed.
--                                Not tenant data (no org yet): readable and
--                                editable by platform admins only.
--   * platform_lead_submit()     service-role only insert with rate limits
--                                (per hashed IP and a global hourly cap)
--
-- The app also needs PUBLIC_SIGNUP_ENABLED=true in its environment before it
-- shows the signup form (both switches must be on). Opening signup:
--   update public.platform_settings set value = 'true'::jsonb where key = 'public_signup_enabled';
-- Additive and idempotent.
-- ============================================================================

-- ---------------------------------------------------------------------------
-- 1. Platform settings
-- ---------------------------------------------------------------------------
create table if not exists public.platform_settings (
  key         text primary key check (key ~ '^[a-z][a-z0-9_]{1,63}$'),
  value       jsonb not null,
  description text,
  updated_by  uuid references public.profiles(id) on delete set null,
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now()
);
drop trigger if exists trg_platform_settings_updated on public.platform_settings;
create trigger trg_platform_settings_updated before update on public.platform_settings
  for each row execute function public.set_updated_at();

insert into public.platform_settings (key, value, description)
values ('public_signup_enabled', 'false'::jsonb,
        'Self-serve club signup (/signup + provision_tenant). Off until the SaaS is ready to sell (gate 4.2).')
on conflict (key) do nothing;

-- Every change is recorded in the operator audit log.
create or replace function public.platform_settings_audit()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  insert into public.platform_audit_log (actor_id, action, details)
  values (auth.uid(), 'platform_setting.' || lower(tg_op),
          jsonb_build_object('key', coalesce(new.key, old.key),
                             'old', case when tg_op <> 'INSERT' then old.value end,
                             'new', case when tg_op <> 'DELETE' then new.value end));
  return coalesce(new, old);
end $$;
revoke all on function public.platform_settings_audit() from public, anon, authenticated;
drop trigger if exists trg_platform_settings_audit on public.platform_settings;
create trigger trg_platform_settings_audit after insert or update or delete on public.platform_settings
  for each row execute function public.platform_settings_audit();

alter table public.platform_settings enable row level security;
alter table public.platform_settings force row level security;
drop policy if exists platform_settings_select on public.platform_settings;
create policy platform_settings_select on public.platform_settings for select to authenticated
  using (public.is_platform_admin());
drop policy if exists platform_settings_update on public.platform_settings;
create policy platform_settings_update on public.platform_settings for update to authenticated
  using (public.is_platform_admin()) with check (public.is_platform_admin());
revoke all on public.platform_settings from public, anon, authenticated;
grant select, update on public.platform_settings to authenticated;
grant all on public.platform_settings to service_role;

create or replace function public.public_signup_enabled()
returns boolean language sql stable security definer set search_path = public as $$
  select coalesce((select value = 'true'::jsonb from public.platform_settings where key = 'public_signup_enabled'), false);
$$;
revoke all on function public.public_signup_enabled() from public;
grant execute on function public.public_signup_enabled() to anon, authenticated, service_role;

-- ---------------------------------------------------------------------------
-- 2. Platform leads ("Book a demo")
-- ---------------------------------------------------------------------------
create table if not exists public.platform_leads (
  id               uuid primary key default gen_random_uuid(),
  name             text not null,
  email            text not null,
  phone            text,
  organization     text not null,
  role_title       text,
  sport            text,
  country          text,
  athletes_band    text,
  message          text,
  locale           text,
  source           text,
  consent_contact  boolean not null,
  consent_at       timestamptz not null default now(),
  ip_hash          text,
  status           text not null default 'new',
  handled_by       uuid references public.profiles(id) on delete set null,
  created_at       timestamptz not null default now(),
  updated_at       timestamptz not null default now(),
  constraint platform_leads_name_chk check (length(btrim(name)) between 1 and 120),
  constraint platform_leads_email_chk check (length(email) <= 254 and email ~* '^[^@\s]+@[^@\s]+\.[^@\s]+$'),
  constraint platform_leads_phone_chk check (phone is null or length(phone) <= 40),
  constraint platform_leads_org_chk check (length(btrim(organization)) between 1 and 160),
  constraint platform_leads_role_chk check (role_title is null or length(role_title) <= 80),
  constraint platform_leads_sport_chk check (sport is null or sport ~ '^[a-z][a-z0-9_]{1,31}$'),
  constraint platform_leads_country_chk check (country is null or country ~ '^[A-Z]{2}$'),
  constraint platform_leads_band_chk check (athletes_band is null or athletes_band in ('lt75', '75_180', '180_400', 'gt400')),
  constraint platform_leads_message_chk check (message is null or length(message) <= 3000),
  constraint platform_leads_locale_chk check (locale is null or length(locale) <= 10),
  constraint platform_leads_source_chk check (source is null or length(source) <= 200),
  constraint platform_leads_consent_chk check (consent_contact),
  constraint platform_leads_status_chk check (status in ('new', 'contacted', 'qualified', 'closed'))
);
create index if not exists idx_platform_leads_created on public.platform_leads(created_at desc);
create index if not exists idx_platform_leads_ip on public.platform_leads(ip_hash, created_at desc) where ip_hash is not null;
drop trigger if exists trg_platform_leads_updated on public.platform_leads;
create trigger trg_platform_leads_updated before update on public.platform_leads
  for each row execute function public.set_updated_at();

alter table public.platform_leads enable row level security;
alter table public.platform_leads force row level security;
drop policy if exists platform_leads_select on public.platform_leads;
create policy platform_leads_select on public.platform_leads for select to authenticated
  using (public.is_platform_admin());
drop policy if exists platform_leads_update on public.platform_leads;
create policy platform_leads_update on public.platform_leads for update to authenticated
  using (public.is_platform_admin()) with check (public.is_platform_admin());
revoke all on public.platform_leads from public, anon, authenticated;
grant select, update on public.platform_leads to authenticated;
grant all on public.platform_leads to service_role;

-- Rate limits (mirrored in src/lib/platform/demo-request.ts).
create or replace function public.platform_lead_limits()
returns jsonb language sql immutable as $$
  select jsonb_build_object('per_ip_10min', 3, 'per_ip_day', 10, 'per_hour', 200);
$$;

-- SERVER ONLY (service role). The server action checks the honeypot and passes
-- an HMAC of the client IP (the IP itself is never stored).
create or replace function public.platform_lead_submit(
  p_name text, p_email text, p_organization text, p_consent boolean,
  p_phone text default null, p_role text default null, p_sport text default null, p_country text default null,
  p_athletes_band text default null, p_message text default null, p_locale text default null,
  p_source text default null, p_ip_hash text default null)
returns uuid language plpgsql volatile security definer set search_path = public as $$
declare
  v_id     uuid;
  v_limits jsonb := public.platform_lead_limits();
begin
  if not public.staff_is_service_caller() then raise exception 'NOT_ALLOWED' using errcode = 'P0001'; end if;
  if not coalesce(p_consent, false) then raise exception 'CONSENT_REQUIRED' using errcode = 'P0001'; end if;
  if p_ip_hash is not null then
    if (select count(*) from public.platform_leads where ip_hash = p_ip_hash and created_at > now() - interval '10 minutes')
         >= (v_limits->>'per_ip_10min')::int
       or (select count(*) from public.platform_leads where ip_hash = p_ip_hash and created_at > now() - interval '1 day')
         >= (v_limits->>'per_ip_day')::int then
      raise exception 'RATE_LIMITED' using errcode = 'P0001';
    end if;
  end if;
  if (select count(*) from public.platform_leads where created_at > now() - interval '1 hour') >= (v_limits->>'per_hour')::int then
    raise exception 'RATE_LIMITED' using errcode = 'P0001';
  end if;
  insert into public.platform_leads (name, email, phone, organization, role_title, sport, country, athletes_band,
                                     message, locale, source, consent_contact, ip_hash)
  values (btrim(p_name), lower(btrim(p_email)), nullif(btrim(coalesce(p_phone, '')), ''), btrim(p_organization),
          nullif(btrim(coalesce(p_role, '')), ''), nullif(lower(btrim(coalesce(p_sport, ''))), ''),
          nullif(upper(btrim(coalesce(p_country, ''))), ''), nullif(btrim(coalesce(p_athletes_band, '')), ''),
          nullif(btrim(coalesce(p_message, '')), ''), left(p_locale, 10), left(p_source, 200), true, p_ip_hash)
  returning id into v_id;
  return v_id;
end $$;
revoke all on function public.platform_lead_submit(text, text, text, boolean, text, text, text, text, text, text, text, text, text) from public, anon, authenticated;
grant execute on function public.platform_lead_submit(text, text, text, boolean, text, text, text, text, text, text, text, text, text) to service_role;

-- ---------------------------------------------------------------------------
-- 3. provision_tenant: same as 20250420108600 plus the gate.
-- ---------------------------------------------------------------------------
create or replace function public.provision_tenant(p_name text, p_slug text, p_sport text, p_country text, p_currency text, p_locale text default 'en'::text, p_full_name text default null::text, p_plan text default 'club'::text, p_sport_packs text[] default null::text[])
 returns jsonb
 language plpgsql
 security definer
 set search_path to 'public'
as $function$
declare
  v_uid      uuid := auth.uid();
  v_name     text := btrim(coalesce(p_name, ''));
  v_slug     text := lower(btrim(coalesce(p_slug, '')));
  v_sport    text := lower(btrim(coalesce(p_sport, '')));
  v_country  text := upper(btrim(coalesce(p_country, '')));
  v_currency text := upper(btrim(coalesce(p_currency, '')));
  v_locale   text := lower(btrim(coalesce(p_locale, '')));
  v_full     text := nullif(btrim(coalesce(p_full_name, '')), '');
  v_tz       text;
  v_langs    text[];
  v_plan     public.plans%rowtype;
  v_org      uuid;
  v_trial    timestamptz;
  v_packs    text[];
  v_pack     text;
begin
  -- --- Caller ---------------------------------------------------------------
  if v_uid is null then
    raise exception 'AUTH_REQUIRED' using errcode = '28000';
  end if;
  -- Signup gate (20250420108700): closed unless the platform opened it.
  -- Platform admins can always provision.
  if not public.public_signup_enabled() and not public.is_platform_admin() then
    raise exception 'SIGNUP_CLOSED' using errcode = 'P0001';
  end if;
  if not exists (select 1 from public.profiles where id = v_uid) then
    raise exception 'PROFILE_MISSING';
  end if;
  -- A person who already belongs to a club (any staff role, guardian link or
  -- coach record) cannot spin up a tenant with the same login. This also caps
  -- self-signup at one tenant per account.
  if exists (select 1 from public.staff_roles where profile_id = v_uid)
     or exists (select 1 from public.family_members where profile_id = v_uid)
     or exists (select 1 from public.coaches where profile_id = v_uid) then
    raise exception 'ALREADY_MEMBER';
  end if;

  -- --- Input validation ---------------------------------------------------
  if char_length(v_name) < 2 or char_length(v_name) > 120 then
    raise exception 'INVALID_NAME';
  end if;
  if v_name ~ '[<>{}\\]' then
    raise exception 'INVALID_NAME';
  end if;
  if v_slug !~ '^[a-z0-9](?:[a-z0-9-]{1,46}[a-z0-9])$' or v_slug ~ '--' then
    raise exception 'INVALID_SLUG';
  end if;
  if public.is_reserved_slug(v_slug) then
    raise exception 'SLUG_RESERVED';
  end if;
  if v_sport !~ '^[a-z][a-z0-9_]{1,31}$' then
    raise exception 'INVALID_SPORT';
  end if;
  if v_country !~ '^[A-Z]{2}$' then
    raise exception 'INVALID_COUNTRY';
  end if;
  if v_currency not in ('CHF', 'EUR', 'USD') then
    raise exception 'INVALID_CURRENCY';
  end if;
  -- No language given: the country's first language.
  v_langs := public.country_default_languages(v_country);
  if v_locale = '' then v_locale := v_langs[1]; end if;
  if v_locale !~ '^[a-z]{2}(-[a-z]{2})?$' then
    raise exception 'INVALID_LOCALE';
  end if;
  v_locale := coalesce(public.canonical_language_tag(v_locale), v_locale);
  -- The chosen language first, then the country's languages.
  v_langs := array[v_locale] || array(select u.l from unnest(v_langs) with ordinality u(l, n) where u.l <> v_locale order by u.n);
  v_tz := public.country_default_timezone(v_country);
  if v_full is not null and char_length(v_full) > 120 then
    raise exception 'INVALID_FULL_NAME';
  end if;

  -- Sport packs: the chosen ones, else the pack matching the sport (if any).
  -- The first pack is the primary one (terminology).
  select coalesce(array_agg(x.c order by x.n), '{}') into v_packs
    from (select distinct on (lower(btrim(c))) lower(btrim(c)) as c, n
            from unnest(coalesce(p_sport_packs, '{}'::text[])) with ordinality u(c, n)
           where btrim(coalesce(c, '')) <> ''
           order by lower(btrim(c)), n) x;
  if cardinality(v_packs) = 0 and public.sport_pack_code_for_sport(v_sport) is not null then
    v_packs := array[public.sport_pack_code_for_sport(v_sport)];
  end if;
  if cardinality(v_packs) > 10 then
    raise exception 'INVALID_SPORT_PACK';
  end if;
  foreach v_pack in array v_packs loop
    if public.sport_pack_latest_version(v_pack) is null then
      raise exception 'INVALID_SPORT_PACK';
    end if;
  end loop;

  select * into v_plan from public.plans
   where code = coalesce(nullif(btrim(p_plan), ''), 'club')
     and is_active and is_public and not is_custom;
  if not found then
    raise exception 'INVALID_PLAN';
  end if;

  -- Serialise concurrent signups racing for the same slug.
  perform pg_advisory_xact_lock(hashtext('provision_tenant:' || v_slug));
  if exists (select 1 from public.organizations where lower(slug) = v_slug) then
    raise exception 'SLUG_TAKEN';
  end if;

  -- --- Create the tenant --------------------------------------------------
  -- Same time zone, language and plan in organizations, app_settings and
  -- subscriptions (SCALE-09).
  insert into public.organizations (name, slug, country, currency, sport, timezone, default_locale, supported_locales, plan)
  values (v_name, v_slug, v_country, v_currency, v_sport, v_tz, v_locale, v_langs, v_plan.code)
  returning id into v_org;

  insert into public.app_settings (org_id, currency, default_locale, enabled_locales, timezone)
  values (v_org, v_currency, v_locale, v_langs, v_tz)
  on conflict (org_id) do update
     set currency = excluded.currency, default_locale = excluded.default_locale,
         enabled_locales = excluded.enabled_locales, timezone = excluded.timezone;

  -- Re-home the signing-up profile into the new org and make it the admin.
  update public.profiles
     set org_id = v_org,
         full_name = coalesce(v_full, full_name),
         locale = v_locale,
         onboarding_completed_at = coalesce(onboarding_completed_at, now())
   where id = v_uid;

  insert into public.staff_roles (org_id, profile_id, role)
  values (v_org, v_uid, 'admin')
  on conflict (org_id, profile_id, role) do nothing;

  v_trial := now() + make_interval(days => v_plan.trial_days);
  insert into public.subscriptions (org_id, plan_code, status, currency, billing_interval, trial_ends_at)
  values (v_org, v_plan.code, 'trialing', v_currency, 'month', v_trial);

  insert into public.org_sport_packs (org_id, pack_code, pack_version, is_primary, created_by)
  select v_org, u.c, public.sport_pack_latest_version(u.c), u.n = 1, v_uid
    from unnest(v_packs) with ordinality u(c, n);

  insert into public.platform_audit_log (actor_id, action, org_id, details)
  values (v_uid, 'tenant.provisioned', v_org,
          jsonb_build_object('slug', v_slug, 'sport', v_sport, 'country', v_country,
                             'currency', v_currency, 'plan', v_plan.code, 'sport_packs', to_jsonb(v_packs),
                             'locale', v_locale, 'timezone', v_tz));

  return jsonb_build_object(
    'org_id', v_org,
    'slug', v_slug,
    'plan', v_plan.code,
    'sport_packs', to_jsonb(v_packs),
    'trial_ends_at', v_trial
  );
end;
$function$;

revoke all on function public.provision_tenant(text, text, text, text, text, text, text, text, text[]) from public, anon;
grant execute on function public.provision_tenant(text, text, text, text, text, text, text, text, text[]) to authenticated, service_role;

-- ======================================================================
-- >>> 20250420108800_harden_captured_objects.sql
-- ======================================================================
-- ============================================================================
-- SEC-03 follow-up: harden the production-only objects captured in
-- 20250420108400_capture_prod_drift.sql (security review of that capture).
-- See docs/audit/2026-12-20/fixes/SEC-03-hardening.md.
--
--   1. Table grants: anon loses every privilege on the 8 captured tables it
--      had; authenticated loses TRUNCATE / REFERENCES / TRIGGER on all 10.
--   2. Restrictive platform_tenant_isolation + platform_suspension_guard on
--      the 10 captured tables (same text as 20250420091700 section 9).
--   3. audit_trigger on growth_notes, growth_months, session_pulses,
--      player_badges, problem_reports (notes about minors, CLAUDE.md section 8);
--      free-text columns are redacted in the audit copy.
--   4. Org-scoped lookups: ride_on_roster() and growth_notes_shared() only
--      answer for the caller's org (service role excepted);
--      player_min_ride_age() / player_self_booking_min_age() are no longer
--      callable by signed-in users (only security-definer callers use them).
--   5. Trigger functions captured in 108400: no EXECUTE for anon/authenticated.
--   6. The 99 policies that call the my_*_ids() helpers and applied TO public
--      now apply TO authenticated (USING / WITH CHECK untouched: ALTER POLICY
--      ... TO only changes the roles), then anon loses EXECUTE on the 10
--      helpers.
--   7. player_self_join(): at most 5 calls per hour per signed-in user.
--
-- Additive and idempotent; no data is changed. Rollback (grants and policies
-- exactly as captured) is in the doc above.
-- ============================================================================

-- 1. Table grants -------------------------------------------------------------
revoke all on table public.growth_months    from anon;
revoke all on table public.growth_notes     from anon;
revoke all on table public.player_badges    from anon;
revoke all on table public.problem_reports  from anon;
revoke all on table public.session_pulses   from anon;
revoke all on table public.skill_tags       from anon;
revoke all on table public.ride_passengers  from anon;
revoke all on table public.ride_vehicles    from anon;

do $$
declare t text;
begin
  foreach t in array array[
    'attendance_sheet_reminders', 'growth_months', 'growth_notes', 'member_offers', 'player_badges',
    'problem_reports', 'ride_passengers', 'ride_vehicles', 'session_pulses', 'skill_tags'
  ] loop
    execute format('revoke all on table public.%I from public', t);
    execute format('revoke all on table public.%I from anon', t);
    execute format('revoke truncate, references, trigger on table public.%I from authenticated', t);
  end loop;
end $$;

-- 2. Restrictive tenant isolation + suspension guard (20250420091700 section 9)
do $$
declare t text;
begin
  foreach t in array array[
    'attendance_sheet_reminders', 'growth_months', 'growth_notes', 'member_offers', 'player_badges',
    'problem_reports', 'ride_passengers', 'ride_vehicles', 'session_pulses', 'skill_tags'
  ] loop
    execute format('drop policy if exists platform_tenant_isolation on public.%I', t);
    execute format(
      'create policy platform_tenant_isolation on public.%I as restrictive for all
         using (org_id = (select public.current_org_id()))
         with check (org_id = (select public.current_org_id()))', t);
    execute format('drop policy if exists platform_suspension_guard on public.%I', t);
    execute format(
      'create policy platform_suspension_guard on public.%I as restrictive for all
         using (not coalesce(org_id = any ((select public.suspended_org_ids())::uuid[]), false))
         with check (not coalesce(org_id = any ((select public.suspended_org_ids())::uuid[]), false))', t);
  end loop;
end $$;

-- 3. Audit trail on the development tables (notes about minors) -----------------
-- The audit copy keeps who / when / which row; free text is redacted (the
-- "_changed_sensitive" marker still records that it changed). Existing cases
-- are unchanged (last definition: 20250420107900).
create or replace function public.audit_sensitive_columns(p_table text)
returns text[]
language sql
immutable
set search_path = public
as $$
  select case p_table
    when 'athlete_medical'  then array['allergies','conditions','medications','insurance',
                                       'emergency_contact_name','emergency_contact_phone','notes']
    when 'athlete_medical_submissions' then array['allergies','conditions','notes',
                                       'emergency_contact_name','emergency_contact_phone']
    when 'registrations'    then array['notes','cancellation_reason']
    when 'billing_entities' then array['iban','qr_iban']
    when 'invoices'         then array['billing_entity_snapshot']
    when 'growth_notes'     then array['note']
    when 'growth_months'    then array['glow_text','grow_text']
    when 'session_pulses'   then array['quick_cue']
    when 'problem_reports'  then array['message','device']
    else array[]::text[]
  end;
$$;

create or replace trigger trg_audit_growth_notes
  after insert or update or delete on public.growth_notes
  for each row execute function public.audit_trigger();
create or replace trigger trg_audit_growth_months
  after insert or update or delete on public.growth_months
  for each row execute function public.audit_trigger();
create or replace trigger trg_audit_session_pulses
  after insert or update or delete on public.session_pulses
  for each row execute function public.audit_trigger();
create or replace trigger trg_audit_player_badges
  after insert or update or delete on public.player_badges
  for each row execute function public.audit_trigger();
create or replace trigger trg_audit_problem_reports
  after insert or update or delete on public.problem_reports
  for each row execute function public.audit_trigger();

-- 4. Org-scoped lookups --------------------------------------------------------
-- Production body plus the org filter (service role excepted).
CREATE OR REPLACE FUNCTION public.ride_on_roster(p_team uuid, p_athlete uuid)
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select exists (select 1 from public.team_memberships
                  where team_id = p_team and athlete_id = p_athlete and status <> 'inactive'
                    and (org_id = public.current_org_id() or public.is_service_caller()));
$function$;

CREATE OR REPLACE FUNCTION public.growth_notes_shared(p_athlete uuid)
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select coalesce((select a.share_self_eval or public.growth_age(a.dob, current_date) < 15
                     from public.athletes a
                    where a.id = p_athlete
                      and (a.org_id = public.current_org_id() or public.is_service_caller())), false);
$function$;

-- Only security-definer functions call these (game_day, player_can_ride_alone,
-- player_self_join); no client code or policy does. Definer callers run as
-- the owner, so they keep working without the authenticated grant.
revoke execute on function public.player_min_ride_age(uuid) from public, anon, authenticated;
grant  execute on function public.player_min_ride_age(uuid) to service_role;
revoke execute on function public.player_self_booking_min_age(uuid) from public, anon, authenticated;
grant  execute on function public.player_self_booking_min_age(uuid) to service_role;

-- 5. Trigger functions captured or redefined in 108400 ---------------------------
-- A trigger function cannot be called as an RPC and EXECUTE is not checked
-- when a trigger fires (SEC-02); the grant is noise, so it goes.
do $$
declare s text;
begin
  foreach s in array array[
    'public.member_offers_check_program()', 'public.program_applications_team_rules()',
    'public.ride_rsvp_guard()', 'public.ride_rsvp_release()', 'public.ta_reply_to_absence()',
    'public.billing_link_activity_trigger()'
  ] loop
    if to_regprocedure(s) is not null then
      execute format('revoke execute on function %s from public, anon, authenticated', s);
      execute format('grant execute on function %s to service_role', s);
    end if;
  end loop;
end $$;

-- 6. Policies that call the my_*_ids() helpers: TO public -> TO authenticated ----
-- ALTER POLICY ... TO changes only the roles; USING / WITH CHECK, command and
-- permissive flag are kept. Every expression needs a signed-in user (auth.uid()
-- or current_org_id()), so anon saw no row through them before either.
do $$
declare r record; n int := 0;
begin
  for r in
    select * from (values
    ('ai_assistant_addons',               'ai_assistant_addons_select'),
    ('applied_discounts',                 'applied_discounts_select'),
    ('athlete_guardian_links',            'athlete_guardian_links_select'),
    ('athlete_link_invitations',          'athlete_link_invitations_select'),
    ('athlete_medical',                   'medical_guardian_write'),
    ('athlete_training_profiles',         'atp_insert'),
    ('athlete_training_profiles',         'atp_select'),
    ('athlete_training_profiles',         'atp_update'),
    ('athletes',                          'athletes_guardian_write'),
    ('athletes',                          'athletes_link_select'),
    ('athletes',                          'athletes_select'),
    ('attendance_correction_requests',    'attendance_correction_requests_select'),
    ('attendance_sessions',               'att_sessions_select'),
    ('autopay_charges',                   'autopay_charges_select'),
    ('autopay_mandates',                  'autopay_mandates_select'),
    ('carpool_offers',                    'carpool_offers_insert'),
    ('carpool_requests',                  'carpool_requests_insert'),
    ('club_approval_requests',            'club_approval_requests_select'),
    ('consent_acceptances',               'consent_acc_insert'),
    ('consent_acceptances',               'consent_acc_select'),
    ('contracts',                         'contracts_select'),
    ('deletion_requests',                 'deletion_requests_insert'),
    ('deletion_requests',                 'deletion_requests_select'),
    ('documents',                         'documents_select'),
    ('documents',                         'documents_write'),
    ('evaluations',                       'evaluations_delete'),
    ('evaluations',                       'evaluations_insert'),
    ('evaluations',                       'evaluations_select'),
    ('evaluations',                       'evaluations_update'),
    ('event_athlete_stats',               'event_athlete_stats_select'),
    ('event_rsvps',                       'event_rsvps_guardian_insert'),
    ('event_rsvps',                       'event_rsvps_guardian_update'),
    ('event_rsvps',                       'event_rsvps_player_insert'),
    ('event_rsvps',                       'event_rsvps_player_update'),
    ('event_rsvps',                       'event_rsvps_select'),
    ('events',                            'events_select'),
    ('events',                            'events_write'),
    ('families',                          'families_guardian_update'),
    ('families',                          'families_select'),
    ('family_consent_events',             'family_consent_events_insert'),
    ('family_consent_events',             'family_consent_events_select'),
    ('family_credit_entries',             'family_credit_select'),
    ('family_members',                    'family_members_select'),
    ('form_submissions',                  'form_submissions_insert'),
    ('form_submissions',                  'form_submissions_select'),
    ('game_results',                      'game_results_select'),
    ('invoice_adjustments',               'invoice_adjustments_select'),
    ('invoice_items',                     'invoice_items_select'),
    ('invoices',                          'invoices_select'),
    ('kit_assignments',                   'kit_assignments_select'),
    ('member_cards',                      'member_cards_select'),
    ('membership_payers',                 'membership_payers_select'),
    ('memberships',                       'memberships_select'),
    ('nutrition_plan_assignments',        'npa_delete'),
    ('nutrition_plan_assignments',        'npa_insert'),
    ('nutrition_plan_assignments',        'npa_select'),
    ('nutrition_plan_assignments',        'npa_update'),
    ('nutrition_plans',                   'nutrition_plans_insert'),
    ('nutrition_plans',                   'nutrition_plans_update'),
    ('payment_plan_installments',         'payment_plan_installments_select'),
    ('payment_plans',                     'payment_plans_select'),
    ('payments',                          'payments_select'),
    ('player_season_reviews',             'player_season_reviews_select'),
    ('program_applications',              'program_applications_select'),
    ('program_sessions',                  'program_sessions_select'),
    ('recurring_plan_pauses',             'recurring_plan_pauses_select'),
    ('refund_requests',                   'refund_requests_select'),
    ('registration_answers',              'registration_answers_select'),
    ('registrations',                     'registrations_guardian_cancel'),
    ('registrations',                     'registrations_guardian_insert'),
    ('registrations',                     'registrations_select'),
    ('shop_order_items',                  'shop_order_items_select'),
    ('shop_orders',                       'shop_orders_select'),
    ('team_absence_reports',              'team_absence_reports_select'),
    ('team_coaches',                      'team_coaches_select'),
    ('team_membership_periods',           'team_membership_periods_select'),
    ('team_memberships',                  'team_memberships_select'),
    ('team_memberships',                  'team_memberships_write'),
    ('teams',                             'teams_select'),
    ('training_bookings',                 'bookings_guardian_insert'),
    ('training_bookings',                 'bookings_select'),
    ('training_bookings',                 'bookings_write'),
    ('training_credits',                  'credits_select'),
    ('training_package_purchases',        'tpp_select'),
    ('training_plan_assignments',         'tpa_delete'),
    ('training_plan_assignments',         'tpa_insert'),
    ('training_plan_assignments',         'tpa_select'),
    ('training_plan_assignments',         'tpa_update'),
    ('training_plan_completions',         'tpc_delete'),
    ('training_plan_completions',         'tpc_insert'),
    ('training_plan_completions',         'tpc_select'),
    ('training_plan_completions',         'tpc_update'),
    ('training_sessions',                 'training_sessions_select'),
    ('waitlist_entries',                  'waitlist_entries_insert'),
    ('waitlist_entries',                  'waitlist_entries_select'),
    ('wellness_checkins',                 'wellness_delete'),
    ('wellness_checkins',                 'wellness_insert'),
    ('wellness_checkins',                 'wellness_select'),
    ('wellness_checkins',                 'wellness_update')
    ) as v(tbl, pol)
  loop
    if exists (select 1 from pg_policies where schemaname = 'public' and tablename = r.tbl and policyname = r.pol) then
      execute format('alter policy %I on public.%I to authenticated', r.pol, r.tbl);
      n := n + 1;
    else
      raise notice 'SEC-03 hardening: policy %.% not found, skipped', r.tbl, r.pol;
    end if;
  end loop;
  raise notice 'SEC-03 hardening: % policies scoped to authenticated', n;
end $$;

-- Safety net: no policy in ANY schema (storage included) may still let anon or
-- public evaluate a my_*_ids() helper; otherwise revoking anon EXECUTE below
-- would turn anonymous reads into "permission denied". Abort instead.
do $$
declare v text;
begin
  select string_agg(schemaname || '.' || tablename || '.' || policyname, ', ') into v
    from pg_policies
   where (coalesce(qual, '') || ' ' || coalesce(with_check, '')) ~ 'my_[a-z_]+_ids\('
     and roles && array['public', 'anon']::name[];
  if v is not null then
    raise exception 'SEC-03 hardening: policies still apply my_*_ids() to anon/public: %', v;
  end if;
end $$;

revoke execute on function public.my_coach_program_ids()      from public, anon;
revoke execute on function public.my_coach_team_ids()         from public, anon;
revoke execute on function public.my_coached_athlete_ids()    from public, anon;
revoke execute on function public.my_guarded_athlete_ids()    from public, anon;
revoke execute on function public.my_guarded_family_ids()     from public, anon;
revoke execute on function public.my_guardian_program_ids()   from public, anon;
revoke execute on function public.my_guardian_team_ids()      from public, anon;
revoke execute on function public.my_linked_athlete_ids(text) from public, anon;
revoke execute on function public.my_readable_event_ids()     from public, anon;
revoke execute on function public.my_viewer_session_ids()     from public, anon;

-- 7. player_self_join(): rate limit (production body otherwise verbatim) ---------
CREATE OR REPLACE FUNCTION public.player_self_join(p_org_slug text, p_payload jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_me     uuid := auth.uid();
  v_org    uuid;
  v_cur    uuid;
  v_first  text := btrim(coalesce(p_payload->>'first_name', ''));
  v_last   text := btrim(coalesce(p_payload->>'last_name', ''));
  v_gender text := lower(nullif(btrim(coalesce(p_payload->>'gender', '')), ''));
  v_gname  text := btrim(coalesce(p_payload->>'guardian_name', ''));
  v_gemail citext := nullif(lower(btrim(coalesce(p_payload->>'guardian_email', ''))), '');
  v_gphone text := nullif(btrim(coalesce(p_payload->>'guardian_phone', '')), '');
  v_dob    date;
  v_age    int;
  v_ath    uuid;
  v_fam    uuid;
  v_req    uuid;
begin
  if v_me is null then raise exception 'NOT_AUTHENTICATED' using errcode = '42501'; end if;
  v_org := public.gc_org_from_slug(p_org_slug);
  if v_org is null then raise exception 'CLUB_NOT_FOUND' using errcode = 'P0002'; end if;
  -- SEC-03 hardening (20250420108800): at most 5 calls per hour per signed-in
  -- user. Every successful call writes one 'participant.self_join' audit row
  -- (below); the lookup uses idx_audit_logs_org (org_id, created_at desc).
  if (select count(*) from public.audit_logs l
       where l.org_id = v_org and l.created_at > now() - interval '1 hour'
         and l.actor_id = v_me and l.action = 'participant.self_join') >= 5 then
    raise exception 'RATE_LIMITED' using errcode = 'P0001';
  end if;

  -- Already this club's player: reuse the record (idempotent).
  select a.id into v_ath from public.athletes a
   where a.org_id = v_org and a.player_profile_id = v_me and a.archived_at is null limit 1;

  if v_ath is null then
    -- Parents and staff book through their own app, never as a self-booking player.
    if exists (select 1 from public.family_members fm join public.families f on f.id = fm.family_id
                where fm.profile_id = v_me and f.org_id = v_org)
       or exists (select 1 from public.staff_roles where profile_id = v_me and org_id = v_org) then
      raise exception 'ADULT_ACCOUNT' using errcode = 'P0001';
    end if;
    select org_id into v_cur from public.profiles where id = v_me;
    if v_cur is not null and v_cur <> v_org then raise exception 'OTHER_CLUB' using errcode = 'P0001'; end if;

    if length(v_first) = 0 or length(v_first) > 80 or length(v_last) = 0 or length(v_last) > 80 then
      raise exception 'NAME_REQUIRED' using errcode = 'P0001';
    end if;
    v_dob := public.participant_read_dob(p_payload, v_org);
    v_age := extract(year from age(public.ta_today(v_org), v_dob))::int;
    if v_age < public.player_self_booking_min_age(v_org) then raise exception 'TOO_YOUNG' using errcode = 'P0001'; end if;
    if v_age >= 18 then raise exception 'ADULT_AGE' using errcode = 'P0001'; end if;
    if v_gender is null or v_gender not in ('male', 'female') then raise exception 'INVALID_SEX' using errcode = 'P0001'; end if;

    -- A child already known to the club is never claimed by a self sign-up
    -- (the parent sets up the phone from their app instead).
    if exists (select 1 from public.participant_matches(v_org, v_first, v_last, v_dob, v_me)) then
      raise exception 'ALREADY_IN_CLUB' using errcode = 'P0001';
    end if;
  end if;

  if length(v_gname) = 0 or length(v_gname) > 140 then raise exception 'GUARDIAN_NAME_REQUIRED' using errcode = 'P0001'; end if;
  if v_gemail is null or length(v_gemail) > 254 or v_gemail !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' then
    raise exception 'GUARDIAN_EMAIL_REQUIRED' using errcode = 'P0001';
  end if;
  if v_gphone is not null and length(v_gphone) > 40 then raise exception 'TOO_LONG' using errcode = 'P0001'; end if;
  if v_gemail = public.gc_auth_email() or v_gemail = (select email from public.profiles where id = v_me) then
    raise exception 'GUARDIAN_IS_BOOKER' using errcode = 'P0001';
  end if;

  if v_ath is null then
    update public.profiles set org_id = v_org where id = v_me and org_id is null;
    -- Holding guest family with NO members until the guardian consents.
    insert into public.families (org_id, name, contact_name, contact_email, phone, membership_status)
    values (v_org, left(v_gname, 120), v_gname, v_gemail, v_gphone, 'guest')
    returning id into v_fam;
    insert into public.athletes (org_id, family_id, first_name, last_name, dob, gender, status)
    values (v_org, v_fam, v_first, v_last, v_dob, v_gender, 'active')
    returning id into v_ath;
    if not public.ta_link_player(v_ath, v_me, v_org) then raise exception 'LINK_FAILED' using errcode = 'P0001'; end if;
    insert into public.participant_bookers (org_id, athlete_id, profile_id, scope, relation, display_name, display_dob)
    values (v_org, v_ath, v_me, 'status_only', 'self', left(v_first || ' ' || v_last, 170), v_dob)
    on conflict (athlete_id, profile_id) do update set relation = 'self';
  elsif not exists (select 1 from public.participant_bookers where athlete_id = v_ath and profile_id = v_me) then
    -- A player linked by their parent (QR) books for themselves: the guardian still consents per booking.
    insert into public.participant_bookers (org_id, athlete_id, profile_id, scope, relation, display_name, display_dob)
    select v_org, a.id, v_me, 'status_only', 'self', left(a.first_name || ' ' || a.last_name, 170), a.dob
      from public.athletes a where a.id = v_ath
    on conflict (athlete_id, profile_id) do nothing;
  end if;

  perform public.gc_expire_due(null);
  select id into v_req from public.guardian_consent_requests
   where org_id = v_org and athlete_id = v_ath and booker_profile_id = v_me and status = 'pending';
  if v_req is null then
    insert into public.guardian_consent_requests
      (org_id, athlete_id, booker_profile_id, guardian_name, guardian_email, guardian_phone, relation, existing_child)
    -- A player whose family already has guardians (set up by QR): the request goes to them.
    values (v_org, v_ath, v_me, v_gname, v_gemail, v_gphone, 'self',
            exists (select 1 from public.family_members fm join public.athletes a on a.family_id = fm.family_id where a.id = v_ath))
    returning id into v_req;
  else
    update public.guardian_consent_requests
       set guardian_name = v_gname, guardian_email = v_gemail, guardian_phone = v_gphone
     where id = v_req and token_hash is null;
  end if;

  insert into public.audit_logs (org_id, actor_id, action, target_table, target_id, new_data)
  values (v_org, v_me, 'participant.self_join', 'athletes', v_ath, jsonb_build_object('consent_request_id', v_req));

  return jsonb_build_object('ok', true, 'athlete_id', v_ath, 'consent_request_id', v_req);
end $function$;


-- ======================================================================
-- >>> 20250420108900_payment_routing_hardening.sql
-- ======================================================================
-- ============================================================================
-- Payment routing hardening (security review of 20250420108500, 2026-12-22).
--
-- Founder rule: card / TWINT only for the online entity (the Sàrl); the
-- Association's invoices are paid by bank transfer / Swiss QR-bill only.
--
--   S1  Autopay never charges an invoice that is not routed online:
--         * plans_cron_work: the 'charges' list only holds instalments whose
--           invoice is routed to the connected account; bank-only instalments
--           get the normal (QR-bill) reminders before and after the due date,
--           also if an earlier attempt left autopay_status = 'failed';
--         * autopay_begin_charge: refuses (returns null, claims nothing) for a
--           bank-only invoice, whatever the caller passes.
--   S3  invoice_online_account: an invoice without an issuing entity in a
--       single-entity org follows that entity's online flag (an offline
--       single entity means bank / QR-bill only). An org without any entity
--       keeps the account (nothing to route).
--   N5  payments_entity_route_flag: a Stripe payment on the platform account
--       (stripe_account_id null) is flagged too when the invoice is bank-only
--       or routed to the club account.
--   N6  billing_entities_online_guard: serialised per org with a transaction
--       advisory lock, so two concurrent "switch online" requests cannot both
--       pass the "no other online entity" check.
--
-- Additive and idempotent (create or replace only). No table change.
--
-- Definitions replaced here and their rollback bodies:
--   invoice_online_account, payments_entity_route_flag,
--   billing_entities_online_guard        -> 20250420108500 (same repo bodies)
--   plans_cron_work, autopay_begin_charge -> 20250420101000 (l.1498, l.1773);
--     compare pg_get_functiondef on production with the repo body in the dry
--     run before applying (rollback file:
--     docs/audit/2026-12-20/fixes/rollback/20250420108900_rollback.sql).
-- ============================================================================

-- S3. Which connected account may charge this invoice ------------------------
create or replace function public.invoice_online_account(p_invoice uuid, p_org uuid)
returns text language sql stable security definer set search_path = public as $$
  with i as (
    select i.billing_entity_id, i.billing_entity_snapshot as snap
      from public.invoices i where i.id = p_invoice and i.org_id = p_org
  ), o as (
    select nullif(btrim(o.payment_settings->'stripe'->>'account_id'), '') as acct,
           (select count(*) from public.billing_entities e where e.org_id = o.id) as n_entities,
           (select count(*) from public.billing_entities e where e.org_id = o.id and e.accepts_online_payments) as n_online
      from public.organizations o where o.id = p_org
  )
  select case
           when o.acct is null then null
           -- No issuing entity recorded: only an org with no entity at all, or
           -- with exactly one entity that takes online payments.
           when i.billing_entity_id is null then
             case when o.n_entities = 0 then o.acct
                  when o.n_entities = 1 and o.n_online = 1 then o.acct end
           when o.n_online <> 1 then null
           when exists (select 1 from public.billing_entities e
                         where e.id = i.billing_entity_id and e.org_id = p_org and e.accepts_online_payments)
                and coalesce((i.snap->>'accepts_online_payments')::boolean, true)
             then o.acct
         end
    from i cross join o
$$;
revoke all on function public.invoice_online_account(uuid, uuid) from public, anon, authenticated;
grant execute on function public.invoice_online_account(uuid, uuid) to service_role;

-- N6. One online collector per org, serialised per org --------------------------
create or replace function public.billing_entities_online_guard()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if not new.accepts_online_payments then return new; end if;
  if tg_op = 'UPDATE' and old.accepts_online_payments and new.org_id = old.org_id then return new; end if;
  -- Two transactions switching two entities online at the same time would each
  -- see the other's row as still offline. The lock is held until commit, and the
  -- check below reads a fresh snapshot after it (read committed).
  perform pg_advisory_xact_lock(hashtext('billing_entities_online:' || new.org_id::text));
  if exists (select 1 from public.billing_entities e
              where e.org_id = new.org_id and e.id <> new.id and e.accepts_online_payments) then
    if tg_op = 'INSERT' then
      -- The column defaults to true; a second entity starts as bank / QR-bill only.
      new.accepts_online_payments := false;
      return new;
    end if;
    raise exception 'ONLINE_ENTITY_EXISTS: another billing entity of this organisation already takes card and TWINT payments'
      using errcode = 'P0001';
  end if;
  return new;
end $$;

-- N5. Flag a Stripe payment that did not arrive on the routed account ----------
create or replace function public.payments_entity_route_flag()
returns trigger language plpgsql security definer set search_path = public as $$
declare
  v_route text;
  v_stripe boolean := new.stripe_account_id is not null
                      or new.stripe_payment_intent_id is not null
                      or new.stripe_charge_id is not null;
begin
  if not v_stripe or coalesce(new.amount_chf, 0) <= 0 or new.invoice_id is null then return new; end if;
  begin
    v_route := public.invoice_online_account(new.invoice_id, new.org_id);
    -- Flag: any Stripe money on a bank-only invoice (club or platform account),
    -- or money on an account other than the routed one (incl. the platform).
    if v_route is null or new.stripe_account_id is distinct from v_route then
      insert into public.data_review_flags (org_id, entity_table, entity_id, reason_code, details)
      values (new.org_id, 'invoices', new.invoice_id, 'PAYMENT_ENTITY_MISMATCH',
              jsonb_build_object('payment_id', new.id, 'method', new.method::text,
                                 'platform_account', new.stripe_account_id is null,
                                 'bank_only_invoice', v_route is null))
      on conflict do nothing;
    end if;
  exception when others then
    -- A flag must never stop money from being booked.
    raise warning 'payments_entity_route_flag: %', sqlerrm;
  end;
  return new;
end $$;

-- S1a. Cron work list: autopay only for invoices routed online ------------------
create or replace function public.plans_cron_work(p_org uuid, p_today date default current_date)
returns jsonb
language plpgsql
stable
security definer
set search_path = public
as $$
declare
  s        public.payment_plan_settings;
  v_rows   jsonb;
begin
  if not public.is_service_caller() then raise exception 'NOT_AUTHORIZED' using errcode = 'P0001'; end if;
  s := public.plan_settings(p_org);

  with base as (
    select i.id as installment_id, i.plan_id, i.invoice_id, p.family_id, i.seq, p.kind, p.installment_count,
           i.due_date, i.currency, public.installment_outstanding(i.id) as outstanding,
           i.reminded_before_at, i.overdue_reminded_at, i.autopay_status, i.autopay_next_on, i.autopay_attempts,
           p.autopay as plan_autopay, inv.number as invoice_number, inv.reminders_paused, inv.locale,
           m.id as mandate_id, m.enabled as mandate_enabled,
           public.invoice_online_account(i.invoice_id, p_org) is not null as online
      from public.payment_plan_installments i
      join public.payment_plans p on p.id = i.plan_id
      join public.invoices inv on inv.id = i.invoice_id
      left join public.autopay_mandates m on m.family_id = p.family_id and m.status = 'active' and m.org_id = p_org
     where i.org_id = p_org and p.status = 'active'
       and i.status in ('scheduled','invoiced')
       and inv.status::text not in ('paid','cancelled','void','written_off','refunded','draft')
  )
  select jsonb_build_object(
    'remind_before', coalesce((select jsonb_agg(to_jsonb(b) - 'online' order by b.due_date) from base b
       where b.outstanding > 0 and b.reminded_before_at is null and not b.reminders_paused
         and b.due_date > p_today and b.due_date <= p_today + s.remind_before_days
         and not (b.online and b.mandate_id is not null and b.mandate_enabled and b.plan_autopay and s.autopay_enabled)), '[]'::jsonb),
    'overdue', coalesce((select jsonb_agg(to_jsonb(b) - 'online' order by b.due_date) from base b
       where b.outstanding > 0 and not b.reminders_paused and b.due_date < p_today
         and (not b.online or b.autopay_status is null or b.autopay_status in ('fallback','requires_action','succeeded'))
         and (b.overdue_reminded_at is null or b.overdue_reminded_at < (p_today - s.overdue_repeat_days)::timestamptz)), '[]'::jsonb),
    'charges', coalesce((select jsonb_agg(to_jsonb(b) - 'online' order by b.due_date) from base b
       where s.autopay_enabled and b.online and b.outstanding > 0 and b.mandate_id is not null and b.mandate_enabled and b.plan_autopay
         and b.due_date <= p_today
         and (b.autopay_status is null or b.autopay_status = 'failed')
         and (b.autopay_next_on is null or b.autopay_next_on <= p_today)), '[]'::jsonb),
    'expiring', coalesce((select jsonb_agg(jsonb_build_object('mandate_id', m.id, 'family_id', m.family_id,
                                                          'exp_month', m.card_exp_month, 'exp_year', m.card_exp_year))
       from public.autopay_mandates m
      where m.org_id = p_org and m.status = 'active' and m.expiry_notified_at is null
        and m.card_exp_year is not null and m.card_exp_month is not null
        and make_date(m.card_exp_year, m.card_exp_month, 1) <= (date_trunc('month', p_today) + interval '1 month')::date), '[]'::jsonb),
    'settings', jsonb_build_object('autopay_enabled', s.autopay_enabled, 'retry_days', to_jsonb(s.retry_days),
                                   'remind_before_days', s.remind_before_days))
  into v_rows;
  return v_rows;
end;
$$;

-- S1b. Claim a charge only for an invoice routed online -------------------------
create or replace function public.autopay_begin_charge(p_installment uuid, p_today date default current_date)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  i        public.payment_plan_installments;
  p        public.payment_plans;
  m        public.autopay_mandates;
  inv      public.invoices;
  s        public.payment_plan_settings;
  v_amt    numeric;
  v_att    int;
  v_key    text;
  v_id     uuid;
begin
  if not public.is_service_caller() then raise exception 'NOT_AUTHORIZED' using errcode = 'P0001'; end if;
  select * into i from public.payment_plan_installments where id = p_installment for update skip locked;
  if not found then return null; end if;
  select * into p from public.payment_plans where id = i.plan_id;
  s := public.plan_settings(i.org_id);
  if not s.autopay_enabled or p.status <> 'active' or not p.autopay or i.status not in ('scheduled','invoiced')
     or i.due_date > p_today
     or coalesce(i.autopay_status, '') in ('processing','requires_action','fallback','succeeded')
     or (i.autopay_next_on is not null and i.autopay_next_on > p_today) then
    return null;
  end if;
  select * into m from public.autopay_mandates
   where family_id = p.family_id and org_id = i.org_id and status = 'active' and enabled;
  if not found or m.stripe_customer_id is null or m.stripe_payment_method_id is null then return null; end if;
  select * into inv from public.invoices where id = i.invoice_id;
  if inv.status::text in ('paid','cancelled','void','written_off','refunded','draft') then return null; end if;
  -- Entity routing: a bank / QR-bill-only invoice is never charged to a card.
  if public.invoice_online_account(i.invoice_id, i.org_id) is null then return null; end if;

  v_amt := least(public.installment_outstanding(i.id),
                 public.invoice_amount_due(i.invoice_id) - public.invoice_net_paid(i.invoice_id));
  if v_amt is null or v_amt <= 0 then return null; end if;

  v_att := i.autopay_attempts + 1;
  if v_att - i.autopay_round_start > 1 + cardinality(s.retry_days) then return null; end if;
  v_key := 'autopay:' || i.id || ':' || v_att;
  insert into public.autopay_charges (org_id, family_id, mandate_id, installment_id, invoice_id, amount, currency, attempt, idempotency_key)
  values (i.org_id, p.family_id, m.id, i.id, i.invoice_id, v_amt, i.currency, v_att, v_key)
  on conflict (idempotency_key) do nothing
  returning id into v_id;
  if v_id is null then return null; end if;

  update public.payment_plan_installments
     set autopay_status = 'processing', autopay_attempts = v_att,
         autopay_first_on = coalesce(autopay_first_on, p_today), autopay_next_on = null
   where id = i.id;

  return jsonb_build_object(
    'charge_id', v_id, 'attempt', v_att, 'idempotency_key', v_key, 'amount', v_amt, 'currency', i.currency,
    'org_id', i.org_id, 'family_id', p.family_id, 'installment_id', i.id, 'invoice_id', i.invoice_id,
    'invoice_number', inv.number, 'seq', i.seq, 'plan_kind', p.kind, 'installment_count', p.installment_count,
    'mandate_id', m.id, 'customer_id', m.stripe_customer_id, 'payment_method_id', m.stripe_payment_method_id);
end;
$$;

-- Service-only RPCs stay closed to clients; trigger functions are never called directly.
revoke all on function public.plans_cron_work(uuid, date) from public, anon, authenticated;
revoke all on function public.autopay_begin_charge(uuid, date) from public, anon, authenticated;
do $$ begin
  if exists (select 1 from pg_roles where rolname = 'service_role') then
    grant execute on function public.plans_cron_work(uuid, date) to service_role;
    grant execute on function public.autopay_begin_charge(uuid, date) to service_role;
  end if;
end $$;
revoke all on function public.billing_entities_online_guard() from public, anon, authenticated;
revoke all on function public.payments_entity_route_flag() from public, anon, authenticated;

-- ======================================================================
-- >>> 20250420109000_signup_leads_hardening.sql
-- ======================================================================
-- ============================================================================
-- Signup gate + platform leads hardening (security review of 20250420108600 /
-- 20250420108700). Additive and idempotent; 108600 and 108700 are unchanged.
--
-- WHAT THIS CHANGES
--   1. platform_lead_submit()
--        * a request without an IP hash goes into ONE shared, small bucket
--          (it used to skip the per-IP check);
--        * count-then-insert is serialised with pg_advisory_xact_lock, so
--          concurrent requests cannot all pass the same count.
--   2. platform_leads retention and erasure
--        * closed_at / anonymised_at columns (closed_at kept by a trigger);
--        * audit trigger -> platform_audit_log (lead id, status, changed column
--          NAMES only; never the personal data itself);
--        * direct UPDATE by clients is revoked: changes go through the checked
--          RPCs below (platform admins only);
--        * platform_lead_set_status(), platform_lead_erase() (delete or
--          anonymise), platform_leads_purge() (12 months after close, 24 months
--          if never closed), called daily by /api/platform/cron/usage.
--   3. platform_set_public_signup(): audited on/off switch for the console.
--      platform_settings.public_signup_enabled is THE gate (provision_tenant
--      enforces it). The env flag PUBLIC_SIGNUP_ENABLED only decides whether
--      the app shows the form.
--   4. set_org_sport_packs() / upgrade_org_sport_pack() refuse suspended orgs
--      (they are SECURITY DEFINER, so the restrictive suspension policy does
--      not apply to them).
-- ============================================================================

-- ---------------------------------------------------------------------------
-- 1. Columns, indexes, triggers
-- ---------------------------------------------------------------------------
alter table public.platform_leads add column if not exists closed_at timestamptz;
alter table public.platform_leads add column if not exists anonymised_at timestamptz;

-- Rows closed before this migration: best estimate of the close date.
update public.platform_leads set closed_at = updated_at where status = 'closed' and closed_at is null;

-- Shared no-IP bucket and the purge scan.
create index if not exists idx_platform_leads_noip on public.platform_leads(created_at desc)
  where ip_hash is null and anonymised_at is null;
create index if not exists idx_platform_leads_status on public.platform_leads(status, closed_at);

-- closed_at follows the status (set when closed, cleared when reopened).
create or replace function public.platform_leads_track_close()
returns trigger language plpgsql set search_path = public as $$
begin
  if new.status = 'closed' and (tg_op = 'INSERT' or old.status is distinct from 'closed') then
    new.closed_at := coalesce(new.closed_at, now());
  elsif new.status <> 'closed' then
    new.closed_at := null;
  end if;
  return new;
end $$;
revoke all on function public.platform_leads_track_close() from public, anon, authenticated;
drop trigger if exists trg_platform_leads_close on public.platform_leads;
create trigger trg_platform_leads_close before insert or update of status on public.platform_leads
  for each row execute function public.platform_leads_track_close();

-- Audit: who did what to which lead. No personal data in the log (column
-- names only, plus the status, which is not personal).
create or replace function public.platform_leads_audit()
returns trigger language plpgsql security definer set search_path = public as $$
declare
  v_changed text[];
begin
  if tg_op = 'UPDATE' then
    select coalesce(array_agg(n.key order by n.key), '{}') into v_changed
      from jsonb_each(to_jsonb(new)) n
     where n.key not in ('updated_at')
       and n.value is distinct from (to_jsonb(old) -> n.key);
    if cardinality(v_changed) = 0 then return new; end if;
  end if;
  insert into public.platform_audit_log (actor_id, action, details)
  values (auth.uid(), 'platform_lead.' || lower(tg_op),
          jsonb_strip_nulls(jsonb_build_object(
            'lead_id', coalesce(new.id, old.id),
            'old_status', case when tg_op <> 'INSERT' then old.status end,
            'new_status', case when tg_op <> 'DELETE' then new.status end,
            'changed', case when tg_op = 'UPDATE' then to_jsonb(v_changed) end,
            'anonymised', case when tg_op = 'UPDATE' and old.anonymised_at is null and new.anonymised_at is not null then true end)));
  return coalesce(new, old);
end $$;
revoke all on function public.platform_leads_audit() from public, anon, authenticated;
drop trigger if exists trg_platform_leads_audit on public.platform_leads;
create trigger trg_platform_leads_audit after insert or update or delete on public.platform_leads
  for each row execute function public.platform_leads_audit();

-- Clients read only (platform admins, RLS). Every change goes through an RPC.
drop policy if exists platform_leads_update on public.platform_leads;
revoke update, insert, delete on public.platform_leads from authenticated, anon;

-- ---------------------------------------------------------------------------
-- 2. Submit: shared no-IP bucket + advisory lock
-- ---------------------------------------------------------------------------
create or replace function public.platform_lead_limits()
returns jsonb language sql immutable as $$
  select jsonb_build_object('per_ip_10min', 3, 'per_ip_day', 10, 'per_hour', 200,
                            'no_ip_10min', 2, 'no_ip_day', 5);
$$;

create or replace function public.platform_lead_submit(
  p_name text, p_email text, p_organization text, p_consent boolean,
  p_phone text default null, p_role text default null, p_sport text default null, p_country text default null,
  p_athletes_band text default null, p_message text default null, p_locale text default null,
  p_source text default null, p_ip_hash text default null)
returns uuid language plpgsql volatile security definer set search_path = public as $$
declare
  v_id     uuid;
  v_limits jsonb := public.platform_lead_limits();
  v_hash   text := nullif(btrim(coalesce(p_ip_hash, '')), '');
begin
  if not public.staff_is_service_caller() then raise exception 'NOT_ALLOWED' using errcode = 'P0001'; end if;
  if not coalesce(p_consent, false) then raise exception 'CONSENT_REQUIRED' using errcode = 'P0001'; end if;

  -- One submission at a time: the counts below and the insert are atomic with
  -- respect to every other submission (low volume, so a single key is fine).
  perform pg_advisory_xact_lock(hashtext('platform_lead_submit'));

  if v_hash is not null then
    if (select count(*) from public.platform_leads where ip_hash = v_hash and created_at > now() - interval '10 minutes')
         >= (v_limits->>'per_ip_10min')::int
       or (select count(*) from public.platform_leads where ip_hash = v_hash and created_at > now() - interval '1 day')
         >= (v_limits->>'per_ip_day')::int then
      raise exception 'RATE_LIMITED' using errcode = 'P0001';
    end if;
  else
    -- No IP (header missing, or no hashing secret): one shared, small bucket.
    if (select count(*) from public.platform_leads
         where ip_hash is null and anonymised_at is null and created_at > now() - interval '10 minutes')
         >= (v_limits->>'no_ip_10min')::int
       or (select count(*) from public.platform_leads
         where ip_hash is null and anonymised_at is null and created_at > now() - interval '1 day')
         >= (v_limits->>'no_ip_day')::int then
      raise exception 'RATE_LIMITED' using errcode = 'P0001';
    end if;
  end if;
  if (select count(*) from public.platform_leads where created_at > now() - interval '1 hour') >= (v_limits->>'per_hour')::int then
    raise exception 'RATE_LIMITED' using errcode = 'P0001';
  end if;

  insert into public.platform_leads (name, email, phone, organization, role_title, sport, country, athletes_band,
                                     message, locale, source, consent_contact, ip_hash)
  values (btrim(p_name), lower(btrim(p_email)), nullif(btrim(coalesce(p_phone, '')), ''), btrim(p_organization),
          nullif(btrim(coalesce(p_role, '')), ''), nullif(lower(btrim(coalesce(p_sport, ''))), ''),
          nullif(upper(btrim(coalesce(p_country, ''))), ''), nullif(btrim(coalesce(p_athletes_band, '')), ''),
          nullif(btrim(coalesce(p_message, '')), ''), left(p_locale, 10), left(p_source, 200), true, v_hash)
  returning id into v_id;
  return v_id;
end $$;
revoke all on function public.platform_lead_submit(text, text, text, boolean, text, text, text, text, text, text, text, text, text) from public, anon, authenticated;
grant execute on function public.platform_lead_submit(text, text, text, boolean, text, text, text, text, text, text, text, text, text) to service_role;

-- ---------------------------------------------------------------------------
-- 3. Inbox RPCs (platform admins only)
-- ---------------------------------------------------------------------------
create or replace function public.platform_lead_set_status(p_lead uuid, p_status text)
returns jsonb language plpgsql volatile security definer set search_path = public as $$
declare
  v_status text := lower(btrim(coalesce(p_status, '')));
begin
  if auth.uid() is null or not public.is_platform_admin() then
    raise exception 'FORBIDDEN' using errcode = 'P0001';
  end if;
  if v_status not in ('new', 'contacted', 'qualified', 'closed') then
    raise exception 'INVALID_STATUS' using errcode = 'P0001';
  end if;
  update public.platform_leads set status = v_status, handled_by = auth.uid() where id = p_lead;
  if not found then raise exception 'NOT_FOUND' using errcode = 'P0001'; end if;
  return jsonb_build_object('id', p_lead, 'status', v_status);
end $$;

-- Erasure on request (nFADP / GDPR): delete the row, or anonymise it (keeps
-- the club name, sport, country, size band, status and dates for statistics).
create or replace function public.platform_lead_erase(p_lead uuid, p_mode text default 'delete')
returns jsonb language plpgsql volatile security definer set search_path = public as $$
declare
  v_mode text := lower(btrim(coalesce(p_mode, '')));
begin
  if auth.uid() is null or not public.is_platform_admin() then
    raise exception 'FORBIDDEN' using errcode = 'P0001';
  end if;
  if v_mode = 'delete' then
    delete from public.platform_leads where id = p_lead;
    if not found then raise exception 'NOT_FOUND' using errcode = 'P0001'; end if;
  elsif v_mode = 'anonymise' then
    update public.platform_leads
       set name = 'Erased', email = 'erased@invalid.invalid', phone = null, role_title = null, message = null,
           ip_hash = null, source = null, locale = null, handled_by = auth.uid(),
           anonymised_at = coalesce(anonymised_at, now())
     where id = p_lead;
    if not found then raise exception 'NOT_FOUND' using errcode = 'P0001'; end if;
  else
    raise exception 'INVALID_MODE' using errcode = 'P0001';
  end if;
  return jsonb_build_object('id', p_lead, 'mode', v_mode);
end $$;

-- Retention: closed leads 12 months after closing, never-closed leads 24 months
-- after they arrived. Service role (daily cron) or a platform admin.
create or replace function public.platform_leads_purge()
returns integer language plpgsql volatile security definer set search_path = public as $$
declare
  v_count integer;
begin
  if not (public.staff_is_service_caller() or (auth.uid() is not null and public.is_platform_admin())) then
    raise exception 'FORBIDDEN' using errcode = 'P0001';
  end if;
  delete from public.platform_leads
   where (status = 'closed' and coalesce(closed_at, updated_at) < now() - interval '12 months')
      or (status <> 'closed' and created_at < now() - interval '24 months');
  get diagnostics v_count = row_count;
  if v_count > 0 then
    insert into public.platform_audit_log (actor_id, action, details)
    values (auth.uid(), 'platform_lead.purge', jsonb_build_object('deleted', v_count));
  end if;
  return v_count;
end $$;

-- Signup switch for the console. The platform_settings audit trigger
-- (20250420108700) records the change with the actor.
create or replace function public.platform_set_public_signup(p_enabled boolean)
returns boolean language plpgsql volatile security definer set search_path = public as $$
begin
  if auth.uid() is null or not public.is_platform_admin() then
    raise exception 'FORBIDDEN' using errcode = 'P0001';
  end if;
  if p_enabled is null then raise exception 'INVALID_VALUE' using errcode = 'P0001'; end if;
  insert into public.platform_settings (key, value, updated_by)
  values ('public_signup_enabled', to_jsonb(p_enabled), auth.uid())
  on conflict (key) do update set value = excluded.value, updated_by = excluded.updated_by
    where public.platform_settings.value is distinct from excluded.value;
  return public.public_signup_enabled();
end $$;

revoke all on function public.platform_lead_set_status(uuid, text) from public, anon;
revoke all on function public.platform_lead_erase(uuid, text) from public, anon;
revoke all on function public.platform_leads_purge() from public, anon;
revoke all on function public.platform_set_public_signup(boolean) from public, anon;
grant execute on function public.platform_lead_set_status(uuid, text) to authenticated;
grant execute on function public.platform_lead_erase(uuid, text) to authenticated;
grant execute on function public.platform_leads_purge() to authenticated, service_role;
grant execute on function public.platform_set_public_signup(boolean) to authenticated;

-- ---------------------------------------------------------------------------
-- 4. Sport packs: suspended clubs cannot change their selection
--    (same bodies as 20250420108600 plus the suspension check)
-- ---------------------------------------------------------------------------
create or replace function public.set_org_sport_packs(p_codes text[], p_primary text default null)
returns jsonb language plpgsql volatile security definer set search_path = public as $$
declare
  v_org     uuid := public.current_org_id();
  v_codes   text[];
  v_primary text;
  v_code    text;
  v_ver     integer;
begin
  if auth.uid() is null or v_org is null or not public.is_admin() then
    raise exception 'NOT_AUTHORIZED' using errcode = 'P0001';
  end if;
  if v_org = any (public.suspended_org_ids()) then
    raise exception 'ORG_SUSPENDED' using errcode = 'P0001';
  end if;
  select coalesce(array_agg(distinct lower(btrim(c))), '{}') into v_codes
    from unnest(coalesce(p_codes, '{}'::text[])) c where btrim(coalesce(c, '')) <> '';
  if cardinality(v_codes) < 1 or cardinality(v_codes) > 10 then
    raise exception 'INVALID_SPORT_PACKS' using errcode = 'P0001';
  end if;
  v_primary := lower(btrim(coalesce(p_primary, '')));
  if v_primary = '' then
    v_primary := lower(btrim(p_codes[1]));
  end if;
  if not v_primary = any (v_codes) then
    raise exception 'INVALID_PRIMARY_PACK' using errcode = 'P0001';
  end if;

  -- Serialise concurrent saves for the same org.
  perform pg_advisory_xact_lock(hashtext('set_org_sport_packs:' || v_org::text));

  foreach v_code in array v_codes loop
    if not exists (select 1 from public.org_sport_packs where org_id = v_org and pack_code = v_code) then
      v_ver := public.sport_pack_latest_version(v_code);
      if v_ver is null then
        raise exception 'UNKNOWN_SPORT_PACK' using errcode = 'P0001';
      end if;
    end if;
  end loop;

  delete from public.org_sport_packs where org_id = v_org and not (pack_code = any (v_codes));
  update public.org_sport_packs set is_primary = false where org_id = v_org and is_primary and pack_code <> v_primary;
  foreach v_code in array v_codes loop
    insert into public.org_sport_packs (org_id, pack_code, pack_version, is_primary, created_by)
    values (v_org, v_code, public.sport_pack_latest_version(v_code), v_code = v_primary, auth.uid())
    on conflict (org_id, pack_code) do update set is_primary = excluded.is_primary
      where public.org_sport_packs.is_primary is distinct from excluded.is_primary;
  end loop;

  return jsonb_build_object('org_id', v_org, 'packs', to_jsonb(v_codes), 'primary', v_primary);
end $$;

create or replace function public.upgrade_org_sport_pack(p_code text)
returns integer language plpgsql volatile security definer set search_path = public as $$
declare
  v_org uuid := public.current_org_id();
  v_ver integer;
begin
  if auth.uid() is null or v_org is null or not public.is_admin() then
    raise exception 'NOT_AUTHORIZED' using errcode = 'P0001';
  end if;
  if v_org = any (public.suspended_org_ids()) then
    raise exception 'ORG_SUSPENDED' using errcode = 'P0001';
  end if;
  v_ver := public.sport_pack_latest_version(lower(btrim(coalesce(p_code, ''))));
  if v_ver is null then
    raise exception 'UNKNOWN_SPORT_PACK' using errcode = 'P0001';
  end if;
  update public.org_sport_packs set pack_version = v_ver
   where org_id = v_org and pack_code = lower(btrim(p_code)) and pack_version < v_ver;
  return v_ver;
end $$;

revoke all on function public.set_org_sport_packs(text[], text) from public, anon;
revoke all on function public.upgrade_org_sport_pack(text) from public, anon;
grant execute on function public.set_org_sport_packs(text[], text) to authenticated, service_role;
grant execute on function public.upgrade_org_sport_pack(text) to authenticated, service_role;

-- ======================================================================
-- >>> 20250420109100_contact_lead_no_ip_bucket.sql
-- ======================================================================
-- ============================================================================
-- Club "Contact us" leads: shared no-IP bucket + advisory lock (security
-- review SF-1). Additive and idempotent; 20250420100700 is unchanged.
--
-- contact_lead_submit() skipped the per-IP limits when the server passed no IP
-- hash (no trusted IP header, or CONTACT_FORM_SECRET missing), so only the
-- per-club hourly cap (100) applied. Same fix as platform_lead_submit()
-- (20250420109000):
--   * a request without an IP hash (null or blank) goes into ONE shared,
--     small bucket per club (3 per 10 minutes, 10 per day);
--   * count-then-insert is serialised per club with pg_advisory_xact_lock,
--     so concurrent requests cannot all pass the same count.
-- Signature, grants (service role only) and every other check are unchanged.
-- ============================================================================

-- The shared no-IP bucket scan.
create index if not exists idx_contact_leads_noip on public.contact_leads(org_id, created_at desc)
  where ip_hash is null;

-- Same keys as before plus the no-IP bucket (keep in sync with LEAD_LIMITS in
-- src/lib/messaging/rate-limit.ts).
create or replace function public.contact_lead_limits()
returns jsonb language sql immutable as $$
  select jsonb_build_object('per_ip_10min', 3, 'per_ip_day', 10, 'per_org_hour', 100,
                            'no_ip_10min', 3, 'no_ip_day', 10);
$$;

create or replace function public.contact_lead_submit(
  p_org uuid, p_name text, p_email text, p_phone text, p_message text, p_interest text,
  p_consent boolean, p_source text default null, p_locale text default null, p_ip_hash text default null,
  p_program uuid default null)
returns uuid language plpgsql volatile security definer set search_path = public as $$
declare
  v_id     uuid;
  v_limits jsonb := public.contact_lead_limits();
  v_hash   text := nullif(btrim(coalesce(p_ip_hash, '')), '');
begin
  if not public.staff_is_service_caller() then raise exception 'NOT_ALLOWED' using errcode = 'P0001'; end if;
  if not exists (select 1 from public.organizations where id = p_org) then raise exception 'ORG_NOT_FOUND' using errcode = 'P0001'; end if;
  if not coalesce(p_consent, false) then raise exception 'CONSENT_REQUIRED' using errcode = 'P0001'; end if;

  -- One submission per club at a time: the counts below and the insert are
  -- atomic with respect to every other submission for the same club.
  perform pg_advisory_xact_lock(hashtext('contact_lead_submit:' || p_org::text));

  if v_hash is not null then
    if (select count(*) from public.contact_leads where org_id = p_org and ip_hash = v_hash and created_at > now() - interval '10 minutes')
         >= (v_limits->>'per_ip_10min')::int
       or (select count(*) from public.contact_leads where org_id = p_org and ip_hash = v_hash and created_at > now() - interval '1 day')
         >= (v_limits->>'per_ip_day')::int then
      raise exception 'RATE_LIMITED' using errcode = 'P0001';
    end if;
  else
    -- No IP (header missing, or no hashing secret): one shared, small bucket per club.
    if (select count(*) from public.contact_leads where org_id = p_org and ip_hash is null and created_at > now() - interval '10 minutes')
         >= (v_limits->>'no_ip_10min')::int
       or (select count(*) from public.contact_leads where org_id = p_org and ip_hash is null and created_at > now() - interval '1 day')
         >= (v_limits->>'no_ip_day')::int then
      raise exception 'RATE_LIMITED' using errcode = 'P0001';
    end if;
  end if;
  if (select count(*) from public.contact_leads where org_id = p_org and created_at > now() - interval '1 hour')
       >= (v_limits->>'per_org_hour')::int then
    raise exception 'RATE_LIMITED' using errcode = 'P0001';
  end if;
  if p_program is not null and not exists (select 1 from public.programs where id = p_program and org_id = p_org) then
    p_program := null;
  end if;
  insert into public.contact_leads (org_id, name, email, phone, message, interest, program_id, source_page, locale, consent_contact, ip_hash)
    values (p_org, btrim(p_name), lower(btrim(p_email)), nullif(btrim(coalesce(p_phone, '')), ''), btrim(p_message),
            coalesce(p_interest, 'other'), p_program, left(p_source, 200), left(p_locale, 10), true, v_hash)
    returning id into v_id;
  return v_id;
end $$;

revoke all on function public.contact_lead_submit(uuid, text, text, text, text, text, boolean, text, text, text, uuid) from public, anon, authenticated;
grant execute on function public.contact_lead_submit(uuid, text, text, text, text, text, boolean, text, text, text, uuid) to service_role;

-- ======================================================================
-- Summary (inside the transaction, before the rollback)
-- ======================================================================
select setval('pg_temp.dry_new_tables_after',
         (select count(*) from pg_class where relnamespace = 'public'::regnamespace and relname = any (array['sport_packs','sport_pack_positions','sport_pack_stats','sport_pack_session_types','sport_pack_rubric_skills','sport_pack_season_phases','sport_pack_events','sport_pack_levels','sport_pack_terms','org_sport_packs','platform_settings','platform_leads']::name[])), true),
       setval('pg_temp.dry_provision_overloads',
         (select count(*) from pg_proc where proname = 'provision_tenant' and pronamespace = 'public'::regnamespace), true),
       setval('pg_temp.dry_myids_after',
         (select count(*) from pg_policies where (coalesce(qual, '') || coalesce(with_check, '')) ~ 'my_[a-z_]+_ids\(' and roles && array['public', 'anon']::name[]), true),
       setval('pg_temp.dry_policies_after', (select count(*) from pg_policies), true),
       setval('pg_temp.dry_anon_helpers_after',
         (select count(*) from pg_proc p where p.pronamespace = 'public'::regnamespace and p.proname ~ '^my_[a-z_]+_ids$'
             and has_function_privilege('anon', p.oid, 'execute')), true),
       setval('pg_temp.dry_sport_packs_after', (select count(*) from public.sport_packs), true),
       setval('pg_temp.dry_signup_after', (select public.public_signup_enabled()::int), true),
       setval('pg_temp.dry_completed', 1, true);

rollback;

-- The only result set the runner returns.
select (select last_value from pg_temp.dry_completed)            as completed,
       (select last_value from pg_temp.dry_new_tables_before)    as new_tables_before,
       (select last_value from pg_temp.dry_new_tables_after)     as new_tables_after,
       (select last_value from pg_temp.dry_provision_overloads)  as provision_tenant_overloads,
       (select last_value from pg_temp.dry_myids_before)         as my_ids_policies_public_before,
       (select last_value from pg_temp.dry_myids_after)          as my_ids_policies_public_after,
       (select last_value from pg_temp.dry_policies_before)      as policies_before,
       (select last_value from pg_temp.dry_policies_after)       as policies_after,
       (select last_value from pg_temp.dry_policies_after) - (select last_value from pg_temp.dry_policies_before) as policies_delta,
       (select last_value from pg_temp.dry_anon_helpers_after)   as anon_exec_my_ids_helpers_after,
       (select last_value from pg_temp.dry_sport_packs_after)    as sport_packs_after,
       (select last_value from pg_temp.dry_signup_after)         as public_signup_enabled_after,
       (select count(*) from pg_class where relnamespace = 'public'::regnamespace and relname = any (array['sport_packs','sport_pack_positions','sport_pack_stats','sport_pack_session_types','sport_pack_rubric_skills','sport_pack_season_phases','sport_pack_events','sport_pack_levels','sport_pack_terms','org_sport_packs','platform_settings','platform_leads']::name[])) as new_tables_now;
