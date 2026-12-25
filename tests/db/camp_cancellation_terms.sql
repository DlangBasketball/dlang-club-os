-- ============================================================================
-- Cancellation terms (migration 20250420110000). SYNTHETIC DATA ONLY.
-- Every assertion prints PASS/FAIL.
-- ============================================================================
\set ON_ERROR_STOP on
set client_min_messages = notice;
create schema cct;
create function cct.ok(p_cond boolean, p_msg text) returns void language plpgsql as $$
begin raise notice '%', case when coalesce(p_cond, false) then 'PASS — ' else 'FAIL — ' end || p_msg; end $$;
create function cct.refused(p_sql text) returns boolean language plpgsql as $$
begin execute p_sql; return false; exception when check_violation then return true; end $$;

insert into public.programs (id, org_id, slug, name, kind, cancellation_terms) values
  ('00000000-0000-4000-8000-0000000cc001', '00000000-0000-0000-0000-000000000001', 'cct-camp', 'Synthetic camp', 'camp', '{"en": "Terms one", "fr": "Conditions un"}'),
  ('00000000-0000-4000-8000-0000000cc002', '00000000-0000-0000-0000-000000000001', 'cct-none', 'Synthetic camp without terms', 'camp', null);
insert into public.families (id, org_id, name) values ('00000000-0000-4000-8000-0000000cc0f1', '00000000-0000-0000-0000-000000000001', 'Synthetic terms family');
insert into public.athletes (id, org_id, family_id, first_name, last_name, dob) values
  ('00000000-0000-4000-8000-0000000cc0a1', '00000000-0000-0000-0000-000000000001', '00000000-0000-4000-8000-0000000cc0f1', 'Synth', 'One', '2015-01-01'),
  ('00000000-0000-4000-8000-0000000cc0a2', '00000000-0000-0000-0000-000000000001', '00000000-0000-4000-8000-0000000cc0f1', 'Synth', 'Two', '2015-01-01');

-- The caller tries to supply its own copy.
insert into public.registrations (id, org_id, athlete_id, program_id, cancellation_terms_at_booking) values
  ('00000000-0000-4000-8000-0000000cc101', '00000000-0000-0000-0000-000000000001', '00000000-0000-4000-8000-0000000cc0a1', '00000000-0000-4000-8000-0000000cc001', '{"version": 99}'),
  ('00000000-0000-4000-8000-0000000cc102', '00000000-0000-0000-0000-000000000001', '00000000-0000-4000-8000-0000000cc0a1', '00000000-0000-4000-8000-0000000cc002', '{"version": 99}');
select cct.ok((select cancellation_terms_at_booking->'terms' = '{"en": "Terms one", "fr": "Conditions un"}' and cancellation_terms_at_booking->>'version' = '1'
                 from public.registrations where id = '00000000-0000-4000-8000-0000000cc101'), 'booking keeps the camp''s own terms, not the caller''s');
select cct.ok((select cancellation_terms_at_booking is null from public.registrations where id = '00000000-0000-4000-8000-0000000cc102'), 'camp without terms: nothing recorded, caller value dropped');

-- New text: version goes up, the old booking stays as it was.
update public.programs set cancellation_terms = '{"en": "Terms two"}', cancellation_terms_version = 50 where id = '00000000-0000-4000-8000-0000000cc001';
select cct.ok((select cancellation_terms_version = 2 from public.programs where id = '00000000-0000-4000-8000-0000000cc001'), 'version goes up by one and cannot be set by hand');
update public.programs set name = 'Synthetic camp renamed' where id = '00000000-0000-4000-8000-0000000cc001';
select cct.ok((select cancellation_terms_version = 2 from public.programs where id = '00000000-0000-4000-8000-0000000cc001'), 'other edits leave the version alone');
update public.registrations set cancellation_terms_at_booking = null, notes = 'x' where id = '00000000-0000-4000-8000-0000000cc101';
select cct.ok((select cancellation_terms_at_booking->'terms'->>'en' = 'Terms one' and notes = 'x' from public.registrations where id = '00000000-0000-4000-8000-0000000cc101'), 'the copy on a booking never changes; other edits still work');
insert into public.registrations (id, org_id, athlete_id, program_id) values
  ('00000000-0000-4000-8000-0000000cc103', '00000000-0000-0000-0000-000000000001', '00000000-0000-4000-8000-0000000cc0a2', '00000000-0000-4000-8000-0000000cc001');
select cct.ok((select cancellation_terms_at_booking->>'version' = '2' from public.registrations where id = '00000000-0000-4000-8000-0000000cc103'), 'next booking records the new version');

-- Shape of the text.
select cct.ok(cct.refused($q$update public.programs set cancellation_terms = '"text"' where slug = 'cct-camp'$q$), 'plain text refused');
select cct.ok(cct.refused($q$update public.programs set cancellation_terms = '{}' where slug = 'cct-camp'$q$), 'empty object refused');
select cct.ok(cct.refused($q$update public.programs set cancellation_terms = '{"en": " "}' where slug = 'cct-camp'$q$), 'blank text refused');
select cct.ok(cct.refused($q$update public.programs set cancellation_terms = '{"english": "x"}' where slug = 'cct-camp'$q$), 'unknown language key refused');

-- Cross-tenant: the copy is only taken from a programme of the booking's own club.
select cct.ok(pg_get_functiondef('public.registrations_keep_terms()'::regprocedure) like '%p.org_id = new.org_id%', 'copy is limited to the same club');
select cct.ok(not has_function_privilege('anon', 'public.registrations_keep_terms()', 'execute')
          and not has_function_privilege('authenticated', 'public.registrations_keep_terms()', 'execute'), 'trigger function is not callable by clients');
insert into auth.users (id, email, email_confirmed_at) values ('10000000-0000-4000-8000-0000000cc0b1', 'cct-b@example.test', now());
update public.profiles set org_id = '10000000-0000-0000-0000-000000000002' where id = '10000000-0000-4000-8000-0000000cc0b1';
select set_config('request.jwt.claims', '{"sub":"10000000-0000-4000-8000-0000000cc0b1","role":"authenticated"}', false),
       set_config('request.jwt.claim.sub', '10000000-0000-4000-8000-0000000cc0b1', false);
set role authenticated;
select count(*) as n from public.registrations where cancellation_terms_at_booking is not null \gset
reset role;
select cct.ok(:n = 0, 'a member of another club reads no booking terms');
