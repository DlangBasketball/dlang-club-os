-- ============================================================================
-- Player portal: a guardian's pause cannot be overridden by staff
-- (migration 20250420109870, security review round 2).
--   R1  unlink + re-link by an admin carries the guardian's revoke forward
--       (PoC r2/q1)
--   R2  removing the revoking guardian from the family does not turn the
--       revoke into a staff revoke (PoC r2/q2)
--   R3  changing the family contact e-mail after a family-contact link revoke
--       does not move the right to restore (PoC r2/q3)
--   R4  guard on player_accounts: no direct restore / revoker rewrite, even
--       for the service role; the revoking guardian can still lift it
--   R5  staff cannot pre-empt a guardian: a guardian's pause on a staff-revoked
--       account becomes theirs
--   N1  an assisted approval names only a guardian of 24 h+
--   S1  safeguard-notice outbox: lease, settle, immutability
--   X   cross-tenant and wrong-role denials
-- Each R case printed FAIL against 20250420109860 (the PoCs) and PASSes with
-- 20250420109870. Fixtures and sections 1-2 are those of
-- tests/db/player_admin_assisted.sql. SYNTHETIC DATA ONLY.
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


-- Mateo (10, CH) is pending (P1) after section 2; Carla and guardian 2 are his guardians.
create function pp.active_then_g2_revokes() returns void language plpgsql as $$
begin
  perform pp.ok(pp.j(pp.run(pp.get('CARLA'), format('select public.player_account_approve(%L)::text', pp.get('MATEO'))))->>'status' = 'active',
                'setup: Carla approves Mateo');
  perform pp.ok(pp.j(pp.run(pp.get('G2'), format('select public.player_account_revoke(%L, ''no'')::text', pp.get('MATEO'))))->>'status' = 'revoked',
                'setup: guardian 2 pauses Mateo');
end $$;
grant execute on all functions in schema pp to authenticated, anon, service_role;

-- ===========================================================================
-- R1. PoC r2/q1: unlink + re-link + assisted approve naming the other guardian
-- ===========================================================================
begin;
do $$
declare r text;
begin
  perform pp.active_then_g2_revokes();
  perform pp.ok((select revoked_by = pp.get('G2') and revoked_by_guardian and revoke_contact_hash is null
                   from public.player_accounts where athlete_id = pp.get('MATEO')),
                'R1: the revoker is stored at revoke time (guardian 2, guardian revoke)');
  perform pp.ok(pp.run(pp.get('ADMIN'), pp.assist(pp.get('MATEO'), pp.get('CARLA'))) like 'ERR:%RESTORE_GUARDIAN_ONLY%',
                'R1: naming Carla is refused');
  perform pp.ok(pp.run(pp.get('ADMIN'), format('select public.athlete_player_unlink(%L)::text', pp.get('MATEO'))) like 'OK:%',
                'R1 setup: the admin unlinks');
  perform pp.ok((select status = 'revoked' and revoked_by = pp.get('G2') and revoked_by_guardian and profile_id is null
                   from public.player_accounts where athlete_id = pp.get('MATEO')),
                'R1: the unlink keeps the guardian''s revoke');
  r := pp.run(pp.get('ADMIN'), format('select public.athlete_player_link(%L, %L)::text', pp.get('MATEO'), pp.get('P1')));
  perform pp.ok(r like 'OK:%', 'R1 setup: the admin re-links the same login (' || left(r, 40) || ')');
  perform pp.ok((select status = 'revoked' and revoked_by = pp.get('G2') and revoked_by_guardian and revoke_reason = 'no'
                        and profile_id = pp.get('P1') and expires_at is null
                   from public.player_accounts where athlete_id = pp.get('MATEO')),
                'R1: the re-link carries the revoke forward (status revoked, same revoker, login attached)');
  perform pp.ok(pp.run(pp.get('P1'), 'select public.is_player()::text') = 'OK:false', 'R1: the re-linked login is not a player');
  perform pp.ok(exists (select 1 from public.audit_logs where target_id = pp.get('MATEO') and action = 'player.account.relink_kept_revoke'),
                'R1: the kept revoke is audit-logged');
  perform pp.ok(pp.run(pp.get('ADMIN'), pp.assist(pp.get('MATEO'), pp.get('CARLA'))) like 'ERR:%RESTORE_GUARDIAN_ONLY%',
                'R1: after the re-link, naming Carla is still refused');
  perform pp.ok(pp.status(pp.get('MATEO')) = 'revoked', 'R1: FINAL still revoked');
  -- Re-link to ANOTHER login of the club: same.
  perform pp.run(pp.get('ADMIN'), format('select public.athlete_player_unlink(%L)::text', pp.get('MATEO')));
  perform pp.ok(pp.run(pp.get('ADMIN'), format('select public.athlete_player_link(%L, %L)::text', pp.get('MATEO'), pp.get('P3'))) like 'OK:%'
                and pp.status(pp.get('MATEO')) = 'revoked',
                'R1: a re-link to another login keeps the revoke too');
  -- The right guardian can still be named.
  r := pp.run(pp.get('ADMIN'), pp.assist(pp.get('MATEO'), pp.get('G2'), 'in_person'));
  perform pp.ok(pp.j(r)->>'status' = 'active' and pp.j(r)->>'kind' = 'restore', 'R1: naming guardian 2 (the revoker) restores');
  perform pp.ok((select revoked_by_guardian is null and revoke_contact_hash is null and revoked_by is null
                   from public.player_accounts where athlete_id = pp.get('MATEO')),
                'R1: the revoker fields are cleared on restore');
