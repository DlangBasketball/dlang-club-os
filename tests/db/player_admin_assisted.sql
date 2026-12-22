-- ============================================================================
-- Player portal: admin-assisted set-up and approval (migration 20250420109860).
--   A  only an admin of the same club uses the admin functions (cross-tenant,
--      coach / finance / parent / player denied); input rules
--   B  the assisted consent record (guardian, recorded_by, channel, date,
--      version), audit, outbox of the guardians' notice, immutability
--   C  restore after a revoke: "most protective wins"
--   D  COPPA: US under-13 refused; US 13+ and CH allowed per approval age
--   E  admin pairing / invite give no approval; a minor's login is never a
--      staff or guardian login
--   F  a plain admin approve is refused
--   G  turning 18: guardians lose the coach thread, older messages included
-- Fixtures and sections 1-2 are those of tests/db/player_portal.sql (copied
-- through tests/db/player_portal_security.sql). SYNTHETIC DATA ONLY.
-- ============================================================================
\set ON_ERROR_STOP on
set client_min_messages = notice;

create schema pp;
grant usage on schema pp to authenticated, anon, service_role;
create table pp.ctx (k text primary key, v text);
grant all on pp.ctx to authenticated, anon, service_role;

create function pp.ok(p_cond boolean, p_msg text) returns void language plpgsql as $$
begin
  raise notice '%', case when coalesce(p_cond, false) then 'PASS — ' else 'FAIL — ' end || p_msg;
end $$;
create function pp.put(p_k text, p_v text) returns void language sql as $$
  insert into pp.ctx (k, v) values (p_k, p_v) on conflict (k) do update set v = excluded.v;
$$;
create function pp.get(p_k text) returns uuid language sql stable as $$ select v::uuid from pp.ctx where k = p_k $$;
create function pp.run(p uuid, p_sql text, p_role text default null) returns text language plpgsql as $$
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
create function pp.j(p_res text) returns jsonb language sql immutable as $$
  select case when p_res like 'OK:%' and p_res <> 'OK:<null>' then substr(p_res, 4)::jsonb end
$$;
create function pp.hash(p_token text) returns text language sql immutable as $$
  select encode(sha256(convert_to(p_token, 'UTF8')), 'hex')
$$;
create function pp.status(p_athlete uuid) returns text language sql stable as $$
  select status from public.player_accounts where athlete_id = p_athlete
$$;
grant execute on all functions in schema pp to authenticated, anon, service_role;

-- ---------------------------------------------------------------------------
-- Fixtures
-- ---------------------------------------------------------------------------
select pp.put('ORGA', '00000000-0000-0000-0000-000000000001');
select pp.put('ORGB', '10000000-0000-0000-0000-000000000002');
select pp.put('ADMIN', '00000000-0000-0000-0000-0000000000f1');
select pp.put('FIN', '00000000-0000-0000-0000-0000000000f2');
select pp.put('COACH', '00000000-0000-0000-0000-0000000000f3');
select pp.put('CARLA', '00000000-0000-0000-0000-0000000000f4');
select pp.put('MATEO', '00000000-0000-0000-0000-000000000071');
select pp.put('LUCAS', '00000000-0000-0000-0000-000000000072');
select pp.put('GIULIA', '00000000-0000-0000-0000-000000000074');
select pp.put('G2', '00000000-0000-0000-0000-00000000aa02');
select pp.put('P1', '00000000-0000-0000-0000-00000000aa11');
select pp.put('P3', '00000000-0000-0000-0000-00000000aa13');
select pp.put('P14', '00000000-0000-0000-0000-00000000aa14');
select pp.put('OP', '00000000-0000-0000-0000-00000000aa21');
select pp.put('MAN', '00000000-0000-0000-0000-00000000aa31');
select pp.put('PL', '00000000-0000-0000-0000-00000000aa41');
select pp.put('PSJ', '00000000-0000-0000-0000-00000000aa42');
select pp.put('BA', '10000000-0000-0000-0000-00000000aa91');
select pp.put('GB', '10000000-0000-0000-0000-00000000aa92');
select pp.put('PB', '10000000-0000-0000-0000-00000000aa93');
select pp.put('A14', '00000000-0000-0000-0000-00000000aa51');
select pp.put('A9', '00000000-0000-0000-0000-00000000aa52');
select pp.put('AB', '10000000-0000-0000-0000-00000000aa53');
select pp.put('FB', '10000000-0000-0000-0000-00000000aa61');
select pp.put('T', '00000000-0000-0000-0000-00000000aa71');
select pp.put('TB', '10000000-0000-0000-0000-00000000aa72');
select pp.put('E', '00000000-0000-0000-0000-00000000aa81');
select pp.put('EB', '10000000-0000-0000-0000-00000000aa82');
select pp.put('CAMP', '00000000-0000-0000-0000-00000000aac1');
select pp.put('ED', '00000000-0000-0000-0000-00000000aac2');
select pp.put('AG', '00000000-0000-0000-0000-00000000aac3');
select pp.put('OPT', '00000000-0000-0000-0000-00000000aac4');

insert into auth.users (id, email, email_confirmed_at, raw_user_meta_data) values
  ('00000000-0000-0000-0000-00000000aa02', 'pp-guardian2@example.test', now(), '{"full_name":"Synthetic Guardian Two"}'),
  ('00000000-0000-0000-0000-00000000aa11', 'pp-player1@example.test', now(), '{"full_name":"Synthetic Player One"}'),
  ('00000000-0000-0000-0000-00000000aa13', 'pp-player3@example.test', now(), '{"full_name":"Synthetic Player Three"}'),
  ('00000000-0000-0000-0000-00000000aa14', 'pp-player14@example.test', now(), '{"full_name":"Synthetic Player Fourteen"}'),
  ('00000000-0000-0000-0000-00000000aa21', 'pp-otherparent@example.test', now(), '{"full_name":"Synthetic Other Parent"}'),
  ('00000000-0000-0000-0000-00000000aa31', '00000000-0000-0000-0000-00000000aa31@players.invalid', now(), '{"full_name":"Synthetic Device"}'),
  ('00000000-0000-0000-0000-00000000aa41', 'pp-legacy@example.test', now(), '{"full_name":"Synthetic Legacy"}'),
  ('00000000-0000-0000-0000-00000000aa42', 'pp-selfjoin@example.test', now(), '{"full_name":"Synthetic Selfjoin"}'),
  ('10000000-0000-0000-0000-00000000aa91', 'pp-admin-b@example.test', now(), '{"full_name":"Synthetic Admin B"}'),
  ('10000000-0000-0000-0000-00000000aa92', 'pp-guardian-b@example.test', now(), '{"full_name":"Synthetic Guardian B"}'),
  ('10000000-0000-0000-0000-00000000aa93', 'pp-player-b@example.test', now(), '{"full_name":"Synthetic Player B"}');

