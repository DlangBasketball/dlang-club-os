-- Player portal e2e seed (synthetic data only, LOCAL STACK ONLY: 127.0.0.1:54322).
--
-- NEVER run against production or a shared hosted database.
-- Driven by scripts/e2e/seed-player-portal.mjs, which first creates the
-- synthetic auth users through the local GoTrue admin API, then runs:
--   psql -v mode=seed -f scripts/e2e/seed-player-portal.sql   (reset + seed, idempotent)
--   psql -v mode=undo -f scripts/e2e/seed-player-portal.sql   (remove every row below)
-- "seed" always starts with the undo section, so it doubles as a reset to the
-- initial state between test runs.
--
-- Fixed ids: c0a0e2e0-0000-4000-8000-0000000000xx (all synthetic, clearly fake).
-- Club: the DLang demo org 00000000-0000-0000-0000-000000000001.
-- Users (password password123, created by the .mjs driver):
--   qa.pp.guardian1@example.test  guardian A (primary) of the QA family
--   qa.pp.guardian2@example.test  guardian B of the QA family
--   qa.pp.kid@example.test        Lina Qakid, 9   -> player login PENDING (under 12)
--   qa.pp.teen@example.test       Tom Qateen, 14  -> player login ACTIVE (own e-mail)
--   qa.pp.adult@example.test      Max Qaadult, 20 -> player login ACTIVE (18+)
--   (Zoe Qapair, 10, has no login: the device-pairing target.)
-- Shared data touched (restored by undo): app_settings.settings.bookings_enabled
-- (absent in the demo seed = off; the seed sets it true, undo removes it again)
-- and player_portal_enabled (kept "true" as the brief requires).

\set ON_ERROR_STOP on
-- ---------------------------------------------------------------------------
-- Production guard (security review rounds 2-3, S2): this file writes to the
-- DLang org id, so it refuses to run unless
--   1. psql was given -v local_ok=1 (the .mjs driver passes it), AND
--   2. the connection is local to the database server: inet_server_addr() is
--      null (unix socket) or loopback. The driver runs psql INSIDE the local
--      Supabase db container (docker exec ... psql, unix socket), so this
--      holds locally; a TCP connection from outside (the 54322 port, a hosted
--      project, a pooler) is refused even with local_ok set.
-- ---------------------------------------------------------------------------
\if :{?local_ok}
\else
  \set local_ok 0
\endif
select set_config('seed.local_ok', :'local_ok', false);
do $guard$
declare s inet := inet_server_addr();
begin
  if current_setting('seed.local_ok', true) is distinct from '1' then
    raise exception 'seed-player-portal.sql refused: pass -v local_ok=1 (local stack only)';
  end if;
  if s is not null and not (host(s)::inet <<= '127.0.0.0/8'::inet or host(s)::inet = '::1'::inet) then
    raise exception 'seed-player-portal.sql refused: % is not a local connection (run it through the .mjs driver: docker exec ... psql)', host(s);
  end if;
end $guard$;

\if :{?mode}
\else
  \set mode seed
\endif
-- requests=both (default: a pending camp + PT request, two separate guardian
-- decisions since 20250420109900), camp (camp only) or none.
\if :{?requests}
\else
  \set requests both
\endif

begin;

-- ---------------------------------------------------------------------------
-- UNDO (also the first half of every seed run)
-- ---------------------------------------------------------------------------
create temp table qa_ath on commit drop as
  select unnest(array[
    'c0a0e2e0-0000-4000-8000-0000000000a1', 'c0a0e2e0-0000-4000-8000-0000000000a2',
    'c0a0e2e0-0000-4000-8000-0000000000a3', 'c0a0e2e0-0000-4000-8000-0000000000a4']::uuid[]) as id;
create temp table qa_fam on commit drop as select 'c0a0e2e0-0000-4000-8000-0000000000f1'::uuid as id;
create temp table qa_inv on commit drop as
  select i.id from public.invoices i
   where i.family_id in (select id from qa_fam) or i.athlete_id in (select id from qa_ath);
create temp table qa_conv on commit drop as
  select c.id from public.msg_conversations c
   where c.athlete_id in (select id from qa_ath)
      or c.team_id = 'c0a0e2e0-0000-4000-8000-0000000000e1'
      or c.id in (select p.conversation_id from public.msg_participants p
                    join public.profiles pf on pf.id = p.profile_id
                   where pf.email::text like 'qa.pp.%@example.test');