end $$;
rollback;

-- ===========================================================================
-- R2. PoC r2/q2: the revoking guardian is removed from the family
-- ===========================================================================
begin;
do $$
declare r text; v jsonb;
begin
  perform pp.active_then_g2_revokes();
  perform pp.ok(pp.run(pp.get('ADMIN'), format('with d as (delete from public.family_members where profile_id = %L returning 1) select count(*)::text from d', pp.get('G2'))) like 'OK:%',
                'R2 setup: the admin removes guardian 2 from the family');
  perform pp.ok(not public.player_is_guardian(pp.get('MATEO'), pp.get('G2')), 'R2 setup: guardian 2 is no longer a guardian');
  perform pp.ok(pp.run(pp.get('ADMIN'), pp.assist(pp.get('MATEO'), pp.get('CARLA'))) like 'ERR:%RESTORE_GUARDIAN_ONLY%',
                'R2: naming Carla is still refused (not a staff revoke)');
  perform pp.ok(pp.run(pp.get('ADMIN'), pp.assist(pp.get('MATEO'), pp.get('G2'))) like 'ERR:%GUARDIAN_MISMATCH%',
                'R2: the removed guardian cannot be named either: the account stays paused');
  perform pp.ok(pp.run(pp.get('G2'), format('select public.player_account_approve(%L)::text', pp.get('MATEO'))) like 'ERR:%',
                'R2: the removed guardian cannot lift it from the app');
  v := pp.j(pp.run(pp.get('ADMIN'), format('select public.player_account_admin_view(%L)::text', pp.get('MATEO'))));
  perform pp.ok(v->>'revoked_by' = 'guardian' and (v->>'revoker_in_family')::boolean is false
                and not exists (select 1 from jsonb_array_elements(v->'guardians') g where (g->>'can_confirm')::boolean),
                'R2: admin view: guardian revoke, revoker left the family, nobody can be named');
  perform pp.ok(pp.status(pp.get('MATEO')) = 'revoked', 'R2: FINAL still revoked');
  -- Back in the family: they keep the right to lift it.
  insert into public.family_members (family_id, profile_id, relation, is_primary, created_at)
  values ('00000000-0000-0000-0000-000000000061', pp.get('G2'), 'guardian', false, now() - interval '2 days');
  perform pp.ok(pp.j(pp.run(pp.get('G2'), format('select public.player_account_approve(%L)::text', pp.get('MATEO'))))->>'status' = 'active',
                'R2: once a guardian again, the revoker lifts it from their own app');
end $$;
rollback;

-- ===========================================================================
-- R3. PoC r2/q3: family-contact link revoke, then the contact e-mail changes
-- ===========================================================================
begin;
do $$
declare r text;
begin
  update public.families set contact_email = 'carla.lopes@gmail.com' where id = '00000000-0000-0000-0000-000000000061';
  perform pp.run(pp.get('CARLA'), format('select public.player_account_approve(%L)::text', pp.get('MATEO')));
  perform pp.run(null, format('select public.player_account_issue_token(%L, %L, ''revoke'', %L, null)::text', pp.get('MATEO'), pp.get('ORGA'), pp.hash('r3-tok')), 'svc');
  perform pp.ok(pp.run(null, format('select public.player_account_revoke_token(%L)::text', pp.hash('r3-tok'))) like 'OK:%',
                'R3 setup: signed-out revoke from the family-contact link');
  perform pp.ok((select revoked_by is null and revoked_by_guardian and revoke_contact_hash = public.player_email_hash('Carla.Lopes@gmail.com ')
                   from public.player_accounts where athlete_id = pp.get('MATEO')),
                'R3: the contact address that got the link is stored (hash)');
  perform pp.ok(pp.run(pp.get('ADMIN'), pp.assist(pp.get('MATEO'), pp.get('G2'))) like 'ERR:%RESTORE_GUARDIAN_ONLY%',
                'R3: naming guardian 2 is refused');
  perform pp.ok(pp.run(pp.get('ADMIN'), format('with u as (update public.families f set contact_email = (select email from public.profiles where id = %L) from public.athletes a where a.family_id = f.id and a.id = %L returning 1) select count(*)::text from u', pp.get('G2'), pp.get('MATEO'))) = 'OK:1',
                'R3 setup: the admin sets the family contact e-mail to guardian 2''s address');
  perform pp.ok(pp.run(pp.get('ADMIN'), pp.assist(pp.get('MATEO'), pp.get('G2'))) like 'ERR:%RESTORE_GUARDIAN_ONLY%',
                'R3: naming guardian 2 is still refused after the contact change');
  perform pp.ok(pp.status(pp.get('MATEO')) = 'revoked', 'R3: still revoked');
  r := pp.run(pp.get('ADMIN'), pp.assist(pp.get('MATEO'), pp.get('CARLA')));
  perform pp.ok(pp.j(r)->>'status' = 'active', 'R3: naming Carla (whose login is the address that got the link) restores');
