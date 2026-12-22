-- ROLLBACK of supabase/migrations/20250420109910_player_self_booking_fixes.sql
-- (security fixes of 109900: off first / DOB edits, no_guardian, carried off,
-- guardian-copy outbox, invoice total, consent version, autopay refusal).
-- Run with psql -1 -f (one transaction). Restores the 109900 bodies of the
-- functions 109910 redefined (generated with pg_get_functiondef from a
-- database built up to 109900) and drops everything 109910 added.
--
-- BEFORE running: deploy the app build WITHOUT the 109910 code (the outbox
-- sender calls player_self_booked_notices_due / _settle, dropped below).
-- WARNING: this re-opens the findings B1, B2, S1-S3 of the review (a DOB edit
-- undoes an off, self-joined children self-book, the guardian copy is
-- fire-and-forget again). Prefer a forward fix.
-- KEPT on purpose: player_self_booking_permissions rows (off_dob column
-- dropped), audit_logs rows. LOST: unsent guardian copies in the outbox.

drop trigger if exists trg_player_self_booked_enqueue on public.guardian_consent_requests;
drop trigger if exists trg_athletes_player_dob_guard on public.athletes;
drop trigger if exists trg_player_self_booking_off_dob on public.player_self_booking_permissions;
drop trigger if exists trg_payment_plan_installments_no_player_autopay on public.payment_plan_installments;
drop table if exists public.player_self_booked_notices;
drop function if exists public.player_self_booked_enqueue();
drop function if exists public.player_self_booked_notices_guard();
drop function if exists public.player_self_booked_notices_due(integer);
drop function if exists public.player_self_booked_notice_settle(uuid, timestamptz, boolean, text);
drop function if exists public.athletes_player_dob_guard();
drop function if exists public.player_self_booking_off_dob();
drop function if exists public.payment_plan_installments_no_player_autopay();

