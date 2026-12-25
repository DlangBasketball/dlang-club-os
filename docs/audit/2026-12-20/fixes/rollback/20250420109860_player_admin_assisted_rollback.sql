-- ROLLBACK of supabase/migrations/20250420109860_player_admin_assisted.sql
-- (player portal: admin-assisted set-up and approval). Transaction-free on
-- purpose: run statement by statement (psql -f) or wrap it yourself. Run it
-- BEFORE the 109840 / 109820 / 109810 / 109800 rollbacks if those run too.
-- Restored bodies: player_pair_redeem as in 20250420109840, player_account_approve
-- as in 20250420109800 (admin approval = audit only, per 109840's core).
-- Data written meanwhile is kept where it matters: the consent_acceptances rows
-- of assisted approvals stay (consent records are immutable). The assisted
-- detail table is dropped: EXPORT IT FIRST if any assisted approval was made:
--   \copy (select * from public.player_account_assisted_consents) to 'player_account_assisted_consents.csv' csv header
-- The enum value notification_type 'player_account_assisted' cannot be removed; it stays unused.

-- 1) Previous function bodies.
-- Redeem: as 20250420109800; the same-login branch respects a protective
-- revoke and signs out the login's other devices (the new device signs in
-- after this call).
create or replace function public.player_pair_redeem(p_code_hash text, p_profile uuid, p_device_hash text)
returns jsonb language plpgsql security definer set search_path = public, auth as $$
declare c public.player_pairing_codes%rowtype; a public.athletes%rowtype; v_prev uuid; pa public.player_accounts%rowtype;
begin
  if not public.is_service_caller() then raise exception 'NOT_AUTHORIZED' using errcode = '42501'; end if;
  if p_profile is null then raise exception 'INVALID_INPUT' using errcode = 'P0001'; end if;
  select * into c from public.player_pairing_codes where code_hash = p_code_hash for update;
  if not found then raise exception 'CODE_INVALID' using errcode = 'P0001'; end if;
  if c.used_at is not null or c.expires_at <= now() then raise exception 'CODE_EXPIRED' using errcode = 'P0001'; end if;
  if not public.player_portal_on(c.org_id) then raise exception 'FEATURE_OFF' using errcode = 'P0001'; end if;
  select * into a from public.athletes where id = c.athlete_id and org_id = c.org_id and archived_at is null for update;
  if not found then raise exception 'NOT_FOUND' using errcode = 'P0002'; end if;
  if public.player_is_guardian(a.id, p_profile)
     or exists (select 1 from public.staff_roles where profile_id = p_profile and org_id = c.org_id and role::text in ('admin', 'finance', 'coach')) then
    raise exception 'PLAYER_IS_GUARDIAN' using errcode = 'P0001';
  end if;
  if exists (select 1 from public.athletes x where x.player_profile_id = p_profile and x.id <> a.id) then
    raise exception 'ALREADY_LINKED' using errcode = 'P0001';
  end if;
  select * into pa from public.player_accounts where athlete_id = a.id;
  if found and public.player_revoke_blocks(pa.status, pa.revoke_reason, pa.revoked_by, c.created_by) then
    raise exception 'REVOKED_BY_OTHER' using errcode = 'P0001';
  end if;
  v_prev := a.player_profile_id;
  update public.profiles set org_id = c.org_id where id = p_profile and org_id is null;
  if v_prev is not null and v_prev <> p_profile then
    perform set_config('app.player_unlink_reason', 'repaired', true);
    update public.athletes set player_profile_id = null, player_linked_at = null where id = a.id;
    perform set_config('app.player_unlink_reason', '', true);
  end if;
  perform set_config('app.player_link_method', 'device', true);
  perform set_config('app.player_link_approved_by', c.created_by::text, true);
  perform set_config('app.player_link_consent_version', coalesce(c.consent_version, 1)::text, true);
  if v_prev is distinct from p_profile then
    if not public.ta_link_player(a.id, p_profile, c.org_id) then raise exception 'ALREADY_LINKED' using errcode = 'P0001'; end if;
  else
    update public.player_accounts
       set status = 'active', method = 'device', approved_by = c.created_by, approved_at = now(),
           consent_version = c.consent_version, revoked_by = null, revoked_at = null, revoke_reason = null, expires_at = null,
           legacy_confirm_by = null
     where athlete_id = a.id;
    -- One phone at a time: the old devices of this managed login are signed out.
    if to_regclass('auth.sessions') is not null then
      execute 'delete from auth.sessions where user_id = $1' using p_profile;
    end if;
  end if;
  perform set_config('app.player_link_method', '', true);
  perform set_config('app.player_link_approved_by', '', true);
  perform set_config('app.player_link_consent_version', '', true);
  update public.player_accounts set guardians_notified_at = now() where athlete_id = a.id;
  insert into public.consent_acceptances (org_id, athlete_id, consent_form_id, accepted_version, status, accepted_by)
  select c.org_id, a.id, f.id, f.version, 'accepted', c.created_by
    from public.consent_forms f where f.org_id = c.org_id and f.key = 'player_account' and f.version = coalesce(c.consent_version, 1)
   order by (f.locale = 'en') desc limit 1;
  update public.player_pairing_codes set used_at = now(), used_by = p_profile where id = c.id;
  insert into public.player_pair_attempts (device_hash, ok) values (coalesce(p_device_hash, repeat('0', 64)), true);
  insert into public.audit_logs (org_id, actor_id, action, target_table, target_id, new_data)
  values (c.org_id, c.created_by, 'player.pair.redeem', 'player_accounts', a.id,
          jsonb_build_object('profile_id', p_profile, 'same_login', v_prev is not distinct from p_profile));
  return jsonb_build_object('ok', true, 'org_id', c.org_id, 'athlete_id', a.id, 'profile_id', p_profile);
end $$;

-- Guardian of the athlete (same club) or admin.
create or replace function public.player_account_approve(p_athlete uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_org uuid := public.current_org_id();
begin
  if auth.uid() is null or v_org is null then raise exception 'NOT_AUTHENTICATED' using errcode = '42501'; end if;
  if not exists (select 1 from public.athletes where id = p_athlete and org_id = v_org) then
    raise exception 'NOT_FOUND' using errcode = 'P0002';
  end if;
  if not (public.is_guardian_of_athlete(p_athlete) or public.is_admin()) then raise exception 'NOT_GUARDIAN' using errcode = '42501'; end if;
  return public.player_account_approve_core(p_athlete, auth.uid(), public.is_admin() and not public.is_guardian_of_athlete(p_athlete));
end $$;

-- 2) New functions.
drop function if exists public.player_accounts_admin_list(text, text, integer);
drop function if exists public.player_account_admin_view(uuid);
drop function if exists public.player_assisted_notices_due(integer);
drop function if exists public.player_account_assisted_approve(uuid, uuid, text, date, text, boolean);
drop function if exists public.player_invite_create_admin(uuid, text, text);
drop function if exists public.player_pair_create_admin(uuid, text);
drop function if exists public.player_restore_guardian_ok(uuid, uuid);
drop function if exists public.player_revoke_protective(text, text);
drop function if exists public.player_admin_can_manage(uuid);

-- 3) New table (export first, see above) and column.
drop table if exists public.player_account_assisted_consents;
drop function if exists public.player_assisted_consent_guard();
-- Admin-made codes still open would become guardian approvals after the
-- rollback: void them before dropping the flag.
update public.player_pairing_codes set expires_at = least(expires_at, now()) where created_by_admin and used_at is null;
alter table public.player_pairing_codes drop column if exists created_by_admin;