end $$;
rollback;

begin;
do $$
begin
  -- No contact address at revoke time: nobody can be named.
  update public.families set contact_email = null where id = '00000000-0000-0000-0000-000000000061';
  perform pp.run(pp.get('CARLA'), format('select public.player_account_approve(%L)::text', pp.get('MATEO')));
  perform pp.run(null, format('select public.player_account_issue_token(%L, %L, ''revoke'', %L, null)::text', pp.get('MATEO'), pp.get('ORGA'), pp.hash('r3-none')), 'svc');
  perform pp.run(null, format('select public.player_account_revoke_token(%L)::text', pp.hash('r3-none')));
  update public.families set contact_email = 'carla.lopes@gmail.com' where id = '00000000-0000-0000-0000-000000000061';
  perform pp.ok(pp.run(pp.get('ADMIN'), pp.assist(pp.get('MATEO'), pp.get('CARLA'))) like 'ERR:%RESTORE_GUARDIAN_ONLY%'
                and pp.run(pp.get('ADMIN'), pp.assist(pp.get('MATEO'), pp.get('G2'))) like 'ERR:%RESTORE_GUARDIAN_ONLY%',
                'R3: a link revoke with no contact address on record: no guardian can be named (stays paused)');
end $$;
rollback;

-- ===========================================================================
-- R4. Guard on player_accounts
-- ===========================================================================
begin;
do $$
begin
  perform pp.active_then_g2_revokes();
  perform pp.ok(pp.run(null, format('update public.player_accounts set status = ''active'' where athlete_id = %L returning status', pp.get('MATEO')), 'svc') like 'ERR:%RESTORE_REQUIRED%',
                'R4: the service role cannot lift a guardian''s revoke directly');
  perform pp.ok(pp.run(null, format('update public.player_accounts set revoked_by = %L where athlete_id = %L returning status', pp.get('CARLA'), pp.get('MATEO')), 'svc') like 'ERR:%IMMUTABLE%',
                'R4: the revoker cannot be rewritten');
  perform pp.ok(pp.run(null, format('update public.player_accounts set revoked_by_guardian = false where athlete_id = %L returning status', pp.get('MATEO')), 'svc') like 'ERR:%IMMUTABLE%',
                'R4: a guardian revoke cannot be turned into a staff revoke');
  perform pp.ok(pp.run(null, format('update public.player_accounts set revoke_reason = ''unlinked'' where athlete_id = %L returning status', pp.get('MATEO')), 'svc') like 'ERR:%IMMUTABLE%',
                'R4: the reason cannot be rewritten to a non-protective value');
  perform pp.ok(pp.run(pp.get('ADMIN'), format('with u as (update public.player_accounts set status = ''active'' where athlete_id = %L returning 1) select count(*)::text from u', pp.get('MATEO'))) like 'ERR:%'
                or pp.run(pp.get('ADMIN'), format('with u as (update public.player_accounts set status = ''active'' where athlete_id = %L returning 1) select count(*)::text from u', pp.get('MATEO'))) = 'OK:0',
                'R4: an admin cannot update the table');
  perform pp.ok(pp.run(pp.get('ADMIN'), format('select public.player_pair_create_admin(%L, %L)::text', pp.get('MATEO'), pp.hash('r4-pair'))) like 'ERR:%RESTORE_REQUIRED%'
                and pp.run(pp.get('ADMIN'), format('select public.player_account_approve(%L)::text', pp.get('MATEO'))) like 'ERR:%ASSISTED_FORM_REQUIRED%'
                and pp.run(pp.get('ADMIN'), format('select public.player_account_approve_core(%L, %L, true)::text', pp.get('MATEO'), pp.get('ADMIN'))) like 'ERR:%',
                'R4: admin pairing, plain approve and the internal admin core are refused');
  perform pp.ok(public.player_account_approve_core(pp.get('MATEO'), pp.get('ADMIN'), true) is null, 'unreachable');
exception when others then
  perform pp.ok(sqlerrm like '%RESTORE_REQUIRED%', 'R4: the old admin approve path is refused by the guard even when called internally (' || sqlerrm || ')');
end $$;
rollback;

begin;
do $$
declare r text;
begin
  perform pp.active_then_g2_revokes();
  perform pp.ok(not (select (x->>'can_reapprove')::boolean from jsonb_array_elements(pp.j(pp.run(pp.get('CARLA'), 'select public.guardian_player_accounts()::text'))) x
                      where x->>'athlete_id' = pp.get('MATEO')::text)
                and (select (x->>'can_reapprove')::boolean from jsonb_array_elements(pp.j(pp.run(pp.get('G2'), 'select public.guardian_player_accounts()::text'))) x
                      where x->>'athlete_id' = pp.get('MATEO')::text),
                'R4: guardian list: only the revoker may re-approve');
  perform pp.ok(pp.run(pp.get('CARLA'), format('select public.player_account_approve(%L)::text', pp.get('MATEO'))) like 'ERR:%REVOKED_BY_OTHER%',
                'R4: the other guardian cannot lift it in the app');
  r := pp.run(pp.get('G2'), format('select public.player_account_approve(%L)::text', pp.get('MATEO')));
  perform pp.ok(pp.j(r)->>'status' = 'active', 'R4: the revoking guardian lifts it from their own app (' || left(r, 50) || ')');
  perform pp.ok(coalesce(current_setting('app.player_restore_ok', true), '') = '', 'R4: the restore flag does not outlive the call');
