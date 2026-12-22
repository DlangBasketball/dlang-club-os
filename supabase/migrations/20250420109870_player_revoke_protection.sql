-- ============================================================================
-- 20250420109870_player_revoke_protection.sql — Player portal: a guardian's
-- pause (revoke) cannot be overridden by staff (security review round 2, B1),
-- the safeguard notice cannot be lost (S1), assisted approval names only an
-- established guardian (N1).
-- Spec: docs/specs/2026-12-player-portal.md. Note:
-- docs/audit/2026-12-20/fixes/WAVE2-player-admin.md (section "Revoke
-- protection", 109870).
--
-- Rule: "most protective wins". Once a guardian has paused a minor's player
-- account, no staff action re-activates it. Only the guardian who paused it
-- can lift it: from their own signed-in parent app (while still a guardian),
-- or through the admin-assisted restore form naming THAT guardian. This holds
-- when that person is later removed from the family and when the family
-- contact e-mail changes.
--
-- B1  * The revoker is stored at revoke time and is immutable while the
--       account stays revoked: revoked_by (profile, already present),
--       revoked_by_guardian (new), revoke_contact_hash (new: sha256 of the
--       family contact e-mail that received the link, for a family-contact
--       link revoke where no login is known).
--     * player_restore_guardian_ok reads ONLY these stored values (never the
--       current family membership or contact e-mail).
--     * A re-link of the same athlete (by anyone, an admin included) CARRIES
--       THE PROTECTIVE REVOKE FORWARD: the new login is attached, the account
--       stays revoked with the same revoker fields. (Chosen over refusing with
--       RESTORE_REQUIRED: a refusal would leave a staff-revoked, unlinked
--       account with no way back, since the assisted restore needs a login.)
--       Exception, as before: a link approved by the guardian who revoked
--       (their own pairing code / invite) lifts it.
--     * Guard trigger on player_accounts: a protective revoke can only end
--       through the sanctioned paths (guardian's own approve, their pairing
--       code, the assisted restore that passed the stored-revoker check),
--       which set a transaction-local flag for that athlete. Anything else
--       (including the service role) gets RESTORE_REQUIRED.
--     * Backfill of existing revoked rows from current data (best effort).
--     * Staff cannot pre-empt a guardian: a guardian's pause on an account
--       that is already off (staff revoke, unlink, expiry) becomes the
--       guardian's revoke (player_revoke_upgrade, called by
--       player_account_revoke and player_account_revoke_token).
--     * Removing the revoking guardian from the family keeps their revoke;
--       they can no longer be named (not a guardian), so the account stays
--       paused until they are a guardian again or the club resolves it
--       outside the app (platform-level decision, e.g. a court order).
-- S1  Outbox lease: notice_claimed_at (claim), notice_sent_at set only by
--     player_assisted_notice_settle after every guardian got the notice with
--     a pause link; otherwise the row is retried when the lease lapses
--     (back-off: at least 15 minutes, then as long as the row has been
--     waiting; given up after 14 days, the admin panel keeps showing it as
--     queued). A notice for an account that is no longer active is settled
--     without sending (there is nothing to pause).
-- N1  An assisted approval names a guardian only after 24 h in the family
--     (GUARDIAN_TOO_NEW); family_members.created_at cannot be changed through
--     the API.
--     guardian_player_accounts.can_reapprove no longer says "yes" to an admin
--     who is also a guardian (the database refuses them anyway).
--
-- Redefines (copies of the latest bodies + the changes above):
--   player_accounts_sync (109840), player_account_approve_core (109840),
--   player_pair_redeem (109860), player_restore_guardian_ok (109860),
--   player_account_assisted_approve (109860), player_account_admin_view (109860),
--   player_assisted_notices_due (109860), player_assisted_consent_guard (109860),
--   guardian_player_accounts (109840).
-- Additive and idempotent.
-- Rollback: docs/audit/2026-12-20/fixes/rollback/20250420109870_player_revoke_protection_rollback.sql
-- ============================================================================

-- ---------------------------------------------------------------------------
-- 1) Columns
-- ---------------------------------------------------------------------------
alter table public.player_accounts add column if not exists revoked_by_guardian boolean;
alter table public.player_accounts add column if not exists revoke_contact_hash text;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'player_accounts_contact_hash_chk') then
    alter table public.player_accounts add constraint player_accounts_contact_hash_chk
      check (revoke_contact_hash is null or revoke_contact_hash ~ '^[0-9a-f]{64}$');
  end if;
end $$;

alter table public.player_account_assisted_consents add column if not exists notice_claimed_at timestamptz;

-- Normalised e-mail hash (lower-case, trimmed; sha256 hex). Null for no address.
create or replace function public.player_email_hash(p_email text)
returns text language sql immutable set search_path = public as $$
  select case when nullif(btrim(coalesce(p_email, '')), '') is null then null
              else encode(sha256(convert_to(lower(btrim(p_email)), 'UTF8')), 'hex') end;
