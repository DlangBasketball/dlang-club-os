-- Players read their own Going / Maybe / Not going replies (player home shows
-- one-tap buttons). Writing already goes through set_event_rsvp, which allows
-- the player for themself (is_player_of_athlete). Guardians and staff unchanged.
drop policy if exists event_rsvps_player_select on public.event_rsvps;
create policy event_rsvps_player_select on public.event_rsvps for select
  using (org_id = public.current_org_id() and public.is_player_of_athlete(athlete_id));

-- Bring the repository in line with the live definition: players reply for
-- themselves (is_player_of_athlete); a NULL from any helper denies.
CREATE OR REPLACE FUNCTION public.set_event_rsvp(p_event uuid, p_athlete uuid, p_status rsvp_status, p_note text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_ev public.events%rowtype;
begin
  select * into v_ev from public.events where id = p_event;
  if not found or v_ev.org_id is distinct from public.current_org_id() then
    raise exception 'EVENT_NOT_FOUND' using errcode = 'P0002';
  end if;
  -- coalesce: a NULL from any helper (e.g. can_manage_event for a login with no staff role) must deny, never allow.
  if not coalesce(public.can_manage_event(p_event) or public.is_guardian_of_athlete(p_athlete) or public.is_player_of_athlete(p_athlete), false) then
    raise exception 'NOT_AUTHORIZED' using errcode = 'P0001';
  end if;
  if v_ev.team_id is not null and not exists (
    select 1 from public.team_memberships
    where team_id = v_ev.team_id and athlete_id = p_athlete and status <> 'inactive'
  ) then
    raise exception 'NOT_ON_TEAM' using errcode = 'P0001';
  end if;
  if v_ev.status in ('cancelled', 'completed') or v_ev.ends_at < now() then
    raise exception 'EVENT_CLOSED' using errcode = 'P0001';
  end if;

  insert into public.event_rsvps (event_id, athlete_id, org_id, status, note, responded_by, responded_at)
  values (p_event, p_athlete, v_ev.org_id, p_status, nullif(btrim(p_note), ''), auth.uid(), now())
  on conflict (event_id, athlete_id) do update
    set status = excluded.status, note = excluded.note,
        responded_by = excluded.responded_by, responded_at = excluded.responded_at;

  return jsonb_build_object('event_id', p_event, 'athlete_id', p_athlete, 'status', p_status);
end;
$function$
;
revoke all on function public.set_event_rsvp(uuid, uuid, public.rsvp_status, text) from public, anon;
grant execute on function public.set_event_rsvp(uuid, uuid, public.rsvp_status, text) to authenticated, service_role;