update public.profiles set org_id = '00000000-0000-0000-0000-000000000001'
 where id in ('00000000-0000-0000-0000-00000000aa02', '00000000-0000-0000-0000-00000000aa11', '00000000-0000-0000-0000-00000000aa13',
              '00000000-0000-0000-0000-00000000aa14', '00000000-0000-0000-0000-00000000aa21', '00000000-0000-0000-0000-00000000aa41');
update public.profiles set org_id = '10000000-0000-0000-0000-000000000002'
 where id in ('10000000-0000-0000-0000-00000000aa91', '10000000-0000-0000-0000-00000000aa92', '10000000-0000-0000-0000-00000000aa93');
insert into public.staff_roles (org_id, profile_id, role) values
  ('10000000-0000-0000-0000-000000000002', '10000000-0000-0000-0000-00000000aa91', 'admin');
insert into public.family_members (family_id, profile_id, relation, is_primary) values
  ('00000000-0000-0000-0000-000000000061', '00000000-0000-0000-0000-00000000aa02', 'guardian', false),
  ('00000000-0000-0000-0000-000000000062', '00000000-0000-0000-0000-00000000aa21', 'guardian', true),
  ('00000000-0000-0000-0000-000000000063', '00000000-0000-0000-0000-00000000aa02', 'guardian', true);
insert into public.families (id, org_id, name, contact_email) values
  ('10000000-0000-0000-0000-00000000aa61', '10000000-0000-0000-0000-000000000002', 'Synthetic B Family', 'pp-guardian-b@example.test');
insert into public.family_members (family_id, profile_id, relation, is_primary) values
  ('10000000-0000-0000-0000-00000000aa61', '10000000-0000-0000-0000-00000000aa92', 'guardian', true);
-- 20250420109870 (N1): an assisted approval names only a guardian of 24 h+;
-- the fixture guardians are established ones.
update public.family_members set created_at = now() - interval '3 days';
insert into public.athletes (id, org_id, family_id, first_name, last_name, dob, gender, status) values
  ('00000000-0000-0000-0000-00000000aa51', '00000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-000000000061', 'Noa', 'Synthetic', current_date - interval '14 years 2 months', 'female', 'active'),
  ('00000000-0000-0000-0000-00000000aa52', '00000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-000000000061', 'Lea', 'Synthetic', current_date - interval '9 years 2 months', 'female', 'active'),
  ('10000000-0000-0000-0000-00000000aa53', '10000000-0000-0000-0000-000000000002', '10000000-0000-0000-0000-00000000aa61', 'Bo', 'Synthetic', current_date - interval '14 years 2 months', 'male', 'active');
insert into public.teams (id, org_id, name) values
  ('00000000-0000-0000-0000-00000000aa71', '00000000-0000-0000-0000-000000000001', 'Synthetic U14'),
  ('10000000-0000-0000-0000-00000000aa72', '10000000-0000-0000-0000-000000000002', 'Synthetic B U14');
insert into public.team_memberships (org_id, team_id, athlete_id, jersey_number, position, joined_on) values
  ('00000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-00000000aa71', '00000000-0000-0000-0000-000000000071', 7, 'guard', current_date - 30),
  ('00000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-00000000aa71', '00000000-0000-0000-0000-00000000aa51', 9, 'wing', current_date - 30),
  ('00000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-00000000aa71', '00000000-0000-0000-0000-000000000072', 11, 'center', current_date - 30),
  ('10000000-0000-0000-0000-000000000002', '10000000-0000-0000-0000-00000000aa72', '10000000-0000-0000-0000-00000000aa53', 4, 'guard', current_date - 30);
insert into public.team_coaches (org_id, team_id, coach_id) values
  ('00000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-00000000aa71', '00000000-0000-0000-0000-000000000011');
insert into public.events (id, org_id, team_id, type, title, starts_at, ends_at) values
  ('00000000-0000-0000-0000-00000000aa81', '00000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-00000000aa71', 'training', 'Synthetic practice', now() + interval '1 day', now() + interval '1 day 90 minutes'),
  ('10000000-0000-0000-0000-00000000aa82', '10000000-0000-0000-0000-000000000002', '10000000-0000-0000-0000-00000000aa72', 'training', 'Synthetic B practice', now() + interval '1 day', now() + interval '1 day 90 minutes');

-- Paid camp of org A (for player requests).
do $$
declare s date := current_date + 40;
begin
  insert into public.programs (id, org_id, slug, name, kind, price_chf, is_public, is_active, status, currency, min_age, max_age)
  values (pp.get('CAMP'), pp.get('ORGA'), 'pp-camp', 'Synthetic Player Camp', 'camp', 0, true, true, 'published', 'CHF', 8, 16);
  insert into public.camp_editions (id, org_id, program_id, name, starts_on, ends_on, capacity, status)
  values (pp.get('ED'), pp.get('ORGA'), pp.get('CAMP'), 'PW1', s, s + 6, 10, 'published');
  insert into public.camp_age_groups (id, org_id, program_id, label, min_age, max_age)
  values (pp.get('AG'), pp.get('ORGA'), pp.get('CAMP'), '8-16', 8, 16);
  insert into public.camp_price_options (id, org_id, program_id, edition_id, label, days_count, includes_lunch, price)
  values (pp.get('OPT'), pp.get('ORGA'), pp.get('CAMP'), null, 'Full week', 5, true, 250);
end $$;

-- A minor player DM without a guardian (checked at once, then deferred again).
create function pp.no_guardian_case() returns text language plpgsql as $$
declare v_c uuid; v_msg text;
begin
  begin
    insert into public.msg_conversations (org_id, kind, athlete_id, family_id, created_by)
    values (pp.get('ORGA'), 'direct', pp.get('A14'), '00000000-0000-0000-0000-000000000061', pp.get('COACH')) returning id into v_c;
    insert into public.msg_participants (org_id, conversation_id, profile_id, side) values (pp.get('ORGA'), v_c, pp.get('P14'), 'player');
    insert into public.msg_participants (org_id, conversation_id, profile_id, side) values (pp.get('ORGA'), v_c, pp.get('COACH'), 'staff');
    set constraints all immediate;
    raise exception 'INSERTED';
  exception when others then
    get stacked diagnostics v_msg = message_text;
    set constraints all deferred;
    return v_msg;
  end;
