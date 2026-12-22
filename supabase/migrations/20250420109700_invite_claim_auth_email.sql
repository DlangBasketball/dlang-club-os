-- ============================================================================
-- Security hotfix B1 (+ SF1, SF3): invitations are claimed only by the owner
-- of the CONFIRMED sign-in e-mail, never by whoever wrote that address into
-- profiles.email.
--
-- The bug: claim_my_invitations() and consume_invitation() compared the
-- invitation e-mail with profiles.email, and the profiles_update_self policy
-- lets every user change their own profiles.email. A signed-in user could set
-- it to a pending invite's address and claim it (admin, coach, guardian
-- invites, any club).
--
-- This migration is written to be applied in EITHER situation:
--   a) ALONE on the production schema (repo up to 20250420109100) as an
--      urgent hotfix: invitations have no token_hash / is_test columns and
--      there is no MFA gate yet;
--   b) as part of the wave 2 release, after 20250420109300 / 109500 / 109600.
-- The function bodies are schema-agnostic (columns added by 109300 are read
-- through to_jsonb(row)), and the parts that need 109300 objects are guarded.
-- 20250420109300 itself carries the same secure bodies, so applying it after
-- this hotfix does not reopen the hole.
--
-- 1. public.auth_confirmed_email(uuid): confirmed auth.users e-mail of a
--    profile (definer callers / service role only).
-- 2. consume_invitation(): matches the invitation against the confirmed auth
--    e-mail of p_profile (it is also called by server code for a profile that
--    is not auth.uid()); test invites grant nothing.
-- 3. claim_my_invitations(): same rule for the caller; token invitations and
--    test invites are skipped (accepted through the link only).
-- 4. profiles.email can no longer be changed by the user (or an admin) through
--    the API: a BEFORE INSERT/UPDATE trigger refuses any value other than the
--    caller's own confirmed auth e-mail. The service role, the auth system
--    and SECURITY DEFINER functions are unaffected.
-- 5. When 109300 is present: staff_invite_accept() uses the confirmed e-mail
--    (SF3), staff_invite_view() reports email_matches from it, and
--    msg_profile_is_office() honours the club's MFA requirement for the
--    caller (SF1).
-- Additive and idempotent. Rollback:
-- docs/audit/2026-12-20/fixes/rollback/20250420109700_rollback.sql (reopens B1).
-- ============================================================================

-- ---------------------------------------------------------------------------
-- 1. Confirmed auth e-mail of a profile
-- ---------------------------------------------------------------------------
create or replace function public.auth_confirmed_email(p_profile uuid)
returns citext language sql stable security definer set search_path = public, auth as $$
  select u.email::citext from auth.users u
   where u.id = p_profile and u.email_confirmed_at is not null and u.email is not null;
$$;
revoke all on function public.auth_confirmed_email(uuid) from public, anon, authenticated;
do $$ begin
  if exists (select 1 from pg_roles where rolname = 'service_role') then
    grant execute on function public.auth_confirmed_email(uuid) to service_role;
  end if;
end $$;

-- Is p_email the CALLER's own confirmed auth e-mail? (used by the profile
-- e-mail guard, which runs with the caller's rights; answers only about the
-- caller, so it is no lookup oracle for other accounts).
create or replace function public.is_my_confirmed_email(p_email citext)
returns boolean language sql stable security definer set search_path = public, auth as $$
  select p_email is not null and exists (
    select 1 from auth.users u
     where u.id = auth.uid() and u.email_confirmed_at is not null
       and lower(u.email) = lower(p_email::text));
$$;
revoke all on function public.is_my_confirmed_email(citext) from public, anon;
grant execute on function public.is_my_confirmed_email(citext) to authenticated;

-- ---------------------------------------------------------------------------
-- 2. consume_invitation(): confirmed auth e-mail of p_profile
-- ---------------------------------------------------------------------------
create or replace function public.consume_invitation(p_inv uuid, p_profile uuid)
returns boolean language plpgsql volatile security definer set search_path = public as $$
declare
  v_inv   public.invitations%rowtype;
  v_email citext;