$$;

-- ---------------------------------------------------------------------------
-- 2) Backfill (best effort, from current data; before the guard exists).
--    * unlink / expiry / re-pair revokes: not protective -> false;
--    * family-contact link revokes (email_link, nobody known): guardian; the
--      hash of the family contact e-mail as it is NOW (the address at revoke
--      time is not stored anywhere);
--    * a known revoker: guardian unless they are staff of the club and not a
--      guardian of the athlete today (a guardian removed since keeps their
--      revoke: most protective);
--    * no revoker known otherwise (profile deleted): guardian, no restorer
--      -> stays paused until the club resolves it outside the app.
-- ---------------------------------------------------------------------------
update public.player_accounts pa
   set revoked_by_guardian = case
         when not public.player_revoke_protective(pa.status, pa.revoke_reason) then false
         when pa.revoked_by is null then true
         when public.player_is_guardian(pa.athlete_id, pa.revoked_by) then true
         when exists (select 1 from public.staff_roles sr where sr.profile_id = pa.revoked_by and sr.org_id = pa.org_id
                        and sr.role::text in ('admin', 'finance', 'coach')) then false
         else true end,
       revoke_contact_hash = case
         when public.player_revoke_protective(pa.status, pa.revoke_reason) and pa.revoked_by is null and pa.revoke_reason = 'email_link'
           then (select public.player_email_hash(f.contact_email::text) from public.athletes a join public.families f on f.id = a.family_id
                  where a.id = pa.athlete_id)
         end
 where pa.status = 'revoked' and pa.revoked_by_guardian is null;

-- ---------------------------------------------------------------------------
-- 3) Guard on player_accounts: revoker fields derived at revoke time,
--    immutable while revoked; a protective revoke ends only through a
--    sanctioned path (transaction-local flag app.player_restore_ok = athlete).
-- ---------------------------------------------------------------------------
create or replace function public.player_accounts_revoke_guard()
returns trigger language plpgsql security definer set search_path = public as $$
declare v_was_revoked boolean := tg_op = 'UPDATE' and old.status = 'revoked';
begin
  if new.status = 'revoked' and not v_was_revoked then
    -- A new revoke: record who did it (never trusted from the caller).
    if not public.player_revoke_protective(new.status, new.revoke_reason) then
      new.revoked_by_guardian := false;
      new.revoke_contact_hash := null;
    else
      new.revoked_by_guardian := coalesce(new.revoke_reason = 'email_link', false) or new.revoked_by is null
                                 or coalesce(public.player_is_guardian(new.athlete_id, new.revoked_by), false);
      new.revoke_contact_hash := case when new.revoked_by is null and coalesce(new.revoke_reason = 'email_link', false) then
        (select public.player_email_hash(f.contact_email::text) from public.athletes a join public.families f on f.id = a.family_id
          where a.id = new.athlete_id) end;
    end if;
    return new;
  end if;
  if not v_was_revoked then
    new.revoked_by_guardian := null;
    new.revoke_contact_hash := null;
    return new;
  end if;
  -- Was revoked.
  if public.player_revoke_protective(old.status, old.revoke_reason) then
    if new.status <> 'revoked' then
      if coalesce(current_setting('app.player_restore_ok', true), '') <> old.athlete_id::text then
        raise exception 'RESTORE_REQUIRED' using errcode = 'P0001';
      end if;
      new.revoked_by_guardian := null;
      new.revoke_contact_hash := null;
      return new;
    end if;
    -- A guardian pausing an account staff had already turned off: the revoke
    -- becomes theirs (player_revoke_upgrade; staff -> guardian only).
    if coalesce(current_setting('app.player_revoke_upgrade', true), '') = old.athlete_id::text
       and old.revoked_by_guardian is false and new.revoked_by_guardian is true then
      return new;
    end if;
    -- Still revoked: the revoker is immutable (revoked_by may only go to null,
    -- by the on-delete-set-null of a deleted profile).
    if new.revoke_reason is distinct from old.revoke_reason
       or new.revoked_at is distinct from old.revoked_at
       or new.revoked_by_guardian is distinct from old.revoked_by_guardian
       or new.revoke_contact_hash is distinct from old.revoke_contact_hash
       or (new.revoked_by is distinct from old.revoked_by and new.revoked_by is not null) then
      raise exception 'IMMUTABLE' using errcode = '42501';
    end if;
    return new;
  end if;
  -- Was revoked by an unlink / expiry / re-pair: not protective.
  if new.status <> 'revoked' then
    new.revoked_by_guardian := null;
    new.revoke_contact_hash := null;
  end if;
  return new;
