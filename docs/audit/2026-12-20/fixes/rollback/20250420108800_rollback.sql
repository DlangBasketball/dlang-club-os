-- Rollback for 20250420108800_harden_captured_objects.sql (SEC-03 hardening).
-- Restores grants, policies, triggers and function bodies EXACTLY as captured
-- from production in 20250420108400_capture_prod_drift.sql (2026-12-22).
-- Transaction-free: run it inside one transaction (`psql -1 -f`, or
-- begin; set local lock_timeout = '5s'; \i this file; commit;).
-- No data is touched (audit rows written while the hardening was live stay).

-- 6. my_*_ids() helpers: anon EXECUTE back, the 99 policies back TO public.
grant execute on function public.my_coach_program_ids()      to anon;
grant execute on function public.my_coach_team_ids()         to anon;
grant execute on function public.my_coached_athlete_ids()    to anon;
grant execute on function public.my_guarded_athlete_ids()    to anon;
grant execute on function public.my_guarded_family_ids()     to anon;
grant execute on function public.my_guardian_program_ids()   to anon;
grant execute on function public.my_guardian_team_ids()      to anon;
grant execute on function public.my_linked_athlete_ids(text) to anon;
grant execute on function public.my_readable_event_ids()     to anon;
grant execute on function public.my_viewer_session_ids()     to anon;
do $$
declare r record;
begin
  for r in
    select * from (values
    ('ai_assistant_addons',               'ai_assistant_addons_select'),
    ('applied_discounts',                 'applied_discounts_select'),
    ('athlete_guardian_links',            'athlete_guardian_links_select'),
    ('athlete_link_invitations',          'athlete_link_invitations_select'),
    ('athlete_medical',                   'medical_guardian_write'),
    ('athlete_training_profiles',         'atp_insert'),
    ('athlete_training_profiles',         'atp_select'),
    ('athlete_training_profiles',         'atp_update'),
    ('athletes',                          'athletes_guardian_write'),
    ('athletes',                          'athletes_link_select'),
    ('athletes',                          'athletes_select'),
    ('attendance_correction_requests',    'attendance_correction_requests_select'),
    ('attendance_sessions',               'att_sessions_select'),
    ('autopay_charges',                   'autopay_charges_select'),
    ('autopay_mandates',                  'autopay_mandates_select'),
    ('carpool_offers',                    'carpool_offers_insert'),
    ('carpool_requests',                  'carpool_requests_insert'),
    ('club_approval_requests',            'club_approval_requests_select'),
    ('consent_acceptances',               'consent_acc_insert'),
    ('consent_acceptances',               'consent_acc_select'),
    ('contracts',                         'contracts_select'),
    ('deletion_requests',                 'deletion_requests_insert'),
    ('deletion_requests',                 'deletion_requests_select'),
    ('documents',                         'documents_select'),
    ('documents',                         'documents_write'),
    ('evaluations',                       'evaluations_delete'),
    ('evaluations',                       'evaluations_insert'),
    ('evaluations',                       'evaluations_select'),
    ('evaluations',                       'evaluations_update'),
    ('event_athlete_stats',               'event_athlete_stats_select'),
    ('event_rsvps',                       'event_rsvps_guardian_insert'),
    ('event_rsvps',                       'event_rsvps_guardian_update'),
    ('event_rsvps',                       'event_rsvps_player_insert'),
    ('event_rsvps',                       'event_rsvps_player_update'),
    ('event_rsvps',                       'event_rsvps_select'),
    ('events',                            'events_select'),
    ('events',                            'events_write'),
    ('families',                          'families_guardian_update'),
    ('families',                          'families_select'),
    ('family_consent_events',             'family_consent_events_insert'),
    ('family_consent_events',             'family_consent_events_select'),
    ('family_credit_entries',             'family_credit_select'),
    ('family_members',                    'family_members_select'),
    ('form_submissions',                  'form_submissions_insert'),
    ('form_submissions',                  'form_submissions_select'),
    ('game_results',                      'game_results_select'),
    ('invoice_adjustments',               'invoice_adjustments_select'),
    ('invoice_items',                     'invoice_items_select'),
    ('invoices',                          'invoices_select'),
    ('kit_assignments',                   'kit_assignments_select'),
    ('member_cards',                      'member_cards_select'),
    ('membership_payers',                 'membership_payers_select'),
    ('memberships',                       'memberships_select'),
    ('nutrition_plan_assignments',        'npa_delete'),
    ('nutrition_plan_assignments',        'npa_insert'),
    ('nutrition_plan_assignments',        'npa_select'),
    ('nutrition_plan_assignments',        'npa_update'),
    ('nutrition_plans',                   'nutrition_plans_insert'),
    ('nutrition_plans',                   'nutrition_plans_update'),
    ('payment_plan_installments',         'payment_plan_installments_select'),
    ('payment_plans',                     'payment_plans_select'),
    ('payments',                          'payments_select'),
    ('player_season_reviews',             'player_season_reviews_select'),
    ('program_applications',              'program_applications_select'),
    ('program_sessions',                  'program_sessions_select'),
    ('recurring_plan_pauses',             'recurring_plan_pauses_select'),
    ('refund_requests',                   'refund_requests_select'),
    ('registration_answers',              'registration_answers_select'),
    ('registrations',                     'registrations_guardian_cancel'),
    ('registrations',                     'registrations_guardian_insert'),
    ('registrations',                     'registrations_select'),
    ('shop_order_items',                  'shop_order_items_select'),
    ('shop_orders',                       'shop_orders_select'),
    ('team_absence_reports',              'team_absence_reports_select'),
    ('team_coaches',                      'team_coaches_select'),
    ('team_membership_periods',           'team_membership_periods_select'),
    ('team_memberships',                  'team_memberships_select'),
    ('team_memberships',                  'team_memberships_write'),
    ('teams',                             'teams_select'),
    ('training_bookings',                 'bookings_guardian_insert'),
    ('training_bookings',                 'bookings_select'),
    ('training_bookings',                 'bookings_write'),
    ('training_credits',                  'credits_select'),
    ('training_package_purchases',        'tpp_select'),
    ('training_plan_assignments',         'tpa_delete'),
    ('training_plan_assignments',         'tpa_insert'),
    ('training_plan_assignments',         'tpa_select'),
    ('training_plan_assignments',         'tpa_update'),
    ('training_plan_completions',         'tpc_delete'),
    ('training_plan_completions',         'tpc_insert'),
    ('training_plan_completions',         'tpc_select'),
    ('training_plan_completions',         'tpc_update'),
    ('training_sessions',                 'training_sessions_select'),
    ('waitlist_entries',                  'waitlist_entries_insert'),
    ('waitlist_entries',                  'waitlist_entries_select'),
    ('wellness_checkins',                 'wellness_delete'),
    ('wellness_checkins',                 'wellness_insert'),
    ('wellness_checkins',                 'wellness_select'),
    ('wellness_checkins',                 'wellness_update')
    ) as v(tbl, pol)
  loop
    if exists (select 1 from pg_policies where schemaname = 'public' and tablename = r.tbl and policyname = r.pol) then
      execute format('alter policy %I on public.%I to public', r.pol, r.tbl);
    end if;
  end loop;
