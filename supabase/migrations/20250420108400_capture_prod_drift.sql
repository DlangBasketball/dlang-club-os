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