end $$;
drop trigger if exists trg_player_accounts_revoke_guard on public.player_accounts;
create trigger trg_player_accounts_revoke_guard before insert or update on public.player_accounts
  for each row execute function public.player_accounts_revoke_guard();

-- ---------------------------------------------------------------------------
-- 3b) A guardian's pause on an account that is already off (staff revoke,
--     unlink, expiry) is not a no-op: it becomes the guardian's revoke, so
--     staff cannot pre-empt a guardian and then restore with another one.
--     Returns null when there is nothing to upgrade (the caller then runs
--     player_account_revoke_core as before).
-- ---------------------------------------------------------------------------
create or replace function public.player_revoke_upgrade(p_athlete uuid, p_org uuid, p_by uuid, p_reason text, p_via text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare pa public.player_accounts%rowtype; v_reason text;
begin
  select * into pa from public.player_accounts where athlete_id = p_athlete and org_id = p_org for update;
  if not found or pa.status <> 'revoked' or pa.revoked_by_guardian is true then return null; end if;
  if not (p_via = 'email_link' or public.player_is_guardian(p_athlete, p_by)) then return null; end if;
  v_reason := nullif(left(btrim(coalesce(p_reason, '')), 300), '');
  if p_via = 'email_link' then
    v_reason := 'email_link';
  elsif lower(coalesce(v_reason, '')) in ('unlinked', 'expired', 'repaired', 'email_link') then
    v_reason := 'note: ' || v_reason;
  end if;
  perform set_config('app.player_revoke_upgrade', p_athlete::text, true);
  update public.player_accounts
     set revoked_by = p_by, revoked_by_guardian = true, revoke_reason = v_reason, revoked_at = now(), expires_at = null,
         revoke_contact_hash = case when p_by is null and p_via = 'email_link' then
           (select public.player_email_hash(f.contact_email::text) from public.athletes a join public.families f on f.id = a.family_id
             where a.id = p_athlete) end
   where id = pa.id;
  perform set_config('app.player_revoke_upgrade', '', true);
  update public.player_account_tokens set used_at = coalesce(used_at, now())
   where athlete_id = p_athlete and kind = 'approve' and used_at is null;
  update public.player_pairing_codes set expires_at = least(expires_at, now())
   where athlete_id = p_athlete and used_at is null and expires_at > now();
  update public.invitations set status = 'revoked'
   where org_id = p_org and athlete_id = p_athlete and role::text = 'player' and status::text = 'pending';
  insert into public.audit_logs (org_id, actor_id, action, target_table, target_id, new_data)
  values (p_org, p_by, 'player.account.revoke', 'player_accounts', p_athlete,
          jsonb_build_object('via', p_via, 'upgraded_from', case when pa.revoked_by_guardian is false
                                                               and public.player_revoke_protective(pa.status, pa.revoke_reason)
                                                              then 'staff' else 'system' end,
                             'recipient', case when p_via <> 'email_link' then 'signed_in'
                                               when p_by is null then 'family_contact' else 'guardian' end,
                             'recipient_profile_id', p_by));
  return jsonb_build_object('status', 'revoked', 'replayed', false, 'upgraded', true, 'profile_id', pa.profile_id);
exception when others then
  perform set_config('app.player_revoke_upgrade', '', true);
  raise;
end $$;

-- Signed-in revoke: as 20250420109800 plus the upgrade above.
create or replace function public.player_account_revoke(p_athlete uuid, p_reason text default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_org uuid := public.current_org_id(); v jsonb;
begin
  if auth.uid() is null or v_org is null then raise exception 'NOT_AUTHENTICATED' using errcode = '42501'; end if;
  if not exists (select 1 from public.player_accounts where athlete_id = p_athlete and org_id = v_org) then
    raise exception 'NOT_FOUND' using errcode = 'P0002';
  end if;
  if not (public.is_guardian_of_athlete(p_athlete) or public.is_admin()) then raise exception 'NOT_GUARDIAN' using errcode = '42501'; end if;
  v := public.player_revoke_upgrade(p_athlete, v_org, auth.uid(), p_reason, 'app');
  if v is not null then return v; end if;
  return public.player_account_revoke_core(p_athlete, v_org, auth.uid(), p_reason);
end $$;

-- E-mail link revoke (signed out): as 20250420109800 plus the upgrade above.
create or replace function public.player_account_revoke_token(p_token_hash text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare t public.player_account_tokens%rowtype; v jsonb;
begin
  t := public.player_token_row(p_token_hash, 'revoke');
  update public.player_account_tokens set used_at = now() where id = t.id;
  v := public.player_revoke_upgrade(t.athlete_id, t.org_id, t.recipient_profile_id, 'email_link', 'email_link');
  if v is null then
    perform set_config('app.player_revoke_via', 'email_link', true);
    v := public.player_account_revoke_core(t.athlete_id, t.org_id, t.recipient_profile_id, 'email_link');
    perform set_config('app.player_revoke_via', '', true);
  end if;
  return v || jsonb_build_object('org_id', t.org_id, 'athlete_id', t.athlete_id, 'revoked_by', t.recipient_profile_id);
end $$;

-- ---------------------------------------------------------------------------
-- 4) "May p_guardian be named for an assisted restore?" — stored values only.
--   * not a protective revoke                 -> any guardian;
--   * revoked by a guardian (known login)     -> only that login;
--   * revoked from the family-contact link    -> only a login whose e-mail is
--                                                the address that got the link;
--   * revoked by staff                        -> any guardian.
--   The caller checks that p_guardian is a guardian of the athlete today (so
--   a revoker removed from the family cannot be named: the account stays
--   paused until the club resolves it outside the app).
-- ---------------------------------------------------------------------------
create or replace function public.player_restore_guardian_ok(p_athlete uuid, p_guardian uuid)
returns boolean language plpgsql stable security definer set search_path = public as $$
declare pa public.player_accounts%rowtype;
begin
  select * into pa from public.player_accounts where athlete_id = p_athlete;
  if not found or not public.player_revoke_protective(pa.status, pa.revoke_reason) then return true; end if;
  if pa.revoked_by_guardian is distinct from false then
    if pa.revoked_by is not null then return p_guardian is not null and pa.revoked_by = p_guardian; end if;
    return pa.revoke_contact_hash is not null and exists (
      select 1 from public.profiles pf where pf.id = p_guardian and public.player_email_hash(pf.email::text) = pa.revoke_contact_hash);
  end if;
  return true;
end $$;

-- ---------------------------------------------------------------------------
-- 5) Link trigger: as 20250420109840, except a re-link over a protective
--    revoke never clears it. The guardian who revoked lifts it when the link
--    is theirs (their pairing code / invite); a non-admin link blocked by
--    someone else's revoke is refused (REVOKED_BY_OTHER, as before);
--    everything else, admins included, carries the revoke forward.
-- ---------------------------------------------------------------------------
create or replace function public.player_accounts_sync()
returns trigger language plpgsql security definer set search_path = public as $$
declare
  v_method   text := nullif(current_setting('app.player_link_method', true), '');
  v_approver uuid := nullif(current_setting('app.player_link_approved_by', true), '')::uuid;
  v_reason   text := nullif(current_setting('app.player_unlink_reason', true), '');
  v_on       boolean;
  v_age      integer;
  v_need     boolean;
  v_status   text;
  v_cv       integer := nullif(current_setting('app.player_link_consent_version', true), '')::integer;
  pa         public.player_accounts%rowtype;
  v_admin    boolean;
  v_lift     boolean := false;
begin
  if new.player_profile_id is null then
    if tg_op = 'UPDATE' and old.player_profile_id is not null then
      update public.player_accounts
         set revoked_by    = case when status = 'revoked' then revoked_by else auth.uid() end,
             revoke_reason = case when status = 'revoked' then revoke_reason else coalesce(v_reason, 'unlinked') end,
             revoked_at = coalesce(revoked_at, now()), status = 'revoked', profile_id = null, expires_at = null
       where athlete_id = new.id;
    end if;
    return null;
  end if;
  if tg_op = 'UPDATE' and old.player_profile_id is not distinct from new.player_profile_id then return null; end if;

  v_age := public.player_age_on(new.dob, public.ta_today(new.org_id));
  -- A minor's player login: never a guardian of the athlete, never staff of the club.
  if coalesce(v_age < 18, true)
     and (public.player_is_guardian(new.id, new.player_profile_id)
          or exists (select 1 from public.staff_roles sr where sr.profile_id = new.player_profile_id and sr.org_id = new.org_id
                      and sr.role::text in ('admin', 'finance', 'coach'))) then
    raise exception 'PLAYER_IS_GUARDIAN' using errcode = 'P0001';
  end if;

  v_on := public.player_portal_on(new.org_id);
  v_need := v_on and (v_age is null or v_age < public.player_guardian_approval_age(new.org_id));
  if v_need and v_approver is null then
    select i.invited_by into v_approver
      from public.invitations i
      join public.profiles pf on pf.id = new.player_profile_id
     where i.org_id = new.org_id and i.athlete_id = new.id and i.role::text = 'player'
       and lower(i.email::text) = lower(pf.email::text) and i.created_at > now() - interval '30 days'
       and i.status::text in ('pending', 'accepted') and public.player_is_guardian(new.id, i.invited_by)
     order by i.created_at desc limit 1;
    if v_approver is not null then
      v_method := coalesce(v_method, 'email');
      v_cv := coalesce(v_cv, (select f.version from public.consent_forms f where f.org_id = new.org_id and f.key = 'player_account'
                               order by f.version desc limit 1));
    end if;
  end if;

  -- "Most protective wins" across a re-link.
  select * into pa from public.player_accounts where athlete_id = new.id for update;
  if found and public.player_revoke_protective(pa.status, pa.revoke_reason) then
    v_admin := auth.uid() is not null and public.is_admin() and new.org_id = public.current_org_id();
    v_lift := v_approver is not null and pa.revoked_by is not null and v_approver = pa.revoked_by
              and pa.revoked_by_guardian is true and public.player_is_guardian(new.id, v_approver);
    if not v_lift and not v_admin
       and public.player_revoke_blocks(pa.status, pa.revoke_reason, pa.revoked_by, coalesce(v_approver, auth.uid())) then
      raise exception 'REVOKED_BY_OTHER' using errcode = 'P0001';
    end if;
    if not v_lift then
      -- Carry the revoke forward: the new login is attached, still revoked.
      update public.player_accounts
         set org_id = new.org_id, profile_id = new.player_profile_id, method = coalesce(v_method, 'email'),
             approval_required = v_need, expires_at = null
       where athlete_id = new.id;
      insert into public.audit_logs (org_id, actor_id, action, target_table, target_id, new_data)
      values (new.org_id, auth.uid(), 'player.account.relink_kept_revoke', 'player_accounts', new.id,
              jsonb_build_object('profile_id', new.player_profile_id, 'revoked_by_guardian', pa.revoked_by_guardian));
      return null;
    end if;
    perform set_config('app.player_restore_ok', new.id::text, true);
  end if;

  v_status := case when not v_on or not v_need or v_approver is not null then 'active' else 'pending' end;
  insert into public.player_accounts as x
    (org_id, athlete_id, profile_id, method, status, approval_required, approved_by, approved_at, consent_version,
     expires_at, revoked_by, revoked_at, revoke_reason, guardians_notified_at, legacy_confirm_by)
  values (new.org_id, new.id, new.player_profile_id, coalesce(v_method, 'email'), v_status, v_need,
          v_approver, case when v_approver is not null then now() end, case when v_approver is not null then v_cv end,
          case when v_status = 'pending' then now() + interval '14 days' end, null, null, null, null, null)
  on conflict (athlete_id) do update
     set org_id = excluded.org_id, profile_id = excluded.profile_id, method = excluded.method, status = excluded.status,
         approval_required = excluded.approval_required, approved_by = excluded.approved_by,
         approved_at = excluded.approved_at, consent_version = excluded.consent_version, expires_at = excluded.expires_at,
         revoked_by = null, revoked_at = null, revoke_reason = null, guardians_notified_at = null,
         legacy_confirm_by = null;
  if v_lift then perform set_config('app.player_restore_ok', '', true); end if;
  return null;
exception when others then
  perform set_config('app.player_restore_ok', '', true);
  raise;
end $$;

-- ---------------------------------------------------------------------------
-- 6) Guardian approve: as 20250420109840; the guardian path is a sanctioned
--    restore (player_revoke_blocks already allows only the revoker). The
--    admin path (no caller since 109860) is not: the guard refuses it over a
--    protective revoke.
-- ---------------------------------------------------------------------------
create or replace function public.player_account_approve_core(p_athlete uuid, p_me uuid, p_admin boolean)
returns jsonb language plpgsql security definer set search_path = public as $$
declare pa public.player_accounts%rowtype; a public.athletes%rowtype; v_cv integer;
begin
  select * into pa from public.player_accounts where athlete_id = p_athlete for update;
  if not found or pa.profile_id is null then raise exception 'NOT_FOUND' using errcode = 'P0002'; end if;
  select * into a from public.athletes where id = p_athlete;
  if not p_admin and public.player_revoke_blocks(pa.status, pa.revoke_reason, pa.revoked_by, p_me) then
    raise exception 'REVOKED_BY_OTHER' using errcode = 'P0001';
  end if;
  if pa.status = 'active' and pa.approved_at is not null then
    return jsonb_build_object('status', 'active', 'replayed', true, 'athlete_id', p_athlete);
  end if;
  if p_admin then
    if public.org_requires_vpc(pa.org_id) and coalesce(public.player_age_on(a.dob, public.ta_today(pa.org_id)) < 13, true) then
      raise exception 'GUARDIAN_REQUIRED' using errcode = 'P0001';
    end if;
    update public.player_accounts
       set status = 'active', approved_by = p_me, approved_at = now(), consent_version = null,
           revoked_by = null, revoked_at = null, revoke_reason = null, expires_at = null, legacy_confirm_by = null
     where athlete_id = p_athlete;
    insert into public.audit_logs (org_id, actor_id, action, target_table, target_id, new_data)
    values (pa.org_id, p_me, 'player.account.approve', 'player_accounts', p_athlete,
            jsonb_build_object('by', 'admin', 'previous_status', pa.status, 'previous_revoke_reason', pa.revoke_reason));
    return jsonb_build_object('status', 'active', 'replayed', false, 'athlete_id', p_athlete, 'consent_version', null);
  end if;
  if not public.player_is_guardian(p_athlete, p_me) then
    insert into public.family_members (family_id, profile_id, relation, is_primary)
    values (a.family_id, p_me, 'guardian', false) on conflict (family_id, profile_id) do nothing;
  end if;
  v_cv := public.player_record_consent(pa.org_id, p_athlete, p_me);
  perform set_config('app.player_restore_ok', p_athlete::text, true);
  update public.player_accounts
     set status = 'active', approved_by = p_me, approved_at = now(), consent_version = v_cv,
         revoked_by = null, revoked_at = null, revoke_reason = null, expires_at = null, legacy_confirm_by = null
   where athlete_id = p_athlete;
  perform set_config('app.player_restore_ok', '', true);
  insert into public.audit_logs (org_id, actor_id, action, target_table, target_id, new_data)
  values (pa.org_id, p_me, 'player.account.approve', 'player_accounts', p_athlete,
          jsonb_build_object('consent_version', v_cv, 'previous_status', pa.status));
  return jsonb_build_object('status', 'active', 'replayed', false, 'athlete_id', p_athlete, 'consent_version', v_cv);
