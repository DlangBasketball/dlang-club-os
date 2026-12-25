-- ============================================================================
-- Player portal security suite (migration 20250420109840).
-- Regression tests for the security review (NO-GO) of the player portal:
--   B1 direct writes to athletes.player_profile_id / re-link over a revoke
--   B2 pending / revoked logins reaching child data through self branches
--   S1 family-contact e-mail revoke undone by another guardian
--   S2 revoked player booking through the 'self' booker row
--   S3 guardians reading an ADULT player's DMs
--   S4 minor's e-mail / address kept on a rerouted invoice; other payer tables
--   S5 admin approval writing a "verified" COPPA consent
--   S6 confirmation window for unconfirmed under-age links (any method) + link
--   N  revoke view of used links, re-pair sign-out, deferred pushes
-- Each scenario runs in its own transaction from the same starting state and
-- is rolled back. Fixtures and sections 1-2 are those of
-- tests/db/player_portal.sql (lines 27-257, copied). SYNTHETIC DATA ONLY.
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


-- ===========================================================================
-- B1. athletes.player_profile_id only through the sanctioned RPCs (p8 / p9)
-- ===========================================================================
begin;
do $$
declare r text;
begin
  perform pp.ok(pp.run(pp.get('CARLA'), format('update public.athletes set player_profile_id = %L where id = %L returning id::text', pp.get('P3'), pp.get('A9'))) like 'ERR:%PLAYER_LINK_RPC_ONLY%',
                'B1: a guardian cannot link a login by a direct UPDATE');
  perform pp.ok(pp.status(pp.get('A9')) is null, 'B1: no account was created by the refused write');
  perform pp.ok(pp.run(pp.get('CARLA'), format('select set_config(''app.player_link_ok'', ''on'', true); update public.athletes set player_profile_id = %L where id = %L returning id::text', pp.get('P3'), pp.get('A9'))) like 'ERR:%',
                'B1: setting the sanctioned flag in an API session does not help');
  perform pp.ok(pp.run(pp.get('CARLA'), format('update public.athletes set player_profile_id = %L where id = %L returning id::text', pp.get('COACH'), pp.get('A14'))) like 'ERR:%PLAYER_LINK_RPC_ONLY%',
                'B1: a guardian cannot link a coach''s login as a child''s player login');
  perform pp.ok(pp.run(pp.get('ADMIN'), format('update public.athletes set player_profile_id = %L where id = %L returning id::text', pp.get('P3'), pp.get('A9'))) like 'ERR:%PLAYER_LINK_RPC_ONLY%',
                'B1: an admin cannot link by a direct UPDATE either (athlete_player_link is the path)');
  perform pp.ok(pp.run(pp.get('CARLA'), format('update public.athletes set player_profile_id = null where id = %L returning id::text', pp.get('MATEO'))) like 'ERR:%PLAYER_LINK_RPC_ONLY%',
                'B1: a guardian cannot unlink by a direct UPDATE');
  perform pp.ok(pp.run(pp.get('CARLA'), format($q$insert into public.athletes (org_id, family_id, first_name, last_name, dob, gender, status, player_profile_id)
         values (%L, '00000000-0000-0000-0000-000000000061', 'Ins', 'Synthetic', current_date - interval '10 years', 'male', 'active', %L) returning id::text$q$,
         pp.get('ORGA'), pp.get('P3'))) like 'ERR:%PLAYER_LINK_RPC_ONLY%',
                'B1: a guardian cannot INSERT an athlete with a player login');
  perform pp.ok(pp.run(pp.get('CARLA'), format('update public.athletes set first_name = first_name where id = %L returning id::text', pp.get('MATEO'))) like 'OK:%',
                'B1: other athlete updates by a guardian still work');
  -- Sanctioned paths still work.
  r := pp.run(pp.get('ADMIN'), format('select public.athlete_player_link(%L, %L)::text', pp.get('A9'), pp.get('P3')));
  perform pp.ok(r like 'OK:%' and pp.status(pp.get('A9')) = 'pending', 'B1: admin link RPC still works (under 12 -> pending)');
  perform pp.ok(pp.run(pp.get('ADMIN'), format('select public.athlete_player_link(%L, %L)::text', pp.get('A14'), pp.get('COACH'))) like 'ERR:%PLAYER_IS_GUARDIAN%',
                'B1: even an admin cannot make a coach login a minor''s player login');
  r := pp.run(pp.get('ADMIN'), format('select public.athlete_player_unlink(%L)::text', pp.get('A9')));
  perform pp.ok(r like 'OK:%' and (select player_profile_id from public.athletes where id = pp.get('A9')) is null,
                'B1: admin unlink RPC still works');
  r := pp.run(pp.get('CARLA'), format('select public.player_app_unlink(%L)::text', pp.get('MATEO')));
  perform pp.ok(r like 'OK:%' and pp.status(pp.get('MATEO')) = 'revoked', 'B1: guardian unlink RPC still works');
end $$;
rollback;