end $$;
create function pp.keys(p_request uuid) returns jsonb language sql stable as $$
  select jsonb_build_object('accepted_keys', coalesce(jsonb_agg(f->>'key'), '[]'::jsonb))
    from public.guardian_consent_requests r, jsonb_array_elements(r.consent_forms) f where r.id = p_request
$$;
grant execute on all functions in schema pp to authenticated, anon, service_role;

-- ===========================================================================
-- 1. Flag OFF: unchanged behaviour; every link path creates the account
-- ===========================================================================
do $$
declare r text;
begin
  perform pp.ok(not public.player_portal_on(pp.get('ORGA')) and not public.player_portal_on(pp.get('ORGB')),
                'flag: player_portal is off by default (no plan includes it; club switch off)');
  perform pp.ok(public.ta_link_player(pp.get('GIULIA'), pp.get('PL'), pp.get('ORGA')), 'flag off: ta_link_player links (invitation / admin path)');
  perform pp.ok(pp.status(pp.get('GIULIA')) = 'active', 'flag off: the account is active at once (today''s behaviour)');
  perform pp.ok(pp.run(pp.get('PL'), 'select public.is_player()::text') = 'OK:true', 'flag off: is_player() true');
  perform pp.ok((select method from public.player_accounts where athlete_id = pp.get('GIULIA')) = 'email', 'flag off: method email');
  -- self-join path (12-17, no family yet)
  r := pp.run(pp.get('PSJ'), $q$select public.player_self_join('dlang', jsonb_build_object('first_name','Sami','last_name','Synthjoin',
         'dob', (current_date - interval '13 years 1 month')::date, 'gender','male','guardian_name','Synthetic Mum',
         'guardian_email','pp-mum@example.test'))::text$q$);
  perform pp.ok(r like 'OK:%', 'self-join: works (' || left(r, 120) || ')');
  perform pp.ok(exists (select 1 from public.player_accounts pa where pa.profile_id = pp.get('PSJ') and pa.method = 'self_join' and pa.status = 'active'),
                'self-join: player_accounts row, method self_join, active');
  -- backfill semantics: a row exists for every link
  perform pp.ok(not exists (select 1 from public.athletes a where a.player_profile_id is not null
                              and not exists (select 1 from public.player_accounts pa where pa.athlete_id = a.id)),
                'backfill: every linked athlete has a player_accounts row');
end $$;

-- Enable: org A has complimentary_all (feature on) -> the club switch decides;
-- org B gets a platform grant + the switch.
do $$ begin
  perform pp.ok(public._org_feature_enabled(pp.get('ORGA'), 'player_portal') and not public.player_portal_on(pp.get('ORGA')),
                'flag: a complimentary_all club still needs the club switch (safe release)');
end $$;
insert into public.org_feature_grants (org_id, feature_key, kind) values
  ('10000000-0000-0000-0000-000000000002', 'player_portal', 'complimentary');
insert into public.app_settings (org_id, settings) values
  ('00000000-0000-0000-0000-000000000001', '{"player_portal_enabled":"true"}'),
  ('10000000-0000-0000-0000-000000000002', '{"player_portal_enabled":"true"}')
on conflict (org_id) do update set settings = coalesce(public.app_settings.settings, '{}'::jsonb) || excluded.settings;

-- ===========================================================================
-- 2. Flag ON: pending under the approval age; pending reads nothing
-- ===========================================================================
do $$
declare r text; n int;
begin
  perform pp.ok(public.player_portal_on(pp.get('ORGA')), 'flag: on after the platform grant');
  perform pp.ok(pp.run(pp.get('PL'), 'select public.is_player()::text') = 'OK:true', 'flag on: an existing active account keeps working');
  r := pp.run(pp.get('ADMIN'), format('select public.athlete_player_link(%L, %L)::text', pp.get('MATEO'), pp.get('P1')));
  perform pp.ok(r like 'OK:%', 'link: admin links Mateo (10) to a login');
  perform pp.ok(pp.status(pp.get('MATEO')) = 'pending', 'approval: under 12 -> pending');
  perform pp.ok((select approval_required and expires_at > now() + interval '13 days' from public.player_accounts where athlete_id = pp.get('MATEO')),
                'approval: approval_required, expires in 14 days');
  perform pp.ok(pp.run(pp.get('P1'), 'select public.is_player()::text') = 'OK:false', 'pending: is_player() false');
  perform pp.ok(pp.run(pp.get('P1'), 'select public.has_player_login()::text') = 'OK:true', 'pending: keeps the player app (has_player_login)');
  perform pp.ok(pp.run(pp.get('CARLA'), 'select public.has_player_login()::text') = 'OK:false', 'has_player_login: false for a guardian');
  perform pp.ok(pp.j(pp.run(pp.get('P1'), 'select public.player_account_state()::text'))->>'status' = 'pending',
                'pending: player_account_state() says pending (waiting screen)');
  perform pp.ok(pp.run(pp.get('P1'), format('select count(*)::text from public.events where id = %L', pp.get('E'))) = 'OK:0', 'pending: reads 0 events');
  perform pp.ok(pp.run(pp.get('P1'), 'select count(*)::text from public.event_rsvps') = 'OK:0', 'pending: reads 0 RSVPs');
  perform pp.ok(pp.run(pp.get('P1'), 'select public.player_booking_overview()::text') like 'ERR:%', 'pending: bookings refused');
  perform pp.ok(pp.run(pp.get('P1'), 'select count(*)::text from public.msg_inbox()') = 'OK:0', 'pending: 0 channels / threads');
  perform pp.ok(pp.run(pp.get('P1'), format('select count(*)::text from public.player_team_roster(%L)', pp.get('T'))) = 'OK:0', 'pending: roster 0 rows');
  perform pp.ok(pp.run(pp.get('P1'), 'select public.player_schedule(current_date, current_date + 6)::text') like 'ERR:%NOT_ACTIVE%', 'pending: schedule refused');
  perform pp.ok(pp.run(pp.get('P1'), format('select public.set_event_rsvp(%L, %L, ''going'', null)::text', pp.get('E'), pp.get('MATEO'))) like 'ERR:%',
                'pending: cannot RSVP');
end $$;

-- Shorthand: the assisted call as SQL text.
create function pp.assist(p_athlete uuid, p_guardian uuid, p_channel text default 'phone', p_on date default current_date,
                          p_note text default null, p_ok boolean default true) returns text language sql stable as $$
  select format('select public.player_account_assisted_approve(%L, %L, %L, %L, %L, %L)::text',
                p_athlete, p_guardian, p_channel, p_on, p_note, p_ok)
$$;
grant execute on all functions in schema pp to authenticated, anon, service_role;

