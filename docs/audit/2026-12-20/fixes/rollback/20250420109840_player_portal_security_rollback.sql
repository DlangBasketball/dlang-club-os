-- ROLLBACK of supabase/migrations/20250420109840_player_portal_security.sql
-- (player portal security fixes). Transaction-free on purpose: run statement by
-- statement (psql -f) or wrap it yourself. Run it BEFORE the 109820 / 109810 /
-- 109800 rollbacks if those are rolled back too.
-- Restored bodies are the exact definitions before this migration
-- (pg_get_functiondef of a database built from the migrations up to 109820).
-- Rolling back re-opens the security findings B1/B2 (see
-- docs/audit/2026-12-20/fixes/WAVE2-player-sec.md): prefer switching the club's
-- player_portal_enabled off.
-- Data written meanwhile is kept: revoke_reason 'email_link' / 'note: ...',
-- payer e-mails on rerouted invoices, removed 'self' booker rows.

-- 1) New triggers.
drop trigger if exists trg_athletes_player_link_guard on public.athletes;
drop trigger if exists trg_membership_payers_no_minor_payer on public.membership_payers;
drop trigger if exists trg_bop_no_minor_payer on public.booking_order_participants;
drop trigger if exists trg_invoices_no_minor_payer on public.invoices;
create trigger trg_invoices_no_minor_payer before insert or update of payer_id, payer_profile_id on public.invoices
  for each row execute function public.invoices_no_minor_payer();

-- 2) Previous function bodies.

CREATE OR REPLACE FUNCTION public.ta_link_player(p_athlete uuid, p_profile uuid, p_org uuid)
 RETURNS boolean
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  if p_athlete is null or p_profile is null then return false; end if;
  update public.athletes
     set player_profile_id = p_profile, player_linked_at = now()
   where id = p_athlete and org_id = p_org and archived_at is null
     and (player_profile_id is null or player_profile_id = p_profile);
  if not found then return false; end if;
  perform public.ensure_org_membership(p_profile, p_org, 'player');
  perform public.ca_audit(p_org, 'player.link', 'athletes', p_athlete, jsonb_build_object('profile_id', p_profile));
  return true;
end;
$function$
;

CREATE OR REPLACE FUNCTION public.player_accounts_sync()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_method   text := nullif(current_setting('app.player_link_method', true), '');
  v_approver uuid := nullif(current_setting('app.player_link_approved_by', true), '')::uuid;
  v_reason   text := nullif(current_setting('app.player_unlink_reason', true), '');
  v_on       boolean;
  v_age      integer;
  v_need     boolean;
  v_status   text;
  v_cv       integer := nullif(current_setting('app.player_link_consent_version', true), '')::integer;
begin
  if new.player_profile_id is null then
    if tg_op = 'UPDATE' and old.player_profile_id is not null then
      update public.player_accounts
         set status = 'revoked', revoked_at = coalesce(revoked_at, now()), revoked_by = coalesce(revoked_by, auth.uid()),
             revoke_reason = coalesce(v_reason, 'unlinked'), profile_id = null, expires_at = null
       where athlete_id = new.id;
    end if;
    return null;
  end if;
  if tg_op = 'UPDATE' and old.player_profile_id is not distinct from new.player_profile_id then return null; end if;

  v_on := public.player_portal_on(new.org_id);
  v_age := public.player_age_on(new.dob, public.ta_today(new.org_id));
  v_need := v_on and (v_age is null or v_age < public.player_guardian_approval_age(new.org_id));
  -- A guardian who invited this address (player_invite_create, consent given
  -- then) has already approved: accepting the invitation makes it active.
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
      v_cv := coalesce(v_cv, (select f.version from public.consent_forms f where f.org_id = new.org_id and f.key = 'player_account'));
    end if;
  end if;
  v_status := case when not v_on or not v_need or v_approver is not null then 'active' else 'pending' end;

  insert into public.player_accounts as pa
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
end $function$
;

