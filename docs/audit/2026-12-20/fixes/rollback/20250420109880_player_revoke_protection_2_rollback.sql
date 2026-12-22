-- ROLLBACK of supabase/migrations/20250420109880_player_revoke_protection_2.sql
-- (revoke protection round 3). Run with psql -1 -f. Run it BEFORE the 109870
-- rollback if that runs too.
-- Restores the 20250420109870 bodies, the 109870 family_members trigger
-- (update of created_at only), and drops the delete guard and the helpers.
-- WARNING: reopens the round-3 findings (paused login re-activated through a
-- copy of the child; backdated memberships; staff named as guardian; a paused
-- account deletable by the service role).
-- Kept on purpose: the column player_accounts.revoked_profile_id (evidence;
-- unused by the old code) and the TRUNCATE revokes on the player tables (no
-- code path truncates them). Optional drop at the end.

-- player_accounts_revoke_guard: as in 20250420109870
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

-- player_accounts_sync: as in 20250420109870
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


-- player_account_assisted_approve: as in 20250420109870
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


-- player_account_admin_view: as in 20250420109870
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


-- family_members_created_at_guard: as in 20250420109870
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

drop trigger if exists trg_player_accounts_delete_guard on public.player_accounts;
drop function if exists public.player_accounts_delete_guard();
drop function if exists public.player_profile_paused(uuid, uuid);
drop function if exists public.player_is_club_staff(uuid, uuid);
drop function if exists public.player_duplicate_of_paused(uuid);

-- Optional (loses the paused-login evidence):
-- drop index if exists public.idx_player_accounts_revoked_profile;
-- alter table public.player_accounts drop column if exists revoked_profile_id;
