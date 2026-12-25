-- ============================================================================
-- 20250420109860_player_admin_assisted.sql — Player portal: admin-assisted
-- setup and approval (founder request 2026-12-22: "admin should be able to add
-- the child if parent has problem adding the child and be able confirm with
-- admin").
-- Spec: docs/specs/2026-12-player-portal.md. Note:
-- docs/audit/2026-12-20/fixes/WAVE2-player-admin.md.
--
--   1. Admin set-up on behalf of the family (no approval is given by it):
--        player_invite_create_admin  e-mail invite to the child's own address
--        player_pair_create_admin    pairing code / QR (10 min, single use,
--                                    5 per admin per hour)
--      A login made this way is PENDING under the club's approval age; the
--      guardians get the usual approval request.
--   2. player_account_assisted_approve: an admin records that a NAMED guardian
--      of the athlete confirmed (in person / phone / e-mail / signed paper
--      form, on a date, optional short note, mandatory confirmation tick).
--      Stored as an assisted consent: player_account_assisted_consents
--      (method 'admin_assisted', guardian_profile_id = the guardian,
--      recorded_by = the admin, channel, confirmed_on, consent version) plus a
--      consent_acceptances row in the guardian's name (recorded_by = admin).
--      Audit-logged. The row is also the outbox of the safeguard notice to
--      every guardian (notice_sent_at).
--   3. A plain admin approve (player_account_approve by a non-guardian admin)
--      is refused: ASSISTED_FORM_REQUIRED. (20250420109840 made it audit-only.)
--   4. COPPA: where the US under-13 rule applies (org_requires_vpc), an
--      assisted approval for an under-13 is refused (GUARDIAN_REQUIRED).
--   5. "Most protective wins" on restore: a revoke made by a guardian can be
--      restored only by naming THAT guardian; a revoke from the family-contact
--      e-mail link only by naming the guardian whose login is that address; a
--      revoke by staff (or an unlink / expiry) by naming any guardian.
--   6. Admin reads: player_account_admin_view (panel), player_accounts_admin_list
--      (follow-up list). Service: player_assisted_notices_due (outbox claim).
--
-- Redefines (copies of 20250420109840 + the admin branch): player_pair_redeem,
-- player_account_approve. Additive and idempotent.
-- Rollback: docs/audit/2026-12-20/fixes/rollback/20250420109860_player_admin_assisted_rollback.sql
-- ============================================================================

-- ---------------------------------------------------------------------------
-- 0) Notification type for the safeguard notice (additive enum value; nothing
--    in this migration uses it, so it is safe inside a transaction).
-- ---------------------------------------------------------------------------
do $$ begin
  execute 'alter type public.notification_type add value if not exists ''player_account_assisted''';
end $$;

-- ---------------------------------------------------------------------------
-- 1) Pairing codes made by an admin carry no approval
-- ---------------------------------------------------------------------------
alter table public.player_pairing_codes add column if not exists created_by_admin boolean not null default false;