end $$;
rollback;

-- ===========================================================================
-- R5. Staff cannot pre-empt a guardian
-- ===========================================================================
begin;
do $$
declare r text;
begin
  perform pp.run(pp.get('CARLA'), format('select public.player_account_approve(%L)::text', pp.get('MATEO')));
  r := pp.run(pp.get('ADMIN'), format('select public.player_account_revoke(%L)::text', pp.get('MATEO')));
  perform pp.ok(pp.j(r)->>'status' = 'revoked' and (select revoked_by_guardian is false from public.player_accounts where athlete_id = pp.get('MATEO')),
                'R5 setup: the admin turns the account off (staff revoke)');
  r := pp.run(pp.get('G2'), format('select public.player_account_revoke(%L, ''no'')::text', pp.get('MATEO')));
  perform pp.ok((pp.j(r)->>'upgraded')::boolean and (select revoked_by = pp.get('G2') and revoked_by_guardian from public.player_accounts where athlete_id = pp.get('MATEO')),
                'R5: guardian 2''s pause on the staff-revoked account becomes theirs');
  perform pp.ok(pp.run(pp.get('ADMIN'), pp.assist(pp.get('MATEO'), pp.get('CARLA'))) like 'ERR:%RESTORE_GUARDIAN_ONLY%',
                'R5: the admin cannot then restore by naming Carla');
  perform pp.ok(pp.j(pp.run(pp.get('G2'), format('select public.player_account_revoke(%L)::text', pp.get('MATEO'))))->>'replayed' = 'true',
                'R5: a second pause by a guardian is a no-op');
  perform pp.ok(pp.j(pp.run(pp.get('CARLA'), format('select public.player_account_revoke(%L)::text', pp.get('MATEO'))))->>'replayed' = 'true'
                and (select revoked_by = pp.get('G2') from public.player_accounts where athlete_id = pp.get('MATEO')),
                'R5: another guardian''s pause does not take over the first guardian''s revoke');
end $$;
rollback;

-- ===========================================================================
-- N1. Only a guardian of 24 h+ can be named
-- ===========================================================================
begin;
do $$
declare v jsonb;
begin
  insert into public.family_members (family_id, profile_id, relation, is_primary)
  values ('00000000-0000-0000-0000-000000000061', pp.get('OP'), 'guardian', false);
  perform pp.ok(pp.run(pp.get('ADMIN'), pp.assist(pp.get('MATEO'), pp.get('OP'))) like 'ERR:%GUARDIAN_TOO_NEW%',
                'N1: a guardian added just now cannot be named');
  v := pp.j(pp.run(pp.get('ADMIN'), format('select public.player_account_admin_view(%L)::text', pp.get('MATEO'))));
  perform pp.ok(v->'guardians' @> jsonb_build_array(jsonb_build_object('profile_id', pp.get('OP'), 'too_new', true, 'can_confirm', false)),
                'N1: admin view: the new guardian is flagged too new');
  perform pp.ok(pp.run(pp.get('ADMIN'), format('with u as (update public.family_members set created_at = now() - interval ''2 days'' where profile_id = %L returning 1) select count(*)::text from u', pp.get('OP'))) like 'ERR:%',
                'N1: an admin cannot backdate the family membership');
  perform pp.ok(pp.status(pp.get('MATEO')) = 'pending', 'N1: still pending');
  perform pp.ok(pp.j(pp.run(pp.get('ADMIN'), pp.assist(pp.get('MATEO'), pp.get('CARLA'))))->>'status' = 'active',
                'N1: an established guardian can be named');
end $$;
rollback;