exception when others then
  perform set_config('app.player_restore_ok', '', true);
  raise;
end $$;

-- ---------------------------------------------------------------------------
-- 7) Pairing redeem: as 20250420109860; the same-login branch restores only
--    for a guardian's code (sanctioned flag), never for an admin's.
-- ---------------------------------------------------------------------------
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
    -- Only the guardian's own code restores their revoke (the check above).
    if public.player_is_guardian(a.id, c.created_by) then
      perform set_config('app.player_restore_ok', a.id::text, true);
    end if;
    update public.player_accounts
       set status = 'active', method = 'device', approved_by = c.created_by, approved_at = now(),
           consent_version = c.consent_version, revoked_by = null, revoked_at = null, revoke_reason = null, expires_at = null,
           legacy_confirm_by = null
     where athlete_id = a.id;
    perform set_config('app.player_restore_ok', '', true);
  else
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
exception when others then
  perform set_config('app.player_restore_ok', '', true);
  raise;
end $$;

-- ---------------------------------------------------------------------------
-- 8) Assisted approval / restore: as 20250420109860 plus
--    * N1: the named guardian has been in the family for 24 hours;
--    * the restore check reads the stored revoker (section 4) and is the
--      sanctioned restore for the guard.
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
  -- N1: a guardian added in the last 24 hours cannot be named.
  if not exists (select 1 from public.family_members fm
                  where fm.family_id = a.family_id and fm.profile_id = p_guardian
                    and fm.created_at <= now() - interval '24 hours') then
    raise exception 'GUARDIAN_TOO_NEW' using errcode = 'P0001';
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
  perform set_config('app.player_restore_ok', p_athlete::text, true);
  update public.player_accounts
     set status = 'active', approved_by = p_guardian, approved_at = now(), consent_version = f.version,
         revoked_by = null, revoked_at = null, revoke_reason = null, expires_at = null, legacy_confirm_by = null,
         guardians_notified_at = coalesce(guardians_notified_at, now())
   where athlete_id = p_athlete;
  perform set_config('app.player_restore_ok', '', true);
  update public.player_account_tokens set used_at = coalesce(used_at, now())
   where athlete_id = p_athlete and kind = 'approve' and used_at is null;
  insert into public.audit_logs (org_id, actor_id, action, target_table, target_id, new_data)
  values (v_org, v_me, 'player.account.assisted_approve', 'player_accounts', p_athlete,
          jsonb_build_object('method', 'admin_assisted', 'kind', v_kind, 'guardian_profile_id', p_guardian, 'recorded_by', v_me,
                             'channel', p_channel, 'confirmed_on', p_confirmed_on, 'consent_version', f.version,
                             'assisted_consent_id', v_id, 'has_note', v_note is not null,
                             'previous_status', pa.status, 'previous_revoke_reason',
                             case when pa.revoke_reason in ('unlinked', 'expired', 'repaired', 'email_link') then pa.revoke_reason
                                  when pa.revoke_reason is not null then 'note' end,
                             'previous_revoked_by_guardian', pa.revoked_by_guardian));
  return jsonb_build_object('status', 'active', 'replayed', false, 'athlete_id', p_athlete, 'kind', v_kind,
                            'consent_version', f.version, 'assisted_consent_id', v_id);