delete from public.msg_deferred_notifications where conversation_id in (select id from qa_conv);
delete from public.msg_reports where conversation_id in (select id from qa_conv);
delete from public.msg_attachments where conversation_id in (select id from qa_conv);
delete from public.msg_read_state where conversation_id in (select id from qa_conv);
delete from public.msg_messages where conversation_id in (select id from qa_conv);
delete from public.msg_participants where conversation_id in (select id from qa_conv);
delete from public.msg_conversations where id in (select id from qa_conv);

delete from public.invoice_checkout_sessions where invoice_id in (select id from qa_inv);
delete from public.payments where invoice_id in (select id from qa_inv);
update public.registrations set invoice_id = null where invoice_id in (select id from qa_inv);
update public.training_bookings set invoice_id = null where invoice_id in (select id from qa_inv);
delete from public.invoice_items where invoice_id in (select id from qa_inv);
delete from public.invoices where id in (select id from qa_inv);

delete from public.guardian_consent_requests where athlete_id in (select id from qa_ath);
delete from public.training_bookings where athlete_id in (select id from qa_ath)
   or session_id in (select id from public.training_sessions where service_id = 'c0a0e2e0-0000-4000-8000-0000000000d1');
delete from public.registrations where athlete_id in (select id from qa_ath)
   or program_id = 'c0a0e2e0-0000-4000-8000-0000000000c1';
delete from public.event_rsvps where athlete_id in (select id from qa_ath)
   or event_id in (select id from public.events where team_id = 'c0a0e2e0-0000-4000-8000-0000000000e1');
delete from public.events where team_id = 'c0a0e2e0-0000-4000-8000-0000000000e1';
delete from public.events where id = 'c0a0e2e0-0000-4000-8000-0000000000e9';  -- other club's event (cross-tenant URL check)
delete from public.team_memberships where team_id = 'c0a0e2e0-0000-4000-8000-0000000000e1' or athlete_id in (select id from qa_ath);
delete from public.team_coaches where team_id = 'c0a0e2e0-0000-4000-8000-0000000000e1';
delete from public.teams where id = 'c0a0e2e0-0000-4000-8000-0000000000e1';
delete from public.training_sessions where service_id in ('c0a0e2e0-0000-4000-8000-0000000000d1', 'c0a0e2e0-0000-4000-8000-0000000000d2');
delete from public.training_bookings where service_id = 'c0a0e2e0-0000-4000-8000-0000000000d2';
delete from public.coach_availability where id::text like 'c0a0e2e0-0000-4000-8000-0000000003%';
delete from public.training_service_coaches where service_id in ('c0a0e2e0-0000-4000-8000-0000000000d1', 'c0a0e2e0-0000-4000-8000-0000000000d2');
delete from public.training_services where id in ('c0a0e2e0-0000-4000-8000-0000000000d1', 'c0a0e2e0-0000-4000-8000-0000000000d2');
delete from public.camp_price_options where program_id = 'c0a0e2e0-0000-4000-8000-0000000000c1';
delete from public.camp_age_groups where program_id = 'c0a0e2e0-0000-4000-8000-0000000000c1';
delete from public.camp_editions where program_id = 'c0a0e2e0-0000-4000-8000-0000000000c1';
-- The camp programme is archived, not deleted: the guardians' camp consents reference it (immutable records).
update public.programs set status = 'archived', archived_at = now() where id = 'c0a0e2e0-0000-4000-8000-0000000000c1' and archived_at is null;

delete from public.player_account_tokens where athlete_id in (select id from qa_ath);
delete from public.player_pairing_codes where athlete_id in (select id from qa_ath);
delete from public.participant_bookers where athlete_id in (select id from qa_ath);
delete from public.athlete_medical where athlete_id in (select id from qa_ath);
-- Managed (device) logins created by pairing one of our athletes: the profile
-- goes here, the auth user is deleted by the .mjs driver (it lists them first).
update public.athletes set player_profile_id = null where id in (select id from qa_ath);
-- A paused account cannot be deleted (20250420109880): the local seed lifts
-- the pause of its own synthetic athletes first (sanctioned-restore flag).
do $undo$
declare r record;
begin
  for r in select pa.athlete_id from public.player_accounts pa where pa.athlete_id in (select id from qa_ath) and pa.status = 'revoked' loop
    perform set_config('app.player_restore_ok', r.athlete_id::text, true);
    update public.player_accounts set status = 'pending' where athlete_id = r.athlete_id;
  end loop;
  perform set_config('app.player_restore_ok', '', true);