CREATE OR REPLACE FUNCTION public.my_athlete_ids()
 RETURNS SETOF uuid
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select a.id
    from public.athletes a
   where auth.uid() is not null
     and a.org_id = public.current_org_id()
     and a.status not in ('erased', 'archived')
     and a.archived_at is null
     and a.merged_into_id is null
     and (a.player_profile_id = auth.uid()
          or exists (select 1 from public.family_members fm join public.families f on f.id = fm.family_id
                      where fm.family_id = a.family_id and fm.profile_id = auth.uid() and f.org_id = a.org_id)
          or exists (select 1 from public.athlete_guardian_links l
                      where l.athlete_id = a.id and l.profile_id = auth.uid() and l.status = 'active' and l.org_id = a.org_id));
$function$
;

CREATE OR REPLACE FUNCTION public.participant_can_manage(p_athlete uuid)
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select public.is_guardian_of_athlete(p_athlete)
      or exists (select 1 from public.athletes a
                  where a.id = p_athlete and a.player_profile_id = auth.uid() and a.org_id = public.current_org_id())
      or public.athlete_link_can(p_athlete, 'edit_profile');
$function$
;

CREATE OR REPLACE FUNCTION public.member_card_courtside(p_athlete uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'extensions'
AS $function$
declare
  a      public.athletes%rowtype;
  c      public.member_cards%rowtype;
  v_org  uuid := public.current_org_id();
  v_tok  text;
begin
  if auth.uid() is null or v_org is null then raise exception 'NOT_AUTHORIZED' using errcode = '42501'; end if;
  select * into a from public.athletes where id = p_athlete;
  if not found or a.org_id is distinct from v_org then raise exception 'ATHLETE_NOT_FOUND' using errcode = 'P0002'; end if;
  if not (public.is_admin() or public.is_guardian_of_athlete(p_athlete) or coalesce(a.player_profile_id = auth.uid(), false)) then
    raise exception 'NOT_AUTHORIZED' using errcode = '42501';
  end if;

  select * into c from public.member_cards where athlete_id = p_athlete;
  if not found then
    -- First use: issue exactly like member_card_token() (no rotation ever here).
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
end $function$
;

CREATE OR REPLACE FUNCTION public.gc_is_booker(p_athlete uuid)
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select exists (select 1 from public.participant_bookers b
                  where b.athlete_id = p_athlete and b.profile_id = auth.uid() and b.org_id = public.current_org_id()
                    and (b.scope <> 'linked' or public.athlete_link_can(b.athlete_id, 'register')));
$function$
;

CREATE OR REPLACE FUNCTION public.player_account_approve_core(p_athlete uuid, p_me uuid, p_admin boolean)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare pa public.player_accounts%rowtype; a public.athletes%rowtype; v_cv integer;
begin
  select * into pa from public.player_accounts where athlete_id = p_athlete for update;
  if not found or pa.profile_id is null then raise exception 'NOT_FOUND' using errcode = 'P0002'; end if;
  select * into a from public.athletes where id = p_athlete;
  if pa.status = 'revoked' and pa.revoked_by is not null and pa.revoked_by <> p_me and not p_admin then
    raise exception 'REVOKED_BY_OTHER' using errcode = 'P0001';
  end if;
  if pa.status = 'active' and pa.approved_at is not null then
    return jsonb_build_object('status', 'active', 'replayed', true, 'athlete_id', p_athlete);
  end if;
  -- A non-member guardian whose confirmed e-mail is the family contact joins the family.
  if not p_admin and not public.player_is_guardian(p_athlete, p_me) then
    insert into public.family_members (family_id, profile_id, relation, is_primary)
    values (a.family_id, p_me, 'guardian', false) on conflict (family_id, profile_id) do nothing;
  end if;
  v_cv := public.player_record_consent(pa.org_id, p_athlete, p_me);
  update public.player_accounts
     set status = 'active', approved_by = p_me, approved_at = now(), consent_version = v_cv,
         revoked_by = null, revoked_at = null, revoke_reason = null, expires_at = null, legacy_confirm_by = null
   where athlete_id = p_athlete;
  insert into public.audit_logs (org_id, actor_id, action, target_table, target_id, new_data)
  values (pa.org_id, p_me, 'player.account.approve', 'player_accounts', p_athlete, jsonb_build_object('consent_version', v_cv));
  return jsonb_build_object('status', 'active', 'replayed', false, 'athlete_id', p_athlete, 'consent_version', v_cv);
end $function$
;

CREATE OR REPLACE FUNCTION public.player_account_revoke_core(p_athlete uuid, p_org uuid, p_by uuid, p_reason text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'auth'
AS $function$
declare pa public.player_accounts%rowtype; q record;
begin
  select * into pa from public.player_accounts where athlete_id = p_athlete and org_id = p_org for update;
  if not found then raise exception 'NOT_FOUND' using errcode = 'P0002'; end if;
  if pa.status = 'revoked' then return jsonb_build_object('status', 'revoked', 'replayed', true, 'profile_id', pa.profile_id); end if;
  update public.player_accounts
     set status = 'revoked', revoked_by = p_by, revoked_at = now(),
         revoke_reason = nullif(left(btrim(coalesce(p_reason, '')), 300), ''), expires_at = null
   where id = pa.id;
  update public.player_account_tokens set used_at = coalesce(used_at, now())
   where athlete_id = p_athlete and kind = 'approve' and used_at is null;
  if pa.profile_id is not null then
    if to_regclass('auth.sessions') is not null then
      execute 'delete from auth.sessions where user_id = $1' using pa.profile_id;
    end if;
    for q in select id from public.guardian_consent_requests
              where org_id = p_org and athlete_id = p_athlete and booker_profile_id = pa.profile_id and status = 'pending' for update loop
      perform public.gc_cancel_items(q.id, 'revoked', 'player account revoked');
      update public.guardian_consent_requests set status = 'revoked', revoked_at = now(), outcome_notified_at = now() where id = q.id;
    end loop;
  end if;
  insert into public.audit_logs (org_id, actor_id, action, target_table, target_id, new_data)
  values (p_org, p_by, 'player.account.revoke', 'player_accounts', p_athlete,
          jsonb_build_object('via', coalesce(nullif(current_setting('app.player_revoke_via', true), ''), 'app')));
  return jsonb_build_object('status', 'revoked', 'replayed', false, 'profile_id', pa.profile_id);
end $function$
;

CREATE OR REPLACE FUNCTION public.player_account_issue_token(p_athlete uuid, p_org uuid, p_kind text, p_token_hash text, p_recipient uuid DEFAULT NULL::uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare pa public.player_accounts%rowtype; v_exp timestamptz;
begin
  if not public.is_service_caller() then raise exception 'NOT_AUTHORIZED' using errcode = '42501'; end if;
  if p_kind not in ('approve', 'revoke') or p_token_hash is null or p_token_hash !~ '^[0-9a-f]{64}$' then
    raise exception 'INVALID_INPUT' using errcode = 'P0001';
  end if;
  select * into pa from public.player_accounts where athlete_id = p_athlete and org_id = p_org;
  if not found or pa.profile_id is null then raise exception 'NOT_FOUND' using errcode = 'P0002'; end if;
  if (p_kind = 'approve' and pa.status <> 'pending') or (p_kind = 'revoke' and pa.status = 'revoked') then
    raise exception 'NOT_FOUND' using errcode = 'P0002';
  end if;
  -- The recipient (when a login) is a guardian of this athlete, same club.
  if p_recipient is not null and not public.player_is_guardian(p_athlete, p_recipient) then
    raise exception 'NOT_GUARDIAN' using errcode = '42501';
  end if;
  v_exp := case when p_kind = 'approve' then coalesce(pa.expires_at, now() + interval '14 days') else now() + interval '14 days' end;
  insert into public.player_account_tokens (org_id, athlete_id, kind, token_hash, account_profile_id, recipient_profile_id, expires_at)
  values (p_org, p_athlete, p_kind, p_token_hash, pa.profile_id, p_recipient, v_exp);
  return jsonb_build_object('athlete_id', p_athlete, 'kind', p_kind, 'expires_at', v_exp);
end $function$
;

CREATE OR REPLACE FUNCTION public.player_account_view(p_token_hash text)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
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
    'expires_at', t.expires_at, 'can_approve', v_live and pa.status = 'pending',
    'consent_form', case when f.id is null then null else jsonb_build_object('id', f.id, 'key', f.key, 'title', f.title, 'body', f.body, 'version', f.version) end);
end $function$
;

CREATE OR REPLACE FUNCTION public.player_account_approve_token(p_token_hash text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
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
  if pa.status <> 'pending' then raise exception 'EXPIRED' using errcode = 'P0001'; end if;
  v_res := public.player_account_approve_core(a.id, auth.uid(), false);
  update public.player_account_tokens set used_at = now() where id = t.id;
  return v_res || jsonb_build_object('org_id', pa.org_id);
end $function$
;

CREATE OR REPLACE FUNCTION public.player_account_revoke_view(p_token_hash text)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare t public.player_account_tokens%rowtype; pa public.player_accounts%rowtype; a public.athletes%rowtype; v_age int;
begin
  select * into t from public.player_account_tokens where p_token_hash ~ '^[0-9a-f]{64}$' and token_hash = p_token_hash and kind = 'revoke';
  if not found then raise exception 'NOT_FOUND' using errcode = 'P0002'; end if;
  select * into pa from public.player_accounts where athlete_id = t.athlete_id;
  select * into a from public.athletes where id = t.athlete_id;
  v_age := public.player_age_on(a.dob, public.ta_today(t.org_id));
  return jsonb_build_object(
    'club_name', (select name from public.organizations where id = t.org_id),
    'first_name', a.first_name,
    'status', case when pa.profile_id is distinct from t.account_profile_id then 'revoked' else pa.status end,
    'can_revoke', t.used_at is null and t.expires_at > now() and pa.profile_id is not distinct from t.account_profile_id and pa.status <> 'revoked',
    'expires_at', t.expires_at,
    'allows', jsonb_build_object(
      'schedule', true,
      'requests', public.player_setting_bool(t.org_id, 'player_requests_enabled', true),
      'messaging', public.player_setting_bool(t.org_id, 'player_messaging_enabled', true)
                   and not (public.org_requires_vpc(t.org_id) and coalesce(v_age < 13, true))));
end $function$
;

CREATE OR REPLACE FUNCTION public.player_account_expire()
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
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
  for r in select pa.id, pa.org_id, pa.athlete_id, pa.legacy_confirm_by from public.player_accounts pa
             join public.athletes a on a.id = pa.athlete_id
            where pa.method = 'legacy' and pa.status = 'active' and pa.approved_at is null
              and public.player_portal_on(pa.org_id)
              and coalesce(public.player_age_on(a.dob, public.ta_today(pa.org_id)) < public.player_guardian_approval_age(pa.org_id), true)
            for update of pa skip locked loop
    if r.legacy_confirm_by is null then
      update public.player_accounts set legacy_confirm_by = now() + interval '30 days', approval_required = true where id = r.id;
      v_window := v_window || jsonb_build_object('org_id', r.org_id, 'athlete_id', r.athlete_id);
    elsif r.legacy_confirm_by <= now() then
      update public.player_accounts set status = 'pending', expires_at = now() + interval '14 days' where id = r.id;
      v_pending := v_pending + 1;
    end if;
  end loop;
  return jsonb_build_object('expired', v_expired, 'legacy_window_started', v_window, 'legacy_to_pending', v_pending);
end $function$
;

CREATE OR REPLACE FUNCTION public.player_pair_create(p_athlete uuid, p_code_hash text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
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
    if pa.status = 'revoked' and pa.revoked_by is not null and pa.revoked_by <> v_me
       and coalesce(pa.revoke_reason, '') not in ('unlinked', 'expired') and not public.is_admin() then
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
  -- Older open codes of this athlete are void.
  update public.player_pairing_codes set expires_at = least(expires_at, now())
   where athlete_id = p_athlete and used_at is null and expires_at > now();
  v_cv := (public.player_account_consent_form(v_org)).version;
  insert into public.player_pairing_codes (org_id, athlete_id, created_by, code_hash, consent_version, expires_at)
  values (v_org, p_athlete, v_me, p_code_hash, v_cv, v_exp) returning id into v_id;
  perform public.ca_audit(v_org, 'player.pair.create', 'player_pairing_codes', v_id, jsonb_build_object('athlete_id', p_athlete));
  return jsonb_build_object('id', v_id, 'expires_at', v_exp, 'consent_version', v_cv);
end $function$
;

CREATE OR REPLACE FUNCTION public.player_pair_redeem(p_code_hash text, p_profile uuid, p_device_hash text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare c public.player_pairing_codes%rowtype; a public.athletes%rowtype; v_prev uuid;
begin
  if not public.is_service_caller() then raise exception 'NOT_AUTHORIZED' using errcode = '42501'; end if;
  if p_profile is null then raise exception 'INVALID_INPUT' using errcode = 'P0001'; end if;
  select * into c from public.player_pairing_codes where code_hash = p_code_hash for update;
  if not found then raise exception 'CODE_INVALID' using errcode = 'P0001'; end if;
  if c.used_at is not null or c.expires_at <= now() then raise exception 'CODE_EXPIRED' using errcode = 'P0001'; end if;
  if not public.player_portal_on(c.org_id) then raise exception 'FEATURE_OFF' using errcode = 'P0001'; end if;
  select * into a from public.athletes where id = c.athlete_id and org_id = c.org_id and archived_at is null for update;
  if not found then raise exception 'NOT_FOUND' using errcode = 'P0002'; end if;
  -- The login must be a fresh managed one or the athlete's current one: never a guardian / staff login.
  if public.player_is_guardian(a.id, p_profile)
     or exists (select 1 from public.staff_roles where profile_id = p_profile and org_id = c.org_id and role::text in ('admin', 'finance', 'coach')) then
    raise exception 'PLAYER_IS_GUARDIAN' using errcode = 'P0001';
  end if;
  if exists (select 1 from public.athletes x where x.player_profile_id = p_profile and x.id <> a.id) then
    raise exception 'ALREADY_LINKED' using errcode = 'P0001';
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
    -- Same managed login on a new device: (re)activate with the pairing guardian's approval.
    update public.player_accounts
       set status = 'active', method = 'device', approved_by = c.created_by, approved_at = now(),
           consent_version = c.consent_version, revoked_by = null, revoked_at = null, revoke_reason = null, expires_at = null
     where athlete_id = a.id;
  end if;
  perform set_config('app.player_link_method', '', true);
  perform set_config('app.player_link_approved_by', '', true);
  perform set_config('app.player_link_consent_version', '', true);
  update public.player_accounts set guardians_notified_at = now() where athlete_id = a.id;
  -- Consent recorded with the pairing guardian as the actor.
  insert into public.consent_acceptances (org_id, athlete_id, consent_form_id, accepted_version, status, accepted_by)
  select c.org_id, a.id, f.id, f.version, 'accepted', c.created_by
    from public.consent_forms f where f.org_id = c.org_id and f.key = 'player_account' and f.version = coalesce(c.consent_version, 1)
   order by (f.locale = 'en') desc limit 1;
  update public.player_pairing_codes set used_at = now(), used_by = p_profile where id = c.id;
  insert into public.player_pair_attempts (device_hash, ok) values (coalesce(p_device_hash, repeat('0', 64)), true);
  insert into public.audit_logs (org_id, actor_id, action, target_table, target_id, new_data)
  values (c.org_id, c.created_by, 'player.pair.redeem', 'player_accounts', a.id, jsonb_build_object('profile_id', p_profile));
  return jsonb_build_object('ok', true, 'org_id', c.org_id, 'athlete_id', a.id, 'profile_id', p_profile);
end $function$
;

CREATE OR REPLACE FUNCTION public.player_invite_create(p_athlete uuid, p_email text, p_token_hash text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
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
  if found and pa.status = 'revoked' and pa.revoked_by is not null and pa.revoked_by <> v_me
     and coalesce(pa.revoke_reason, '') not in ('unlinked', 'expired') then
    raise exception 'REVOKED_BY_OTHER' using errcode = 'P0001';
  end if;
  if a.player_profile_id is not null and coalesce(pa.status, 'active') <> 'revoked' then raise exception 'ALREADY_LINKED' using errcode = 'P0001'; end if;
  -- The child's address is never a guardian's or staff member's login.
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
  -- Inviting is the guardian's approval: the consent is recorded now (form
  -- version, who, when) and the account is active when the child accepts.
  perform public.player_record_consent(v_org, p_athlete, v_me);
  perform public.ca_audit(v_org, 'player.invite', 'invitations', v_id, jsonb_build_object('athlete_id', p_athlete));
  return jsonb_build_object('invitation_id', v_id, 'expires_at', v_exp);
end $function$
;

CREATE OR REPLACE FUNCTION public.guardian_player_accounts()
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select coalesce(jsonb_agg(jsonb_build_object(
           'athlete_id', a.id, 'first_name', a.first_name,
           'age', public.player_age_on(a.dob, public.ta_today(a.org_id)),
           'status', coalesce(case when a.player_profile_id is null and coalesce(pa.status, '') <> 'revoked' then 'none' end, pa.status, 'none'),
           'method', pa.method, 'approval_required', coalesce(pa.approval_required, false),
           'approved_at', pa.approved_at, 'revoked_at', pa.revoked_at, 'expires_at', pa.expires_at,
           'can_reapprove', pa.status is distinct from 'revoked' or pa.revoked_by = auth.uid() or public.is_admin()
                            or coalesce(pa.revoke_reason, '') in ('unlinked', 'expired'))
           order by a.first_name), '[]'::jsonb)
    from public.athletes a
    join public.family_members fm on fm.family_id = a.family_id and fm.profile_id = auth.uid()
    left join public.player_accounts pa on pa.athlete_id = a.id
   where a.org_id = public.current_org_id() and a.archived_at is null and a.status not in ('archived', 'erased');
$function$
;

CREATE OR REPLACE FUNCTION public.msg_is_member(p_conv uuid)
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select exists (
    select 1 from public.msg_conversations c
     where c.id = p_conv and c.org_id = public.current_org_id()
       and (
         (c.kind = 'direct' and (
            exists (select 1 from public.msg_participants p where p.conversation_id = c.id and p.profile_id = auth.uid()
                      and (p.side <> 'player'
                           or (c.athlete_id = public.current_player_athlete_id() and public.msg_player_allowed(c.athlete_id))))
            or (c.office and public.is_finance())))
         or (c.kind = 'channel' and (public.is_admin()
               or public.msg_scope_staff(c.team_id, c.program_id, c.camp_edition_id)
               or public.msg_scope_guardian(c.team_id, c.program_id, c.camp_edition_id)
               or public.msg_scope_player(c.team_id, c.program_id, c.camp_edition_id)))
       ));
$function$
;

CREATE OR REPLACE FUNCTION public.msg_can_read(p_conv uuid)
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select exists (select 1 from public.msg_conversations c where c.id = p_conv and c.org_id = public.current_org_id()
                  and (public.is_admin() or (c.athlete_id is not null and public.is_guardian_of_athlete(c.athlete_id))))
      or public.msg_is_member(p_conv);
$function$
;

CREATE OR REPLACE FUNCTION public.msg_conversation_audience(p_conv uuid)
 RETURNS TABLE(profile_id uuid, side text)
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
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
end $function$
;

CREATE OR REPLACE FUNCTION public.invoices_no_minor_payer()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_prof uuid; f public.families%rowtype;
begin
  v_prof := coalesce(new.payer_profile_id, (select bp.profile_id from public.billing_payers bp where bp.id = new.payer_id));
  if v_prof is null or not public.player_profile_is_minor(new.org_id, v_prof) then return new; end if;
  select * into f from public.families where id = new.family_id;
  new.payer_id := null;
  new.payer_kind := 'family';
  new.payer_profile_id := null;
  new.payer_name := left(coalesce(nullif(btrim(f.contact_name), ''), f.name), 140);
  insert into public.audit_logs (org_id, actor_id, action, target_table, target_id, new_data)
  values (new.org_id, auth.uid(), 'invoice.payer.minor_rerouted', 'invoices', new.id, jsonb_build_object('family_id', new.family_id));
  return new;
end $function$
;

-- 3) New functions.
drop function if exists public.membership_payers_no_minor_payer();
drop function if exists public.booking_order_participants_no_minor_payer();
drop function if exists public.athletes_player_link_guard();
drop function if exists public.player_family_billing_email(uuid);
drop function if exists public.player_account_unconfirmed(public.player_accounts);
drop function if exists public.player_revoke_blocks(text, text, uuid, uuid);