-- ===========================================================================
-- S1. Safeguard-notice outbox: lease, settle, immutability
-- ===========================================================================
begin;
do $$
declare r text; j jsonb; v_id uuid; v_lease timestamptz;
begin
  perform pp.ok(pp.j(pp.run(pp.get('ADMIN'), pp.assist(pp.get('MATEO'), pp.get('CARLA'))))->>'status' = 'active', 'S1 setup: assisted approval');
  j := pp.j(pp.run(null, 'select public.player_assisted_notices_due(10)::text', 'svc'));
  v_id := (j->0->>'id')::uuid; v_lease := (j->0->>'claimed_at')::timestamptz;
  perform pp.ok(jsonb_array_length(j) = 1 and v_lease is not null, 'S1: claim returns the row with its lease');
  perform pp.ok((select notice_sent_at is null and notice_claimed_at = v_lease from public.player_account_assisted_consents where id = v_id),
                'S1: claiming does not mark the notice sent');
  perform pp.ok(pp.run(null, 'select public.player_assisted_notices_due(10)::text', 'svc') = 'OK:[]', 'S1: a leased row is not claimed twice');
  perform pp.ok(pp.run(null, format('select public.player_assisted_notice_settle(%L, %L, false)::text', v_id, v_lease), 'svc') = 'OK:false'
                and (select notice_sent_at is null from public.player_account_assisted_consents where id = v_id),
                'S1: a failed send leaves it unsent');
  perform pp.ok(pp.run(null, format('select public.player_assisted_notice_settle(%L, %L, true)::text', v_id, v_lease - interval '1 second'), 'svc') = 'OK:false',
                'S1: a stale lease cannot settle');
  -- The lease lapses (15 minutes): retried.
  update public.player_account_assisted_consents set notice_claimed_at = now() - interval '16 minutes' where id = v_id;
  j := pp.j(pp.run(null, 'select public.player_assisted_notices_due(10)::text', 'svc'));
  perform pp.ok(jsonb_array_length(j) = 1 and (j->0->>'id')::uuid = v_id, 'S1: after the lease lapses the row is claimed again');
  v_lease := (j->0->>'claimed_at')::timestamptz;
  perform pp.ok(pp.run(null, format('select public.player_assisted_notice_settle(%L, %L, true)::text', v_id, v_lease), 'svc') = 'OK:true',
                'S1: settled only after a complete send');
  perform pp.ok(pp.run(null, format('select public.player_assisted_notice_settle(%L, %L, true)::text', v_id, v_lease), 'svc') = 'OK:false',
                'S1: settled once');
  perform pp.ok(pp.run(null, format('update public.player_account_assisted_consents set notice_sent_at = null where id = %L returning id::text', v_id), 'svc') like 'ERR:%IMMUTABLE%'
                and pp.run(null, format('update public.player_account_assisted_consents set notice_claimed_at = now() where id = %L returning id::text', v_id), 'svc') like 'ERR:%IMMUTABLE%'
                and pp.run(null, format('update public.player_account_assisted_consents set channel = ''email'' where id = %L returning id::text', v_id), 'svc') like 'ERR:%IMMUTABLE%',
                'S1: once sent, nothing changes (sent / lease / content)');
  perform pp.ok(pp.run(null, format('select public.player_assisted_notice_settle(%L, now(), true)::text', v_id)) like 'ERR:%'
                and pp.run(pp.get('ADMIN'), format('select public.player_assisted_notice_settle(%L, now(), true)::text', v_id)) like 'ERR:%',
                'S1: settle is service-role only');
end $$;
rollback;

begin;
do $$
declare j jsonb; r text;
begin
  -- Back-off: a row that has waited long is retried only after as long again.
  perform pp.run(pp.get('ADMIN'), pp.assist(pp.get('MATEO'), pp.get('CARLA')));
  -- Test-only time travel (the record guard would refuse a created_at change).
  set local session_replication_role = replica;
  update public.player_account_assisted_consents set created_at = now() - interval '4 hours', notice_claimed_at = now() - interval '1 hour'
   where athlete_id = pp.get('MATEO');
  set local session_replication_role = origin;
  perform pp.ok(pp.run(null, 'select public.player_assisted_notices_due(10)::text', 'svc') = 'OK:[]', 'S1: back-off (lease = time already waited)');
  set local session_replication_role = replica;
  update public.player_account_assisted_consents set created_at = now() - interval '15 days', notice_claimed_at = null where athlete_id = pp.get('MATEO');
  set local session_replication_role = origin;
  r := pp.run(null, 'select public.player_assisted_notices_due(10)::text', 'svc');
  perform pp.ok(r = 'OK:[]' and (select notice_sent_at is null from public.player_account_assisted_consents where athlete_id = pp.get('MATEO')),
                'S1: given up after 14 days, still shown as not sent');
end $$;
rollback;

begin;
do $$
declare r text;
begin
  -- The account was paused meanwhile: settled without a notice (nothing to pause).
  perform pp.run(pp.get('ADMIN'), pp.assist(pp.get('MATEO'), pp.get('CARLA')));
  perform pp.run(pp.get('G2'), format('select public.player_account_revoke(%L)::text', pp.get('MATEO')));
  r := pp.run(null, 'select public.player_assisted_notices_due(10)::text', 'svc');
  perform pp.ok(r = 'OK:[]' and (select notice_sent_at is not null from public.player_account_assisted_consents where athlete_id = pp.get('MATEO')),
                'S1: a notice for an account already paused is settled, not sent');
end $$;
rollback;