begin
  if p_inv is null or p_profile is null then return false; end if;
  select * into v_inv from public.invitations where id = p_inv for update;
  if not found or v_inv.status <> 'pending' or v_inv.expires_at <= now() then return false; end if;
  -- Test invites (20250420109300) never grant anything.
  if coalesce((to_jsonb(v_inv) ->> 'is_test')::boolean, false) then return false; end if;
  -- The CONFIRMED sign-in address of the account, never profiles.email.
  v_email := public.auth_confirmed_email(p_profile);
  if v_email is null or v_email <> v_inv.email then return false; end if;

  perform public.ensure_org_membership(p_profile, v_inv.org_id, v_inv.role);
  -- 'parent' and 'player' are not staff roles (derived from family_members /
  -- athletes.player_profile_id).
  if v_inv.role::text not in ('parent', 'player') then
    insert into public.staff_roles (org_id, profile_id, role) values (v_inv.org_id, p_profile, v_inv.role)
    on conflict (org_id, profile_id, role) do nothing;
  end if;
  if v_inv.role::text = 'player' then
    perform public.ta_link_player(v_inv.athlete_id, p_profile, v_inv.org_id);
  end if;
  if v_inv.family_id is not null
     and exists (select 1 from public.families where id = v_inv.family_id and org_id = v_inv.org_id) then
    insert into public.family_members (family_id, profile_id, relation, is_primary)
    values (v_inv.family_id, p_profile, coalesce(v_inv.relation, 'guardian'),
            not exists (select 1 from public.family_members where family_id = v_inv.family_id))
    on conflict (family_id, profile_id) do nothing;
  end if;
  if v_inv.coach_id is not null then
    update public.coaches set profile_id = p_profile where id = v_inv.coach_id and org_id = v_inv.org_id;
  end if;
  update public.profiles set org_id = v_inv.org_id where id = p_profile and org_id is null;
  update public.invitations set status = 'accepted', accepted_at = now(), accepted_by = p_profile where id = p_inv;
  return true;
end $$;
revoke all on function public.consume_invitation(uuid, uuid) from public, anon, authenticated;
do $$ begin
  if exists (select 1 from pg_roles where rolname = 'service_role') then
    grant execute on function public.consume_invitation(uuid, uuid) to service_role;
  end if;
end $$;

-- ---------------------------------------------------------------------------
-- 3. claim_my_invitations(): confirmed auth e-mail of the caller
-- ---------------------------------------------------------------------------
create or replace function public.claim_my_invitations()
returns integer language plpgsql volatile security definer set search_path = public as $$
declare
  v_me    uuid := auth.uid();
  v_email citext;
  v_n     integer := 0;
  r       record;
begin
  if v_me is null then return 0; end if;
  v_email := public.auth_confirmed_email(v_me);
  if v_email is null then return 0; end if;
  for r in select i.id, to_jsonb(i) as j from public.invitations i
            where i.email = v_email
              and i.status = 'pending' and i.expires_at > now()
            order by i.created_at loop
    -- Token invitations (20250420109300) are accepted through the link only;
    -- test invites grant nothing.
    continue when (r.j ->> 'token_hash') is not null
               or coalesce((r.j ->> 'is_test')::boolean, false);
    if public.consume_invitation(r.id, v_me) then v_n := v_n + 1; end if;
  end loop;
  return v_n;
end $$;
revoke all on function public.claim_my_invitations() from public, anon;
grant execute on function public.claim_my_invitations() to authenticated;
do $$ begin
  if exists (select 1 from pg_roles where rolname = 'service_role') then
    grant execute on function public.claim_my_invitations() to service_role;
  end if;
end $$;

