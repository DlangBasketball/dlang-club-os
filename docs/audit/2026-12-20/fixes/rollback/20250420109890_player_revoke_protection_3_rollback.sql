-- ROLLBACK of supabase/migrations/20250420109890_player_revoke_protection_3.sql
-- (revoke protection round 4). Run with psql -1 -f, BEFORE the 109880
-- rollback if that runs too. Restores the 20250420109880 bodies and drops the
-- name fold. WARNING: reopens "unlink first, then pause" (PoC r2/q9b).
-- Kept: the column player_accounts.last_profile_id (evidence; unused by the
-- old code) and the revoked_profile_id values backfilled from it.

-- player_accounts_revoke_guard: as in 20250420109880
create or replace function public.player_accounts_revoke_guard()
returns trigger language plpgsql security definer set search_path = public as $$
declare v_was_revoked boolean := tg_op = 'UPDATE' and old.status = 'revoked';
begin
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
      new.revoked_profile_id := coalesce(new.profile_id, case when tg_op = 'UPDATE' then old.profile_id end);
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
      new.revoked_profile_id := coalesce(old.revoked_profile_id, old.profile_id);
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
    new.revoked_profile_id := coalesce(new.revoked_profile_id, new.profile_id, old.profile_id);
  end if;
  return new;
end $$;


-- player_profile_paused: as in 20250420109880
create or replace function public.player_profile_paused(p_profile uuid, p_except uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select p_profile is not null and exists (
    select 1 from public.player_accounts pa
     where pa.athlete_id is distinct from p_except
       and pa.status = 'revoked' and public.player_revoke_protective(pa.status, pa.revoke_reason)
       and pa.revoked_by_guardian is distinct from false
       and (pa.revoked_profile_id = p_profile or pa.profile_id = p_profile));
$$;


-- player_duplicate_of_paused: as in 20250420109880
create or replace function public.player_duplicate_of_paused(p_athlete uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select exists (
    select 1 from public.athletes a
      join public.athletes x on x.org_id = a.org_id and x.id <> a.id and x.dob is not distinct from a.dob
       and lower(regexp_replace(btrim(x.first_name), '\s+', ' ', 'g')) = lower(regexp_replace(btrim(a.first_name), '\s+', ' ', 'g'))
       and lower(regexp_replace(btrim(x.last_name), '\s+', ' ', 'g')) = lower(regexp_replace(btrim(a.last_name), '\s+', ' ', 'g'))
      join public.player_accounts pa on pa.athlete_id = x.id
     where a.id = p_athlete and a.dob is not null
       and pa.status = 'revoked' and public.player_revoke_protective(pa.status, pa.revoke_reason));
$$;


drop function if exists public.player_name_fold(text);

-- Optional:
-- drop index if exists public.idx_player_accounts_last_profile;
-- alter table public.player_accounts drop column if exists last_profile_id;
