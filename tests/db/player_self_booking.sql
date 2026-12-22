-- ============================================================================
-- Player self-booking suite (migration 20250420109900)
-- Founder decisions 2026-12-22: one decision per request (QA A), private
-- 1-on-1 training (QA B), self-booking and self-pay for camps AND training
-- (same rules), 18+ book as adults.
--
--   S1  Settings: default 13 / on; US floor; save validation; roles.
--   S2  Split approvals: two requests of one player are two decisions
--       (approve one, withdraw the other).
--   S3  Under the minimum age without permission: the request goes to the
--       guardians (place held, no invoice).
--   S4  Permission on (13+ default): camp (whole week + day-pick) and
--       training are booked at once; FAMILY invoice; the player pays only
--       their own self-booked invoices (other family / guardian-approved /
--       other player / other club refused).
--   S5  No automatic charge: no payment, no checkout, no autopay plan, no
--       second invoice, replay-safe.
--   S6  One guardian off: the other cannot turn it on (app or assisted
--       form); only that guardian can; direct writes refused; RLS.
--   S7  Monthly limit: above it the request goes to the guardians; another
--       guardian's limit cannot be raised / removed.
--   S8  1-on-1 availability (times only) and capacity.
--   S9  18+ book as adults; US below the legal floor; missing guardian-only
--       consent holds the place for the guardian; camp capacity.
--   S10 Cross-tenant denial on every new RPC and the new table.
--   R1-R6 (migration 20250420109910, security review of 109900): DOB edit
--       vs. a guardian's off, no established guardian, duplicate + re-link,
--       guardian-copy outbox (adults none; lease / settle; RLS incl.
--       cross-tenant), invoice total, current consent version; S5 autopay
--       is now refused instead of forced off.
--   R7-R8 (migration 20250420109920, re-review): an off never reaches an
--       unrelated child of another family (PoC SR2-5); an off carried from
--       another family is lifted by the child's own guardians, never shows
--       that family's guardian; adjustments make an invoice the family's.
-- SYNTHETIC DATA ONLY. Every assertion prints PASS/FAIL.
-- ============================================================================
\set ON_ERROR_STOP on
set client_min_messages = notice;

create schema sb;
grant usage on schema sb to authenticated, anon, service_role;
create table sb.ctx (k text primary key, v text);
grant all on sb.ctx to authenticated, anon, service_role;

create function sb.ok(p_cond boolean, p_msg text) returns void language plpgsql as $$
begin
  raise notice '%', case when coalesce(p_cond, false) then 'PASS — ' else 'FAIL — ' end || p_msg;
end $$;
create function sb.put(p_k text, p_v text) returns void language sql as $$
  insert into sb.ctx (k, v) values (p_k, p_v) on conflict (k) do update set v = excluded.v;
$$;
create function sb.get(p_k text) returns uuid language sql stable as $$ select v::uuid from sb.ctx where k = p_k $$;
create function sb.run(p uuid, p_sql text, p_role text default null) returns text language plpgsql as $$
declare v_msg text; v_res text;
begin
  begin
    perform set_config('request.jwt.claim.sub', coalesce(p::text, ''), true);
    if p_role = 'svc' then execute 'set local role service_role';
    elsif p is null then execute 'set local role anon';
    else execute 'set local role authenticated'; end if;
    execute p_sql into v_res;
    execute 'reset role';
    perform set_config('request.jwt.claim.sub', '', true);
    return 'OK:' || coalesce(v_res, '<null>');
  exception when others then
    get stacked diagnostics v_msg = message_text;
    execute 'reset role';
    perform set_config('request.jwt.claim.sub', '', true);
    return 'ERR:' || coalesce(v_msg, 'error');
  end;
end $$;
create function sb.j(p_res text) returns jsonb language sql immutable as $$
  select case when p_res like 'OK:%' and p_res <> 'OK:<null>' then substr(p_res, 4)::jsonb end
$$;
create function sb.hash(p_token text) returns text language sql immutable as $$
  select encode(sha256(convert_to(p_token, 'UTF8')), 'hex')
$$;
create function sb.keys(p_request uuid) returns jsonb language sql stable as $$
  select jsonb_build_object('accepted_keys', coalesce(jsonb_agg(f->>'key'), '[]'::jsonb))
    from public.guardian_consent_requests r, jsonb_array_elements(r.consent_forms) f where r.id = p_request
$$;
-- Camp request payload (whole camp unless an option / days are given).
create function sb.camp(p_edition text, p_token text, p_option uuid default null, p_days jsonb default null) returns text language sql stable as $$
  select format('select public.player_request_camp(%L::jsonb, gen_random_uuid())::text',
                jsonb_strip_nulls(jsonb_build_object('program_id', sb.get('CAMP'), 'edition_id', sb.get(p_edition),
                                                     'price_option_id', p_option, 'days', p_days, 'token_hash', sb.hash(p_token))))
$$;
create function sb.pt(p_start timestamptz, p_token text, p_service text default 'SVC') returns text language sql stable as $$
  select format('select public.player_request_training(%L::jsonb, gen_random_uuid())::text',
                jsonb_build_object('service_id', sb.get(p_service), 'coach_id', '00000000-0000-0000-0000-000000000011',
                                   'starts_at', p_start, 'token_hash', sb.hash(p_token)))
$$;
create function sb.slot(p_hour int) returns timestamptz language sql stable as $$
  select ((current_date + 3)::timestamp + make_interval(hours => p_hour)) at time zone 'UTC'
$$;
grant execute on all functions in schema sb to authenticated, anon, service_role;

-- ---------------------------------------------------------------------------
-- Fixtures: seed.sql org A …0001 (admin …f1, finance …f2, coach …f3 / coach
-- …011, Carla …f4 guardian of family …061); org B 10000000-…0002 (US).
-- ---------------------------------------------------------------------------
select sb.put('ORGA', '00000000-0000-0000-0000-000000000001');
select sb.put('ORGB', '10000000-0000-0000-0000-000000000002');
select sb.put('ADMIN', '00000000-0000-0000-0000-0000000000f1');
select sb.put('FIN', '00000000-0000-0000-0000-0000000000f2');
select sb.put('COACH', '00000000-0000-0000-0000-0000000000f3');
select sb.put('CARLA', '00000000-0000-0000-0000-0000000000f4');
select sb.put('FAM', '00000000-0000-0000-0000-000000000061');
select sb.put('G2', '00000000-0000-0000-0000-0000000bb002');
select sb.put('OP', '00000000-0000-0000-0000-0000000bb003');
select sb.put('P14', '00000000-0000-0000-0000-0000000bb014');
select sb.put('P12', '00000000-0000-0000-0000-0000000bb012');
select sb.put('P19', '00000000-0000-0000-0000-0000000bb019');
select sb.put('P15', '00000000-0000-0000-0000-0000000bb015');
select sb.put('BA', '10000000-0000-0000-0000-0000000bb091');
select sb.put('GB', '10000000-0000-0000-0000-0000000bb092');
select sb.put('PB', '10000000-0000-0000-0000-0000000bb093');
select sb.put('PB12', '10000000-0000-0000-0000-0000000bb094');
select sb.put('A14', '00000000-0000-0000-0000-0000000bba14');
select sb.put('A12', '00000000-0000-0000-0000-0000000bba12');
select sb.put('A19', '00000000-0000-0000-0000-0000000bba19');
select sb.put('A15', '00000000-0000-0000-0000-0000000bba15');
select sb.put('AB', '10000000-0000-0000-0000-0000000bbab1');
select sb.put('AB12', '10000000-0000-0000-0000-0000000bbab2');
select sb.put('FB', '10000000-0000-0000-0000-0000000bbfb1');
select sb.put('CAMP', '00000000-0000-0000-0000-0000000bbc01');
select sb.put('ED', '00000000-0000-0000-0000-0000000bbc02');
select sb.put('ED2', '00000000-0000-0000-0000-0000000bbc03');
select sb.put('ED3', '00000000-0000-0000-0000-0000000bbc04');
select sb.put('ED4', '00000000-0000-0000-0000-0000000bbc05');
select sb.put('ED5', '00000000-0000-0000-0000-0000000bbc06');
select sb.put('AG', '00000000-0000-0000-0000-0000000bbc07');
select sb.put('OPT', '00000000-0000-0000-0000-0000000bbc08');
select sb.put('OPT2', '00000000-0000-0000-0000-0000000bbc09');
select sb.put('CAMPB', '10000000-0000-0000-0000-0000000bbc11');
select sb.put('EDB', '10000000-0000-0000-0000-0000000bbc12');
select sb.put('VEN', '00000000-0000-0000-0000-0000000bbd01');
select sb.put('SVC', '00000000-0000-0000-0000-0000000bbd02');
select sb.put('SVCG', '00000000-0000-0000-0000-0000000bbd03');
select sb.put('SVCB', '10000000-0000-0000-0000-0000000bbd04');

insert into auth.users (id, email, email_confirmed_at, raw_user_meta_data) values
  ('00000000-0000-0000-0000-0000000bb002', 'sb-guardian2@example.test', now(), '{"full_name":"Synthetic Guardian Two"}'),
  ('00000000-0000-0000-0000-0000000bb003', 'sb-otherparent@example.test', now(), '{"full_name":"Synthetic Other Parent"}'),
  ('00000000-0000-0000-0000-0000000bb014', 'sb-player14@example.test', now(), '{"full_name":"Synthetic Player Fourteen"}'),
  ('00000000-0000-0000-0000-0000000bb012', 'sb-player12@example.test', now(), '{"full_name":"Synthetic Player Twelve"}'),
  ('00000000-0000-0000-0000-0000000bb019', 'sb-player19@example.test', now(), '{"full_name":"Synthetic Player Nineteen"}'),
  ('00000000-0000-0000-0000-0000000bb015', 'sb-player15@example.test', now(), '{"full_name":"Synthetic Player Fifteen"}'),
  ('10000000-0000-0000-0000-0000000bb091', 'sb-admin-b@example.test', now(), '{"full_name":"Synthetic Admin B"}'),
  ('10000000-0000-0000-0000-0000000bb092', 'sb-guardian-b@example.test', now(), '{"full_name":"Synthetic Guardian B"}'),
  ('10000000-0000-0000-0000-0000000bb093', 'sb-player-b@example.test', now(), '{"full_name":"Synthetic Player B"}'),
  ('10000000-0000-0000-0000-0000000bb094', 'sb-player-b12@example.test', now(), '{"full_name":"Synthetic Player B Twelve"}');
update public.profiles set org_id = sb.get('ORGA')
 where id in (sb.get('G2'), sb.get('OP'), sb.get('P14'), sb.get('P12'), sb.get('P19'), sb.get('P15'));
update public.profiles set org_id = sb.get('ORGB') where id in (sb.get('BA'), sb.get('GB'), sb.get('PB'), sb.get('PB12'));
insert into public.staff_roles (org_id, profile_id, role) values (sb.get('ORGB'), sb.get('BA'), 'admin');
insert into public.families (id, org_id, name, contact_email) values
  (sb.get('FB'), sb.get('ORGB'), 'Synthetic B Family', 'sb-guardian-b@example.test');
insert into public.family_members (family_id, profile_id, relation, is_primary) values
  (sb.get('FAM'), sb.get('G2'), 'guardian', false),
  ('00000000-0000-0000-0000-000000000062', sb.get('OP'), 'guardian', true),
  (sb.get('FB'), sb.get('GB'), 'guardian', true);
update public.family_members set created_at = now() - interval '3 days';
insert into public.athletes (id, org_id, family_id, first_name, last_name, dob, gender, status) values
  (sb.get('A14'), sb.get('ORGA'), sb.get('FAM'), 'Noa', 'Synthetic', current_date - interval '14 years 2 months', 'female', 'active'),
  (sb.get('A12'), sb.get('ORGA'), sb.get('FAM'), 'Kim', 'Synthetic', current_date - interval '12 years 2 months', 'male', 'active'),
  (sb.get('A19'), sb.get('ORGA'), sb.get('FAM'), 'Max', 'Synthetic', current_date - interval '19 years 2 months', 'male', 'active'),
  (sb.get('A15'), sb.get('ORGA'), '00000000-0000-0000-0000-000000000062', 'Eli', 'Synthother', current_date - interval '15 years 2 months', 'male', 'active'),
  (sb.get('AB'), sb.get('ORGB'), sb.get('FB'), 'Bo', 'Synthetic', current_date - interval '14 years 2 months', 'male', 'active'),
  (sb.get('AB12'), sb.get('ORGB'), sb.get('FB'), 'Ivy', 'Synthetic', current_date - interval '12 years 2 months', 'female', 'active');