end $$;

-- 5. Trigger function grants as captured.
grant execute on function public.member_offers_check_program() to authenticated;

-- 4. Org-setting lookups callable by authenticated again; production bodies.
grant execute on function public.player_min_ride_age(uuid) to authenticated;
grant execute on function public.player_self_booking_min_age(uuid) to authenticated;
-- growth_notes_shared(p_athlete uuid)
CREATE OR REPLACE FUNCTION public.growth_notes_shared(p_athlete uuid)
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select coalesce((select a.share_self_eval or public.growth_age(a.dob, current_date) < 15
                     from public.athletes a where a.id = p_athlete), false);
$function$;
-- ride_on_roster(p_team uuid, p_athlete uuid)
CREATE OR REPLACE FUNCTION public.ride_on_roster(p_team uuid, p_athlete uuid)
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select exists (select 1 from public.team_memberships
                  where team_id = p_team and athlete_id = p_athlete and status <> 'inactive');
$function$;

-- 7. player_self_join without the rate limit (production body).
CREATE OR REPLACE FUNCTION public.player_self_join(p_org_slug text, p_payload jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_me     uuid := auth.uid();
  v_org    uuid;
  v_cur    uuid;
  v_first  text := btrim(coalesce(p_payload->>'first_name', ''));
  v_last   text := btrim(coalesce(p_payload->>'last_name', ''));
  v_gender text := lower(nullif(btrim(coalesce(p_payload->>'gender', '')), ''));
  v_gname  text := btrim(coalesce(p_payload->>'guardian_name', ''));
  v_gemail citext := nullif(lower(btrim(coalesce(p_payload->>'guardian_email', ''))), '');
  v_gphone text := nullif(btrim(coalesce(p_payload->>'guardian_phone', '')), '');
  v_dob    date;
  v_age    int;
  v_ath    uuid;
  v_fam    uuid;
  v_req    uuid;
begin
  if v_me is null then raise exception 'NOT_AUTHENTICATED' using errcode = '42501'; end if;
  v_org := public.gc_org_from_slug(p_org_slug);
  if v_org is null then raise exception 'CLUB_NOT_FOUND' using errcode = 'P0002'; end if;

  -- Already this club's player: reuse the record (idempotent).
  select a.id into v_ath from public.athletes a
   where a.org_id = v_org and a.player_profile_id = v_me and a.archived_at is null limit 1;

  if v_ath is null then
    -- Parents and staff book through their own app, never as a self-booking player.
    if exists (select 1 from public.family_members fm join public.families f on f.id = fm.family_id
                where fm.profile_id = v_me and f.org_id = v_org)
       or exists (select 1 from public.staff_roles where profile_id = v_me and org_id = v_org) then
      raise exception 'ADULT_ACCOUNT' using errcode = 'P0001';
    end if;
    select org_id into v_cur from public.profiles where id = v_me;
    if v_cur is not null and v_cur <> v_org then raise exception 'OTHER_CLUB' using errcode = 'P0001'; end if;

    if length(v_first) = 0 or length(v_first) > 80 or length(v_last) = 0 or length(v_last) > 80 then
      raise exception 'NAME_REQUIRED' using errcode = 'P0001';
    end if;
    v_dob := public.participant_read_dob(p_payload, v_org);
    v_age := extract(year from age(public.ta_today(v_org), v_dob))::int;
    if v_age < public.player_self_booking_min_age(v_org) then raise exception 'TOO_YOUNG' using errcode = 'P0001'; end if;
    if v_age >= 18 then raise exception 'ADULT_AGE' using errcode = 'P0001'; end if;
    if v_gender is null or v_gender not in ('male', 'female') then raise exception 'INVALID_SEX' using errcode = 'P0001'; end if;

    -- A child already known to the club is never claimed by a self sign-up
    -- (the parent sets up the phone from their app instead).
    if exists (select 1 from public.participant_matches(v_org, v_first, v_last, v_dob, v_me)) then
      raise exception 'ALREADY_IN_CLUB' using errcode = 'P0001';
    end if;
  end if;

  if length(v_gname) = 0 or length(v_gname) > 140 then raise exception 'GUARDIAN_NAME_REQUIRED' using errcode = 'P0001'; end if;
  if v_gemail is null or length(v_gemail) > 254 or v_gemail !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' then
    raise exception 'GUARDIAN_EMAIL_REQUIRED' using errcode = 'P0001';
  end if;
  if v_gphone is not null and length(v_gphone) > 40 then raise exception 'TOO_LONG' using errcode = 'P0001'; end if;
  if v_gemail = public.gc_auth_email() or v_gemail = (select email from public.profiles where id = v_me) then
    raise exception 'GUARDIAN_IS_BOOKER' using errcode = 'P0001';
  end if;

  if v_ath is null then
    update public.profiles set org_id = v_org where id = v_me and org_id is null;
    -- Holding guest family with NO members until the guardian consents.
    insert into public.families (org_id, name, contact_name, contact_email, phone, membership_status)
    values (v_org, left(v_gname, 120), v_gname, v_gemail, v_gphone, 'guest')
    returning id into v_fam;
    insert into public.athletes (org_id, family_id, first_name, last_name, dob, gender, status)
    values (v_org, v_fam, v_first, v_last, v_dob, v_gender, 'active')
    returning id into v_ath;
    if not public.ta_link_player(v_ath, v_me, v_org) then raise exception 'LINK_FAILED' using errcode = 'P0001'; end if;
    insert into public.participant_bookers (org_id, athlete_id, profile_id, scope, relation, display_name, display_dob)
    values (v_org, v_ath, v_me, 'status_only', 'self', left(v_first || ' ' || v_last, 170), v_dob)
    on conflict (athlete_id, profile_id) do update set relation = 'self';
  elsif not exists (select 1 from public.participant_bookers where athlete_id = v_ath and profile_id = v_me) then
    -- A player linked by their parent (QR) books for themselves: the guardian still consents per booking.
    insert into public.participant_bookers (org_id, athlete_id, profile_id, scope, relation, display_name, display_dob)
    select v_org, a.id, v_me, 'status_only', 'self', left(a.first_name || ' ' || a.last_name, 170), a.dob
      from public.athletes a where a.id = v_ath
    on conflict (athlete_id, profile_id) do nothing;
  end if;

  perform public.gc_expire_due(null);
  select id into v_req from public.guardian_consent_requests
   where org_id = v_org and athlete_id = v_ath and booker_profile_id = v_me and status = 'pending';
  if v_req is null then
    insert into public.guardian_consent_requests
      (org_id, athlete_id, booker_profile_id, guardian_name, guardian_email, guardian_phone, relation, existing_child)
    -- A player whose family already has guardians (set up by QR): the request goes to them.
    values (v_org, v_ath, v_me, v_gname, v_gemail, v_gphone, 'self',
            exists (select 1 from public.family_members fm join public.athletes a on a.family_id = fm.family_id where a.id = v_ath))
    returning id into v_req;
  else
    update public.guardian_consent_requests
       set guardian_name = v_gname, guardian_email = v_gemail, guardian_phone = v_gphone
     where id = v_req and token_hash is null;
  end if;

  insert into public.audit_logs (org_id, actor_id, action, target_table, target_id, new_data)
  values (v_org, v_me, 'participant.self_join', 'athletes', v_ath, jsonb_build_object('consent_request_id', v_req));

  return jsonb_build_object('ok', true, 'athlete_id', v_ath, 'consent_request_id', v_req);
end $function$;

-- 3. Audit triggers off; redaction list as in 20250420107900.
drop trigger if exists trg_audit_growth_notes    on public.growth_notes;
drop trigger if exists trg_audit_growth_months   on public.growth_months;
drop trigger if exists trg_audit_session_pulses  on public.session_pulses;
drop trigger if exists trg_audit_player_badges   on public.player_badges;
drop trigger if exists trg_audit_problem_reports on public.problem_reports;
create or replace function public.audit_sensitive_columns(p_table text)
returns text[]
language sql
immutable
set search_path = public
as $$
  select case p_table
    when 'athlete_medical'  then array['allergies','conditions','medications','insurance',
                                       'emergency_contact_name','emergency_contact_phone','notes']
    when 'athlete_medical_submissions' then array['allergies','conditions','notes',
                                       'emergency_contact_name','emergency_contact_phone']
    when 'registrations'    then array['notes','cancellation_reason']
    when 'billing_entities' then array['iban','qr_iban']
    when 'invoices'         then array['billing_entity_snapshot']
    else array[]::text[]
  end;
$$;

-- 2. Restrictive policies off.
do $$
declare t text;
begin
  foreach t in array array[
    'attendance_sheet_reminders', 'growth_months', 'growth_notes', 'member_offers', 'player_badges',
    'problem_reports', 'ride_passengers', 'ride_vehicles', 'session_pulses', 'skill_tags'
  ] loop
    execute format('drop policy if exists platform_tenant_isolation on public.%I', t);
    execute format('drop policy if exists platform_suspension_guard on public.%I', t);
  end loop;
end $$;

-- 1. Table grants as captured (20250420108400 section 3d, verbatim).
revoke select, insert, update, delete, truncate, references, trigger on table public.attendance_sheet_reminders from public;
revoke select, insert, update, delete, truncate, references, trigger on table public.attendance_sheet_reminders from anon;
grant select, insert, update, delete, truncate, references, trigger on table public.attendance_sheet_reminders to authenticated;
grant select, insert, update, delete, truncate, references, trigger on table public.attendance_sheet_reminders to service_role;
revoke select, insert, update, delete, truncate, references, trigger on table public.growth_months from public;
grant select, insert, update, delete, truncate, references, trigger on table public.growth_months to anon;
grant select, insert, update, delete, truncate, references, trigger on table public.growth_months to authenticated;
grant select, insert, update, delete, truncate, references, trigger on table public.growth_months to service_role;
revoke select, insert, update, delete, truncate, references, trigger on table public.growth_notes from public;
grant select, insert, update, delete, truncate, references, trigger on table public.growth_notes to anon;
grant select, insert, update, delete, truncate, references, trigger on table public.growth_notes to authenticated;
grant select, insert, update, delete, truncate, references, trigger on table public.growth_notes to service_role;
revoke select, insert, update, delete, truncate, references, trigger on table public.member_offers from public;
revoke select, insert, update, delete, truncate, references, trigger on table public.member_offers from anon;
grant select, insert, update, delete, truncate, references, trigger on table public.member_offers to authenticated;
grant select, insert, update, delete, truncate, references, trigger on table public.member_offers to service_role;
revoke select, insert, update, delete, truncate, references, trigger on table public.player_badges from public;
grant select, insert, update, delete, truncate, references, trigger on table public.player_badges to anon;
grant select, insert, update, delete, truncate, references, trigger on table public.player_badges to authenticated;
grant select, insert, update, delete, truncate, references, trigger on table public.player_badges to service_role;
revoke select, insert, update, delete, truncate, references, trigger on table public.problem_reports from public;
grant select, insert, update, delete, truncate, references, trigger on table public.problem_reports to anon;
grant select, insert, update, delete, truncate, references, trigger on table public.problem_reports to authenticated;
grant select, insert, update, delete, truncate, references, trigger on table public.problem_reports to service_role;
revoke select, insert, update, delete, truncate, references, trigger on table public.ride_passengers from public;
revoke insert, update, delete, truncate on table public.ride_passengers from anon;
grant select, references, trigger on table public.ride_passengers to anon;
revoke insert, update, delete, truncate on table public.ride_passengers from authenticated;
grant select, references, trigger on table public.ride_passengers to authenticated;
grant select, insert, update, delete, truncate, references, trigger on table public.ride_passengers to service_role;
revoke select, insert, update, delete, truncate, references, trigger on table public.ride_vehicles from public;
revoke insert, update, delete, truncate on table public.ride_vehicles from anon;
grant select, references, trigger on table public.ride_vehicles to anon;
revoke insert, update, delete, truncate on table public.ride_vehicles from authenticated;
grant select, references, trigger on table public.ride_vehicles to authenticated;
grant select, insert, update, delete, truncate, references, trigger on table public.ride_vehicles to service_role;
revoke select, insert, update, delete, truncate, references, trigger on table public.session_pulses from public;
grant select, insert, update, delete, truncate, references, trigger on table public.session_pulses to anon;
grant select, insert, update, delete, truncate, references, trigger on table public.session_pulses to authenticated;
grant select, insert, update, delete, truncate, references, trigger on table public.session_pulses to service_role;
revoke select, insert, update, delete, truncate, references, trigger on table public.skill_tags from public;
grant select, insert, update, delete, truncate, references, trigger on table public.skill_tags to anon;
grant select, insert, update, delete, truncate, references, trigger on table public.skill_tags to authenticated;
grant select, insert, update, delete, truncate, references, trigger on table public.skill_tags to service_role;
