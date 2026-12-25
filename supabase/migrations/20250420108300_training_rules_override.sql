-- ============================================================================
-- Training rules override (founder request 2026-12-20)
--
-- Coaches and admins can book a training that falls outside the season's
-- training window or inside a club training break, after an explicit
-- confirmation in the app ("Create anyway"). Such events carry
-- events.rules_override = true:
--   * events_training_window_guard skips the window and break checks for them;
--     the flag is only kept when the row really breaks a rule, only staff of
--     the event's club (admin, or coach of its team) or the service role can
--     turn it on, and every turn-on is audited (parents / players cannot write
--     events at all through RLS policy events_write; this is a second guard);
--   * ta_apply_break (club break added / changed, trigger
--     club_training_breaks_apply and RPC training_break_save) never cancels
--     them.
--
-- Additive and idempotent. Replaced definitions are the production ones as
-- of 2026-12-20 (see docs/audit/2026-12-20/fixes/TRAINING-override.md for
-- rollback).
-- ============================================================================

alter table public.events add column if not exists rules_override boolean not null default false;

comment on column public.events.rules_override is
  'Training booked on purpose outside the season training window or inside a club break (coach/admin confirmed). Window/break guard skipped; club breaks never cancel it.';

-- Recurring trainings: outside the training window or inside a break refused,
-- unless the row is an explicit, audited override by staff of the event's
-- club and team.
--   * rules_override may only be true when the row actually breaks a rule
--     (training outside the season window, or in a club break that applies);
--     otherwise it is silently stored as false (INSERT, false -> true, and
--     when an override row is moved / retyped / re-teamed).
--   * Turning it on (INSERT with true, UPDATE false -> true) needs the service
--     role, or the caller's own club and (admin, or coach of the event's team).
--     true -> false is always allowed.
--   * Each event turned on writes one audit_logs row 'events.rules_override'
--     (team, date, reason, break label: no personal data), so direct API
--     writes are audited as well as the app's.
create or replace function public.events_training_window_guard()
returns trigger language plpgsql security definer set search_path = public as $$
declare
  v_season uuid; v_start date; v_end date; v_day date;
  v_turn_on boolean := false; v_recheck boolean := false;
  v_out boolean := false; v_break text;
begin
  if new.rules_override is true then
    if tg_op = 'INSERT' then
      v_turn_on := true;
    else
      v_turn_on := old.rules_override is distinct from true;
    end if;
    v_recheck := v_turn_on;
    if not v_recheck then
      v_recheck := new.starts_at is distinct from old.starts_at or new.type is distinct from old.type
                   or new.season_id is distinct from old.season_id or new.team_id is distinct from old.team_id;
    end if;
  end if;

  if v_turn_on and not public.is_service_caller()
     and not (new.org_id = public.current_org_id()
              and (public.is_admin() or public.coach_coaches_team(new.team_id))) then
    raise exception 'NOT_AUTHORIZED' using errcode = 'P0001';
  end if;

  if v_recheck then
    if new.type = 'training' then
      v_season := coalesce(new.season_id, (select t.season_id from public.teams t where t.id = new.team_id));
      select s.training_starts_on, s.training_ends_on into v_start, v_end from public.seasons s where s.id = v_season;
      v_day := (new.starts_at at time zone public.ta_tz(new.org_id))::date;
      v_out := (v_start is not null and v_day < v_start) or (v_end is not null and v_day > v_end);
      if not v_out then
        select b.label into v_break from public.club_training_breaks b
         where b.org_id = new.org_id and v_day between b.starts_on and b.ends_on
           and (b.season_id is null or b.season_id = v_season)
         order by b.starts_on limit 1;
      end if;
    end if;
    if v_out or v_break is not null then
      if v_turn_on then
        perform public.ca_audit(new.org_id, 'events.rules_override', 'events', new.id,
          jsonb_build_object('op', lower(tg_op), 'team_id', new.team_id, 'date', v_day,
                             'reason', case when v_out then 'outside_window' else 'break' end,
                             'break_label', v_break));
      end if;
      return new;
    end if;
    -- Nothing to override: stored (and checked) as a normal event.
    new.rules_override := false;
  end if;

  if new.rules_override is true then return new; end if;
  if new.series_id is null or new.type <> 'training' then return new; end if;
  if tg_op = 'UPDATE' and new.starts_at is not distinct from old.starts_at and new.series_id is not distinct from old.series_id then
    return new;
  end if;
  v_season := coalesce(new.season_id, (select t.season_id from public.teams t where t.id = new.team_id));
  select s.training_starts_on, s.training_ends_on into v_start, v_end from public.seasons s where s.id = v_season;
  v_day := (new.starts_at at time zone public.ta_tz(new.org_id))::date;
  if (v_start is not null and v_day < v_start) or (v_end is not null and v_day > v_end) then
    raise exception 'TRAINING_OUTSIDE_SEASON_WINDOW' using errcode = 'P0001';
  end if;
  if tg_op = 'INSERT' and public.ta_in_break(new.org_id, v_season, v_day) then
    raise exception 'TRAINING_IN_BREAK' using errcode = 'P0001';
  end if;
  return new;
end;
$$;

-- The trigger also fires when rules_override itself changes (role guard).
drop trigger if exists trg_events_training_window on public.events;
create trigger trg_events_training_window
  before insert or update of starts_at, series_id, type, season_id, team_id, rules_override on public.events
  for each row execute function public.events_training_window_guard();

-- Cancel the trainings of a break, except the ones booked on purpose in it
-- (rules_override). Returns {cancelled: [ids], skipped_final: [ids]}.
create or replace function public.ta_apply_break(p_break uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  b       public.club_training_breaks%rowtype;
  v_ids   uuid[];
  v_skip  uuid[];
  v_id    uuid;
begin
  select * into b from public.club_training_breaks where id = p_break;
  if not found then return jsonb_build_object('cancelled', '[]'::jsonb, 'skipped_final', '[]'::jsonb); end if;
  select coalesce(array_agg(x.event_id) filter (where x.status <> 'cancelled' and not x.has_final_sheet), '{}'),
         coalesce(array_agg(x.event_id) filter (where x.status <> 'cancelled' and x.has_final_sheet), '{}')
    into v_ids, v_skip
    from public.ta_break_events(p_break) x
   where not exists (select 1 from public.events e where e.id = x.event_id and e.rules_override);
  if cardinality(v_ids) > 0 then
    update public.events set status = 'cancelled', cancel_reason = left(b.label, 500)
     where id = any(v_ids) and status <> 'cancelled' and not rules_override;
    foreach v_id in array v_ids loop
      perform public.ca_audit(b.org_id, 'event.cancel_break', 'events', v_id,
        jsonb_build_object('break_id', b.id, 'label', b.label, 'starts_on', b.starts_on, 'ends_on', b.ends_on));
    end loop;
  end if;
  return jsonb_build_object('cancelled', to_jsonb(v_ids), 'skipped_final', to_jsonb(v_skip));
end;
$$;

-- Same privileges as before (create or replace keeps them; restated for
-- fresh databases).
revoke all on function public.ta_apply_break(uuid) from public, anon, authenticated;
grant execute on function public.ta_apply_break(uuid) to service_role;