-- ===========================================================================
-- A. Who may use the admin functions; input rules
-- ===========================================================================
begin;
do $$
declare r text; v jsonb;
begin
  -- Mateo (10, CH club) is pending after section 2; Carla and guardian 2 are his guardians.
  perform pp.ok(pp.status(pp.get('MATEO')) = 'pending', 'A setup: Mateo pending');
  perform pp.ok(pp.run(pp.get('BA'), pp.assist(pp.get('MATEO'), pp.get('CARLA'))) like 'ERR:%NOT_AUTHORIZED%',
                'A: an org-B admin cannot approve an org-A athlete (cross-tenant)');
  perform pp.ok(pp.run(pp.get('COACH'), pp.assist(pp.get('MATEO'), pp.get('CARLA'))) like 'ERR:%NOT_AUTHORIZED%', 'A: a coach is refused');
  perform pp.ok(pp.run(pp.get('FIN'), pp.assist(pp.get('MATEO'), pp.get('CARLA'))) like 'ERR:%NOT_AUTHORIZED%', 'A: finance is refused');
  perform pp.ok(pp.run(pp.get('CARLA'), pp.assist(pp.get('MATEO'), pp.get('CARLA'))) like 'ERR:%NOT_AUTHORIZED%',
                'A: a parent (even the guardian) cannot use the admin form');
  perform pp.ok(pp.run(pp.get('P1'), pp.assist(pp.get('MATEO'), pp.get('CARLA'))) like 'ERR:%NOT_AUTHORIZED%', 'A: the player is refused');
  perform pp.ok(pp.run(null, pp.assist(pp.get('MATEO'), pp.get('CARLA'))) like 'ERR:%', 'A: signed out is refused');
  perform pp.ok(pp.run(pp.get('ADMIN'), pp.assist(pp.get('MATEO'), pp.get('OP'))) like 'ERR:%GUARDIAN_MISMATCH%',
                'A: the named guardian must belong to the athlete (another family''s parent refused)');
  perform pp.ok(pp.run(pp.get('ADMIN'), pp.assist(pp.get('MATEO'), pp.get('GB'))) like 'ERR:%GUARDIAN_MISMATCH%',
                'A: another club''s guardian refused');
  perform pp.ok(pp.run(pp.get('ADMIN'), pp.assist(pp.get('MATEO'), pp.get('ADMIN'))) like 'ERR:%GUARDIAN_MISMATCH%',
                'A: the admin cannot name themselves');
  perform pp.ok(pp.run(pp.get('ADMIN'), pp.assist(pp.get('MATEO'), pp.get('CARLA'), 'phone', current_date, null, false)) like 'ERR:%CONSENT_REQUIRED%',
                'A: the confirmation tick is mandatory');
  perform pp.ok(pp.run(pp.get('ADMIN'), pp.assist(pp.get('MATEO'), pp.get('CARLA'), 'phone', current_date + 2)) like 'ERR:%DATE_IN_FUTURE%',
                'A: the confirmation date cannot be in the future');
  perform pp.ok(pp.run(pp.get('ADMIN'), pp.assist(pp.get('MATEO'), pp.get('CARLA'), 'sms')) like 'ERR:%INVALID_INPUT%', 'A: unknown channel refused');
  perform pp.ok(pp.run(pp.get('ADMIN'), pp.assist(pp.get('MATEO'), pp.get('CARLA'), 'phone', current_date, repeat('x', 301))) like 'ERR:%INVALID_INPUT%',
                'A: a note over 300 characters is refused');
  perform pp.ok(pp.run(pp.get('ADMIN'), pp.assist(pp.get('A14'), pp.get('CARLA'))) like 'ERR:%NO_LOGIN%', 'A: no login yet -> NO_LOGIN');
  perform pp.ok(pp.status(pp.get('MATEO')) = 'pending'
                and not exists (select 1 from public.player_account_assisted_consents)
                and not exists (select 1 from public.consent_acceptances ca join public.consent_forms f on f.id = ca.consent_form_id
                                 where ca.athlete_id = pp.get('MATEO') and f.key = 'player_account'),
                'A: refused calls changed nothing');
  -- Reads
  v := pp.j(pp.run(pp.get('ADMIN'), format('select public.player_account_admin_view(%L)::text', pp.get('MATEO'))));
  perform pp.ok(v->>'status' = 'pending' and (v->>'has_login')::boolean and (v->>'feature_on')::boolean, 'A: admin view shows the pending account');
  perform pp.ok(jsonb_array_length(v->'guardians') = 2
                and v->'guardians' @> jsonb_build_array(jsonb_build_object('profile_id', pp.get('CARLA')), jsonb_build_object('profile_id', pp.get('G2')))
                and not (v->'guardians' @> jsonb_build_array(jsonb_build_object('profile_id', pp.get('OP')))),
                'A: admin view lists only this athlete''s guardians');
  perform pp.ok(not (v::text ilike '%@%'), 'A: admin view carries no e-mail address');
  perform pp.ok(pp.run(pp.get('BA'), format('select public.player_account_admin_view(%L)::text', pp.get('MATEO'))) like 'ERR:%NOT_AUTHORIZED%'
                and pp.run(pp.get('COACH'), format('select public.player_account_admin_view(%L)::text', pp.get('MATEO'))) like 'ERR:%NOT_AUTHORIZED%'
                and pp.run(pp.get('FIN'), format('select public.player_account_admin_view(%L)::text', pp.get('MATEO'))) like 'ERR:%NOT_AUTHORIZED%'
                and pp.run(pp.get('CARLA'), format('select public.player_account_admin_view(%L)::text', pp.get('MATEO'))) like 'ERR:%NOT_AUTHORIZED%',
                'A: admin view refused to org-B admin, coach, finance and parent');
  r := pp.run(pp.get('ADMIN'), 'select public.player_accounts_admin_list(''pending'', null, 50)::text');
  perform pp.ok(pp.j(r) @> jsonb_build_array(jsonb_build_object('athlete_id', pp.get('MATEO'), 'status', 'pending')), 'A: pending list shows Mateo');
  perform pp.ok(pp.j(pp.run(pp.get('ADMIN'), 'select public.player_accounts_admin_list(''pending'', ''Lopes'', 50)::text')) @> jsonb_build_array(jsonb_build_object('athlete_id', pp.get('MATEO')))
                and pp.run(pp.get('ADMIN'), 'select public.player_accounts_admin_list(''pending'', ''zz-nobody'', 50)::text') = 'OK:[]',
                'A: the list filters by name / family');
  perform pp.ok(pp.run(pp.get('BA'), 'select public.player_accounts_admin_list(''all'', null, 50)::text') not like '%' || pp.get('MATEO')::text || '%',
                'A: org-B admin list has no org-A player (cross-tenant)');
  perform pp.ok(pp.run(pp.get('COACH'), 'select public.player_accounts_admin_list(''pending'', null, 50)::text') like 'ERR:%NOT_AUTHORIZED%'
                and pp.run(pp.get('FIN'), 'select public.player_accounts_admin_list(''pending'', null, 50)::text') like 'ERR:%NOT_AUTHORIZED%'
                and pp.run(pp.get('CARLA'), 'select public.player_accounts_admin_list(''pending'', null, 50)::text') like 'ERR:%NOT_AUTHORIZED%',
                'A: the list is refused to coach, finance and parent');
  perform pp.ok(pp.run(pp.get('ADMIN'), 'select public.player_accounts_admin_list(''bogus'', null, 50)::text') like 'ERR:%INVALID_INPUT%', 'A: unknown status filter refused');
  -- Direct writes to the record table: never.
  perform pp.ok(pp.run(pp.get('ADMIN'), format($q$insert into public.player_account_assisted_consents (org_id, athlete_id, kind, channel, confirmed_on, consent_version)
         values (%L, %L, 'approve', 'phone', current_date, 1) returning id::text$q$, pp.get('ORGA'), pp.get('MATEO'))) like 'ERR:%',
                'A: an admin cannot insert an assisted consent directly');
  perform pp.ok(pp.run(null, 'select public.player_assisted_notices_due(10)::text') like 'ERR:%'
                and pp.run(pp.get('ADMIN'), 'select public.player_assisted_notices_due(10)::text') like 'ERR:%',
                'A: the outbox claim is service-role only');