begin;
do $$
declare r text; v_code text := pp.hash('b1-old-code');
begin
  -- Lea (A9, 9) paired by Carla on a phone (managed login MAN).
  perform pp.ok(pp.run(pp.get('CARLA'), format('select public.player_pair_create(%L, %L)::text', pp.get('A9'), pp.hash('b1-first'))) like 'OK:%', 'B1 setup: code 1');
  r := pp.run(null, format('select public.player_pair_redeem(%L, %L, %L)::text', pp.hash('b1-first'), pp.get('MAN'), pp.hash('dev-b1a')), 'svc');
  perform pp.ok(r like 'OK:%' and pp.status(pp.get('A9')) = 'active', 'B1 setup: Lea paired and active');
  -- A pairing code made BEFORE guardian 2's revoke.
  perform pp.ok(pp.run(pp.get('CARLA'), format('select public.player_pair_create(%L, %L)::text', pp.get('A9'), v_code)) like 'OK:%',
                'B1 setup: Carla creates a second pairing code');
  perform pp.ok(pp.run(pp.get('G2'), format('select public.player_account_revoke(%L, ''no phone yet'')::text', pp.get('A9'))) like 'OK:%',
                'B1 setup: guardian 2 revokes');
  r := pp.run(null, format('select public.player_pair_redeem(%L, %L, %L)::text', v_code, pp.get('MAN'), pp.hash('dev-b1b')), 'svc');
  perform pp.ok(r like 'ERR:%CODE_EXPIRED%', 'B1: a code made before the revoke is void (' || left(r, 60) || ')');
  perform pp.ok(pp.status(pp.get('A9')) = 'revoked', 'B1: still revoked after the old code');
  r := pp.run(pp.get('CARLA'), format('select public.player_app_unlink(%L)::text', pp.get('A9')));
  perform pp.ok(r like 'OK:%', 'B1: Carla unlinks through the RPC');
  perform pp.ok((select status = 'revoked' and revoked_by = pp.get('G2') and revoke_reason = 'no phone yet'
                   from public.player_accounts where athlete_id = pp.get('A9')),
                'B1: the unlink keeps guardian 2''s revoke (who and why)');
  perform pp.ok(pp.run(pp.get('CARLA'), format('select public.player_pair_create(%L, %L)::text', pp.get('A9'), pp.hash('b1-new'))) like 'ERR:%REVOKED_BY_OTHER%',
                'B1: Carla cannot re-pair after unlinking');
  perform pp.ok(pp.run(pp.get('CARLA'), format('select public.player_invite_create(%L, ''pp-b1@example.test'', %L)::text', pp.get('A9'), pp.hash('b1-inv'))) like 'ERR:%REVOKED_BY_OTHER%',
                'B1: Carla cannot re-invite after unlinking');
  perform pp.ok(pp.run(pp.get('CARLA'), format('select public.player_account_approve(%L)::text', pp.get('A9'))) like 'ERR:%',
                'B1: Carla cannot approve after unlinking');
  perform pp.ok(pp.run(null, format('select public.ta_link_player(%L, %L, %L)::text', pp.get('A9'), pp.get('P3'), pp.get('ORGA')), 'svc') like 'ERR:%REVOKED_BY_OTHER%',
                'B1: a re-link through any other path keeps the revoke');
  perform pp.ok(pp.status(pp.get('A9')) = 'revoked', 'B1: still revoked');
  -- 20250420109870: an admin re-link carries the guardian's revoke forward;
  -- only the assisted form naming guardian 2 restores it.
  r := pp.run(pp.get('ADMIN'), format('select public.athlete_player_link(%L, %L)::text', pp.get('A9'), pp.get('P3')));
  perform pp.ok(r like 'OK:%' and (select status = 'revoked' and revoked_by = pp.get('G2') and revoked_by_guardian and profile_id = pp.get('P3')
                                     from public.player_accounts where athlete_id = pp.get('A9')),
                'B1: an admin re-link keeps guardian 2''s revoke (new login attached, still revoked)');
  perform pp.ok(pp.run(pp.get('ADMIN'), format('select public.player_account_assisted_approve(%L, %L, ''phone'', current_date, null, true)::text', pp.get('A9'), pp.get('CARLA'))) like 'ERR:%RESTORE_GUARDIAN_ONLY%',
                'B1: after the re-link, naming Carla is still refused');
  perform pp.ok(pp.j(pp.run(pp.get('ADMIN'), format('select public.player_account_assisted_approve(%L, %L, ''phone'', current_date, null, true)::text', pp.get('A9'), pp.get('G2'))))->>'status' = 'active',
                'B1: the assisted form naming guardian 2 restores it');
end $$;
rollback;