-- 109900 bodies.
CREATE OR REPLACE FUNCTION public.player_self_booking_state(p_athlete uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare a public.athletes%rowtype; p public.player_self_booking_permissions%rowtype;
        v_age int; v_min int; v_floor int; v_allowed boolean; v_reason text; v_default boolean; v_cur text;
begin
  select * into a from public.athletes where id = p_athlete;
  if not found then return null; end if;
  v_age := public.player_age_on(a.dob, public.ta_today(a.org_id));
  v_min := public.player_selfpay_min_age(a.org_id);
  v_floor := public.player_approval_age_floor(a.org_id);
  v_cur := upper(public.org_currency(a.org_id));
  select * into p from public.player_self_booking_permissions where athlete_id = p_athlete;
  v_default := coalesce(v_age >= v_min, false);
  if coalesce(v_age >= 18, false) then
    v_allowed := true; v_reason := 'adult';
  elsif not public.player_self_booking_enabled(a.org_id) then
    v_allowed := false; v_reason := 'club_off';
  elsif v_age is null or v_age < v_floor then
    v_allowed := false; v_reason := 'below_floor';
  elsif p.allowed is not null then
    v_allowed := p.allowed; v_reason := case when p.allowed then 'guardian_on' else 'guardian_off' end;
  else
    v_allowed := v_default; v_reason := case when v_default then 'default_on' else 'default_off' end;
  end if;
  return jsonb_build_object(
    'athlete_id', a.id, 'allowed', v_allowed, 'reason', v_reason, 'adult', coalesce(v_age >= 18, false),
    'age', v_age, 'min_age', v_min, 'legal_floor', v_floor, 'club_enabled', public.player_self_booking_enabled(a.org_id),
    'default_allowed', v_default, 'explicit', p.allowed is not null, 'off_by', p.off_by, 'off_at', p.off_at,
    'set_by', p.set_by, 'set_at', p.set_at, 'set_via', p.set_via,
    'monthly_limit', p.monthly_limit, 'limit_currency', coalesce(p.limit_currency, v_cur), 'limit_set_by', p.limit_set_by,
    'currency', v_cur, 'spent_this_month', public.player_self_booking_spent(a.id, coalesce(p.limit_currency, v_cur)));
end $function$

;

CREATE OR REPLACE FUNCTION public.player_consents_on_file(p_athlete uuid, p_forms jsonb)
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select not exists (
    select 1 from jsonb_array_elements(coalesce(p_forms, '[]'::jsonb)) f
     where coalesce((f->>'required')::boolean, false)
       and not coalesce((
         select ca.status::text = 'accepted'
           from public.consent_acceptances ca
          where ca.athlete_id = p_athlete and ca.consent_form_id = (f->>'id')::uuid
          order by ca.accepted_at desc, ca.created_at desc limit 1), false));
$function$

;

CREATE OR REPLACE FUNCTION public.guardian_self_booking_view(p_athlete uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_me uuid := auth.uid(); v_org uuid := public.current_org_id(); a public.athletes%rowtype; st jsonb;
        v_staff boolean;
begin
  if v_me is null or v_org is null then raise exception 'NOT_AUTHENTICATED' using errcode = '42501'; end if;
  select * into a from public.athletes where id = p_athlete and org_id = v_org;
  if not found then raise exception 'NOT_FOUND' using errcode = 'P0002'; end if;
  v_staff := public.player_admin_can_manage(p_athlete);
  if not public.player_is_guardian(p_athlete, v_me) and not v_staff then raise exception 'NOT_FOUND' using errcode = 'P0002'; end if;
  st := public.player_self_booking_state(p_athlete);
  return jsonb_build_object(
    'athlete_id', a.id, 'first_name', a.first_name,
    'allowed', st->'allowed', 'reason', st->'reason', 'adult', st->'adult', 'min_age', st->'min_age',
    'legal_floor', st->'legal_floor', 'club_enabled', st->'club_enabled', 'default_allowed', st->'default_allowed',
    'explicit', st->'explicit', 'set_at', st->'set_at', 'set_via', st->'set_via',
    'off_by_me', (st->>'off_by') is not null and (st->>'off_by')::uuid = v_me,
    'locked_by_other', (st->>'off_by') is not null and (st->>'off_by')::uuid <> v_me,
    'off_by_name', case when v_staff and (st->>'off_by') is not null
                        then (select full_name from public.profiles where id = (st->>'off_by')::uuid) end,
    'off_by_id', case when v_staff then st->'off_by' end,
    'can_turn_on', not (st->>'allowed')::boolean and not (st->>'adult')::boolean and (st->>'club_enabled')::boolean
                   and (st->>'reason') <> 'below_floor'
                   and ((st->>'off_by') is null or (st->>'off_by')::uuid = v_me),
    'can_turn_off', (st->>'allowed')::boolean and not (st->>'adult')::boolean,
    'monthly_limit', st->'monthly_limit', 'currency', st->'limit_currency',
    'limit_locked_by_other', (st->>'limit_set_by') is not null and (st->>'limit_set_by')::uuid <> v_me,
    'spent_this_month', st->'spent_this_month');
end $function$

;

CREATE OR REPLACE FUNCTION public.guardian_self_booking_set(p_athlete uuid, p_allowed boolean)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_me uuid := auth.uid(); v_org uuid := public.current_org_id(); a public.athletes%rowtype;
        p public.player_self_booking_permissions%rowtype; st jsonb; v_off uuid;
begin
  if v_me is null or v_org is null then raise exception 'NOT_AUTHENTICATED' using errcode = '42501'; end if;
  select * into a from public.athletes where id = p_athlete and org_id = v_org for update;
  if not found then raise exception 'NOT_FOUND' using errcode = 'P0002'; end if;
  if not public.player_is_guardian(p_athlete, v_me) then raise exception 'NOT_GUARDIAN' using errcode = '42501'; end if;
  if not public.player_portal_on(v_org) then raise exception 'FEATURE_OFF' using errcode = 'P0001'; end if;
  if p_allowed is null then raise exception 'INVALID_INPUT' using errcode = 'P0001'; end if;
  st := public.player_self_booking_state(p_athlete);
  if (st->>'adult')::boolean then raise exception 'NOT_APPLICABLE' using errcode = 'P0001'; end if;
  select * into p from public.player_self_booking_permissions where athlete_id = p_athlete for update;
  if p_allowed then
    if not (st->>'club_enabled')::boolean then raise exception 'SELF_BOOKING_OFF' using errcode = 'P0001'; end if;
    if (st->>'reason') = 'below_floor' then raise exception 'BELOW_LEGAL_AGE' using errcode = 'P0001'; end if;
    -- Most protective wins: only the guardian who switched it off.
    if p.off_by is not null and p.off_by <> v_me then raise exception 'SELF_BOOKING_OFF_BY_OTHER' using errcode = 'P0001'; end if;
    v_off := null;
  else
    -- Already off by someone: that guardian keeps the lock.
    v_off := case when p.allowed is false and p.off_by is not null then p.off_by else v_me end;
  end if;
  if p.id is not null and p.allowed is not distinct from p_allowed and p.off_by is not distinct from v_off then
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
                          jsonb_build_object('guardian_profile_id', v_me, 'via', 'guardian', 'previous', st->'reason'));
  return public.guardian_self_booking_view(p_athlete);
exception when others then
  perform set_config('app.player_selfbook_ok', '', true);
  raise;
end $function$

;

CREATE OR REPLACE FUNCTION public.player_self_booking_admin_set(p_athlete uuid, p_guardian uuid, p_allowed boolean, p_channel text, p_confirmed_on date, p_confirmed boolean)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_me uuid := auth.uid(); v_org uuid := public.current_org_id(); a public.athletes%rowtype;
        p public.player_self_booking_permissions%rowtype; st jsonb; v_today date; v_off uuid;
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
  if (st->>'adult')::boolean then raise exception 'NOT_APPLICABLE' using errcode = 'P0001'; end if;
  if not public.player_is_guardian(p_athlete, p_guardian) then raise exception 'GUARDIAN_MISMATCH' using errcode = 'P0001'; end if;
  if public.player_is_club_staff(v_org, p_guardian) then raise exception 'GUARDIAN_IS_STAFF' using errcode = 'P0001'; end if;
  if not exists (select 1 from public.family_members fm
                  where fm.family_id = a.family_id and fm.profile_id = p_guardian
                    and fm.created_at <= now() - interval '24 hours') then
    raise exception 'GUARDIAN_TOO_NEW' using errcode = 'P0001';
  end if;
  select * into p from public.player_self_booking_permissions where athlete_id = p_athlete for update;
  if p_allowed then
    if not (st->>'club_enabled')::boolean then raise exception 'SELF_BOOKING_OFF' using errcode = 'P0001'; end if;
    if (st->>'reason') = 'below_floor' then raise exception 'BELOW_LEGAL_AGE' using errcode = 'P0001'; end if;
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
                                             'channel', p_channel, 'confirmed_on', p_confirmed_on, 'previous', st->'reason'));
  return public.guardian_self_booking_view(p_athlete);