-- Portal on in both clubs; bookings on in org A.
insert into public.org_feature_grants (org_id, feature_key, kind) values (sb.get('ORGB'), 'player_portal', 'complimentary');
insert into public.app_settings (org_id, settings) values
  (sb.get('ORGA'), '{"player_portal_enabled":"true","bookings_enabled":true}'),
  (sb.get('ORGB'), '{"player_portal_enabled":"true","bookings_enabled":true}')
on conflict (org_id) do update set settings = coalesce(public.app_settings.settings, '{}'::jsonb) || excluded.settings;
update public.organizations set timezone = 'Europe/Zurich' where id = sb.get('ORGA');

do $$ begin
  perform public.ta_link_player(sb.get('A14'), sb.get('P14'), sb.get('ORGA'));
  perform public.ta_link_player(sb.get('A12'), sb.get('P12'), sb.get('ORGA'));
  perform public.ta_link_player(sb.get('A19'), sb.get('P19'), sb.get('ORGA'));
  perform public.ta_link_player(sb.get('A15'), sb.get('P15'), sb.get('ORGA'));
  perform public.ta_link_player(sb.get('AB'), sb.get('PB'), sb.get('ORGB'));
  perform public.ta_link_player(sb.get('AB12'), sb.get('PB12'), sb.get('ORGB'));
end $$;
-- A US under-13 is pending until a guardian approves: approve for the floor test.
update public.player_accounts set status = 'active', approved_at = now() where athlete_id = sb.get('AB12') and status = 'pending';

-- Camps (org A): 5 editions, full week 250 CHF, a 2-day option 120 CHF; ED3 holds 1.
do $$
declare s date := current_date + 40;
begin
  insert into public.programs (id, org_id, slug, name, kind, price_chf, is_public, is_active, status, currency, min_age, max_age)
  values (sb.get('CAMP'), sb.get('ORGA'), 'sb-camp', 'Synthetic Self Camp', 'camp', 0, true, true, 'published', 'CHF', 8, 20);
  insert into public.camp_editions (id, org_id, program_id, name, starts_on, ends_on, capacity, status) values
    (sb.get('ED'),  sb.get('ORGA'), sb.get('CAMP'), 'SW1', s,      s + 6,  10, 'published'),
    (sb.get('ED2'), sb.get('ORGA'), sb.get('CAMP'), 'SW2', s + 7,  s + 13, 10, 'published'),
    (sb.get('ED3'), sb.get('ORGA'), sb.get('CAMP'), 'SW3', s + 14, s + 20, 1,  'published'),
    (sb.get('ED4'), sb.get('ORGA'), sb.get('CAMP'), 'SW4', s + 21, s + 27, 10, 'published'),
    (sb.get('ED5'), sb.get('ORGA'), sb.get('CAMP'), 'SW5', s + 28, s + 34, 10, 'published');
  insert into public.camp_age_groups (id, org_id, program_id, label, min_age, max_age)
  values (sb.get('AG'), sb.get('ORGA'), sb.get('CAMP'), '8-20', 8, 20);
  insert into public.camp_price_options (id, org_id, program_id, edition_id, label, days_count, includes_lunch, price) values
    (sb.get('OPT'),  sb.get('ORGA'), sb.get('CAMP'), null, 'Full week', 5, true, 250),
    (sb.get('OPT2'), sb.get('ORGA'), sb.get('CAMP'), null, 'Two days', 2, false, 120);
  -- org B camp (cross-tenant)
  insert into public.programs (id, org_id, slug, name, kind, price_chf, is_public, is_active, status, currency, min_age, max_age)
  values (sb.get('CAMPB'), sb.get('ORGB'), 'sb-camp-b', 'Synthetic B Camp', 'camp', 0, true, true, 'published', 'USD', 8, 20);
  insert into public.camp_editions (id, org_id, program_id, name, starts_on, ends_on, capacity, status)
  values (sb.get('EDB'), sb.get('ORGB'), sb.get('CAMPB'), 'BW1', s, s + 6, 10, 'published');
end $$;

-- Private 1-on-1 (coach …011, window on d+3 06:00-12:00 UTC) and a group service.
insert into public.venues (id, org_id, name, opening_hours) values
  (sb.get('VEN'), sb.get('ORGA'), 'SB Hall',
   jsonb_build_object('1', '[["06:00","22:00"]]'::jsonb, '2', '[["06:00","22:00"]]'::jsonb, '3', '[["06:00","22:00"]]'::jsonb,
                      '4', '[["06:00","22:00"]]'::jsonb, '5', '[["06:00","22:00"]]'::jsonb, '6', '[["06:00","22:00"]]'::jsonb,
                      '7', '[["06:00","22:00"]]'::jsonb));
insert into public.training_services (id, org_id, slug, name, duration_min, price_chf, kind, session_type, max_participants, currency, venue_id, bookable_by_families) values
  (sb.get('SVC'),  sb.get('ORGA'), 'sb-pt',  'SB Private', 60, 80, 'private', 'individual', 1, 'CHF', sb.get('VEN'), true),
  (sb.get('SVCG'), sb.get('ORGA'), 'sb-grp', 'SB Group',   60, 30, 'group',   'group',      4, 'CHF', sb.get('VEN'), true),
  (sb.get('SVCB'), sb.get('ORGB'), 'sb-pt-b', 'SB B Private', 60, 80, 'private', 'individual', 1, 'USD', null, true);
insert into public.training_service_coaches (org_id, service_id, coach_id) values
  (sb.get('ORGA'), sb.get('SVC'), '00000000-0000-0000-0000-000000000011'),
  (sb.get('ORGA'), sb.get('SVCG'), '00000000-0000-0000-0000-000000000011');
insert into public.coach_availability (org_id, coach_id, starts_at, ends_at, capacity) values
  (sb.get('ORGA'), '00000000-0000-0000-0000-000000000011', sb.slot(6), sb.slot(12), 5);