-- Same-login re-pair: protective revoke kept; old devices signed out.
begin;
do $$
declare r text;
begin
  perform pp.ok(pp.run(pp.get('CARLA'), format('select public.player_pair_create(%L, %L)::text', pp.get('A9'), pp.hash('n-pair-1'))) like 'OK:%', 'N setup: code 1');
  perform pp.ok(pp.run(null, format('select public.player_pair_redeem(%L, %L, %L)::text', pp.hash('n-pair-1'), pp.get('MAN'), pp.hash('dev-1')), 'svc') like 'OK:%', 'N setup: device 1 paired');
  insert into auth.sessions (user_id, user_agent) values (pp.get('MAN'), 'old phone');
  perform pp.ok(pp.run(pp.get('CARLA'), format('select public.player_pair_create(%L, %L)::text', pp.get('A9'), pp.hash('n-pair-2'))) like 'OK:%', 'N setup: code 2');
  perform pp.ok(pp.run(null, format('select public.player_pair_redeem(%L, %L, %L)::text', pp.hash('n-pair-2'), pp.get('MAN'), pp.hash('dev-2')), 'svc') like 'OK:%', 'N: same managed login re-paired');
  perform pp.ok((select count(*) from auth.sessions where user_id = pp.get('MAN')) = 0, 'N: re-pairing signs out the old devices');
end $$;
rollback;

-- ===========================================================================
-- B2. pending / revoked logins: no child data through self branches (p1)
-- ===========================================================================
create function pp.self_reads(p_who text) returns void language plpgsql as $$
begin
  perform pp.ok(pp.run(pp.get('P1'), 'select public.my_athletes()::text') = 'OK:[]', 'B2 ' || p_who || ': my_athletes() is empty');
  perform pp.ok(pp.run(pp.get('P1'), 'select count(*)::text from public.my_athlete_ids()') = 'OK:0', 'B2 ' || p_who || ': my_athlete_ids() is empty');
  perform pp.ok(pp.run(pp.get('P1'), format('select public.my_athlete_resolve(%L)::text', pp.get('MATEO'))) = 'OK:<null>', 'B2 ' || p_who || ': my_athlete_resolve() null');
  perform pp.ok(pp.run(pp.get('P1'), format('select public.member_card_courtside(%L)::text', pp.get('MATEO'))) like 'ERR:%NOT_AUTHORIZED%', 'B2 ' || p_who || ': member card refused');
  perform pp.ok(pp.run(pp.get('P1'), format('select public.participant_sports_profile(%L)::text', pp.get('MATEO'))) = 'OK:<null>', 'B2 ' || p_who || ': sports profile null');
  perform pp.ok(pp.run(pp.get('P1'), format('select public.participant_can_manage(%L)::text', pp.get('MATEO'))) = 'OK:false', 'B2 ' || p_who || ': participant_can_manage false');
  perform pp.ok(pp.run(pp.get('P1'), format('select public.participant_update_sports(%L, ''{"height_cm":150}'')::text', pp.get('MATEO'))) like 'ERR:%NOT_ALLOWED%',
                'B2 ' || p_who || ': cannot edit the sports profile');
  perform pp.ok(pp.run(pp.get('P1'), format('select public.participant_update(%L, ''{"first_name":"X"}'', gen_random_uuid())::text', pp.get('MATEO'))) like 'ERR:%NOT_ALLOWED%',
                'B2 ' || p_who || ': cannot edit the profile');
  perform pp.ok(pp.run(pp.get('P1'), format('select count(*)::text from public.athletes where id = %L', pp.get('MATEO'))) = 'OK:0', 'B2 ' || p_who || ': athletes row not readable');
end $$;
grant execute on function pp.self_reads(text) to authenticated, anon, service_role;

begin;
do $$ begin
  perform pp.ok(pp.status(pp.get('MATEO')) = 'pending', 'B2 setup: Mateo pending');
  perform pp.self_reads('pending');
  perform pp.run(pp.get('CARLA'), format('select public.player_account_approve(%L)::text', pp.get('MATEO')));
  perform pp.ok(pp.run(pp.get('P1'), format('select public.my_athlete_resolve(%L)::text', pp.get('MATEO'))) = 'OK:' || pp.get('MATEO')::text
                and pp.j(pp.run(pp.get('P1'), 'select public.my_athletes()::text'))->0->>'kind' = 'self'
                and pp.run(pp.get('P1'), format('select public.member_card_courtside(%L)::text', pp.get('MATEO'))) like 'OK:%'
                and pp.run(pp.get('P1'), format('select public.participant_can_manage(%L)::text', pp.get('MATEO'))) = 'OK:true',
                'B2 control: an ACTIVE player keeps their own data (self, member card, profile)');
  perform pp.run(pp.get('CARLA'), format('select public.player_account_revoke(%L)::text', pp.get('MATEO')));
  perform pp.self_reads('revoked');
end $$;
rollback;