end $$;
rollback;

-- ===========================================================================
-- B. The assisted consent record, audit, outbox, immutability
-- ===========================================================================
begin;
do $$
declare r text; v_id uuid; x public.player_account_assisted_consents%rowtype; n int;
begin
  r := pp.run(pp.get('ADMIN'), pp.assist(pp.get('MATEO'), pp.get('G2'), 'paper_form', current_date - 3, 'Signed form at the front desk'));
  perform pp.ok(pp.j(r)->>'status' = 'active' and pp.j(r)->>'kind' = 'approve', 'B: assisted approval activates (' || left(r, 80) || ')');
  select * into x from public.player_account_assisted_consents where athlete_id = pp.get('MATEO');
  perform pp.ok(x.method = 'admin_assisted' and x.guardian_profile_id = pp.get('G2') and x.recorded_by = pp.get('ADMIN')
                and x.channel = 'paper_form' and x.confirmed_on = current_date - 3 and x.consent_version = 1
                and x.account_profile_id = pp.get('P1') and x.note = 'Signed form at the front desk',
                'B: record = admin_assisted, the chosen guardian, recorded_by the admin, channel, date, version');
  perform pp.ok(exists (select 1 from public.consent_acceptances ca join public.consent_forms f on f.id = ca.consent_form_id
                         where ca.id = x.consent_acceptance_id and f.key = 'player_account' and ca.accepted_by = pp.get('G2')
                           and ca.recorded_by = pp.get('ADMIN') and ca.source = 'paper' and ca.accepted_version = 1
                           and ca.accepted_at::date between current_date - 4 and current_date - 2),
                'B: consent_acceptances row in the guardian''s name, recorded_by the admin, dated the confirmation');
  perform pp.ok((select approved_by = pp.get('G2') and approved_at is not null and consent_version = 1 and expires_at is null
                   from public.player_accounts where athlete_id = pp.get('MATEO')),
                'B: account approved_by the guardian who consented');
  perform pp.ok(exists (select 1 from public.audit_logs where target_id = pp.get('MATEO') and action = 'player.account.assisted_approve'
                         and actor_id = pp.get('ADMIN') and new_data->>'method' = 'admin_assisted'
                         and new_data->>'guardian_profile_id' = pp.get('G2')::text and new_data->>'channel' = 'paper_form'
                         and not (new_data ? 'note')),
                'B: audit-logged (no note text in the audit)');
  perform pp.ok(pp.run(pp.get('P1'), 'select public.is_player()::text') = 'OK:true', 'B: the player is live');
  perform pp.ok(not exists (select 1 from public.parental_consents where athlete_id = pp.get('MATEO')), 'B: CH club: no COPPA record');
  -- Reads of the record
  perform pp.ok(pp.run(pp.get('ADMIN'), 'select count(*)::text from public.player_account_assisted_consents') = 'OK:1', 'B: the club admin reads the record');
  perform pp.ok(pp.run(pp.get('BA'), 'select count(*)::text from public.player_account_assisted_consents') = 'OK:0'
                and pp.run(pp.get('CARLA'), 'select count(*)::text from public.player_account_assisted_consents') = 'OK:0'
                and pp.run(pp.get('COACH'), 'select count(*)::text from public.player_account_assisted_consents') = 'OK:0'
                and pp.run(pp.get('P1'), 'select count(*)::text from public.player_account_assisted_consents') = 'OK:0',
                'B: org-B admin, parent, coach and player read no record');
  v_id := x.id;
  -- Outbox: the guardians' notice is queued, claimed once.
  perform pp.ok(x.notice_sent_at is null, 'B: guardians'' notice queued (outbox row)');
  r := pp.run(null, 'select public.player_assisted_notices_due(10)::text', 'svc');
  perform pp.ok(pp.j(r) @> jsonb_build_array(jsonb_build_object('id', v_id, 'org_id', pp.get('ORGA'), 'athlete_id', pp.get('MATEO'),
                                                                 'channel', 'paper_form', 'guardian_name', 'Synthetic Guardian Two')),
                'B: the service claims the notice (club, child, guardian name, channel)');
  perform pp.ok(pp.run(null, 'select public.player_assisted_notices_due(10)::text', 'svc') = 'OK:[]', 'B: a claimed notice is not sent twice');
  perform pp.ok((select guardians_notified_at is not null from public.player_accounts where athlete_id = pp.get('MATEO'))
                and not (pp.j(pp.run(null, 'select public.player_accounts_to_notify(100)::text', 'svc')) @> jsonb_build_array(jsonb_build_object('athlete_id', pp.get('MATEO')))),
                'B: no second "new login" notice on top of the assisted one');
  -- Immutable record
  perform pp.ok(pp.run(null, format('update public.player_account_assisted_consents set channel = ''phone'' where id = %L returning id::text', v_id), 'svc') like 'ERR:%IMMUTABLE%',
                'B: the record cannot be edited (even by the service role)');
  perform pp.ok(pp.run(null, format('delete from public.player_account_assisted_consents where id = %L returning id::text', v_id), 'svc') like 'ERR:%IMMUTABLE%',
                'B: the record cannot be deleted');
  -- Replay: nothing new
  select count(*) into n from public.consent_acceptances where athlete_id = pp.get('MATEO');
  r := pp.run(pp.get('ADMIN'), pp.assist(pp.get('MATEO'), pp.get('CARLA')));
  perform pp.ok((pp.j(r)->>'replayed')::boolean and (select count(*) from public.consent_acceptances where athlete_id = pp.get('MATEO')) = n
                and (select count(*) from public.player_account_assisted_consents) = 1,
                'B: an already approved account is a no-op');