-- ===========================================================================
-- X. Cross-tenant and wrong-role denials
-- ===========================================================================
begin;
do $$
begin
  perform pp.active_then_g2_revokes();
  perform pp.ok(pp.run(pp.get('BA'), pp.assist(pp.get('MATEO'), pp.get('G2'))) like 'ERR:%NOT_AUTHORIZED%',
                'X: an org-B admin cannot restore an org-A athlete');
  perform pp.ok(pp.run(pp.get('BA'), format('select public.athlete_player_unlink(%L)::text', pp.get('MATEO'))) like 'ERR:%'
                and pp.status(pp.get('MATEO')) = 'revoked',
                'X: an org-B admin cannot unlink an org-A athlete');
  perform pp.ok(pp.run(pp.get('COACH'), pp.assist(pp.get('MATEO'), pp.get('G2'))) like 'ERR:%NOT_AUTHORIZED%'
                and pp.run(pp.get('FIN'), pp.assist(pp.get('MATEO'), pp.get('G2'))) like 'ERR:%NOT_AUTHORIZED%'
                and pp.run(pp.get('G2'), pp.assist(pp.get('MATEO'), pp.get('G2'))) like 'ERR:%NOT_AUTHORIZED%',
                'X: coach, finance and the guardian cannot use the admin restore');
  perform pp.ok(pp.run(pp.get('ADMIN'), 'select public.player_email_hash(''x@example.test'')') like 'ERR:%'
                and pp.run(pp.get('ADMIN'), format('select public.player_revoke_upgrade(%L, %L, %L, null, ''app'')::text', pp.get('MATEO'), pp.get('ORGA'), pp.get('ADMIN'))) like 'ERR:%'
                and pp.run(null, format('select public.player_restore_guardian_ok(%L, %L)::text', pp.get('MATEO'), pp.get('CARLA'))) like 'ERR:%',
                'X: internal helpers are not callable from the API');
  perform pp.ok(pp.run(pp.get('BA'), format('select count(*)::text from public.player_accounts where athlete_id = %L', pp.get('MATEO'))) = 'OK:0',
                'X: an org-B admin reads no org-A account');
end $$;
rollback;

-- ===========================================================================
-- Round 3 (migration 20250420109880). R6/R7 are the PoCs r2/q5 and r2/q6:
-- both ended with the account active / deleted on 20250420109870.
-- ===========================================================================

-- R6. PoC r2/q5: paused login re-activated through a copy of the child.
begin;
do $$
declare r text; v_dup uuid := '00000000-0000-0000-0000-0000000dd002';
begin
  perform pp.active_then_g2_revokes();
  r := pp.run(pp.get('ADMIN'), format('insert into public.family_members (family_id, profile_id, relation, created_at) values (''00000000-0000-0000-0000-000000000061'', %L, ''guardian'', now() - interval ''3 days'') returning created_at::text', pp.get('OP')));
  perform pp.ok(r like 'OK:%' and substr(r, 4)::timestamptz > now() - interval '1 minute',
                'R6 (b): an API insert cannot backdate a membership (created_at forced to now)');
  perform pp.ok(pp.run(pp.get('ADMIN'), format('insert into public.families (id, org_id, name) values (''00000000-0000-0000-0000-0000000dd001'', %L, ''Dup family'') returning id::text', pp.get('ORGA'))) like 'OK:%',
                'R6 setup: the admin creates a second family');
  r := pp.run(pp.get('ADMIN'), format('insert into public.family_members (family_id, profile_id, relation, created_at) values (''00000000-0000-0000-0000-0000000dd001'', %L, ''guardian'', now() - interval ''3 days'') returning created_at::text', pp.get('FIN')));
  perform pp.ok(r like 'OK:%' and substr(r, 4)::timestamptz > now() - interval '1 minute', 'R6 (b): the fake guardian is not backdated either');
  perform pp.ok(pp.run(pp.get('ADMIN'), format('insert into public.athletes (id, org_id, family_id, first_name, last_name, dob) select %L, org_id, ''00000000-0000-0000-0000-0000000dd001'', first_name, last_name, dob from public.athletes where id = %L returning id::text', v_dup, pp.get('MATEO'))) like 'OK:%',
                'R6 setup: the admin copies the child into it');
  perform pp.ok(pp.run(pp.get('ADMIN'), format('select public.athlete_player_unlink(%L)::text', pp.get('MATEO'))) like 'OK:%', 'R6 setup: unlink the original');
  perform pp.ok((select revoked_profile_id = pp.get('P1') and profile_id is null from public.player_accounts where athlete_id = pp.get('MATEO')),
                'R6 (a): the paused login is remembered after the unlink');
  perform pp.ok(pp.run(pp.get('ADMIN'), format('select public.athlete_player_link(%L, %L)::text', v_dup, pp.get('P1'))) like 'ERR:%RESTORE_REQUIRED%',
                'R6 (a): the paused login cannot be linked to the copy');
  perform pp.ok(pp.run(null, format('select public.ta_link_player(%L, %L, %L)::text', v_dup, pp.get('P1'), pp.get('ORGA')), 'svc') like 'ERR:%RESTORE_REQUIRED%',
                'R6 (a): nor through any other link path');
  perform pp.ok(pp.run(pp.get('ADMIN'), pp.assist(v_dup, pp.get('FIN'))) like 'ERR:%',
                'R6: the assisted approve on the copy fails');
  perform pp.ok(pp.status(v_dup) is null and pp.run(pp.get('P1'), 'select public.current_player_athlete_id()::text') = 'OK:<null>',
                'R6: FINAL the login is not a player anywhere');
  -- The original can still be re-linked (carry-forward on the same athlete).
  r := pp.run(pp.get('ADMIN'), format('select public.athlete_player_link(%L, %L)::text', pp.get('MATEO'), pp.get('P1')));
  perform pp.ok(r like 'OK:%' and (select status = 'revoked' and profile_id = pp.get('P1') from public.player_accounts where athlete_id = pp.get('MATEO')),
                'R6: re-linking the original keeps the revoke');
end $$;
rollback;