-- ===========================================================================
-- S1. family-contact e-mail revoke (p3)
-- ===========================================================================
begin;
do $$
declare r text;
begin
  -- 20250420109870: the contact address that got the link is stored at revoke time.
  update public.families set contact_email = 'carla.lopes@gmail.com' where id = '00000000-0000-0000-0000-000000000061';
  perform pp.run(pp.get('CARLA'), format('select public.player_account_approve(%L)::text', pp.get('MATEO')));
  perform pp.run(null, format('select public.player_account_issue_token(%L,%L,''revoke'',%L,null)::text', pp.get('MATEO'), pp.get('ORGA'), pp.hash('s1-contact')), 'svc');
  r := pp.run(null, format('select public.player_account_revoke_view(%L)::text', pp.hash('s1-contact')));
  perform pp.ok((pp.j(r)->>'can_revoke')::boolean, 'S1 setup: the contact link shows a live revoke');
  perform pp.ok(pp.run(null, format('select public.player_account_revoke_token(%L)::text', pp.hash('s1-contact'))) like 'OK:%', 'S1: signed-out revoke via the contact link');
  perform pp.ok((select revoke_reason = 'email_link' and revoked_by is null from public.player_accounts where athlete_id = pp.get('MATEO')),
                'S1: recorded as an e-mail-link revoke (no person)');
  perform pp.ok(exists (select 1 from public.audit_logs where target_id = pp.get('MATEO') and action = 'player.account.revoke'
                          and new_data->>'recipient' = 'family_contact' and new_data->>'family_id' is not null),
                'S1: audit says family contact (+ family id)');
  perform pp.ok(pp.run(null, format('select public.player_account_revoke_view(%L)::text', pp.hash('s1-contact'))) like 'ERR:%NOT_FOUND%',
                'N: a used revoke link shows nothing');
  perform pp.ok(pp.run(pp.get('G2'), format('select public.player_account_approve(%L)::text', pp.get('MATEO'))) like 'ERR:%REVOKED_BY_OTHER%',
                'S1: guardian 2 cannot undo it');
  perform pp.ok(pp.run(pp.get('CARLA'), format('select public.player_account_approve(%L)::text', pp.get('MATEO'))) like 'ERR:%REVOKED_BY_OTHER%',
                'S1: Carla cannot undo it either');
  perform pp.ok(pp.run(pp.get('G2'), format('select public.player_pair_create(%L, %L)::text', pp.get('MATEO'), pp.hash('s1-pair'))) like 'ERR:%REVOKED_BY_OTHER%',
                'S1: nor re-pair');
  perform pp.ok(not (select (x->>'can_reapprove')::boolean from jsonb_array_elements(pp.j(pp.run(pp.get('G2'), 'select public.guardian_player_accounts()::text'))) x
                      where x->>'athlete_id' = pp.get('MATEO')::text),
                'S1: guardian list says can_reapprove false');
  -- 20250420109860: an admin restores only with the assisted form, naming the guardian whose login is the contact address.
  perform pp.ok(pp.run(pp.get('ADMIN'), format('select public.player_account_approve(%L)::text', pp.get('MATEO'))) like 'ERR:%ASSISTED_FORM_REQUIRED%'
                and pp.run(pp.get('ADMIN'), format('select public.player_account_assisted_approve(%L, %L, ''phone'', current_date, null, true)::text', pp.get('MATEO'), pp.get('G2'))) like 'ERR:%RESTORE_GUARDIAN_ONLY%',
                'S1: an admin cannot restore without naming the contact guardian');
  perform pp.ok(pp.j(pp.run(pp.get('ADMIN'), format('select public.player_account_assisted_approve(%L, %L, ''phone'', current_date, null, true)::text', pp.get('MATEO'), pp.get('CARLA'))))->>'status' = 'active',
                'S1: an admin can restore with the assisted form naming the contact guardian');
  -- A typed reason can never take a reserved (non-protective) value.
  perform pp.run(pp.get('G2'), format('select public.player_account_revoke(%L, ''unlinked'')::text', pp.get('MATEO')));
  perform pp.ok((select revoke_reason from public.player_accounts where athlete_id = pp.get('MATEO')) = 'note: unlinked'
                and pp.run(pp.get('CARLA'), format('select public.player_account_approve(%L)::text', pp.get('MATEO'))) like 'ERR:%REVOKED_BY_OTHER%',
                'S1: a typed reason "unlinked" is stored as a note and still protects');
end $$;
rollback;

-- ===========================================================================
-- S2. the 'self' booker row after a revoke (p2)
-- ===========================================================================
create function pp.tp_hold(p_key text) returns text language sql as $$
  select pp.run(pp.get('P1'), format('select public.third_party_camp_hold(%L::jsonb, gen_random_uuid())::text',
       jsonb_build_object('program_id', pp.get('CAMP'), 'edition_id', pp.get('ED'), 'athlete_id', pp.get('MATEO'),
         'age_group_id', pp.get('AG'), 'price_option_id', pp.get('OPT'),
         'days', (select jsonb_agg(to_char(d, 'YYYY-MM-DD')) from public.camp_editions e, generate_series(e.starts_on, e.ends_on, interval '1 day') d
                   where e.id = pp.get('ED') and extract(isodow from d) < 6),
         'token_hash', pp.hash(p_key))));
$$;
grant execute on function pp.tp_hold(text) to authenticated, anon, service_role;