end $undo$;
delete from public.player_accounts where athlete_id in (select id from qa_ath);
-- Self-booking switch / monthly limit (20250420109900): rows are write-locked
-- outside the RPCs; the local seed resets its own synthetic athletes with the
-- per-athlete sanctioned flag (club default again, no limit).
do $undo_sb$
declare r record;
begin
  if to_regclass('public.player_self_booking_permissions') is null then return; end if;
  for r in execute 'select athlete_id from public.player_self_booking_permissions where athlete_id in (select id from qa_ath)' loop
    perform set_config('app.player_selfbook_ok', r.athlete_id::text, true);
    execute 'update public.player_self_booking_permissions
                set allowed = null, off_by = null, off_at = null, set_by = null, set_at = null, set_via = null,
                    recorded_by = null, channel = null, confirmed_on = null, monthly_limit = null, limit_currency = null,
                    limit_set_by = null, limit_set_at = null
              where athlete_id = $1' using r.athlete_id;
  end loop;
  perform set_config('app.player_selfbook_ok', '', true);
end $undo_sb$;
-- Athletes and the family are kept (archived) rather than deleted: consent
-- acceptances are immutable by design (trg_consent_immutable), and pairing /
-- approval tests record some. The seed below un-archives and resets them.
update public.athletes set archived_at = now() where id in (select id from qa_ath) and archived_at is null;
delete from public.family_members where family_id in (select id from qa_fam);
update public.families set status = 'archived', archived_at = now() where id in (select id from qa_fam) and archived_at is null;
delete from public.notifications where recipient_id in (select id from public.profiles where email::text like 'qa.pp.%@example.test');
delete from public.staff_roles where profile_id in (select id from public.profiles where email::text like 'qa.pp.%@example.test');

update public.app_settings
   set settings = jsonb_set(settings - 'bookings_enabled', '{player_portal_enabled}', 'true'::jsonb, true)
 where org_id = '00000000-0000-0000-0000-000000000001';

select (:'mode' = 'undo') as is_undo \gset
\if :is_undo
  commit;
  \echo 'player-portal seed: removed'
  \quit
\endif

-- ---------------------------------------------------------------------------
-- SEED
-- ---------------------------------------------------------------------------
do $$
declare
  v_org constant uuid := '00000000-0000-0000-0000-000000000001';
  v_derrick constant uuid := '00000000-0000-0000-0000-000000000011';
  g1 uuid; g2 uuid; kid uuid; teen uuid; adult uuid; d date; i int;
  v_mon date;
