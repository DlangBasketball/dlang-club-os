-- ============================================================================
-- Team placement: registration -> team, without dead ends.
--
-- Problems this fixes
--   1. Selection enrolment put a player on a team only when the division had a
--      team. Without one the player was "enrolled" but on no team.
--   2. Staff could not add such players by hand: team_member_add refuses every
--      selection team (SELECTION_ROSTER_MANAGED).
--   3. Ordinary team programmes placed players only for approved club requests
--      moving to confirmed; free / staff-confirmed registrations (confirmed on
--      INSERT) never reached the team.
--
-- What it adds
--   tp_program_team(program, division)  the team a player of the programme
--        goes to: the division's team, else the programme's single active
--        linked team (teams.program_id), else null (staff choose).
--   selection_enroll_internal            uses that fallback.
--   trg_registrations_team_placement     confirmed registrations of team
--        programmes join the programme team (insert or status change).
--   team_placement_queue(program)        "Needs a team": enrolled / registered
--        players who are on no team of their programme (admin: all; coach: the
--        programmes / teams they coach).
--   team_place_player(team, athlete, program, link)  staff place a player on
--        a team (also selection teams, for enrolled players); optionally link
--        the team to the programme so later sign-ups land there by themselves.
--   Backfill: existing enrolled / confirmed players with a clear team are
--        placed once.
-- Additive and idempotent.
-- ============================================================================

-- ---------------------------------------------------------------------------
-- 1. Resolver
-- ---------------------------------------------------------------------------
create or replace function public.tp_program_team(p_program uuid, p_division uuid default null)
returns uuid
language plpgsql
stable
security definer
set search_path = public
as $$
declare v_team uuid; v_n int;
begin
  if p_division is not null then
    select d.team_id into v_team
      from public.program_divisions d join public.teams t on t.id = d.team_id
     where d.id = p_division and d.program_id = p_program and t.is_active;
    if v_team is not null then return v_team; end if;
  end if;
  select count(*), min(t.id::text)::uuid into v_n, v_team
    from public.teams t
   where t.program_id = p_program and t.is_active;
  if v_n = 1 then return v_team; end if;
  -- A programme whose divisions share one single team.
  select count(distinct d.team_id), min(d.team_id::text)::uuid into v_n, v_team
    from public.program_divisions d join public.teams t on t.id = d.team_id
   where d.program_id = p_program and t.is_active;
  if v_n = 1 and p_division is null then return v_team; end if;
  return null;
end $$;
revoke all on function public.tp_program_team(uuid, uuid) from public, anon, authenticated;

