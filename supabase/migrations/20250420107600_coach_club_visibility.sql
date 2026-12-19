-- Coaches see the whole club's team schedule (so they can help and stand in),
-- with an admin switch per coach.
--
--   * Head coaches (head of at least one team) always see every team.
--   * Other coaches (assistants etc.) see every team unless an admin turns
--     coaches.sees_all_teams off; then they see only their own teams, events
--     they were asked to cover, and club-wide events.
--   * Seeing another team = its schedule only. Player details stay governed
--     by coach_can_access_athlete (own teams / approved sessions).
--
-- Additive and idempotent.

alter table public.coaches add column if not exists sees_all_teams boolean not null default true;

comment on column public.coaches.sees_all_teams is
  'Admin switch: false limits a non-head coach to their own teams'' schedules. Head coaches always see all teams.';

-- Caller (coach mode) sees every team's schedule?
create or replace function public.coach_sees_club_teams()
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select exists (
    select 1 from public.coaches c
     where c.id = public.current_coach_id()
       and (c.sees_all_teams
            or exists (select 1 from public.team_coaches tc where tc.coach_id = c.id and tc.role = 'head'))
  );
$$;
revoke all on function public.coach_sees_club_teams() from public, anon;
grant execute on function public.coach_sees_club_teams() to authenticated;

-- Caller asked / was assigned to cover this event (any status but rejected).
create or replace function public.coach_has_event_assignment(p_event uuid)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select exists (
    select 1 from public.event_coach_assignments a
     where a.event_id = p_event and a.coach_id = public.current_coach_id() and a.status <> 'rejected'
  );
$$;
revoke all on function public.coach_has_event_assignment(uuid) from public, anon;
grant execute on function public.coach_has_event_assignment(uuid) to authenticated;

-- Coaches: own teams, club-wide events, events they stand in for, and every
-- team when coach_sees_club_teams(). Guardian and finance branches unchanged.
-- Some databases carry a faster form of this policy (array helpers
-- my_guardian_team_ids / my_viewer_session_ids, init-plan wrappers); keep it.
drop policy if exists events_select on public.events;
do $$
begin
  if to_regprocedure('public.my_guardian_team_ids()') is not null
     and to_regprocedure('public.my_viewer_session_ids()') is not null then
    execute $p$
      create policy events_select on public.events for select
        using (org_id = (select public.current_org_id())
               and ((select public.is_finance())
                    or ((select public.has_role('coach'::public.app_role))
                        and (team_id is null
                             or (select public.coach_sees_club_teams())
                             or public.coach_coaches_team(team_id)
                             or public.coach_has_event_assignment(id)))
                    or (team_id is not null and coalesce(team_id = any ((select public.my_guardian_team_ids())::uuid[]), false))
                    or (team_id is null and training_session_id is null and (select public.is_any_guardian()))
                    or (training_session_id is not null and coalesce(training_session_id = any ((select public.my_viewer_session_ids())::uuid[]), false))))
    $p$;
  else
    execute $p$
      create policy events_select on public.events for select
        using (org_id = public.current_org_id()
               and (public.is_finance()
                    or (public.has_role('coach'::public.app_role)
                        and (team_id is null
                             or public.coach_sees_club_teams()
                             or public.coach_coaches_team(team_id)
                             or public.coach_has_event_assignment(id)))
                    or (team_id is not null and public.guardian_has_athlete_on_team(team_id))
                    or (team_id is null and training_session_id is null and public.is_any_guardian())
                    or (training_session_id is not null and public.bk_viewer_sees_session(training_session_id))))
    $p$;
  end if;
end $$;

-- Admin turns a coach's club-wide view on / off (audited).
create or replace function public.coach_set_club_visibility(p_coach uuid, p_on boolean)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare v_org uuid := public.current_org_id(); c public.coaches;
begin
  if v_org is null or not public.is_admin() then raise exception 'NOT_AUTHORIZED' using errcode = '42501'; end if;
  select * into c from public.coaches where id = p_coach and org_id = v_org for update;
  if not found then raise exception 'COACH_NOT_FOUND' using errcode = 'P0002'; end if;
  update public.coaches set sees_all_teams = coalesce(p_on, true) where id = c.id;
  insert into public.audit_logs (org_id, actor_id, action, target_table, target_id, old_data, new_data)
  values (v_org, auth.uid(), 'coach.club_visibility', 'coaches', c.id,
          jsonb_build_object('sees_all_teams', c.sees_all_teams), jsonb_build_object('sees_all_teams', coalesce(p_on, true)));
  return jsonb_build_object('coach_id', c.id, 'sees_all_teams', coalesce(p_on, true),
                            'is_head', exists (select 1 from public.team_coaches where coach_id = c.id and role = 'head'));
end $$;
revoke all on function public.coach_set_club_visibility(uuid, boolean) from public, anon;
grant execute on function public.coach_set_club_visibility(uuid, boolean) to authenticated;