-- ---------------------------------------------------------------------------
-- 2) Assisted consents (also the outbox of the guardians' safeguard notice)
-- ---------------------------------------------------------------------------
create table if not exists public.player_account_assisted_consents (
  id                    uuid primary key default gen_random_uuid(),
  org_id                uuid not null references public.organizations(id) on delete cascade,
  athlete_id            uuid not null references public.athletes(id) on delete cascade,
  account_profile_id    uuid references public.profiles(id) on delete set null,
  method                text not null default 'admin_assisted',
  kind                  text not null,
  guardian_profile_id   uuid references public.profiles(id) on delete set null,
  recorded_by           uuid references public.profiles(id) on delete set null,
  channel               text not null,
  confirmed_on          date not null,
  note                  text,
  consent_form_id       uuid references public.consent_forms(id) on delete set null,
  consent_version       integer not null,
  consent_acceptance_id uuid references public.consent_acceptances(id) on delete set null,
  notice_sent_at        timestamptz,
  created_at            timestamptz not null default now(),
  updated_at            timestamptz not null default now(),
  constraint player_assisted_method_chk check (method = 'admin_assisted'),
  constraint player_assisted_kind_chk check (kind in ('approve', 'restore')),
  constraint player_assisted_channel_chk check (channel in ('in_person', 'phone', 'email', 'paper_form')),
  constraint player_assisted_note_chk check (note is null or length(note) <= 300)
);
create index if not exists idx_player_assisted_org on public.player_account_assisted_consents(org_id, created_at desc);
create index if not exists idx_player_assisted_athlete on public.player_account_assisted_consents(athlete_id, created_at desc);
create index if not exists idx_player_assisted_outbox on public.player_account_assisted_consents(created_at) where notice_sent_at is null;

drop trigger if exists trg_player_account_assisted_consents_updated on public.player_account_assisted_consents;
create trigger trg_player_account_assisted_consents_updated before update on public.player_account_assisted_consents
  for each row execute function public.set_updated_at();
drop trigger if exists trg_audit_player_account_assisted_consents on public.player_account_assisted_consents;
create trigger trg_audit_player_account_assisted_consents after insert or update or delete on public.player_account_assisted_consents
  for each row execute function public.ca_audit_trigger('note');

-- A consent record is immutable: only the outbox marker may change (once).
create or replace function public.player_assisted_consent_guard()
returns trigger language plpgsql set search_path = public as $$
begin
  if tg_op = 'DELETE' then
    -- Only the cascade of an athlete / club deletion removes a record (the
    -- parent row is already gone when the cascade runs).
    if not exists (select 1 from public.athletes where id = old.athlete_id) then return old; end if;
    raise exception 'IMMUTABLE' using errcode = '42501';
  end if;
  if (to_jsonb(new) - 'notice_sent_at' - 'updated_at' - 'guardian_profile_id' - 'recorded_by' - 'account_profile_id'
                    - 'consent_form_id' - 'consent_acceptance_id')
     is distinct from
     (to_jsonb(old) - 'notice_sent_at' - 'updated_at' - 'guardian_profile_id' - 'recorded_by' - 'account_profile_id'
                    - 'consent_form_id' - 'consent_acceptance_id')
     or (old.notice_sent_at is not null and new.notice_sent_at is distinct from old.notice_sent_at)
     -- Reference columns only ever go to null (on delete set null of the referenced row).
     or (new.guardian_profile_id is distinct from old.guardian_profile_id and new.guardian_profile_id is not null)
     or (new.recorded_by is distinct from old.recorded_by and new.recorded_by is not null)
     or (new.account_profile_id is distinct from old.account_profile_id and new.account_profile_id is not null)
     or (new.consent_form_id is distinct from old.consent_form_id and new.consent_form_id is not null)
     or (new.consent_acceptance_id is distinct from old.consent_acceptance_id and new.consent_acceptance_id is not null) then
    raise exception 'IMMUTABLE' using errcode = '42501';
  end if;
  return new;
end $$;
drop trigger if exists trg_player_assisted_consent_guard on public.player_account_assisted_consents;
create trigger trg_player_assisted_consent_guard before update or delete on public.player_account_assisted_consents
  for each row execute function public.player_assisted_consent_guard();

alter table public.player_account_assisted_consents enable row level security;
alter table public.player_account_assisted_consents force row level security;

drop policy if exists platform_tenant_isolation on public.player_account_assisted_consents;
create policy platform_tenant_isolation on public.player_account_assisted_consents as restrictive for all
  using (org_id = (select public.current_org_id())) with check (org_id = (select public.current_org_id()));
drop policy if exists platform_suspension_guard on public.player_account_assisted_consents;
create policy platform_suspension_guard on public.player_account_assisted_consents as restrictive for all
  using (not coalesce(org_id = any ((select public.suspended_org_ids())::uuid[]), false))
  with check (not coalesce(org_id = any ((select public.suspended_org_ids())::uuid[]), false));
-- Read: admins of the club. Writes: player_account_assisted_approve only.
drop policy if exists player_assisted_select on public.player_account_assisted_consents;
create policy player_assisted_select on public.player_account_assisted_consents for select
  using (org_id = public.current_org_id() and public.is_admin());
drop policy if exists player_assisted_insert on public.player_account_assisted_consents;
create policy player_assisted_insert on public.player_account_assisted_consents for insert with check (false);
drop policy if exists player_assisted_update on public.player_account_assisted_consents;
create policy player_assisted_update on public.player_account_assisted_consents for update using (false) with check (false);
drop policy if exists player_assisted_delete on public.player_account_assisted_consents;
create policy player_assisted_delete on public.player_account_assisted_consents for delete using (false);

revoke all on public.player_account_assisted_consents from anon;
do $$
begin
  if exists (select 1 from pg_roles where rolname = 'authenticated') then
    revoke insert, update, delete on public.player_account_assisted_consents from authenticated;
    grant select on public.player_account_assisted_consents to authenticated;
  end if;
  if exists (select 1 from pg_roles where rolname = 'service_role') then
    grant all on public.player_account_assisted_consents to service_role;
  end if;
end $$;

-- ---------------------------------------------------------------------------
-- 3) Helpers
-- ---------------------------------------------------------------------------
-- Admin of the caller's club, for an athlete of that club that is not archived.
create or replace function public.player_admin_can_manage(p_athlete uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select auth.uid() is not null and public.is_admin() and exists (
    select 1 from public.athletes a
     where a.id = p_athlete and a.org_id = public.current_org_id() and a.archived_at is null
       and a.status not in ('archived', 'erased'));
$$;

-- Is the account turned off in a way only a restore with a guardian's
-- confirmation can undo (any revoke except unlink / expiry / re-pair)?
create or replace function public.player_revoke_protective(p_status text, p_reason text)
returns boolean language sql immutable set search_path = public as $$
  select coalesce(p_status, '') = 'revoked' and coalesce(p_reason, '') not in ('unlinked', 'expired', 'repaired');
$$;

-- "Most protective wins" for an assisted restore: may p_guardian be named?
--   * revoke by a guardian            -> only that guardian;
--   * revoke from the family-contact e-mail link (nobody known)
--                                     -> only the guardian whose login is that address;
--   * revoke by staff, unlink, expiry -> any guardian of the athlete.
create or replace function public.player_restore_guardian_ok(p_athlete uuid, p_guardian uuid)
returns boolean language plpgsql stable security definer set search_path = public as $$
declare pa public.player_accounts%rowtype; a public.athletes%rowtype;
begin
  select * into pa from public.player_accounts where athlete_id = p_athlete;
  if not found or not public.player_revoke_protective(pa.status, pa.revoke_reason) then return true; end if;
  select * into a from public.athletes where id = p_athlete;
  if pa.revoked_by is null then
    return exists (select 1 from public.families f join public.profiles pf on pf.id = p_guardian
                    where f.id = a.family_id and f.contact_email is not null and lower(pf.email::text) = lower(f.contact_email::text));
  end if;
  if public.player_is_guardian(p_athlete, pa.revoked_by) then return pa.revoked_by = p_guardian; end if;
  return true;
end $$;

-- ---------------------------------------------------------------------------
-- 4) Admin set-up on behalf of the family (gives no approval)
-- ---------------------------------------------------------------------------
create or replace function public.player_pair_create_admin(p_athlete uuid, p_code_hash text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_me uuid := auth.uid();
  v_org uuid := public.current_org_id();
  a public.athletes%rowtype;
  pa public.player_accounts%rowtype;
  v_id uuid;
  v_exp timestamptz := now() + interval '10 minutes';
begin
  if v_me is null or v_org is null then raise exception 'NOT_AUTHENTICATED' using errcode = '42501'; end if;
  if not public.player_admin_can_manage(p_athlete) then raise exception 'NOT_AUTHORIZED' using errcode = '42501'; end if;
  if not public.player_portal_on(v_org) then raise exception 'FEATURE_OFF' using errcode = 'P0001'; end if;
  if p_code_hash is null or p_code_hash !~ '^[0-9a-f]{64}$' then raise exception 'INVALID_INPUT' using errcode = 'P0001'; end if;
  select * into a from public.athletes where id = p_athlete and org_id = v_org;
  select * into pa from public.player_accounts where athlete_id = p_athlete;
  if found then
    if public.player_revoke_protective(pa.status, pa.revoke_reason) then
      raise exception 'RESTORE_REQUIRED' using errcode = 'P0001';
    end if;
    if pa.status <> 'revoked' and pa.method not in ('device') and a.player_profile_id is not null then
      raise exception 'ALREADY_LINKED' using errcode = 'P0001';
    end if;
  end if;
  if (select count(*) from public.player_pairing_codes
       where created_by = v_me and created_at > now() - interval '1 hour') >= 5 then
    raise exception 'RATE_LIMITED' using errcode = 'P0001';
  end if;
  update public.player_pairing_codes set expires_at = least(expires_at, now())
   where athlete_id = p_athlete and used_at is null and expires_at > now();
  insert into public.player_pairing_codes (org_id, athlete_id, created_by, created_by_admin, code_hash, consent_version, expires_at)
  values (v_org, p_athlete, v_me, true, p_code_hash, null, v_exp) returning id into v_id;
  perform public.ca_audit(v_org, 'player.pair.create', 'player_pairing_codes', v_id,
                          jsonb_build_object('athlete_id', p_athlete, 'by', 'admin'));
  return jsonb_build_object('id', v_id, 'expires_at', v_exp, 'consent_version', null);
end $$;

create or replace function public.player_invite_create_admin(p_athlete uuid, p_email text, p_token_hash text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_me uuid := auth.uid(); v_org uuid := public.current_org_id(); a public.athletes%rowtype; pa public.player_accounts%rowtype;
        v_email citext := lower(btrim(coalesce(p_email, ''))); v_id uuid; v_exp timestamptz;
begin
  if v_me is null or v_org is null then raise exception 'NOT_AUTHENTICATED' using errcode = '42501'; end if;
  if not public.player_admin_can_manage(p_athlete) then raise exception 'NOT_AUTHORIZED' using errcode = '42501'; end if;
  if not public.player_portal_on(v_org) then raise exception 'FEATURE_OFF' using errcode = 'P0001'; end if;
  if v_email = '' or length(v_email) > 254 or v_email !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' or v_email like '%.invalid' then
    raise exception 'INVALID_INPUT' using errcode = 'P0001';
  end if;
  if p_token_hash is null or p_token_hash !~ '^[0-9a-f]{64}$' then raise exception 'INVALID_INPUT' using errcode = 'P0001'; end if;
  select * into a from public.athletes where id = p_athlete and org_id = v_org;
  select * into pa from public.player_accounts where athlete_id = p_athlete;
  if found and public.player_revoke_protective(pa.status, pa.revoke_reason) then
    raise exception 'RESTORE_REQUIRED' using errcode = 'P0001';
  end if;
  if a.player_profile_id is not null then raise exception 'ALREADY_LINKED' using errcode = 'P0001'; end if;
  -- A minor's login is never a guardian's or a staff member's.
  if exists (select 1 from public.family_members fm join public.profiles pf on pf.id = fm.profile_id
              where fm.family_id = a.family_id and pf.email = v_email)
     or exists (select 1 from public.staff_roles sr join public.profiles pf on pf.id = sr.profile_id
                 where sr.org_id = v_org and pf.email = v_email and sr.role::text in ('admin', 'finance', 'coach')) then
    raise exception 'PLAYER_IS_GUARDIAN' using errcode = 'P0001';
  end if;
  if (select count(*) from public.invitations where invited_by = v_me and role::text = 'player'
        and created_at > now() - interval '1 hour') >= 5 then
    raise exception 'RATE_LIMITED' using errcode = 'P0001';
  end if;
  update public.invitations set status = 'revoked'
   where org_id = v_org and email = v_email and status = 'pending';
  insert into public.invitations (org_id, email, role, athlete_id, invited_by, token_hash, send_count, last_sent_at)
  values (v_org, v_email, 'player', p_athlete, v_me, p_token_hash, 1, now())
  returning id, expires_at into v_id, v_exp;
  -- No consent: an admin's invite is not a guardian's approval (the link
  -- trigger finds no guardian inviter, so the account starts pending).
  perform public.ca_audit(v_org, 'player.invite', 'invitations', v_id, jsonb_build_object('athlete_id', p_athlete, 'by', 'admin'));
  return jsonb_build_object('invitation_id', v_id, 'expires_at', v_exp);
end $$;

-- Redeem: as 20250420109840, plus codes made by an admin give no approval
-- (no approver, no consent row; pending under the approval age; the guardians
-- are told by the regular new-login notice).
create or replace function public.player_pair_redeem(p_code_hash text, p_profile uuid, p_device_hash text)
returns jsonb language plpgsql security definer set search_path = public, auth as $$
declare c public.player_pairing_codes%rowtype; a public.athletes%rowtype; v_prev uuid; pa public.player_accounts%rowtype;
        v_need boolean; v_age integer;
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
  if found and (public.player_revoke_blocks(pa.status, pa.revoke_reason, pa.revoked_by, c.created_by)
                or (c.created_by_admin and public.player_revoke_protective(pa.status, pa.revoke_reason))) then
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
  if not c.created_by_admin then
    perform set_config('app.player_link_approved_by', c.created_by::text, true);
    perform set_config('app.player_link_consent_version', coalesce(c.consent_version, 1)::text, true);
  end if;
  if v_prev is distinct from p_profile then
    if not public.ta_link_player(a.id, p_profile, c.org_id) then raise exception 'ALREADY_LINKED' using errcode = 'P0001'; end if;
  elsif not c.created_by_admin then
    update public.player_accounts
       set status = 'active', method = 'device', approved_by = c.created_by, approved_at = now(),
           consent_version = c.consent_version, revoked_by = null, revoked_at = null, revoke_reason = null, expires_at = null,
           legacy_confirm_by = null
     where athlete_id = a.id;
  else
    -- Admin code, same login: an active account moves to the new phone as it
    -- is; otherwise it waits for a guardian under the approval age.
    v_age := public.player_age_on(a.dob, public.ta_today(c.org_id));
    v_need := v_age is null or v_age < public.player_guardian_approval_age(c.org_id);
    update public.player_accounts
       set method = 'device',
           status = case when status = 'active' or not v_need then 'active' else 'pending' end,
           approval_required = case when status = 'active' then approval_required else v_need end,
           approved_by = case when status = 'active' then approved_by end,
           approved_at = case when status = 'active' then approved_at end,
           consent_version = case when status = 'active' then consent_version end,
           expires_at = case when status <> 'active' and v_need then now() + interval '14 days' end,
           revoked_by = null, revoked_at = null, revoke_reason = null, guardians_notified_at = null
     where athlete_id = a.id;
  end if;
  if v_prev is not distinct from p_profile then
    -- One phone at a time: the old devices of this managed login are signed out.
    if to_regclass('auth.sessions') is not null then
      execute 'delete from auth.sessions where user_id = $1' using p_profile;
    end if;
  end if;
  perform set_config('app.player_link_method', '', true);
  perform set_config('app.player_link_approved_by', '', true);
  perform set_config('app.player_link_consent_version', '', true);
  if not c.created_by_admin then
    update public.player_accounts set guardians_notified_at = now() where athlete_id = a.id;
    insert into public.consent_acceptances (org_id, athlete_id, consent_form_id, accepted_version, status, accepted_by)
    select c.org_id, a.id, f.id, f.version, 'accepted', c.created_by
      from public.consent_forms f where f.org_id = c.org_id and f.key = 'player_account' and f.version = coalesce(c.consent_version, 1)
     order by (f.locale = 'en') desc limit 1;
  end if;
  update public.player_pairing_codes set used_at = now(), used_by = p_profile where id = c.id;
  insert into public.player_pair_attempts (device_hash, ok) values (coalesce(p_device_hash, repeat('0', 64)), true);
  insert into public.audit_logs (org_id, actor_id, action, target_table, target_id, new_data)
  values (c.org_id, c.created_by, 'player.pair.redeem', 'player_accounts', a.id,
          jsonb_build_object('profile_id', p_profile, 'same_login', v_prev is not distinct from p_profile,
                             'by', case when c.created_by_admin then 'admin' else 'guardian' end));
  return jsonb_build_object('ok', true, 'org_id', c.org_id, 'athlete_id', a.id, 'profile_id', p_profile);
end $$;

-- ---------------------------------------------------------------------------
-- 5) A plain admin approve is no longer possible: guardians approve; admins
--    use the assisted form (player_account_assisted_approve).
-- ---------------------------------------------------------------------------
create or replace function public.player_account_approve(p_athlete uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_org uuid := public.current_org_id();
begin
  if auth.uid() is null or v_org is null then raise exception 'NOT_AUTHENTICATED' using errcode = '42501'; end if;
  if not exists (select 1 from public.athletes where id = p_athlete and org_id = v_org) then
    raise exception 'NOT_FOUND' using errcode = 'P0002';
  end if;
  if public.is_guardian_of_athlete(p_athlete) then
    return public.player_account_approve_core(p_athlete, auth.uid(), false);
  end if;
  if public.is_admin() then raise exception 'ASSISTED_FORM_REQUIRED' using errcode = 'P0001'; end if;
  raise exception 'NOT_GUARDIAN' using errcode = '42501';
end $$;

-- ---------------------------------------------------------------------------
-- 6) Assisted approval / restore
-- ---------------------------------------------------------------------------
create or replace function public.player_account_assisted_approve(
  p_athlete uuid, p_guardian uuid, p_channel text, p_confirmed_on date, p_note text, p_confirmed boolean)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_me uuid := auth.uid();
  v_org uuid := public.current_org_id();
  a public.athletes%rowtype;
  pa public.player_accounts%rowtype;
  f public.consent_forms%rowtype;
  v_today date;
  v_note text := nullif(btrim(coalesce(p_note, '')), '');
  v_kind text;
  v_ca uuid;
  v_id uuid;
  v_at timestamptz;
  v_source text;
begin
  if v_me is null or v_org is null then raise exception 'NOT_AUTHENTICATED' using errcode = '42501'; end if;
  if not public.player_admin_can_manage(p_athlete) then raise exception 'NOT_AUTHORIZED' using errcode = '42501'; end if;
  if not public.player_portal_on(v_org) then raise exception 'FEATURE_OFF' using errcode = 'P0001'; end if;
  if p_confirmed is not true then raise exception 'CONSENT_REQUIRED' using errcode = 'P0001'; end if;
  v_today := public.ta_today(v_org);
  if p_channel is null or p_channel not in ('in_person', 'phone', 'email', 'paper_form')
     or p_confirmed_on is null or p_confirmed_on < v_today - 365
     or (v_note is not null and length(v_note) > 300) or p_guardian is null then
    raise exception 'INVALID_INPUT' using errcode = 'P0001';
  end if;
  if p_confirmed_on > v_today then raise exception 'DATE_IN_FUTURE' using errcode = 'P0001'; end if;

  select * into a from public.athletes where id = p_athlete and org_id = v_org for update;
  select * into pa from public.player_accounts where athlete_id = p_athlete for update;
  if not found or pa.profile_id is null or a.player_profile_id is distinct from pa.profile_id then
    raise exception 'NO_LOGIN' using errcode = 'P0001';
  end if;
  if pa.status = 'active' and not public.player_account_unconfirmed(pa) then
    return jsonb_build_object('status', 'active', 'replayed', true, 'athlete_id', p_athlete);
  end if;
  -- COPPA: verifiable parental consent for a US under-13 is a guardian's own act.
  if public.org_requires_vpc(v_org) and coalesce(public.player_age_on(a.dob, v_today) < 13, true) then
    raise exception 'GUARDIAN_REQUIRED' using errcode = 'P0001';
  end if;
  if not public.player_is_guardian(p_athlete, p_guardian) then
    raise exception 'GUARDIAN_MISMATCH' using errcode = 'P0001';
  end if;
  if pa.status = 'revoked' then
    v_kind := 'restore';
    if not public.player_restore_guardian_ok(p_athlete, p_guardian) then
      raise exception 'RESTORE_GUARDIAN_ONLY' using errcode = 'P0001';
    end if;
  else
    v_kind := 'approve';
  end if;

  f := public.player_account_consent_form(v_org);
  v_at := case when p_confirmed_on = v_today then now()
               else (p_confirmed_on::timestamp + time '12:00') at time zone public.ta_tz(v_org) end;
  v_source := case p_channel when 'paper_form' then 'paper' when 'email' then 'email' else 'verbal' end;
  insert into public.consent_acceptances (org_id, athlete_id, consent_form_id, accepted_version, status, accepted_by, accepted_at,
                                          source, recorded_by)
  values (v_org, p_athlete, f.id, f.version, 'accepted', p_guardian, v_at, v_source, v_me)
  returning id into v_ca;
  insert into public.player_account_assisted_consents
    (org_id, athlete_id, account_profile_id, method, kind, guardian_profile_id, recorded_by, channel, confirmed_on, note,
     consent_form_id, consent_version, consent_acceptance_id)
  values (v_org, p_athlete, pa.profile_id, 'admin_assisted', v_kind, p_guardian, v_me, p_channel, p_confirmed_on, v_note,
          f.id, f.version, v_ca)
  returning id into v_id;
  update public.player_accounts
     set status = 'active', approved_by = p_guardian, approved_at = now(), consent_version = f.version,
         revoked_by = null, revoked_at = null, revoke_reason = null, expires_at = null, legacy_confirm_by = null,
         -- The assisted notice (outbox above) replaces the new-login notice.
         guardians_notified_at = coalesce(guardians_notified_at, now())
   where athlete_id = p_athlete;
  -- Open e-mail approve links are void: the account is decided.
  update public.player_account_tokens set used_at = coalesce(used_at, now())
   where athlete_id = p_athlete and kind = 'approve' and used_at is null;
  insert into public.audit_logs (org_id, actor_id, action, target_table, target_id, new_data)
  values (v_org, v_me, 'player.account.assisted_approve', 'player_accounts', p_athlete,
          jsonb_build_object('method', 'admin_assisted', 'kind', v_kind, 'guardian_profile_id', p_guardian, 'recorded_by', v_me,
                             'channel', p_channel, 'confirmed_on', p_confirmed_on, 'consent_version', f.version,
                             'assisted_consent_id', v_id, 'has_note', v_note is not null,
                             'previous_status', pa.status, 'previous_revoke_reason',
                             case when pa.revoke_reason in ('unlinked', 'expired', 'repaired', 'email_link') then pa.revoke_reason
                                  when pa.revoke_reason is not null then 'note' end));
  return jsonb_build_object('status', 'active', 'replayed', false, 'athlete_id', p_athlete, 'kind', v_kind,
                            'consent_version', f.version, 'assisted_consent_id', v_id);
end $$;

-- ---------------------------------------------------------------------------
-- 7) Admin reads
-- ---------------------------------------------------------------------------
-- The "Player app" panel of the admin athlete page. First names / display
-- names only; no contact data; the typed revoke reason is not shown.
create or replace function public.player_account_admin_view(p_athlete uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare
  v_org uuid := public.current_org_id();
  a public.athletes%rowtype;
  pa public.player_accounts%rowtype;
  v_age integer;
  v_vpc boolean;
  v_has boolean;
  v_last jsonb;
  v_guardians jsonb;
  v_revoker text;
begin
  if not public.player_admin_can_manage(p_athlete) then raise exception 'NOT_AUTHORIZED' using errcode = '42501'; end if;
  select * into a from public.athletes where id = p_athlete;
  select * into pa from public.player_accounts where athlete_id = p_athlete;
  v_has := found;
  v_age := public.player_age_on(a.dob, public.ta_today(v_org));
  v_vpc := public.org_requires_vpc(v_org) and coalesce(v_age < 13, true);
  v_revoker := case when not v_has or pa.status <> 'revoked' then null
                    when not public.player_revoke_protective(pa.status, pa.revoke_reason) then 'system'
                    when pa.revoked_by is null then 'family_contact'
                    when public.player_is_guardian(p_athlete, pa.revoked_by) then 'guardian'
                    else 'staff' end;
  select coalesce(jsonb_agg(jsonb_build_object(
           'profile_id', fm.profile_id,
           'name', coalesce(nullif(btrim(pf.full_name), ''), split_part(pf.email::text, '@', 1)),
           'relation', fm.relation,
           'is_revoker', v_has and pa.status = 'revoked' and pa.revoked_by = fm.profile_id,
           'can_confirm', public.player_restore_guardian_ok(p_athlete, fm.profile_id))
           order by fm.is_primary desc, pf.full_name), '[]'::jsonb)
    into v_guardians
    from public.family_members fm join public.profiles pf on pf.id = fm.profile_id
   where fm.family_id = a.family_id and fm.profile_id is distinct from a.player_profile_id;
  select jsonb_build_object('kind', x.kind, 'channel', x.channel, 'confirmed_on', x.confirmed_on, 'created_at', x.created_at,
                            'guardian_name', (select full_name from public.profiles where id = x.guardian_profile_id),
                            'recorded_by_name', (select full_name from public.profiles where id = x.recorded_by),
                            'consent_version', x.consent_version, 'notice_sent_at', x.notice_sent_at)
    into v_last
    from public.player_account_assisted_consents x where x.athlete_id = p_athlete order by x.created_at desc limit 1;
  return jsonb_build_object(
    'feature_on', public.player_portal_on(v_org),
    'athlete_id', a.id, 'first_name', a.first_name, 'age', v_age,
    'approval_age', public.player_guardian_approval_age(v_org),
    'guardian_only', v_vpc,
    'status', case when not v_has then 'none'
                   when public.player_revoke_protective(pa.status, pa.revoke_reason) then 'revoked'
                   when pa.profile_id is null then 'none' else pa.status end,
    'has_login', v_has and pa.profile_id is not null and pa.profile_id = a.player_profile_id,
    'unconfirmed', v_has and public.player_account_unconfirmed(pa),
    'confirm_by', case when v_has then pa.legacy_confirm_by end,
    'method', case when v_has then pa.method end,
    'approval_required', coalesce(case when v_has then pa.approval_required end, false),
    'approved_at', case when v_has then pa.approved_at end,
    'approved_by_name', case when v_has then (select full_name from public.profiles where id = pa.approved_by) end,
    'expires_at', case when v_has then pa.expires_at end,
    'revoked_at', case when v_has then pa.revoked_at end,
    'revoked_by', v_revoker,
    'revoked_by_name', case when v_revoker in ('guardian', 'staff') then (select full_name from public.profiles where id = pa.revoked_by) end,
    'restore_needs_form', v_has and public.player_revoke_protective(pa.status, pa.revoke_reason),
    'guardians', v_guardians,
    'last_assisted', v_last);
end $$;

-- Follow-up list for the office: accounts waiting for a guardian, turned off,
-- or in their confirmation window. Names + family + dates only.
create or replace function public.player_accounts_admin_list(p_status text default 'pending', p_search text default null, p_limit integer default 200)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare v_org uuid := public.current_org_id(); v_q text := nullif(btrim(coalesce(p_search, '')), ''); v jsonb;
begin
  if auth.uid() is null or v_org is null or not public.is_admin() then raise exception 'NOT_AUTHORIZED' using errcode = '42501'; end if;
  if coalesce(p_status, 'pending') not in ('pending', 'unconfirmed', 'revoked', 'active', 'all') or length(coalesce(v_q, '')) > 80 then
    raise exception 'INVALID_INPUT' using errcode = 'P0001';
  end if;
  select coalesce(jsonb_agg(r order by r->>'sort_key', r->>'last_name'), '[]'::jsonb) into v
    from (
      select jsonb_build_object(
               'athlete_id', a.id, 'first_name', a.first_name, 'last_name', a.last_name,
               'family_id', a.family_id, 'family_name', fa.name,
               'age', public.player_age_on(a.dob, public.ta_today(v_org)),
               'status', pa.status, 'unconfirmed', public.player_account_unconfirmed(pa),
               'method', pa.method, 'created_at', pa.created_at, 'expires_at', pa.expires_at,
               'confirm_by', pa.legacy_confirm_by, 'revoked_at', pa.revoked_at,
               'guardians_with_login', (select count(*) from public.family_members fm where fm.family_id = a.family_id
                                          and fm.profile_id is distinct from a.player_profile_id),
               'sort_key', coalesce(to_char(coalesce(pa.expires_at, pa.legacy_confirm_by) at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS'), '9999')) as r
        from public.player_accounts pa
        join public.athletes a on a.id = pa.athlete_id and a.org_id = v_org and a.archived_at is null
        left join public.families fa on fa.id = a.family_id
       where pa.org_id = v_org and pa.profile_id is not null
         and case coalesce(p_status, 'pending')
               when 'pending' then pa.status = 'pending'
               when 'unconfirmed' then public.player_account_unconfirmed(pa)
               when 'revoked' then pa.status = 'revoked'
               when 'active' then pa.status = 'active'
               else true end
         and (v_q is null or (a.first_name || ' ' || a.last_name || ' ' || coalesce(fa.name, '')) ilike '%' || replace(replace(v_q, '%', ''), '_', '') || '%')
       order by coalesce(pa.expires_at, pa.legacy_confirm_by) nulls last, a.last_name, a.first_name
       limit greatest(1, least(coalesce(p_limit, 200), 500))
    ) s;
  return v;
end $$;

-- ---------------------------------------------------------------------------
-- 8) Outbox of the safeguard notice (service role): claim unsent rows.
-- ---------------------------------------------------------------------------
create or replace function public.player_assisted_notices_due(p_limit integer default 100)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v jsonb;
begin
  if not public.is_service_caller() then raise exception 'NOT_AUTHORIZED' using errcode = '42501'; end if;
  with picked as (
    select x.id from public.player_account_assisted_consents x
     where x.notice_sent_at is null
     order by x.created_at limit greatest(1, least(coalesce(p_limit, 100), 500))
     for update skip locked),
  upd as (update public.player_account_assisted_consents x set notice_sent_at = now() from picked where x.id = picked.id returning x.*)
  select coalesce(jsonb_agg(jsonb_build_object(
           'id', u.id, 'org_id', u.org_id, 'athlete_id', u.athlete_id, 'kind', u.kind, 'channel', u.channel,
           'guardian_name', (select coalesce(nullif(btrim(pf.full_name), ''), split_part(pf.email::text, '@', 1))
                               from public.profiles pf where pf.id = u.guardian_profile_id))), '[]'::jsonb)
    into v from upd u;
  return v;
end $$;

-- ---------------------------------------------------------------------------
-- 9) Grants
-- ---------------------------------------------------------------------------
do $$
declare f text;
begin
  -- Internal helpers: definer callers only.
  foreach f in array array[
    'public.player_assisted_consent_guard()', 'public.player_revoke_protective(text, text)',
    'public.player_restore_guardian_ok(uuid, uuid)', 'public.player_admin_can_manage(uuid)'] loop
    execute format('revoke all on function %s from public, anon, authenticated', f);
    if exists (select 1 from pg_roles where rolname = 'service_role') then
      execute format('grant execute on function %s to service_role', f);
    end if;
  end loop;
  -- Service-role entry points (they re-check is_service_caller()).
  foreach f in array array['public.player_assisted_notices_due(integer)', 'public.player_pair_redeem(text, uuid, text)'] loop
    execute format('revoke all on function %s from public, anon, authenticated', f);
    if exists (select 1 from pg_roles where rolname = 'service_role') then
      execute format('grant execute on function %s to service_role', f);
    end if;
  end loop;
  -- Signed-in entry points (caller checked inside: admin of the club / guardian).
  foreach f in array array[
    'public.player_pair_create_admin(uuid, text)', 'public.player_invite_create_admin(uuid, text, text)',
    'public.player_account_assisted_approve(uuid, uuid, text, date, text, boolean)',
    'public.player_account_admin_view(uuid)', 'public.player_accounts_admin_list(text, text, integer)',
    'public.player_account_approve(uuid)'] loop
    execute format('revoke all on function %s from public, anon', f);
    if exists (select 1 from pg_roles where rolname = 'authenticated') then
      execute format('grant execute on function %s to authenticated', f);
    end if;
    if exists (select 1 from pg_roles where rolname = 'service_role') then
      execute format('grant execute on function %s to service_role', f);
    end if;
  end loop;
end $$;