begin
  select id into g1 from auth.users where email = 'qa.pp.guardian1@example.test';
  select id into g2 from auth.users where email = 'qa.pp.guardian2@example.test';
  select id into kid from auth.users where email = 'qa.pp.kid@example.test';
  select id into teen from auth.users where email = 'qa.pp.teen@example.test';
  select id into adult from auth.users where email = 'qa.pp.adult@example.test';
  if g1 is null or g2 is null or kid is null or teen is null or adult is null then
    raise exception 'run scripts/e2e/seed-player-portal.mjs (creates the auth users first)';
  end if;

  update public.profiles set org_id = v_org, onboarding_completed_at = coalesce(onboarding_completed_at, now()), is_active = true,
         full_name = case id when g1 then 'Ada Qaguardian' when g2 then 'Ben Qaguardian' when kid then 'Lina Qakid'
                             when teen then 'Tom Qateen' else 'Max Qaadult' end
   where id in (g1, g2, kid, teen, adult);

  -- Club settings this seed relies on (restored by undo).
  update public.app_settings
     set settings = jsonb_set(jsonb_set(settings, '{bookings_enabled}', 'true'::jsonb, true),
                              '{player_portal_enabled}', 'true'::jsonb, true)
   where org_id = v_org;

  insert into public.families (id, org_id, name, contact_name, contact_email, phone, city)
  values ('c0a0e2e0-0000-4000-8000-0000000000f1', v_org, 'QA Portail Famille', 'Ada Qaguardian',
          'qa.pp.guardian1@example.test', '+41 00 000 00 01', 'Testville')
  on conflict (id) do update set name = excluded.name, contact_name = excluded.contact_name, contact_email = excluded.contact_email,
     phone = excluded.phone, city = excluded.city, status = 'active', archived_at = null, archived_by = null;
  -- An established family (109910: a minor self-books only with a family
  -- member of 24 h or more who is not staff).
  insert into public.family_members (family_id, profile_id, relation, is_primary, created_at) values
    ('c0a0e2e0-0000-4000-8000-0000000000f1', g1, 'mother', true, now() - interval '3 days'),
    ('c0a0e2e0-0000-4000-8000-0000000000f1', g2, 'father', false, now() - interval '3 days');

  -- Ages relative to today, so the seed keeps working next year.
  insert into public.athletes (id, org_id, family_id, first_name, last_name, dob, notes) values
    ('c0a0e2e0-0000-4000-8000-0000000000a1', v_org, 'c0a0e2e0-0000-4000-8000-0000000000f1', 'Lina', 'Qakid',
     (current_date - interval '9 years 3 months')::date, 'QA-NOTE-MARKER'),
    ('c0a0e2e0-0000-4000-8000-0000000000a2', v_org, 'c0a0e2e0-0000-4000-8000-0000000000f1', 'Tom', 'Qateen',
     (current_date - interval '14 years 2 months')::date, 'QA-NOTE-MARKER'),
    ('c0a0e2e0-0000-4000-8000-0000000000a3', v_org, 'c0a0e2e0-0000-4000-8000-0000000000f1', 'Max', 'Qaadult',
     (current_date - interval '20 years 1 month')::date, 'QA-NOTE-MARKER'),
    ('c0a0e2e0-0000-4000-8000-0000000000a4', v_org, 'c0a0e2e0-0000-4000-8000-0000000000f1', 'Zoe', 'Qapair',
     (current_date - interval '10 years 4 months')::date, 'QA-NOTE-MARKER')
  on conflict (id) do update set first_name = excluded.first_name, last_name = excluded.last_name, dob = excluded.dob,
     notes = excluded.notes, family_id = excluded.family_id, status = 'active', archived_at = null, archived_by = null;
  insert into public.athlete_medical (org_id, athlete_id, allergies, conditions, emergency_contact_phone)
  select v_org, id, 'QA-MED-MARKER peanuts', 'QA-MED-MARKER asthma', '+41 00 000 00 09' from qa_ath;

  -- Player logins: the trigger creates player_accounts (kid -> pending, teen/adult -> active).
  update public.athletes set player_profile_id = kid where id = 'c0a0e2e0-0000-4000-8000-0000000000a1';
  update public.athletes set player_profile_id = teen where id = 'c0a0e2e0-0000-4000-8000-0000000000a2';
  update public.athletes set player_profile_id = adult where id = 'c0a0e2e0-0000-4000-8000-0000000000a3';

  -- Team (coach: Derrick, synthetic login derrick@dlang.test) + events for 3 weeks.
  insert into public.teams (id, org_id, name, sport, age_group, is_active)
  values ('c0a0e2e0-0000-4000-8000-0000000000e1', v_org, 'QA Portal U14', 'basketball', 'U14', true);
  insert into public.team_coaches (team_id, coach_id, org_id, role)
  values ('c0a0e2e0-0000-4000-8000-0000000000e1', v_derrick, v_org, 'head');
  insert into public.team_memberships (org_id, team_id, athlete_id, jersey_number, position, status, joined_on) values
    (v_org, 'c0a0e2e0-0000-4000-8000-0000000000e1', 'c0a0e2e0-0000-4000-8000-0000000000a1', 7, 'Guard', 'active', current_date - 30),
    (v_org, 'c0a0e2e0-0000-4000-8000-0000000000e1', 'c0a0e2e0-0000-4000-8000-0000000000a2', 14, 'Forward', 'active', current_date - 30),
    (v_org, 'c0a0e2e0-0000-4000-8000-0000000000e1', 'c0a0e2e0-0000-4000-8000-0000000000a3', 23, 'Center', 'active', current_date - 30),
    (v_org, 'c0a0e2e0-0000-4000-8000-0000000000e1', 'c0a0e2e0-0000-4000-8000-0000000000a4', 5, 'Guard', 'active', current_date - 30);
  for i in 0..20 loop
    d := current_date + i;
    if extract(isodow from d) in (1, 3, 5) or i = 0 then
      insert into public.events (org_id, team_id, type, title, location_text, starts_at, ends_at, status)
      values (v_org, 'c0a0e2e0-0000-4000-8000-0000000000e1', 'training', 'QA Practice', 'QA Hall',
              (d + time '17:30') at time zone 'Europe/Zurich', (d + time '19:00') at time zone 'Europe/Zurich', 'scheduled');
    end if;
    if extract(isodow from d) = 6 then
      insert into public.events (org_id, team_id, type, title, location_text, starts_at, ends_at, status, opponent, home_away)
      values (v_org, 'c0a0e2e0-0000-4000-8000-0000000000e1', 'game', 'QA Game', 'QA Hall',
              (d + time '10:00') at time zone 'Europe/Zurich', (d + time '11:30') at time zone 'Europe/Zurich', 'scheduled',
              'QA Opponents', 'home');
    end if;
  end loop;

  -- Another club's event (FC Seeblick demo org): the cross-tenant "open by URL" check.
  insert into public.events (id, org_id, type, title, location_text, starts_at, ends_at, status)
  values ('c0a0e2e0-0000-4000-8000-0000000000e9', '20000000-0000-0000-0000-000000000002', 'training', 'QA Other club practice', 'QA Elsewhere',
          (current_date + 2 + time '18:00') at time zone 'Europe/Zurich', (current_date + 2 + time '19:00') at time zone 'Europe/Zurich', 'scheduled');

  -- Camp open for registration, Mon-Fri, with a whole-week and a day-pick option.
  v_mon := current_date + (8 - extract(isodow from current_date)::int) + 21;   -- a Monday 4 weeks out
  insert into public.programs (id, org_id, slug, name, kind, status, currency, min_age, max_age, is_public, is_active, capacity)
  values ('c0a0e2e0-0000-4000-8000-0000000000c1', v_org, 'qa-portal-camp', 'QA Portal Camp', 'camp', 'published', 'CHF',
          6, null, false, true, 30)
  on conflict (id) do update set name = excluded.name, status = 'published', archived_at = null, status_before_archive = null,
     min_age = excluded.min_age, max_age = excluded.max_age, currency = excluded.currency, is_active = true;
  insert into public.camp_editions (id, org_id, program_id, name, starts_on, ends_on, capacity, status, location_name)
  values ('c0a0e2e0-0000-4000-8000-0000000000c2', v_org, 'c0a0e2e0-0000-4000-8000-0000000000c1', 'Week QA',
          v_mon, v_mon + 4, 20, 'published', 'QA Hall');
  insert into public.camp_age_groups (id, org_id, program_id, label, min_age, max_age, is_active, sort)
  values ('c0a0e2e0-0000-4000-8000-0000000000c3', v_org, 'c0a0e2e0-0000-4000-8000-0000000000c1', 'QA 6+', 6, null, true, 10);
  insert into public.camp_price_options (id, org_id, program_id, label, days_count, includes_lunch, price, is_active, sort) values
    ('c0a0e2e0-0000-4000-8000-0000000000c4', v_org, 'c0a0e2e0-0000-4000-8000-0000000000c1', 'QA Full week', 5, true, 250, true, 10),
    ('c0a0e2e0-0000-4000-8000-0000000000c5', v_org, 'c0a0e2e0-0000-4000-8000-0000000000c1', 'QA Pick 2 days', 2, false, 110, true, 20);

  -- Personal training: a group-kind service with Derrick's open slots (the player catalog lists sessions).
  insert into public.training_services (id, org_id, slug, name, kind, session_type, duration_min, price_chf, max_participants,
                                        min_participants, billing_category, pricing_basis, is_active, bookable_by_families, sort_order)
  values ('c0a0e2e0-0000-4000-8000-0000000000d1', v_org, 'qa-portal-pt', 'QA Small-group PT', 'group', 'group', 60, 40, 3, 1,
          'training', 'per_player_per_session', true, true, 99);
  insert into public.training_service_coaches (org_id, service_id, coach_id)
  values (v_org, 'c0a0e2e0-0000-4000-8000-0000000000d1', v_derrick);
  -- Private 1-on-1 (founder decision 2026-12-22): an individual service and
  -- Derrick's declared availability 09:00-12:00 on the next 5 days (fixed ids).
  insert into public.training_services (id, org_id, slug, name, kind, session_type, duration_min, price_chf, max_participants,
                                        min_participants, billing_category, pricing_basis, is_active, bookable_by_families, sort_order)
  values ('c0a0e2e0-0000-4000-8000-0000000000d2', v_org, 'qa-portal-private', 'QA Private 1-on-1', 'private', 'individual', 60, 90, 1, 1,
          'training', 'per_player_per_session', true, true, 98);
  insert into public.training_service_coaches (org_id, service_id, coach_id)
  values (v_org, 'c0a0e2e0-0000-4000-8000-0000000000d2', v_derrick);
  for i in 2..6 loop
    insert into public.coach_availability (id, org_id, coach_id, starts_at, ends_at)
    values (('c0a0e2e0-0000-4000-8000-00000000030' || i)::uuid, v_org, v_derrick,
            ((current_date + i) + time '09:00') at time zone 'Europe/Zurich',
            ((current_date + i) + time '12:00') at time zone 'Europe/Zurich');
  end loop;
  for i in 2..6 loop
    insert into public.training_sessions (org_id, service_id, coach_id, starts_at, ends_at, capacity, status, location_text)
    values (v_org, 'c0a0e2e0-0000-4000-8000-0000000000d1', v_derrick,
            ((current_date + i) + time '12:00') at time zone 'Europe/Zurich',
            ((current_date + i) + time '13:00') at time zone 'Europe/Zurich', 3, 'scheduled', 'QA Hall');
  end loop;
