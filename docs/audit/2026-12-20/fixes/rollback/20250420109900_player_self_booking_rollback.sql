-- ROLLBACK of supabase/migrations/20250420109900_player_self_booking.sql
-- (player self-booking and self-pay, split approvals, private 1-on-1).
-- Run with psql -1 -f (one transaction). Restores the bodies of the functions
-- 109900 redefined (as in 20250420109890 / 109810 / 106300 / 109800) and drops
-- everything 109900 added.
--
-- BEFORE running:
--   * Deploy the app build WITHOUT the self-booking code first (it calls the
--     functions dropped below).
--   * Two or more PENDING requests of one player for the same child block the
--     old one-pending-request index: the guard below aborts and lists them;
--     withdraw (revoke) the extra ones, then run again.
-- KEPT on purpose:
--   * Self-booked registrations, bookings and their FAMILY invoices (real
--     bookings; the club handles them as any other).
--   * The enum label notification_type 'player_self_booked' (Postgres cannot
--     drop an enum value; unused by the old code).
--   * app_settings keys player_self_booking_enabled / player_selfpay_min_age
--     (ignored by the old code).
--   * audit_logs rows of the permission table and player.self_booking.* actions.
-- LOST: the per-child switch and monthly limit (table dropped); after a
-- rollback every minor's request goes to the guardians again.

do $guard$
declare v text;
begin
  select string_agg(athlete_id || '/' || booker_profile_id || ' x' || n, ', ') into v
    from (select athlete_id, booker_profile_id, count(*) n from public.guardian_consent_requests
           where status = 'pending' group by 1, 2 having count(*) > 1) d;
  if v is not null then
    raise exception 'ROLLBACK BLOCKED: several pending requests per player/child (%). Revoke the extra ones first.', v;
  end if;
end $guard$;

-- 1) New objects
drop trigger if exists trg_payment_plans_no_player_autopay on public.payment_plans;
drop table if exists public.player_self_booking_permissions;
drop function if exists public.guardian_self_booking_limit(uuid,numeric);
drop function if exists public.guardian_self_booking_set(uuid,boolean);
drop function if exists public.guardian_self_booking_view(uuid);
drop function if exists public.payment_plans_no_player_autopay();
drop function if exists public.player_consents_on_file(uuid,jsonb);
drop function if exists public.player_invoice_is_own(uuid,uuid,uuid);
drop function if exists public.player_invoice_open(text);
drop function if exists public.player_invoice_payable(uuid);
drop function if exists public.player_pay_entry(uuid,uuid);
drop function if exists public.player_request_booker(uuid,uuid,public.athletes);
drop function if exists public.player_self_book_outcome(uuid);
drop function if exists public.player_self_book_try(uuid);
drop function if exists public.player_self_booked_notice(uuid,uuid);
drop function if exists public.player_self_booking_admin_set(uuid,uuid,boolean,text,date,boolean);
drop function if exists public.player_self_booking_enabled(uuid);
drop function if exists public.player_self_booking_guard();
drop function if exists public.player_self_booking_spent(uuid,text);
drop function if exists public.player_self_booking_state(uuid);
drop function if exists public.player_self_booking_status();
drop function if exists public.player_selfpay_min_age(uuid);
drop function if exists public.player_training_availability(uuid,date,integer);

-- 2) Restored function bodies (before 109900)
-- gc_open_request(uuid,uuid,uuid)
CREATE OR REPLACE FUNCTION public.gc_open_request(p_org uuid, p_booker uuid, p_athlete uuid)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_id uuid; r public.guardian_consent_requests%rowtype; l public.athlete_guardian_links%rowtype; c record;
begin
  perform public.gc_expire_due(null);
  select id into v_id from public.guardian_consent_requests
   where org_id = p_org and booker_profile_id = p_booker and athlete_id = p_athlete and status = 'pending'
   for update;
  if v_id is not null then return v_id; end if;
  select * into l from public.athlete_guardian_links
   where org_id = p_org and athlete_id = p_athlete and profile_id = p_booker and status = 'active' and can_register;
  if l.id is not null then
    select * into c from public.athlete_family_consent_contact(p_athlete);
    if c.email is null then raise exception 'NO_GUARDIAN_CONTACT' using errcode = 'P0001'; end if;
    insert into public.guardian_consent_requests
      (org_id, athlete_id, booker_profile_id, guardian_name, guardian_email, relation, existing_child)
    values (p_org, p_athlete, p_booker, coalesce(c.name, 'Guardian'), c.email, public.athlete_link_gc_relation(l.relation), true)
    returning id into v_id;
    return v_id;
  end if;
  select * into r from public.guardian_consent_requests
   where org_id = p_org and booker_profile_id = p_booker and athlete_id = p_athlete
   order by created_at desc limit 1;
  if r.id is null then raise exception 'NOT_A_THIRD_PARTY' using errcode = 'P0002'; end if;
  insert into public.guardian_consent_requests
    (org_id, athlete_id, booker_profile_id, guardian_name, guardian_email, guardian_phone, relation, existing_child)
  values (p_org, p_athlete, p_booker, r.guardian_name, r.guardian_email, r.guardian_phone, r.relation, r.existing_child)
  returning id into v_id;
  return v_id;
