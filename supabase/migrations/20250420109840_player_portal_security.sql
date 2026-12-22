-- ============================================================================
-- 20250420109840_player_portal_security.sql — Player portal: security review fixes
-- Spec: docs/specs/2026-12-player-portal.md. Note: docs/audit/2026-12-20/fixes/WAVE2-player-sec.md.
--
-- B1  athletes.player_profile_id can only change through the sanctioned
--     definer RPCs (guard trigger + transaction-local flag); a re-link never
--     clears a protective revoke; a minor's player login is never a staff or
--     guardian login.
-- B2  every "player_profile_id = auth.uid()" self branch that grants data goes
--     through current_player_athlete_id() (active accounts only).
-- S1  a revoke through the family-contact e-mail link is "revoked by another"
--     for every guardian (an admin can restore).
-- S2  a revoked / pending player cannot book through the 'self' booker row.
-- S3  guardians read a player's DMs only while the player is a minor.
-- S4  a minor is never the payer: the e-mail / address follow the family;
--     membership_payers and booking_order_participants are guarded too.
-- S5  an admin approval writes no consent rows; in a VPC club (US under 13)
--     only a guardian can activate.
-- S6  the 30-day confirmation window covers every unconfirmed under-age
--     account (any method), and its e-mail approve link works.
-- N   revoke view hides used / expired links; re-pairing signs out the old
--     devices; a revoke drops the player's queued quiet-hour pushes.
--
-- Additive and idempotent (create or replace, drop trigger if exists).
-- Rollback: docs/audit/2026-12-20/fixes/rollback/20250420109840_player_portal_security_rollback.sql
-- ============================================================================

-- ---------------------------------------------------------------------------
-- 0) Helper: does a revoke stop p_me from re-enabling the account?
--    Protective = any revoke except an unlink / expiry / re-pair, unless p_me
--    is the one who revoked. A revoke without a known person (family-contact
--    e-mail link) protects against every guardian. Admins are checked by the
--    callers (they may restore).
-- ---------------------------------------------------------------------------
create or replace function public.player_revoke_blocks(p_status text, p_reason text, p_by uuid, p_me uuid)
returns boolean language sql immutable set search_path = public as $$
  select coalesce(p_status, '') = 'revoked'
     and coalesce(p_reason, '') not in ('unlinked', 'expired', 'repaired')
     and (p_by is null or p_me is null or p_by <> p_me);
$$;

-- ---------------------------------------------------------------------------
-- 1) B1: guard on athletes.player_profile_id
-- ---------------------------------------------------------------------------
-- SECURITY INVOKER on purpose: current_user is the role that runs the
-- statement (authenticated / anon for a direct API write; the function owner
-- inside a definer RPC; service_role for the admin client).
create or replace function public.athletes_player_link_guard()
returns trigger language plpgsql set search_path = public as $$
begin
  if tg_op = 'UPDATE' and new.player_profile_id is not distinct from old.player_profile_id then return new; end if;
  if tg_op = 'INSERT' and new.player_profile_id is null then return new; end if;
  -- Direct table writes through the API: never (link / unlink are RPCs). This
  -- comes first, so the flag below cannot be used from an API session.
  if current_user::text in ('authenticated', 'anon') then
    raise exception 'PLAYER_LINK_RPC_ONLY' using errcode = '42501';
  end if;
  -- Sanctioned definer RPCs (ta_link_player) set this flag for the statement.
  if coalesce(current_setting('app.player_link_ok', true), '') = 'on' then return new; end if;
  -- Service role, scheduled jobs, migrations (no end user).
  if auth.uid() is null then return new; end if;
  -- Inside a definer function on behalf of a user:
  --   unlinking is the safe direction (the revoke is kept, see the sync trigger);
  if new.player_profile_id is null then return new; end if;
  --   an admin of the athlete's club (athlete_merge, admin paths);
  if public.is_admin() and new.org_id = public.current_org_id() then return new; end if;
  --   an adult creating their own participant row (participant_self_ensure).
  if tg_op = 'INSERT' and new.player_profile_id = auth.uid() then return new; end if;
  raise exception 'PLAYER_LINK_RPC_ONLY' using errcode = '42501';
end $$;
drop trigger if exists trg_athletes_player_link_guard on public.athletes;
create trigger trg_athletes_player_link_guard before insert or update of player_profile_id on public.athletes
  for each row execute function public.athletes_player_link_guard();

-- ta_link_player (20250420104000): same body, sets the sanctioned flag. Every
-- link path goes through it: admin link, invitation, self-join, self-link
-- decision, pairing.
create or replace function public.ta_link_player(p_athlete uuid, p_profile uuid, p_org uuid)
returns boolean language plpgsql security definer set search_path = public as $$
begin
  if p_athlete is null or p_profile is null then return false; end if;
  perform set_config('app.player_link_ok', 'on', true);
  update public.athletes
     set player_profile_id = p_profile, player_linked_at = now()
   where id = p_athlete and org_id = p_org and archived_at is null
     and (player_profile_id is null or player_profile_id = p_profile);
  if not found then
    perform set_config('app.player_link_ok', '', true);
    return false;
  end if;
  perform set_config('app.player_link_ok', '', true);
  perform public.ensure_org_membership(p_profile, p_org, 'player');
  perform public.ca_audit(p_org, 'player.link', 'athletes', p_athlete, jsonb_build_object('profile_id', p_profile));
  return true;