end $$;

-- Seeded requests are PENDING requests for the guardians: the 14-year-old
-- would book them at once under the self-booking default (13+, 20250420109900),
-- so for requests=camp|both guardian A switches self-booking off first (the
-- same row the parent app writes; sanctioned per-athlete flag, local only).
select :'requests' <> 'none' as sb_off \gset
\if :sb_off
do $sb$
declare g1 uuid;
begin
  if to_regclass('public.player_self_booking_permissions') is null then return; end if;
  select id into g1 from auth.users where email = 'qa.pp.guardian1@example.test';
  perform set_config('app.player_selfbook_ok', 'c0a0e2e0-0000-4000-8000-0000000000a2', true);
  execute $q$insert into public.player_self_booking_permissions (org_id, athlete_id, allowed, off_by, off_at, set_by, set_at, set_via)
             values ($1, $2, false, $3, now(), $3, now(), 'guardian')
             on conflict (athlete_id) do update set allowed = false, off_by = excluded.off_by, off_at = now(),
                                                  set_by = excluded.set_by, set_at = now(), set_via = 'guardian'$q$
    using '00000000-0000-0000-0000-000000000001'::uuid, 'c0a0e2e0-0000-4000-8000-0000000000a2'::uuid, g1;
  perform set_config('app.player_selfbook_ok', '', true);