-- R6 (c)/(d): staff named as guardian; a copy of a paused child with a new login.
begin;
do $$
declare v_dup uuid := '00000000-0000-0000-0000-0000000dd012'; v jsonb; r text;
begin
  insert into public.family_members (family_id, profile_id, relation, is_primary, created_at)
  values ('00000000-0000-0000-0000-000000000061', pp.get('FIN'), 'guardian', false, now() - interval '3 days');
  perform pp.ok(pp.run(pp.get('ADMIN'), pp.assist(pp.get('MATEO'), pp.get('FIN'))) like 'ERR:%GUARDIAN_IS_STAFF%',
                'R6 (c): a staff member (finance) cannot be named as the confirming guardian');
  v := pp.j(pp.run(pp.get('ADMIN'), format('select public.player_account_admin_view(%L)::text', pp.get('MATEO'))));
  perform pp.ok(v->'guardians' @> jsonb_build_array(jsonb_build_object('profile_id', pp.get('FIN'), 'is_staff', true, 'can_confirm', false)),
                'R6 (c): admin view: staff guardian not selectable');
  -- (d) Mateo paused by guardian 2; a copy in another family with a fresh login.
  perform pp.active_then_g2_revokes();
  insert into public.families (id, org_id, name) values ('00000000-0000-0000-0000-0000000dd011', pp.get('ORGA'), 'Dup family 2');
  insert into public.family_members (family_id, profile_id, relation, is_primary, created_at)
  values ('00000000-0000-0000-0000-0000000dd011', pp.get('OP'), 'guardian', true, now() - interval '3 days');
  insert into public.athletes (id, org_id, family_id, first_name, last_name, dob)
  select v_dup, org_id, '00000000-0000-0000-0000-0000000dd011', ' ' || upper(first_name), last_name || '  ', dob from public.athletes where id = pp.get('MATEO');
  r := pp.run(pp.get('ADMIN'), format('select public.athlete_player_link(%L, %L)::text', v_dup, pp.get('P3')));
  perform pp.ok(r like 'OK:%' and pp.status(v_dup) = 'pending', 'R6 (d) setup: a new login on the copy is pending');
  perform pp.ok(pp.run(pp.get('ADMIN'), pp.assist(v_dup, pp.get('OP'))) like 'ERR:%DUPLICATE_OF_PAUSED%',
                'R6 (d): the copy of a paused child (same normalised name + DOB) cannot be approved by the office');
  perform pp.ok((pp.j(pp.run(pp.get('ADMIN'), format('select public.player_account_admin_view(%L)::text', v_dup)))->>'duplicate_of_paused')::boolean,
                'R6 (d): admin view flags the copy');
  perform pp.ok(pp.status(v_dup) = 'pending', 'R6 (d): still pending');
end $$;
rollback;

-- R6 (b): moving a membership to another family is a new membership.
begin;
do $$
begin
  update public.family_members set family_id = '00000000-0000-0000-0000-000000000062'
   where family_id = '00000000-0000-0000-0000-000000000061' and profile_id = pp.get('G2');
  perform pp.ok((select created_at > now() - interval '1 minute' from public.family_members
                  where family_id = '00000000-0000-0000-0000-000000000062' and profile_id = pp.get('G2')),
                'R6 (b): a family_id change resets created_at (any role)');
  perform pp.ok(pp.run(pp.get('ADMIN'), pp.assist(pp.get('LUCAS'), pp.get('G2'))) like 'ERR:%',
                'R6 (b): the moved guardian cannot be named at once');
end $$;
rollback;

-- R7. PoC r2/q6: no delete / truncate of a protective revoke.
begin;
do $$
begin
  perform pp.active_then_g2_revokes();
  perform pp.ok(pp.run(null, format('with u as (delete from public.player_accounts where athlete_id = %L returning 1) select count(*)::text from u', pp.get('MATEO')), 'svc') like 'ERR:%RESTORE_REQUIRED%',
                'R7: the service role cannot delete a paused account');
  perform pp.ok(pp.status(pp.get('MATEO')) = 'revoked', 'R7: FINAL still revoked');
  perform pp.ok(pp.run(null, 'truncate public.player_accounts', 'svc') like 'ERR:%'
                and pp.run(pp.get('ADMIN'), 'truncate public.player_accounts') like 'ERR:%'
                and pp.run(null, 'truncate public.player_account_assisted_consents', 'svc') like 'ERR:%',
                'R7: no TRUNCATE of the player tables from the API roles');
end $$;
rollback;

begin;
do $$
begin
  -- The cascade of deleting the athlete still removes it.
  perform public.ta_link_player(pp.get('A14'), pp.get('P14'), pp.get('ORGA'));
  perform pp.ok(pp.j(pp.run(pp.get('CARLA'), format('select public.player_account_revoke(%L, ''no'')::text', pp.get('A14'))))->>'status' = 'revoked',
                'R7 setup: Carla pauses Noa');
  delete from public.athletes where id = pp.get('A14');
  perform pp.ok(pp.status(pp.get('A14')) is null, 'R7: deleting the athlete cascades');
end $$;
rollback;