exception when others then
  perform set_config('app.player_link_ok', '', true);
  raise;
end;
$$;

-- Link trigger: as 20250420109800, plus
--   * an unlink keeps an existing revoke (reason, who) instead of turning it
--     into a plain 'unlinked';
--   * a re-link over a protective revoke is refused (REVOKED_BY_OTHER) unless
--     an admin of the club, or the guardian who revoked, does it;
--   * a minor's player login is never a staff login or one of their guardians.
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

  -- "Most protective wins" also across a re-link.
  select * into pa from public.player_accounts where athlete_id = new.id;
  if found then
    v_admin := auth.uid() is not null and public.is_admin() and new.org_id = public.current_org_id();
    if not v_admin and public.player_revoke_blocks(pa.status, pa.revoke_reason, pa.revoked_by, coalesce(v_approver, auth.uid())) then
      raise exception 'REVOKED_BY_OTHER' using errcode = 'P0001';
    end if;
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
  return null;
end $$;

-- ---------------------------------------------------------------------------
-- 2) B2: self branches go through the active-account choke point
-- ---------------------------------------------------------------------------
create or replace function public.my_athlete_ids()
returns setof uuid language sql stable security definer set search_path = public as $$
  select a.id
    from public.athletes a
   where auth.uid() is not null
     and a.org_id = public.current_org_id()
     and a.status not in ('erased', 'archived')
     and a.archived_at is null
     and a.merged_into_id is null
     and (a.id = public.current_player_athlete_id()
          or exists (select 1 from public.family_members fm join public.families f on f.id = fm.family_id
                      where fm.family_id = a.family_id and fm.profile_id = auth.uid() and f.org_id = a.org_id)
          or exists (select 1 from public.athlete_guardian_links l
                      where l.athlete_id = a.id and l.profile_id = auth.uid() and l.status = 'active' and l.org_id = a.org_id));
$$;

create or replace function public.participant_can_manage(p_athlete uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select public.is_guardian_of_athlete(p_athlete)
      or coalesce(p_athlete = public.current_player_athlete_id(), false)
      or public.athlete_link_can(p_athlete, 'edit_profile');
$$;

create or replace function public.member_card_courtside(p_athlete uuid)
returns jsonb language plpgsql security definer set search_path = public, extensions as $$
declare
  a      public.athletes%rowtype;
  c      public.member_cards%rowtype;
  v_org  uuid := public.current_org_id();
  v_tok  text;
begin
  if auth.uid() is null or v_org is null then raise exception 'NOT_AUTHORIZED' using errcode = '42501'; end if;
  select * into a from public.athletes where id = p_athlete;
  if not found or a.org_id is distinct from v_org then raise exception 'ATHLETE_NOT_FOUND' using errcode = 'P0002'; end if;
  if not (public.is_admin() or public.is_guardian_of_athlete(p_athlete)
          or coalesce(p_athlete = public.current_player_athlete_id(), false)) then
    raise exception 'NOT_AUTHORIZED' using errcode = '42501';
  end if;

  select * into c from public.member_cards where athlete_id = p_athlete;
  if not found then
    insert into public.member_cards (org_id, athlete_id, nonce) values (v_org, p_athlete, encode(gen_random_bytes(16), 'hex'))
    on conflict (athlete_id) do nothing;
    select * into c from public.member_cards where athlete_id = p_athlete;
    insert into public.audit_logs (org_id, actor_id, action, target_table, target_id, new_data)
    values (v_org, auth.uid(), 'MEMBER_CARD_ISSUED', 'member_cards', c.id, jsonb_build_object('athlete_id', p_athlete));
  end if;
  if c.is_active then
    v_tok := 'M1.' || c.nonce || '.' || public.member_card_sign(v_org, c.nonce, c.version);
  end if;

  return jsonb_build_object(
    'athlete_id', a.id,
    'first_name', a.first_name,
    'last_name', a.last_name,
    'token', v_tok,
    'card_active', c.is_active,
    'photo_path', a.photo_path,
    'brands', public.member_card_brands_json(v_org, p_athlete));
end $$;

-- ---------------------------------------------------------------------------
-- 3) S2: the 'self' booker row needs an active account (+ the request switch)
-- ---------------------------------------------------------------------------
create or replace function public.gc_is_booker(p_athlete uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.participant_bookers b
                  where b.athlete_id = p_athlete and b.profile_id = auth.uid() and b.org_id = public.current_org_id()
                    and (b.scope <> 'linked' or public.athlete_link_can(b.athlete_id, 'register'))
                    and (b.relation <> 'self'
                         or (b.athlete_id = public.current_player_athlete_id()
                             and (not public.player_portal_on(b.org_id)
                                  or public.player_setting_bool(b.org_id, 'player_requests_enabled', true)))));
