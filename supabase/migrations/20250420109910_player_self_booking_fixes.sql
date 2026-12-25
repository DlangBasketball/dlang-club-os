-- ============================================================================
-- 20250420109910_player_self_booking_fixes.sql — Security review of 109900
-- (player self-booking / self-pay): NO-GO findings fixed.
-- Note: docs/audit/2026-12-20/fixes/WAVE2-player-selfpay.md
-- Tests: tests/db/player_self_booking.sql (sections R1-R8)
--
--   B1  A guardian's "off" outranks everything. The effective state is
--       evaluated "off first": an off recorded by a guardian holds even when
--       the athlete now counts as 18+ because the date of birth was EDITED.
--       * player_self_booking_permissions.off_dob: the date of birth on file
--         when the off was recorded. REAL AGEING (the same date of birth,
--         the 18th birthday reached) ends the off: the founder's rule is that
--         guardians lose access to an adult player's matters at 18. A DOB
--         EDIT (the date of birth differs from off_dob) does not: the off
--         stays until the guardian who set it (in the parent app, or the
--         admin-assisted form naming that guardian) lifts it.
--       * athletes.dob: a non-staff user (guardian, player) may not change
--         the date of birth of an athlete that has a player account or a
--         self-booking permission row: REVIEW_REQUIRED (the club reviews it).
--         Staff (admin / finance), the service role and the staff review
--         apply path (app.participant_review_apply) may.
--   B2  A minor self-books only when at least one family member has been in
--       the family for 24 hours or more and is not club staff (and is not the
--       player's own login). Otherwise reason 'no_guardian': the request is
--       pending for a guardian (place held, no invoice). The guardian copy
--       always goes to family members; the family contact e-mail (which a
--       self-joined child may have typed) is added only next to at least one
--       member, never alone.
--   S1  The off follows the child, not the record: an off row of any athlete
--       of the same club whose player login (current, last, or revoked
--       profile of player_accounts / athletes.player_profile_id) is this
--       athlete's login, and of a player_name_fold() duplicate (109890 rule),
--       is carried. It is lifted on this record only by the guardian who set
--       it (an "on" by that guardian, later than the off).
--   S2  Adults (18+) self-booking: no guardian copy (founder: guardians lose
--       access at 18).
--   S3  Guardian copy through an outbox (player_self_booked_notices) with the
--       109870 lease / settle logic (claimed_at lease, back-off, 14 days),
--       sent by the existing 5-minute cron; settled only when every guardian
--       got it.
--   N1  player_invoice_is_own: the invoice total must equal the sum of the
--       player's own self-booked registrations / bookings on it (a family
--       line added to the invoice makes it the family's again).
--   N2  player_consents_on_file: the acceptance must be of the CURRENT form
--       version (consent_forms.version, and at least the request snapshot).
--   N3  Autopay: attaching a self-booked invoice to an autopay plan (or an
--       instalment of one), or switching such a plan to autopay, is refused
--       (SELF_BOOKED_NO_AUTOPAY) instead of silently forced off.
--
-- Additive and idempotent. Redefines (109900 bodies + the changes above):
--   player_self_booking_state, player_consents_on_file,
--   guardian_self_booking_view, guardian_self_booking_set,
--   player_self_booking_admin_set, player_invoice_is_own,
--   player_self_booked_notice, payment_plans_no_player_autopay.
-- Rollback: docs/audit/2026-12-20/fixes/rollback/20250420109910_player_self_booking_fixes_rollback.sql
-- ============================================================================

-- ---------------------------------------------------------------------------
-- 1) B1: date of birth on file when the off was recorded
-- ---------------------------------------------------------------------------
alter table public.player_self_booking_permissions add column if not exists off_dob date;

-- Kept by a trigger (every writer, present and future): set when the row
-- turns off, kept while off, cleared when it turns on.
create or replace function public.player_self_booking_off_dob()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if new.allowed is false then
    if tg_op = 'INSERT' or old.allowed is not false then
      new.off_dob := (select a.dob from public.athletes a where a.id = new.athlete_id);
    else
      -- kept while off (set once when it was recorded without one)
      new.off_dob := coalesce(old.off_dob, new.off_dob);
    end if;
  else
    new.off_dob := null;
  end if;
  return new;
end $$;
drop trigger if exists trg_player_self_booking_off_dob on public.player_self_booking_permissions;
create trigger trg_player_self_booking_off_dob before insert or update on public.player_self_booking_permissions
  for each row execute function public.player_self_booking_off_dob();

-- Backfill the rows that are already off (date of birth on file now).
do $$
declare r record;
begin
  for r in select p.athlete_id, a.dob from public.player_self_booking_permissions p
             join public.athletes a on a.id = p.athlete_id
            where p.allowed is false and p.off_dob is null and a.dob is not null loop
    perform set_config('app.player_selfbook_ok', r.athlete_id::text, true);
    update public.player_self_booking_permissions set off_dob = r.dob
     where athlete_id = r.athlete_id and allowed is false and off_dob is null;
  end loop;
  perform set_config('app.player_selfbook_ok', '', true);