end $$;
rollback;

-- ===========================================================================
-- C. Restore after a revoke: most protective wins
-- ===========================================================================
begin;
do $$
declare r text; v jsonb;
begin
  perform pp.ok(pp.j(pp.run(pp.get('CARLA'), format('select public.player_account_approve(%L)::text', pp.get('MATEO'))))->>'status' = 'active', 'C setup: Carla approves');
  perform pp.ok(pp.j(pp.run(pp.get('G2'), format('select public.player_account_revoke(%L, ''not now'')::text', pp.get('MATEO'))))->>'status' = 'revoked', 'C setup: guardian 2 revokes');
  v := pp.j(pp.run(pp.get('ADMIN'), format('select public.player_account_admin_view(%L)::text', pp.get('MATEO'))));
  perform pp.ok(v->>'status' = 'revoked' and v->>'revoked_by' = 'guardian' and (v->>'restore_needs_form')::boolean and (v->>'has_login')::boolean
                and v->'guardians' @> jsonb_build_array(jsonb_build_object('profile_id', pp.get('G2'), 'can_confirm', true, 'is_revoker', true),
                                                        jsonb_build_object('profile_id', pp.get('CARLA'), 'can_confirm', false)),
                'C: admin view: only the revoking guardian can be named');
  perform pp.ok(position('not now' in v::text) = 0, 'C: admin view does not show the typed revoke reason');
  perform pp.ok(pp.run(pp.get('ADMIN'), pp.assist(pp.get('MATEO'), pp.get('CARLA'))) like 'ERR:%RESTORE_GUARDIAN_ONLY%',
                'C: the admin cannot override the revoking guardian by naming the other guardian');
  perform pp.ok(pp.status(pp.get('MATEO')) = 'revoked', 'C: still revoked');
  perform pp.ok(pp.run(pp.get('ADMIN'), format('select public.player_pair_create_admin(%L, %L)::text', pp.get('MATEO'), pp.hash('c-pair'))) like 'ERR:%RESTORE_REQUIRED%',
                'C: no admin pairing over a guardian''s revoke');
  perform pp.ok(pp.run(pp.get('ADMIN'), format('select public.player_account_approve(%L)::text', pp.get('MATEO'))) like 'ERR:%ASSISTED_FORM_REQUIRED%',
                'C: no plain admin re-approve');
  r := pp.run(pp.get('ADMIN'), pp.assist(pp.get('MATEO'), pp.get('G2'), 'in_person'));
  perform pp.ok(pp.j(r)->>'status' = 'active' and pp.j(r)->>'kind' = 'restore', 'C: restore naming the revoking guardian works');
  perform pp.ok((select kind = 'restore' and guardian_profile_id = pp.get('G2') from public.player_account_assisted_consents where athlete_id = pp.get('MATEO')),
                'C: the restore is recorded as kind restore');
end $$;
rollback;

begin;
do $$
declare r text;
begin
  -- Revoked by staff: any guardian may be named.
  perform pp.run(pp.get('CARLA'), format('select public.player_account_approve(%L)::text', pp.get('MATEO')));
  perform pp.ok(pp.j(pp.run(pp.get('ADMIN'), format('select public.player_account_revoke(%L)::text', pp.get('MATEO'))))->>'status' = 'revoked', 'C setup: the admin revokes');
  perform pp.ok(pp.j(pp.run(pp.get('ADMIN'), pp.assist(pp.get('MATEO'), pp.get('G2'))))->>'status' = 'active',
                'C: after a staff revoke, any guardian of the athlete can be named');
end $$;
rollback;

begin;
do $$
declare r text;
begin
  -- Revoked from the family-contact e-mail link (nobody known): only the guardian whose login is that address.
  update public.families set contact_email = 'carla.lopes@gmail.com' where id = '00000000-0000-0000-0000-000000000061';
  perform pp.run(pp.get('CARLA'), format('select public.player_account_approve(%L)::text', pp.get('MATEO')));
  perform pp.ok(pp.run(null, format('select public.player_account_issue_token(%L,%L,''revoke'',%L,null)::text', pp.get('MATEO'), pp.get('ORGA'), pp.hash('c-link')), 'svc') like 'OK:%',
                'C setup: family-contact revoke link');
  perform pp.ok(pp.j(pp.run(null, format('select public.player_account_revoke_token(%L)::text', pp.hash('c-link'))))->>'status' = 'revoked',
                'C setup: revoked from the link, signed out');
  perform pp.ok(pp.run(pp.get('ADMIN'), pp.assist(pp.get('MATEO'), pp.get('G2'))) like 'ERR:%RESTORE_GUARDIAN_ONLY%',
                'C: family-contact revoke: a guardian who is not the contact cannot be named');
  perform pp.ok(pp.j(pp.run(pp.get('ADMIN'), pp.assist(pp.get('MATEO'), pp.get('CARLA'))))->>'status' = 'active',
                'C: family-contact revoke: the guardian whose login is the contact address can be named');
end $$;
rollback;

-- ===========================================================================
-- D. COPPA (US club, org B) and approval-age rules
-- ===========================================================================
begin;
do $$
declare r text;
begin
  insert into public.athletes (id, org_id, family_id, first_name, last_name, dob, gender, status)
  values ('10000000-0000-0000-0000-00000000ab02', pp.get('ORGB'), pp.get('FB'), 'Kit', 'Synthetic', current_date - interval '10 years', 'male', 'active');
  update public.athletes set player_profile_id = pp.get('PB') where id = '10000000-0000-0000-0000-00000000ab02';
  perform pp.ok(pp.status('10000000-0000-0000-0000-00000000ab02') = 'pending' and public.org_requires_vpc(pp.get('ORGB')), 'D setup: US under-13 pending');
  r := pp.run(pp.get('BA'), pp.assist('10000000-0000-0000-0000-00000000ab02', pp.get('GB'), 'in_person'));
  perform pp.ok(r like 'ERR:%GUARDIAN_REQUIRED%', 'D: US under-13: assisted activation refused (only a parent can approve)');
  perform pp.ok(pp.status('10000000-0000-0000-0000-00000000ab02') = 'pending'
                and not exists (select 1 from public.parental_consents where athlete_id = '10000000-0000-0000-0000-00000000ab02')
                and not exists (select 1 from public.player_account_assisted_consents where athlete_id = '10000000-0000-0000-0000-00000000ab02'),
                'D: nothing written for the refused US under-13');
  perform pp.ok((pp.j(pp.run(pp.get('BA'), 'select public.player_account_admin_view(''10000000-0000-0000-0000-00000000ab02'')::text'))->>'guardian_only')::boolean,
                'D: admin view flags guardian-only (COPPA)');
  perform pp.ok(pp.run(pp.get('ADMIN'), pp.assist('10000000-0000-0000-0000-00000000ab02', pp.get('GB'))) like 'ERR:%NOT_AUTHORIZED%',
                'D: an org-A admin cannot touch an org-B athlete (cross-tenant)');
