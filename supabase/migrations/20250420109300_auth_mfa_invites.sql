-- ============================================================================
-- Sign-in a club can trust (roadmap N10) and staff invites that work every
-- time (roadmap N11). Audit rows AUTH-10, AUTH-14, AUTH-15, AUTH-19, SEC-23.
--
-- 1. organizations.require_mfa_for_staff
--      * false for every existing club (nobody is locked out on release);
--      * true for clubs created in a signed-in session from now on
--        (provision_tenant() is the only such path), set by a BEFORE INSERT
--        trigger so provision_tenant() itself is not redefined;
--      * changed only through set_require_mfa_for_staff(), which needs an
--        admin of the club at AAL2 (a verified TOTP factor) and is audited.
-- 2. has_role(): admin and finance powers need an AAL2 session while the
--    club requires MFA for staff. RLS is extended, not loosened: at AAL1 such
--    a user keeps coach / parent access only. Service role and clubs without
--    the setting are unchanged.
-- 3. Invitations: a link token (SHA-256 only in the database), 7-day expiry,
--    delivery and "opened" tracking, test invites, renewal requests.
--      * token invitations are accepted ONLY through staff_invite_accept()
--        by the signed-in owner of the invited e-mail: handle_new_user() and
--        claim_my_invitations() skip them, so a resent invite kills the old
--        link and a revoked invite grants nothing;
--      * the role, family, coach and club always come from the row;
--      * accepting twice is idempotent; another account gets ALREADY_USED;
--      * test invites never grant anything.
-- Additive and idempotent. Rollback: docs/audit/2026-12-20/fixes/WAVE2-auth.md.
-- ============================================================================

-- ---------------------------------------------------------------------------
-- 1. Club setting: require MFA for staff (admin, finance)
-- ---------------------------------------------------------------------------
alter table public.organizations
  add column if not exists require_mfa_for_staff boolean not null default false;

comment on column public.organizations.require_mfa_for_staff is
  'Admin and finance users need a verified TOTP factor (AAL2) to use their staff powers. '
  'Changed only through set_require_mfa_for_staff().';

create or replace function public.organizations_mfa_guard()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if tg_op = 'INSERT' then
    -- A club created in a signed-in session (provision_tenant) starts protected.
    -- Seeds, imports and the service role keep the column default (false).
    if auth.uid() is not null then
      new.require_mfa_for_staff := true;
    end if;
    return new;
  end if;
  if new.require_mfa_for_staff is distinct from old.require_mfa_for_staff
     and auth.uid() is not null
     and coalesce(current_setting('clubos.mfa_setting_rpc', true), '') <> 'on' then
    raise exception 'MFA_SETTING_RPC_ONLY' using errcode = '42501';
  end if;
  return new;
end $$;
revoke all on function public.organizations_mfa_guard() from public, anon, authenticated;

drop trigger if exists trg_organizations_mfa_guard on public.organizations;
create trigger trg_organizations_mfa_guard
  before insert or update of require_mfa_for_staff on public.organizations
  for each row execute function public.organizations_mfa_guard();

-- True when the role's powers are usable in this session.
create or replace function public.staff_mfa_ok(p_role public.app_role)
returns boolean language sql stable security definer set search_path = public as $$
  select p_role::text not in ('admin', 'finance')
      or coalesce(auth.jwt() ->> 'aal', '') = 'aal2'
      or not coalesce((select o.require_mfa_for_staff from public.organizations o
                        where o.id = public.current_org_id()), false);
$$;
revoke all on function public.staff_mfa_ok(public.app_role) from public, anon;
grant execute on function public.staff_mfa_ok(public.app_role) to authenticated, service_role;

-- has_role(): body of 20250420107000_active_role_mode.sql plus the MFA check.
create or replace function public.has_role(p_role public.app_role)
returns boolean language sql stable security definer set search_path = public as $$
  select exists (
    select 1 from public.staff_roles
     where profile_id = auth.uid()
       and role = p_role
       and org_id = public.current_org_id()
  ) and public.mode_allows_role(p_role)
    and public.staff_mfa_ok(p_role);
$$;

-- The app's view of the gate for the signed-in user (UX routing; RLS above is the boundary).
create or replace function public.staff_mfa_state()
returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'required', coalesce(o.require_mfa_for_staff, false),
    'staff', exists (select 1 from public.staff_roles r
                      where r.profile_id = auth.uid() and r.org_id = o.id and r.role in ('admin', 'finance')),
    'aal', coalesce(auth.jwt() ->> 'aal', 'aal1'))
    from public.organizations o
   where o.id = public.current_org_id()
     and auth.uid() is not null;