begin;
do $$
declare r text;
begin
  perform pp.run(pp.get('CARLA'), format('select public.player_account_approve(%L)::text', pp.get('MATEO')));
  r := pp.run(pp.get('P1'), format('select public.player_request_camp(%L::jsonb, gen_random_uuid())::text',
       jsonb_build_object('program_id', pp.get('CAMP'), 'edition_id', pp.get('ED'), 'token_hash', pp.hash('s2-a1'))));
  perform pp.ok(r like 'OK:%', 'S2 setup: active player requests a camp');
  perform pp.run(pp.get('P1'), format('select public.player_request_cancel(%L)::text', (pp.j(r)->>'consent_request_id')));
  perform pp.ok(exists (select 1 from public.participant_bookers where athlete_id = pp.get('MATEO') and profile_id = pp.get('P1') and relation = 'self'),
                'S2 setup: the self booker row exists');
  perform pp.run(pp.get('CARLA'), format('select public.player_account_revoke(%L, ''test'')::text', pp.get('MATEO')));
  perform pp.ok(not exists (select 1 from public.participant_bookers where athlete_id = pp.get('MATEO') and profile_id = pp.get('P1') and relation = 'self'),
                'S2: the revoke removes the self booker row');
  r := pp.tp_hold('s2-a3');
  perform pp.ok(r like 'ERR:%', 'S2: a revoked player cannot hold a camp through third_party_camp_hold (' || left(r, 60) || ')');
  perform pp.ok((select count(*) from public.registrations where athlete_id = pp.get('MATEO') and camp_edition_id = pp.get('ED') and status::text <> 'cancelled') = 0,
                'S2: no registration held');
  -- Even with a stale self row, gc_is_booker refuses a non-active login.
  insert into public.participant_bookers (org_id, athlete_id, profile_id, scope, relation, display_name)
  values (pp.get('ORGA'), pp.get('MATEO'), pp.get('P1'), 'status_only', 'self', 'Synthetic');
  perform pp.ok(pp.run(pp.get('P1'), format('select public.gc_is_booker(%L)::text', pp.get('MATEO'))) = 'OK:false', 'S2: gc_is_booker false for a revoked self booker');
  perform pp.ok(pp.tp_hold('s2-a4') like 'ERR:%', 'S2: stale self row: still refused');
end $$;
rollback;

begin;
do $$ begin
  insert into public.participant_bookers (org_id, athlete_id, profile_id, scope, relation, display_name)
  values (pp.get('ORGA'), pp.get('MATEO'), pp.get('P1'), 'status_only', 'self', 'Synthetic');
  perform pp.ok(pp.run(pp.get('P1'), format('select public.gc_is_booker(%L)::text', pp.get('MATEO'))) = 'OK:false', 'S2: gc_is_booker false for a PENDING self booker');
  perform pp.run(pp.get('CARLA'), format('select public.player_account_approve(%L)::text', pp.get('MATEO')));
  perform pp.ok(pp.run(pp.get('P1'), format('select public.gc_is_booker(%L)::text', pp.get('MATEO'))) = 'OK:true', 'S2 control: true once active');
  update public.app_settings set settings = settings || '{"player_requests_enabled":"false"}' where org_id = pp.get('ORGA');
  perform pp.ok(pp.run(pp.get('P1'), format('select public.gc_is_booker(%L)::text', pp.get('MATEO'))) = 'OK:false', 'S2: requests switched off -> self booker refused');
  perform pp.ok(pp.tp_hold('s2-b1') like 'ERR:%', 'S2: requests off -> third_party_camp_hold refused');
end $$;
rollback;

-- ===========================================================================
-- S3. guardians and an ADULT player's DMs (p4)
-- ===========================================================================
begin;
do $$
declare r text; v_c uuid;
begin
  update public.athletes set dob = current_date - interval '19 years' where id = pp.get('MATEO');
  perform pp.run(pp.get('CARLA'), format('select public.player_account_approve(%L)::text', pp.get('MATEO')));
  r := pp.run(pp.get('P1'), format('select public.msg_start_direct(%L, ''private adult question'')::text', pp.get('COACH')));
  perform pp.ok(r like 'OK:%', 'S3 setup: adult player writes to a coach');
  v_c := substr(r, 4)::uuid;
  perform pp.ok(pp.run(pp.get('CARLA'), format('select count(*)::text from public.msg_messages where conversation_id = %L', v_c)) = 'OK:0',
                'S3: a parent cannot read the adult player''s DM');
  perform pp.ok(pp.run(pp.get('CARLA'), format('select count(*)::text from public.msg_conversations where id = %L', v_c)) = 'OK:0',
                'S3: nor see the thread');
  perform pp.ok(pp.run(pp.get('P1'), format('select count(*)::text from public.msg_messages where conversation_id = %L', v_c)) = 'OK:1'
                and pp.run(pp.get('COACH'), format('select count(*)::text from public.msg_messages where conversation_id = %L', v_c)) = 'OK:1',
                'S3 control: the player and the coach read it');
end $$;
rollback;