end $$;
rollback;

begin;
do $$
declare r text;
begin
  -- US 14-year-old (Bo): above the COPPA age; a staff revoke can be restored with the form.
  update public.athletes set player_profile_id = pp.get('PB') where id = pp.get('AB');
  perform pp.ok(pp.status(pp.get('AB')) = 'active', 'D setup: Bo (14, US) active');
  perform pp.ok(pp.j(pp.run(pp.get('BA'), format('select public.player_account_revoke(%L)::text', pp.get('AB'))))->>'status' = 'revoked', 'D setup: org-B admin revokes');
  r := pp.run(pp.get('BA'), pp.assist(pp.get('AB'), pp.get('GB'), 'email'));
  perform pp.ok(pp.j(r)->>'status' = 'active', 'D: US 13+: assisted restore allowed (' || left(r, 60) || ')');
  perform pp.ok(exists (select 1 from public.player_account_assisted_consents where athlete_id = pp.get('AB') and org_id = pp.get('ORGB')
                          and guardian_profile_id = pp.get('GB') and recorded_by = pp.get('BA')),
                'D: org-B record in org B');
  perform pp.ok(pp.run(pp.get('ADMIN'), 'select count(*)::text from public.player_account_assisted_consents') = 'OK:0',
                'D: org-A admin reads no org-B record (cross-tenant)');
end $$;
rollback;

-- ===========================================================================
-- E. Admin set-up: pairing code / e-mail invite give no approval
-- ===========================================================================
begin;
do $$
declare r text; i int; c public.player_pairing_codes%rowtype;
begin
  -- Lea (A9, 9, CH): the admin makes a code for the family.
  perform pp.ok(pp.run(pp.get('COACH'), format('select public.player_pair_create_admin(%L, %L)::text', pp.get('A9'), pp.hash('e-x1'))) like 'ERR:%NOT_AUTHORIZED%'
                and pp.run(pp.get('FIN'), format('select public.player_pair_create_admin(%L, %L)::text', pp.get('A9'), pp.hash('e-x2'))) like 'ERR:%NOT_AUTHORIZED%'
                and pp.run(pp.get('CARLA'), format('select public.player_pair_create_admin(%L, %L)::text', pp.get('A9'), pp.hash('e-x3'))) like 'ERR:%NOT_AUTHORIZED%'
                and pp.run(pp.get('BA'), format('select public.player_pair_create_admin(%L, %L)::text', pp.get('A9'), pp.hash('e-x4'))) like 'ERR:%NOT_AUTHORIZED%',
                'E: admin pairing refused to coach, finance, parent and org-B admin');
  r := pp.run(pp.get('ADMIN'), format('select public.player_pair_create_admin(%L, %L)::text', pp.get('A9'), pp.hash('e-code')));
  perform pp.ok(r like 'OK:%', 'E: an admin creates a pairing code (' || left(r, 60) || ')');
  select * into c from public.player_pairing_codes where code_hash = pp.hash('e-code');
  perform pp.ok(c.created_by_admin and c.created_by = pp.get('ADMIN') and c.consent_version is null
                and c.expires_at between now() + interval '9 minutes' and now() + interval '10 minutes 1 second',
                'E: admin code: flagged, no consent version, valid 10 minutes');
  perform pp.ok(pp.run(null, format('select public.player_pair_redeem(%L, %L, %L)::text', pp.hash('e-code'), pp.get('CARLA'), pp.hash('dev-e0')), 'svc') like 'ERR:%PLAYER_IS_GUARDIAN%'
                and pp.run(null, format('select public.player_pair_redeem(%L, %L, %L)::text', pp.hash('e-code'), pp.get('COACH'), pp.hash('dev-e0')), 'svc') like 'ERR:%PLAYER_IS_GUARDIAN%',
                'E: a minor''s login is never a guardian''s or a staff login');
  r := pp.run(null, format('select public.player_pair_redeem(%L, %L, %L)::text', pp.hash('e-code'), pp.get('MAN'), pp.hash('dev-e1')), 'svc');
  perform pp.ok(r like 'OK:%', 'E: the child''s phone redeems the admin code');
  perform pp.ok((select status = 'pending' and approved_by is null and approved_at is null and consent_version is null
                        and method = 'device' and guardians_notified_at is null and expires_at > now() + interval '13 days'
                   from public.player_accounts where athlete_id = pp.get('A9')),
                'E: under the approval age the account waits for a guardian (no approval by the admin)');
  perform pp.ok(not exists (select 1 from public.consent_acceptances ca join public.consent_forms f on f.id = ca.consent_form_id
                             where ca.athlete_id = pp.get('A9') and f.key = 'player_account'),
                'E: no consent row from an admin code');
  perform pp.ok(pp.j(pp.run(null, 'select public.player_accounts_to_notify(100)::text', 'svc')) @> jsonb_build_array(jsonb_build_object('athlete_id', pp.get('A9'), 'status', 'pending')),
                'E: the guardians get the usual approval request');
  perform pp.ok(pp.run(null, format('select public.player_pair_redeem(%L, %L, %L)::text', pp.hash('e-code'), pp.get('MAN'), pp.hash('dev-e2')), 'svc') like 'ERR:%CODE_EXPIRED%',
                'E: the code is single use');
  -- Then the office confirms with a guardian (Swiss club, under the approval age: allowed).
  perform pp.ok(pp.j(pp.run(pp.get('ADMIN'), pp.assist(pp.get('A9'), pp.get('CARLA'), 'phone')))->>'status' = 'active', 'E: assisted approval of the paired phone');
  perform pp.ok(pp.run(pp.get('MAN'), 'select public.is_player()::text') = 'OK:true', 'E: Lea''s phone is live');
  -- Throttle: 5 codes per admin per hour.
  for i in 1..4 loop
    perform pp.run(pp.get('ADMIN'), format('select public.player_pair_create_admin(%L, %L)::text', pp.get('A14'), pp.hash('e-r' || i)));
  end loop;
  perform pp.ok(pp.run(pp.get('ADMIN'), format('select public.player_pair_create_admin(%L, %L)::text', pp.get('A14'), pp.hash('e-r9'))) like 'ERR:%RATE_LIMITED%',
                'E: the 6th code in an hour is refused');
  perform pp.ok((select count(*) from public.player_pairing_codes where athlete_id = pp.get('A14') and used_at is null and expires_at > now()) = 1,
                'E: a new code voids the previous open code');