-- ===========================================================================
-- Round 4 (migration 20250420109890). R8 is PoC r2/q9b: on 20250420109880
-- the copy ended active with the paused login.
-- ===========================================================================
begin;
do $$
declare r text; v_dup uuid := '00000000-0000-0000-0000-0000000dd022';
begin
  perform pp.run(pp.get('CARLA'), format('select public.player_account_approve(%L)::text', pp.get('MATEO')));
  perform pp.ok(pp.run(pp.get('ADMIN'), format('select public.athlete_player_unlink(%L)::text', pp.get('MATEO'))) like 'OK:%', 'R8 setup: the admin unlinks first');
  r := pp.run(pp.get('G2'), format('select public.player_account_revoke(%L, ''no'')::text', pp.get('MATEO')));
  perform pp.ok((pp.j(r)->>'upgraded')::boolean, 'R8 setup: guardian 2 then pauses (upgrade of the unlink)');
  perform pp.ok((select last_profile_id = pp.get('P1') and revoked_profile_id = pp.get('P1') and revoked_by_guardian
                   from public.player_accounts where athlete_id = pp.get('MATEO')),
                'R8: the paused login is known from last_profile_id (revoked_profile_id = P1)');
  insert into public.families (id, org_id, name) values ('00000000-0000-0000-0000-0000000dd021', pp.get('ORGA'), 'Dup family 3');
  insert into public.family_members (family_id, profile_id, relation, is_primary, created_at)
  values ('00000000-0000-0000-0000-0000000dd021', pp.get('OP'), 'guardian', true, now() - interval '3 days');
  insert into public.athletes (id, org_id, family_id, first_name, last_name, dob)
  select v_dup, org_id, '00000000-0000-0000-0000-0000000dd021', 'Matéo', last_name, dob from public.athletes where id = pp.get('MATEO');
  perform pp.ok(pp.run(pp.get('ADMIN'), format('select public.athlete_player_link(%L, %L)::text', v_dup, pp.get('P1'))) like 'ERR:%RESTORE_REQUIRED%',
                'R8: the paused login cannot be linked to the copy');
  perform pp.ok(pp.status(v_dup) is null and pp.run(pp.get('P1'), 'select public.current_player_athlete_id()::text') = 'OK:<null>',
                'R8: FINAL the login is not a player anywhere');
  -- A new login on the accented copy: the duplicate check folds accents.
  r := pp.run(pp.get('ADMIN'), format('select public.athlete_player_link(%L, %L)::text', v_dup, pp.get('P3')));
  perform pp.ok(r like 'OK:%', 'R8 setup: a fresh login on the copy');
  perform pp.ok(pp.run(pp.get('ADMIN'), pp.assist(v_dup, pp.get('OP'))) like 'ERR:%DUPLICATE_OF_PAUSED%',
                'R8: "Matéo" is a copy of the paused "Mateo" (accent-folded)');
end $$;
rollback;

begin;
do $$
declare v_dup uuid := '00000000-0000-0000-0000-0000000dd032';
begin
  -- Same last name, DOB within a year, another first name: still a duplicate.
  perform pp.active_then_g2_revokes();
  insert into public.families (id, org_id, name) values ('00000000-0000-0000-0000-0000000dd031', pp.get('ORGA'), 'Dup family 4');
  insert into public.family_members (family_id, profile_id, relation, is_primary, created_at)
  values ('00000000-0000-0000-0000-0000000dd031', pp.get('OP'), 'guardian', true, now() - interval '3 days');
  insert into public.athletes (id, org_id, family_id, first_name, last_name, dob)
  select v_dup, org_id, '00000000-0000-0000-0000-0000000dd031', 'Teo', upper(last_name), dob + 200 from public.athletes where id = pp.get('MATEO');
  perform pp.run(pp.get('ADMIN'), format('select public.athlete_player_link(%L, %L)::text', v_dup, pp.get('P3')));
  perform pp.ok(pp.run(pp.get('ADMIN'), pp.assist(v_dup, pp.get('OP'))) like 'ERR:%DUPLICATE_OF_PAUSED%',
                'R8: same last name + DOB within a year matches');
  update public.athletes set dob = dob + 400 where id = v_dup;
  perform pp.ok(pp.run(pp.get('ADMIN'), pp.assist(v_dup, pp.get('OP'))) not like '%DUPLICATE_OF_PAUSED%',
                'R8: a DOB more than a year apart with another first name does not match');
end $$;
rollback;

begin;
do $$
declare r text;
begin
  -- Another club: still blocked, with the bare generic error.
  perform pp.active_then_g2_revokes();
  insert into public.org_memberships (org_id, profile_id, roles) values (pp.get('ORGB'), pp.get('P1'), '{}');
  r := pp.run(pp.get('BA'), format('select public.athlete_player_link(%L, %L)::text', pp.get('AB'), pp.get('P1')));
  perform pp.ok(r = 'ERR:RESTORE_REQUIRED', 'N: another club''s admin gets only the bare RESTORE_REQUIRED (' || r || ')');
  perform pp.ok(pp.run(pp.get('BA'), format('select count(*)::text from public.player_accounts where profile_id = %L or last_profile_id = %L', pp.get('P1'), pp.get('P1'))) = 'OK:0',
                'N: and reads no org-A account row');
end $$;
rollback;