begin;
do $$
declare r text; v_c uuid;
begin
  update public.athletes set dob = current_date - interval '17 years 11 months' where id = pp.get('MATEO');
  perform pp.run(pp.get('CARLA'), format('select public.player_account_approve(%L)::text', pp.get('MATEO')));
  update public.app_settings set settings = settings || '{"player_quiet_start":"00:00","player_quiet_end":"00:00"}' where org_id = pp.get('ORGA');
  r := pp.run(pp.get('P1'), format('select public.msg_start_direct(%L, ''minor question'')::text', pp.get('COACH')));
  perform pp.ok(r like 'OK:%', 'S3 setup: minor player writes to a coach');
  v_c := substr(r, 4)::uuid;
  perform pp.ok(pp.run(pp.get('CARLA'), format('select count(*)::text from public.msg_messages where conversation_id = %L', v_c)) = 'OK:1',
                'S3 control: a guardian reads a minor''s DM');
  perform pp.ok(exists (select 1 from public.msg_conversation_audience(v_c) x where x.profile_id = pp.get('CARLA')),
                'S3 control: guardian in the audience of a minor''s DM');
  -- The player turns 18: guardians lose the thread from that day.
  update public.athletes set dob = current_date - interval '18 years' where id = pp.get('MATEO');
  perform pp.ok(pp.run(pp.get('CARLA'), format('select count(*)::text from public.msg_messages where conversation_id = %L', v_c)) = 'OK:0',
                'S3: at 18 the guardian (a family participant) loses the thread');
  perform pp.ok(not exists (select 1 from public.msg_conversation_audience(v_c) x where x.profile_id = pp.get('CARLA')),
                'S3: at 18 no more notifications to the guardian');
  perform pp.ok(pp.run(pp.get('P1'), format('select count(*)::text from public.msg_messages where conversation_id = %L', v_c)) = 'OK:1',
                'S3: the (now adult) player keeps the thread');
end $$;
rollback;

-- ===========================================================================
-- S4. never a minor as payer (p5)
-- ===========================================================================
begin;
do $$
declare v_mem uuid; v_bp uuid := '00000000-0000-0000-0000-00000000bb01'; v_svc uuid; v_ord uuid;
begin
  update public.athletes set dob = current_date - interval '14 years' where id = pp.get('MATEO');
  perform pp.run(pp.get('CARLA'), format('select public.player_account_approve(%L)::text', pp.get('MATEO')));
  insert into public.billing_payers (id, org_id, kind, profile_id, name, email, street, city)
  values (v_bp, pp.get('ORGA'), 'other', pp.get('P1'), 'Synthetic Player One', 'pp-player1@example.test', 'Synthetic street 1', 'Synthcity');
  insert into public.invoices (org_id, number, family_id, athlete_id, description, currency, status, due_date, total_chf,
                               payer_id, payer_kind, payer_profile_id, payer_name, payer_email, payer_address)
  values (pp.get('ORGA'), 'SEC-1', '00000000-0000-0000-0000-000000000061', pp.get('MATEO'), 'sec', 'CHF', 'sent', current_date + 14, 10,
          v_bp, 'other', pp.get('P1'), 'Synthetic Player One', 'pp-player1@example.test', '{"street":"Synthetic street 1"}');
  perform pp.ok((select payer_id is null and payer_kind = 'family' and payer_profile_id is null
                        and payer_email = public.player_family_billing_email('00000000-0000-0000-0000-000000000061')
                        and payer_email <> 'pp-player1@example.test' and payer_address is null
                   from public.invoices where number = 'SEC-1'),
                'S4: rerouted invoice carries the family e-mail, not the child''s; no child address');
  insert into public.membership_types (id, org_id, name) values ('00000000-0000-0000-0000-00000000bb02', pp.get('ORGA'), 'Synthetic membership');
  insert into public.memberships (org_id, family_id, athlete_id, membership_type_id, valid_from, valid_until, currency)
  values (pp.get('ORGA'), '00000000-0000-0000-0000-000000000061', pp.get('MATEO'), '00000000-0000-0000-0000-00000000bb02',
          current_date, current_date + 365, 'CHF') returning id into v_mem;
  insert into public.membership_payers (org_id, membership_id, sort, payer_kind, payer_profile_id, payer_name, payer_email, share_kind, share_value, amount, currency)
  values (pp.get('ORGA'), v_mem, 1, 'other', pp.get('P1'), 'Synthetic Player One', 'pp-player1@example.test', 'percent', 100, 100, 'CHF');
  perform pp.ok((select payer_kind = 'family' and payer_profile_id is null and family_id = '00000000-0000-0000-0000-000000000061'
                        and payer_email is distinct from 'pp-player1@example.test'
                   from public.membership_payers where membership_id = v_mem),
                'S4: membership_payers: a minor''s login is rerouted to the family');
  select id into v_svc from public.training_services where org_id = pp.get('ORGA') limit 1;
  insert into public.booking_orders (org_id, service_id, kind, option_kind, currency, billing_category)
  values (pp.get('ORGA'), v_svc, 'single', 'single', 'CHF', (select billing_category from public.training_services where id = v_svc))
  returning id into v_ord;
  insert into public.booking_order_participants (org_id, order_id, athlete_id, payer_id) values (pp.get('ORGA'), v_ord, pp.get('MATEO'), v_bp);
  perform pp.ok((select payer_id is null from public.booking_order_participants where order_id = v_ord),
                'S4: booking_order_participants: a minor payer becomes the family (null)');
  -- Adults keep their own payer.
  update public.athletes set dob = current_date - interval '20 years' where id = pp.get('MATEO');
  insert into public.booking_order_participants (org_id, order_id, athlete_id, payer_id) values (pp.get('ORGA'), v_ord, pp.get('LUCAS'), v_bp);
  perform pp.ok((select payer_id = v_bp from public.booking_order_participants where order_id = v_ord and athlete_id = pp.get('LUCAS')),
                'S4 control: an adult''s payer is kept');