$$;

-- ---------------------------------------------------------------------------
-- 4) Approve / revoke (S1, S5, S6, B1 side effects)
-- ---------------------------------------------------------------------------
-- Is the account waiting for a guardian's confirmation (30-day window of an
-- unconfirmed under-age account that is already active)?
create or replace function public.player_account_unconfirmed(pa public.player_accounts)
returns boolean language sql stable set search_path = public as $$
  select pa.status = 'active' and pa.approved_at is null and pa.legacy_confirm_by is not null and pa.legacy_confirm_by > now();
$$;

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
    -- COPPA: verifiable parental consent for under-13s is a guardian's act.
    if public.org_requires_vpc(pa.org_id) and coalesce(public.player_age_on(a.dob, public.ta_today(pa.org_id)) < 13, true) then
      raise exception 'GUARDIAN_REQUIRED' using errcode = 'P0001';
    end if;
    -- An admin approval is not a guardian's consent: audit only, no consent rows.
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
  update public.player_accounts
     set status = 'active', approved_by = p_me, approved_at = now(), consent_version = v_cv,
         revoked_by = null, revoked_at = null, revoke_reason = null, expires_at = null, legacy_confirm_by = null
   where athlete_id = p_athlete;
  insert into public.audit_logs (org_id, actor_id, action, target_table, target_id, new_data)
  values (pa.org_id, p_me, 'player.account.approve', 'player_accounts', p_athlete,
          jsonb_build_object('consent_version', v_cv, 'previous_status', pa.status));
  return jsonb_build_object('status', 'active', 'replayed', false, 'athlete_id', p_athlete, 'consent_version', v_cv);
end $$;

-- Revoke: as 20250420109800, plus
--   * the reason of an e-mail-link revoke is 'email_link' (whoever clicked);
--     a typed reason can never take a reserved value;
--   * open pairing codes and pending player invitations of the athlete lapse;
--   * the 'self' booker rows of the login are removed (re-created on demand by
--     player_request_prepare / player_self_join once active again);
--   * queued quiet-hour pushes to the login are dropped.
create or replace function public.player_account_revoke_core(p_athlete uuid, p_org uuid, p_by uuid, p_reason text)
returns jsonb language plpgsql security definer set search_path = public, auth as $$
declare pa public.player_accounts%rowtype; q record; v_via text; v_reason text; v_family uuid;
begin
  select * into pa from public.player_accounts where athlete_id = p_athlete and org_id = p_org for update;
  if not found then raise exception 'NOT_FOUND' using errcode = 'P0002'; end if;
  if pa.status = 'revoked' then return jsonb_build_object('status', 'revoked', 'replayed', true, 'profile_id', pa.profile_id); end if;
  v_via := coalesce(nullif(current_setting('app.player_revoke_via', true), ''), 'app');
  v_reason := nullif(left(btrim(coalesce(p_reason, '')), 300), '');
  if v_via = 'email_link' then
    v_reason := 'email_link';
  elsif lower(coalesce(v_reason, '')) in ('unlinked', 'expired', 'repaired', 'email_link') then
    v_reason := 'note: ' || v_reason;
  end if;
  update public.player_accounts
     set status = 'revoked', revoked_by = p_by, revoked_at = now(), revoke_reason = v_reason, expires_at = null
   where id = pa.id;
  update public.player_account_tokens set used_at = coalesce(used_at, now())
   where athlete_id = p_athlete and kind = 'approve' and used_at is null;
  update public.player_pairing_codes set expires_at = least(expires_at, now())
   where athlete_id = p_athlete and used_at is null and expires_at > now();
  update public.invitations set status = 'revoked'
   where org_id = p_org and athlete_id = p_athlete and role::text = 'player' and status::text = 'pending';
  if pa.profile_id is not null then
    if to_regclass('auth.sessions') is not null then
      execute 'delete from auth.sessions where user_id = $1' using pa.profile_id;
    end if;
    for q in select id from public.guardian_consent_requests
              where org_id = p_org and athlete_id = p_athlete and booker_profile_id = pa.profile_id and status = 'pending' for update loop
      perform public.gc_cancel_items(q.id, 'revoked', 'player account revoked');
      update public.guardian_consent_requests set status = 'revoked', revoked_at = now(), outcome_notified_at = now() where id = q.id;
    end loop;
    delete from public.participant_bookers
     where org_id = p_org and athlete_id = p_athlete and profile_id = pa.profile_id and relation = 'self';
    update public.msg_deferred_notifications set delivered_at = now()
     where org_id = p_org and profile_id = pa.profile_id and delivered_at is null;
  end if;
  select family_id into v_family from public.athletes where id = p_athlete;
  insert into public.audit_logs (org_id, actor_id, action, target_table, target_id, new_data)
  values (p_org, p_by, 'player.account.revoke', 'player_accounts', p_athlete,
          jsonb_build_object('via', v_via,
                             'recipient', case when v_via <> 'email_link' then 'signed_in'
                                               when p_by is null then 'family_contact' else 'guardian' end,
                             'recipient_profile_id', p_by,
                             'family_id', case when v_via = 'email_link' and p_by is null then v_family end));
  return jsonb_build_object('status', 'revoked', 'replayed', false, 'profile_id', pa.profile_id);