end $sb$;
\endif

-- Requests, channel and DM are made through the real RPCs as the users
-- themselves (auth.uid() = request.jwt.claims.sub), like the app does.
select id as teen_id from auth.users where email = 'qa.pp.teen@example.test' \gset
select id as pt_session_id from public.training_sessions
 where service_id = 'c0a0e2e0-0000-4000-8000-0000000000d1' order by starts_at limit 1 \gset
set local role authenticated;

-- Pending camp request + pending PT request from the 14-year-old.
select :'requests' in ('both', 'camp') as do_camp, :'requests' = 'both' as do_pt \gset
select set_config('request.jwt.claims', json_build_object('sub', :'teen_id', 'role', 'authenticated')::text, true);
\if :do_camp
select public.player_request_camp(jsonb_build_object(
         'program_id', 'c0a0e2e0-0000-4000-8000-0000000000c1', 'edition_id', 'c0a0e2e0-0000-4000-8000-0000000000c2',
         'price_option_id', 'c0a0e2e0-0000-4000-8000-0000000000c4', 'token_hash', encode(sha256('qa-pp-camp'::bytea), 'hex')),
       gen_random_uuid()) is not null as camp_request;
\endif
\if :do_pt
select public.player_request_training(jsonb_build_object(
         'service_id', 'c0a0e2e0-0000-4000-8000-0000000000d1',
         'session_id', :'pt_session_id',
         'token_hash', encode(sha256('qa-pp-pt'::bytea), 'hex')),
       gen_random_uuid()) is not null as pt_request;
\endif

-- Team channel (coach) and a coach <-> minor DM (guardians are added by the DB).
select set_config('request.jwt.claims', json_build_object('sub', '00000000-0000-0000-0000-0000000000f3', 'role', 'authenticated')::text, true);
select public.msg_start_channel('team', 'c0a0e2e0-0000-4000-8000-0000000000e1', 'QA Portal U14 team', 'QA: welcome to the team channel.') is not null as channel;
select public.msg_start_direct(:'teen_id'::uuid,
                               'QA: hi Tom, bring your ball on Monday.', null, null, true) is not null as dm;
reset role;

commit;
\echo 'player-portal seed: done'