end $$;
rollback;

-- ===========================================================================
-- S5. admin approval: no consent rows; VPC under 13 needs a guardian (p6)
-- ===========================================================================
begin;
do $$
declare n_ca int; r text;
begin
  insert into public.athletes (id, org_id, family_id, first_name, last_name, dob, gender, status)
  values ('10000000-0000-0000-0000-00000000ab01', pp.get('ORGB'), pp.get('FB'), 'Kid', 'Synthetic', current_date - interval '10 years', 'male', 'active');
  update public.athletes set player_profile_id = pp.get('PB') where id = '10000000-0000-0000-0000-00000000ab01';
  perform pp.ok(pp.status('10000000-0000-0000-0000-00000000ab01') = 'pending' and public.org_requires_vpc(pp.get('ORGB')), 'S5 setup: US under-13 pending');
  -- 20250420109860: a plain admin approve is refused everywhere; the assisted form refuses a US under-13.
  perform pp.ok(pp.run(pp.get('BA'), 'select public.player_account_approve(''10000000-0000-0000-0000-00000000ab01'')::text') like 'ERR:%ASSISTED_FORM_REQUIRED%'
                and pp.run(pp.get('BA'), format('select public.player_account_assisted_approve(''10000000-0000-0000-0000-00000000ab01'', %L, ''in_person'', current_date, null, true)::text', pp.get('GB'))) like 'ERR:%GUARDIAN_REQUIRED%',
                'S5: in a VPC club an admin cannot activate an under-13 account');
  perform pp.ok(not exists (select 1 from public.parental_consents where athlete_id = '10000000-0000-0000-0000-00000000ab01'),
                'S5: no parental consent written by the admin');
  r := pp.run(pp.get('GB'), 'select public.player_account_approve(''10000000-0000-0000-0000-00000000ab01'')::text');
  perform pp.ok(pp.j(r)->>'status' = 'active'
                and exists (select 1 from public.parental_consents where athlete_id = '10000000-0000-0000-0000-00000000ab01'
                              and guardian_profile_id = pp.get('GB')),
                'S5 control: the guardian activates; consent in the guardian''s name');
  -- CH club (20250420109860): no plain admin approval; the assisted form records the named guardian's consent.
  select count(*) into n_ca from public.consent_acceptances where athlete_id = pp.get('MATEO');
  perform pp.ok(pp.run(pp.get('ADMIN'), format('select public.player_account_approve(%L)::text', pp.get('MATEO'))) like 'ERR:%ASSISTED_FORM_REQUIRED%'
                and (select count(*) from public.consent_acceptances where athlete_id = pp.get('MATEO')) = n_ca,
                'S5: a plain CH admin approval is refused and writes nothing');
  r := pp.run(pp.get('ADMIN'), format('select public.player_account_assisted_approve(%L, %L, ''phone'', current_date, null, true)::text', pp.get('MATEO'), pp.get('CARLA')));
  perform pp.ok(pp.j(r)->>'status' = 'active'
                and exists (select 1 from public.consent_acceptances where athlete_id = pp.get('MATEO') and accepted_by = pp.get('CARLA') and recorded_by = pp.get('ADMIN')),
                'S5: an assisted CH admin approval activates with a consent in the guardian''s name');
end $$;
rollback;

-- ===========================================================================
-- S6. confirmation window for unconfirmed under-age links, any method (p7)
-- ===========================================================================
begin;
do $$
declare r text;
begin
  perform pp.ok((select method = 'email' and status = 'active' and approved_at is null from public.player_accounts where athlete_id = pp.get('GIULIA')),
                'S6 setup: Giulia (11) linked while the switch was off, never confirmed');
  r := pp.run(null, 'select public.player_account_expire()::text', 'svc');
  perform pp.ok(pp.j(r)->'legacy_window_started' @> jsonb_build_array(jsonb_build_object('athlete_id', pp.get('GIULIA'))),
                'S6: the job starts her 30-day window (method email)');
  perform pp.ok((select legacy_confirm_by > now() + interval '29 days' from public.player_accounts where athlete_id = pp.get('GIULIA')),
                'S6: legacy_confirm_by set');
  perform pp.ok(not (pp.j(r)->'legacy_window_started' @> jsonb_build_array(jsonb_build_object('athlete_id', pp.get('A14')))),
                'S6 control: no window above the approval age');
  -- The e-mail approve link works inside the window.
  r := pp.run(null, format('select public.player_account_issue_token(%L,%L,''approve'',%L,%L)::text', pp.get('GIULIA'), pp.get('ORGA'), pp.hash('s6-ok'), pp.get('G2')), 'svc');
  perform pp.ok(r like 'OK:%', 'S6: an approve link can be issued for an active, unconfirmed account (' || left(r, 60) || ')');
  perform pp.ok((pp.j(pp.run(pp.get('G2'), format('select public.player_account_view(%L)::text', pp.hash('s6-ok'))))->>'can_approve')::boolean,
                'S6: the approval page offers approve');
  r := pp.run(pp.get('G2'), format('select public.player_account_approve_token(%L)::text', pp.hash('s6-ok')));
  perform pp.ok(pp.j(r)->>'status' = 'active', 'S6: approve by link (' || left(r, 80) || ')');
  perform pp.ok((select approved_at is not null and approved_by = pp.get('G2') and legacy_confirm_by is null and consent_version is not null
                   from public.player_accounts where athlete_id = pp.get('GIULIA'))
                and exists (select 1 from public.consent_acceptances ca join public.consent_forms f on f.id = ca.consent_form_id
                             where ca.athlete_id = pp.get('GIULIA') and f.key = 'player_account' and ca.accepted_by = pp.get('G2')),
                'S6: approve sets approved_at and records the consent');
  perform pp.ok(pp.run(null, format('select public.player_account_issue_token(%L,%L,''approve'',%L,null)::text', pp.get('GIULIA'), pp.get('ORGA'), pp.hash('s6-late')), 'svc') like 'ERR:%NOT_FOUND%',
                'S6: no approve link once confirmed');
