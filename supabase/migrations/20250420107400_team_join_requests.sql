-- ============================================================================
-- Sign-up -> team, as one simple flow; training plan templates.
--
-- 1. team_join_requests: a parent picks a team for a child (suggestions by
--    age and gender). The child is a club member at once (athletes row);
--    the team waits for approval. Nothing about the team (roster, schedule)
--    is visible before approval: no team_memberships row exists until then.
-- 2. Staff decide in one tap: approve, move to another team, decline.
--    Admins: every request; coaches: requests for the teams they coach.
--    Approval writes the team membership only. It never creates an
--    invoice or a charge.
-- 3. Admins place children on a team directly (one or many), no request.
-- 4. organizations.settings.parent_signups_paused pauses new parent
--    sign-ups (team requests here; the app checks it for the other forms).
-- 5. lesson_plan_templates: save a training plan as a reusable template.
-- Additive and idempotent.
-- ============================================================================

-- ---------------------------------------------------------------------------
-- 0. Helpers
-- ---------------------------------------------------------------------------
create or replace function public.org_parent_signups_paused(p_org uuid)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select coalesce((select (s.settings->>'parent_signups_paused')::boolean from public.app_settings s where s.org_id = p_org), false);
$$;
revoke all on function public.org_parent_signups_paused(uuid) from public, anon;
grant execute on function public.org_parent_signups_paused(uuid) to authenticated;

-- Normalised gender of a team ('f', 'm' or null = mixed / open / unknown).
create or replace function public.tjr_team_gender(p_text text)
returns text
language sql
immutable
as $$
  select case
    when p_text is null or btrim(p_text) = '' then null
    when lower(p_text) ~ '(mixed|mixte|gemischt|misto|mixto|open|coed|co-ed|all)' then null
    when lower(p_text) ~ '(girl|women|woman|female|fille|femme|dame|mädchen|maedchen|frauen|ragazze|donne|niñas|mujeres|^f$|^w$|^g$)' then 'f'
    when lower(p_text) ~ '(boy|men|man|male|garçon|garcon|homme|herren|jungen|knaben|ragazzi|uomini|niños|hombres|^m$|^b$|^h$)' then 'm'
    else null end;
$$;

create or replace function public.tjr_athlete_gender(p_text text)
returns text
language sql
immutable
as $$
  select case
    when p_text is null then null
    when lower(p_text) ~ '^(f|female|girl|w|woman|féminin|feminin|weiblich|femmina|femenino)' then 'f'
    when lower(p_text) ~ '^(m|male|boy|man|masculin|männlich|maennlich|maschio|masculino)' then 'm'
    else null end;
$$;

-- Upper age of an age group label: "U12", "U-12", "U 12", "12U", "Under 12" -> 12.
create or replace function public.tjr_age_limit(p_text text)
returns int
language sql
immutable
as $$
  select coalesce(
    (regexp_match(coalesce(p_text, ''), '(?i)(?:^|[^a-z])(?:u|under|moins de|unter|sotto|sub)[\s\-]?(\d{1,2})'))[1]::int,
    (regexp_match(coalesce(p_text, ''), '(?i)(\d{1,2})\s?u(?:$|[^a-z])'))[1]::int);
$$;

-- How well a team fits a child: 0 = no fit, higher = better.
-- Age: the child's age on 31 Dec of this season year must be below the
-- team's U-limit; the closest limit fits best. Gender: same or mixed.
create or replace function public.tjr_fit(p_dob date, p_gender text, p_age_group text, p_team_gender text)
returns int
language plpgsql
stable
as $$
declare v_limit int; v_age int; v_tg text; v_ag text; v_score int := 10;
begin
  v_tg := public.tjr_team_gender(p_team_gender);
  v_ag := public.tjr_athlete_gender(p_gender);
  if v_tg is not null and v_ag is not null and v_tg <> v_ag then return 0; end if;
  if v_tg is not null and v_tg = v_ag then v_score := v_score + 5; end if;
  v_limit := public.tjr_age_limit(p_age_group);
  if v_limit is null or p_dob is null then return v_score; end if;
  v_age := extract(year from current_date)::int - extract(year from p_dob)::int;
  if v_age >= v_limit then return 0; end if;          -- too old for this group
  if v_limit - v_age > 4 then return 1; end if;        -- far too young: possible, not suggested
  return v_score + 20 - (v_limit - v_age) * 4;          -- U(age+1) best
