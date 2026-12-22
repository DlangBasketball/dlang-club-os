-- ============================================================================
-- 20250420109890_player_revoke_protection_3.sql — Player portal: revoke
-- protection, security review round 4.
-- Note: docs/audit/2026-12-20/fixes/WAVE2-pp-sec2.md (round 4).
--
-- B1  Unlink first, then pause (PoC r2/q9b): the admin unlinks (profile_id
--     null), a guardian then pauses (player_revoke_upgrade): the paused login
--     was unknown (revoked_profile_id null), so the same login could be
--     linked to a copy of the child and approved.
--     * player_accounts.last_profile_id: the last login ever linked, set by
--       the revoke guard on every write that carries a login (every link
--       path, player_accounts_sync included, writes through it), never
--       cleared by an unlink.
--     * The guard records revoked_profile_id = coalesce(new.revoked_profile_id,
--       old.revoked_profile_id, new.profile_id, old.profile_id,
--       old.last_profile_id) for a new revoke and for a guardian's upgrade
--       (player_revoke_upgrade writes through the guard).
--     * player_profile_paused also matches last_profile_id of protective
--       revokes.
--     * Backfill: last_profile_id from profile_id, else the latest
--       player.unlink audit row; revoked_profile_id of protective revokes
--       still null from last_profile_id.
-- S   player_duplicate_of_paused: accent-folded (translate()-based, no
--     extension dependency: unaccent() is only STABLE and schema-bound),
--     lower-cased, trimmed names; matches the exact first + last + DOB, OR
--     the same last name with a DOB within +-1 year.
-- N   player_profile_paused stays cross-club (the safe direction); the error
--     another club's admin gets is the bare RESTORE_REQUIRED (no club, no
--     athlete, no detail), the same as any other restore refusal.
--
-- Redefines: player_accounts_revoke_guard (109880 + the above),
-- player_profile_paused (109880), player_duplicate_of_paused (109880).
-- Additive and idempotent.
-- Rollback: docs/audit/2026-12-20/fixes/rollback/20250420109890_player_revoke_protection_3_rollback.sql
-- ============================================================================

alter table public.player_accounts add column if not exists last_profile_id uuid;
create index if not exists idx_player_accounts_last_profile on public.player_accounts(last_profile_id)
  where last_profile_id is not null;

-- ---------------------------------------------------------------------------
-- 1) Backfill (guard disabled for these statements: revoked rows are
--    immutable under it).
-- ---------------------------------------------------------------------------
do $$
begin
  if exists (select 1 from public.player_accounts where last_profile_id is null)
     or exists (select 1 from public.player_accounts pa where pa.status = 'revoked'
                   and public.player_revoke_protective(pa.status, pa.revoke_reason) and pa.revoked_profile_id is null) then
    alter table public.player_accounts disable trigger trg_player_accounts_revoke_guard;
    update public.player_accounts pa
       set last_profile_id = coalesce(pa.profile_id, pa.revoked_profile_id, (
             select nullif(l.new_data->>'profile_id', '')::uuid from public.audit_logs l
              where l.target_id = pa.athlete_id and l.action = 'player.unlink' and l.new_data ? 'profile_id'
                and nullif(l.new_data->>'profile_id', '') is not null
              order by l.created_at desc, l.id desc limit 1))
     where pa.last_profile_id is null;
    update public.player_accounts pa
       set revoked_profile_id = pa.last_profile_id
     where pa.status = 'revoked' and public.player_revoke_protective(pa.status, pa.revoke_reason)
       and pa.revoked_profile_id is null and pa.last_profile_id is not null;
    alter table public.player_accounts enable trigger trg_player_accounts_revoke_guard;
  end if;
end $$;