end $$;

-- Tokens: 'approve' for a pending account, or an active one in its 30-day
-- confirmation window (the link lapses with the window).
create or replace function public.player_account_issue_token(p_athlete uuid, p_org uuid, p_kind text, p_token_hash text, p_recipient uuid default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare pa public.player_accounts%rowtype; v_exp timestamptz;
begin
  if not public.is_service_caller() then raise exception 'NOT_AUTHORIZED' using errcode = '42501'; end if;
  if p_kind not in ('approve', 'revoke') or p_token_hash is null or p_token_hash !~ '^[0-9a-f]{64}$' then
    raise exception 'INVALID_INPUT' using errcode = 'P0001';
  end if;
  select * into pa from public.player_accounts where athlete_id = p_athlete and org_id = p_org;
  if not found or pa.profile_id is null then raise exception 'NOT_FOUND' using errcode = 'P0002'; end if;
  if (p_kind = 'approve' and not (pa.status = 'pending' or public.player_account_unconfirmed(pa)))
     or (p_kind = 'revoke' and pa.status = 'revoked') then
    raise exception 'NOT_FOUND' using errcode = 'P0002';
  end if;
  if p_recipient is not null and not public.player_is_guardian(p_athlete, p_recipient) then
    raise exception 'NOT_GUARDIAN' using errcode = '42501';
  end if;
  v_exp := case when p_kind = 'revoke' then now() + interval '14 days'
                when pa.status = 'pending' then coalesce(pa.expires_at, now() + interval '14 days')
                else pa.legacy_confirm_by end;
  insert into public.player_account_tokens (org_id, athlete_id, kind, token_hash, account_profile_id, recipient_profile_id, expires_at)
  values (p_org, p_athlete, p_kind, p_token_hash, pa.profile_id, p_recipient, v_exp);
  return jsonb_build_object('athlete_id', p_athlete, 'kind', p_kind, 'expires_at', v_exp);
end $$;

create or replace function public.player_account_view(p_token_hash text)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare t public.player_account_tokens%rowtype; pa public.player_accounts%rowtype; a public.athletes%rowtype;
        f public.consent_forms%rowtype; v_live boolean := true;
begin
  if auth.uid() is null then raise exception 'NOT_AUTHENTICATED' using errcode = '42501'; end if;
  if p_token_hash is null or p_token_hash !~ '^[0-9a-f]{64}$' then raise exception 'NOT_FOUND' using errcode = 'P0002'; end if;
  select * into t from public.player_account_tokens where token_hash = p_token_hash and kind = 'approve';
  if not found then raise exception 'NOT_FOUND' using errcode = 'P0002'; end if;
  select * into pa from public.player_accounts where athlete_id = t.athlete_id;
  select * into a from public.athletes where id = t.athlete_id;
  if not (public.player_is_guardian(a.id, auth.uid())
          or exists (select 1 from public.families fa where fa.id = a.family_id and fa.contact_email is not null
                        and fa.contact_email = public.gc_auth_email())) then
    raise exception 'NOT_GUARDIAN' using errcode = '42501';
  end if;
  v_live := t.used_at is null and t.expires_at > now() and pa.profile_id is not distinct from t.account_profile_id;
  select * into f from public.consent_forms where org_id = t.org_id and key = 'player_account' order by version desc limit 1;
  return jsonb_build_object(
    'athlete_id', a.id, 'first_name', a.first_name, 'status', pa.status, 'method', pa.method,
    'club_name', (select name from public.organizations where id = t.org_id),
    'expires_at', t.expires_at,
    'can_approve', v_live and (pa.status = 'pending' or public.player_account_unconfirmed(pa))
                   and not public.player_revoke_blocks(pa.status, pa.revoke_reason, pa.revoked_by, auth.uid()),
    'consent_form', case when f.id is null then null else jsonb_build_object('id', f.id, 'key', f.key, 'title', f.title, 'body', f.body, 'version', f.version) end);
end $$;

create or replace function public.player_account_approve_token(p_token_hash text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare t public.player_account_tokens%rowtype; pa public.player_accounts%rowtype; a public.athletes%rowtype; v_res jsonb;
begin
  if auth.uid() is null then raise exception 'NOT_AUTHENTICATED' using errcode = '42501'; end if;
  t := public.player_token_row(p_token_hash, 'approve');
  select * into pa from public.player_accounts where athlete_id = t.athlete_id for update;
  select * into a from public.athletes where id = t.athlete_id;
  if not (public.player_is_guardian(a.id, auth.uid())
          or exists (select 1 from public.families fa where fa.id = a.family_id and fa.contact_email is not null
                        and fa.contact_email = public.gc_auth_email())) then
    raise exception 'NOT_GUARDIAN' using errcode = '42501';
  end if;
  if not (pa.status = 'pending' or public.player_account_unconfirmed(pa)) then raise exception 'EXPIRED' using errcode = 'P0001'; end if;
  v_res := public.player_account_approve_core(a.id, auth.uid(), false);
  update public.player_account_tokens set used_at = now() where id = t.id;
  return v_res || jsonb_build_object('org_id', pa.org_id);
end $$;

-- Signed out: a used, expired or superseded link shows nothing (NOT_FOUND,
-- like an unknown one).
create or replace function public.player_account_revoke_view(p_token_hash text)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare t public.player_account_tokens%rowtype; pa public.player_accounts%rowtype; a public.athletes%rowtype; v_age int;
begin
  select * into t from public.player_account_tokens where p_token_hash ~ '^[0-9a-f]{64}$' and token_hash = p_token_hash and kind = 'revoke';
  if not found then raise exception 'NOT_FOUND' using errcode = 'P0002'; end if;
  select * into pa from public.player_accounts where athlete_id = t.athlete_id;
  if t.used_at is not null or t.expires_at <= now() or pa.profile_id is distinct from t.account_profile_id then
    raise exception 'NOT_FOUND' using errcode = 'P0002';
  end if;
  select * into a from public.athletes where id = t.athlete_id;
  v_age := public.player_age_on(a.dob, public.ta_today(t.org_id));
  return jsonb_build_object(
    'club_name', (select name from public.organizations where id = t.org_id),
    'first_name', a.first_name,
    'status', pa.status,
    'can_revoke', pa.status <> 'revoked',
    'expires_at', t.expires_at,
    'allows', jsonb_build_object(
      'schedule', true,
      'requests', public.player_setting_bool(t.org_id, 'player_requests_enabled', true),
      'messaging', public.player_setting_bool(t.org_id, 'player_messaging_enabled', true)
                   and not (public.org_requires_vpc(t.org_id) and coalesce(v_age < 13, true))));
end $$;

-- Scheduled job: as 20250420109800; the confirmation window now covers every
-- active, never-confirmed account under the approval age (any method: links
-- made while the club switch was off are 'email' / 'self_join').
create or replace function public.player_account_expire()
returns jsonb language plpgsql security definer set search_path = public as $$
declare r record; v_expired jsonb := '[]'::jsonb; v_window jsonb := '[]'::jsonb; v_pending int := 0;
begin
  if not public.is_service_caller() then raise exception 'NOT_AUTHORIZED' using errcode = '42501'; end if;
  for r in select pa.*, a.org_id as a_org from public.player_accounts pa join public.athletes a on a.id = pa.athlete_id
            where pa.status = 'pending' and pa.expires_at is not null and pa.expires_at <= now()
            for update of pa skip locked loop
    perform set_config('app.player_unlink_reason', 'expired', true);
    update public.athletes set player_profile_id = null, player_linked_at = null where id = r.athlete_id;
    perform set_config('app.player_unlink_reason', '', true);
    insert into public.audit_logs (org_id, actor_id, action, target_table, target_id, new_data)
    values (r.org_id, null, 'player.account.expired', 'player_accounts', r.athlete_id, null);
    v_expired := v_expired || jsonb_build_object('org_id', r.org_id, 'athlete_id', r.athlete_id, 'profile_id', r.profile_id,
                                                 'managed', r.method = 'device');
  end loop;
  for r in select pa.id, pa.org_id, pa.athlete_id, pa.legacy_confirm_by, pa.method from public.player_accounts pa
             join public.athletes a on a.id = pa.athlete_id
            where pa.status = 'active' and pa.approved_at is null and pa.profile_id is not null
              and public.player_portal_on(pa.org_id)
              and coalesce(public.player_age_on(a.dob, public.ta_today(pa.org_id)) < public.player_guardian_approval_age(pa.org_id), true)
            for update of pa skip locked loop
    if r.legacy_confirm_by is null then
      update public.player_accounts set legacy_confirm_by = now() + interval '30 days', approval_required = true where id = r.id;
      v_window := v_window || jsonb_build_object('org_id', r.org_id, 'athlete_id', r.athlete_id, 'method', r.method);
    elsif r.legacy_confirm_by <= now() then
      update public.player_accounts set status = 'pending', expires_at = now() + interval '14 days' where id = r.id;
      v_pending := v_pending + 1;
    end if;
  end loop;
  return jsonb_build_object('expired', v_expired, 'legacy_window_started', v_window, 'legacy_to_pending', v_pending);
end $$;

-- Pairing / invite / guardian list: the shared revoke rule.
create or replace function public.player_pair_create(p_athlete uuid, p_code_hash text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_me uuid := auth.uid();
  v_org uuid := public.current_org_id();
  a public.athletes%rowtype;
  pa public.player_accounts%rowtype;
  v_id uuid;
  v_exp timestamptz := now() + interval '10 minutes';
  v_cv integer;
begin
  if v_me is null or v_org is null then raise exception 'NOT_AUTHENTICATED' using errcode = '42501'; end if;
  if not public.player_portal_on(v_org) then raise exception 'FEATURE_OFF' using errcode = 'P0001'; end if;
  if p_code_hash is null or p_code_hash !~ '^[0-9a-f]{64}$' then raise exception 'INVALID_INPUT' using errcode = 'P0001'; end if;
  if not coalesce(public.player_app_can_pair(p_athlete), false) then raise exception 'NOT_AUTHORIZED' using errcode = '42501'; end if;
  select * into a from public.athletes where id = p_athlete and org_id = v_org;
  select * into pa from public.player_accounts where athlete_id = p_athlete;
  if found then
    if public.player_revoke_blocks(pa.status, pa.revoke_reason, pa.revoked_by, v_me) and not public.is_admin() then
      raise exception 'REVOKED_BY_OTHER' using errcode = 'P0001';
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
  v_cv := (public.player_account_consent_form(v_org)).version;
  insert into public.player_pairing_codes (org_id, athlete_id, created_by, code_hash, consent_version, expires_at)
  values (v_org, p_athlete, v_me, p_code_hash, v_cv, v_exp) returning id into v_id;
  perform public.ca_audit(v_org, 'player.pair.create', 'player_pairing_codes', v_id, jsonb_build_object('athlete_id', p_athlete));
  return jsonb_build_object('id', v_id, 'expires_at', v_exp, 'consent_version', v_cv);
end $$;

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

create or replace function public.player_invite_create(p_athlete uuid, p_email text, p_token_hash text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_me uuid := auth.uid(); v_org uuid := public.current_org_id(); a public.athletes%rowtype; pa public.player_accounts%rowtype;
        v_email citext := lower(btrim(coalesce(p_email, ''))); v_id uuid; v_exp timestamptz;
begin
  if v_me is null or v_org is null then raise exception 'NOT_AUTHENTICATED' using errcode = '42501'; end if;
  if not public.player_portal_on(v_org) then raise exception 'FEATURE_OFF' using errcode = 'P0001'; end if;
  if not coalesce(public.player_app_can_pair(p_athlete), false) then raise exception 'NOT_AUTHORIZED' using errcode = '42501'; end if;
  if v_email = '' or length(v_email) > 254 or v_email !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' or v_email like '%.invalid' then
    raise exception 'INVALID_INPUT' using errcode = 'P0001';
  end if;
  if p_token_hash is null or p_token_hash !~ '^[0-9a-f]{64}$' then raise exception 'INVALID_INPUT' using errcode = 'P0001'; end if;
  select * into a from public.athletes where id = p_athlete and org_id = v_org;
  select * into pa from public.player_accounts where athlete_id = p_athlete;
  if found and public.player_revoke_blocks(pa.status, pa.revoke_reason, pa.revoked_by, v_me) then
    raise exception 'REVOKED_BY_OTHER' using errcode = 'P0001';
  end if;
  if a.player_profile_id is not null and coalesce(pa.status, 'active') <> 'revoked' then raise exception 'ALREADY_LINKED' using errcode = 'P0001'; end if;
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
  perform public.player_record_consent(v_org, p_athlete, v_me);
  perform public.ca_audit(v_org, 'player.invite', 'invitations', v_id, jsonb_build_object('athlete_id', p_athlete));
  return jsonb_build_object('invitation_id', v_id, 'expires_at', v_exp);
end $$;

create or replace function public.guardian_player_accounts()
returns jsonb language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(jsonb_build_object(
           'athlete_id', a.id, 'first_name', a.first_name,
           'age', public.player_age_on(a.dob, public.ta_today(a.org_id)),
           'status', coalesce(case when a.player_profile_id is null and coalesce(pa.status, '') <> 'revoked' then 'none' end, pa.status, 'none'),
           'method', pa.method, 'approval_required', coalesce(pa.approval_required, false),
           'approved_at', pa.approved_at, 'revoked_at', pa.revoked_at, 'expires_at', pa.expires_at,
           'can_reapprove', public.is_admin() or not public.player_revoke_blocks(pa.status, pa.revoke_reason, pa.revoked_by, auth.uid()))
           order by a.first_name), '[]'::jsonb)
    from public.athletes a
    join public.family_members fm on fm.family_id = a.family_id and fm.profile_id = auth.uid()
    left join public.player_accounts pa on pa.athlete_id = a.id
   where a.org_id = public.current_org_id() and a.archived_at is null and a.status not in ('archived', 'erased');
$$;

-- ---------------------------------------------------------------------------
-- 5) S3: guardians read a player's DMs only while the player is a minor.
--    From the 18th birthday the guardians lose the thread (old and new
--    messages) and get no more notifications; the player and staff keep it.
--    msg_conversations.athlete_id stays set for adults: it binds the player
--    login to the athlete for membership, audience and block checks.
-- ---------------------------------------------------------------------------
create or replace function public.msg_is_member(p_conv uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select exists (
    select 1 from public.msg_conversations c
     where c.id = p_conv and c.org_id = public.current_org_id()
       and (
         (c.kind = 'direct' and (
            exists (select 1 from public.msg_participants p where p.conversation_id = c.id and p.profile_id = auth.uid()
                      and (case p.side
                             when 'player' then c.athlete_id = public.current_player_athlete_id() and public.msg_player_allowed(c.athlete_id)
                             when 'family' then c.athlete_id is null or public.msg_athlete_is_minor(c.athlete_id)
                             else true end))
            or (c.office and public.is_finance())))
         or (c.kind = 'channel' and (public.is_admin()
               or public.msg_scope_staff(c.team_id, c.program_id, c.camp_edition_id)
               or public.msg_scope_guardian(c.team_id, c.program_id, c.camp_edition_id)
               or public.msg_scope_player(c.team_id, c.program_id, c.camp_edition_id)))
       ));
$$;

create or replace function public.msg_can_read(p_conv uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.msg_conversations c where c.id = p_conv and c.org_id = public.current_org_id()
                  and (public.is_admin()
                       or (c.athlete_id is not null and public.msg_athlete_is_minor(c.athlete_id)
                           and public.is_guardian_of_athlete(c.athlete_id))))
      or public.msg_is_member(p_conv);
$$;

create or replace function public.msg_conversation_audience(p_conv uuid)
returns table (profile_id uuid, side text)
language plpgsql stable security definer set search_path = public as $$
#variable_conflict use_column
declare
  v_c public.msg_conversations%rowtype;
begin
  if not public.staff_is_service_caller() then raise exception 'NOT_ALLOWED' using errcode = 'P0001'; end if;
  select * into v_c from public.msg_conversations where id = p_conv;
  if not found then return; end if;
  if v_c.kind = 'direct' then
    return query
      select p.profile_id, p.side from public.msg_participants p
       where p.conversation_id = p_conv
         and (p.side <> 'player' or (v_c.athlete_id is not null and public.msg_player_athlete(v_c.org_id, p.profile_id) = v_c.athlete_id
                                      and public.msg_player_allowed(v_c.athlete_id)))
         and (p.side <> 'family' or v_c.athlete_id is null or public.msg_athlete_is_minor(v_c.athlete_id))
      union
      select sr.profile_id, 'staff' from public.staff_roles sr
       where v_c.office and sr.org_id = v_c.org_id and sr.role in ('admin', 'finance')
         and not exists (select 1 from public.msg_participants p where p.conversation_id = p_conv and p.side = 'staff');
  else
    return query
      select distinct co.profile_id, 'staff'::text from public.coaches co
       where co.org_id = v_c.org_id and co.profile_id is not null and (
         (v_c.team_id is not null and exists (select 1 from public.team_coaches tc where tc.team_id = v_c.team_id and tc.coach_id = co.id))
         or (v_c.program_id is not null and exists (select 1 from public.program_sessions ps where ps.program_id = v_c.program_id and ps.coach_id = co.id))
         or (v_c.camp_edition_id is not null and exists (
               select 1 from public.program_sessions ps join public.camp_editions e on e.program_id = ps.program_id
                where e.id = v_c.camp_edition_id and ps.coach_id = co.id)))
      union
      select distinct fm.profile_id, 'family'::text from public.athletes a
        join public.family_members fm on fm.family_id = a.family_id
       where a.org_id = v_c.org_id and (
         (v_c.team_id is not null and exists (select 1 from public.team_memberships tm where tm.team_id = v_c.team_id and tm.athlete_id = a.id and tm.status <> 'inactive'))
         or (v_c.program_id is not null and exists (select 1 from public.registrations r where r.program_id = v_c.program_id and r.athlete_id = a.id and r.status <> 'cancelled'))
         or (v_c.camp_edition_id is not null and exists (select 1 from public.registrations r where r.camp_edition_id = v_c.camp_edition_id and r.athlete_id = a.id and r.status <> 'cancelled')))
      union
      select distinct a.player_profile_id, 'player'::text from public.athletes a
        join public.player_accounts pa on pa.athlete_id = a.id and pa.profile_id = a.player_profile_id and pa.status = 'active'
       where a.org_id = v_c.org_id and a.archived_at is null and public.msg_player_allowed(a.id) and (
         (v_c.team_id is not null and exists (select 1 from public.team_memberships tm where tm.team_id = v_c.team_id and tm.athlete_id = a.id and tm.status <> 'inactive'))
         or (v_c.program_id is not null and exists (select 1 from public.registrations r where r.program_id = v_c.program_id and r.athlete_id = a.id and r.status <> 'cancelled'))
         or (v_c.camp_edition_id is not null and exists (select 1 from public.registrations r where r.camp_edition_id = v_c.camp_edition_id and r.athlete_id = a.id and r.status <> 'cancelled')));
  end if;
end $$;

-- ---------------------------------------------------------------------------
-- 6) S4: never a minor as payer
-- ---------------------------------------------------------------------------
-- The family's billing contact: the family contact e-mail, else the primary
-- guardian's login e-mail (never a managed '.invalid' address).
create or replace function public.player_family_billing_email(p_family uuid)
returns text language sql stable security definer set search_path = public as $$
  select coalesce(
    (select nullif(btrim(f.contact_email::text), '') from public.families f where f.id = p_family),
    (select pf.email::text from public.family_members fm join public.profiles pf on pf.id = fm.profile_id
      where fm.family_id = p_family and pf.is_active and pf.email is not null and pf.email::text !~* '\.invalid$'
      order by fm.is_primary desc, fm.created_at limit 1));
$$;

create or replace function public.invoices_no_minor_payer()
returns trigger language plpgsql security definer set search_path = public as $$
declare v_prof uuid; f public.families%rowtype;
begin
  v_prof := coalesce(new.payer_profile_id, (select bp.profile_id from public.billing_payers bp where bp.id = new.payer_id));
  if v_prof is null or not public.player_profile_is_minor(new.org_id, v_prof) then return new; end if;
  select * into f from public.families where id = new.family_id;
  new.payer_id := null;
  new.payer_kind := 'family';
  new.payer_profile_id := null;
  new.payer_name := left(coalesce(nullif(btrim(f.contact_name), ''), f.name), 140);
  new.payer_email := public.player_family_billing_email(new.family_id);
  -- The PDF takes the family address when there is no payer record.
  new.payer_address := null;
  insert into public.audit_logs (org_id, actor_id, action, target_table, target_id, new_data)
  values (new.org_id, auth.uid(), 'invoice.payer.minor_rerouted', 'invoices', new.id, jsonb_build_object('family_id', new.family_id));
  return new;
end $$;
drop trigger if exists trg_invoices_no_minor_payer on public.invoices;
create trigger trg_invoices_no_minor_payer before insert or update of payer_id, payer_profile_id, payer_email, payer_address on public.invoices
  for each row execute function public.invoices_no_minor_payer();

create or replace function public.membership_payers_no_minor_payer()
returns trigger language plpgsql security definer set search_path = public as $$
declare v_fam uuid; f public.families%rowtype;
begin
  if new.payer_profile_id is null or not public.player_profile_is_minor(new.org_id, new.payer_profile_id) then return new; end if;
  select a.family_id into v_fam from public.memberships m join public.athletes a on a.id = m.athlete_id where m.id = new.membership_id;
  select * into f from public.families where id = v_fam;
  new.payer_kind := 'family';
  new.payer_profile_id := null;
  new.family_id := v_fam;
  new.payer_name := left(coalesce(nullif(btrim(f.contact_name), ''), f.name), 140);
  new.payer_email := left(public.player_family_billing_email(v_fam), 200);
  insert into public.audit_logs (org_id, actor_id, action, target_table, target_id, new_data)
  values (new.org_id, auth.uid(), 'membership.payer.minor_rerouted', 'membership_payers', new.id, jsonb_build_object('family_id', v_fam));
  return new;
end $$;
drop trigger if exists trg_membership_payers_no_minor_payer on public.membership_payers;
create trigger trg_membership_payers_no_minor_payer before insert or update of payer_profile_id on public.membership_payers
  for each row execute function public.membership_payers_no_minor_payer();

-- booking_order_participants.payer_id null = the athlete's family.
create or replace function public.booking_order_participants_no_minor_payer()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if new.payer_id is not null and public.player_profile_is_minor(
       new.org_id, (select bp.profile_id from public.billing_payers bp where bp.id = new.payer_id)) then
    new.payer_id := null;
  end if;
  return new;
end $$;
drop trigger if exists trg_bop_no_minor_payer on public.booking_order_participants;
create trigger trg_bop_no_minor_payer before insert or update of payer_id on public.booking_order_participants
  for each row execute function public.booking_order_participants_no_minor_payer();

-- ---------------------------------------------------------------------------
-- 7) Grants (create or replace keeps the existing ones)
-- ---------------------------------------------------------------------------
do $$
declare f text;
begin
  foreach f in array array[
    'public.player_revoke_blocks(text, text, uuid, uuid)', 'public.athletes_player_link_guard()',
    'public.player_account_unconfirmed(public.player_accounts)', 'public.player_family_billing_email(uuid)',
    'public.membership_payers_no_minor_payer()', 'public.booking_order_participants_no_minor_payer()'] loop
    execute format('revoke all on function %s from public, anon, authenticated', f);
    if exists (select 1 from pg_roles where rolname = 'service_role') then
      execute format('grant execute on function %s to service_role', f);
    end if;
  end loop;
end $$;