-- ---------------------------------------------------------------------------
-- 4. profiles.email: not writable by the user through the API
-- ---------------------------------------------------------------------------
-- Runs with the caller's rights (no SECURITY DEFINER) so current_user is the
-- API role. Same pattern as profiles_block_org_change().
create or replace function public.profiles_email_guard()
returns trigger language plpgsql set search_path = public as $$
begin
  if current_user not in ('authenticated', 'anon') then
    return new;  -- service role, auth system, SECURITY DEFINER functions
  end if;
  if tg_op = 'UPDATE' and new.email is not distinct from old.email then
    return new;
  end if;
  if new.email is null and tg_op = 'INSERT' then
    return new;
  end if;
  -- Only a sync to the caller's own confirmed sign-in address is accepted.
  if new.id = auth.uid() and public.is_my_confirmed_email(new.email) then
    return new;
  end if;
  raise exception 'PROFILE_EMAIL_READ_ONLY' using errcode = '42501';
end $$;
revoke all on function public.profiles_email_guard() from public, anon, authenticated;

drop trigger if exists trg_profiles_email_guard on public.profiles;
create trigger trg_profiles_email_guard
  before insert or update of email on public.profiles
  for each row execute function public.profiles_email_guard();

-- ---------------------------------------------------------------------------
-- 5. Objects of 20250420109300 (only when it is applied)
-- ---------------------------------------------------------------------------
do $do$
begin
  if exists (select 1 from information_schema.columns
              where table_schema = 'public' and table_name = 'invitations' and column_name = 'token_hash')
     and exists (select 1 from information_schema.columns
              where table_schema = 'public' and table_name = 'invitations' and column_name = 'is_test') then

    -- SF3: the signed-in owner of the CONFIRMED invited e-mail accepts.
    execute $fn$
create or replace function public.staff_invite_accept(p_token_hash text)
returns jsonb language plpgsql volatile security definer set search_path = public as $body$
declare
  v_me    uuid := auth.uid();
  v_inv   public.invitations%rowtype;
  v_email citext;
begin
  if v_me is null then raise exception 'NOT_AUTHENTICATED' using errcode = '42501'; end if;
  if p_token_hash is null or p_token_hash !~ '^[0-9a-f]{64}$' then
    raise exception 'NOT_FOUND' using errcode = 'P0002';
  end if;
  select * into v_inv from public.invitations where token_hash = p_token_hash for update;
  if not found then raise exception 'NOT_FOUND' using errcode = 'P0002'; end if;

  if v_inv.status = 'accepted' then
    if v_inv.accepted_by = v_me then
      return jsonb_build_object('ok', true, 'already', true, 'org_id', v_inv.org_id,
                                'role', v_inv.role::text, 'is_test', v_inv.is_test);
    end if;
    raise exception 'ALREADY_USED' using errcode = 'P0001';
  end if;
  if v_inv.status = 'revoked' then raise exception 'REVOKED' using errcode = 'P0001'; end if;
  if v_inv.status = 'expired' or v_inv.expires_at <= now() then
    raise exception 'EXPIRED' using errcode = 'P0001';
  end if;

  -- The session's own CONFIRMED address, never a value from the client.
  v_email := public.gc_auth_email();
  if v_email is null or v_email <> v_inv.email then
    raise exception 'WRONG_ACCOUNT' using errcode = '42501';
  end if;

  if v_inv.is_test then
    update public.invitations set status = 'accepted', accepted_at = now(), accepted_by = v_me where id = v_inv.id;
    return jsonb_build_object('ok', true, 'already', false, 'org_id', v_inv.org_id, 'role', v_inv.role::text, 'is_test', true);
  end if;

  -- A profile created before its e-mail was known keeps the auth address.
  update public.profiles set email = v_email where id = v_me and email is null;
  if not public.consume_invitation(v_inv.id, v_me) then
    raise exception 'ACCEPT_FAILED' using errcode = 'P0001';
  end if;
  return jsonb_build_object('ok', true, 'already', false, 'org_id', v_inv.org_id, 'role', v_inv.role::text, 'is_test', false);
end $body$;
$fn$;
    execute 'revoke all on function public.staff_invite_accept(text) from public, anon';
    execute 'grant execute on function public.staff_invite_accept(text) to authenticated';

    -- email_matches from the confirmed auth e-mail (UX hint only).
    execute $fn$