exception when others then
  perform set_config('app.player_restore_ok', '', true);
  raise;
end $$;

-- ---------------------------------------------------------------------------
-- 9) Admin panel view: as 20250420109860; the revoker comes from the stored
--    values; 'revoker_in_family' (false: the revoking guardian left the
--    family -> nobody can be named); guardians added < 24 h ago cannot be
--    named ('too_new').
-- ---------------------------------------------------------------------------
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
                    when pa.revoked_by_guardian is false then 'staff'
                    when pa.revoked_by is null and pa.revoke_contact_hash is not null then 'family_contact'
                    else 'guardian' end;
  select coalesce(jsonb_agg(jsonb_build_object(
           'profile_id', fm.profile_id,
           'name', coalesce(nullif(btrim(pf.full_name), ''), split_part(pf.email::text, '@', 1)),
           'relation', fm.relation,
           'is_revoker', v_has and pa.status = 'revoked' and pa.revoked_by = fm.profile_id,
           'too_new', fm.created_at > now() - interval '24 hours',
           'can_confirm', public.player_restore_guardian_ok(p_athlete, fm.profile_id) and fm.created_at <= now() - interval '24 hours')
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
    'revoker_in_family', case when v_revoker = 'guardian' then pa.revoked_by is not null and public.player_is_guardian(p_athlete, pa.revoked_by)
                              when v_revoker = 'family_contact' then exists (
                                select 1 from public.family_members fm join public.profiles pf on pf.id = fm.profile_id
                                 where fm.family_id = a.family_id and public.player_email_hash(pf.email::text) = pa.revoke_contact_hash)
                              else true end,
    'restore_needs_form', v_has and public.player_revoke_protective(pa.status, pa.revoke_reason),
    'guardians', v_guardians,
    'last_assisted', v_last);
end $$;

-- ---------------------------------------------------------------------------
-- 10) Safeguard-notice outbox with a lease (S1)
-- ---------------------------------------------------------------------------
-- The record is immutable except: notice_claimed_at (while unsent) and one
-- notice_sent_at set; reference columns only go to null (on delete set null).
create or replace function public.player_assisted_consent_guard()
returns trigger language plpgsql set search_path = public as $$
begin
  if tg_op = 'DELETE' then
    if not exists (select 1 from public.athletes where id = old.athlete_id) then return old; end if;
    raise exception 'IMMUTABLE' using errcode = '42501';
  end if;
  if (to_jsonb(new) - 'notice_sent_at' - 'notice_claimed_at' - 'updated_at' - 'guardian_profile_id' - 'recorded_by'
                    - 'account_profile_id' - 'consent_form_id' - 'consent_acceptance_id')
     is distinct from
     (to_jsonb(old) - 'notice_sent_at' - 'notice_claimed_at' - 'updated_at' - 'guardian_profile_id' - 'recorded_by'
                    - 'account_profile_id' - 'consent_form_id' - 'consent_acceptance_id')
     or (old.notice_sent_at is not null and new.notice_sent_at is distinct from old.notice_sent_at)
     or (old.notice_sent_at is not null and new.notice_claimed_at is distinct from old.notice_claimed_at)
     or (new.guardian_profile_id is distinct from old.guardian_profile_id and new.guardian_profile_id is not null)
     or (new.recorded_by is distinct from old.recorded_by and new.recorded_by is not null)
     or (new.account_profile_id is distinct from old.account_profile_id and new.account_profile_id is not null)
     or (new.consent_form_id is distinct from old.consent_form_id and new.consent_form_id is not null)
     or (new.consent_acceptance_id is distinct from old.consent_acceptance_id and new.consent_acceptance_id is not null) then
    raise exception 'IMMUTABLE' using errcode = '42501';
  end if;
  return new;