end $function$
;

-- guardian_requests()
CREATE OR REPLACE FUNCTION public.guardian_requests()
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_org uuid := public.current_org_id(); q record;
begin
  if auth.uid() is null or v_org is null then raise exception 'NOT_AUTHENTICATED' using errcode = '42501'; end if;
  for q in select c.id from public.guardian_consent_requests c
            where c.org_id = v_org and c.status = 'pending' and public.is_guardian_of_athlete(c.athlete_id) loop
    perform public.gc_expire_due(q.id);
  end loop;
  return coalesce((
    select jsonb_agg(jsonb_build_object(
             'consent_request_id', c.id, 'athlete_id', c.athlete_id, 'athlete_first_name', a.first_name,
             'status', c.status, 'created_at', c.created_at, 'expires_at', c.expires_at,
             'items', public.gc_items(c) , 'prices', coalesce((
                select jsonb_agg(jsonb_build_object('id', g.id, 'amount', g.price_amount, 'currency', g.price_currency,
                                                    'invoice_id', g.invoice_id))
                  from public.registrations g where g.id = any(c.registration_ids)), '[]'::jsonb)
                || coalesce((
                select jsonb_agg(jsonb_build_object('id', b.id, 'amount', b.price_chf, 'currency', public.org_currency(c.org_id),
                                                    'invoice_id', b.invoice_id))
                  from public.training_bookings b where b.id = any(c.booking_ids)), '[]'::jsonb),
             'consent_forms', c.consent_forms)
           order by (c.status = 'pending') desc, c.created_at desc)
      from public.guardian_consent_requests c
      join public.athletes a on a.id = c.athlete_id
     where c.org_id = v_org and c.existing_child and public.is_guardian_of_athlete(c.athlete_id)
       and (c.status = 'pending' or c.updated_at > now() - interval '30 days')
       and (cardinality(c.registration_ids) > 0 or cardinality(c.booking_ids) > 0)), '[]'::jsonb);
end $function$
;

-- player_portal_settings()
CREATE OR REPLACE FUNCTION public.player_portal_settings()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_org uuid := public.current_org_id(); q record;
begin
  if v_org is null or not public.is_admin() then raise exception 'NOT_AUTHORIZED' using errcode = '42501'; end if;
  select * into q from public.player_quiet_hours(v_org);
  return jsonb_build_object(
    'feature_enabled', coalesce(public._org_feature_enabled(v_org, 'player_portal'), false),
    'portal_enabled', public.player_setting_bool(v_org, 'player_portal_enabled', false),
    'approval_age', public.player_guardian_approval_age(v_org),
    'approval_age_floor', public.player_approval_age_floor(v_org),
    'requests_enabled', public.player_setting_bool(v_org, 'player_requests_enabled', true),
    'messaging_enabled', public.player_setting_bool(v_org, 'player_messaging_enabled', true),
    'replies_in_channels', public.player_setting_bool(v_org, 'player_replies_in_channels', true),
    'quiet_start', to_char(q.quiet_start, 'HH24:MI'), 'quiet_end', to_char(q.quiet_end, 'HH24:MI'),
    'retention_months', public.player_retention_months(v_org));
end $function$
;