end $$;

-- ---------------------------------------------------------------------------
-- 1. Table
-- ---------------------------------------------------------------------------
create table if not exists public.team_join_requests (
  id              uuid primary key default gen_random_uuid(),
  org_id          uuid not null references public.organizations(id) on delete cascade,
  athlete_id      uuid not null references public.athletes(id) on delete cascade,
  family_id       uuid references public.families(id) on delete set null,
  team_id         uuid not null references public.teams(id) on delete cascade,
  status          text not null default 'pending' check (status in ('pending', 'approved', 'declined', 'cancelled')),
  placed_team_id  uuid references public.teams(id) on delete set null,
  requested_by    uuid references public.profiles(id) on delete set null,
  decided_by      uuid references public.profiles(id) on delete set null,
  decided_at      timestamptz,
  decision_note   text check (decision_note is null or length(decision_note) <= 500),
  moved_from_team uuid references public.teams(id) on delete set null,
  created_at      timestamptz not null default now(),
  updated_at      timestamptz not null default now()
);
create index if not exists idx_team_join_requests_org on public.team_join_requests(org_id, status, created_at desc);
create index if not exists idx_team_join_requests_team on public.team_join_requests(team_id) where status = 'pending';
create index if not exists idx_team_join_requests_athlete on public.team_join_requests(athlete_id);
create unique index if not exists team_join_requests_one_pending on public.team_join_requests(athlete_id) where status = 'pending';

drop trigger if exists trg_team_join_requests_updated on public.team_join_requests;
create trigger trg_team_join_requests_updated before update on public.team_join_requests
  for each row execute function public.set_updated_at();
drop trigger if exists trg_audit_team_join_requests on public.team_join_requests;
create trigger trg_audit_team_join_requests after insert or update or delete on public.team_join_requests
  for each row execute function public.audit_trigger();

alter table public.team_join_requests enable row level security;
drop policy if exists team_join_requests_select on public.team_join_requests;
create policy team_join_requests_select on public.team_join_requests for select
  using (org_id = public.current_org_id()
         and (public.is_admin() or public.coach_coaches_team(team_id) or public.is_guardian_of_athlete(athlete_id)));
-- Writes only through the RPCs below.
drop policy if exists team_join_requests_no_insert on public.team_join_requests;
create policy team_join_requests_no_insert on public.team_join_requests for insert with check (false);
drop policy if exists team_join_requests_no_update on public.team_join_requests;
create policy team_join_requests_no_update on public.team_join_requests for update using (false);
drop policy if exists team_join_requests_no_delete on public.team_join_requests;
create policy team_join_requests_no_delete on public.team_join_requests for delete using (false);

-- Teams a parent may ask for: active, same club, not a selection team (those
-- go through the selection application).
create or replace function public.tjr_team_requestable(p_team uuid, p_org uuid)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select exists (select 1 from public.teams t where t.id = p_team and t.org_id = p_org and t.is_active)
     and not public.ta_is_selection_team(p_team);
$$;
revoke all on function public.tjr_team_requestable(uuid, uuid) from public, anon, authenticated;

create or replace function public.tjr_on_team(p_team uuid, p_athlete uuid)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select exists (select 1 from public.team_memberships m where m.team_id = p_team and m.athlete_id = p_athlete
                    and m.status <> 'inactive' and (m.left_on is null or m.left_on >= current_date));
$$;
revoke all on function public.tjr_on_team(uuid, uuid) from public, anon, authenticated;

-- ---------------------------------------------------------------------------
-- 2. Parent side
-- ---------------------------------------------------------------------------
-- Team choices for a child: public facts only (name, age group, gender,
-- level, sport), best fit first. No roster, schedule or coach.
create or replace function public.team_join_options(p_athlete uuid)
returns table (team_id uuid, name text, age_group text, gender text, level text, sport text, fit int, suggested boolean)
language plpgsql
stable
security definer
set search_path = public
as $$
declare a public.athletes;
begin
  select * into a from public.athletes where id = p_athlete;
  if not found or a.org_id is distinct from public.current_org_id() or a.archived_at is not null then return; end if;
  if not (public.is_guardian_of_athlete(a.id) or public.is_admin()) then return; end if;
  return query
    with s as (
      select t.id, t.name::text, t.age_group::text, t.gender::text, t.level::text, t.sport::text,
             public.tjr_fit(a.dob, a.gender, t.age_group, t.gender) as f
        from public.teams t
       where t.org_id = a.org_id and t.is_active and not public.ta_is_selection_team(t.id)
         and not public.tjr_on_team(t.id, a.id)
    )
    select s.id, s.name, s.age_group, s.gender, s.level, s.sport, s.f,
           s.f >= 10 and s.f = (select max(s2.f) from s s2)
      from s
     order by s.f desc, s.name;