$$;
revoke all on function public.staff_mfa_state() from public, anon;
grant execute on function public.staff_mfa_state() to authenticated, service_role;

-- Messaging: the caller's own office status (admin / finance) follows the same
-- MFA requirement (security review SF1; same body in 20250420109700). Other
-- profiles (recipients, the service role) are judged on their roles alone.
create or replace function public.msg_profile_is_office(p_org uuid, p_profile uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select exists (
    select 1 from public.staff_roles
     where org_id = p_org and profile_id = p_profile and role in ('admin', 'finance'))
  and (
    p_profile is distinct from auth.uid()
    or coalesce(auth.jwt() ->> 'aal', '') = 'aal2'
    or not coalesce((select o.require_mfa_for_staff from public.organizations o where o.id = p_org), false));
$$;
revoke all on function public.msg_profile_is_office(uuid, uuid) from public, anon;

-- Settings -> Security. Admin of the caller's club only; switching ON needs
-- an AAL2 session (the admin has a verified factor and just used it).
create or replace function public.set_require_mfa_for_staff(p_on boolean)
returns jsonb language plpgsql volatile security definer set search_path = public as $$
declare
  v_org  uuid := public.current_org_id();
  v_prev boolean;
begin
  if auth.uid() is null or v_org is null or not public.is_admin() then
    raise exception 'NOT_AUTHORIZED' using errcode = '42501';
  end if;
  if p_on is null then raise exception 'INVALID_INPUT' using errcode = '22023'; end if;
  if p_on and coalesce(auth.jwt() ->> 'aal', '') <> 'aal2' then
    raise exception 'MFA_FACTOR_REQUIRED' using errcode = 'P0001';
  end if;
  select require_mfa_for_staff into v_prev from public.organizations where id = v_org for update;
  if v_prev is distinct from p_on then
    perform set_config('clubos.mfa_setting_rpc', 'on', true);
    update public.organizations set require_mfa_for_staff = p_on where id = v_org;
    perform set_config('clubos.mfa_setting_rpc', '', true);
    insert into public.audit_logs (org_id, actor_id, action, target_table, target_id, old_data, new_data)
    values (v_org, auth.uid(), case when p_on then 'security.mfa_required.on' else 'security.mfa_required.off' end,
            'organizations', v_org, jsonb_build_object('require_mfa_for_staff', v_prev),
            jsonb_build_object('require_mfa_for_staff', p_on));
  end if;
  return jsonb_build_object('require_mfa_for_staff', p_on, 'changed', v_prev is distinct from p_on);
end $$;
revoke all on function public.set_require_mfa_for_staff(boolean) from public, anon;
grant execute on function public.set_require_mfa_for_staff(boolean) to authenticated;

-- ---------------------------------------------------------------------------
-- 2. Invitations: link token, 7 days, delivery / opened tracking, tests
-- ---------------------------------------------------------------------------
alter table public.invitations add column if not exists token_hash text;
alter table public.invitations add column if not exists send_count integer not null default 0;
alter table public.invitations add column if not exists last_sent_at timestamptz;
alter table public.invitations add column if not exists send_status text;
alter table public.invitations add column if not exists opened_at timestamptz;
alter table public.invitations add column if not exists is_test boolean not null default false;
alter table public.invitations add column if not exists renewal_requested_at timestamptz;
alter table public.invitations alter column expires_at set default (now() + interval '7 days');

do $$
begin
  if not exists (select 1 from pg_constraint where conname = 'invitations_send_status_chk') then
    alter table public.invitations add constraint invitations_send_status_chk
      check (send_status is null or send_status in ('sent', 'failed'));
  end if;
  if not exists (select 1 from pg_constraint where conname = 'invitations_token_hash_chk') then
    alter table public.invitations add constraint invitations_token_hash_chk
      check (token_hash is null or token_hash ~ '^[0-9a-f]{64}$');
  end if;
end $$;

create unique index if not exists uniq_invitations_token_hash
  on public.invitations(token_hash) where token_hash is not null;

-- One OPEN real invite per e-mail and club; test invites do not block it.
drop index if exists public.uniq_invitations_pending;
create unique index uniq_invitations_pending
  on public.invitations(org_id, email) where status = 'pending' and not is_test;

comment on column public.invitations.token_hash is
  'SHA-256 (hex) of the e-mailed link token. Set: accepted only through staff_invite_accept().';

-- handle_new_user(): body of 20250420105900_public_entry_guardian_consent.sql;
-- token invitations are skipped (accepted through the link only).
create or replace function public.handle_new_user()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  v_inv public.invitations%rowtype;
  v_org uuid;
begin
  select * into v_inv
  from public.invitations
  where email = new.email
    and status = 'pending'
    and expires_at > now()
    and token_hash is null
    and not is_test
  order by created_at desc
  limit 1;

  insert into public.profiles (id, org_id, email, full_name, locale)
  values (
    new.id,
    v_inv.org_id,
    new.email,
    coalesce(new.raw_user_meta_data->>'full_name', new.email),
    coalesce(new.raw_user_meta_data->>'locale', 'en')
  )
  on conflict (id) do nothing;

  if v_inv.id is not null then
    if v_inv.role::text not in ('parent', 'player') then
      insert into public.staff_roles (org_id, profile_id, role)
      values (v_inv.org_id, new.id, v_inv.role)
      on conflict (org_id, profile_id, role) do nothing;
    end if;

    -- A player account: linked to its athlete (same club only).
    if v_inv.role::text = 'player' then
      perform public.ta_link_player(v_inv.athlete_id, new.id, v_inv.org_id);
    end if;

    if v_inv.family_id is not null
       and exists (select 1 from public.families where id = v_inv.family_id and org_id = v_inv.org_id) then
      insert into public.family_members (family_id, profile_id, relation, is_primary)
      values (
        v_inv.family_id,
        new.id,
        coalesce(v_inv.relation, 'guardian'),
        not exists (select 1 from public.family_members where family_id = v_inv.family_id)
      )
      on conflict (family_id, profile_id) do nothing;
    end if;

    if v_inv.coach_id is not null then
      update public.coaches set profile_id = new.id
       where id = v_inv.coach_id and org_id = v_inv.org_id;
    end if;

    update public.invitations
      set status = 'accepted', accepted_at = now(), accepted_by = new.id
      where id = v_inv.id;
  elsif nullif(btrim(coalesce(new.raw_user_meta_data->>'club_slug', '')), '') is not null then
    -- Club customer sign-up (Book a camp / training, Join the club): a guest
    -- family in that club. Never blocks the sign-up itself.
    begin
      v_org := public.gc_org_from_slug(new.raw_user_meta_data->>'club_slug');
      if v_org is not null then
        perform public.gc_family_bootstrap(new.id, v_org);
      end if;
    exception when others then
      null;
    end;
  end if;

  return new;
end;
$$;

-- Confirmed auth e-mail of a profile (definer callers / service role only).
-- Invitations are matched against it, NEVER against profiles.email, which the
-- user can edit (security review B1; same body in 20250420109700).
create or replace function public.auth_confirmed_email(p_profile uuid)
returns citext language sql stable security definer set search_path = public, auth as $$
  select u.email::citext from auth.users u
   where u.id = p_profile and u.email_confirmed_at is not null and u.email is not null;
$$;
revoke all on function public.auth_confirmed_email(uuid) from public, anon, authenticated;
grant execute on function public.auth_confirmed_email(uuid) to service_role;

-- consume_invitation(): body of 20250420104000_team_attendance.sql, matched
-- on the CONFIRMED auth e-mail of p_profile (B1); a test invite never grants
-- anything.
create or replace function public.consume_invitation(p_inv uuid, p_profile uuid)
returns boolean language plpgsql volatile security definer set search_path = public as $$
declare
  v_inv   public.invitations%rowtype;
  v_email citext;
begin
  if p_inv is null or p_profile is null then return false; end if;
  select * into v_inv from public.invitations where id = p_inv for update;
  if not found or v_inv.status <> 'pending' or v_inv.expires_at <= now() or v_inv.is_test then return false; end if;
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
grant execute on function public.consume_invitation(uuid, uuid) to service_role;

-- claim_my_invitations(): body of 20250420101400_family_multi_club.sql,
-- matched on the caller's CONFIRMED auth e-mail (B1); token invitations are
-- skipped (accepted through the link only).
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
  for r in select i.id from public.invitations i
            where i.email = v_email
              and i.status = 'pending' and i.expires_at > now()
              and i.token_hash is null and not i.is_test
            order by i.created_at loop
    if public.consume_invitation(r.id, v_me) then v_n := v_n + 1; end if;
  end loop;
  return v_n;
end $$;
revoke all on function public.claim_my_invitations() from public, anon;
grant execute on function public.claim_my_invitations() to authenticated, service_role;

-- What the holder of an invite link may see (server only, after hashing the
-- token): the club, the role, a masked e-mail, the effective status. The
-- first view of a still-open invite records opened_at.
create or replace function public.staff_invite_view(p_token_hash text, p_profile uuid default null)
returns jsonb language plpgsql volatile security definer set search_path = public as $$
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
end $$;
revoke all on function public.staff_invite_view(text, uuid) from public, anon, authenticated;
grant execute on function public.staff_invite_view(text, uuid) to service_role;

-- The signed-in owner of the invited e-mail accepts. Idempotent for them.
create or replace function public.staff_invite_accept(p_token_hash text)
returns jsonb language plpgsql volatile security definer set search_path = public as $$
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

  -- The session's own CONFIRMED address, never a value from the client (SF3).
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
end $$;
revoke all on function public.staff_invite_accept(text) from public, anon;
grant execute on function public.staff_invite_accept(text) to authenticated;

-- Admin re-issues an invite: new token (the old link stops working), fresh
-- 7 days, counters. Pending or expired invites of the admin's club only.
create or replace function public.staff_invite_renew(p_id uuid, p_token_hash text)
returns jsonb language plpgsql volatile security definer set search_path = public as $$
declare
  v_org uuid := public.current_org_id();
  v_inv public.invitations%rowtype;
begin
  if auth.uid() is null or v_org is null or not public.is_admin() then
    raise exception 'NOT_ADMIN' using errcode = '42501';
  end if;
  if p_token_hash is null or p_token_hash !~ '^[0-9a-f]{64}$' then
    raise exception 'INVALID_INPUT' using errcode = '22023';
  end if;
  select * into v_inv from public.invitations where id = p_id and org_id = v_org for update;
  if not found or v_inv.status not in ('pending', 'expired') then
    raise exception 'NOT_FOUND' using errcode = 'P0002';
  end if;
  if v_inv.last_sent_at is not null and v_inv.last_sent_at > now() - interval '30 seconds' then
    raise exception 'TOO_SOON' using errcode = 'P0001';
  end if;
  update public.invitations
     set token_hash = p_token_hash,
         status = 'pending',
         expires_at = now() + interval '7 days',
         opened_at = null,
         send_status = null,
         renewal_requested_at = null,
         last_sent_at = now(),
         send_count = send_count + 1
   where id = v_inv.id;
  return jsonb_build_object('id', v_inv.id, 'email', v_inv.email::text, 'role', v_inv.role::text, 'is_test', v_inv.is_test);
end $$;
revoke all on function public.staff_invite_renew(uuid, text) from public, anon;
grant execute on function public.staff_invite_renew(uuid, text) to authenticated;

-- The holder of an expired / revoked link asks for a new one (server only,
-- after hashing). At most one request a day; returns who to tell.
create or replace function public.staff_invite_request_renewal(p_token_hash text)
returns jsonb language plpgsql volatile security definer set search_path = public as $$
declare
  v_inv public.invitations%rowtype;
begin
  if p_token_hash is null or p_token_hash !~ '^[0-9a-f]{64}$' then
    return jsonb_build_object('ok', false);
  end if;
  select * into v_inv from public.invitations where token_hash = p_token_hash for update;
  if not found or v_inv.status = 'accepted' or v_inv.is_test then
    return jsonb_build_object('ok', false);
  end if;
  if v_inv.renewal_requested_at is not null and v_inv.renewal_requested_at > now() - interval '1 day' then
    return jsonb_build_object('ok', true, 'notify', false);
  end if;
  update public.invitations set renewal_requested_at = now() where id = v_inv.id;
  insert into public.audit_logs (org_id, actor_id, action, target_table, target_id, new_data)
  values (v_inv.org_id, null, 'invitation.renewal_requested', 'invitations', v_inv.id, jsonb_build_object('role', v_inv.role::text));
  return jsonb_build_object('ok', true, 'notify', true, 'org_id', v_inv.org_id,
                            'invited_by', v_inv.invited_by, 'role', v_inv.role::text);
end $$;
revoke all on function public.staff_invite_request_renewal(text) from public, anon, authenticated;
grant execute on function public.staff_invite_request_renewal(text) to service_role;

-- ---------------------------------------------------------------------------
-- 3. E-mail template keys (email_logs.template / notification_type labels).
--    staff_invitation: the invite e-mail; auth_link: sign-in / password reset
--    links (sent directly, never stored as notifications).
-- ---------------------------------------------------------------------------
alter type public.notification_type add value if not exists 'staff_invitation';
alter type public.notification_type add value if not exists 'auth_link';
