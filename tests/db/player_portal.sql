-- ============================================================================
-- Player portal suite (migrations 20250420109800 / 109810 / 109820)
-- Spec: docs/specs/2026-12-player-portal.md §7 Tests.
--
--   1. Flag OFF: a link is active at once (today's behaviour), every link path
--      creates player_accounts (ta_link_player / invitation, self-join).
--   2. Flag ON: under the approval age -> pending; pending / revoked reads 0
--      rows (events, RSVPs, bookings, channels, roster, schedule).
--   3. Approve (consent recorded: version, who, when), revoke, "most
--      protective wins" (guardian 2 cannot undo guardian 1), admin can.
--   4. Approval age: 14 -> active; US org clamped to 13; settings floor error.
--   5. Pairing: guardian only, hashed, single use, expiry, device lock after 5
--      wrong codes, managed login linked + consent; cross-org denial.
--   6. Roster minimised; schedule; cross-tenant roster / table reads.
--   7. Requests: player camp request held for the guardian; in-app accept
--      invoices the FAMILY (never the player); invariant trigger; switches.
--   8. Messaging: DM includes guardians; NO_GUARDIAN; player -> player /
--      other parent refused; guardian reads; coach cannot read player e-mail;
--      block; channels; quiet hours; purge; cross-tenant.
--   9. Jobs: expiry of pending accounts.
--
-- Fixtures: seed.sql org A …0001 (admin …f1, coach Derrick …f3 / coach …011,
-- Carla …f4 of family …061 with Mateo …071 (2016), family …062 with Lucas …072
-- (2014)); org B 10000000-…0002 (country US). SYNTHETIC DATA ONLY.
-- Every assertion prints PASS/FAIL.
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
-- 3. Approve / revoke / most protective wins
-- ===========================================================================
do $$
declare r text;
begin
  perform pp.ok(pp.run(pp.get('BA'), format('select public.player_account_approve(%L)::text', pp.get('MATEO'))) like 'ERR:%NOT_FOUND%',
                'cross-tenant: org-B admin cannot approve an org-A athlete (NOT_FOUND)');
  perform pp.ok(pp.run(pp.get('GB'), format('select public.player_account_approve(%L)::text', pp.get('MATEO'))) like 'ERR:%NOT_FOUND%',
                'cross-tenant: org-B guardian cannot approve');
  perform pp.ok(pp.run(pp.get('COACH'), format('select public.player_account_approve(%L)::text', pp.get('MATEO'))) like 'ERR:%NOT_GUARDIAN%',
                'approve: a coach is not a guardian');
  perform pp.ok(pp.run(pp.get('OP'), format('select public.player_account_approve(%L)::text', pp.get('MATEO'))) like 'ERR:%NOT_GUARDIAN%',
                'approve: another family''s parent refused');
  perform pp.ok(pp.run(pp.get('FIN'), format('select public.player_account_approve(%L)::text', pp.get('MATEO'))) like 'ERR:%NOT_GUARDIAN%',
                'approve: finance refused');
  r := pp.run(pp.get('CARLA'), format('select public.player_account_approve(%L)::text', pp.get('MATEO')));
  perform pp.ok(pp.j(r)->>'status' = 'active', 'approve: guardian approves -> active (' || r || ')');
  perform pp.ok((select approved_by = pp.get('CARLA') and approved_at is not null and consent_version = 1
                   from public.player_accounts where athlete_id = pp.get('MATEO')), 'approve: approved_by / at / consent_version recorded');
  perform pp.ok(exists (select 1 from public.consent_acceptances ca join public.consent_forms f on f.id = ca.consent_form_id
                         where ca.athlete_id = pp.get('MATEO') and f.key = 'player_account' and ca.accepted_by = pp.get('CARLA')
                           and ca.accepted_version = 1 and ca.accepted_at is not null),
                'approve: consent_acceptances row (form player_account, version, who, when)');
  perform pp.ok(not (select is_active from public.consent_forms where org_id = pp.get('ORGA') and key = 'player_account'),
                'approve: the player_account form is inactive (never joins booking consents)');
  perform pp.ok(pp.run(pp.get('P1'), 'select public.is_player()::text') = 'OK:true', 'approve: the player is live');
  perform pp.ok(pp.run(pp.get('P1'), format('select count(*)::text from public.events where id = %L', pp.get('E'))) = 'OK:1', 'active: reads the team event');
  -- revoke
  perform pp.ok(pp.run(pp.get('OP'), format('select public.player_account_revoke(%L)::text', pp.get('MATEO'))) like 'ERR:%',
                'revoke: another family''s parent refused');
  r := pp.run(pp.get('CARLA'), format('select public.player_account_revoke(%L, ''synthetic'')::text', pp.get('MATEO')));
  perform pp.ok(pp.j(r)->>'status' = 'revoked', 'revoke: guardian 1 revokes');
  perform pp.ok(pp.run(pp.get('P1'), format('select count(*)::text from public.events where id = %L', pp.get('E'))) = 'OK:0', 'revoked: reads 0 events at once');
  perform pp.ok(pp.run(pp.get('P1'), 'select count(*)::text from public.msg_inbox()') = 'OK:0', 'revoked: 0 threads');
  perform pp.ok(pp.run(pp.get('P1'), 'select public.has_player_login()::text') = 'OK:true'
                and pp.j(pp.run(pp.get('P1'), 'select public.player_account_state()::text'))->>'status' = 'revoked',
                'revoked: keeps the player app, which shows "access turned off"');
  perform pp.ok(pp.run(pp.get('G2'), format('select public.player_account_approve(%L)::text', pp.get('MATEO'))) like 'ERR:%REVOKED_BY_OTHER%',
                'most protective wins: guardian 2 cannot undo guardian 1''s revoke');
  perform pp.ok(pp.run(pp.get('G2'), format('select public.player_pair_create(%L, %L)::text', pp.get('MATEO'), pp.hash('x-g2'))) like 'ERR:%REVOKED_BY_OTHER%',
                'most protective wins: guardian 2 cannot re-pair either');
  -- 20250420109860: an admin restores only through the assisted form, naming the revoking guardian.
  perform pp.ok(pp.run(pp.get('ADMIN'), format('select public.player_account_approve(%L)::text', pp.get('MATEO'))) like 'ERR:%ASSISTED_FORM_REQUIRED%',
                'revoke: a plain admin re-approve is refused (assisted form required)');
  r := pp.run(pp.get('ADMIN'), format('select public.player_account_assisted_approve(%L, %L, ''phone'', current_date, null, true)::text', pp.get('MATEO'), pp.get('CARLA')));
  perform pp.ok(pp.j(r)->>'status' = 'active', 'revoke: an admin may restore with the assisted form naming the revoking guardian');
  perform pp.ok(pp.j(pp.run(pp.get('CARLA'), format('select public.player_account_revoke(%L)::text', pp.get('MATEO'))))->>'status' = 'revoked'
                and pp.j(pp.run(pp.get('CARLA'), format('select public.player_account_approve(%L)::text', pp.get('MATEO'))))->>'status' = 'active',
                'revoke: the revoking guardian may re-approve');
  -- guardian list
  r := pp.run(pp.get('CARLA'), 'select public.guardian_player_accounts()::text');
  perform pp.ok(jsonb_array_length(pp.j(r)) >= 3, 'guardian_player_accounts: one row per child');
  perform pp.ok(pp.run(pp.get('BA'), 'select public.guardian_player_accounts()::text') = 'OK:[]', 'guardian_player_accounts: org-B admin sees no org-A child');
end $$;

-- ===========================================================================
-- 4. Approval age: 14 active; US clamp; settings floor
-- ===========================================================================
do $$
declare r text;
begin
  perform public.ta_link_player(pp.get('A14'), pp.get('P14'), pp.get('ORGA'));
  perform pp.ok(pp.status(pp.get('A14')) = 'active', 'approval age: 14 -> active at once (notify + revoke)');
  perform public.ta_link_player(pp.get('LUCAS'), pp.get('P3'), pp.get('ORGA'));
  perform pp.ok(pp.status(pp.get('LUCAS')) = 'active', 'approval age: 12 -> active');
  perform pp.ok(public.player_approval_age_floor(pp.get('ORGB')) = 13, 'US org: floor 13');
  insert into public.app_settings (org_id, settings) values (pp.get('ORGB'), '{"player_guardian_approval_age":"10"}')
  on conflict (org_id) do update set settings = coalesce(public.app_settings.settings, '{}'::jsonb) || '{"player_guardian_approval_age":"10"}';
  perform pp.ok(public.player_guardian_approval_age(pp.get('ORGB')) = 13, 'US org: a stored 10 is clamped to 13');
  r := pp.run(pp.get('BA'), $q$select public.player_portal_settings_save('{"approval_age":12,"requests_enabled":true,"messaging_enabled":true,
         "replies_in_channels":true,"quiet_start":"21:00","quiet_end":"07:00","retention_months":24}')::text$q$);
  perform pp.ok(r like 'ERR:%APPROVAL_AGE_BELOW_FLOOR%', 'settings: US approval age below 13 refused');
  perform pp.ok(pp.run(pp.get('ADMIN'), $q$select public.player_portal_settings_save('{"approval_age":12,"requests_enabled":true,"messaging_enabled":true,
         "replies_in_channels":true,"quiet_start":"21:00","quiet_end":"07:00","retention_months":6}')::text$q$) like 'ERR:%RETENTION_TOO_SHORT%',
                'settings: retention below 12 months refused');
  r := pp.run(pp.get('ADMIN'), $q$select public.player_portal_settings_save('{"approval_age":12,"requests_enabled":true,"messaging_enabled":true,
         "replies_in_channels":true,"quiet_start":"21:00","quiet_end":"07:00","retention_months":24,"portal_enabled":true}')::text$q$);
  perform pp.ok(pp.j(r)->>'approval_age' = '12' and pp.j(r)->>'portal_enabled' = 'true' and pp.j(r)->>'approval_age_floor' = '0', 'settings: CH admin saves (floor 0)');
  perform pp.ok(pp.run(pp.get('COACH'), 'select public.player_portal_settings()::text') like 'ERR:%NOT_AUTHORIZED%', 'settings: coach refused');
  perform pp.ok(public.player_gdpr_age('DE') = 16 and public.player_gdpr_age('FR') = 15 and public.player_gdpr_age('IT') = 14,
                'EU: member-state ages (DE 16, FR 15, IT 14)');
  -- org B player of a 14-year-old in a US org: active (>= 13) for the cross-tenant tests
  perform public.ta_link_player(pp.get('AB'), pp.get('PB'), pp.get('ORGB'));
  perform pp.ok(pp.status(pp.get('AB')) = 'active', 'US org: 14 -> active');
end $$;

-- ===========================================================================
-- 5. Pairing
-- ===========================================================================
do $$
declare r text; i int; v_dev text := pp.hash('device-1'); v_dev2 text := pp.hash('device-2');
begin
  perform pp.ok(pp.run(pp.get('BA'), format('select public.player_pair_create(%L, %L)::text', pp.get('A9'), pp.hash('CODEB001'))) like 'ERR:%',
                'pair: org-B admin cannot pair an org-A athlete');
  perform pp.ok(pp.run(pp.get('COACH'), format('select public.player_pair_create(%L, %L)::text', pp.get('A9'), pp.hash('CODEC001'))) like 'ERR:%NOT_AUTHORIZED%',
                'pair: a coach cannot pair');
  perform pp.ok(pp.run(pp.get('OP'), format('select public.player_pair_create(%L, %L)::text', pp.get('A9'), pp.hash('CODEO001'))) like 'ERR:%NOT_AUTHORIZED%',
                'pair: another parent cannot pair');
  r := pp.run(pp.get('CARLA'), format('select public.player_pair_create(%L, %L)::text', pp.get('A9'), pp.hash('ABCD2345')));
  perform pp.ok(pp.j(r)->>'expires_at' is not null, 'pair: guardian creates a code (' || left(r, 80) || ')');
  perform pp.ok(exists (select 1 from public.player_pairing_codes where code_hash = pp.hash('ABCD2345')
                         and expires_at <= now() + interval '10 minutes 1 second')
                and not exists (select 1 from public.player_pairing_codes where code_hash = 'ABCD2345'),
                'pair: stored hashed, 10-minute expiry');
  perform pp.ok(pp.run(pp.get('BA'), 'select count(*)::text from public.player_pairing_codes') = 'OK:0', 'cross-tenant: org-B admin reads no org-A code');
  perform pp.ok(pp.run(pp.get('G2'), 'select count(*)::text from public.player_pairing_codes') = 'OK:0', 'pair: another guardian does not see the code');
  perform pp.ok(pp.run(pp.get('CARLA'), format('select public.player_pair_peek(%L, %L)::text', pp.hash('ABCD2345'), v_dev)) like 'ERR:%',
                'pair: peek is service-role only');
  for i in 1..5 loop
    r := pp.run(null, format('select public.player_pair_peek(%L, %L)::text', pp.hash('WRONG00' || i), v_dev), 'svc');
  end loop;
  perform pp.ok(pp.j(r)->>'error' = 'CODE_INVALID', 'pair: a wrong code is CODE_INVALID');
  perform pp.ok(pp.j(pp.run(null, format('select public.player_pair_peek(%L, %L)::text', pp.hash('ABCD2345'), v_dev), 'svc'))->>'error' = 'CODE_LOCKED',
                'pair: after 5 wrong codes the device is locked (even with the right code)');
  r := pp.run(null, format('select public.player_pair_peek(%L, %L)::text', pp.hash('ABCD2345'), v_dev2), 'svc');
  perform pp.ok((pp.j(r)->>'org_id')::uuid = pp.get('ORGA') and (pp.j(r)->>'athlete_id')::uuid = pp.get('A9'),
                'pair: peek returns the code''s org and athlete (bound to org A)');
  r := pp.run(null, format('select public.player_pair_redeem(%L, %L, %L)::text', pp.hash('ABCD2345'), pp.get('CARLA'), v_dev2), 'svc');
  perform pp.ok(r like 'ERR:%PLAYER_IS_GUARDIAN%', 'pair: a guardian login can never become the player login');
  r := pp.run(null, format('select public.player_pair_redeem(%L, %L, %L)::text', pp.hash('ABCD2345'), pp.get('MAN'), v_dev2), 'svc');
  perform pp.ok(pp.j(r)->>'ok' = 'true', 'pair: redeem links the managed login (' || left(r, 100) || ')');
  perform pp.ok((select status = 'active' and method = 'device' and approved_by = pp.get('CARLA') and consent_version is not null
                   from public.player_accounts where athlete_id = pp.get('A9')), 'pair: active, method device, approved_by the pairing guardian');
  perform pp.ok(exists (select 1 from public.consent_acceptances ca join public.consent_forms f on f.id = ca.consent_form_id
                         where ca.athlete_id = pp.get('A9') and f.key = 'player_account' and ca.accepted_by = pp.get('CARLA')),
                'pair: consent recorded for the 9-year-old');
  perform pp.ok((select org_id from public.profiles where id = pp.get('MAN')) = pp.get('ORGA')
                and (select org_id from public.player_accounts where athlete_id = pp.get('A9')) = pp.get('ORGA'),
                'pair: the managed login belongs to the code''s club only');
  perform pp.ok(pp.run(null, format('select public.player_pair_redeem(%L, %L, %L)::text', pp.hash('ABCD2345'), pp.get('MAN'), v_dev2), 'svc') like 'ERR:%CODE_EXPIRED%',
                'pair: a used code cannot be redeemed again');
  perform pp.ok(pp.run(pp.get('MAN'), 'select public.is_player()::text') = 'OK:true', 'pair: the device session is a live player');
  -- expired code
  perform pp.run(pp.get('CARLA'), format('select public.player_pair_create(%L, %L)::text', pp.get('A9'), pp.hash('EXPD2345')));
  update public.player_pairing_codes set expires_at = now() - interval '1 second' where code_hash = pp.hash('EXPD2345');
  perform pp.ok(pp.j(pp.run(null, format('select public.player_pair_peek(%L, %L)::text', pp.hash('EXPD2345'), pp.hash('device-3')), 'svc'))->>'error' = 'CODE_EXPIRED',
                'pair: an expired code is CODE_EXPIRED');
  -- 5 codes per guardian per hour
  for i in 1..4 loop
    perform pp.run(pp.get('CARLA'), format('select public.player_pair_create(%L, %L)::text', pp.get('A9'), pp.hash('RATE000' || i)));
  end loop;
  perform pp.ok(pp.run(pp.get('CARLA'), format('select public.player_pair_create(%L, %L)::text', pp.get('A9'), pp.hash('RATE0009'))) like 'ERR:%RATE_LIMITED%',
                'pair: max 5 codes per guardian per hour');
  -- devices / sign-out
  insert into auth.sessions (user_id, user_agent) values (pp.get('MAN'), 'Synthetic Phone');
  r := pp.run(pp.get('CARLA'), format('select public.player_devices(%L)::text', pp.get('A9')));
  perform pp.ok(jsonb_array_length(pp.j(r)) = 1, 'devices: the guardian lists the child''s sessions');
  perform pp.ok(pp.run(pp.get('OP'), format('select public.player_devices(%L)::text', pp.get('A9'))) like 'ERR:%NOT_GUARDIAN%', 'devices: another parent refused');
  perform pp.ok(pp.run(pp.get('BA'), format('select public.player_devices(%L)::text', pp.get('A9'))) like 'ERR:%NOT_GUARDIAN%', 'devices: org-B admin refused');
  r := pp.run(pp.get('CARLA'), format('select public.player_sign_out_sessions(%L)::text', pp.get('A9')));
  perform pp.ok(r = 'OK:1' and not exists (select 1 from auth.sessions where user_id = pp.get('MAN')),
                'devices: sign out removes the sessions (' || r || ')');
end $$;

-- ===========================================================================
-- 6. Roster, schedule, cross-tenant reads
-- ===========================================================================
do $$
declare r text;
begin
  r := pp.run(pp.get('P14'), format('select jsonb_agg(to_jsonb(x))::text from public.player_team_roster(%L) x', pp.get('T')));
  perform pp.ok(jsonb_array_length(pp.j(r)) = 3, 'roster: an active player sees the 3 teammates');
  perform pp.ok(not exists (select 1 from jsonb_array_elements(pp.j(r)) e where e ? 'dob' or e ? 'last_name' or e ? 'email')
                and exists (select 1 from jsonb_array_elements(pp.j(r)) e where e->>'first_name' = 'Lucas' and length(e->>'last_initial') = 1),
                'roster: first name + last initial + number only (no DOB, last name, contacts)');
  perform pp.ok(not exists (select 1 from jsonb_array_elements(pp.j(r)) e where e->>'first_name' = 'Lucas' and e->>'photo_path' is not null),
                'roster: no teammate photo without media consent');
  perform pp.ok(pp.run(pp.get('PB'), format('select count(*)::text from public.player_team_roster(%L)', pp.get('T'))) = 'OK:0',
                'cross-tenant: an org-B player gets 0 rows for an org-A team');
  perform pp.ok(pp.run(pp.get('P14'), format('select count(*)::text from public.player_team_roster(%L)', pp.get('TB'))) = 'OK:0',
                'cross-tenant: an org-A player gets 0 rows for an org-B team');
  perform pp.ok(pp.run(pp.get('PB'), format('select count(*)::text from public.events where id = %L', pp.get('E'))) = 'OK:0',
                'cross-tenant: an org-B player reads no org-A event');
  r := pp.run(pp.get('P14'), 'select public.player_schedule(current_date, current_date + 6)::text');
  perform pp.ok(exists (select 1 from jsonb_array_elements(pp.j(r)->'items') i where (i->>'event_id')::uuid = pp.get('E') and i->>'rsvp_open' = 'true'),
                'schedule: the week shows the team practice with RSVP open');
  perform pp.ok(pp.run(pp.get('P14'), format('select public.set_event_rsvp(%L, %L, ''going'', null)::text', pp.get('E'), pp.get('A14'))) like 'OK:%',
                'rsvp: the player RSVPs for themselves');
  perform pp.ok(pp.run(pp.get('P14'), format('select public.set_event_rsvp(%L, %L, ''going'', null)::text', pp.get('E'), pp.get('LUCAS'))) like 'ERR:%',
                'rsvp: never for a teammate');
  perform pp.ok(pp.run(pp.get('BA'), 'select count(*)::text from public.player_accounts') = 'OK:1', 'cross-tenant: org-B admin reads only org-B player_accounts');
  perform pp.ok(pp.run(pp.get('P14'), 'select count(*)::text from public.player_accounts') = 'OK:1', 'player_accounts: a player reads only their own row');
  perform pp.ok(pp.run(pp.get('COACH'), 'select count(*)::text from public.player_accounts') = 'OK:0', 'player_accounts: a coach reads none');
  perform pp.ok(pp.run(pp.get('CARLA'), format('insert into public.player_accounts (org_id, athlete_id, status) values (%L, %L, ''active'') returning 1',
                pp.get('ORGA'), pp.get('GIULIA'))) like 'ERR:%', 'player_accounts: no direct writes');
end $$;

-- ===========================================================================
-- 7. Requests: held for the guardian; the family pays, never the minor
-- ===========================================================================
do $$
declare r text; v_req uuid; v_reg uuid; v_inv uuid; v jsonb;
begin
  r := pp.run(pp.get('P14'), 'select public.player_camp_offers()::text');
  perform pp.ok(exists (select 1 from jsonb_array_elements(pp.j(r)) o where (o->>'edition_id')::uuid = pp.get('ED')),
                'camps: the open edition is offered');
  perform pp.ok(position('250' in r) = 0 and position('price' in r) = 0, 'camps: no price in the player offer');
  insert into public.camp_price_options (id, org_id, program_id, edition_id, label, days_count, includes_lunch, price)
  values ('00000000-0000-0000-0000-00000000aac5', pp.get('ORGA'), pp.get('CAMP'), null, 'Two days', 2, false, 120);
  perform pp.ok(pp.run(pp.get('P14'), format('select public.player_request_camp(%L::jsonb, gen_random_uuid())::text',
                jsonb_build_object('program_id', pp.get('CAMP'), 'edition_id', pp.get('ED'), 'price_option_id', '00000000-0000-0000-0000-00000000aac5',
                                   'token_hash', pp.hash('t-days')))) like 'ERR:%DAYS_REQUIRED%',
                'request: a day-pick option without days -> DAYS_REQUIRED');
  perform pp.ok((pp.j(pp.run(pp.get('P14'), 'select public.player_account_state()::text'))->>'quiet_start') = '21:00'
                and (pp.j(pp.run(pp.get('P14'), 'select public.player_account_state()::text'))->>'quiet_end') = '07:00',
                'state: quiet hours (founder default 21:00-07:00)');
  r := pp.run(pp.get('P14'), format('select public.player_request_camp(%L::jsonb, gen_random_uuid())::text',
              jsonb_build_object('program_id', pp.get('CAMP'), 'edition_id', pp.get('ED'), 'token_hash', pp.hash('pp-camp-token'))));
  v := pp.j(r);
  perform pp.ok(v->>'consent_request_id' is not null and position('250' in r) = 0, 'request: the player asks to join; no amount returned (' || left(r, 120) || ')');
  v_req := (v->>'consent_request_id')::uuid; v_reg := (v->>'item_id')::uuid;
  perform pp.ok((select status::text = 'pending' and guardian_consent_status = 'awaiting' from public.registrations where id = v_reg),
                'request: the place is held awaiting the guardian');
  perform pp.ok((select relation = 'self' and existing_child and expires_at <= now() + interval '48 hours 1 minute'
                   from public.guardian_consent_requests where id = v_req), 'request: relation self, to the existing guardians, 48 h hold');
  perform pp.ok(not exists (select 1 from public.billing_payers where profile_id = pp.get('P14')), 'request: no payer record for the minor');
  r := pp.run(pp.get('P14'), 'select public.player_requests()::text');
  perform pp.ok((pp.j(r)->0->>'status') = 'awaiting_guardian' and position('250' in r) = 0, 'request: player status list, no amount');
  r := pp.run(pp.get('CARLA'), 'select public.guardian_requests()::text');
  perform pp.ok(exists (select 1 from jsonb_array_elements(pp.j(r)) x where (x->>'consent_request_id')::uuid = v_req), 'inbox: the guardian sees the request');
  perform pp.ok(pp.run(pp.get('BA'), 'select public.guardian_requests()::text') = 'OK:[]', 'cross-tenant: org-B admin inbox is empty');
  perform pp.ok(pp.run(pp.get('GB'), format('select public.guardian_consent_accept_in_app(%L, ''{}'')::text', v_req)) like 'ERR:%NOT_FOUND%',
                'cross-tenant: org-B guardian cannot accept an org-A request');
  perform pp.ok(pp.run(pp.get('OP'), format('select public.guardian_consent_accept_in_app(%L, ''{}'')::text', v_req)) like 'ERR:%NOT_GUARDIAN%',
                'accept: another family''s parent refused');
  perform pp.ok(pp.run(pp.get('P14'), format('select public.guardian_consent_accept_in_app(%L, ''{}'')::text', v_req)) like 'ERR:%',
                'accept: the player cannot accept their own request');
  r := pp.run(pp.get('CARLA'), format('select public.guardian_consent_accept_in_app(%L, %L)::text', v_req, pp.keys(v_req)));
  perform pp.ok(pp.j(r)->>'status' = 'accepted', 'accept: the guardian approves in the app (' || left(r, 120) || ')');
  select invoice_id into v_inv from public.registrations where id = v_reg;
  perform pp.ok(v_inv is not null and jsonb_array_length(pp.j(r)->'invoice_ids') = 1, 'accept: an invoice is issued and returned to pay');
  perform pp.ok((select payer_kind = 'family' and payer_profile_id is null and payer_id is null and family_id = '00000000-0000-0000-0000-000000000061'
                   from public.invoices where id = v_inv), 'PAYER FIX: the self request is invoiced to the family, never the player');
  perform pp.ok(pp.run(pp.get('P14'), format('select count(*)::text from public.invoices where id = %L', v_inv)) = 'OK:0', 'payer: the player cannot read the invoice');
  perform pp.ok(pp.run(pp.get('CARLA'), format('select count(*)::text from public.invoices where id = %L', v_inv)) = 'OK:1', 'payer: the guardian can read and pay it');
  r := pp.run(pp.get('P14'), 'select public.player_requests()::text');
  perform pp.ok((pp.j(r)->0->>'status') = 'awaiting_payment', 'request: player sees "waiting for payment", no amount');
  -- invariant: any path that addresses a minor player is re-routed
  insert into public.billing_payers (id, org_id, kind, profile_id, name) values
    ('00000000-0000-0000-0000-00000000aab1', pp.get('ORGA'), 'other', pp.get('P14'), 'Synthetic Minor Payer');
  insert into public.invoices (id, org_id, number, family_id, athlete_id, description, status, due_date, currency, total_chf,
                               payer_id, payer_kind, payer_profile_id, payer_name)
  values ('00000000-0000-0000-0000-00000000aab2', pp.get('ORGA'), 'PP-TEST-1', '00000000-0000-0000-0000-000000000061', pp.get('A14'),
          'Synthetic', 'sent', current_date + 14, 'CHF', 10, '00000000-0000-0000-0000-00000000aab1', 'other', pp.get('P14'), 'x');
  perform pp.ok((select payer_profile_id is null and payer_id is null and payer_kind = 'family' from public.invoices
                  where id = '00000000-0000-0000-0000-00000000aab2'), 'invariant: an invoice to a minor player is re-routed to the family');
  perform pp.ok(exists (select 1 from public.audit_logs where action = 'invoice.payer.minor_rerouted'
                          and target_id = '00000000-0000-0000-0000-00000000aab2'), 'invariant: the re-route is audited');
  -- switches and roles
  update public.app_settings set settings = settings || '{"player_requests_enabled":"false"}' where org_id = pp.get('ORGA');
  perform pp.ok(pp.run(pp.get('P14'), format('select public.player_request_camp(%L::jsonb, gen_random_uuid())::text',
                jsonb_build_object('program_id', pp.get('CAMP'), 'edition_id', pp.get('ED'), 'token_hash', pp.hash('t2')))) like 'ERR:%REQUESTS_OFF%',
                'switch: requests off -> REQUESTS_OFF');
  update public.app_settings set settings = settings || '{"player_requests_enabled":"true"}' where org_id = pp.get('ORGA');
  perform pp.ok(pp.run(pp.get('CARLA'), format('select public.player_request_camp(%L::jsonb, gen_random_uuid())::text',
                jsonb_build_object('program_id', pp.get('CAMP'), 'edition_id', pp.get('ED'), 'token_hash', pp.hash('t3')))) like 'ERR:%NOT_ACTIVE%',
                'request: a guardian is not a player');
  perform pp.ok(pp.run(pp.get('PB'), format('select public.player_request_camp(%L::jsonb, gen_random_uuid())::text',
                jsonb_build_object('program_id', pp.get('CAMP'), 'edition_id', pp.get('ED'), 'token_hash', pp.hash('t4')))) like 'ERR:%NOT_FOUND%',
                'cross-tenant: an org-B player cannot request an org-A camp');
  perform pp.ok(pp.run(pp.get('PB'), 'select public.player_requests()::text') = 'OK:[]', 'cross-tenant: an org-B player sees no org-A request');
end $$;

-- 7b. Decline with a note for the player
do $$
declare r text; v_req uuid;
begin
  r := pp.run(pp.get('P3'), format('select public.player_request_camp(%L::jsonb, gen_random_uuid())::text',
              jsonb_build_object('program_id', pp.get('CAMP'), 'edition_id', pp.get('ED'), 'token_hash', pp.hash('pp-lucas'))));
  v_req := (pp.j(r)->>'consent_request_id')::uuid;
  perform pp.ok(v_req is not null, 'decline: Lucas asks for the camp (' || left(r, 80) || ')');
  perform pp.ok(pp.run(pp.get('CARLA'), format('select public.guardian_consent_decline_in_app(%L, ''x'')::text', v_req)) like 'ERR:%NOT_GUARDIAN%',
                'decline: another family''s parent refused');
  r := pp.run(pp.get('OP'), format('select public.guardian_consent_decline_in_app(%L, %L)::text', v_req, repeat('x', 600)));
  perform pp.ok(r like 'OK:%' and length((select decline_note from public.guardian_consent_requests where id = v_req)) = 500,
                'decline: the guardian declines; the note is capped at 500 characters');
  update public.guardian_consent_requests set decline_note = 'Synthetic: not this week' where id = v_req;
  r := pp.run(pp.get('P3'), 'select public.player_requests()::text');
  perform pp.ok(exists (select 1 from jsonb_array_elements(pp.j(r)) x where (x->>'consent_request_id')::uuid = v_req
                          and x->>'status' = 'declined' and x->>'note' = 'Synthetic: not this week'),
                'decline: the player sees the status and the note');
  perform pp.ok(pp.run(pp.get('P14'), 'select public.player_requests()::text') not like '%not this week%', 'decline: another player does not');
end $$;

-- ===========================================================================
-- 8. Messaging
-- ===========================================================================
do $$
declare r text; v_conv uuid; v_ch uuid; v_msg uuid; n int;
begin
  -- player -> coach (Derrick coaches team T)
  r := pp.run(pp.get('P14'), format('select public.msg_start_direct(%L, ''Synthetic question'')::text', pp.get('COACH')));
  perform pp.ok(r like 'OK:%', 'DM: the player writes to their coach (' || r || ')');
  v_conv := substr(r, 4)::uuid;
  perform pp.ok((select athlete_id from public.msg_conversations where id = v_conv) = pp.get('A14'), 'DM: the thread names the athlete');
  select count(*) into n from public.msg_participants where conversation_id = v_conv and side = 'family'
                                                        and profile_id in (pp.get('CARLA'), pp.get('G2'));
  perform pp.ok(n = 2, 'DM: every guardian with a login is a participant (parents copied)');
  perform pp.ok(pp.run(pp.get('G2'), format('select public.msg_can_read(%L)::text', v_conv)) = 'OK:true', 'DM: guardian 2 reads the thread');
  perform pp.ok(pp.run(pp.get('CARLA'), format('select count(*)::text from public.msg_messages where conversation_id = %L', v_conv)) = 'OK:1',
                'DM: a guardian reads every message of the child''s DM');
  perform pp.ok(pp.run(pp.get('COACH'), format('select count(*)::text from public.msg_messages where conversation_id = %L', v_conv)) = 'OK:1',
                'DM: the coach reads it');
  perform pp.ok(pp.run(pp.get('COACH'), format('select count(*)::text from public.profiles where id = %L', pp.get('P14'))) = 'OK:0',
                'privacy: the coach cannot read the player''s profile (e-mail)');
  perform pp.ok(pp.run(pp.get('COACH'), format('select count(*)::text from public.msg_people(%L) where display_name like ''%%@%%''', v_conv)) = 'OK:0',
                'privacy: msg_people returns names, no e-mail');
  perform pp.ok(pp.run(pp.get('OP'), format('select public.msg_can_read(%L)::text', v_conv)) = 'OK:false', 'DM: another parent cannot read');
  perform pp.ok(pp.run(pp.get('BA'), format('select count(*)::text from public.msg_conversations where id = %L', v_conv)) = 'OK:0',
                'cross-tenant: org-B admin cannot read the DM');
  -- refused contacts
  perform pp.ok(pp.run(pp.get('P14'), format('select public.msg_start_direct(%L, ''hi'')::text', pp.get('P3'))) like 'ERR:%NOT_ALLOWED%',
                'contact: player -> player refused');
  perform pp.ok(pp.run(pp.get('P14'), format('select public.msg_start_direct(%L, ''hi'')::text', pp.get('OP'))) like 'ERR:%NOT_ALLOWED%',
                'contact: player -> another parent refused');
  perform pp.ok(pp.run(pp.get('P14'), format('select public.msg_start_direct(%L, ''hi'')::text', pp.get('BA'))) like 'ERR:%NOT_ALLOWED%',
                'contact: player -> another club''s admin refused');
  perform pp.ok(pp.run(pp.get('OP'), format('select public.msg_start_direct(%L, ''hi'')::text', pp.get('P14'))) like 'ERR:%NOT_ALLOWED%',
                'contact: a parent -> another family''s player refused');
  perform pp.ok(pp.run(pp.get('P1'), format('select public.msg_start_direct(%L, ''hi'')::text', pp.get('COACH'))) like 'OK:%',
                'contact: the under-12 player may DM their coach (parent-copied)');
  perform pp.ok(pp.run(pp.get('P14'), 'select public.msg_start_direct(null, ''Synthetic office question'')::text') like 'OK:%',
                'contact: the player may write to the club office');
  -- NO_GUARDIAN invariant
  r := pp.no_guardian_case();
  perform pp.ok(r like 'NO_GUARDIAN%', 'invariant: a minor player DM without a guardian is refused (' || r || ')');
  -- block
  r := pp.run(pp.get('P14'), format('select public.msg_block(%L, true)::text', v_conv));
  perform pp.ok(pp.j(r)->>'blocked' = 'true', 'block: the player blocks the DM');
  perform pp.ok(pp.run(pp.get('COACH'), format('insert into public.msg_messages (org_id, conversation_id, sender_id, body) values (%L, %L, %L, ''x'') returning 1',
                pp.get('ORGA'), v_conv, pp.get('COACH'))) like 'ERR:%', 'block: the coach cannot post in the blocked thread');
  perform pp.ok(pp.run(pp.get('COACH'), format('select public.msg_start_direct(%L, ''x'')::text', pp.get('P14'))) like 'ERR:%BLOCKED%',
                'block: the coach cannot open a new DM (BLOCKED)');
  perform pp.ok(pp.run(pp.get('COACH'), format('update public.msg_participants set blocked_at = null where conversation_id = %L returning 1', v_conv)) like 'ERR:%'
                or pp.run(pp.get('COACH'), format('select count(*)::text from public.msg_participants where conversation_id = %L and blocked_at is null and side = ''player''', v_conv)) = 'OK:0',
                'block: the coach cannot lift the block');
  perform pp.ok(pp.run(pp.get('ADMIN'), format('select public.msg_block(%L, false)::text', v_conv)) like 'OK:%', 'block: an admin lifts it after review');
  perform pp.ok(pp.run(pp.get('COACH'), format('insert into public.msg_messages (org_id, conversation_id, sender_id, body) values (%L, %L, %L, ''Synthetic reply'') returning 1',
                pp.get('ORGA'), v_conv, pp.get('COACH'))) = 'OK:1', 'block: unblocked, the coach replies');
  -- channels
  r := pp.run(pp.get('COACH'), format('select public.msg_start_channel(''team'', %L, ''Synthetic team news'', ''Hello team'')::text', pp.get('T')));
  v_ch := substr(r, 4)::uuid;
  perform pp.ok(pp.run(pp.get('P14'), format('select public.msg_can_read(%L)::text', v_ch)) = 'OK:true', 'channel: an active player of the team reads it');
  perform pp.ok(pp.run(pp.get('P14'), format('select public.msg_can_post(%L)::text', v_ch)) = 'OK:true', 'channel: players may reply (default on)');
  update public.app_settings set settings = settings || '{"player_replies_in_channels":"false"}' where org_id = pp.get('ORGA');
  perform pp.ok(pp.run(pp.get('P14'), format('select public.msg_can_post(%L)::text', v_ch)) = 'OK:false', 'channel: replies switched off');
  update public.app_settings set settings = settings || '{"player_replies_in_channels":"true"}' where org_id = pp.get('ORGA');
  perform pp.ok(pp.run(pp.get('PB'), format('select public.msg_can_read(%L)::text', v_ch)) = 'OK:false'
                and pp.run(pp.get('PB'), format('select count(*)::text from public.msg_messages where conversation_id = %L', v_ch)) = 'OK:0',
                'cross-tenant: an org-B player cannot read the org-A channel');
  perform pp.ok(pp.run(pp.get('PSJ'), format('select public.msg_can_read(%L)::text', v_ch)) = 'OK:false', 'channel: a player outside the team cannot read it');
  -- quiet hours: a window around now in club time
  update public.app_settings set settings = settings || jsonb_build_object(
    'player_quiet_start', to_char((now() at time zone public.ta_tz(pp.get('ORGA'))) - interval '1 hour', 'HH24:MI'),
    'player_quiet_end', to_char((now() at time zone public.ta_tz(pp.get('ORGA'))) + interval '1 hour', 'HH24:MI')) where org_id = pp.get('ORGA');
  r := pp.run(pp.get('COACH'), format('select public.msg_player_quiet_notice(%L)::text', v_conv));
  perform pp.ok(pp.j(r)->>'deferred' = 'true' and pp.j(r)->>'deliver_at' is not null, 'quiet hours: the coach is told delivery is deferred');
  r := pp.run(null, format('select count(*)::text from public.msg_quiet_recipients(%L, %L) where profile_id = %L', v_conv, pp.get('COACH'), pp.get('P14')), 'svc');
  perform pp.ok(r = 'OK:1', 'quiet hours: the minor''s push is deferred');
  perform pp.ok(pp.run(null, format('select count(*)::text from public.msg_quiet_recipients(%L, %L)', v_conv, pp.get('P14')), 'svc') = 'OK:0',
                'quiet hours: a player''s own message is not deferred');
  update public.app_settings set settings = settings - 'player_quiet_start' - 'player_quiet_end' where org_id = pp.get('ORGA');
  -- audience includes players of a channel
  perform pp.ok(pp.run(null, format('select count(*)::text from public.msg_conversation_audience(%L) where side = ''player''', v_ch), 'svc') <> 'OK:0',
                'audience: channel players are notified');
  -- revoked player loses the DM
  perform pp.run(pp.get('CARLA'), format('select public.player_account_revoke(%L)::text', pp.get('A14')));
  perform pp.ok(pp.run(pp.get('P14'), format('select count(*)::text from public.msg_messages where conversation_id = %L', v_conv)) = 'OK:0',
                'revoked: the player reads none of their DMs');
  perform pp.ok(pp.run(pp.get('P14'), format('select public.msg_can_read(%L)::text', v_ch)) = 'OK:false', 'revoked: no channel either');
  perform pp.run(pp.get('CARLA'), format('select public.player_account_approve(%L)::text', pp.get('A14')));
  -- retention purge
  update public.msg_conversations set last_message_at = now() - interval '30 months' where id = v_conv;
  perform pp.ok(pp.run(pp.get('ADMIN'), 'select public.msg_purge_minor_threads()::text') like 'ERR:%', 'purge: service role only');
  insert into public.msg_reports (org_id, conversation_id, message_id, reporter_id, reason)
  select pp.get('ORGA'), v_conv, m.id, pp.get('CARLA'), 'Synthetic report' from public.msg_messages m where m.conversation_id = v_conv limit 1;
  r := pp.run(null, 'select public.msg_purge_minor_threads()::text', 'svc');
  perform pp.ok(exists (select 1 from public.msg_conversations where id = v_conv), 'purge: a thread with an open report is kept');
  update public.msg_reports set status = 'resolved', resolved_at = now() - interval '25 months' where conversation_id = v_conv;
  r := pp.run(null, 'select public.msg_purge_minor_threads()::text', 'svc');
  perform pp.ok(not exists (select 1 from public.msg_conversations where id = v_conv) and (pp.j(r)->>'purged')::int >= 1,
                'purge: after 24 months (and report closed 24+ months) the thread is deleted');
  perform pp.ok(exists (select 1 from public.audit_logs where action = 'message.thread.purged' and target_id = v_conv), 'purge: audited');
  perform pp.ok(exists (select 1 from public.msg_conversations where id = v_ch), 'purge: channels are not touched');
end $$;

-- ===========================================================================
-- 8b. Guardian e-mail invite = approval (consent at invite time)
-- ===========================================================================
do $$
declare r text;
begin
  update public.athletes set player_profile_id = null where id = pp.get('A9');
  perform pp.ok(pp.run(pp.get('OP'), format('select public.player_invite_create(%L, ''pp-lea@example.test'', %L)::text', pp.get('A9'), pp.hash('inv-x'))) like 'ERR:%NOT_AUTHORIZED%',
                'invite: another parent cannot invite');
  perform pp.ok(pp.run(pp.get('BA'), format('select public.player_invite_create(%L, ''pp-lea@example.test'', %L)::text', pp.get('A9'), pp.hash('inv-y'))) like 'ERR:%',
                'cross-tenant: org-B admin cannot invite an org-A child');
  perform pp.ok(pp.run(pp.get('CARLA'), format('select public.player_invite_create(%L, ''pp-guardian2@example.test'', %L)::text', pp.get('A9'), pp.hash('inv-z'))) like 'ERR:%PLAYER_IS_GUARDIAN%',
                'invite: a guardian''s address is refused');
  perform pp.ok(pp.run(pp.get('CARLA'), format('select public.player_invite_create(%L, ''x@players.invalid'', %L)::text', pp.get('A9'), pp.hash('inv-w'))) like 'ERR:%INVALID_INPUT%',
                'invite: a placeholder address is refused');
  r := pp.run(pp.get('CARLA'), format('select public.player_invite_create(%L, ''pp-lea@example.test'', %L)::text', pp.get('A9'), pp.hash('inv-ok')));
  perform pp.ok(pp.j(r)->>'invitation_id' is not null, 'invite: the guardian invites the child''s own address');
  insert into auth.users (id, email, email_confirmed_at, raw_user_meta_data)
  values ('00000000-0000-0000-0000-00000000aa45', 'pp-lea@example.test', now(), '{"full_name":"Synthetic Lea"}');
  update public.profiles set org_id = pp.get('ORGA') where id = '00000000-0000-0000-0000-00000000aa45';
  perform public.ta_link_player(pp.get('A9'), '00000000-0000-0000-0000-00000000aa45', pp.get('ORGA'));
  perform pp.ok((select status = 'active' and approved_by = pp.get('CARLA') and consent_version = 1 from public.player_accounts where athlete_id = pp.get('A9')),
                'invite: the 9-year-old is active on acceptance (approved by the inviting guardian)');
end $$;

-- ===========================================================================
-- 9. Jobs: expiry of pending accounts
-- ===========================================================================
do $$
declare r text;
begin
  update public.athletes set player_profile_id = null where id = pp.get('GIULIA');
  perform pp.ok(pp.status(pp.get('GIULIA')) = 'revoked', 'unlink: the account is revoked (unlinked)');
  perform public.ta_link_player(pp.get('GIULIA'), pp.get('PL'), pp.get('ORGA'));
  perform pp.ok(pp.status(pp.get('GIULIA')) = 'pending', 'relink with the flag on: an 11-year-old is pending');
  update public.player_accounts set expires_at = now() - interval '1 minute' where athlete_id = pp.get('GIULIA');
  r := pp.run(null, 'select public.player_account_expire()::text', 'svc');
  perform pp.ok(jsonb_array_length(pp.j(r)->'expired') = 1, 'expire: the job reports the expired account');
  perform pp.ok((select player_profile_id from public.athletes where id = pp.get('GIULIA')) is null
                and (select status = 'revoked' and revoke_reason = 'expired' from public.player_accounts where athlete_id = pp.get('GIULIA')),
                'expire: the pending login is unlinked (revoked, expired)');
  perform pp.ok(pp.run(pp.get('ADMIN'), 'select public.player_account_expire()::text') like 'ERR:%', 'expire: service role only');
  -- E-mail link tokens: one per recipient, hash only.
  perform public.ta_link_player(pp.get('GIULIA'), pp.get('PL'), pp.get('ORGA'));
  perform pp.ok(pp.run(pp.get('ADMIN'), format('select public.player_account_issue_token(%L, %L, ''approve'', %L, null)::text', pp.get('GIULIA'), pp.get('ORGA'), pp.hash('pp-x'))) like 'ERR:%',
                'token: issuing is service-role only');
  perform pp.ok(pp.run(null, format('select public.player_account_issue_token(%L, %L, ''approve'', %L, %L)::text', pp.get('GIULIA'), pp.get('ORGB'), pp.hash('pp-y'), pp.get('G2')), 'svc') like 'ERR:%NOT_FOUND%',
                'cross-tenant: a token cannot be issued under another club');
  perform pp.ok(pp.run(null, format('select public.player_account_issue_token(%L, %L, ''approve'', %L, %L)::text', pp.get('GIULIA'), pp.get('ORGA'), pp.hash('pp-z'), pp.get('CARLA')), 'svc') like 'ERR:%NOT_GUARDIAN%',
                'token: only for a guardian of that child');
  perform pp.ok(pp.run(null, format('select public.player_account_issue_token(%L, %L, ''approve'', %L, %L)::text', pp.get('GIULIA'), pp.get('ORGA'), pp.hash('pp-approve-g2'), pp.get('G2')), 'svc') like 'OK:%'
                and pp.run(null, format('select public.player_account_issue_token(%L, %L, ''approve'', %L, null)::text', pp.get('GIULIA'), pp.get('ORGA'), pp.hash('pp-approve-contact')), 'svc') like 'OK:%',
                'token: one approve token per recipient (guardian login + family contact address)');
  perform pp.ok(not exists (select 1 from public.player_account_tokens where token_hash in ('pp-approve-g2', 'pp-approve-contact')),
                'token: only hashes are stored');
  perform pp.ok(pp.run(null, format('select public.player_account_approve_token(%L)::text', pp.hash('pp-approve-g2'))) like 'ERR:%',
                'token: approving needs a signed-in guardian (signed out refused)');
  perform pp.ok(pp.run(null, format('select public.player_account_revoke_view(%L)::text', pp.hash('pp-approve-g2'))) like 'ERR:%NOT_FOUND%',
                'token: an approve token gives nothing signed out');
  perform pp.ok(pp.run(pp.get('BA'), format('select public.player_account_view(%L)::text', pp.hash('pp-approve-g2'))) like 'ERR:%NOT_GUARDIAN%',
                'token: another club''s user gets no data');
  perform pp.ok(pp.run(pp.get('CARLA'), format('select public.player_account_view(%L)::text', pp.hash('nope'))) like 'ERR:%NOT_FOUND%',
                'token: an unknown token is NOT_FOUND');
  r := pp.run(pp.get('G2'), format('select public.player_account_approve_token(%L)::text', pp.hash('pp-approve-g2')));
  perform pp.ok(r like 'OK:%', 'token: a guardian of Giulia''s family approves through the e-mail link (' || left(r, 80) || ')');
  perform pp.ok(pp.status(pp.get('GIULIA')) = 'active', 'token: the account is active');
  perform pp.ok(pp.run(pp.get('G2'), format('select public.player_account_approve_token(%L)::text', pp.hash('pp-approve-g2'))) like 'ERR:%EXPIRED%',
                'token: one use');
  -- Revoke link: signed out, one use, 14 days.
  perform pp.ok(pp.run(null, format('select public.player_account_issue_token(%L, %L, ''revoke'', %L, %L)::text', pp.get('GIULIA'), pp.get('ORGA'), pp.hash('pp-revoke-g2'), pp.get('G2')), 'svc') like 'OK:%',
                'revoke token: issued for an active account');
  r := pp.run(null, format('select public.player_account_revoke_view(%L)::text', pp.hash('pp-revoke-g2')));
  perform pp.ok(pp.j(r)->>'first_name' = 'Giulia' and pp.j(r)->>'can_revoke' = 'true' and pp.j(r)->>'club_name' is not null
                and not (pp.j(r) ? 'last_name') and not (pp.j(r) ? 'dob') and not (pp.j(r) ? 'athlete_id'),
                'revoke link (signed out): club, first name, what it allows; no id, surname or birth date');
  insert into auth.sessions (user_id, user_agent) values (pp.get('PL'), 'Synthetic Phone');
  r := pp.run(null, format('select public.player_account_revoke_token(%L)::text', pp.hash('pp-revoke-g2')));
  perform pp.ok(pp.j(r)->>'status' = 'revoked', 'revoke link: works signed out (' || left(r, 80) || ')');
  perform pp.ok((select status = 'revoked' and revoked_by = pp.get('G2') from public.player_accounts where athlete_id = pp.get('GIULIA'))
                and not exists (select 1 from auth.sessions where user_id = pp.get('PL')),
                'revoke link: revoked by that recipient, device sessions ended');
  perform pp.ok(exists (select 1 from public.audit_logs where action = 'player.account.revoke' and target_id = pp.get('GIULIA') and new_data->>'via' = 'email_link'),
                'revoke link: audited');
  perform pp.ok(pp.run(null, format('select public.player_account_revoke_token(%L)::text', pp.hash('pp-revoke-g2'))) like 'ERR:%EXPIRED%',
                'revoke link: one use');
  perform pp.ok(pp.run(pp.get('OP'), format('select public.player_account_approve(%L)::text', pp.get('GIULIA'))) like 'ERR:%NOT_GUARDIAN%',
                'revoke link: nobody outside the family can undo it');
  perform pp.ok(pp.run(null, format('select public.player_account_approve_token(%L)::text', pp.hash('pp-approve-contact'))) like 'ERR:%',
                'revoke: a left-over approve link cannot reopen the account');
  -- Expired revoke link.
  perform pp.run(pp.get('G2'), format('select public.player_account_approve(%L)::text', pp.get('GIULIA')));
  perform pp.run(null, format('select public.player_account_issue_token(%L, %L, ''revoke'', %L, %L)::text', pp.get('GIULIA'), pp.get('ORGA'), pp.hash('pp-revoke-old'), pp.get('G2')), 'svc');
  update public.player_account_tokens set expires_at = now() - interval '1 second' where token_hash = pp.hash('pp-revoke-old');
  perform pp.ok(pp.run(null, format('select public.player_account_revoke_token(%L)::text', pp.hash('pp-revoke-old'))) like 'ERR:%EXPIRED%'
                and pp.status(pp.get('GIULIA')) = 'active', 'revoke link: expires after 14 days');
  -- Token table reads.
  perform pp.ok(pp.run(pp.get('ADMIN'), 'select (count(*) > 0)::text from public.player_account_tokens') = 'OK:true'
                and pp.run(pp.get('BA'), 'select count(*)::text from public.player_account_tokens') = 'OK:0'
                and pp.run(pp.get('G2'), 'select count(*)::text from public.player_account_tokens') = 'OK:0'
                and pp.run(null, 'select count(*)::text from public.player_account_tokens') like 'ERR:%',
                'player_account_tokens: own-club admin only; org-B admin, guardians and anon read nothing');
end $$;