end $$;
-- ---------------------------------------------------------------------------
-- 2) B1: date-of-birth changes of a player need the club
-- ---------------------------------------------------------------------------
create or replace function public.athletes_player_dob_guard()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if new.dob is not distinct from old.dob then return new; end if;
  -- Staff review applies an approved change; erasure / anonymisation.
  if coalesce(current_setting('app.participant_review_apply', true), '') = 'on' then return new; end if;
  if new.status = 'erased' or (new.first_name = 'Redacted' and new.last_name = 'Athlete' and new.dob = date '1900-01-01') then
    return new;
  end if;
  -- Admin / finance of the club, the service role (participant_is_staff).
  if public.participant_is_staff(new.org_id) then return new; end if;
  if current_user::text not in ('authenticated', 'anon') and auth.uid() is null then return new; end if;
  if exists (select 1 from public.player_accounts pa where pa.athlete_id = old.id)
     or exists (select 1 from public.player_self_booking_permissions p where p.athlete_id = old.id) then
    raise exception 'REVIEW_REQUIRED' using errcode = '42501';
  end if;
  return new;
end $$;
drop trigger if exists trg_athletes_player_dob_guard on public.athletes;
create trigger trg_athletes_player_dob_guard before update of dob on public.athletes
  for each row execute function public.athletes_player_dob_guard();

