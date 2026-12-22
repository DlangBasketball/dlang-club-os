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