end $$;
rollback;

begin;
do $$
declare r text;
begin
  perform pp.ok(pp.run(pp.get('COACH'), format('select public.player_invite_create_admin(%L, ''pp-noa@example.test'', %L)::text', pp.get('A14'), pp.hash('i-1'))) like 'ERR:%NOT_AUTHORIZED%'
                and pp.run(pp.get('BA'), format('select public.player_invite_create_admin(%L, ''pp-noa@example.test'', %L)::text', pp.get('A14'), pp.hash('i-2'))) like 'ERR:%NOT_AUTHORIZED%'
                and pp.run(pp.get('CARLA'), format('select public.player_invite_create_admin(%L, ''pp-noa@example.test'', %L)::text', pp.get('A14'), pp.hash('i-3'))) like 'ERR:%NOT_AUTHORIZED%',
                'E: admin invite refused to coach, org-B admin and parent');
  perform pp.ok(pp.run(pp.get('ADMIN'), format('select public.player_invite_create_admin(%L, ''carla.lopes@gmail.com'', %L)::text', pp.get('A14'), pp.hash('i-4'))) like 'ERR:%PLAYER_IS_GUARDIAN%',
                'E: the invite cannot target a guardian''s address');
  perform pp.ok(pp.run(pp.get('ADMIN'), format('select public.player_invite_create_admin(%L, ''pp-x@example.test'', %L)::text', pp.get('MATEO'), pp.hash('i-5'))) like 'ERR:%ALREADY_LINKED%',
                'E: no invite for a player who has a login');
  r := pp.run(pp.get('ADMIN'), format('select public.player_invite_create_admin(%L, ''pp-noa@example.test'', %L)::text', pp.get('A14'), pp.hash('i-6')));
  perform pp.ok(r like 'OK:%' and exists (select 1 from public.invitations where athlete_id = pp.get('A14') and invited_by = pp.get('ADMIN')
                                            and role::text = 'player' and status::text = 'pending'),
                'E: the admin invites the child''s own e-mail');
  perform pp.ok(not exists (select 1 from public.consent_acceptances ca join public.consent_forms f on f.id = ca.consent_form_id
                             where ca.athlete_id = pp.get('A14') and f.key = 'player_account'),
                'E: an admin invite records no consent');
end $$;
rollback;

-- ===========================================================================
-- F. A plain admin approve is refused; guardians still approve
-- ===========================================================================
begin;
do $$ begin
  perform pp.ok(pp.run(pp.get('ADMIN'), format('select public.player_account_approve(%L)::text', pp.get('MATEO'))) like 'ERR:%ASSISTED_FORM_REQUIRED%',
                'F: plain admin approve refused');
  perform pp.ok(pp.status(pp.get('MATEO')) = 'pending', 'F: still pending');
  perform pp.ok(pp.run(pp.get('COACH'), format('select public.player_account_approve(%L)::text', pp.get('MATEO'))) like 'ERR:%NOT_GUARDIAN%', 'F: coach still NOT_GUARDIAN');
  perform pp.ok(pp.j(pp.run(pp.get('CARLA'), format('select public.player_account_approve(%L)::text', pp.get('MATEO'))))->>'status' = 'active',
                'F: a guardian approves as before');
end $$;
rollback;

-- ===========================================================================
-- G. Turning 18: guardians lose the coach thread, older messages included
--    (founder decision 2026-12-22)
-- ===========================================================================
begin;
do $$
declare r text; v_c uuid;
begin
  update public.athletes set dob = current_date - interval '17 years 11 months' where id = pp.get('MATEO');
  perform pp.run(pp.get('CARLA'), format('select public.player_account_approve(%L)::text', pp.get('MATEO')));
  update public.app_settings set settings = settings || '{"player_quiet_start":"00:00","player_quiet_end":"00:00"}' where org_id = pp.get('ORGA');
  r := pp.run(pp.get('P1'), format('select public.msg_start_direct(%L, ''question while 17'')::text', pp.get('COACH')));
  perform pp.ok(r like 'OK:%', 'G setup: the 17-year-old writes to a coach');
  v_c := substr(r, 4)::uuid;
  perform pp.ok(pp.run(pp.get('CARLA'), format('select count(*)::text from public.msg_messages where conversation_id = %L', v_c)) = 'OK:1'
                and pp.run(pp.get('G2'), format('select count(*)::text from public.msg_messages where conversation_id = %L', v_c)) = 'OK:1',
                'G control: both guardians read the minor''s thread');
  update public.athletes set dob = current_date - interval '18 years' where id = pp.get('MATEO');
  insert into public.msg_messages (org_id, conversation_id, sender_id, body) values (pp.get('ORGA'), v_c, pp.get('COACH'), 'answer after 18');
  perform pp.ok(pp.run(pp.get('CARLA'), format('select count(*)::text from public.msg_messages where conversation_id = %L', v_c)) = 'OK:0'
                and pp.run(pp.get('G2'), format('select count(*)::text from public.msg_messages where conversation_id = %L', v_c)) = 'OK:0',
                'G: at 18 guardians read none of the thread (older messages included)');
  perform pp.ok(pp.run(pp.get('CARLA'), format('select count(*)::text from public.msg_conversations where id = %L', v_c)) = 'OK:0',
                'G: at 18 guardians do not see the thread');
  perform pp.ok(not exists (select 1 from public.msg_conversation_audience(v_c) x where x.profile_id in (pp.get('CARLA'), pp.get('G2'))),
                'G: at 18 guardians get no notifications for it');
  perform pp.ok(pp.run(pp.get('P1'), format('select count(*)::text from public.msg_messages where conversation_id = %L', v_c)) = 'OK:2'
                and pp.run(pp.get('COACH'), format('select count(*)::text from public.msg_messages where conversation_id = %L', v_c)) = 'OK:2',
                'G: the adult player and the coach keep the whole thread');
end $$;
rollback;

do $$ begin perform pp.ok(true, 'player_admin_assisted suite complete'); end $$;