end $$;

-- Claim due rows: unsent, created in the last 14 days, not claimed or whose
-- lease lapsed (at least 15 minutes; then as long as the row has waited, so
-- retries back off). Rows whose account is no longer the active login of the
-- record are settled without a notice (nothing to pause). Returns the lease
-- (claimed_at) the sender passes back to player_assisted_notice_settle.
create or replace function public.player_assisted_notices_due(p_limit integer default 100)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v jsonb; v_now timestamptz := clock_timestamp();
begin
  if not public.is_service_caller() then raise exception 'NOT_AUTHORIZED' using errcode = '42501'; end if;
  update public.player_account_assisted_consents x set notice_sent_at = v_now
   where x.notice_sent_at is null
     and not exists (select 1 from public.player_accounts pa where pa.athlete_id = x.athlete_id and pa.status = 'active'
                       and pa.profile_id is not distinct from x.account_profile_id);
  with picked as (
    select x.id from public.player_account_assisted_consents x
     where x.notice_sent_at is null and x.created_at > v_now - interval '14 days'
       and (x.notice_claimed_at is null
            or x.notice_claimed_at <= v_now - greatest(interval '15 minutes', x.notice_claimed_at - x.created_at))
     order by x.created_at limit greatest(1, least(coalesce(p_limit, 100), 500))
     for update skip locked),
  upd as (update public.player_account_assisted_consents x set notice_claimed_at = v_now from picked where x.id = picked.id returning x.*)
  select coalesce(jsonb_agg(jsonb_build_object(
           'id', u.id, 'org_id', u.org_id, 'athlete_id', u.athlete_id, 'kind', u.kind, 'channel', u.channel,
           'claimed_at', u.notice_claimed_at,
           'guardian_name', (select coalesce(nullif(btrim(pf.full_name), ''), split_part(pf.email::text, '@', 1))
                               from public.profiles pf where pf.id = u.guardian_profile_id))), '[]'::jsonb)
    into v from upd u;
  return v;