exception when others then
  perform set_config('app.player_selfbook_ok', '', true);
  raise;
end $function$

;

CREATE OR REPLACE FUNCTION public.player_invoice_is_own(p_invoice uuid, p_profile uuid, p_athlete uuid)
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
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
                            and c.booker_profile_id = p_profile and c.athlete_id = p_athlete and c.self_booked_at is not null));
$function$

;

CREATE OR REPLACE FUNCTION public.player_self_booked_notice(p_org uuid, p_request uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare c public.guardian_consent_requests%rowtype;
begin
  if not public.is_service_caller() then raise exception 'NOT_AUTHORIZED' using errcode = '42501'; end if;
  select * into c from public.guardian_consent_requests where id = p_request and org_id = p_org and self_booked_at is not null;
  if not found then return null; end if;
  return jsonb_build_object(
    'athlete_id', c.athlete_id,
    'first_name', (select first_name from public.athletes where id = c.athlete_id),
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
end $function$

;

CREATE OR REPLACE FUNCTION public.payment_plans_no_player_autopay()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  if new.autopay and new.invoice_id is not null and exists (
       select 1 from public.guardian_consent_requests c
        where c.org_id = new.org_id and c.self_booked_at is not null and (
              exists (select 1 from public.registrations g where g.invoice_id = new.invoice_id and g.id = any(c.registration_ids))
           or exists (select 1 from public.training_bookings b where b.invoice_id = new.invoice_id and b.id = any(c.booking_ids)))) then
    new.autopay := false;
  end if;
  return new;
end $function$

;

-- Functions used only by the 109910 bodies above (dropped after them).
drop function if exists public.player_self_booking_off(uuid);
drop function if exists public.player_has_established_guardian(uuid);
drop function if exists public.player_invoice_self_booked(uuid);
alter table public.player_self_booking_permissions drop column if exists off_dob;