end $$;
revoke all on function public.team_join_options(uuid) from public, anon;
grant execute on function public.team_join_options(uuid) to authenticated;

-- Ask for a team. One open request per child: a new choice replaces the
-- open one. Returns the request id.
create or replace function public.team_join_request(p_athlete uuid, p_team uuid)
returns uuid
language plpgsql
security definer
set search_path = public
as $$
declare a public.athletes; v_id uuid; v_family uuid;
begin
  select * into a from public.athletes where id = p_athlete for update;
  if not found or a.org_id is distinct from public.current_org_id() or a.archived_at is not null then
    raise exception 'ATHLETE_NOT_FOUND' using errcode = 'P0002';
  end if;
  if not public.is_guardian_of_athlete(a.id) then raise exception 'NOT_AUTHORIZED' using errcode = '42501'; end if;
  if public.org_parent_signups_paused(a.org_id) then raise exception 'SIGNUPS_PAUSED' using errcode = 'P0001'; end if;
  if not public.tjr_team_requestable(p_team, a.org_id) then raise exception 'TEAM_NOT_FOUND' using errcode = 'P0002'; end if;
  if public.tjr_on_team(p_team, a.id) then raise exception 'ALREADY_ON_TEAM' using errcode = 'P0001'; end if;
  v_family := a.family_id;
  update public.team_join_requests set status = 'cancelled', decided_at = now(), decided_by = auth.uid(),
         decision_note = 'replaced by a new choice'
   where athlete_id = a.id and status = 'pending' and team_id <> p_team;
  select id into v_id from public.team_join_requests where athlete_id = a.id and status = 'pending';
  if v_id is null then
    insert into public.team_join_requests (org_id, athlete_id, family_id, team_id, requested_by)
    values (a.org_id, a.id, v_family, p_team, auth.uid())
    returning id into v_id;
  end if;
  return v_id;
end $$;
revoke all on function public.team_join_request(uuid, uuid) from public, anon;
grant execute on function public.team_join_request(uuid, uuid) to authenticated;

create or replace function public.team_join_cancel(p_request uuid)
returns boolean
language plpgsql
security definer
set search_path = public
as $$
declare r public.team_join_requests;
begin
  select * into r from public.team_join_requests where id = p_request for update;
  if not found or r.org_id is distinct from public.current_org_id() or not public.is_guardian_of_athlete(r.athlete_id) then
    raise exception 'REQUEST_NOT_FOUND' using errcode = 'P0002';
  end if;
  if r.status <> 'pending' then return false; end if;
  update public.team_join_requests set status = 'cancelled', decided_at = now(), decided_by = auth.uid() where id = r.id;
  return true;
end $$;
revoke all on function public.team_join_cancel(uuid) from public, anon;
grant execute on function public.team_join_cancel(uuid) to authenticated;

-- The family's view: each child's open / recent requests (team name only).
create or replace function public.my_team_requests()
returns table (request_id uuid, athlete_id uuid, team_id uuid, team_name text, status text, decision_note text,
               created_at timestamptz, decided_at timestamptz)
language sql
stable
security definer
set search_path = public
as $$
  select r.id, r.athlete_id, coalesce(r.placed_team_id, r.team_id), t.name::text, r.status, r.decision_note, r.created_at, r.decided_at
    from public.team_join_requests r
    join public.teams t on t.id = coalesce(r.placed_team_id, r.team_id)
   where r.org_id = public.current_org_id() and public.is_guardian_of_athlete(r.athlete_id)
     and (r.status = 'pending' or r.decided_at > now() - interval '30 days')
   order by r.created_at desc;
$$;
revoke all on function public.my_team_requests() from public, anon;
grant execute on function public.my_team_requests() to authenticated;

-- ---------------------------------------------------------------------------
-- 3. Staff side
-- ---------------------------------------------------------------------------
create or replace function public.team_join_queue()
returns table (request_id uuid, athlete_id uuid, first_name text, last_name text, birth_year int, gender text,
               family_name text, team_id uuid, team_name text, age_group text, team_gender text, fit int,
               moved_from_team text, created_at timestamptz)