-- ===========================================================================
-- S1. Settings
-- ===========================================================================
do $$
declare r text;
begin
  perform sb.ok(public.player_selfpay_min_age(sb.get('ORGA')) = 13 and public.player_self_booking_enabled(sb.get('ORGA')),
                'settings: default minimum age 13, self-booking on (existing club, nothing stored)');
  r := sb.run(sb.get('ADMIN'), 'select public.player_portal_settings()::text');
  perform sb.ok(sb.j(r)->>'self_booking_min_age' = '13' and sb.j(r)->>'self_booking_enabled' = 'true', 'settings: admin reads the new keys');
  r := sb.run(sb.get('ADMIN'), $q$select public.player_portal_settings_save('{"approval_age":12,"requests_enabled":true,"messaging_enabled":true,
         "replies_in_channels":true,"quiet_start":"21:00","quiet_end":"07:00","retention_months":24,"portal_enabled":true,
         "self_booking_min_age":15,"self_booking_enabled":true}')::text$q$);
  perform sb.ok(sb.j(r)->>'self_booking_min_age' = '15', 'settings: CH admin saves 15');
  r := sb.run(sb.get('ADMIN'), $q$select public.player_portal_settings_save('{"approval_age":12,"requests_enabled":true,"messaging_enabled":true,
         "replies_in_channels":true,"quiet_start":"21:00","quiet_end":"07:00","retention_months":24,"portal_enabled":true}')::text$q$);
  perform sb.ok(sb.j(r)->>'self_booking_min_age' = '15', 'settings: an older client (no key) keeps the stored value');
  r := sb.run(sb.get('ADMIN'), $q$select public.player_portal_settings_save('{"approval_age":12,"requests_enabled":true,"messaging_enabled":true,
         "replies_in_channels":true,"quiet_start":"21:00","quiet_end":"07:00","retention_months":24,"portal_enabled":true,
         "self_booking_min_age":13}')::text$q$);
  perform sb.ok(sb.j(r)->>'self_booking_min_age' = '13', 'settings: back to 13');
  perform sb.ok(public.player_selfpay_min_age(sb.get('ORGB')) = 13, 'US club: 13');
  insert into public.app_settings (org_id, settings) values (sb.get('ORGB'), '{"player_selfpay_min_age":"10"}')
  on conflict (org_id) do update set settings = public.app_settings.settings || '{"player_selfpay_min_age":"10"}';
  perform sb.ok(public.player_selfpay_min_age(sb.get('ORGB')) = 13, 'US club: a stored 10 is clamped to the legal floor 13');
  perform sb.ok(public.player_self_booking_min_age(sb.get('ORGA')) = 12,
                'the older self sign-up age (player_self_booking_min_age, 108400) is untouched (default 12)');
  r := sb.run(sb.get('BA'), $q$select public.player_portal_settings_save('{"approval_age":13,"requests_enabled":true,"messaging_enabled":true,
         "replies_in_channels":true,"quiet_start":"21:00","quiet_end":"07:00","retention_months":24,"portal_enabled":true,
         "self_booking_min_age":12}')::text$q$);
  perform sb.ok(r like 'ERR:%SELF_BOOKING_AGE_BELOW_FLOOR%', 'settings: US self-booking age below 13 refused');
  perform sb.ok(sb.run(sb.get('COACH'), $q$select public.player_portal_settings_save('{"approval_age":12}')::text$q$) like 'ERR:%NOT_AUTHORIZED%',
                'settings: coach refused');
  perform sb.ok(sb.run(sb.get('CARLA'), 'select public.player_portal_settings()::text') like 'ERR:%NOT_AUTHORIZED%', 'settings: parent refused');
end $$;

-- ===========================================================================
-- S2 + S3. Under the minimum age (12, default off): each request is its own
-- decision; nothing is invoiced before a guardian approves.
-- ===========================================================================
do $$
declare r text; v jsonb; v_c uuid; v_t uuid; v_reg uuid; v_bk uuid;
begin
  r := sb.run(sb.get('P12'), 'select public.player_self_booking_status()::text');
  perform sb.ok(sb.j(r)->>'allowed' = 'false' and sb.j(r)->>'reason' = 'default_off', 'status: 12 below the club minimum -> must ask (' || r || ')');
  r := sb.run(sb.get('P12'), sb.camp('ED', 'k-camp'));
  v := sb.j(r);
  perform sb.ok(v->>'self_booked' = 'false' and v->>'reason' = 'default_off' and v->>'expires_at' is not null,
                'under-age: camp request goes to the guardians (' || left(r, 160) || ')');
  v_c := (v->>'consent_request_id')::uuid; v_reg := (v->>'item_id')::uuid;
  perform sb.ok((select status::text = 'pending' and guardian_consent_status = 'awaiting' and invoice_id is null
                   from public.registrations where id = v_reg), 'under-age: place held, no invoice');
  r := sb.run(sb.get('P12'), sb.pt(sb.slot(8), 'k-pt'));
  v := sb.j(r);
  v_t := (v->>'consent_request_id')::uuid; v_bk := (v->>'item_id')::uuid;
  perform sb.ok(v->>'self_booked' = 'false' and v_t is not null, 'under-age: PT request goes to the guardians (' || left(r, 160) || ')');
  perform sb.ok(v_t <> v_c, 'SPLIT: the PT request is a separate decision from the camp request');
  perform sb.ok((select cardinality(registration_ids) = 1 and cardinality(booking_ids) = 0 from public.guardian_consent_requests where id = v_c)
                and (select cardinality(registration_ids) = 0 and cardinality(booking_ids) = 1 from public.guardian_consent_requests where id = v_t),
                'SPLIT: one item per request');
  r := sb.run(sb.get('CARLA'), 'select public.guardian_requests()::text');
  perform sb.ok((select count(*) from jsonb_array_elements(sb.j(r)) x where (x->>'consent_request_id')::uuid in (v_c, v_t) and x->>'status' = 'pending') = 2,
                'SPLIT: the inbox shows two pending requests');
  -- approve the camp only
  r := sb.run(sb.get('CARLA'), format('select public.guardian_consent_accept_in_app(%L, %L)::text', v_c, sb.keys(v_c)));
  perform sb.ok(sb.j(r)->>'status' = 'accepted' and jsonb_array_length(sb.j(r)->'invoice_ids') = 1, 'SPLIT: the guardian approves the camp alone');
  perform sb.ok((select status = 'pending' from public.guardian_consent_requests where id = v_t)
                and (select guardian_consent_status = 'awaiting' from public.training_bookings where id = v_bk),
                'SPLIT: the PT request is still pending');
  -- the player withdraws the PT request only
  r := sb.run(sb.get('P12'), format('select public.player_request_cancel(%L)::text', v_t));
  perform sb.ok(r like 'OK:%' and (select status = 'revoked' from public.guardian_consent_requests where id = v_t)
                and (select status::text = 'cancelled' from public.training_bookings where id = v_bk), 'SPLIT: withdrawing the PT frees its slot');
  perform sb.ok((select status = 'accepted' from public.guardian_consent_requests where id = v_c)
                and (select invoice_id is not null and status::text = 'pending' from public.registrations where id = v_reg),
                'SPLIT: the approved camp is untouched');
  -- decline is per request too
  r := sb.run(sb.get('P12'), sb.camp('ED2', 'k-camp2'));
  v_c := (sb.j(r)->>'consent_request_id')::uuid;
  r := sb.run(sb.get('P12'), sb.pt(sb.slot(10), 'k-pt2'));
  v_t := (sb.j(r)->>'consent_request_id')::uuid;
  r := sb.run(sb.get('G2'), format('select public.guardian_consent_decline_in_app(%L, %L)::text', v_c, 'Synthetic: not that week'));
  perform sb.ok(r like 'OK:%' and (select status = 'declined' from public.guardian_consent_requests where id = v_c)
                and (select status = 'pending' from public.guardian_consent_requests where id = v_t), 'SPLIT: declining the camp leaves the PT pending');
  perform sb.run(sb.get('P12'), format('select public.player_request_cancel(%L)::text', v_t));
  perform sb.ok(exists (select 1 from pg_indexes where indexname = 'guardian_consent_requests_pending_tp_uidx')
                and not exists (select 1 from pg_indexes where indexname = 'guardian_consent_requests_pending_uidx'),
                'third parties keep one pending request per booker (index scoped to relation <> self)');
  perform sb.ok(sb.run(sb.get('P12'), 'select public.player_training_catalog()::text') like 'OK:%'
                and not exists (select 1 from public.guardian_consent_requests where booker_profile_id = sb.get('P12') and status = 'pending'
                                  and cardinality(registration_ids) = 0 and cardinality(booking_ids) = 0),
                'catalog: reading the PT catalog no longer opens an empty request');
end $$;

-- ===========================================================================
-- S4. Permission on (14, default on, consents on file): book + family invoice
-- ===========================================================================
do $$
declare r text; v jsonb; v_c uuid; v_reg uuid; v_inv uuid; v_bk uuid; v_req12 uuid; v_inv12 uuid; n_ca int; v_days jsonb;
begin
  -- Without the guardian's consent forms on file the request goes to the guardians.
  r := sb.run(sb.get('P14'), sb.camp('ED4', 'n-noconsent'));
  v := sb.j(r);
  perform sb.ok(v->>'self_booked' = 'false' and v->>'reason' = 'consents',
                'consents: a required guardian form not on file -> held for the guardian, the child never signs (' || left(r, 140) || ')');
  perform sb.ok((select status::text = 'pending' and guardian_consent_status = 'awaiting' from public.registrations where id = (v->>'item_id')::uuid),
                'consents: the place is held');
  perform sb.run(sb.get('P14'), format('select public.player_request_cancel(%L)::text', v->>'consent_request_id'));
  -- The guardian's forms on file (as after an earlier approval).
  insert into public.consent_acceptances (org_id, athlete_id, consent_form_id, accepted_version, status, accepted_by)
  select sb.get('ORGA'), sb.get('A14'), f.id, f.version, 'accepted', sb.get('CARLA')
    from public.consent_forms f where f.org_id = sb.get('ORGA') and f.is_active;
  select count(*) into n_ca from public.consent_acceptances where athlete_id = sb.get('A14');
  r := sb.run(sb.get('P14'), 'select public.player_self_booking_status()::text');
  perform sb.ok(sb.j(r)->>'allowed' = 'true' and sb.j(r)->>'reason' = 'default_on' and position('monthly' in r) = 0 and position('spent' in r) = 0,
                'status: 14 -> may book (default on at 13+), no amounts (' || r || ')');
  -- CAMP: whole week
  r := sb.run(sb.get('P14'), sb.camp('ED', 'n-camp'));
  v := sb.j(r);
  v_c := (v->>'consent_request_id')::uuid; v_reg := (v->>'item_id')::uuid;
  perform sb.ok(v->>'self_booked' = 'true' and v->>'expires_at' is null and position('250' in r) = 0,
                'CAMP self-booking: booked at once, no amount returned (' || left(r, 160) || ')');
  perform sb.ok((select status = 'accepted' and self_booked_at is not null and accepted_by is null from public.guardian_consent_requests where id = v_c),
                'CAMP: request accepted by the self-booking rule (no guardian named)');
  select invoice_id into v_inv from public.registrations where id = v_reg;
  perform sb.ok((select status::text = 'pending' and guardian_consent_status = 'accepted' from public.registrations where id = v_reg) and v_inv is not null,
                'CAMP: place held exactly like a parent booking, invoice issued');
  perform sb.ok((select payer_kind = 'family' and payer_profile_id is null and payer_id is null and family_id = sb.get('FAM') and total_chf = 250
                   from public.invoices where id = v_inv), 'CAMP: invoice on the FAMILY account, never the minor');
  perform sb.ok((select count(*) from public.consent_acceptances where athlete_id = sb.get('A14')) = n_ca, 'CAMP: no consent recorded by the child');
  perform sb.ok(exists (select 1 from public.audit_logs where action = 'player.self_booking.booked' and target_id = v_c), 'CAMP: audited');
  r := sb.run(sb.get('P14'), 'select public.player_requests()::text');
  perform sb.ok(exists (select 1 from jsonb_array_elements(sb.j(r)) x where (x->>'consent_request_id')::uuid = v_c
                          and x->>'status' = 'awaiting_payment' and (x->>'self_booked')::boolean
                          and (x->'pay'->>'invoice_id')::uuid = v_inv and (x->'pay'->>'amount')::numeric = 250 and x->'pay'->>'currency' = 'CHF'),
                'CAMP: the player sees "pay now" for their own booking (amount + record currency)');
  r := sb.run(sb.get('P14'), format('select public.player_invoice_payable(%L)::text', v_inv));
  perform sb.ok((sb.j(r)->>'balance')::numeric = 250 and sb.j(r)->>'receipt_email' is not null
                and sb.j(r)->>'receipt_email' <> 'sb-player14@example.test', 'CAMP: checkout allowed, receipt to the family e-mail (' || left(r, 200) || ')');
  r := sb.run(sb.get('CARLA'), 'select public.guardian_requests()::text');
  perform sb.ok(exists (select 1 from jsonb_array_elements(sb.j(r)) x where (x->>'consent_request_id')::uuid = v_c
                          and x->>'status' = 'accepted' and x->>'self_booked_at' is not null), 'CAMP: guardians see it in their inbox as self-booked');
  -- CAMP: day-pick option
  select jsonb_agg(to_char(d, 'YYYY-MM-DD') order by d) into v_days
    from (select d from generate_series((select starts_on from public.camp_editions where id = sb.get('ED2')),
                                        (select ends_on from public.camp_editions where id = sb.get('ED2')), interval '1 day') d
           where extract(isodow from d) < 6 order by d limit 2) x;
  r := sb.run(sb.get('P14'), sb.camp('ED2', 'n-days', sb.get('OPT2'), v_days));
  v := sb.j(r);
  perform sb.ok(v->>'self_booked' = 'true', 'CAMP day-pick: booked (' || left(r, 120) || ')');
  perform sb.ok((select i.total_chf = 120 and i.payer_kind = 'family' and jsonb_array_length(to_jsonb(g.camp_days)) = 2
                   from public.registrations g join public.invoices i on i.id = g.invoice_id where g.id = (v->>'item_id')::uuid),
                'CAMP day-pick: 2 days held, family invoice 120');
  perform sb.ok(sb.run(sb.get('P14'), sb.camp('ED4', 'n-daysbad', sb.get('OPT2'), '[]'::jsonb)) like 'ERR:%DAYS_REQUIRED%',
                'CAMP day-pick: days still required');
  -- TRAINING: private 1-on-1
  r := sb.run(sb.get('P14'), sb.pt(sb.slot(9), 'n-pt'));
  v := sb.j(r); v_bk := (v->>'item_id')::uuid;
  perform sb.ok(v->>'self_booked' = 'true', 'TRAINING self-booking: booked (' || left(r, 160) || ')');
  perform sb.ok((select status::text = 'requested' and guardian_consent_status = 'accepted' and payer_id is null
                   from public.training_bookings where id = v_bk), 'TRAINING: like a parent request (coach confirms), payer = family');
  -- Only own self-booked invoices
  select c.id, g.invoice_id into v_req12, v_inv12 from public.guardian_consent_requests c
    join public.registrations g on g.id = any(c.registration_ids)
   where c.booker_profile_id = sb.get('P12') and c.status = 'accepted' limit 1;
  perform sb.ok(sb.run(sb.get('P12'), format('select public.player_invoice_payable(%L)::text', v_inv12)) like 'ERR:%NOT_FOUND%',
                'PAY ONLY OWN: a guardian-approved request is paid by the family, not the player');
  insert into public.invoices (id, org_id, number, family_id, athlete_id, description, status, due_date, currency, total_chf)
  values ('00000000-0000-0000-0000-0000000bbe01', sb.get('ORGA'), 'SB-FAM-1', sb.get('FAM'), sb.get('A14'), 'Synthetic membership', 'sent',
          current_date + 14, 'CHF', 99);
  perform sb.ok(sb.run(sb.get('P14'), $q$select public.player_invoice_payable('00000000-0000-0000-0000-0000000bbe01')::text$q$) like 'ERR:%NOT_FOUND%',
                'PAY ONLY OWN: another family invoice (same child) refused');
  perform sb.ok(sb.run(sb.get('P12'), format('select public.player_invoice_payable(%L)::text', v_inv)) like 'ERR:%NOT_FOUND%',
                'PAY ONLY OWN: a sibling cannot pay the other player''s booking');
  perform sb.ok(sb.run(sb.get('PB'), format('select public.player_invoice_payable(%L)::text', v_inv)) like 'ERR:%NOT_FOUND%',
                'cross-tenant: an org-B player cannot pay an org-A invoice');
  perform sb.ok(sb.run(sb.get('P14'), format('select count(*)::text from public.invoices where id = %L', v_inv)) = 'OK:0',
                'PAY ONLY OWN: the player still cannot read the invoice table');
end $$;

-- ===========================================================================
-- S5. Never charge automatically; no second invoice; replay-safe
-- ===========================================================================
do $$
declare r text; r2 text; v_inv uuid; v_rid uuid := '00000000-0000-0000-0000-0000000bbf01'; n int;
begin
  perform sb.ok(not exists (select 1 from public.payments p join public.registrations g on g.invoice_id = p.invoice_id
                             where g.athlete_id = sb.get('A14')),
                'NO AUTO CHARGE: no payment recorded for a self-booked invoice');
  perform sb.ok(not exists (select 1 from public.invoice_checkout_sessions s join public.registrations g on g.invoice_id = s.invoice_id
                             where g.athlete_id = sb.get('A14')),
                'NO AUTO CHARGE: no checkout session opened by the booking itself');
  select invoice_id into v_inv from public.registrations where athlete_id = sb.get('A14') and camp_edition_id = sb.get('ED');
  -- 109910 N3: refused (not silently forced off).
  begin
    insert into public.payment_plans (org_id, family_id, invoice_id, kind, currency, amount_total, installment_count, start_date, autopay)
    values (sb.get('ORGA'), sb.get('FAM'), v_inv, 'installments', 'CHF', 250, 2, current_date, true);
    perform sb.ok(false, 'NO AUTO CHARGE: an autopay plan of a self-booked invoice is refused');
  exception when others then
    perform sb.ok(sqlerrm = 'SELF_BOOKED_NO_AUTOPAY', 'NO AUTO CHARGE: an autopay plan of a self-booked invoice is refused');
  end;
  insert into public.payment_plans (org_id, family_id, invoice_id, kind, currency, amount_total, installment_count, start_date, autopay)
  values (sb.get('ORGA'), sb.get('FAM'), v_inv, 'installments', 'CHF', 250, 2, current_date, false);
  perform sb.ok((select not autopay from public.payment_plans where invoice_id = v_inv),
                'NO AUTO CHARGE: a manual plan of a self-booked invoice is allowed');
  begin
    update public.payment_plans set autopay = true where invoice_id = v_inv;
    perform sb.ok(false, 'NO AUTO CHARGE: switching that plan to autopay is refused');
  exception when others then
    perform sb.ok(sqlerrm = 'SELF_BOOKED_NO_AUTOPAY', 'NO AUTO CHARGE: switching that plan to autopay is refused');
  end;
  delete from public.payment_plans where invoice_id = v_inv;
  -- An instalment of an autopay plan cannot carry a self-booked invoice either.
  insert into public.payment_plans (id, org_id, family_id, kind, currency, amount_per_period, start_date, autopay)
  values ('00000000-0000-0000-0000-0000000bbf0a', sb.get('ORGA'), sb.get('FAM'), 'recurring', 'CHF', 125, current_date, true);
  begin
    insert into public.payment_plan_installments (org_id, plan_id, seq, due_date, amount, currency, invoice_id)
    values (sb.get('ORGA'), '00000000-0000-0000-0000-0000000bbf0a', 1, current_date + 30, 125, 'CHF', v_inv);
    perform sb.ok(false, 'NO AUTO CHARGE: a self-booked invoice on an autopay instalment is refused');
  exception when others then
    perform sb.ok(sqlerrm = 'SELF_BOOKED_NO_AUTOPAY', 'NO AUTO CHARGE: a self-booked invoice on an autopay instalment is refused');
  end;
  delete from public.payment_plans where id = '00000000-0000-0000-0000-0000000bbf0a';
  perform sb.ok(sb.run(sb.get('P14'), sb.camp('ED', 'n-again')) like 'ERR:%ALREADY_REGISTERED%'
                and (select count(*) from public.invoices where athlete_id = sb.get('A14') and registration_id is not null
                       and program_id = sb.get('CAMP') and status::text <> 'cancelled') = 2,
                'NO SECOND INVOICE: the same camp week again is refused');
  r := sb.run(sb.get('P14'), format('select public.player_request_camp(%L::jsonb, %L)::text',
              jsonb_build_object('program_id', sb.get('CAMP'), 'edition_id', sb.get('ED5'), 'token_hash', sb.hash('n-replay')), v_rid));
  r2 := sb.run(sb.get('P14'), format('select public.player_request_camp(%L::jsonb, %L)::text',
              jsonb_build_object('program_id', sb.get('CAMP'), 'edition_id', sb.get('ED5'), 'token_hash', sb.hash('n-replay')), v_rid));
  select count(*) into n from public.registrations g join public.invoices i on i.id = g.invoice_id
   where g.athlete_id = sb.get('A14') and g.camp_edition_id = sb.get('ED5');
  perform sb.ok(sb.j(r)->>'self_booked' = 'true' and sb.j(r2)->>'consent_request_id' = sb.j(r)->>'consent_request_id'
                and sb.j(r2)->>'self_booked' = 'true' and n = 1,
                'REPLAY: the same intent twice -> same request, one invoice (' || left(r2, 120) || ')');
  -- undo ED5 for the limit maths below (the club cancels it)
  update public.invoices set status = 'void' where id = (select invoice_id from public.registrations where athlete_id = sb.get('A14') and camp_edition_id = sb.get('ED5'));
  perform set_config('app.gc_internal', 'on', true);
  update public.registrations set status = 'cancelled', cancelled_at = now() where athlete_id = sb.get('A14') and camp_edition_id = sb.get('ED5');
  perform set_config('app.gc_internal', '', true);
end $$;

-- ===========================================================================
-- S6. One guardian switches it off: the other cannot switch it back on
-- ===========================================================================
do $$
declare r text;
begin
  r := sb.run(sb.get('G2'), format('select public.guardian_self_booking_set(%L, false)::text', sb.get('A14')));
  perform sb.ok(sb.j(r)->>'allowed' = 'false' and (sb.j(r)->>'off_by_me')::boolean, 'OFF: guardian 2 switches self-booking off (' || left(r, 160) || ')');
  r := sb.run(sb.get('CARLA'), format('select public.guardian_self_booking_view(%L)::text', sb.get('A14')));
  perform sb.ok((sb.j(r)->>'locked_by_other')::boolean and not (sb.j(r)->>'can_turn_on')::boolean and sb.j(r)->>'off_by_name' is null,
                'OFF: guardian 1 sees it locked by the other guardian (no name to a parent)');
  perform sb.ok(sb.run(sb.get('CARLA'), format('select public.guardian_self_booking_set(%L, true)::text', sb.get('A14'))) like 'ERR:%SELF_BOOKING_OFF_BY_OTHER%',
                'MOST PROTECTIVE WINS: guardian 1 cannot switch it back on');
  perform sb.ok(sb.run(sb.get('ADMIN'), format('select public.player_self_booking_admin_set(%L, %L, true, ''phone'', current_date, true)::text',
                sb.get('A14'), sb.get('CARLA'))) like 'ERR:%SELF_BOOKING_OFF_BY_OTHER%',
                'MOST PROTECTIVE WINS: the assisted form naming the OTHER guardian is refused');
  perform sb.ok(sb.run(sb.get('ADMIN'), format('select public.player_self_booking_admin_set(%L, %L, true, ''phone'', current_date, false)::text',
                sb.get('A14'), sb.get('G2'))) like 'ERR:%CONSENT_REQUIRED%', 'assisted: the confirmation tick is required');
  perform sb.ok(sb.run(sb.get('ADMIN'), format('select public.player_self_booking_admin_set(%L, %L, true, ''phone'', current_date, true)::text',
                sb.get('A14'), sb.get('FIN'))) like 'ERR:%GUARDIAN_MISMATCH%', 'assisted: the named person must be a guardian');
  perform sb.ok(sb.run(sb.get('ADMIN'), format('select public.player_self_booking_admin_set(%L, %L, true, ''phone'', current_date + 5, true)::text',
                sb.get('A14'), sb.get('G2'))) like 'ERR:%DATE_IN_FUTURE%', 'assisted: no future date');
  r := sb.run(sb.get('ADMIN'), format('select public.guardian_self_booking_view(%L)::text', sb.get('A14')));
  perform sb.ok((sb.j(r)->>'off_by_id')::uuid = sb.get('G2') and sb.j(r)->>'off_by_name' is not null, 'admin view: names who switched it off');
  r := sb.run(sb.get('P14'), sb.camp('ED4', 'n-off'));
  perform sb.ok(sb.j(r)->>'self_booked' = 'false' and sb.j(r)->>'reason' = 'guardian_off',
                'OFF: the next request goes to the guardians (' || left(r, 120) || ')');
  perform sb.run(sb.get('P14'), format('select public.player_request_cancel(%L)::text', sb.j(r)->>'consent_request_id'));
  -- only that guardian lifts it
  r := sb.run(sb.get('G2'), format('select public.guardian_self_booking_set(%L, true)::text', sb.get('A14')));
  perform sb.ok(sb.j(r)->>'allowed' = 'true', 'OFF: the guardian who switched it off switches it back on');
  r := sb.run(sb.get('CARLA'), format('select public.guardian_self_booking_set(%L, false)::text', sb.get('A14')));
  perform sb.ok(sb.run(sb.get('G2'), format('select public.guardian_self_booking_set(%L, true)::text', sb.get('A14'))) like 'ERR:%SELF_BOOKING_OFF_BY_OTHER%',
                'MOST PROTECTIVE WINS: the reverse case too');
  r := sb.run(sb.get('G2'), format('select public.guardian_self_booking_set(%L, false)::text', sb.get('A14')));
  perform sb.ok((select off_by = sb.get('CARLA') from public.player_self_booking_permissions where athlete_id = sb.get('A14')),
                'OFF: a second "off" keeps the first guardian''s lock');
  r := sb.run(sb.get('ADMIN'), format('select public.player_self_booking_admin_set(%L, %L, true, ''in_person'', current_date, true)::text',
              sb.get('A14'), sb.get('CARLA')));
  perform sb.ok(sb.j(r)->>'allowed' = 'true', 'assisted: naming the guardian who switched it off lifts it (' || left(r, 100) || ')');
  perform sb.ok((select set_via = 'admin_assisted' and set_by = sb.get('CARLA') and recorded_by = sb.get('ADMIN') and channel = 'in_person'
                   from public.player_self_booking_permissions where athlete_id = sb.get('A14'))
                and exists (select 1 from public.audit_logs where action = 'player.self_booking.on' and target_id = sb.get('A14')
                              and new_data->>'via' = 'admin_assisted'),
                'assisted: who / how / when recorded and audited');
  perform sb.ok(exists (select 1 from public.audit_logs where target_table = 'player_self_booking_permissions' and action = 'UPDATE'),
                'table: every change is in audit_logs (trigger)');
  -- roles
  perform sb.ok(sb.run(sb.get('P14'), format('select public.guardian_self_booking_set(%L, true)::text', sb.get('A14'))) like 'ERR:%NOT_GUARDIAN%',
                'roles: the player cannot change their own permission');
  perform sb.ok(sb.run(sb.get('COACH'), format('select public.guardian_self_booking_set(%L, false)::text', sb.get('A14'))) like 'ERR:%NOT_GUARDIAN%',
                'roles: a coach cannot');
  perform sb.ok(sb.run(sb.get('OP'), format('select public.guardian_self_booking_set(%L, false)::text', sb.get('A14'))) like 'ERR:%NOT_GUARDIAN%',
                'roles: another family''s parent cannot');
  perform sb.ok(sb.run(sb.get('FIN'), format('select public.guardian_self_booking_view(%L)::text', sb.get('A14'))) like 'ERR:%NOT_FOUND%',
                'roles: finance cannot read it');
  perform sb.ok(sb.run(sb.get('COACH'), format('select public.player_self_booking_admin_set(%L, %L, true, ''phone'', current_date, true)::text',
                sb.get('A14'), sb.get('G2'))) like 'ERR:%NOT_AUTHORIZED%', 'roles: the assisted form is admin only');
  perform sb.ok(sb.run(sb.get('G2'), format('select public.guardian_self_booking_set(%L, false)::text', sb.get('A19'))) like 'ERR:%NOT_APPLICABLE%',
                '18+: no guardian switch');
  -- below the club minimum: any guardian switches it on
  r := sb.run(sb.get('G2'), format('select public.guardian_self_booking_set(%L, true)::text', sb.get('A12')));
  perform sb.ok(sb.j(r)->>'allowed' = 'true' and sb.j(r)->>'reason' = 'guardian_on', 'below 13: a guardian switches it on (' || left(r, 120) || ')');
  -- direct writes refused, RLS
  perform sb.ok(sb.run(sb.get('CARLA'), format('insert into public.player_self_booking_permissions (org_id, athlete_id, allowed) values (%L, %L, true) returning 1',
                sb.get('ORGA'), sb.get('A15'))) like 'ERR:%', 'table: no direct insert (guardian)');
  r := sb.run(sb.get('CARLA'), format('update public.player_self_booking_permissions set off_by = null, allowed = true where athlete_id = %L returning 1',
              sb.get('A14')));
  perform sb.ok((r like 'ERR:%' or r = 'OK:<null>') and (select allowed from public.player_self_booking_permissions where athlete_id = sb.get('A14')),
                'table: no direct update (guardian) (' || left(r, 80) || ')');
  perform sb.ok(sb.run(null, format('update public.player_self_booking_permissions set allowed = true where athlete_id = %L returning 1',
                sb.get('A14')), 'svc') like 'ERR:%SELF_BOOKING_LOCKED%', 'table: even the service role cannot write around the RPCs');
  perform sb.ok(sb.run(null, format('delete from public.player_self_booking_permissions where athlete_id = %L returning 1', sb.get('A14')), 'svc')
                like 'ERR:%IMMUTABLE%', 'table: no delete (service role)');
  perform sb.ok(sb.run(sb.get('CARLA'), 'select count(*)::text from public.player_self_booking_permissions') = 'OK:2', 'RLS: the guardian reads their children''s rows');
  perform sb.ok(sb.run(sb.get('ADMIN'), 'select count(*)::text from public.player_self_booking_permissions') = 'OK:2', 'RLS: the admin reads the club''s rows');
  perform sb.ok(sb.run(sb.get('OP'), 'select count(*)::text from public.player_self_booking_permissions') = 'OK:0', 'RLS: another parent reads 0');
  perform sb.ok(sb.run(sb.get('P14'), 'select count(*)::text from public.player_self_booking_permissions') = 'OK:0', 'RLS: the player reads 0');
  perform sb.ok(sb.run(sb.get('COACH'), 'select count(*)::text from public.player_self_booking_permissions') = 'OK:0', 'RLS: a coach reads 0');
  perform sb.ok(sb.run(sb.get('FIN'), 'select count(*)::text from public.player_self_booking_permissions') = 'OK:0', 'RLS: finance reads 0');
  perform sb.ok(sb.run(sb.get('BA'), 'select count(*)::text from public.player_self_booking_permissions') = 'OK:0', 'cross-tenant RLS: org-B admin reads 0');
  perform sb.ok(sb.run(sb.get('GB'), format('select public.guardian_self_booking_view(%L)::text', sb.get('A14'))) like 'ERR:%NOT_FOUND%',
                'cross-tenant: org-B guardian cannot read');
  perform sb.ok(sb.run(sb.get('GB'), format('select public.guardian_self_booking_set(%L, true)::text', sb.get('A14'))) like 'ERR:%NOT_FOUND%',
                'cross-tenant: org-B guardian cannot switch');
  perform sb.ok(sb.run(sb.get('GB'), format('select public.guardian_self_booking_limit(%L, 1)::text', sb.get('A14'))) like 'ERR:%NOT_FOUND%',
                'cross-tenant: org-B guardian cannot set a limit');
  perform sb.ok(sb.run(sb.get('BA'), format('select public.player_self_booking_admin_set(%L, %L, false, ''phone'', current_date, true)::text',
                sb.get('A14'), sb.get('CARLA'))) like 'ERR:%NOT_AUTHORIZED%', 'cross-tenant: org-B admin cannot use the assisted form');
end $$;

-- ===========================================================================
-- S7. Monthly limit
-- ===========================================================================
do $$
declare r text; v jsonb;
begin
  r := sb.run(sb.get('CARLA'), format('select public.guardian_self_booking_limit(%L, 500)::text', sb.get('A14')));
  perform sb.ok((sb.j(r)->>'monthly_limit')::numeric = 500 and (sb.j(r)->>'spent_this_month')::numeric = 450 and sb.j(r)->>'currency' = 'CHF',
                'LIMIT: guardian sets 500 CHF; spent this month 450 (250 + 120 + 80) (' || left(r, 400) || ')');
  r := sb.run(sb.get('P14'), sb.pt(sb.slot(7), 'n-limit'));
  v := sb.j(r);
  perform sb.ok(v->>'self_booked' = 'false' and v->>'reason' = 'limit', 'LIMIT: 450 + 80 > 500 -> the request goes to the guardians (' || left(r, 140) || ')');
  perform sb.ok((select status = 'pending' and self_booked_at is null from public.guardian_consent_requests where id = (v->>'consent_request_id')::uuid),
                'LIMIT: pending for a guardian (place held)');
  perform sb.run(sb.get('P14'), format('select public.player_request_cancel(%L)::text', v->>'consent_request_id'));
  r := sb.run(sb.get('P14'), 'select public.player_self_booking_status()::text');
  perform sb.ok((sb.j(r)->>'has_limit')::boolean and (sb.j(r)->>'limit_left')::boolean and position('500' in r) = 0,
                'LIMIT: the player knows there is a limit, never its amount');
  perform sb.ok(sb.run(sb.get('G2'), format('select public.guardian_self_booking_limit(%L, 1000)::text', sb.get('A14'))) like 'ERR:%LIMIT_SET_BY_OTHER%',
                'LIMIT: another guardian cannot raise it');
  perform sb.ok(sb.run(sb.get('G2'), format('select public.guardian_self_booking_limit(%L, null)::text', sb.get('A14'))) like 'ERR:%LIMIT_SET_BY_OTHER%',
                'LIMIT: another guardian cannot remove it');
  r := sb.run(sb.get('G2'), format('select public.guardian_self_booking_limit(%L, 400)::text', sb.get('A14')));
  perform sb.ok((sb.j(r)->>'monthly_limit')::numeric = 400, 'LIMIT: any guardian can lower it');
  perform sb.ok(sb.run(sb.get('CARLA'), format('select public.guardian_self_booking_limit(%L, 600)::text', sb.get('A14'))) like 'ERR:%LIMIT_SET_BY_OTHER%',
                'LIMIT: now guardian 1 cannot raise guardian 2''s limit');
  perform sb.ok(sb.run(sb.get('CARLA'), format('select public.guardian_self_booking_limit(%L, -5)::text', sb.get('A14'))) like 'ERR:%INVALID_INPUT%',
                'LIMIT: negative refused');
  r := sb.run(sb.get('G2'), format('select public.guardian_self_booking_limit(%L, null)::text', sb.get('A14')));
  perform sb.ok(sb.j(r)->'monthly_limit' = 'null'::jsonb and sb.j(r)->>'allowed' = 'true', 'LIMIT: the guardian who set it removes it; the switch is unchanged');
end $$;

-- ===========================================================================
-- S8. Private 1-on-1: availability (times only) and capacity
-- ===========================================================================
do $$
declare r text; v jsonb;
begin
  r := sb.run(sb.get('P14'), format('select public.player_training_availability(%L, null, 7)::text', sb.get('SVC')));
  v := sb.j(r);
  perform sb.ok(v is not null and jsonb_array_length(v->'coaches') = 1 and jsonb_array_length(v->'windows') >= 1
                and (v->'service'->>'duration_min')::int = 60 and v->'venue_hours' ? sb.get('VEN')::text,
                '1-on-1: the coach''s declared availability (' || left(r, 200) || ')');
  perform sb.ok(position('price' in r) = 0 and position('80' in coalesce(v->>'service', '')) = 0 and position('Synthetic' in r) = 0
                and position('reason' in r) = 0, '1-on-1: times only (no price, no names of other players, no blackout reasons)');
  perform sb.ok(exists (select 1 from jsonb_array_elements(v->'busy') b where (b->>'start')::timestamptz = sb.slot(9) and (b->>'booked')::int = 1),
                '1-on-1: the held request shows as busy (count only)');
  perform sb.ok(sb.run(sb.get('P14'), format('select public.player_training_availability(%L)::text', sb.get('SVCG'))) like 'ERR:%NOT_FOUND%',
                '1-on-1: a group service is not a 1-on-1');
  perform sb.ok(sb.run(sb.get('P14'), format('select public.player_training_availability(%L)::text', sb.get('SVCB'))) like 'ERR:%NOT_FOUND%',
                'cross-tenant: another club''s service');
  perform sb.ok(sb.run(sb.get('CARLA'), format('select public.player_training_availability(%L)::text', sb.get('SVC'))) like 'ERR:%NOT_ACTIVE%',
                '1-on-1: players only');
  r := sb.run(sb.get('P14'), 'select public.player_training_catalog()::text');
  perform sb.ok(exists (select 1 from jsonb_array_elements(sb.j(r)->'services') s where (s->>'id')::uuid = sb.get('SVC') and (s->>'individual')::boolean),
                '1-on-1: the catalog lists the private service (individual)');
  perform sb.ok(sb.run(sb.get('P15'), sb.pt(sb.slot(9), 'e-same')) like 'ERR:%', 'CAPACITY: the same coach slot cannot be held twice');
  perform sb.ok(sb.run(sb.get('P15'), sb.pt(sb.slot(22), 'e-out')) like 'ERR:%', 'AVAILABILITY: a time outside the venue hours is refused (inside them the coach confirms, as for a parent request)');
  r := sb.run(sb.get('P15'), sb.pt(sb.slot(10), 'e-free'));
  perform sb.ok(sb.j(r)->>'consent_request_id' is not null and sb.j(r)->>'self_booked' = 'false' and sb.j(r)->>'reason' = 'consents',
                '1-on-1: another 15-year-old''s request (no forms on file) goes to their guardian (' || left(r, 120) || ')');
  update public.app_settings set settings = settings || '{"player_requests_enabled":"false"}' where org_id = sb.get('ORGA');
  perform sb.ok(sb.run(sb.get('P14'), format('select public.player_training_availability(%L)::text', sb.get('SVC'))) like 'ERR:%REQUESTS_OFF%',
                'switch: requests off -> no availability');
  perform sb.ok(sb.run(sb.get('P14'), sb.pt(sb.slot(11), 'n-off2')) like 'ERR:%REQUESTS_OFF%', 'switch: requests off -> no self-booking either');
  update public.app_settings set settings = settings || '{"player_requests_enabled":"true"}' where org_id = sb.get('ORGA');
end $$;

-- ===========================================================================
-- S9. 18+, legal floor, club switch, camp capacity
-- ===========================================================================
do $$
declare r text; v jsonb;
begin
  insert into public.consent_acceptances (org_id, athlete_id, consent_form_id, accepted_version, status, accepted_by)
  select sb.get('ORGA'), sb.get('A19'), f.id, f.version, 'accepted', sb.get('P19')
    from public.consent_forms f where f.org_id = sb.get('ORGA') and f.is_active;
  r := sb.run(sb.get('P19'), sb.camp('ED', 'm-adult'));
  v := sb.j(r);
  perform sb.ok(v->>'self_booked' = 'true' and v->>'reason' = 'adult', '18+: books as an adult (' || left(r, 120) || ')');
  perform sb.ok((select i.payer_kind = 'family' from public.registrations g join public.invoices i on i.id = g.invoice_id
                  where g.id = (v->>'item_id')::uuid), '18+: the family pays unless they chose to pay themselves (109810 rule)');
  -- US: below the legal floor nobody switches it on
  r := sb.run(sb.get('GB'), format('select public.guardian_self_booking_set(%L, true)::text', sb.get('AB12')));
  perform sb.ok(r like 'ERR:%BELOW_LEGAL_AGE%', 'US: a 12-year-old cannot self-book (COPPA floor 13) (' || left(r, 80) || ')');
  r := sb.run(sb.get('PB12'), 'select public.player_self_booking_status()::text');
  perform sb.ok(sb.j(r)->>'reason' = 'below_floor' and sb.j(r)->>'allowed' = 'false', 'US: status below_floor');
  r := sb.run(sb.get('PB'), 'select public.player_self_booking_status()::text');
  perform sb.ok(sb.j(r)->>'allowed' = 'true', 'US: 14 -> default on');
  -- camp capacity (ED3 holds 1): Kim (switched on by a guardian, forms on file) takes it
  r := sb.run(sb.get('P12'), sb.camp('ED3', 'k-cap'));
  perform sb.ok(sb.j(r)->>'self_booked' = 'true' and sb.j(r)->>'reason' = 'guardian_on', 'below 13 + guardian on: Kim books the last place (' || left(r, 120) || ')');
  perform sb.ok(sb.run(sb.get('P14'), sb.camp('ED3', 'n-cap')) like 'ERR:%EDITION_FULL%', 'CAPACITY: a full camp is refused');
  -- club switch off
  update public.app_settings set settings = settings || '{"player_self_booking_enabled":"false"}' where org_id = sb.get('ORGA');
  r := sb.run(sb.get('P14'), sb.camp('ED4', 'n-club'));
  perform sb.ok(sb.j(r)->>'self_booked' = 'false' and sb.j(r)->>'reason' = 'club_off', 'club switch off: every minor asks again');
  perform sb.run(sb.get('P14'), format('select public.player_request_cancel(%L)::text', sb.j(r)->>'consent_request_id'));
  perform sb.ok(sb.run(sb.get('CARLA'), format('select public.guardian_self_booking_set(%L, true)::text', sb.get('A15'))) like 'ERR:%NOT_GUARDIAN%',
                'club switch off: (other family) still not a guardian');
  update public.app_settings set settings = settings || '{"player_self_booking_enabled":"true"}' where org_id = sb.get('ORGA');
end $$;

-- ===========================================================================
-- S10. Internal functions and cross-tenant
-- ===========================================================================
do $$
declare r text; v_c uuid;
begin
  select id into v_c from public.guardian_consent_requests where booker_profile_id = sb.get('P14') and self_booked_at is not null limit 1;
  perform sb.ok(sb.run(sb.get('P14'), format('select public.player_self_book_try(%L)::text', v_c)) like 'ERR:%permission denied%',
                'internal: the player cannot call the self-booking core');
  perform sb.ok(sb.run(sb.get('ADMIN'), format('select public.player_self_booked_notice(%L, %L)::text', sb.get('ORGA'), v_c)) like 'ERR:%permission denied%',
                'internal: the notice facts are service role only');
  r := sb.run(null, format('select public.player_self_booked_notice(%L, %L)::text', sb.get('ORGA'), v_c), 'svc');
  perform sb.ok(sb.j(r)->>'first_name' = 'Noa' and position('Synthetic' in r) = 0 and jsonb_array_length(sb.j(r)->'items') = 1,
                'notice: first name only + the item amount (' || left(r, 200) || ')');
  perform sb.ok(sb.run(null, format('select public.player_self_booked_notice(%L, %L)::text', sb.get('ORGB'), v_c), 'svc') = 'OK:<null>',
                'cross-tenant: the notice facts are org-filtered');
  perform sb.ok(sb.run(sb.get('PB'), sb.camp('ED', 'b-x')) like 'ERR:%NOT_FOUND%', 'cross-tenant: an org-B player cannot book an org-A camp');
  perform sb.ok(sb.run(sb.get('PB'), format('select public.player_training_availability(%L)::text', sb.get('SVC'))) like 'ERR:%NOT_FOUND%',
                'cross-tenant: an org-B player cannot read org-A availability');
  perform sb.ok(sb.run(sb.get('PB'), 'select public.player_requests()::text') = 'OK:[]', 'cross-tenant: org-B player sees no org-A request');
  perform sb.ok(sb.run(sb.get('BA'), 'select public.guardian_requests()::text') = 'OK:[]', 'cross-tenant: org-B admin inbox is empty');
  perform sb.ok(sb.run(null, 'select public.player_self_booking_status()::text') like 'ERR:%', 'anon: refused');
end $$;

-- ===========================================================================
-- S11. Lifecycle: deleting the athlete removes the row (cascade); a sanctioned
-- reset (local seeds) works only with the per-athlete flag.
-- ===========================================================================
do $$
declare v_a uuid := '00000000-0000-0000-0000-0000000bba99'; r text;
begin
  insert into public.athletes (id, org_id, family_id, first_name, last_name, dob, gender, status)
  values (v_a, sb.get('ORGA'), sb.get('FAM'), 'Cas', 'Synthetic', current_date - interval '15 years', 'male', 'active');
  r := sb.run(sb.get('CARLA'), format('select public.guardian_self_booking_set(%L, false)::text', v_a));
  perform sb.ok(exists (select 1 from public.player_self_booking_permissions where athlete_id = v_a), 'lifecycle: row created by the guardian RPC');
  begin
    update public.player_self_booking_permissions set allowed = null, off_by = null where athlete_id = v_a;
    perform sb.ok(false, 'lifecycle: a reset without the flag is refused');
  exception when others then
    perform sb.ok(sqlerrm like '%SELF_BOOKING_LOCKED%', 'lifecycle: a reset without the flag is refused');
  end;
  perform set_config('app.player_selfbook_ok', v_a::text, true);
  update public.player_self_booking_permissions set allowed = null, off_by = null, off_at = null where athlete_id = v_a;
  perform set_config('app.player_selfbook_ok', '', true);
  perform sb.ok((select allowed is null and off_by is null from public.player_self_booking_permissions where athlete_id = v_a),
                'lifecycle: sanctioned reset with the per-athlete flag');
  delete from public.athletes where id = v_a;
  perform sb.ok(not exists (select 1 from public.player_self_booking_permissions where athlete_id = v_a), 'lifecycle: athlete deleted -> row removed (cascade)');
end $$;

-- ===========================================================================
-- 109910 security fixes (review of 109900; PoCs SR-1..SR-4). Each block
-- fails on 109900 and passes with 109910.
--   R0 fixtures   R1 B1 DOB edit vs. off   R2 B2 no established guardian
--   R3 S1 duplicate + re-link             R4 S2/S3 outbox, adults, RLS
--   R5 N1 invoice total                    R6 N2 consent version
-- ===========================================================================
select sb.put('RA', '00000000-0000-0000-0000-0000000cca01');   -- athlete 14, login PRA
select sb.put('PRA', '00000000-0000-0000-0000-0000000ccb01');
select sb.put('RC', '00000000-0000-0000-0000-0000000cca03');   -- athlete 14, login PRC (duplicate case)
select sb.put('PRC', '00000000-0000-0000-0000-0000000ccb03');
select sb.put('RD', '00000000-0000-0000-0000-0000000cca04');   -- admin's duplicate of RC
select sb.put('RE', '00000000-0000-0000-0000-0000000cca05');   -- accent / dob variant of RC, own login PRE
select sb.put('PRE', '00000000-0000-0000-0000-0000000ccb05');
select sb.put('RF', '00000000-0000-0000-0000-0000000cca06');   -- athlete 15, login PRF (invoice / consents)
select sb.put('PRF', '00000000-0000-0000-0000-0000000ccb06');
select sb.put('RG', '00000000-0000-0000-0000-0000000cca07');   -- athlete 18+ by real ageing
select sb.put('RH', '00000000-0000-0000-0000-0000000cca08');   -- no player account: DOB edits stay free
select sb.put('KID', '00000000-0000-0000-0000-0000000ccb09');  -- self-joined, no family member
select sb.put('NEWG', '00000000-0000-0000-0000-0000000ccb0a'); -- guardian added today
insert into auth.users (id, email, email_confirmed_at, raw_user_meta_data) values
  ('00000000-0000-0000-0000-0000000ccb01', 'sb-r-pra@example.test', now(), '{"full_name":"Synthetic R A"}'),
  ('00000000-0000-0000-0000-0000000ccb03', 'sb-r-prc@example.test', now(), '{"full_name":"Synthetic R C"}'),
  ('00000000-0000-0000-0000-0000000ccb05', 'sb-r-pre@example.test', now(), '{"full_name":"Synthetic R E"}'),
  ('00000000-0000-0000-0000-0000000ccb06', 'sb-r-prf@example.test', now(), '{"full_name":"Synthetic R F"}'),
  ('00000000-0000-0000-0000-0000000ccb09', 'sb-r-kid@example.test', now(), '{"full_name":"Synthetic R Kid"}'),
  ('00000000-0000-0000-0000-0000000ccb0a', 'sb-r-newg@example.test', now(), '{"full_name":"Synthetic R New Guardian"}');
update public.profiles set org_id = sb.get('ORGA')
 where id in (sb.get('PRA'), sb.get('PRC'), sb.get('PRE'), sb.get('PRF'), sb.get('NEWG'));
insert into public.athletes (id, org_id, family_id, first_name, last_name, dob, gender, status) values
  (sb.get('RA'), sb.get('ORGA'), sb.get('FAM'), 'Ria', 'Synthfix', current_date - interval '14 years 3 months', 'female', 'active'),
  (sb.get('RC'), sb.get('ORGA'), sb.get('FAM'), 'Lio', 'Synthdup', current_date - interval '14 years 5 months', 'male', 'active'),
  (sb.get('RF'), sb.get('ORGA'), sb.get('FAM'), 'Fay', 'Synthpay', current_date - interval '15 years 4 months', 'female', 'active'),
  (sb.get('RG'), sb.get('ORGA'), sb.get('FAM'), 'Gus', 'Synthage', current_date - interval '18 years 1 day', 'male', 'active'),
  (sb.get('RH'), sb.get('ORGA'), sb.get('FAM'), 'Hal', 'Synthfree', current_date - interval '9 years', 'male', 'active');
do $$ begin
  perform public.ta_link_player(sb.get('RA'), sb.get('PRA'), sb.get('ORGA'));
  perform public.ta_link_player(sb.get('RC'), sb.get('PRC'), sb.get('ORGA'));
  perform public.ta_link_player(sb.get('RF'), sb.get('PRF'), sb.get('ORGA'));
end $$;
-- The guardian's forms on file (current versions) for the R athletes.
insert into public.consent_acceptances (org_id, athlete_id, consent_form_id, accepted_version, status, accepted_by)
select sb.get('ORGA'), x.id, f.id, f.version, 'accepted', sb.get('CARLA')
  from public.consent_forms f cross join (values (sb.get('RA')), (sb.get('RC')), (sb.get('RF')), (sb.get('A19'))) x(id)
 where f.org_id = sb.get('ORGA') and f.is_active;

-- ---------------------------------------------------------------------------
-- R1. B1 (SR-1): a DOB edit never undoes a guardian's "off"
-- ---------------------------------------------------------------------------
do $$
declare r text; v jsonb; v_dob date;
begin
  perform sb.ok(sb.j(sb.run(sb.get('CARLA'), format('select public.guardian_self_booking_set(%L, false)::text', sb.get('RA'))))->>'reason' = 'guardian_off',
                'B1: Carla switches self-booking off');
  select dob into v_dob from public.athletes where id = sb.get('RA');
  -- the other guardian may not move the date of birth of a player
  r := sb.run(sb.get('G2'), format('update public.athletes set dob = current_date - interval ''18 years 1 day'' where id = %L returning dob::text', sb.get('RA')));
  perform sb.ok(r like 'ERR:%REVIEW_REQUIRED%', 'B1: a guardian cannot change a player''s date of birth -> REVIEW_REQUIRED (' || r || ')');
  r := sb.run(sb.get('PRA'), format('update public.athletes set dob = current_date - interval ''19 years'' where id = %L returning dob::text', sb.get('RA')));
  perform sb.ok((select dob = v_dob from public.athletes where id = sb.get('RA')), 'B1: the player cannot change their own date of birth (' || r || ')');
  -- an athlete without a player account / permission row: guardians still edit freely
  r := sb.run(sb.get('G2'), format('update public.athletes set dob = current_date - interval ''9 years 1 month'' where id = %L returning dob::text', sb.get('RH')));
  perform sb.ok(r like 'OK:2%', 'B1: no player account -> the guardian''s DOB correction still works (' || r || ')');
  -- staff (admin) may correct it: the off survives becoming 18 by the edit
  r := sb.run(sb.get('ADMIN'), format('update public.athletes set dob = current_date - interval ''18 years 1 day'' where id = %L returning dob::text', sb.get('RA')));
  perform sb.ok(r like 'OK:2%', 'B1: an admin may correct the date of birth (' || r || ')');
  v := public.player_self_booking_state(sb.get('RA'));
  perform sb.ok(v->>'reason' = 'guardian_off' and v->>'allowed' = 'false' and v->>'adult' = 'true',
                'B1: 18+ by a DOB edit -> the guardian''s off still holds, evaluated first (' || (v->>'reason') || ')');
  r := sb.run(sb.get('PRA'), sb.camp('ED', 'r-b1'));
  perform sb.ok(sb.j(r)->>'self_booked' = 'false' and sb.j(r)->>'reason' = 'guardian_off'
                and (select invoice_id is null from public.registrations where id = (sb.j(r)->>'item_id')::uuid),
                'B1: the request goes to the guardians, no invoice (' || left(r, 120) || ')');
  perform sb.run(sb.get('PRA'), format('select public.player_request_cancel(%L)::text', sb.j(r)->>'consent_request_id'));
  -- only the guardian who set it lifts it (app or assisted form naming her)
  r := sb.run(sb.get('G2'), format('select public.guardian_self_booking_set(%L, true)::text', sb.get('RA')));
  perform sb.ok(r like 'ERR:%SELF_BOOKING_OFF_BY_OTHER%', 'B1: the other guardian cannot lift it (' || r || ')');
  r := sb.run(sb.get('ADMIN'), format('select public.player_self_booking_admin_set(%L, %L, true, ''phone'', current_date, true)::text', sb.get('RA'), sb.get('G2')));
  perform sb.ok(r like 'ERR:%SELF_BOOKING_OFF_BY_OTHER%', 'B1: nor the assisted form naming the other guardian (' || r || ')');
  v := sb.j(sb.run(sb.get('CARLA'), format('select public.guardian_self_booking_view(%L)::text', sb.get('RA'))));
  perform sb.ok(v->>'can_turn_on' = 'true' and v->>'adult' = 'false' and v->>'off_by_me' = 'true',
                'B1: the guardian who set it sees the lift control');
  r := sb.run(sb.get('CARLA'), format('select public.guardian_self_booking_set(%L, true)::text', sb.get('RA')));
  perform sb.ok(sb.j(r)->>'reason' = 'adult', 'B1: Carla lifts it -> the 18+ player books as an adult (' || left(r, 100) || ')');
  r := sb.run(sb.get('CARLA'), format('select public.guardian_self_booking_set(%L, false)::text', sb.get('RA')));
  perform sb.ok(r like 'ERR:%NOT_APPLICABLE%', 'B1: an adult cannot be switched off again (' || r || ')');
  -- real ageing: the same date of birth, 18 reached -> the off ends (guardians lose access at 18)
  perform set_config('app.player_selfbook_ok', sb.get('RG')::text, true);
  insert into public.player_self_booking_permissions (org_id, athlete_id, allowed, off_by, off_at, set_by, set_at, set_via)
  values (sb.get('ORGA'), sb.get('RG'), false, sb.get('CARLA'), now() - interval '1 year', sb.get('CARLA'), now() - interval '1 year', 'guardian');
  perform set_config('app.player_selfbook_ok', '', true);
  perform sb.ok((select off_dob = (select dob from public.athletes where id = sb.get('RG')) from public.player_self_booking_permissions where athlete_id = sb.get('RG')),
                'B1: the date of birth on file is recorded with the off');
  perform sb.ok(public.player_self_booking_state(sb.get('RG'))->>'reason' = 'adult',
                'B1: real ageing (unchanged DOB, 18 reached) ends the off');
  -- the off survives later edits of the same row (off_dob is kept)
  perform set_config('app.player_selfbook_ok', sb.get('RG')::text, true);
  update public.player_self_booking_permissions set off_dob = null, set_at = now() where athlete_id = sb.get('RG');
  perform set_config('app.player_selfbook_ok', '', true);
  perform sb.ok((select off_dob is not null from public.player_self_booking_permissions where athlete_id = sb.get('RG')),
                'B1: off_dob cannot be cleared while the row stays off');
end $$;

-- ---------------------------------------------------------------------------
-- R2. B2 (SR-2): a self-joined child without an established guardian
-- ---------------------------------------------------------------------------
create temp table sb_req_forms on commit preserve rows as
  select id from public.consent_forms where org_id = '00000000-0000-0000-0000-000000000001' and is_required;
update public.consent_forms set is_required = false where id in (select id from sb_req_forms);
do $$
declare r text; v jsonb; v_ath uuid; v_fam uuid; v_req uuid;
begin
  r := sb.run(sb.get('KID'), format($q$select public.player_self_join(%L, jsonb_build_object('first_name','Zed','last_name','Synthkid','dob',(current_date - interval '14 years 1 month')::date::text,'gender','male','guardian_name','Me Also','guardian_email','sb-r-kid-alt@example.test'))::text$q$,
                                    (select slug from public.organizations where id = sb.get('ORGA'))));
  select id, family_id into v_ath, v_fam from public.athletes where player_profile_id = sb.get('KID');
  perform sb.ok(v_ath is not null and (select status from public.player_accounts where athlete_id = v_ath) = 'active'
                and not exists (select 1 from public.family_members where family_id = v_fam),
                'B2: setup - self-joined 14-year-old, active login, no family member (' || left(r, 80) || ')');
  insert into public.consent_acceptances (org_id, athlete_id, consent_form_id, accepted_version, status, accepted_by)
  select sb.get('ORGA'), v_ath, f.id, f.version, 'accepted', sb.get('ADMIN') from public.consent_forms f where f.org_id = sb.get('ORGA') and f.is_active;
  r := sb.run(sb.get('KID'), 'select public.player_self_booking_status()::text');
  perform sb.ok(sb.j(r)->>'allowed' = 'false' and sb.j(r)->>'reason' = 'no_guardian', 'B2: status no_guardian (' || r || ')');
  r := sb.run(sb.get('KID'), sb.camp('ED4', 'r-b2'));
  v := sb.j(r);
  perform sb.ok(v->>'self_booked' = 'false' and v->>'reason' = 'no_guardian'
                and (select status::text = 'pending' and invoice_id is null from public.registrations where id = (v->>'item_id')::uuid)
                and (select status = 'pending' from public.guardian_consent_requests where id = (v->>'consent_request_id')::uuid),
                'B2: the request waits for a guardian (place held, no invoice) (' || left(r, 120) || ')');
  perform sb.run(sb.get('KID'), format('select public.player_request_cancel(%L)::text', v->>'consent_request_id'));
  -- a guardian added today is not enough (24 h)
  update public.profiles set org_id = sb.get('ORGA') where id = sb.get('NEWG');
  insert into public.family_members (family_id, profile_id, relation, is_primary) values (v_fam, sb.get('NEWG'), 'guardian', true);
  perform sb.ok(public.player_self_booking_state(v_ath)->>'reason' = 'no_guardian', 'B2: a family member of less than 24 h -> still no_guardian');
  -- club staff in the family does not count
  insert into public.family_members (family_id, profile_id, relation, is_primary, created_at) values (v_fam, sb.get('ADMIN'), 'guardian', false, now() - interval '3 days');
  perform sb.ok(public.player_self_booking_state(v_ath)->>'reason' = 'no_guardian', 'B2: a staff member in the family -> still no_guardian');
  -- the child-supplied contact e-mail is never the only receiver of the copy
  update public.family_members set created_at = now() - interval '2 days' where family_id = v_fam and profile_id = sb.get('NEWG');
  perform sb.ok(public.player_self_booking_state(v_ath)->>'reason' = 'default_on', 'B2: an established guardian -> default rule applies');
  r := sb.run(sb.get('KID'), sb.camp('ED5', 'r-b2b'));
  v_req := (sb.j(r)->>'consent_request_id')::uuid;
  perform sb.ok(sb.j(r)->>'self_booked' = 'true', 'B2: with an established guardian the child self-books (' || left(r, 80) || ')');
  v := sb.j(sb.run(null, format('select public.player_self_booked_notice(%L, %L)::text', sb.get('ORGA'), v_req), 'svc'));
  perform sb.ok(exists (select 1 from jsonb_array_elements(v->'recipients') x where x->>'profile_id' = sb.get('NEWG')::text)
                and not exists (select 1 from jsonb_array_elements(v->'recipients') x where x->>'profile_id' = sb.get('KID')::text),
                'B2: the copy goes to the family member, never the child''s login (' || coalesce(v->>'recipients', 'null') || ')');
  delete from public.family_members where family_id = v_fam;
  v := sb.j(sb.run(null, format('select public.player_self_booked_notice(%L, %L)::text', sb.get('ORGA'), v_req), 'svc'));
  perform sb.ok(jsonb_array_length(v->'recipients') = 0,
                'B2: no family member -> the contact e-mail the child typed is not used alone (' || coalesce(v->>'recipients', 'null') || ')');
end $$;
update public.consent_forms set is_required = true where id in (select id from sb_req_forms);

-- ---------------------------------------------------------------------------
-- R3. S1 (SR-3): duplicate record + re-link keeps the off
-- ---------------------------------------------------------------------------
do $$
declare r text; v jsonb;
begin
  perform sb.run(sb.get('CARLA'), format('select public.guardian_self_booking_set(%L, false)::text', sb.get('RC')));
  r := sb.run(sb.get('ADMIN'), format('insert into public.athletes (id, org_id, family_id, first_name, last_name, dob) select %L, org_id, family_id, first_name, last_name, dob from public.athletes where id = %L returning id::text', sb.get('RD'), sb.get('RC')));
  perform sb.run(sb.get('ADMIN'), format('insert into public.consent_acceptances (org_id, athlete_id, consent_form_id, accepted_version, status, accepted_by) select f.org_id, %L, f.id, f.version, ''accepted'', auth.uid() from public.consent_forms f where f.org_id = public.current_org_id() and f.is_active returning 1', sb.get('RD')));
  perform sb.run(sb.get('ADMIN'), format('select public.athlete_player_unlink(%L)::text', sb.get('RC')));
  r := sb.run(sb.get('ADMIN'), format('select public.athlete_player_link(%L, %L)::text', sb.get('RD'), sb.get('PRC')));
  perform sb.ok(r like 'OK:%' and (select status from public.player_accounts where athlete_id = sb.get('RD')) = 'active',
                'S1: setup - the login is re-linked to the duplicate record (' || left(r, 80) || ')');
  r := sb.run(sb.get('PRC'), 'select public.player_self_booking_status()::text');
  perform sb.ok(sb.j(r)->>'allowed' = 'false' and sb.j(r)->>'reason' = 'guardian_off', 'S1: the off follows the login to the new record (' || r || ')');
  r := sb.run(sb.get('PRC'), sb.camp('ED2', 'r-s1'));
  perform sb.ok(sb.j(r)->>'self_booked' = 'false' and sb.j(r)->>'reason' = 'guardian_off', 'S1: the request goes to the guardians (' || left(r, 100) || ')');
  perform sb.run(sb.get('PRC'), format('select public.player_request_cancel(%L)::text', sb.j(r)->>'consent_request_id'));
  -- a name-fold duplicate with ANOTHER login (accents, dob within a year) carries it too
  insert into public.athletes (id, org_id, family_id, first_name, last_name, dob, gender, status)
  values (sb.get('RE'), sb.get('ORGA'), sb.get('FAM'), 'Lìo', 'Synthdúp', current_date - interval '14 years 9 months', 'male', 'active');
  perform sb.ok(public.player_self_booking_state(sb.get('RE'))->>'reason' = 'guardian_off'
                and (public.player_self_booking_state(sb.get('RE'))->>'off_carried')::boolean,
                'S1: a player_name_fold duplicate carries the off');
  -- lifted on the new record only by the guardian who set it
  r := sb.run(sb.get('G2'), format('select public.guardian_self_booking_set(%L, true)::text', sb.get('RD')));
  perform sb.ok(r like 'ERR:%SELF_BOOKING_OFF_BY_OTHER%', 'S1: the other guardian cannot lift the carried off (' || r || ')');
  r := sb.run(sb.get('ADMIN'), format('select public.player_self_booking_admin_set(%L, %L, true, ''phone'', current_date, true)::text', sb.get('RD'), sb.get('G2')));
  perform sb.ok(r like 'ERR:%SELF_BOOKING_OFF_BY_OTHER%', 'S1: nor the assisted form naming the other guardian (' || r || ')');
  r := sb.run(sb.get('CARLA'), format('select public.guardian_self_booking_set(%L, true)::text', sb.get('RD')));
  perform sb.ok(sb.j(r)->>'allowed' = 'true', 'S1: Carla lifts it on the new record (' || left(r, 100) || ')');
  perform sb.ok(public.player_self_booking_state(sb.get('RC'))->>'reason' = 'guardian_off',
                'S1: the original record keeps its own off');
  -- an unrelated sibling (other first name, 2+ years apart) is not affected
  perform sb.ok(public.player_self_booking_off(sb.get('A12')) is null or (public.player_self_booking_off(sb.get('A12'))->>'carried') = 'false',
                'S1: an unrelated sibling carries nothing');
end $$;

-- ---------------------------------------------------------------------------
-- R4. S2 / S3: guardian copy outbox (lease / settle), adults, RLS
-- ---------------------------------------------------------------------------
do $$
declare r text; v jsonb; v_req uuid; v_req19 uuid; v_id uuid; v_claim timestamptz; n int;
begin
  r := sb.run(sb.get('PRF'), sb.camp('ED', 'r-s3'));
  v_req := (sb.j(r)->>'consent_request_id')::uuid;
  perform sb.ok(sb.j(r)->>'self_booked' = 'true', 'S3: setup - 15-year-old self-books (' || left(r, 100) || ')');
  perform sb.ok(exists (select 1 from public.player_self_booked_notices where request_id = v_req and sent_at is null and org_id = sb.get('ORGA')),
                'S3: the guardian copy is queued in the outbox (not fire-and-forget)');
  r := sb.run(sb.get('P19'), sb.camp('ED2', 'r-s2'));
  v_req19 := (sb.j(r)->>'consent_request_id')::uuid;
  perform sb.ok(sb.j(r)->>'self_booked' = 'true' and not exists (select 1 from public.player_self_booked_notices where request_id = v_req19),
                'S2: an 18+ player''s booking queues no guardian copy (' || left(r, 80) || ')');
  perform sb.ok(sb.j(sb.run(null, format('select public.player_self_booked_notice(%L, %L)::text', sb.get('ORGA'), v_req19), 'svc')) is null,
                'S2: no copy facts for an adult');
  -- lease
  perform sb.ok(sb.run(sb.get('ADMIN'), 'select public.player_self_booked_notices_due(10)::text') like 'ERR:%', 'S3: due is service-only');
  v := sb.j(sb.run(null, 'select public.player_self_booked_notices_due(100)::text', 'svc'));
  select (x->>'id')::uuid, (x->>'claimed_at')::timestamptz into v_id, v_claim
    from jsonb_array_elements(v) x where (x->>'request_id')::uuid = v_req;
  perform sb.ok(v_id is not null and v_claim is not null, 'S3: due claims the row with a lease');
  v := sb.j(sb.run(null, 'select public.player_self_booked_notices_due(100)::text', 'svc'));
  perform sb.ok(not exists (select 1 from jsonb_array_elements(v) x where (x->>'id')::uuid = v_id), 'S3: a claimed row is not handed out twice');
  perform sb.ok(sb.run(null, format('select public.player_self_booked_notice_settle(%L, %L, false)::text', v_id, v_claim), 'svc') = 'OK:false'
                and (select sent_at is null from public.player_self_booked_notices where id = v_id),
                'S3: an incomplete send keeps the row unsent');
  update public.player_self_booked_notices set claimed_at = claimed_at - interval '20 minutes' where id = v_id;
  v := sb.j(sb.run(null, 'select public.player_self_booked_notices_due(100)::text', 'svc'));
  select (x->>'claimed_at')::timestamptz into v_claim from jsonb_array_elements(v) x where (x->>'id')::uuid = v_id;
  perform sb.ok(v_claim is not null, 'S3: a lapsed lease is retried');
  perform sb.ok(sb.run(null, format('select public.player_self_booked_notice_settle(%L, %L, true)::text', v_id, v_claim - interval '1 minute'), 'svc') = 'OK:false',
                'S3: settle with a stale lease is refused');
  r := sb.run(null, format('select public.player_self_booked_notice_settle(%L, %L, true)::text', v_id, v_claim), 'svc');
  perform sb.ok(r = 'OK:true' and (select settled_reason = 'sent' from public.player_self_booked_notices where id = v_id),
                'S3: settled once every guardian has it');
  perform sb.ok(sb.run(null, format('select public.player_self_booked_notice_settle(%L, %L, true)::text', v_id, v_claim), 'svc') = 'OK:false',
                'S3: settled only once');
  begin
    update public.player_self_booked_notices set sent_at = null, settled_reason = null where id = v_id;
    perform sb.ok(false, 'S3: a settled row cannot be reopened');
  exception when others then
    perform sb.ok(sqlerrm like '%IMMUTABLE%', 'S3: a settled row cannot be reopened');
  end;
  -- RLS: admin of the club reads; parents, players, the other club do not; nobody writes
  perform sb.ok(sb.run(sb.get('ADMIN'), format('select count(*)::text from public.player_self_booked_notices where id = %L', v_id)) = 'OK:1',
                'S3 RLS: same-club admin sees the outbox row');
  perform sb.ok(sb.run(sb.get('CARLA'), 'select count(*)::text from public.player_self_booked_notices') = 'OK:0', 'S3 RLS: a parent sees nothing');
  perform sb.ok(sb.run(sb.get('PRF'), 'select count(*)::text from public.player_self_booked_notices') = 'OK:0', 'S3 RLS: a player sees nothing');
  perform sb.ok(sb.run(sb.get('BA'), 'select count(*)::text from public.player_self_booked_notices') = 'OK:0', 'S3 RLS: cross-tenant admin sees nothing');
  perform sb.ok(sb.run(sb.get('ADMIN'), format('insert into public.player_self_booked_notices (org_id, request_id, athlete_id) values (%L, %L, %L) returning 1',
                                                sb.get('ORGA'), v_req19, sb.get('A19'))) like 'ERR:%', 'S3 RLS: no direct insert');
  perform sb.ok(sb.run(sb.get('ADMIN'), format('update public.player_self_booked_notices set claimed_at = null where id = %L returning 1', v_id)) like 'ERR:%',
                'S3 RLS: no direct update');
  perform sb.ok(sb.run(null, format('select public.player_self_booked_notice(%L, %L)::text', sb.get('ORGB'), v_req), 'svc') = 'OK:<null>',
                'S3: notice facts are org-filtered');
end $$;

-- ---------------------------------------------------------------------------
-- R5. N1 (SR-4): a family line on a self-booked invoice is not the player's
-- ---------------------------------------------------------------------------
do $$
declare r text; v_inv uuid; v_reg uuid;
begin
  select g.id, g.invoice_id into v_reg, v_inv from public.registrations g
   where g.athlete_id = sb.get('RF') and g.camp_edition_id = sb.get('ED');
  r := sb.run(sb.get('PRF'), format('select public.player_invoice_payable(%L)::text', v_inv));
  perform sb.ok(r like 'OK:%' and (sb.j(r)->>'balance')::numeric = 250, 'N1: the own self-booked invoice is payable (' || left(r, 80) || ')');
  insert into public.invoice_items (org_id, invoice_id, description, quantity, unit_price_chf, amount_chf)
  values (sb.get('ORGA'), v_inv, 'Season membership (family)', 1, 900, 900);
  update public.invoices set total_chf = total_chf + 900 where id = v_inv;
  r := sb.run(sb.get('PRF'), format('select public.player_invoice_payable(%L)::text', v_inv));
  perform sb.ok(r like 'ERR:%NOT_FOUND%', 'N1: after a family line is added the player may not pay it (' || left(r, 80) || ')');
  r := sb.run(sb.get('PRF'), 'select public.player_requests()::text');
  perform sb.ok(not exists (select 1 from jsonb_array_elements(sb.j(r)) x where x->>'item_id' = v_reg::text and x->'pay' <> 'null'::jsonb),
                'N1: no pay entry on the request any more');
end $$;

-- ---------------------------------------------------------------------------
-- R6. N2 (SR-4): consents must be of the CURRENT form version
-- ---------------------------------------------------------------------------
do $$
declare r text; v jsonb;
begin
  insert into public.consent_forms (id, org_id, key, title, version, is_required, is_active)
  values ('00000000-0000-0000-0000-0000000ccf01', sb.get('ORGA'), 'sb-r-terms', 'SB R terms', 1, true, true);
  insert into public.consent_acceptances (org_id, athlete_id, consent_form_id, accepted_version, status, accepted_by)
  values (sb.get('ORGA'), sb.get('RF'), '00000000-0000-0000-0000-0000000ccf01', 1, 'accepted', sb.get('CARLA'));
  update public.consent_forms set version = 2, body = 'new terms' where id = '00000000-0000-0000-0000-0000000ccf01';
  r := sb.run(sb.get('PRF'), sb.camp('ED5', 'r-n2'));
  v := sb.j(r);
  perform sb.ok(v->>'self_booked' = 'false' and v->>'reason' = 'consents',
                'N2: an acceptance of an older form version is not enough -> to the guardians (' || left(r, 100) || ')');
  perform sb.run(sb.get('PRF'), format('select public.player_request_cancel(%L)::text', v->>'consent_request_id'));
  insert into public.consent_acceptances (org_id, athlete_id, consent_form_id, accepted_version, status, accepted_by)
  values (sb.get('ORGA'), sb.get('RF'), '00000000-0000-0000-0000-0000000ccf01', 2, 'accepted', sb.get('CARLA'));
  r := sb.run(sb.get('PRF'), sb.camp('ED5', 'r-n2b'));
  perform sb.ok(sb.j(r)->>'self_booked' = 'true', 'N2: the current version on file -> self-booked (' || left(r, 100) || ')');
  update public.consent_forms set is_active = false where id = '00000000-0000-0000-0000-0000000ccf01';
end $$;

-- ===========================================================================
-- 109920 re-review fixes (PoC SR2-5, N1 adjustments). Fail on 109910.
-- ===========================================================================
select sb.put('LIA', '00000000-0000-0000-0000-0000000cda01');  -- other family (…062), surname of A14, ±1 year
select sb.put('PLIA', '00000000-0000-0000-0000-0000000cdb01');
select sb.put('X1', '00000000-0000-0000-0000-0000000cda02');   -- exact duplicate of RC in another family
select sb.put('X2', '00000000-0000-0000-0000-0000000cda03');
insert into auth.users (id, email, email_confirmed_at, raw_user_meta_data) values
  ('00000000-0000-0000-0000-0000000cdb01', 'sb-r-lia@example.test', now(), '{"full_name":"Synthetic R Lia"}');
update public.profiles set org_id = sb.get('ORGA') where id = sb.get('PLIA');
insert into public.athletes (id, org_id, family_id, first_name, last_name, dob, gender, status) values
  (sb.get('LIA'), sb.get('ORGA'), '00000000-0000-0000-0000-000000000062', 'Lia', 'Synthetic', current_date - interval '14 years 8 months', 'female', 'active');
do $$ begin perform public.ta_link_player(sb.get('LIA'), sb.get('PLIA'), sb.get('ORGA')); end $$;
insert into public.consent_acceptances (org_id, athlete_id, consent_form_id, accepted_version, status, accepted_by)
select sb.get('ORGA'), sb.get('LIA'), f.id, f.version, 'accepted', sb.get('OP')
  from public.consent_forms f where f.org_id = sb.get('ORGA') and f.is_active;

-- ---------------------------------------------------------------------------
-- R7. S4 (SR2-5): an unrelated child of another family is never locked
-- ---------------------------------------------------------------------------
do $$
declare r text; v jsonb;
begin
  r := sb.run(sb.get('CARLA'), format('select public.guardian_self_booking_set(%L, false)::text', sb.get('A14')));
  perform sb.ok(public.player_self_booking_state(sb.get('A14'))->>'reason' = 'guardian_off', 'S4: setup - Carla''s own child is off');
  r := sb.run(sb.get('PLIA'), 'select public.player_self_booking_status()::text');
  perform sb.ok(sb.j(r)->>'allowed' = 'true' and sb.j(r)->>'reason' = 'default_on',
                'S4: same surname, DOB within a year, ANOTHER family -> not affected (' || r || ')');
  r := sb.run(sb.get('PLIA'), sb.camp('ED2', 'r-s4'));
  perform sb.ok(sb.j(r)->>'self_booked' = 'true', 'S4: the unrelated child self-books (' || left(r, 80) || ')');
  -- an exact duplicate (first + last name + DOB) in another family still carries it ...
  insert into public.athletes (id, org_id, family_id, first_name, last_name, dob, gender, status)
  select x.id, a.org_id, '00000000-0000-0000-0000-000000000062', a.first_name, a.last_name, a.dob, a.gender, 'active'
    from public.athletes a cross join (values (sb.get('X1')), (sb.get('X2'))) x(id) where a.id = sb.get('RC');
  v := public.player_self_booking_state(sb.get('X1'));
  perform sb.ok(v->>'reason' = 'guardian_off' and (v->>'off_linked')::boolean and v->'off_by' = 'null'::jsonb,
                'S4: an exact duplicate in another family is paused, the other family''s guardian not exposed');
  v := sb.j(sb.run(sb.get('ADMIN'), format('select public.guardian_self_booking_view(%L)::text', sb.get('X1'))));
  perform sb.ok(v->>'off_by_name' is null and v->>'off_by_id' is null and (v->>'off_linked')::boolean
                and v->>'locked_by_other' = 'false' and v->>'can_turn_on' = 'true',
                'S4: the admin view shows "paused (linked record)", no name of another family (' || coalesce(v->>'off_by_name', 'null') || ')');
  -- ... and the child's own guardians lift it (app, or the assisted form naming them)
  r := sb.run(sb.get('G2'), format('select public.guardian_self_booking_set(%L, true)::text', sb.get('X1')));
  perform sb.ok(r like 'ERR:%NOT_GUARDIAN%', 'S4: a guardian of the other family cannot act on this child (' || r || ')');
  r := sb.run(sb.get('ADMIN'), format('select public.player_self_booking_admin_set(%L, %L, true, ''phone'', current_date, true)::text', sb.get('X1'), sb.get('OP')));
  perform sb.ok(sb.j(r)->>'allowed' = 'true', 'S4: the assisted form naming the child''s own guardian lifts it (' || left(r, 100) || ')');
  r := sb.run(sb.get('OP'), format('select public.guardian_self_booking_set(%L, true)::text', sb.get('X2')));
  perform sb.ok(sb.j(r)->>'allowed' = 'true', 'S4: the child''s own guardian lifts it in the app (' || left(r, 100) || ')');
  -- the same-family sibling rule and the same-login rule still apply (R3)
  perform sb.ok(public.player_self_booking_state(sb.get('RE'))->>'reason' = 'guardian_off'
                and public.player_self_booking_state(sb.get('RE'))->>'off_by' = sb.get('CARLA')::text,
                'S4: same family, DOB within a year -> still carried, lifted only by its guardian');
end $$;

-- ---------------------------------------------------------------------------
-- R8. N1: an adjustment (late fee, ...) is never payable by the player
-- ---------------------------------------------------------------------------
do $$
declare r text; v_inv uuid;
begin
  select g.invoice_id into v_inv from public.registrations g
   where g.athlete_id = sb.get('LIA') and g.camp_edition_id = sb.get('ED2');
  r := sb.run(sb.get('PLIA'), format('select public.player_invoice_payable(%L)::text', v_inv));
  perform sb.ok(r like 'OK:%', 'N1: setup - the own self-booked invoice is payable (' || left(r, 60) || ')');
  update public.invoices set adjustments_total = 25 where id = v_inv;
  r := sb.run(sb.get('PLIA'), format('select public.player_invoice_payable(%L)::text', v_inv));
  perform sb.ok(r like 'ERR:%NOT_FOUND%', 'N1: after a late fee (adjustment) the player may not pay it (' || left(r, 60) || ')');
  r := sb.run(sb.get('PLIA'), 'select public.player_requests()::text');
  perform sb.ok(r like 'OK:[%' and not exists (select 1 from jsonb_array_elements(sb.j(r)) x where x->'pay' <> 'null'::jsonb),
                'N1: no pay entry on the request either');
end $$;