end $$;

-- Settle a claimed row: p_sent true -> notice_sent_at (only with the matching
-- lease, only once). p_sent false -> the claim is kept and lapses (retry with
-- back-off). Returns whether the row is now marked sent.
create or replace function public.player_assisted_notice_settle(p_id uuid, p_claimed_at timestamptz, p_sent boolean)
returns boolean language plpgsql security definer set search_path = public as $$
begin
  if not public.is_service_caller() then raise exception 'NOT_AUTHORIZED' using errcode = '42501'; end if;
  if p_sent is not true then return false; end if;
  update public.player_account_assisted_consents set notice_sent_at = clock_timestamp()
   where id = p_id and notice_sent_at is null and notice_claimed_at = p_claimed_at;
  return found;
end $$;

-- ---------------------------------------------------------------------------
-- 11) N1: family_members.created_at is not writable through the API.
-- ---------------------------------------------------------------------------
create or replace function public.family_members_created_at_guard()
returns trigger language plpgsql set search_path = public as $$
begin
  if new.created_at is distinct from old.created_at and current_user::text in ('authenticated', 'anon') then
    raise exception 'IMMUTABLE' using errcode = '42501';
  end if;
  return new;
end $$;
drop trigger if exists trg_family_members_created_at_guard on public.family_members;
create trigger trg_family_members_created_at_guard before update of created_at on public.family_members
  for each row execute function public.family_members_created_at_guard();

