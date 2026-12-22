-- ROLLBACK of supabase/migrations/20250420109920_player_self_booking_fixes_2.sql
-- (re-review: off carried only for same login / exact duplicate / same
-- family; adjustments in the player's invoice check).
-- Run with psql -1 -f (one transaction). Restores the 109910 bodies
-- (generated with pg_get_functiondef from a database built up to 109910).
-- WARNING: re-opens S4 (an unrelated child of another family can be locked,
-- and the admin sees that family's guardian) and N1 (adjustments payable by
-- the player). The app keeps working (off_linked is then always absent).
-- Nothing is dropped: 109920 added no objects.

CREATE OR REPLACE FUNCTION public.player_self_booking_off(p_athlete uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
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
end $function$

;

CREATE OR REPLACE FUNCTION public.player_self_booking_state(p_athlete uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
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
end $function$

;

CREATE OR REPLACE FUNCTION public.guardian_self_booking_view(p_athlete uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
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
                            and c.booker_profile_id = p_profile and c.athlete_id = p_athlete and c.self_booked_at is not null))
    -- N1: nothing else on it (a family line makes it the family's invoice)
    and (select round(coalesce(i.total_chf, 0), 2) from public.invoices i where i.id = p_invoice)
        = round(coalesce((select sum(coalesce(g.price_amount, 0)) from public.registrations g
                           where g.invoice_id = p_invoice and g.status::text <> 'cancelled'), 0)
              + coalesce((select sum(coalesce(b.price_chf, 0)) from public.training_bookings b
                           where b.invoice_id = p_invoice and b.status::text <> 'cancelled'), 0), 2);
$function$

;