-- ---------------------------------------------------------------------------
-- 3) S1: the off that applies to an athlete (own, same login, duplicate)
-- ---------------------------------------------------------------------------
-- Returns null, or {off_by, off_at, source_athlete_id, carried}. A carried
-- off is lifted on this record by an "on" of THE SAME guardian, later than
-- the off. Real ageing (unchanged date of birth, 18 reached) ends an off;
-- a date-of-birth edit does not (off_dob, see B1).
create or replace function public.player_self_booking_off(p_athlete uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare a public.athletes%rowtype; own public.player_self_booking_permissions%rowtype; v_today date;
        v_logins uuid[]; v jsonb;
begin
  select * into a from public.athletes where id = p_athlete;
  if not found then return null; end if;
  v_today := public.ta_today(a.org_id);
  select * into own from public.player_self_booking_permissions where athlete_id = p_athlete;
  select array_agg(distinct x) filter (where x is not null) into v_logins
    from (select a.player_profile_id as x
          union all select unnest(array[pa.profile_id, pa.last_profile_id, pa.revoked_profile_id])
            from public.player_accounts pa where pa.athlete_id = a.id) s;
  select jsonb_build_object('off_by', p.off_by, 'off_at', p.off_at, 'source_athlete_id', p.athlete_id,
                            'carried', p.athlete_id <> a.id)
    into v
    from public.player_self_booking_permissions p
    join public.athletes x on x.id = p.athlete_id and x.org_id = a.org_id
   where p.allowed is false
     -- real ageing of the record the off was set on ends it (founder: 18)
     and not (x.dob is not null and x.dob is not distinct from p.off_dob
              and coalesce(public.player_age_on(x.dob, v_today) >= 18, false))
     and (p.athlete_id = a.id
          or (x.id <> a.id
              and (
                -- the same login (current / last / revoked profile)
                (coalesce(cardinality(v_logins), 0) > 0 and (
                   x.player_profile_id = any(v_logins)
                   or exists (select 1 from public.player_accounts px where px.athlete_id = x.id
                                and (px.profile_id = any(v_logins) or px.last_profile_id = any(v_logins)
                                     or px.revoked_profile_id = any(v_logins)))))
                -- a duplicate record (109890 player_duplicate_of_paused rule)
                or (a.dob is not null and x.dob is not null and public.player_name_fold(a.last_name) <> ''
                    and public.player_name_fold(x.last_name) = public.player_name_fold(a.last_name)
                    and ((public.player_name_fold(x.first_name) = public.player_name_fold(a.first_name) and x.dob = a.dob)
                         or x.dob between (a.dob - interval '1 year')::date and (a.dob + interval '1 year')::date)))
              -- lifted here by the same guardian after the off
              and not (own.allowed is true and own.set_by is not null and own.set_by = p.off_by
                       and own.set_at is not null and own.set_at >= coalesce(p.off_at, '-infinity'::timestamptz))))
   order by (p.athlete_id = a.id) desc, p.off_at desc nulls last
   limit 1;
  return v;
end $$;

-- B2: at least one family member for 24 h or more, not club staff, not the
-- player's own login.
create or replace function public.player_has_established_guardian(p_athlete uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select exists (
    select 1 from public.athletes a
      join public.family_members fm on fm.family_id = a.family_id
      join public.profiles pf on pf.id = fm.profile_id and coalesce(pf.is_active, true)
     where a.id = p_athlete
       and fm.created_at <= now() - interval '24 hours'
       and not public.player_is_club_staff(a.org_id, fm.profile_id)
       and fm.profile_id is distinct from a.player_profile_id
       and not exists (select 1 from public.player_accounts pa
                        where pa.athlete_id = a.id
                          and fm.profile_id in (pa.profile_id, pa.last_profile_id, pa.revoked_profile_id)));
$$;

-- ---------------------------------------------------------------------------
-- 4) Effective state: off first (B1, S1), no_guardian (B2)
-- ---------------------------------------------------------------------------
--   reason: guardian_off | adult | club_off | below_floor | no_guardian |
--           guardian_on | default_on | default_off.
create or replace function public.player_self_booking_state(p_athlete uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare a public.athletes%rowtype; p public.player_self_booking_permissions%rowtype; off jsonb;
        v_age int; v_min int; v_floor int; v_allowed boolean; v_reason text; v_default boolean; v_cur text;
begin
  select * into a from public.athletes where id = p_athlete;
  if not found then return null; end if;
  v_age := public.player_age_on(a.dob, public.ta_today(a.org_id));
  v_min := public.player_selfpay_min_age(a.org_id);
  v_floor := public.player_approval_age_floor(a.org_id);
  v_cur := upper(public.org_currency(a.org_id));
  select * into p from public.player_self_booking_permissions where athlete_id = p_athlete;
  off := public.player_self_booking_off(p_athlete);
  v_default := coalesce(v_age >= v_min, false);
  if off is not null then
    v_allowed := false; v_reason := 'guardian_off';
  elsif coalesce(v_age >= 18, false) then
    v_allowed := true; v_reason := 'adult';
  elsif not public.player_self_booking_enabled(a.org_id) then
    v_allowed := false; v_reason := 'club_off';
  elsif v_age is null or v_age < v_floor then
    v_allowed := false; v_reason := 'below_floor';
  elsif not public.player_has_established_guardian(a.id) then
    v_allowed := false; v_reason := 'no_guardian';
  elsif p.allowed is true then
    v_allowed := true; v_reason := 'guardian_on';
  else
    v_allowed := v_default; v_reason := case when v_default then 'default_on' else 'default_off' end;
  end if;
  return jsonb_build_object(
    'athlete_id', a.id, 'allowed', v_allowed, 'reason', v_reason, 'adult', coalesce(v_age >= 18, false),
    'age', v_age, 'min_age', v_min, 'legal_floor', v_floor, 'club_enabled', public.player_self_booking_enabled(a.org_id),
    'default_allowed', v_default, 'explicit', p.allowed is not null,
    'off_by', off->'off_by', 'off_at', off->'off_at', 'off_carried', coalesce((off->>'carried')::boolean, false),
    'set_by', p.set_by, 'set_at', p.set_at, 'set_via', p.set_via,
    'monthly_limit', p.monthly_limit, 'limit_currency', coalesce(p.limit_currency, v_cur), 'limit_set_by', p.limit_set_by,
    'currency', v_cur, 'spent_this_month', public.player_self_booking_spent(a.id, coalesce(p.limit_currency, v_cur)));
end $$;

-- ---------------------------------------------------------------------------
-- 5) N2: consents of the CURRENT form version
-- ---------------------------------------------------------------------------
create or replace function public.player_consents_on_file(p_athlete uuid, p_forms jsonb)
returns boolean language sql stable security definer set search_path = public as $$
  select not exists (
    select 1 from jsonb_array_elements(coalesce(p_forms, '[]'::jsonb)) f
      left join public.consent_forms cf on cf.id = (f->>'id')::uuid
     where coalesce((f->>'required')::boolean, false)
       and not coalesce((
         select ca.status::text = 'accepted'
                and ca.accepted_version >= greatest(coalesce(cf.version, 0), coalesce((f->>'version')::int, 0))
           from public.consent_acceptances ca
          where ca.athlete_id = p_athlete and ca.consent_form_id = (f->>'id')::uuid
          order by ca.accepted_at desc, ca.created_at desc, ca.accepted_version desc limit 1), false));
$$;

-- ---------------------------------------------------------------------------
-- 6) Guardian control + admin-assisted form (off first; carried off)
-- ---------------------------------------------------------------------------
create or replace function public.guardian_self_booking_view(p_athlete uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare v_me uuid := auth.uid(); v_org uuid := public.current_org_id(); a public.athletes%rowtype; st jsonb;
        v_staff boolean; v_offby uuid; v_adult boolean; v_lockedoff boolean;
begin
  if v_me is null or v_org is null then raise exception 'NOT_AUTHENTICATED' using errcode = '42501'; end if;
  select * into a from public.athletes where id = p_athlete and org_id = v_org;
  if not found then raise exception 'NOT_FOUND' using errcode = 'P0002'; end if;
  v_staff := public.player_admin_can_manage(p_athlete);
  if not public.player_is_guardian(p_athlete, v_me) and not v_staff then raise exception 'NOT_FOUND' using errcode = 'P0002'; end if;
  st := public.player_self_booking_state(p_athlete);
  v_offby := nullif(st->>'off_by', '')::uuid;
  v_adult := (st->>'adult')::boolean;
  v_lockedoff := (st->>'reason') = 'guardian_off';
  return jsonb_build_object(
    'athlete_id', a.id, 'first_name', a.first_name,
    'allowed', st->'allowed', 'reason', st->'reason',
    -- an adult whose off still holds (DOB edit) is shown as a minor with an off
    'adult', v_adult and not v_lockedoff, 'min_age', st->'min_age',
    'legal_floor', st->'legal_floor', 'club_enabled', st->'club_enabled', 'default_allowed', st->'default_allowed',
    'explicit', st->'explicit', 'set_at', st->'set_at', 'set_via', st->'set_via',
    'off_by_me', v_offby is not null and v_offby = v_me,
    'locked_by_other', v_offby is not null and v_offby <> v_me,
    'off_carried', st->'off_carried',
    'off_by_name', case when v_staff and v_offby is not null
                        then (select full_name from public.profiles where id = v_offby) end,
    'off_by_id', case when v_staff then st->'off_by' end,
    'can_turn_on', not (st->>'allowed')::boolean and (not v_adult or v_lockedoff) and (st->>'club_enabled')::boolean
                   and (st->>'reason') <> 'below_floor'
                   and (v_offby is null or v_offby = v_me),
    'can_turn_off', (st->>'allowed')::boolean and not v_adult,
    'monthly_limit', st->'monthly_limit', 'currency', st->'limit_currency',
    'limit_locked_by_other', (st->>'limit_set_by') is not null and (st->>'limit_set_by')::uuid <> v_me,
    'spent_this_month', st->'spent_this_month');
end $$;

create or replace function public.guardian_self_booking_set(p_athlete uuid, p_allowed boolean)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_me uuid := auth.uid(); v_org uuid := public.current_org_id(); a public.athletes%rowtype;
        p public.player_self_booking_permissions%rowtype; st jsonb; v_off uuid; v_offby uuid; v_lockedoff boolean;
begin
  if v_me is null or v_org is null then raise exception 'NOT_AUTHENTICATED' using errcode = '42501'; end if;
  select * into a from public.athletes where id = p_athlete and org_id = v_org for update;
  if not found then raise exception 'NOT_FOUND' using errcode = 'P0002'; end if;
  if not public.player_is_guardian(p_athlete, v_me) then raise exception 'NOT_GUARDIAN' using errcode = '42501'; end if;
  if not public.player_portal_on(v_org) then raise exception 'FEATURE_OFF' using errcode = 'P0001'; end if;
  if p_allowed is null then raise exception 'INVALID_INPUT' using errcode = 'P0001'; end if;
  st := public.player_self_booking_state(p_athlete);
  v_offby := nullif(st->>'off_by', '')::uuid;
  v_lockedoff := (st->>'reason') = 'guardian_off';
  -- Adults: nothing to decide, except lifting an off that a DOB edit kept.
  if (st->>'adult')::boolean and not (v_lockedoff and p_allowed) then
    raise exception 'NOT_APPLICABLE' using errcode = 'P0001';
  end if;
  select * into p from public.player_self_booking_permissions where athlete_id = p_athlete for update;
  if p_allowed then
    if not (st->>'club_enabled')::boolean and not (st->>'adult')::boolean then raise exception 'SELF_BOOKING_OFF' using errcode = 'P0001'; end if;
    if (st->>'reason') = 'below_floor' then raise exception 'BELOW_LEGAL_AGE' using errcode = 'P0001'; end if;
    -- Most protective wins: only the guardian who switched it off (own or carried).
    if v_offby is not null and v_offby <> v_me then raise exception 'SELF_BOOKING_OFF_BY_OTHER' using errcode = 'P0001'; end if;
    if p.off_by is not null and p.off_by <> v_me then raise exception 'SELF_BOOKING_OFF_BY_OTHER' using errcode = 'P0001'; end if;
    v_off := null;
  else
    v_off := case when p.allowed is false and p.off_by is not null then p.off_by else v_me end;
  end if;
  -- No-op only when nothing would change (a carried off is lifted by a new "on").
  if p.id is not null and p.allowed is not distinct from p_allowed and p.off_by is not distinct from v_off
     and not (p_allowed and v_lockedoff) then
    return public.guardian_self_booking_view(p_athlete);
  end if;
  perform set_config('app.player_selfbook_ok', p_athlete::text, true);
  insert into public.player_self_booking_permissions
    (org_id, athlete_id, allowed, off_by, off_at, set_by, set_at, set_via, recorded_by, channel, confirmed_on)
  values (v_org, p_athlete, p_allowed, v_off, case when p_allowed then null else now() end, v_me, now(), 'guardian', null, null, null)
  on conflict (athlete_id) do update
     set allowed = excluded.allowed, off_by = excluded.off_by,
         off_at = case when excluded.allowed then null
                       when public.player_self_booking_permissions.allowed is false then coalesce(public.player_self_booking_permissions.off_at, now())
                       else now() end,
         set_by = excluded.set_by, set_at = excluded.set_at, set_via = excluded.set_via,
         recorded_by = null, channel = null, confirmed_on = null;
  perform set_config('app.player_selfbook_ok', '', true);
  perform public.ca_audit(v_org, case when p_allowed then 'player.self_booking.on' else 'player.self_booking.off' end,
                          'player_self_booking_permissions', p_athlete,
                          jsonb_build_object('guardian_profile_id', v_me, 'via', 'guardian', 'previous', st->'reason',
                                             'carried_off', st->'off_carried'));
  return public.guardian_self_booking_view(p_athlete);
exception when others then
  perform set_config('app.player_selfbook_ok', '', true);
  raise;
end $$;

create or replace function public.player_self_booking_admin_set(
  p_athlete uuid, p_guardian uuid, p_allowed boolean, p_channel text, p_confirmed_on date, p_confirmed boolean)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_me uuid := auth.uid(); v_org uuid := public.current_org_id(); a public.athletes%rowtype;
        p public.player_self_booking_permissions%rowtype; st jsonb; v_today date; v_off uuid; v_offby uuid; v_lockedoff boolean;
begin
  if v_me is null or v_org is null then raise exception 'NOT_AUTHENTICATED' using errcode = '42501'; end if;
  if not public.player_admin_can_manage(p_athlete) then raise exception 'NOT_AUTHORIZED' using errcode = '42501'; end if;
  if not public.player_portal_on(v_org) then raise exception 'FEATURE_OFF' using errcode = 'P0001'; end if;
  if p_confirmed is not true then raise exception 'CONSENT_REQUIRED' using errcode = 'P0001'; end if;
  v_today := public.ta_today(v_org);
  if p_allowed is null or p_guardian is null or p_channel is null or p_channel not in ('in_person', 'phone', 'email', 'paper_form')
     or p_confirmed_on is null or p_confirmed_on < v_today - 365 then
    raise exception 'INVALID_INPUT' using errcode = 'P0001';
  end if;
  if p_confirmed_on > v_today then raise exception 'DATE_IN_FUTURE' using errcode = 'P0001'; end if;
  select * into a from public.athletes where id = p_athlete and org_id = v_org for update;
  st := public.player_self_booking_state(p_athlete);
  v_offby := nullif(st->>'off_by', '')::uuid;
  v_lockedoff := (st->>'reason') = 'guardian_off';
  if (st->>'adult')::boolean and not (v_lockedoff and p_allowed) then raise exception 'NOT_APPLICABLE' using errcode = 'P0001'; end if;
  if not public.player_is_guardian(p_athlete, p_guardian) then raise exception 'GUARDIAN_MISMATCH' using errcode = 'P0001'; end if;
  if public.player_is_club_staff(v_org, p_guardian) then raise exception 'GUARDIAN_IS_STAFF' using errcode = 'P0001'; end if;
  if not exists (select 1 from public.family_members fm
                  where fm.family_id = a.family_id and fm.profile_id = p_guardian
                    and fm.created_at <= now() - interval '24 hours') then
    raise exception 'GUARDIAN_TOO_NEW' using errcode = 'P0001';
  end if;
  select * into p from public.player_self_booking_permissions where athlete_id = p_athlete for update;
  if p_allowed then
    if not (st->>'club_enabled')::boolean and not (st->>'adult')::boolean then raise exception 'SELF_BOOKING_OFF' using errcode = 'P0001'; end if;
    if (st->>'reason') = 'below_floor' then raise exception 'BELOW_LEGAL_AGE' using errcode = 'P0001'; end if;
    if v_offby is not null and v_offby <> p_guardian then raise exception 'SELF_BOOKING_OFF_BY_OTHER' using errcode = 'P0001'; end if;
    if p.off_by is not null and p.off_by <> p_guardian then raise exception 'SELF_BOOKING_OFF_BY_OTHER' using errcode = 'P0001'; end if;
    v_off := null;
  else
    v_off := case when p.allowed is false and p.off_by is not null then p.off_by else p_guardian end;
  end if;
  perform set_config('app.player_selfbook_ok', p_athlete::text, true);
  insert into public.player_self_booking_permissions
    (org_id, athlete_id, allowed, off_by, off_at, set_by, set_at, set_via, recorded_by, channel, confirmed_on)
  values (v_org, p_athlete, p_allowed, v_off, case when p_allowed then null else now() end, p_guardian, now(), 'admin_assisted',
          v_me, p_channel, p_confirmed_on)
  on conflict (athlete_id) do update
     set allowed = excluded.allowed, off_by = excluded.off_by,
         off_at = case when excluded.allowed then null
                       when public.player_self_booking_permissions.allowed is false then coalesce(public.player_self_booking_permissions.off_at, now())
                       else now() end,
         set_by = excluded.set_by, set_at = excluded.set_at, set_via = excluded.set_via,
         recorded_by = excluded.recorded_by, channel = excluded.channel, confirmed_on = excluded.confirmed_on;
  perform set_config('app.player_selfbook_ok', '', true);
  perform public.ca_audit(v_org, case when p_allowed then 'player.self_booking.on' else 'player.self_booking.off' end,
                          'player_self_booking_permissions', p_athlete,
                          jsonb_build_object('guardian_profile_id', p_guardian, 'via', 'admin_assisted', 'recorded_by', v_me,
                                             'channel', p_channel, 'confirmed_on', p_confirmed_on, 'previous', st->'reason',
                                             'carried_off', st->'off_carried'));
  return public.guardian_self_booking_view(p_athlete);
exception when others then
  perform set_config('app.player_selfbook_ok', '', true);
  raise;
end $$;

-- ---------------------------------------------------------------------------
-- 7) N1: the invoice total is exactly the player's own self-booked items
-- ---------------------------------------------------------------------------
create or replace function public.player_invoice_is_own(p_invoice uuid, p_profile uuid, p_athlete uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select p_invoice is not null and p_profile is not null and p_athlete is not null
    and exists (select 1 from public.invoices i where i.id = p_invoice and i.athlete_id = p_athlete)
    and (exists (select 1 from public.registrations g where g.invoice_id = p_invoice)
         or exists (select 1 from public.training_bookings b where b.invoice_id = p_invoice))
    and not exists (
      select 1 from public.registrations g
       where g.invoice_id = p_invoice
         and not exists (select 1 from public.guardian_consent_requests c
                          where g.id = any(c.registration_ids) and c.org_id = g.org_id and c.relation = 'self'
                            and c.booker_profile_id = p_profile and c.athlete_id = p_athlete and c.self_booked_at is not null))
    and not exists (
      select 1 from public.training_bookings b
       where b.invoice_id = p_invoice
         and not exists (select 1 from public.guardian_consent_requests c
                          where b.id = any(c.booking_ids) and c.org_id = b.org_id and c.relation = 'self'
                            and c.booker_profile_id = p_profile and c.athlete_id = p_athlete and c.self_booked_at is not null))
    -- N1: nothing else on it (a family line makes it the family's invoice)
    and (select round(coalesce(i.total_chf, 0), 2) from public.invoices i where i.id = p_invoice)
        = round(coalesce((select sum(coalesce(g.price_amount, 0)) from public.registrations g
                           where g.invoice_id = p_invoice and g.status::text <> 'cancelled'), 0)
              + coalesce((select sum(coalesce(b.price_chf, 0)) from public.training_bookings b
                           where b.invoice_id = p_invoice and b.status::text <> 'cancelled'), 0), 2);
$$;

-- ---------------------------------------------------------------------------
-- 8) S2 / S3: guardian copy outbox
-- ---------------------------------------------------------------------------
create table if not exists public.player_self_booked_notices (
  id             uuid primary key default gen_random_uuid(),
  org_id         uuid not null references public.organizations(id) on delete cascade,
  request_id     uuid not null unique references public.guardian_consent_requests(id) on delete cascade,
  athlete_id     uuid not null references public.athletes(id) on delete cascade,
  claimed_at     timestamptz,
  sent_at        timestamptz,
  -- sent | no_recipient | adult (18 reached before it went out)
  settled_reason text,
  attempts       integer not null default 0,
  created_at     timestamptz not null default now(),
  updated_at     timestamptz not null default now(),
  constraint player_self_booked_notices_reason_chk check (settled_reason is null or settled_reason in ('sent', 'no_recipient', 'adult')),
  constraint player_self_booked_notices_settled_chk check ((sent_at is null) = (settled_reason is null))
);
create index if not exists idx_player_self_booked_notices_org on public.player_self_booked_notices(org_id);
create index if not exists idx_player_self_booked_notices_outbox on public.player_self_booked_notices(created_at) where sent_at is null;

drop trigger if exists trg_player_self_booked_notices_updated on public.player_self_booked_notices;
create trigger trg_player_self_booked_notices_updated before update on public.player_self_booked_notices
  for each row execute function public.set_updated_at();

-- Only the lease / settle columns move; a settled row stays settled.
create or replace function public.player_self_booked_notices_guard()
returns trigger language plpgsql set search_path = public as $$
begin
  if new.org_id is distinct from old.org_id or new.request_id is distinct from old.request_id
     or new.athlete_id is distinct from old.athlete_id or new.created_at is distinct from old.created_at
     or (old.sent_at is not null and (new.sent_at is distinct from old.sent_at or new.settled_reason is distinct from old.settled_reason
                                      or new.claimed_at is distinct from old.claimed_at)) then
    raise exception 'IMMUTABLE' using errcode = '42501';
  end if;
  return new;
end $$;
drop trigger if exists trg_player_self_booked_notices_guard on public.player_self_booked_notices;
create trigger trg_player_self_booked_notices_guard before update on public.player_self_booked_notices
  for each row execute function public.player_self_booked_notices_guard();

alter table public.player_self_booked_notices enable row level security;
alter table public.player_self_booked_notices force row level security;
drop policy if exists platform_tenant_isolation on public.player_self_booked_notices;
create policy platform_tenant_isolation on public.player_self_booked_notices as restrictive for all
  using (org_id = (select public.current_org_id())) with check (org_id = (select public.current_org_id()));
drop policy if exists platform_suspension_guard on public.player_self_booked_notices;
create policy platform_suspension_guard on public.player_self_booked_notices as restrictive for all
  using (not coalesce(org_id = any ((select public.suspended_org_ids())::uuid[]), false))
  with check (not coalesce(org_id = any ((select public.suspended_org_ids())::uuid[]), false));
drop policy if exists player_self_booked_notices_select on public.player_self_booked_notices;
create policy player_self_booked_notices_select on public.player_self_booked_notices for select
  using (org_id = public.current_org_id() and public.is_admin());
drop policy if exists player_self_booked_notices_insert on public.player_self_booked_notices;
create policy player_self_booked_notices_insert on public.player_self_booked_notices for insert with check (false);
drop policy if exists player_self_booked_notices_update on public.player_self_booked_notices;
create policy player_self_booked_notices_update on public.player_self_booked_notices for update using (false) with check (false);
drop policy if exists player_self_booked_notices_delete on public.player_self_booked_notices;
create policy player_self_booked_notices_delete on public.player_self_booked_notices for delete using (false);

revoke all on public.player_self_booked_notices from anon;
do $$
begin
  if exists (select 1 from pg_roles where rolname = 'authenticated') then
    revoke insert, update, delete, truncate on public.player_self_booked_notices from authenticated;
    grant select on public.player_self_booked_notices to authenticated;
  end if;
  if exists (select 1 from pg_roles where rolname = 'service_role') then
    grant select on public.player_self_booked_notices to service_role;
    revoke insert, update, delete, truncate on public.player_self_booked_notices from service_role;
  end if;
end $$;

-- Enqueue when a request becomes self-booked: minors only (S2: no copy for
-- an 18+ player; guardians lose access at 18).
create or replace function public.player_self_booked_enqueue()
returns trigger language plpgsql security definer set search_path = public as $$
declare v_dob date;
begin
  if new.self_booked_at is null or old.self_booked_at is not null then return new; end if;
  select dob into v_dob from public.athletes where id = new.athlete_id;
  if coalesce(public.player_age_on(v_dob, public.ta_today(new.org_id)) >= 18, false) then return new; end if;
  insert into public.player_self_booked_notices (org_id, request_id, athlete_id)
  values (new.org_id, new.id, new.athlete_id)
  on conflict (request_id) do nothing;
  return new;
end $$;
drop trigger if exists trg_player_self_booked_enqueue on public.guardian_consent_requests;
create trigger trg_player_self_booked_enqueue after update of self_booked_at on public.guardian_consent_requests
  for each row execute function public.player_self_booked_enqueue();

-- Claim due rows (109870 lease): unsent, created in the last 14 days, not
-- claimed or whose lease lapsed (15 minutes, then as long as the row has
-- waited). Rows whose player turned 18 are settled without a copy.
create or replace function public.player_self_booked_notices_due(p_limit integer default 100)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v jsonb; v_now timestamptz := clock_timestamp();
begin
  if not public.is_service_caller() then raise exception 'NOT_AUTHORIZED' using errcode = '42501'; end if;
  update public.player_self_booked_notices x set sent_at = v_now, settled_reason = 'adult'
   where x.sent_at is null
     and exists (select 1 from public.athletes a where a.id = x.athlete_id
                   and coalesce(public.player_age_on(a.dob, public.ta_today(a.org_id)) >= 18, false));
  with picked as (
    select x.id from public.player_self_booked_notices x
     where x.sent_at is null and x.created_at > v_now - interval '14 days'
       and (x.claimed_at is null
            or x.claimed_at <= v_now - greatest(interval '15 minutes', x.claimed_at - x.created_at))
     order by x.created_at limit greatest(1, least(coalesce(p_limit, 100), 500))
     for update skip locked),
  upd as (update public.player_self_booked_notices x set claimed_at = v_now, attempts = x.attempts + 1
            from picked where x.id = picked.id returning x.*)
  select coalesce(jsonb_agg(jsonb_build_object('id', u.id, 'org_id', u.org_id, 'request_id', u.request_id,
                                               'athlete_id', u.athlete_id, 'claimed_at', u.claimed_at)), '[]'::jsonb)
    into v from upd u;
  return v;
end $$;

-- Settle a claimed row (matching lease, once): p_sent true -> sent_at with
-- the reason ('sent' or 'no_recipient'); false -> the lease lapses (retry).
create or replace function public.player_self_booked_notice_settle(p_id uuid, p_claimed_at timestamptz, p_sent boolean, p_reason text default 'sent')
returns boolean language plpgsql security definer set search_path = public as $$
begin
  if not public.is_service_caller() then raise exception 'NOT_AUTHORIZED' using errcode = '42501'; end if;
  if p_sent is not true then return false; end if;
  if coalesce(p_reason, 'sent') not in ('sent', 'no_recipient') then raise exception 'INVALID_INPUT' using errcode = 'P0001'; end if;
  update public.player_self_booked_notices set sent_at = clock_timestamp(), settled_reason = coalesce(p_reason, 'sent')
   where id = p_id and sent_at is null and claimed_at = p_claimed_at;
  return found;
end $$;

-- Facts of a self-booked request for the guardians' copy (service role),
-- with its recipients: family members (in-app always; e-mail when they
-- receive e-mails), never the player's own login; the family contact e-mail
-- only next to at least one member (B2: never the only receiver). Null for
-- an adult (S2).
create or replace function public.player_self_booked_notice(p_org uuid, p_request uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare c public.guardian_consent_requests%rowtype; a public.athletes%rowtype; v_members jsonb; v_contact text;
        v_logins uuid[];
begin
  if not public.is_service_caller() then raise exception 'NOT_AUTHORIZED' using errcode = '42501'; end if;
  select * into c from public.guardian_consent_requests where id = p_request and org_id = p_org and self_booked_at is not null;
  if not found then return null; end if;
  select * into a from public.athletes where id = c.athlete_id and org_id = p_org;
  if not found or coalesce(public.player_age_on(a.dob, public.ta_today(p_org)) >= 18, false) then return null; end if;
  select array_agg(distinct x) filter (where x is not null) into v_logins
    from (select a.player_profile_id as x union all select c.booker_profile_id
          union all select unnest(array[pa.profile_id, pa.last_profile_id, pa.revoked_profile_id])
            from public.player_accounts pa where pa.athlete_id = a.id) s;
  select coalesce(jsonb_agg(jsonb_build_object(
           'profile_id', fm.profile_id,
           'email', case when coalesce(fm.receives_emails, true) then pf.email::text end,
           'locale', pf.locale) order by fm.is_primary desc, fm.created_at), '[]'::jsonb)
    into v_members
    from public.family_members fm
    join public.profiles pf on pf.id = fm.profile_id and coalesce(pf.is_active, true)
   where fm.family_id = a.family_id and not (fm.profile_id = any(coalesce(v_logins, '{}'::uuid[])));
  if jsonb_array_length(v_members) > 0 then
    select f.contact_email::text into v_contact from public.families f where f.id = a.family_id;
    if v_contact is not null
       and not exists (select 1 from jsonb_array_elements(v_members) m where lower(m->>'email') = lower(v_contact))
       and not exists (select 1 from public.profiles pf where pf.id = any(coalesce(v_logins, '{}'::uuid[]))
                         and lower(pf.email::text) = lower(v_contact)) then
      v_members := v_members || jsonb_build_array(jsonb_build_object('profile_id', null, 'email', v_contact, 'locale', null));
    end if;
  end if;
  return jsonb_build_object(
    'athlete_id', c.athlete_id,
    'first_name', a.first_name,
    'recipients', v_members,
    'items', coalesce((
      select jsonb_agg(x) from (
        select jsonb_build_object('kind', 'camp', 'amount', g.price_amount, 'currency', upper(g.price_currency),
                                  'invoice_id', g.invoice_id,
                                  'paid', coalesce((select i.status::text = 'paid' from public.invoices i where i.id = g.invoice_id), false)) x
          from public.registrations g where g.id = any(c.registration_ids) and g.org_id = c.org_id
        union all
        select jsonb_build_object('kind', 'training', 'amount', b.price_chf,
                                  'currency', upper(coalesce(b.currency, public.org_currency(c.org_id))),
                                  'invoice_id', b.invoice_id,
                                  'paid', coalesce((select i.status::text = 'paid' from public.invoices i where i.id = b.invoice_id), false))
          from public.training_bookings b where b.id = any(c.booking_ids) and b.org_id = c.org_id) t), '[]'::jsonb));
end $$;

-- ---------------------------------------------------------------------------
-- 9) N3: a self-booked invoice is never on an autopay plan (refused)
-- ---------------------------------------------------------------------------
create or replace function public.player_invoice_self_booked(p_invoice uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select p_invoice is not null and exists (
    select 1 from public.guardian_consent_requests c
     where c.self_booked_at is not null and (
           exists (select 1 from public.registrations g where g.invoice_id = p_invoice and g.id = any(c.registration_ids) and g.org_id = c.org_id)
        or exists (select 1 from public.training_bookings b where b.invoice_id = p_invoice and b.id = any(c.booking_ids) and b.org_id = c.org_id)));
$$;

create or replace function public.payment_plans_no_player_autopay()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if new.autopay and (public.player_invoice_self_booked(new.invoice_id)
       or exists (select 1 from public.payment_plan_installments pi
                   where pi.plan_id = new.id and public.player_invoice_self_booked(pi.invoice_id))) then
    raise exception 'SELF_BOOKED_NO_AUTOPAY' using errcode = 'P0001';
  end if;
  return new;
end $$;
drop trigger if exists trg_payment_plans_no_player_autopay on public.payment_plans;
create trigger trg_payment_plans_no_player_autopay before insert or update of autopay, invoice_id on public.payment_plans
  for each row execute function public.payment_plans_no_player_autopay();

create or replace function public.payment_plan_installments_no_player_autopay()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if new.invoice_id is not null and public.player_invoice_self_booked(new.invoice_id)
     and exists (select 1 from public.payment_plans p where p.id = new.plan_id and p.autopay) then
    raise exception 'SELF_BOOKED_NO_AUTOPAY' using errcode = 'P0001';
  end if;
  return new;
end $$;
drop trigger if exists trg_payment_plan_installments_no_player_autopay on public.payment_plan_installments;
create trigger trg_payment_plan_installments_no_player_autopay before insert or update of invoice_id, plan_id on public.payment_plan_installments
  for each row execute function public.payment_plan_installments_no_player_autopay();

-- ---------------------------------------------------------------------------
-- 10) Grants
-- ---------------------------------------------------------------------------
do $$
declare f text;
begin
  foreach f in array array[
    'public.player_self_booking_off_dob()', 'public.athletes_player_dob_guard()',
    'public.player_self_booking_off(uuid)', 'public.player_has_established_guardian(uuid)',
    'public.player_self_booking_state(uuid)', 'public.player_consents_on_file(uuid, jsonb)',
    'public.player_invoice_is_own(uuid, uuid, uuid)', 'public.player_self_booked_notices_guard()',
    'public.player_self_booked_enqueue()', 'public.player_self_booked_notices_due(integer)',
    'public.player_self_booked_notice_settle(uuid, timestamptz, boolean, text)',
    'public.player_self_booked_notice(uuid, uuid)', 'public.player_invoice_self_booked(uuid)',
    'public.payment_plans_no_player_autopay()', 'public.payment_plan_installments_no_player_autopay()'] loop
    execute format('revoke all on function %s from public, anon, authenticated', f);
    if exists (select 1 from pg_roles where rolname = 'service_role') then
      execute format('grant execute on function %s to service_role', f);
    end if;
  end loop;
  foreach f in array array[
    'public.guardian_self_booking_view(uuid)', 'public.guardian_self_booking_set(uuid, boolean)',
    'public.player_self_booking_admin_set(uuid, uuid, boolean, text, date, boolean)'] loop
    execute format('revoke all on function %s from public, anon', f);
    if exists (select 1 from pg_roles where rolname = 'authenticated') then
      execute format('grant execute on function %s to authenticated', f);
    end if;
    if exists (select 1 from pg_roles where rolname = 'service_role') then
      execute format('grant execute on function %s to service_role', f);
    end if;
  end loop;
end $$;