-- player_portal_settings_save(jsonb)
CREATE OR REPLACE FUNCTION public.player_portal_settings_save(p jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_org uuid := public.current_org_id(); v_age integer; v_floor integer; v_ret integer; v_qs text; v_qe text;
begin
  if v_org is null or not public.is_admin() then raise exception 'NOT_AUTHORIZED' using errcode = '42501'; end if;
  v_age := (p->>'approval_age')::integer;
  v_floor := public.player_approval_age_floor(v_org);
  if v_age is null or v_age < v_floor then raise exception 'APPROVAL_AGE_BELOW_FLOOR' using errcode = 'P0001', detail = v_floor::text; end if;
  if v_age > 18 then raise exception 'APPROVAL_AGE_ABOVE_CEILING' using errcode = 'P0001'; end if;
  v_ret := (p->>'retention_months')::integer;
  if v_ret is null or v_ret < 12 or v_ret > 120 then raise exception 'RETENTION_TOO_SHORT' using errcode = 'P0001'; end if;
  v_qs := p->>'quiet_start'; v_qe := p->>'quiet_end';
  if coalesce(v_qs, '') !~ '^([01][0-9]|2[0-3]):[0-5][0-9]$' or coalesce(v_qe, '') !~ '^([01][0-9]|2[0-3]):[0-5][0-9]$' then
    raise exception 'INVALID_QUIET_HOURS' using errcode = 'P0001';
  end if;
  insert into public.app_settings (org_id) values (v_org) on conflict (org_id) do nothing;
  update public.app_settings
     set settings = coalesce(settings, '{}'::jsonb) || jsonb_build_object(
           'player_portal_enabled', case when (p->>'portal_enabled')::boolean then 'true' else 'false' end,
           'player_guardian_approval_age', v_age::text,
           'player_requests_enabled', case when (p->>'requests_enabled')::boolean then 'true' else 'false' end,
           'player_messaging_enabled', case when (p->>'messaging_enabled')::boolean then 'true' else 'false' end,
           'player_replies_in_channels', case when (p->>'replies_in_channels')::boolean then 'true' else 'false' end,
           'player_quiet_start', v_qs, 'player_quiet_end', v_qe,
           'player_message_retention_months', v_ret::text)
   where org_id = v_org;
  perform public.ca_audit(v_org, 'player.settings.save', 'app_settings', v_org, p);
  return public.player_portal_settings();
end $function$
;

-- player_request_camp(jsonb,uuid)
CREATE OR REPLACE FUNCTION public.player_request_camp(p_payload jsonb, p_request_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  a public.athletes%rowtype; v_org uuid := public.current_org_id(); v_me uuid := auth.uid();
  v_ed public.camp_editions%rowtype; v_grp uuid; v_opt public.camp_price_options%rowtype; v_days jsonb; v_res jsonb; v_age int;
begin
  a := public.player_request_guard();
  if p_request_id is null then raise exception 'INVALID_INPUT' using errcode = 'P0001'; end if;
  select * into v_ed from public.camp_editions
   where id = nullif(p_payload->>'edition_id', '')::uuid and org_id = v_org
     and program_id = nullif(p_payload->>'program_id', '')::uuid;
  if not found then raise exception 'NOT_FOUND' using errcode = 'P0002'; end if;
  v_age := public.camp_age_on_start(a.dob, v_ed.starts_on);
  -- Age group: the one given, else the one matching the player's age.
  v_grp := nullif(p_payload->>'age_group_id', '')::uuid;
  if v_grp is null then
    select g.id into v_grp from public.camp_age_groups g
     where g.program_id = v_ed.program_id and g.org_id = v_org and g.is_active
       and (g.min_age is null or v_age >= g.min_age) and (g.max_age is null or v_age <= g.max_age)
     order by g.sort limit 1;
  end if;
  select * into v_opt from public.camp_price_options o
   where o.program_id = v_ed.program_id and o.org_id = v_org and o.is_active and (o.edition_id is null or o.edition_id = v_ed.id)
     and (nullif(p_payload->>'price_option_id', '') is null or o.id = (p_payload->>'price_option_id')::uuid)
   order by o.days_count desc, o.sort limit 1;   -- no option chosen: the whole camp
  if not found then raise exception 'NOT_FOUND' using errcode = 'P0002'; end if;
  v_days := p_payload->'days';
  if v_days is null or jsonb_typeof(v_days) <> 'array' or jsonb_array_length(v_days) = 0 then
    -- No days picked: the whole camp (every weekday). A day-pick option
    -- (fewer days than the camp) needs the player's choice: DAYS_REQUIRED.
    select coalesce(jsonb_agg(d order by d), '[]'::jsonb) into v_days from (
      select to_char(d, 'YYYY-MM-DD') as d from generate_series(v_ed.starts_on, v_ed.ends_on, interval '1 day') d
       where extract(isodow from d) < 6) x;
    if v_opt.days_count is not null and v_opt.days_count < jsonb_array_length(v_days) then
      raise exception 'DAYS_REQUIRED' using errcode = 'P0001';
    end if;
  end if;
  perform public.player_request_prepare(v_org, v_me, a);
  v_res := public.third_party_camp_hold(jsonb_build_object(
             'program_id', v_ed.program_id, 'edition_id', v_ed.id, 'athlete_id', a.id, 'age_group_id', v_grp,
             'price_option_id', v_opt.id, 'days', v_days, 'token_hash', p_payload->>'token_hash'), p_request_id);
  perform public.player_drop_self_payer(v_org, v_me);
  -- Whitelisted (no price).
  return jsonb_build_object('consent_request_id', v_res->>'consent_request_id', 'item_id', v_res->>'registration_id',
                            'expires_at', v_res->>'expires_at', 'replayed', coalesce((v_res->>'replayed')::boolean, false),
                            'age_band', v_res->>'age_band');
end $function$
;

-- player_request_prepare(uuid,uuid,athletes)
CREATE OR REPLACE FUNCTION public.player_request_prepare(p_org uuid, p_me uuid, a athletes)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_req uuid; v_name text; v_email citext; f public.families%rowtype;
begin
  insert into public.participant_bookers (org_id, athlete_id, profile_id, scope, relation, display_name, display_dob)
  values (p_org, a.id, p_me, 'status_only', 'self', left(a.first_name || ' ' || a.last_name, 170), a.dob)
  on conflict (athlete_id, profile_id) do update set relation = 'self';
  perform public.gc_expire_due(null);
  select id into v_req from public.guardian_consent_requests
   where org_id = p_org and athlete_id = a.id and booker_profile_id = p_me and status = 'pending';
  if v_req is not null then return v_req; end if;
  select * into f from public.families where id = a.family_id;
  select pf.full_name, pf.email into v_name, v_email
    from public.family_members fm join public.profiles pf on pf.id = fm.profile_id
   where fm.family_id = a.family_id and pf.is_active and pf.email !~* '\.invalid$'
   order by fm.is_primary desc, fm.created_at limit 1;
  v_email := coalesce(v_email, f.contact_email);
  v_name := coalesce(nullif(btrim(v_name), ''), nullif(btrim(f.contact_name), ''), f.name);
  if v_email is null or v_email !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' then raise exception 'NO_GUARDIAN' using errcode = 'P0001'; end if;
  insert into public.guardian_consent_requests
    (org_id, athlete_id, booker_profile_id, guardian_name, guardian_email, relation, existing_child)
  values (p_org, a.id, p_me, left(v_name, 140), v_email, 'self', true)
  returning id into v_req;
  return v_req;
end $function$
;

-- player_request_training(jsonb,uuid)
CREATE OR REPLACE FUNCTION public.player_request_training(p_payload jsonb, p_request_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare a public.athletes%rowtype; v_org uuid := public.current_org_id(); v_me uuid := auth.uid(); v_res jsonb;
begin
  a := public.player_request_guard();
  if p_request_id is null then raise exception 'INVALID_INPUT' using errcode = 'P0001'; end if;
  perform public.player_request_prepare(v_org, v_me, a);
  v_res := public.third_party_training_request(jsonb_build_object(
             'athlete_id', a.id, 'service_id', p_payload->>'service_id', 'coach_id', p_payload->>'coach_id',
             'session_id', p_payload->>'session_id', 'starts_at', p_payload->>'starts_at',
             'notes', left(p_payload->>'notes', 1000), 'token_hash', p_payload->>'token_hash'), p_request_id);
  -- The family is the default payer (never the player's own payer record).
  perform set_config('app.bk_internal', 'on', true);
  update public.training_bookings set payer_id = null
   where id = (v_res->>'booking_id')::uuid and org_id = v_org and payer_id is not null;
  perform set_config('app.bk_internal', '', true);
  perform public.player_drop_self_payer(v_org, v_me);
  return jsonb_build_object('consent_request_id', v_res->>'consent_request_id', 'item_id', v_res->>'booking_id',
                            'expires_at', v_res->>'expires_at', 'replayed', coalesce((v_res->>'replayed')::boolean, false),
                            'starts_at', v_res->'starts_at', 'ends_at', v_res->'ends_at');
end $function$
;

-- player_requests()
CREATE OR REPLACE FUNCTION public.player_requests()
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_ath uuid := public.current_player_athlete_id(); v_org uuid := public.current_org_id(); q record;
begin
  if v_ath is null then raise exception 'NOT_ACTIVE' using errcode = '42501'; end if;
  for q in select id from public.guardian_consent_requests
            where booker_profile_id = auth.uid() and org_id = v_org and status = 'pending' loop
    perform public.gc_expire_due(q.id);
  end loop;
  return coalesce((
    select jsonb_agg(x order by x->>'created_at' desc) from (
      select jsonb_build_object(
               'consent_request_id', c.id, 'kind', 'camp', 'item_id', g.id,
               'title', p.name || coalesce(' — ' || e.name, ''), 'starts_at', e.starts_on, 'ends_at', e.ends_on,
               'status', case
                 when c.status = 'pending' then 'awaiting_guardian'
                 when c.status = 'declined' then 'declined' when c.status = 'expired' then 'expired'
                 when c.status = 'revoked' or g.status::text = 'cancelled' then 'cancelled'
                 when g.status::text = 'confirmed' then 'confirmed'
                 when g.status::text = 'pending_approval' then 'awaiting_club'
                 when g.invoice_id is not null then 'awaiting_payment'
                 else 'awaiting_club' end,
               'expires_at', case when c.status = 'pending' then c.expires_at end, 'created_at', g.created_at,
               'note', case when c.status = 'declined' then c.decline_note end) x
        from public.guardian_consent_requests c
        join public.registrations g on g.id = any(c.registration_ids) and g.org_id = c.org_id
        join public.programs p on p.id = g.program_id
        left join public.camp_editions e on e.id = g.camp_edition_id
       where c.booker_profile_id = auth.uid() and c.org_id = v_org and c.athlete_id = v_ath and c.relation = 'self'
      union all
      select jsonb_build_object(
               'consent_request_id', c.id, 'kind', 'training', 'item_id', b.id,
               'title', s.name, 'starts_at', b.slot_start, 'ends_at', b.slot_end,
               'status', case
                 when c.status = 'pending' then 'awaiting_guardian'
                 when c.status = 'declined' then 'declined' when c.status = 'expired' then 'expired'
                 when c.status = 'revoked' or b.status::text = 'cancelled' then 'cancelled'
                 when b.status::text in ('booked', 'completed') then 'confirmed'
                 else 'awaiting_club' end,
               'expires_at', case when c.status = 'pending' then c.expires_at end, 'created_at', b.created_at,
               'note', case when c.status = 'declined' then c.decline_note end)
        from public.guardian_consent_requests c
        join public.training_bookings b on b.id = any(c.booking_ids) and b.org_id = c.org_id
        join public.training_services s on s.id = b.service_id
       where c.booker_profile_id = auth.uid() and c.org_id = v_org and c.athlete_id = v_ath and c.relation = 'self'
    ) t), '[]'::jsonb);
end $function$
;

-- player_training_catalog()
CREATE OR REPLACE FUNCTION public.player_training_catalog()
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_ath uuid := public.current_player_athlete_id(); v jsonb;
begin
  if v_ath is null then raise exception 'NOT_ACTIVE' using errcode = '42501'; end if;
  perform public.player_request_guard();
  perform public.player_request_prepare(public.current_org_id(), auth.uid(), (select a from public.athletes a where a.id = v_ath));
  v := public.third_party_training_catalog(v_ath);
  return jsonb_build_object(
    'timezone', v->>'timezone', 'enabled', coalesce((v->>'enabled')::boolean, false),
    'services', coalesce((select jsonb_agg(jsonb_build_object('id', s->>'id', 'name', s->>'name', 'kind', s->>'kind',
                                                              'duration_min', (s->>'duration_min')::int, 'coaches', s->'coaches'))
                            from jsonb_array_elements(coalesce(v->'services', '[]'::jsonb)) s), '[]'::jsonb),
    'slots', coalesce((select jsonb_agg(jsonb_build_object(
                          'service_id', s->>'id', 'service_name', s->>'name', 'kind', s->>'kind',
                          'coach_id', x->>'coach_id', 'coach_name', x->>'coach_name', 'session_id', x->>'session_id',
                          'starts_at', x->>'starts_at', 'ends_at', x->>'ends_at', 'places_left', (x->>'places_left')::int,
                          'location', s->>'venue_name') order by x->>'starts_at')
                         from jsonb_array_elements(coalesce(v->'services', '[]'::jsonb)) s,
                              jsonb_array_elements(coalesce(s->'sessions', '[]'::jsonb)) x), '[]'::jsonb));
end $function$
;

-- 3) Columns and indexes
drop index if exists public.idx_guardian_consent_requests_self_booked;
alter table public.guardian_consent_requests drop constraint if exists guardian_consent_requests_self_booked_chk;
alter table public.guardian_consent_requests drop column if exists self_booked_at;
drop index if exists public.guardian_consent_requests_pending_tp_uidx;
create unique index if not exists guardian_consent_requests_pending_uidx
  on public.guardian_consent_requests(athlete_id, booker_profile_id) where status = 'pending';