-- Teams that belong to a programme (linked or a division's team).
create or replace function public.tp_is_program_team(p_team uuid, p_program uuid)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select exists (select 1 from public.teams t where t.id = p_team and t.program_id = p_program)
      or exists (select 1 from public.program_divisions d where d.team_id = p_team and d.program_id = p_program);
$$;
revoke all on function public.tp_is_program_team(uuid, uuid) from public, anon, authenticated;

-- Is the athlete currently on a team of the programme? When the programme has
-- no team at all, any current team counts (nothing to compare with).
create or replace function public.tp_on_program_team(p_program uuid, p_athlete uuid)
returns boolean
language plpgsql
stable
security definer
set search_path = public
as $$
declare v_today date := current_date; v_has_teams boolean;
begin
  select exists (select 1 from public.teams t where t.program_id = p_program and t.is_active)
      or exists (select 1 from public.program_divisions d join public.teams t on t.id = d.team_id
                  where d.program_id = p_program and t.is_active)
    into v_has_teams;
  return exists (
    select 1 from public.team_memberships m join public.teams t on t.id = m.team_id
     where m.athlete_id = p_athlete and m.status <> 'inactive' and t.is_active
       and (m.left_on is null or m.left_on >= v_today)
       and (not v_has_teams or public.tp_is_program_team(m.team_id, p_program)));
end $$;
revoke all on function public.tp_on_program_team(uuid, uuid) from public, anon, authenticated;

-- Internal: put the athlete on the team (re-activates an ended row).
create or replace function public.tp_place_internal(p_team uuid, p_athlete uuid, p_reason text)
returns uuid
language plpgsql
security definer
set search_path = public
as $$
declare v_org uuid; v_id uuid; v_today date;
begin
  select org_id into v_org from public.teams where id = p_team;
  if v_org is null then return null; end if;
  v_today := public.ta_today(v_org);
  insert into public.team_memberships (org_id, team_id, athlete_id, status, joined_on)
  values (v_org, p_team, p_athlete, 'active', v_today)
  on conflict (team_id, athlete_id) do update
     set status = 'active', left_on = null
   where public.team_memberships.status = 'inactive'
      or (public.team_memberships.left_on is not null and public.team_memberships.left_on < v_today)
  returning id into v_id;
  if v_id is not null then
    perform public.ca_audit(v_org, 'roster.placed', 'team_memberships', v_id,
      jsonb_build_object('team_id', p_team, 'athlete_id', p_athlete, 'reason', left(p_reason, 200)));
  end if;
  return v_id;
end $$;
revoke all on function public.tp_place_internal(uuid, uuid, text) from public, anon, authenticated;

-- ---------------------------------------------------------------------------
-- 2. Selection enrolment: fall back to the programme's team
-- ---------------------------------------------------------------------------
create or replace function public.selection_enroll_internal(p_application uuid)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare a public.program_applications; v_team uuid;
begin
  select * into a from public.program_applications where id = p_application for update;
  if not found or a.status <> 'accepted' then return; end if;
  update public.program_applications set status = 'enrolled', enrolled_at = now() where id = a.id;
  v_team := public.tp_program_team(a.program_id, a.division_id);
  if v_team is not null then
    insert into public.team_memberships (org_id, team_id, athlete_id, position, status)
    values (a.org_id, v_team, a.athlete_id, left(a.position, 60), 'active')
    on conflict (team_id, athlete_id) do update set status = 'active', left_on = null;
  end if;
  perform public.selection_ensure_registration(a.id);
end $$;

-- ---------------------------------------------------------------------------
-- 3. Confirmed registrations of team programmes join the team
-- ---------------------------------------------------------------------------
create or replace function public.tp_is_team_program(p_program uuid)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select exists (select 1 from public.programs p where p.id = p_program
                   and (p.kind::text in ('recurring_team', 'selection') or p.selection_enabled))
      or exists (select 1 from public.teams t where t.program_id = p_program and t.is_active);
$$;
revoke all on function public.tp_is_team_program(uuid) from public, anon, authenticated;

create or replace function public.registrations_team_placement()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare v_team uuid; v_sel boolean;
begin
  if new.status::text <> 'confirmed' or new.camp_edition_id is not null then return null; end if;
  if tg_op = 'UPDATE' and old.status::text = 'confirmed' then return null; end if;
  select (p.selection_enabled or p.kind::text = 'selection') into v_sel from public.programs p where p.id = new.program_id;
  if coalesce(v_sel, false) then return null; end if;           -- selection: enrolment places the player
  if not public.tp_is_team_program(new.program_id) then return null; end if;
  if public.tp_on_program_team(new.program_id, new.athlete_id) then return null; end if;
  v_team := public.tp_program_team(new.program_id, null);
  if v_team is not null then
    perform public.tp_place_internal(v_team, new.athlete_id, 'registration confirmed');
  end if;
  return null;
end $$;
drop trigger if exists trg_registrations_team_placement on public.registrations;
create trigger trg_registrations_team_placement
  after insert or update of status on public.registrations
  for each row execute function public.registrations_team_placement();
revoke all on function public.registrations_team_placement() from public, anon, authenticated;

-- ---------------------------------------------------------------------------
-- 4. "Needs a team"
-- ---------------------------------------------------------------------------
create or replace function public.tp_staff_sees_program(p_program uuid, p_division uuid default null)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select public.is_admin()
      or public.selection_coach_reviews(p_program, p_division)
      or public.coach_coaches_program(p_program)
      or exists (select 1 from public.teams t
                  where t.org_id = public.current_org_id() and t.is_active
                    and public.tp_is_program_team(t.id, p_program)
                    and public.coach_coaches_team(t.id));
$$;
revoke all on function public.tp_staff_sees_program(uuid, uuid) from public, anon;
grant execute on function public.tp_staff_sees_program(uuid, uuid) to authenticated;

drop function if exists public.team_placement_queue(uuid);
create or replace function public.team_placement_queue(p_program uuid default null)
returns table (program_id uuid, program_name text, athlete_id uuid, first_name text, last_name text, birth_year int,
               source text, status text, application_id uuid, registration_id uuid, division_id uuid, division_name text,
               suggested_team_id uuid, program_team_ids uuid[], since timestamptz)
language plpgsql
stable
security definer
set search_path = public
as $$
declare v_org uuid := public.current_org_id();
begin
  if v_org is null or not (public.is_admin() or public.has_role('coach')) then return; end if;
  return query
  with q as (
    select a.program_id, p.name::text as program_name, a.athlete_id, t.first_name::text, t.last_name::text,
           extract(year from t.dob)::int as birth_year, 'selection'::text as source, a.status::text as status,
           a.id as application_id, null::uuid as registration_id, a.division_id, d.name::text as division_name,
           coalesce(a.enrolled_at, a.updated_at) as since
      from public.program_applications a
      join public.programs p on p.id = a.program_id
      join public.athletes t on t.id = a.athlete_id
      left join public.program_divisions d on d.id = a.division_id
     where a.org_id = v_org and a.status = 'enrolled'
       and t.status <> 'archived' and t.archived_at is null
    union all
    select g.program_id, p.name::text, g.athlete_id, t.first_name::text, t.last_name::text,
           extract(year from t.dob)::int, 'registration', g.status::text,
           null::uuid, g.id, null::uuid, null::text, g.created_at
      from public.registrations g
      join public.programs p on p.id = g.program_id
      join public.athletes t on t.id = g.athlete_id
     where g.org_id = v_org and g.camp_edition_id is null and g.status::text in ('pending', 'confirmed')
       and not (p.selection_enabled or p.kind::text = 'selection')
       and public.tp_is_team_program(g.program_id)
       and t.status <> 'archived' and t.archived_at is null
  )
  select q.program_id, q.program_name, q.athlete_id, q.first_name, q.last_name, q.birth_year, q.source, q.status,
         q.application_id, q.registration_id, q.division_id, q.division_name,
         public.tp_program_team(q.program_id, q.division_id),
         array(select t.id from public.teams t
                where t.org_id = v_org and t.is_active and public.tp_is_program_team(t.id, q.program_id)
                order by t.name),
         q.since
    from q
   where (p_program is null or q.program_id = p_program)
     and public.tp_staff_sees_program(q.program_id, q.division_id)
     and not public.tp_on_program_team(q.program_id, q.athlete_id)
   order by q.program_name, q.last_name, q.first_name;
end $$;
revoke all on function public.team_placement_queue(uuid) from public, anon;
grant execute on function public.team_placement_queue(uuid) to authenticated;

-- ---------------------------------------------------------------------------
-- 5. Place a player on a team
-- ---------------------------------------------------------------------------
create or replace function public.team_place_player(p_team uuid, p_athlete uuid, p_program uuid, p_link boolean default false)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_org  uuid := public.current_org_id();
  tm     public.teams;
  prog   public.programs;
  v_sel  boolean;
  v_div  uuid;
  v_id   uuid;
  v_linked boolean := false;
begin
  select * into tm from public.teams where id = p_team;
  if not found or v_org is null or tm.org_id is distinct from v_org or not tm.is_active then
    raise exception 'TEAM_NOT_FOUND' using errcode = 'P0002';
  end if;
  select * into prog from public.programs where id = p_program and org_id = v_org;
  if not found then raise exception 'PROGRAM_NOT_FOUND' using errcode = 'P0002'; end if;
  if not exists (select 1 from public.athletes where id = p_athlete and org_id = v_org and archived_at is null) then
    raise exception 'ATHLETE_NOT_FOUND' using errcode = 'P0002';
  end if;
  -- Who: admin; or, for one of the programme's own teams, that team's coach
  -- or a coach of the programme. (A coach can never pull a child of another
  -- programme onto their team: that would open the child's record to them.)
  if not (public.is_admin()
          or (public.tp_is_program_team(p_team, p_program)
              and (public.coach_coaches_team(p_team) or public.selection_coach_reviews(p_program)
                   or public.coach_coaches_program(p_program)))) then
    raise exception 'NOT_AUTHORIZED' using errcode = '42501';
  end if;

  v_sel := prog.selection_enabled or prog.kind::text = 'selection';
  if v_sel then
    select a.division_id into v_div from public.program_applications a
     where a.program_id = p_program and a.athlete_id = p_athlete and a.status = 'enrolled';
    if not found then raise exception 'NOT_ENROLLED' using errcode = 'P0001'; end if;
  else
    if not exists (select 1 from public.registrations g
                    where g.program_id = p_program and g.athlete_id = p_athlete and g.camp_edition_id is null
                      and g.status::text in ('pending', 'confirmed')) then
      raise exception 'NOT_REGISTERED' using errcode = 'P0001';
    end if;
  end if;
  -- A selection team takes only players of its own programme.
  if public.ta_is_selection_team(p_team) and not exists
       (select 1 from public.program_divisions d where d.team_id = p_team and d.program_id = p_program) then
    raise exception 'SELECTION_ROSTER_MANAGED' using errcode = 'P0001';
  end if;

  if exists (select 1 from public.team_memberships m where m.team_id = p_team and m.athlete_id = p_athlete
                and m.status <> 'inactive' and (m.left_on is null or m.left_on >= public.ta_today(v_org))) then
    raise exception 'ALREADY_ON_TEAM' using errcode = 'P0001';
  end if;

  v_id := public.tp_place_internal(p_team, p_athlete, 'placed by staff');

  -- Link the team to the programme so the next sign-ups land there by themselves.
  if p_link and tm.program_id is null and not v_sel and public.is_admin() then
    update public.teams set program_id = p_program where id = p_team and program_id is null;
    v_linked := found;
  end if;
  perform public.ca_audit(v_org, 'roster.placed_by_staff', 'teams', p_team,
    jsonb_build_object('athlete_id', p_athlete, 'program_id', p_program, 'linked', v_linked));
  return jsonb_build_object('membership_id', v_id, 'team_id', p_team, 'athlete_id', p_athlete, 'linked', v_linked);
end $$;
revoke all on function public.team_place_player(uuid, uuid, uuid, boolean) from public, anon;
grant execute on function public.team_place_player(uuid, uuid, uuid, boolean) to authenticated;

-- ---------------------------------------------------------------------------
-- 6. Backfill: place existing players whose team is clear
-- ---------------------------------------------------------------------------
do $$
declare r record; v_team uuid; n int := 0; waiting int := 0;
begin
  for r in
    select a.program_id, a.division_id, a.athlete_id
      from public.program_applications a join public.athletes t on t.id = a.athlete_id
     where a.status = 'enrolled' and t.archived_at is null
    union
    select g.program_id, null::uuid, g.athlete_id
      from public.registrations g
      join public.programs p on p.id = g.program_id
      join public.athletes t on t.id = g.athlete_id
     where g.status::text = 'confirmed' and g.camp_edition_id is null and t.archived_at is null
       and not (p.selection_enabled or p.kind::text = 'selection')
       and public.tp_is_team_program(g.program_id)
  loop
    if public.tp_on_program_team(r.program_id, r.athlete_id) then continue; end if;
    v_team := public.tp_program_team(r.program_id, r.division_id);
    if v_team is null then waiting := waiting + 1; continue; end if;
    perform public.tp_place_internal(v_team, r.athlete_id, 'backfill');
    n := n + 1;
  end loop;
  raise notice 'team placement backfill: % placed, % waiting for staff (Needs a team)', n, waiting;
end $$;