language plpgsql
stable
security definer
set search_path = public
as $$
declare v_org uuid := public.current_org_id();
begin
  if v_org is null or not (public.is_admin() or public.has_role('coach')) then return; end if;
  return query
    select r.id, a.id, a.first_name::text, a.last_name::text, extract(year from a.dob)::int, a.gender::text,
           f.name::text, t.id, t.name::text, t.age_group::text, t.gender::text,
           public.tjr_fit(a.dob, a.gender, t.age_group, t.gender), mf.name::text, r.created_at
      from public.team_join_requests r
      join public.athletes a on a.id = r.athlete_id
      join public.teams t on t.id = r.team_id
      left join public.families f on f.id = r.family_id
      left join public.teams mf on mf.id = r.moved_from_team
     where r.org_id = v_org and r.status = 'pending'
       and (public.is_admin() or public.coach_coaches_team(r.team_id))
     order by r.created_at;
end $$;
revoke all on function public.team_join_queue() from public, anon;
grant execute on function public.team_join_queue() to authenticated;

-- One tap: approve | move | decline. Returns what the app needs to notify
-- the family. Approval writes the team membership only (no invoice).
create or replace function public.team_join_decide(p_request uuid, p_action text, p_team uuid default null, p_note text default null)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  r       public.team_join_requests;
  v_org   uuid := public.current_org_id();
  v_team  uuid;
  v_state text;
  v_note  text := nullif(left(btrim(coalesce(p_note, '')), 500), '');
begin
  select * into r from public.team_join_requests where id = p_request for update;
  if not found or r.org_id is distinct from v_org then raise exception 'REQUEST_NOT_FOUND' using errcode = 'P0002'; end if;
  if not (public.is_admin() or public.coach_coaches_team(r.team_id)) then raise exception 'NOT_AUTHORIZED' using errcode = '42501'; end if;
  if r.status <> 'pending' then raise exception 'ALREADY_DECIDED' using errcode = 'P0001'; end if;

  if p_action = 'approve' then
    v_team := r.team_id;
  elsif p_action = 'move' then
    if p_team is null or p_team = r.team_id or not public.tjr_team_requestable(p_team, v_org) then
      raise exception 'TEAM_NOT_FOUND' using errcode = 'P0002';
    end if;
    -- A coach who does not coach the new team forwards the request there.
    if not (public.is_admin() or public.coach_coaches_team(p_team)) then
      update public.team_join_requests set team_id = p_team, moved_from_team = r.team_id, decision_note = v_note where id = r.id;
      return jsonb_build_object('state', 'forwarded', 'athlete_id', r.athlete_id, 'family_id', r.family_id, 'team_id', p_team);
    end if;
    v_team := p_team;
  elsif p_action = 'decline' then
    update public.team_join_requests set status = 'declined', decided_by = auth.uid(), decided_at = now(), decision_note = v_note where id = r.id;
    return jsonb_build_object('state', 'declined', 'athlete_id', r.athlete_id, 'family_id', r.family_id, 'team_id', r.team_id);
  else
    raise exception 'INVALID_ACTION' using errcode = 'P0001';
  end if;

  if not public.tjr_on_team(v_team, r.athlete_id) then
    perform public.tp_place_internal(v_team, r.athlete_id, 'team request approved');
  end if;
  update public.team_join_requests
     set status = 'approved', placed_team_id = v_team, decided_by = auth.uid(), decided_at = now(), decision_note = v_note,
         moved_from_team = case when v_team <> r.team_id then r.team_id else moved_from_team end
   where id = r.id;
  v_state := case when v_team <> r.team_id then 'moved' else 'approved' end;
  return jsonb_build_object('state', v_state, 'athlete_id', r.athlete_id, 'family_id', r.family_id, 'team_id', v_team);
end $$;
revoke all on function public.team_join_decide(uuid, text, uuid, text) from public, anon;
grant execute on function public.team_join_decide(uuid, text, uuid, text) to authenticated;