end $$;
rollback;

begin;
do $$ begin
  perform pp.run(null, 'select public.player_account_expire()::text', 'svc');
  update public.player_accounts set legacy_confirm_by = now() - interval '1 minute' where athlete_id = pp.get('GIULIA');
  perform pp.ok(pp.run(null, format('select public.player_account_issue_token(%L,%L,''approve'',%L,null)::text', pp.get('GIULIA'), pp.get('ORGA'), pp.hash('s6-x')), 'svc') like 'ERR:%NOT_FOUND%',
                'S6: no approve link after the window');
  perform pp.run(null, 'select public.player_account_expire()::text', 'svc');
  perform pp.ok(pp.status(pp.get('GIULIA')) = 'pending', 'S6: window over -> pending');
end $$;
rollback;

-- ===========================================================================
-- N. revoke view of an expired link; revoke drops queued pushes
-- ===========================================================================
begin;
do $$
declare v_c uuid;
begin
  perform pp.run(pp.get('CARLA'), format('select public.player_account_approve(%L)::text', pp.get('MATEO')));
  perform pp.run(null, format('select public.player_account_issue_token(%L,%L,''revoke'',%L,%L)::text', pp.get('MATEO'), pp.get('ORGA'), pp.hash('n-exp'), pp.get('CARLA')), 'svc');
  update public.player_account_tokens set expires_at = now() - interval '1 minute' where token_hash = pp.hash('n-exp');
  perform pp.ok(pp.run(null, format('select public.player_account_revoke_view(%L)::text', pp.hash('n-exp'))) like 'ERR:%NOT_FOUND%',
                'N: an expired revoke link shows nothing');
  select id into v_c from public.msg_conversations where org_id = pp.get('ORGA') limit 1;
  insert into public.msg_conversations (org_id, kind, created_by) values (pp.get('ORGA'), 'direct', pp.get('COACH')) returning id into v_c;
  insert into public.msg_deferred_notifications (org_id, conversation_id, profile_id, deliver_after)
  values (pp.get('ORGA'), v_c, pp.get('P1'), now() + interval '8 hours');
  perform pp.run(pp.get('CARLA'), format('select public.player_account_revoke(%L)::text', pp.get('MATEO')));
  perform pp.ok(not exists (select 1 from public.msg_deferred_notifications where profile_id = pp.get('P1') and delivered_at is null),
                'N: a revoke drops the player''s queued quiet-hour pushes');
end $$;
rollback;

-- ===========================================================================
-- Cross-tenant: the new guard and reroutes stay inside the club
-- ===========================================================================
begin;
do $$ begin
  perform pp.ok(pp.run(pp.get('BA'), format('select public.athlete_player_link(%L, %L)::text', pp.get('A9'), pp.get('PB'))) like 'ERR:%',
                'cross-tenant: an org-B admin cannot link an org-A athlete');
  perform pp.ok(pp.run(pp.get('BA'), format('update public.athletes set player_profile_id = %L where id = %L returning id::text', pp.get('PB'), pp.get('A9'))) like 'ERR:%'
                or pp.run(pp.get('BA'), format('update public.athletes set player_profile_id = %L where id = %L returning id::text', pp.get('PB'), pp.get('A9'))) = 'OK:<null>',
                'cross-tenant: an org-B admin cannot write an org-A athlete''s login');
  perform pp.ok((select player_profile_id from public.athletes where id = pp.get('A9')) is null, 'cross-tenant: A9 unchanged');
  perform pp.ok(pp.run(pp.get('GB'), format('select public.member_card_courtside(%L)::text', pp.get('MATEO'))) like 'ERR:%',
                'cross-tenant: org-B guardian cannot read an org-A member card');
end $$;
rollback;