-- ---------------------------------------------------------------------------
-- 2) Revoke guard: as 20250420109880 plus last_profile_id.
-- ---------------------------------------------------------------------------
create or replace function public.player_accounts_revoke_guard()
returns trigger language plpgsql security definer set search_path = public as $$
declare v_was_revoked boolean := tg_op = 'UPDATE' and old.status = 'revoked';
begin
  -- 109890: the last login ever linked; set on every link, never cleared.
  new.last_profile_id := coalesce(new.profile_id, case when tg_op = 'UPDATE' then old.last_profile_id end,
                                  case when tg_op = 'UPDATE' then old.profile_id end);
  if new.status = 'revoked' and not v_was_revoked then
    if not public.player_revoke_protective(new.status, new.revoke_reason) then
      new.revoked_by_guardian := false;
      new.revoke_contact_hash := null;
      new.revoked_profile_id := null;
    else
      new.revoked_by_guardian := coalesce(new.revoke_reason = 'email_link', false) or new.revoked_by is null
                                 or coalesce(public.player_is_guardian(new.athlete_id, new.revoked_by), false);
      new.revoke_contact_hash := case when new.revoked_by is null and coalesce(new.revoke_reason = 'email_link', false) then
        (select public.player_email_hash(f.contact_email::text) from public.athletes a join public.families f on f.id = a.family_id
          where a.id = new.athlete_id) end;
      new.revoked_profile_id := coalesce(new.profile_id, case when tg_op = 'UPDATE' then old.profile_id end, new.last_profile_id);
    end if;
    return new;
  end if;
  if not v_was_revoked then
    new.revoked_by_guardian := null;
    new.revoke_contact_hash := null;
    new.revoked_profile_id := null;
    return new;
  end if;
  if public.player_revoke_protective(old.status, old.revoke_reason) then
    if new.status <> 'revoked' then
      if coalesce(current_setting('app.player_restore_ok', true), '') <> old.athlete_id::text then
        raise exception 'RESTORE_REQUIRED' using errcode = 'P0001';
      end if;
      new.revoked_by_guardian := null;
      new.revoke_contact_hash := null;
      new.revoked_profile_id := null;
      return new;
    end if;
    if coalesce(current_setting('app.player_revoke_upgrade', true), '') = old.athlete_id::text
       and old.revoked_by_guardian is false and new.revoked_by_guardian is true then
      new.revoked_profile_id := coalesce(new.revoked_profile_id, old.revoked_profile_id, new.profile_id, old.profile_id, old.last_profile_id);
      return new;
    end if;
    if new.revoke_reason is distinct from old.revoke_reason
       or new.revoked_at is distinct from old.revoked_at
       or new.revoked_by_guardian is distinct from old.revoked_by_guardian
       or new.revoke_contact_hash is distinct from old.revoke_contact_hash
       or new.revoked_profile_id is distinct from old.revoked_profile_id
       or (new.revoked_by is distinct from old.revoked_by and new.revoked_by is not null) then
      raise exception 'IMMUTABLE' using errcode = '42501';
    end if;
    return new;
  end if;
  -- Was revoked by an unlink / expiry / re-pair (not protective).
  if new.status <> 'revoked' then
    new.revoked_by_guardian := null;
    new.revoke_contact_hash := null;
    new.revoked_profile_id := null;
  elsif public.player_revoke_protective(new.status, new.revoke_reason) then
    -- A guardian's pause on an unlinked / expired account (player_revoke_upgrade).
    new.revoked_profile_id := coalesce(new.revoked_profile_id, old.revoked_profile_id, new.profile_id, old.profile_id, old.last_profile_id);
  end if;
  return new;
end $$;


-- ---------------------------------------------------------------------------
-- 3) Paused login: also the last login of a protective revoke. Cross-club on
--    purpose; callers raise the bare RESTORE_REQUIRED.
-- ---------------------------------------------------------------------------
create or replace function public.player_profile_paused(p_profile uuid, p_except uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select p_profile is not null and exists (
    select 1 from public.player_accounts pa
     where pa.athlete_id is distinct from p_except
       and pa.status = 'revoked' and public.player_revoke_protective(pa.status, pa.revoke_reason)
       and pa.revoked_by_guardian is distinct from false
       and (pa.revoked_profile_id = p_profile or pa.profile_id = p_profile or pa.last_profile_id = p_profile));
$$;

-- ---------------------------------------------------------------------------
-- 4) Name fold + duplicate check
-- ---------------------------------------------------------------------------
create or replace function public.player_name_fold(p text)
returns text language sql immutable set search_path = public as $$
  select translate(lower(regexp_replace(btrim(coalesce(p, '')), '\s+', ' ', 'g')),
    'àáâãäåāăąçćčďèéêëēėęěìíîïīįłñńňòóôõöøōőŕřśšşťùúûüūůűųýÿžźż''’-',
    'aaaaaaaaacccdeeeeeeeeiiiiiilnnnoooooooorrssstuuuuuuuuyyzzz   ');
$$;

create or replace function public.player_duplicate_of_paused(p_athlete uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select exists (
    select 1 from public.athletes a
      join public.athletes x on x.org_id = a.org_id and x.id <> a.id
       and public.player_name_fold(x.last_name) = public.player_name_fold(a.last_name)
       and ((public.player_name_fold(x.first_name) = public.player_name_fold(a.first_name) and x.dob = a.dob)
            or x.dob between (a.dob - interval '1 year')::date and (a.dob + interval '1 year')::date)
      join public.player_accounts pa on pa.athlete_id = x.id
     where a.id = p_athlete and a.dob is not null and x.dob is not null
       and public.player_name_fold(a.last_name) <> ''
       and pa.status = 'revoked' and public.player_revoke_protective(pa.status, pa.revoke_reason));
$$;

do $$
declare f text;
begin
  foreach f in array array['public.player_profile_paused(uuid, uuid)', 'public.player_duplicate_of_paused(uuid)',
                           'public.player_name_fold(text)', 'public.player_accounts_revoke_guard()'] loop
    execute format('revoke all on function %s from public, anon, authenticated', f);
    if exists (select 1 from pg_roles where rolname = 'service_role') then
      execute format('grant execute on function %s to service_role', f);
    end if;
  end loop;
end $$;