-- ---------------------------------------------------------------------------
-- 12) Guardian list: as 20250420109840 without the admin shortcut on
--     can_reapprove (the approve RPC refuses an admin anyway).
-- ---------------------------------------------------------------------------
create or replace function public.guardian_player_accounts()
returns jsonb language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(jsonb_build_object(
           'athlete_id', a.id, 'first_name', a.first_name,
           'age', public.player_age_on(a.dob, public.ta_today(a.org_id)),
           'status', coalesce(case when a.player_profile_id is null and coalesce(pa.status, '') <> 'revoked' then 'none' end, pa.status, 'none'),
           'method', pa.method, 'approval_required', coalesce(pa.approval_required, false),
           'approved_at', pa.approved_at, 'revoked_at', pa.revoked_at, 'expires_at', pa.expires_at,
           'can_reapprove', not public.player_revoke_blocks(pa.status, pa.revoke_reason, pa.revoked_by, auth.uid()))
           order by a.first_name), '[]'::jsonb)
    from public.athletes a
    join public.family_members fm on fm.family_id = a.family_id and fm.profile_id = auth.uid()
    left join public.player_accounts pa on pa.athlete_id = a.id
   where a.org_id = public.current_org_id() and a.archived_at is null and a.status not in ('archived', 'erased');
$$;

-- ---------------------------------------------------------------------------
-- 13) Grants
-- ---------------------------------------------------------------------------
do $$
declare f text;
begin
  foreach f in array array[
    'public.player_accounts_revoke_guard()', 'public.family_members_created_at_guard()',
    'public.player_email_hash(text)', 'public.player_restore_guardian_ok(uuid, uuid)',
    'public.player_revoke_upgrade(uuid, uuid, uuid, text, text)',
    'public.player_assisted_consent_guard()',
    'public.player_assisted_notices_due(integer)', 'public.player_assisted_notice_settle(uuid, timestamptz, boolean)',
    'public.player_pair_redeem(text, uuid, text)'] loop
    execute format('revoke all on function %s from public, anon, authenticated', f);
    if exists (select 1 from pg_roles where rolname = 'service_role') then
      execute format('grant execute on function %s to service_role', f);
    end if;
  end loop;
  foreach f in array array[
    'public.player_account_assisted_approve(uuid, uuid, text, date, text, boolean)',
    'public.player_account_admin_view(uuid)', 'public.guardian_player_accounts()'] loop
    execute format('revoke all on function %s from public, anon', f);
    if exists (select 1 from pg_roles where rolname = 'authenticated') then
      execute format('grant execute on function %s to authenticated', f);
    end if;
    if exists (select 1 from pg_roles where rolname = 'service_role') then
      execute format('grant execute on function %s to service_role', f);
    end if;
  end loop;
end $$;