-- Admins place children on a team directly (one or several), no request.
-- Open requests of those children are closed as approved for this team.
create or replace function public.team_place_direct(p_team uuid, p_athletes uuid[])
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare v_org uuid := public.current_org_id(); v_id uuid; placed uuid[] := '{}'; already uuid[] := '{}'; skipped uuid[] := '{}';
begin
  if v_org is null or not public.is_admin() then raise exception 'NOT_AUTHORIZED' using errcode = '42501'; end if;
  if not exists (select 1 from public.teams where id = p_team and org_id = v_org and is_active) then
    raise exception 'TEAM_NOT_FOUND' using errcode = 'P0002';
  end if;
  if public.ta_is_selection_team(p_team) then raise exception 'SELECTION_ROSTER_MANAGED' using errcode = 'P0001'; end if;
  if coalesce(array_length(p_athletes, 1), 0) = 0 or array_length(p_athletes, 1) > 200 then
    raise exception 'INVALID_SELECTION' using errcode = 'P0001';
  end if;
  foreach v_id in array p_athletes loop
    if not exists (select 1 from public.athletes where id = v_id and org_id = v_org and archived_at is null) then
      skipped := skipped || v_id; continue;
    end if;
    if public.tjr_on_team(p_team, v_id) then already := already || v_id; continue; end if;
    perform public.tp_place_internal(p_team, v_id, 'placed directly by admin');
    placed := placed || v_id;
    update public.team_join_requests set status = 'approved', placed_team_id = p_team, decided_by = auth.uid(), decided_at = now(),
           moved_from_team = case when team_id <> p_team then team_id end
     where athlete_id = v_id and status = 'pending';
  end loop;
  return jsonb_build_object('placed', to_jsonb(placed), 'already', to_jsonb(already), 'skipped', to_jsonb(skipped));
end $$;
revoke all on function public.team_place_direct(uuid, uuid[]) from public, anon;
grant execute on function public.team_place_direct(uuid, uuid[]) to authenticated;

-- Count for the "Needs you" badge.
create or replace function public.team_join_pending_count()
returns int
language sql
stable
security definer
set search_path = public
as $$
  select count(*)::int from public.team_join_requests r
   where r.org_id = public.current_org_id() and r.status = 'pending'
     and (public.is_admin() or public.coach_coaches_team(r.team_id));
$$;
revoke all on function public.team_join_pending_count() from public, anon;
grant execute on function public.team_join_pending_count() to authenticated;

-- ---------------------------------------------------------------------------
-- 4. Training plan templates
-- ---------------------------------------------------------------------------
create table if not exists public.lesson_plan_templates (
  id          uuid primary key default gen_random_uuid(),
  org_id      uuid not null references public.organizations(id) on delete cascade,
  name        text not null check (length(btrim(name)) between 1 and 120),
  title       text check (title is null or length(title) <= 160),
  objectives  text check (objectives is null or length(objectives) <= 4000),
  drills      jsonb not null default '[]'::jsonb check (jsonb_typeof(drills) = 'array' and jsonb_array_length(drills) <= 50),
  notes       text check (notes is null or length(notes) <= 4000),
  created_by  uuid references public.profiles(id) on delete set null,
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now()
);
create index if not exists idx_lesson_plan_templates_org on public.lesson_plan_templates(org_id, name);
drop trigger if exists trg_lesson_plan_templates_updated on public.lesson_plan_templates;
create trigger trg_lesson_plan_templates_updated before update on public.lesson_plan_templates
  for each row execute function public.set_updated_at();
alter table public.lesson_plan_templates enable row level security;
drop policy if exists lesson_plan_templates_select on public.lesson_plan_templates;
create policy lesson_plan_templates_select on public.lesson_plan_templates for select
  using (org_id = public.current_org_id() and (public.is_admin() or public.has_role('coach')));
drop policy if exists lesson_plan_templates_insert on public.lesson_plan_templates;
create policy lesson_plan_templates_insert on public.lesson_plan_templates for insert
  with check (org_id = public.current_org_id() and (public.is_admin() or public.has_role('coach')) and created_by = auth.uid());
drop policy if exists lesson_plan_templates_update on public.lesson_plan_templates;
create policy lesson_plan_templates_update on public.lesson_plan_templates for update
  using (org_id = public.current_org_id() and (public.is_admin() or created_by = auth.uid()))
  with check (org_id = public.current_org_id());
drop policy if exists lesson_plan_templates_delete on public.lesson_plan_templates;
create policy lesson_plan_templates_delete on public.lesson_plan_templates for delete
  using (org_id = public.current_org_id() and (public.is_admin() or created_by = auth.uid()));