create or replace function public.staff_invite_view(p_token_hash text, p_profile uuid default null)
returns jsonb language plpgsql volatile security definer set search_path = public as $body$
declare
  v_inv    public.invitations%rowtype;
  v_club   record;
  v_status text;
  v_local  text;
  v_domain text;
  v_mine   citext;
begin
  if p_token_hash is null or p_token_hash !~ '^[0-9a-f]{64}$' then
    return jsonb_build_object('found', false);
  end if;
  select * into v_inv from public.invitations where token_hash = p_token_hash;
  if not found then return jsonb_build_object('found', false); end if;
  select name::text as name, slug::text as slug into v_club from public.organizations where id = v_inv.org_id;
  v_status := case when v_inv.status = 'pending' and v_inv.expires_at <= now() then 'expired' else v_inv.status::text end;
  if v_status = 'pending' and v_inv.opened_at is null then
    update public.invitations set opened_at = now() where id = v_inv.id;
  end if;
  v_local  := split_part(v_inv.email::text, '@', 1);
  v_domain := split_part(v_inv.email::text, '@', 2);
  if p_profile is not null then
    v_mine := public.auth_confirmed_email(p_profile);
  end if;
  return jsonb_build_object(
    'found', true,
    'status', v_status,
    'role', v_inv.role::text,
    'is_test', v_inv.is_test,
    'expires_at', v_inv.expires_at,
    'org_id', v_inv.org_id,
    'club', jsonb_build_object('name', v_club.name, 'slug', v_club.slug),
    'email_hint', left(v_local, 1) || repeat('*', greatest(least(length(v_local) - 1, 6), 1)) || '@' || v_domain,
    'email_matches', v_mine is not null and v_mine = v_inv.email,
    'accepted_by_me', p_profile is not null and v_inv.accepted_by = p_profile,
    'renewal_requested', v_inv.renewal_requested_at is not null);
end $body$;
$fn$;
    execute 'revoke all on function public.staff_invite_view(text, uuid) from public, anon, authenticated';
    if exists (select 1 from pg_roles where rolname = 'service_role') then
      execute 'grant execute on function public.staff_invite_view(text, uuid) to service_role';
    end if;
  end if;

  -- SF1: the caller's own office status follows the club's MFA requirement
  -- (same rule as has_role() / staff_mfa_ok() since 20250420109300). Other
  -- profiles (recipients, the service role) are judged on their roles alone.
  if exists (select 1 from information_schema.columns
              where table_schema = 'public' and table_name = 'organizations'
                and column_name = 'require_mfa_for_staff') then
    execute $fn$
create or replace function public.msg_profile_is_office(p_org uuid, p_profile uuid)
returns boolean language sql stable security definer set search_path = public as $body$
  select exists (
    select 1 from public.staff_roles
     where org_id = p_org and profile_id = p_profile and role in ('admin', 'finance'))
  and (
    p_profile is distinct from auth.uid()
    or coalesce(auth.jwt() ->> 'aal', '') = 'aal2'
    or not coalesce((select o.require_mfa_for_staff from public.organizations o where o.id = p_org), false));
$body$;
$fn$;
    execute 'revoke all on function public.msg_profile_is_office(uuid, uuid) from public, anon';
  end if;
end $do$;

-- ---------------------------------------------------------------------------
-- 6. Platform billing webhook: atomic event claim (security review SF6)
-- ---------------------------------------------------------------------------
-- The webhook claims an event id with INSERT ... ON CONFLICT DO NOTHING
-- RETURNING and only the claiming delivery applies it; a failed attempt
-- releases the claim (claimed_at = null), a crashed one expires after a lease.
-- Nullable, unused by the code running before the wave 2 release.
alter table public.billing_events add column if not exists claimed_at timestamptz;
comment on column public.billing_events.claimed_at is
  'When a webhook delivery claimed this event for processing; null = free to (re)claim.';
