-- ============================================================================
-- PRODUCTION DATA FIX — camp catalogue = websites (audit 2026-12-20)
-- Register items: WEB-02, WEB-03, WEB-04, WEB-05, WEB-06, WEB-07, WEB-09,
--                 WEB-10 (data part), WEB-13 (prepared only), WEB-24 (optional)
--
-- STATUS: PREPARED, NOT EXECUTED. Needs separate founder approval
-- (CLAUDE.md §11: humans approve production database changes). The founder
-- decided on 2026-12-20 that the three websites are the master for camp
-- dates, venues, hours, ages and prices, and that camps are sold both on
-- WooCommerce and in the app for now. Plain-language before/after for sign-off:
-- docs/audit/2026-12-20/fixes/camps-sync-table.md
--
-- HOW TO RUN (Supabase SQL editor of the PRODUCTION project, or psql):
--   * Run section 0 (read-only overview) first and compare with the values
--     written in the header of each section.
--   * Then run ONE section at a time. Each camp is one transaction:
--       (a) preview SELECTs (read-only)
--       BEGIN
--         guard 1: aborts if the camp has any registration, waitlist entry or
--                  invoice (CAMP_HAS_BOOKINGS) -> stop and flag to the founder
--         guard 2: aborts if any row no longer has the values observed
--                  read-only on 2026-12-20 (STALE_ROW)
--         (b) UPDATE / INSERT to the website values
--         (c) one audit_logs row per changed row, action 'catalogue.sync',
--             org_id from the row, old_data / new_data = changed columns only
--             (the existing audit triggers also write their own UPDATE rows)
--         post-check: aborts unless slots, active ages, active prices and
--             published weeks equal the website values exactly
--       COMMIT
--     If anything raises, the transaction is rolled back automatically.
--   * (d) Each section is followed by a commented ROLLBACK block that restores
--     the exact previous values (and writes 'catalogue.sync.rollback' audit
--     rows). To use it, remove the leading '-- ' of the lines between the
--     ROLLBACK-BEGIN / ROLLBACK-END markers and run it as one transaction.
--
-- RULES APPLIED: no row is deleted. Superseded price options and age groups
-- are deactivated (is_active = false). camp_time_slots has no active flag and
-- every slot of a camp is shown publicly, so a superseded slot is "parked" on
-- the archived demo camp 'easter-camp-2027' (dd010006-…-0005, kind camp, same
-- org, not public): reversible, keeps the row id, never shown to families.
-- Billing entities are not changed (section 10 is commented out).
-- Only catalogue tables (and, for the summer sibling rule, the discounts
-- config table) are read or written; no personal data.
--
-- FOUNDER ANSWERS 2026-12-20 (applied here):
--   1. Summer lunch is included in the price (options includes_lunch = true).
--   2. Zurich venue postcode 8134 (Adliswil) is correct: address kept.
--   3. Youngest group "U8" = minimum age 6 (programmes and age groups of
--      Easter, All Girls, Summer, Back to School, October). 6-7 year olds are
--      regular U8 campers, so the programmes' admin-approval age band (6-7,
--      which the schema only allows below the minimum age) is switched off on
--      these 5 camps (approval_age_min/max -> null; Xmas keeps 8-14 + band).
--   4. Summer: 10 % sibling discount, automatic, from the 2nd child (section 5
--      checks it; the optional section 9 limits it to Summer only).
--
-- Observed read-only on prod 2026-12-20 (org 00000000-0000-0000-0000-000000000001):
--   * every camp programme: 0 registrations, 0 waitlist entries, 0 invoices
--   * winter-skills-clinic-2026 already archived (2026-12-20 11:21 UTC)
--   * 0 rows in website_settings
-- Dry run: whole file applied on a local copy of these rows inside
--   BEGIN … ROLLBACK, then committed, re-run (no double apply) and rolled
--   back again: see the evidence note at the end of camps-sync-table.md.
-- ============================================================================

set timezone = 'UTC';   -- guards compare timestamps in UTC

-- ---------------------------------------------------------------------------
-- 0) OVERVIEW (read-only)
-- ---------------------------------------------------------------------------
select p.slug, p.name, p.status, p.is_public, p.starts_on, p.ends_on, p.price_chf,
       (select count(*) from public.registrations r where r.program_id = p.id)      as registrations,
       (select count(*) from public.waitlist_entries w where w.program_id = p.id)   as waitlist,
       (select count(*) from public.invoices i where i.program_id = p.id)           as invoices
  from public.programs p
 where p.org_id = '00000000-0000-0000-0000-000000000001' and p.kind in ('camp', 'clinic')
 order by p.starts_on;

-- ---------------------------------------------------------------------------
-- 1) Winter Skills Clinic (WEB-07): demo offer, must not be bookable
--    Expected now: status archived, is_public false (done on 2026-12-20).
--    This block is idempotent: it only changes the row if it is live again.
-- ---------------------------------------------------------------------------
select slug, name, status, is_public, is_active, archived_at, price_chf, location,
       (select count(*) from public.registrations r where r.program_id = p.id) as registrations
  from public.programs p where p.id = 'dd010006-0000-4000-8000-000000000004';

begin;
set local timezone = 'UTC';
drop table if exists pg_temp._wsc_before;
create temp table _wsc_before on commit drop as
  select to_jsonb(p) - 'updated_at' as row_data from public.programs p where p.id = 'dd010006-0000-4000-8000-000000000004';
do $guard$ begin
  if exists (select 1 from public.registrations where program_id = 'dd010006-0000-4000-8000-000000000004') then
    raise exception 'CAMP_HAS_BOOKINGS: winter-skills-clinic-2026 has registrations; flag to the founder before archiving';
  end if;
end $guard$;
update public.programs
   set status = 'archived', is_public = false
 where id = 'dd010006-0000-4000-8000-000000000004' and org_id = '00000000-0000-0000-0000-000000000001'
   and (status <> 'archived' or is_public);
insert into public.audit_logs (org_id, actor_id, action, target_table, target_id, old_data, new_data)
select p.org_id, null, 'catalogue.sync', 'programs', p.id,
       jsonb_build_object('status', b.row_data->'status', 'is_public', b.row_data->'is_public'),
       jsonb_build_object('status', p.status, 'is_public', p.is_public, '_source', 'website master, audit 2026-12-20', '_ref', 'WEB-07')
  from public.programs p cross join _wsc_before b
 where p.id = 'dd010006-0000-4000-8000-000000000004'
   and (b.row_data->>'status' is distinct from p.status or (b.row_data->>'is_public')::boolean is distinct from p.is_public);
do $chk$ begin
  if exists (select 1 from public.programs where id = 'dd010006-0000-4000-8000-000000000004' and (status <> 'archived' or is_public)) then
    raise exception 'WEB-07: winter-skills-clinic-2026 still live';
  end if;
  raise notice 'WEB-07: OK, winter-skills-clinic-2026 archived and not public';
end $chk$;
commit;

-- ROLLBACK-BEGIN winter-skills-clinic (restores the state before 2026-12-20 11:21 UTC; NOT recommended)
-- begin;
-- update public.programs set status = 'published', is_public = true
--  where id = 'dd010006-0000-4000-8000-000000000004' and org_id = '00000000-0000-0000-0000-000000000001';
-- insert into public.audit_logs (org_id, action, target_table, target_id, old_data, new_data)
-- values ('00000000-0000-0000-0000-000000000001', 'catalogue.sync.rollback', 'programs', 'dd010006-0000-4000-8000-000000000004',
--         '{"status": "archived", "is_public": false}', '{"status": "published", "is_public": true, "_ref": "WEB-07"}');
-- commit;
-- ROLLBACK-END

-- ---------------------------------------------------------------------------
-- 2) Xmas Camp 2026–27 (already matches the websites)   [WEB-06]
--    programme 0c38d69d-9a13-4e3f-86b4-dfdca7fa27bc (dlang-xmas-camp-2026-27)
--    website source: https://dlangbasketball.ch/product/xmas-camp-2027-lausanne-4-6-january/
--    No change. The website's "both weeks, all 6 days – CHF 300" is reached in the app by booking both weeks in the basket (2 x CHF 150); a single 6-day price option would be wrong because each app week is a 3-day edition. No price option includes lunch, so the Lunch question must be hidden in code (WEB-06, frontend), not in data.
-- ---------------------------------------------------------------------------
-- (a) PREVIEW: current values (read-only; safe to run on its own)
select slug, name, status, is_public, starts_on, ends_on, price_chf, location, schedule->>'summary' as hours, min_age, max_age,
       registration_closes_at,
       (select count(*) from public.registrations r where r.program_id = p.id) as registrations,
       (select count(*) from public.waitlist_entries w where w.program_id = p.id) as waitlist,
       (select count(*) from public.invoices i where i.program_id = p.id) as invoices
  from public.programs p where p.id = '0c38d69d-9a13-4e3f-86b4-dfdca7fa27bc';
select e.name, e.starts_on, e.ends_on, coalesce(v.name, e.location_name) as venue, coalesce(v.address, e.address) as address, coalesce(e.city, v.city) as city,
       e.status, e.registration_closes_at, (select count(*) from public.registrations r where r.camp_edition_id = e.id) as registrations
  from public.camp_editions e left join public.venues v on v.id = e.venue_id
 where e.program_id = '0c38d69d-9a13-4e3f-86b4-dfdca7fa27bc' order by e.starts_on;
select 'slot' as kind, label, starts_at::text as a, ends_at::text as b, null::boolean as active from public.camp_time_slots where program_id = '0c38d69d-9a13-4e3f-86b4-dfdca7fa27bc'
union all select 'age', label, min_age::text, max_age::text, is_active from public.camp_age_groups where program_id = '0c38d69d-9a13-4e3f-86b4-dfdca7fa27bc'
union all select 'price', label, days_count::text || ' d' || case when includes_lunch then ' +lunch' else '' end, price::text, is_active from public.camp_price_options where program_id = '0c38d69d-9a13-4e3f-86b4-dfdca7fa27bc'
order by 1, 2;
-- Verification only (no change, read-only):
do $chk$
declare v jsonb;
begin
  select coalesce(jsonb_agg(jsonb_build_array(label, starts_at::text, ends_at::text) order by sort, starts_at), '[]') into v
    from public.camp_time_slots where program_id = '0c38d69d-9a13-4e3f-86b4-dfdca7fa27bc';
  if v <> '[["Half day", "10:00:00", "12:00:00"]]'::jsonb then raise exception 'dlang-xmas-camp-2026-27: time slots %', v; end if;
  select coalesce(jsonb_agg(jsonb_build_array(label, min_age, max_age) order by sort), '[]') into v
    from public.camp_age_groups where program_id = '0c38d69d-9a13-4e3f-86b4-dfdca7fa27bc' and is_active;
  if v <> '[["8–14", 8, 14]]'::jsonb then raise exception 'dlang-xmas-camp-2026-27: active age groups %', v; end if;
  select coalesce(jsonb_agg(jsonb_build_array(days_count, includes_lunch, price) order by days_count, includes_lunch, price), '[]') into v
    from public.camp_price_options where program_id = '0c38d69d-9a13-4e3f-86b4-dfdca7fa27bc' and is_active;
  if v <> '[[1, false, 50], [2, false, 100], [3, false, 150]]'::jsonb then raise exception 'dlang-xmas-camp-2026-27: active price options %', v; end if;
  select coalesce(jsonb_agg(jsonb_build_array(starts_on::text, ends_on::text) order by starts_on), '[]') into v
    from public.camp_editions where program_id = '0c38d69d-9a13-4e3f-86b4-dfdca7fa27bc' and status = 'published';
  if v <> '[["2026-12-28", "2026-12-30"], ["2027-01-04", "2027-01-06"]]'::jsonb then raise exception 'dlang-xmas-camp-2026-27: published weeks %', v; end if;
  raise notice 'dlang-xmas-camp-2026-27: OK, matches the website values';
end $chk$;

-- ---------------------------------------------------------------------------
-- 3) Easter All Star Camp 2027 (app: "Spring Camp 2027")   [WEB-04]
--    programme 54ea639b-4d49-413e-883e-be62b3e6aa2f (dlang-spring-camp-2027)
--    website source: https://dlangbasketball.ch/product/easter-allstar-camp/
-- ---------------------------------------------------------------------------
-- (a) PREVIEW: current values (read-only; safe to run on its own)
select slug, name, status, is_public, starts_on, ends_on, price_chf, location, schedule->>'summary' as hours, min_age, max_age,
       registration_closes_at,
       (select count(*) from public.registrations r where r.program_id = p.id) as registrations,
       (select count(*) from public.waitlist_entries w where w.program_id = p.id) as waitlist,
       (select count(*) from public.invoices i where i.program_id = p.id) as invoices
  from public.programs p where p.id = '54ea639b-4d49-413e-883e-be62b3e6aa2f';
select e.name, e.starts_on, e.ends_on, coalesce(v.name, e.location_name) as venue, coalesce(v.address, e.address) as address, coalesce(e.city, v.city) as city,
       e.status, e.registration_closes_at, (select count(*) from public.registrations r where r.camp_edition_id = e.id) as registrations
  from public.camp_editions e left join public.venues v on v.id = e.venue_id
 where e.program_id = '54ea639b-4d49-413e-883e-be62b3e6aa2f' order by e.starts_on;
select 'slot' as kind, label, starts_at::text as a, ends_at::text as b, null::boolean as active from public.camp_time_slots where program_id = '54ea639b-4d49-413e-883e-be62b3e6aa2f'
union all select 'age', label, min_age::text, max_age::text, is_active from public.camp_age_groups where program_id = '54ea639b-4d49-413e-883e-be62b3e6aa2f'
union all select 'price', label, days_count::text || ' d' || case when includes_lunch then ' +lunch' else '' end, price::text, is_active from public.camp_price_options where program_id = '54ea639b-4d49-413e-883e-be62b3e6aa2f'
order by 1, 2;

begin;
set local timezone = 'UTC';
create or replace function pg_temp.cs_snap(p_programs uuid[], p_extra uuid[])
returns table (tbl text, id uuid, org_id uuid, row_data jsonb) language sql stable as $f$
  select 'programs', p.id, p.org_id, to_jsonb(p) - 'updated_at' from public.programs p where p.id = any(p_programs)
  union all select 'camp_editions', e.id, e.org_id, to_jsonb(e) - 'updated_at' from public.camp_editions e where e.program_id = any(p_programs)
  union all select 'camp_time_slots', s.id, s.org_id, to_jsonb(s) - 'updated_at' from public.camp_time_slots s where s.program_id = any(p_programs) or s.id = any(p_extra)
  union all select 'camp_age_groups', a.id, a.org_id, to_jsonb(a) - 'updated_at' from public.camp_age_groups a where a.program_id = any(p_programs)
  union all select 'camp_price_options', o.id, o.org_id, to_jsonb(o) - 'updated_at' from public.camp_price_options o where o.program_id = any(p_programs) or o.id = any(p_extra)
  union all select 'program_slug_redirects', r.id, r.org_id, to_jsonb(r) - 'updated_at' from public.program_slug_redirects r where r.program_id = any(p_programs) or r.id = any(p_extra)
$f$;
do $guard$
declare n_reg int; n_wl int; n_inv int;
begin
  select count(*) into n_reg from public.registrations r
   where r.program_id = '54ea639b-4d49-413e-883e-be62b3e6aa2f' or r.camp_edition_id in (select id from public.camp_editions where program_id = '54ea639b-4d49-413e-883e-be62b3e6aa2f');
  select count(*) into n_wl from public.waitlist_entries where program_id = '54ea639b-4d49-413e-883e-be62b3e6aa2f';
  select count(*) into n_inv from public.invoices where program_id = '54ea639b-4d49-413e-883e-be62b3e6aa2f';
  if n_reg + n_wl + n_inv > 0 then
    raise exception 'CAMP_HAS_BOOKINGS: dlang-spring-camp-2027 has % registrations, % waitlist, % invoices. STOP: flag to the founder; families who booked must be told about the change first.', n_reg, n_wl, n_inv;
  end if;
end $guard$;
do $stale$
begin
  if (select jsonb_build_object('name', name, 'description', description, 'price_chf', price_chf, 'location', location, 'schedule', schedule, 'min_age', min_age, 'max_age', max_age, 'approval_age_min', approval_age_min, 'approval_age_max', approval_age_max) from public.programs where id = '54ea639b-4d49-413e-883e-be62b3e6aa2f') is distinct from '{"name": "Spring Camp 2027", "description": "Monday to Friday. Boys & girls. Choose 2 to 5 days, with or without lunch.", "price_chf": 550, "location": "Lausanne", "schedule": {"summary": "Mon–Fri · 09:00–12:00 / 13:30–16:00"}, "min_age": 8, "max_age": 18, "approval_age_min": 6, "approval_age_max": 7}'::jsonb then
    raise exception 'STALE_ROW: public.programs 54ea639b-4d49-413e-883e-be62b3e6aa2f no longer has the values observed on 2026-12-20; re-run the preview and regenerate this block';
  end if;
  if (select jsonb_build_object('name', name, 'venue_id', venue_id, 'location_name', location_name, 'address', address, 'city', city) from public.camp_editions where id = 'c344a063-0cfd-4a0f-9068-1aa7b93b1193') is distinct from '{"name": "Easter 2027", "venue_id": "2bd7ae59-1abb-4dc7-a680-2a9782531166", "location_name": null, "address": null, "city": "Lausanne"}'::jsonb then
    raise exception 'STALE_ROW: public.camp_editions c344a063-0cfd-4a0f-9068-1aa7b93b1193 no longer has the values observed on 2026-12-20; re-run the preview and regenerate this block';
  end if;
  if (select jsonb_build_object('label', label, 'min_age', min_age, 'max_age', max_age, 'time_slot_id', time_slot_id) from public.camp_age_groups where id = '44c4de63-3e78-4605-b9ff-da9ac46cd9e0') is distinct from '{"label": "8–12", "min_age": 8, "max_age": 12, "time_slot_id": null}'::jsonb then
    raise exception 'STALE_ROW: public.camp_age_groups 44c4de63-3e78-4605-b9ff-da9ac46cd9e0 no longer has the values observed on 2026-12-20; re-run the preview and regenerate this block';
  end if;
  if (select jsonb_build_object('is_active', is_active) from public.camp_age_groups where id = 'a0721dc9-3f95-41dd-9b8e-70bd6e179caa') is distinct from '{"is_active": true}'::jsonb then
    raise exception 'STALE_ROW: public.camp_age_groups a0721dc9-3f95-41dd-9b8e-70bd6e179caa no longer has the values observed on 2026-12-20; re-run the preview and regenerate this block';
  end if;
  if (select jsonb_build_object('label', label, 'starts_at', starts_at, 'ends_at', ends_at) from public.camp_time_slots where id = '7c3ba794-f3fb-46ac-af52-44274355126f') is distinct from '{"label": "Morning", "starts_at": "09:00:00", "ends_at": "12:00:00"}'::jsonb then
    raise exception 'STALE_ROW: public.camp_time_slots 7c3ba794-f3fb-46ac-af52-44274355126f no longer has the values observed on 2026-12-20; re-run the preview and regenerate this block';
  end if;
  if (select jsonb_build_object('program_id', program_id) from public.camp_time_slots where id = '60ebee04-e966-45f7-a443-3d48279a781b') is distinct from '{"program_id": "54ea639b-4d49-413e-883e-be62b3e6aa2f"}'::jsonb then
    raise exception 'STALE_ROW: public.camp_time_slots 60ebee04-e966-45f7-a443-3d48279a781b no longer has the values observed on 2026-12-20; re-run the preview and regenerate this block';
  end if;
  if (select jsonb_build_object('label', label, 'price', price, 'includes_lunch', includes_lunch, 'sort', sort) from public.camp_price_options where id = 'dcd96787-300f-453a-8d80-76d1d89a541b') is distinct from '{"label": "2 days – with lunch", "price": 250, "includes_lunch": true, "sort": 1}'::jsonb then
    raise exception 'STALE_ROW: public.camp_price_options dcd96787-300f-453a-8d80-76d1d89a541b no longer has the values observed on 2026-12-20; re-run the preview and regenerate this block';
  end if;
  if (select jsonb_build_object('label', label, 'price', price, 'includes_lunch', includes_lunch, 'sort', sort) from public.camp_price_options where id = 'ad2caa62-a03d-4a1e-baa7-73c7d09bc186') is distinct from '{"label": "3 days – with lunch", "price": 350, "includes_lunch": true, "sort": 3}'::jsonb then
    raise exception 'STALE_ROW: public.camp_price_options ad2caa62-a03d-4a1e-baa7-73c7d09bc186 no longer has the values observed on 2026-12-20; re-run the preview and regenerate this block';
  end if;
  if (select jsonb_build_object('label', label, 'price', price, 'includes_lunch', includes_lunch, 'sort', sort) from public.camp_price_options where id = '76ba6bea-90fb-4e27-be5f-0e264216f60a') is distinct from '{"label": "4 days – with lunch", "price": 450, "includes_lunch": true, "sort": 5}'::jsonb then
    raise exception 'STALE_ROW: public.camp_price_options 76ba6bea-90fb-4e27-be5f-0e264216f60a no longer has the values observed on 2026-12-20; re-run the preview and regenerate this block';
  end if;
  if (select jsonb_build_object('label', label, 'price', price, 'includes_lunch', includes_lunch, 'sort', sort) from public.camp_price_options where id = '8f22cc70-0a05-41bf-ab7d-26a5e0d97567') is distinct from '{"label": "5 days – with lunch", "price": 550, "includes_lunch": true, "sort": 7}'::jsonb then
    raise exception 'STALE_ROW: public.camp_price_options 8f22cc70-0a05-41bf-ab7d-26a5e0d97567 no longer has the values observed on 2026-12-20; re-run the preview and regenerate this block';
  end if;
  if (select jsonb_build_object('is_active', is_active) from public.camp_price_options where id = '7f8b6422-1a7b-4433-8391-11e411960fb0') is distinct from '{"is_active": true}'::jsonb then
    raise exception 'STALE_ROW: public.camp_price_options 7f8b6422-1a7b-4433-8391-11e411960fb0 no longer has the values observed on 2026-12-20; re-run the preview and regenerate this block';
  end if;
  if (select jsonb_build_object('is_active', is_active) from public.camp_price_options where id = 'dd698fbf-16e7-42a2-b16d-24bd4097b6ba') is distinct from '{"is_active": true}'::jsonb then
    raise exception 'STALE_ROW: public.camp_price_options dd698fbf-16e7-42a2-b16d-24bd4097b6ba no longer has the values observed on 2026-12-20; re-run the preview and regenerate this block';
  end if;
  if (select jsonb_build_object('is_active', is_active) from public.camp_price_options where id = 'fa63ed9f-27b6-4158-9462-259159d9513b') is distinct from '{"is_active": true}'::jsonb then
    raise exception 'STALE_ROW: public.camp_price_options fa63ed9f-27b6-4158-9462-259159d9513b no longer has the values observed on 2026-12-20; re-run the preview and regenerate this block';
  end if;
  if (select jsonb_build_object('is_active', is_active) from public.camp_price_options where id = 'd03e7a89-951e-4c0a-b406-f9765ea9f104') is distinct from '{"is_active": true}'::jsonb then
    raise exception 'STALE_ROW: public.camp_price_options d03e7a89-951e-4c0a-b406-f9765ea9f104 no longer has the values observed on 2026-12-20; re-run the preview and regenerate this block';
  end if;
end $stale$;
drop table if exists pg_temp._cs_before;
create temp table _cs_before on commit drop as select * from pg_temp.cs_snap(array['54ea639b-4d49-413e-883e-be62b3e6aa2f']::uuid[], array['7c3ba794-f3fb-46ac-af52-44274355126f', '60ebee04-e966-45f7-a443-3d48279a781b']::uuid[]);

-- (b) changes to the website values
update public.programs
   set name = 'Easter All Star Camp 2027',
       description = 'Easter All Star Camp in Lausanne, 5–9 April 2027, 09:30–16:00. U8–U18, boys and girls. Choose 2 to 5 days; lunch included.',
       price_chf = 250,
       location = 'Salle Omnisports du Vieux Moulin, Lausanne',
       schedule = '{"summary": "Mon–Fri · 09:30–16:00"}'::jsonb,
       min_age = 6,
       max_age = 17,
       approval_age_min = null,
       approval_age_max = null
 where id = '54ea639b-4d49-413e-883e-be62b3e6aa2f' and org_id = '00000000-0000-0000-0000-000000000001';
update public.camp_editions
   set name = '5–9 April',
       venue_id = null,
       location_name = 'Salle Omnisports du Vieux Moulin',
       address = 'Rte des Plaines-du-Loup 6, 1018 Lausanne',
       city = 'Lausanne'
 where id = 'c344a063-0cfd-4a0f-9068-1aa7b93b1193' and org_id = '00000000-0000-0000-0000-000000000001';
update public.camp_age_groups
   set label = 'U8–U18',
       min_age = 6,
       max_age = 17,
       time_slot_id = '7c3ba794-f3fb-46ac-af52-44274355126f'
 where id = '44c4de63-3e78-4605-b9ff-da9ac46cd9e0' and org_id = '00000000-0000-0000-0000-000000000001';
update public.camp_age_groups
   set is_active = false
 where id = 'a0721dc9-3f95-41dd-9b8e-70bd6e179caa' and org_id = '00000000-0000-0000-0000-000000000001';
update public.camp_time_slots
   set label = 'Day',
       starts_at = '09:30:00',
       ends_at = '16:00:00'
 where id = '7c3ba794-f3fb-46ac-af52-44274355126f' and org_id = '00000000-0000-0000-0000-000000000001';
update public.camp_time_slots
   set program_id = 'dd010006-0000-4000-8000-000000000005'
 where id = '60ebee04-e966-45f7-a443-3d48279a781b' and org_id = '00000000-0000-0000-0000-000000000001';
update public.camp_price_options
   set label = '2 days – lunch included',
       price = 250,
       includes_lunch = true,
       sort = 1
 where id = 'dcd96787-300f-453a-8d80-76d1d89a541b' and org_id = '00000000-0000-0000-0000-000000000001';
update public.camp_price_options
   set label = '3 days – lunch included',
       price = 300,
       includes_lunch = true,
       sort = 2
 where id = 'ad2caa62-a03d-4a1e-baa7-73c7d09bc186' and org_id = '00000000-0000-0000-0000-000000000001';
update public.camp_price_options
   set label = '4 days – lunch included',
       price = 400,
       includes_lunch = true,
       sort = 3
 where id = '76ba6bea-90fb-4e27-be5f-0e264216f60a' and org_id = '00000000-0000-0000-0000-000000000001';
update public.camp_price_options
   set label = '5 days (full week) – lunch included',
       price = 495,
       includes_lunch = true,
       sort = 4
 where id = '8f22cc70-0a05-41bf-ab7d-26a5e0d97567' and org_id = '00000000-0000-0000-0000-000000000001';
update public.camp_price_options
   set is_active = false
 where id = '7f8b6422-1a7b-4433-8391-11e411960fb0' and org_id = '00000000-0000-0000-0000-000000000001';
update public.camp_price_options
   set is_active = false
 where id = 'dd698fbf-16e7-42a2-b16d-24bd4097b6ba' and org_id = '00000000-0000-0000-0000-000000000001';
update public.camp_price_options
   set is_active = false
 where id = 'fa63ed9f-27b6-4158-9462-259159d9513b' and org_id = '00000000-0000-0000-0000-000000000001';
update public.camp_price_options
   set is_active = false
 where id = 'd03e7a89-951e-4c0a-b406-f9765ea9f104' and org_id = '00000000-0000-0000-0000-000000000001';

-- (c) audit: one row per changed row
insert into public.audit_logs (org_id, actor_id, action, target_table, target_id, old_data, new_data)
select coalesce(a.org_id, b.org_id), null, 'catalogue.sync', coalesce(a.tbl, b.tbl), coalesce(a.id, b.id),
       case when b.row_data is null then null else
         (select jsonb_object_agg(k, b.row_data -> k) from jsonb_object_keys(coalesce(b.row_data, '{}') || coalesce(a.row_data, '{}')) k
           where (a.row_data -> k) is distinct from (b.row_data -> k)) end,
       (select coalesce(jsonb_object_agg(k, a.row_data -> k), '{}'::jsonb) from jsonb_object_keys(coalesce(b.row_data, '{}') || coalesce(a.row_data, '{}')) k
         where (a.row_data -> k) is distinct from (b.row_data -> k))
       || jsonb_build_object('_source', 'website master, audit 2026-12-20', '_ref', 'WEB-04')
  from pg_temp.cs_snap(array['54ea639b-4d49-413e-883e-be62b3e6aa2f']::uuid[], array['7c3ba794-f3fb-46ac-af52-44274355126f', '60ebee04-e966-45f7-a443-3d48279a781b']::uuid[]) a
  full join _cs_before b on b.tbl = a.tbl and b.id = a.id
 where a.row_data is distinct from b.row_data;

-- post-check: equals the website values, else everything above is rolled back
do $chk$
declare v jsonb;
begin
  select coalesce(jsonb_agg(jsonb_build_array(label, starts_at::text, ends_at::text) order by sort, starts_at), '[]') into v
    from public.camp_time_slots where program_id = '54ea639b-4d49-413e-883e-be62b3e6aa2f';
  if v <> '[["Day", "09:30:00", "16:00:00"]]'::jsonb then raise exception 'dlang-spring-camp-2027: time slots %', v; end if;
  select coalesce(jsonb_agg(jsonb_build_array(label, min_age, max_age) order by sort), '[]') into v
    from public.camp_age_groups where program_id = '54ea639b-4d49-413e-883e-be62b3e6aa2f' and is_active;
  if v <> '[["U8–U18", 6, 17]]'::jsonb then raise exception 'dlang-spring-camp-2027: active age groups %', v; end if;
  select coalesce(jsonb_agg(jsonb_build_array(days_count, includes_lunch, price) order by days_count, includes_lunch, price), '[]') into v
    from public.camp_price_options where program_id = '54ea639b-4d49-413e-883e-be62b3e6aa2f' and is_active;
  if v <> '[[2, true, 250], [3, true, 300], [4, true, 400], [5, true, 495]]'::jsonb then raise exception 'dlang-spring-camp-2027: active price options %', v; end if;
  select coalesce(jsonb_agg(jsonb_build_array(starts_on::text, ends_on::text) order by starts_on), '[]') into v
    from public.camp_editions where program_id = '54ea639b-4d49-413e-883e-be62b3e6aa2f' and status = 'published';
  if v <> '[["2027-04-05", "2027-04-09"]]'::jsonb then raise exception 'dlang-spring-camp-2027: published weeks %', v; end if;
  -- U8 minimum age 6 (founder 2026-12-20); 6-7 year olds are regular U8 campers, so the
  -- admin-approval age band (was 6-7, only allowed below the minimum age) is off
  select jsonb_build_array(min_age, max_age, approval_age_min, approval_age_max) into v from public.programs where id = '54ea639b-4d49-413e-883e-be62b3e6aa2f';
  if v <> '[6, 17, null, null]'::jsonb then raise exception 'dlang-spring-camp-2027: programme ages (min, max, approval band) %', v; end if;
  raise notice 'dlang-spring-camp-2027: OK, matches the website values';
end $chk$;
commit;

-- (d) ROLLBACK-BEGIN easter (restores every value observed on 2026-12-20)
-- begin;
-- set local timezone = 'UTC';
-- create or replace function pg_temp.cs_snap(p_programs uuid[], p_extra uuid[])
-- returns table (tbl text, id uuid, org_id uuid, row_data jsonb) language sql stable as $f$
--   select 'programs', p.id, p.org_id, to_jsonb(p) - 'updated_at' from public.programs p where p.id = any(p_programs)
--   union all select 'camp_editions', e.id, e.org_id, to_jsonb(e) - 'updated_at' from public.camp_editions e where e.program_id = any(p_programs)
--   union all select 'camp_time_slots', s.id, s.org_id, to_jsonb(s) - 'updated_at' from public.camp_time_slots s where s.program_id = any(p_programs) or s.id = any(p_extra)
--   union all select 'camp_age_groups', a.id, a.org_id, to_jsonb(a) - 'updated_at' from public.camp_age_groups a where a.program_id = any(p_programs)
--   union all select 'camp_price_options', o.id, o.org_id, to_jsonb(o) - 'updated_at' from public.camp_price_options o where o.program_id = any(p_programs) or o.id = any(p_extra)
--   union all select 'program_slug_redirects', r.id, r.org_id, to_jsonb(r) - 'updated_at' from public.program_slug_redirects r where r.program_id = any(p_programs) or r.id = any(p_extra)
-- $f$;
-- drop table if exists pg_temp._cs_before;
-- create temp table _cs_before on commit drop as select * from pg_temp.cs_snap(array['54ea639b-4d49-413e-883e-be62b3e6aa2f']::uuid[], array['7c3ba794-f3fb-46ac-af52-44274355126f', '60ebee04-e966-45f7-a443-3d48279a781b']::uuid[]);
-- update public.camp_time_slots
--    set label = 'Morning',
--        starts_at = '09:00:00',
--        ends_at = '12:00:00'
--  where id = '7c3ba794-f3fb-46ac-af52-44274355126f' and org_id = '00000000-0000-0000-0000-000000000001';
-- update public.camp_time_slots
--    set program_id = '54ea639b-4d49-413e-883e-be62b3e6aa2f'
--  where id = '60ebee04-e966-45f7-a443-3d48279a781b' and org_id = '00000000-0000-0000-0000-000000000001';
-- update public.programs
--    set name = 'Spring Camp 2027',
--        description = 'Monday to Friday. Boys & girls. Choose 2 to 5 days, with or without lunch.',
--        price_chf = 550,
--        location = 'Lausanne',
--        schedule = '{"summary": "Mon–Fri · 09:00–12:00 / 13:30–16:00"}'::jsonb,
--        min_age = 8,
--        max_age = 18,
--        approval_age_min = 6,
--        approval_age_max = 7
--  where id = '54ea639b-4d49-413e-883e-be62b3e6aa2f' and org_id = '00000000-0000-0000-0000-000000000001';
-- update public.camp_editions
--    set name = 'Easter 2027',
--        venue_id = '2bd7ae59-1abb-4dc7-a680-2a9782531166',
--        location_name = null,
--        address = null,
--        city = 'Lausanne'
--  where id = 'c344a063-0cfd-4a0f-9068-1aa7b93b1193' and org_id = '00000000-0000-0000-0000-000000000001';
-- update public.camp_age_groups
--    set label = '8–12',
--        min_age = 8,
--        max_age = 12,
--        time_slot_id = null
--  where id = '44c4de63-3e78-4605-b9ff-da9ac46cd9e0' and org_id = '00000000-0000-0000-0000-000000000001';
-- update public.camp_age_groups
--    set is_active = true
--  where id = 'a0721dc9-3f95-41dd-9b8e-70bd6e179caa' and org_id = '00000000-0000-0000-0000-000000000001';
-- update public.camp_price_options
--    set label = '2 days – with lunch',
--        price = 250,
--        includes_lunch = true,
--        sort = 1
--  where id = 'dcd96787-300f-453a-8d80-76d1d89a541b' and org_id = '00000000-0000-0000-0000-000000000001';
-- update public.camp_price_options
--    set label = '3 days – with lunch',
--        price = 350,
--        includes_lunch = true,
--        sort = 3
--  where id = 'ad2caa62-a03d-4a1e-baa7-73c7d09bc186' and org_id = '00000000-0000-0000-0000-000000000001';
-- update public.camp_price_options
--    set label = '4 days – with lunch',
--        price = 450,
--        includes_lunch = true,
--        sort = 5
--  where id = '76ba6bea-90fb-4e27-be5f-0e264216f60a' and org_id = '00000000-0000-0000-0000-000000000001';
-- update public.camp_price_options
--    set label = '5 days – with lunch',
--        price = 550,
--        includes_lunch = true,
--        sort = 7
--  where id = '8f22cc70-0a05-41bf-ab7d-26a5e0d97567' and org_id = '00000000-0000-0000-0000-000000000001';
-- update public.camp_price_options
--    set is_active = true
--  where id = '7f8b6422-1a7b-4433-8391-11e411960fb0' and org_id = '00000000-0000-0000-0000-000000000001';
-- update public.camp_price_options
--    set is_active = true
--  where id = 'dd698fbf-16e7-42a2-b16d-24bd4097b6ba' and org_id = '00000000-0000-0000-0000-000000000001';
-- update public.camp_price_options
--    set is_active = true
--  where id = 'fa63ed9f-27b6-4158-9462-259159d9513b' and org_id = '00000000-0000-0000-0000-000000000001';
-- update public.camp_price_options
--    set is_active = true
--  where id = 'd03e7a89-951e-4c0a-b406-f9765ea9f104' and org_id = '00000000-0000-0000-0000-000000000001';
-- insert into public.audit_logs (org_id, actor_id, action, target_table, target_id, old_data, new_data)
-- select coalesce(a.org_id, b.org_id), null, 'catalogue.sync.rollback', coalesce(a.tbl, b.tbl), coalesce(a.id, b.id),
--        case when b.row_data is null then null else
--          (select jsonb_object_agg(k, b.row_data -> k) from jsonb_object_keys(coalesce(b.row_data, '{}') || coalesce(a.row_data, '{}')) k
--            where (a.row_data -> k) is distinct from (b.row_data -> k)) end,
--        (select coalesce(jsonb_object_agg(k, a.row_data -> k), '{}'::jsonb) from jsonb_object_keys(coalesce(b.row_data, '{}') || coalesce(a.row_data, '{}')) k
--          where (a.row_data -> k) is distinct from (b.row_data -> k))
--        || jsonb_build_object('_source', 'website master, audit 2026-12-20', '_ref', 'WEB-04')
--   from pg_temp.cs_snap(array['54ea639b-4d49-413e-883e-be62b3e6aa2f']::uuid[], array['7c3ba794-f3fb-46ac-af52-44274355126f', '60ebee04-e966-45f7-a443-3d48279a781b']::uuid[]) a
--   full join _cs_before b on b.tbl = a.tbl and b.id = a.id
--  where a.row_data is distinct from b.row_data;
-- commit;
-- ROLLBACK-END

-- ---------------------------------------------------------------------------
-- 4) All Girls Camp 2027 (matches the websites; only the U8 minimum age 6 is added)   [U8 minimum age 6 (founder 2026-12-20)]
--    programme c812cf7e-68fd-4d41-a642-19645257f838 (dlang-all-girls-camp-2027)
--    website source: https://dlangbasketball.ch/product/all-girls-camp-2027-lausanne-5-7-april/
--    Only change: minimum age 6 for the youngest (U8) group, confirmed by the founder on 2026-12-20; the admin-approval age band 6-7 is switched off (6-7 year olds book directly). The website does not mention lunch for this camp, so no option includes lunch.
-- ---------------------------------------------------------------------------
-- (a) PREVIEW: current values (read-only; safe to run on its own)
select slug, name, status, is_public, starts_on, ends_on, price_chf, location, schedule->>'summary' as hours, min_age, max_age,
       registration_closes_at,
       (select count(*) from public.registrations r where r.program_id = p.id) as registrations,
       (select count(*) from public.waitlist_entries w where w.program_id = p.id) as waitlist,
       (select count(*) from public.invoices i where i.program_id = p.id) as invoices
  from public.programs p where p.id = 'c812cf7e-68fd-4d41-a642-19645257f838';
select e.name, e.starts_on, e.ends_on, coalesce(v.name, e.location_name) as venue, coalesce(v.address, e.address) as address, coalesce(e.city, v.city) as city,
       e.status, e.registration_closes_at, (select count(*) from public.registrations r where r.camp_edition_id = e.id) as registrations
  from public.camp_editions e left join public.venues v on v.id = e.venue_id
 where e.program_id = 'c812cf7e-68fd-4d41-a642-19645257f838' order by e.starts_on;
select 'slot' as kind, label, starts_at::text as a, ends_at::text as b, null::boolean as active from public.camp_time_slots where program_id = 'c812cf7e-68fd-4d41-a642-19645257f838'
union all select 'age', label, min_age::text, max_age::text, is_active from public.camp_age_groups where program_id = 'c812cf7e-68fd-4d41-a642-19645257f838'
union all select 'price', label, days_count::text || ' d' || case when includes_lunch then ' +lunch' else '' end, price::text, is_active from public.camp_price_options where program_id = 'c812cf7e-68fd-4d41-a642-19645257f838'
order by 1, 2;

begin;
set local timezone = 'UTC';
create or replace function pg_temp.cs_snap(p_programs uuid[], p_extra uuid[])
returns table (tbl text, id uuid, org_id uuid, row_data jsonb) language sql stable as $f$
  select 'programs', p.id, p.org_id, to_jsonb(p) - 'updated_at' from public.programs p where p.id = any(p_programs)
  union all select 'camp_editions', e.id, e.org_id, to_jsonb(e) - 'updated_at' from public.camp_editions e where e.program_id = any(p_programs)
  union all select 'camp_time_slots', s.id, s.org_id, to_jsonb(s) - 'updated_at' from public.camp_time_slots s where s.program_id = any(p_programs) or s.id = any(p_extra)
  union all select 'camp_age_groups', a.id, a.org_id, to_jsonb(a) - 'updated_at' from public.camp_age_groups a where a.program_id = any(p_programs)
  union all select 'camp_price_options', o.id, o.org_id, to_jsonb(o) - 'updated_at' from public.camp_price_options o where o.program_id = any(p_programs) or o.id = any(p_extra)
  union all select 'program_slug_redirects', r.id, r.org_id, to_jsonb(r) - 'updated_at' from public.program_slug_redirects r where r.program_id = any(p_programs) or r.id = any(p_extra)
$f$;
do $guard$
declare n_reg int; n_wl int; n_inv int;
begin
  select count(*) into n_reg from public.registrations r
   where r.program_id = 'c812cf7e-68fd-4d41-a642-19645257f838' or r.camp_edition_id in (select id from public.camp_editions where program_id = 'c812cf7e-68fd-4d41-a642-19645257f838');
  select count(*) into n_wl from public.waitlist_entries where program_id = 'c812cf7e-68fd-4d41-a642-19645257f838';
  select count(*) into n_inv from public.invoices where program_id = 'c812cf7e-68fd-4d41-a642-19645257f838';
  if n_reg + n_wl + n_inv > 0 then
    raise exception 'CAMP_HAS_BOOKINGS: dlang-all-girls-camp-2027 has % registrations, % waitlist, % invoices. STOP: flag to the founder; families who booked must be told about the change first.', n_reg, n_wl, n_inv;
  end if;
end $guard$;
do $stale$
begin
  if (select jsonb_build_object('min_age', min_age, 'approval_age_min', approval_age_min, 'approval_age_max', approval_age_max) from public.programs where id = 'c812cf7e-68fd-4d41-a642-19645257f838') is distinct from '{"min_age": null, "approval_age_min": 6, "approval_age_max": 7}'::jsonb then
    raise exception 'STALE_ROW: public.programs c812cf7e-68fd-4d41-a642-19645257f838 no longer has the values observed on 2026-12-20; re-run the preview and regenerate this block';
  end if;
  if (select jsonb_build_object('min_age', min_age) from public.camp_age_groups where id = '9ec090bb-44d6-4b8e-be27-eac608cfa756') is distinct from '{"min_age": null}'::jsonb then
    raise exception 'STALE_ROW: public.camp_age_groups 9ec090bb-44d6-4b8e-be27-eac608cfa756 no longer has the values observed on 2026-12-20; re-run the preview and regenerate this block';
  end if;
end $stale$;
drop table if exists pg_temp._cs_before;
create temp table _cs_before on commit drop as select * from pg_temp.cs_snap(array['c812cf7e-68fd-4d41-a642-19645257f838']::uuid[], array[]::uuid[]);

-- (b) changes to the website values
update public.programs
   set min_age = 6,
       approval_age_min = null,
       approval_age_max = null
 where id = 'c812cf7e-68fd-4d41-a642-19645257f838' and org_id = '00000000-0000-0000-0000-000000000001';
update public.camp_age_groups
   set min_age = 6
 where id = '9ec090bb-44d6-4b8e-be27-eac608cfa756' and org_id = '00000000-0000-0000-0000-000000000001';

-- (c) audit: one row per changed row
insert into public.audit_logs (org_id, actor_id, action, target_table, target_id, old_data, new_data)
select coalesce(a.org_id, b.org_id), null, 'catalogue.sync', coalesce(a.tbl, b.tbl), coalesce(a.id, b.id),
       case when b.row_data is null then null else
         (select jsonb_object_agg(k, b.row_data -> k) from jsonb_object_keys(coalesce(b.row_data, '{}') || coalesce(a.row_data, '{}')) k
           where (a.row_data -> k) is distinct from (b.row_data -> k)) end,
       (select coalesce(jsonb_object_agg(k, a.row_data -> k), '{}'::jsonb) from jsonb_object_keys(coalesce(b.row_data, '{}') || coalesce(a.row_data, '{}')) k
         where (a.row_data -> k) is distinct from (b.row_data -> k))
       || jsonb_build_object('_source', 'website master, audit 2026-12-20', '_ref', 'U8 minimum age 6 (founder 2026-12-20)')
  from pg_temp.cs_snap(array['c812cf7e-68fd-4d41-a642-19645257f838']::uuid[], array[]::uuid[]) a
  full join _cs_before b on b.tbl = a.tbl and b.id = a.id
 where a.row_data is distinct from b.row_data;

-- post-check: equals the website values, else everything above is rolled back
do $chk$
declare v jsonb;
begin
  select coalesce(jsonb_agg(jsonb_build_array(label, starts_at::text, ends_at::text) order by sort, starts_at), '[]') into v
    from public.camp_time_slots where program_id = 'c812cf7e-68fd-4d41-a642-19645257f838';
  if v <> '[["Day", "09:30:00", "16:00:00"]]'::jsonb then raise exception 'dlang-all-girls-camp-2027: time slots %', v; end if;
  select coalesce(jsonb_agg(jsonb_build_array(label, min_age, max_age) order by sort), '[]') into v
    from public.camp_age_groups where program_id = 'c812cf7e-68fd-4d41-a642-19645257f838' and is_active;
  if v <> '[["8U–19U", 6, 18]]'::jsonb then raise exception 'dlang-all-girls-camp-2027: active age groups %', v; end if;
  select coalesce(jsonb_agg(jsonb_build_array(days_count, includes_lunch, price) order by days_count, includes_lunch, price), '[]') into v
    from public.camp_price_options where program_id = 'c812cf7e-68fd-4d41-a642-19645257f838' and is_active;
  if v <> '[[2, false, 175], [3, false, 250]]'::jsonb then raise exception 'dlang-all-girls-camp-2027: active price options %', v; end if;
  select coalesce(jsonb_agg(jsonb_build_array(starts_on::text, ends_on::text) order by starts_on), '[]') into v
    from public.camp_editions where program_id = 'c812cf7e-68fd-4d41-a642-19645257f838' and status = 'published';
  if v <> '[["2027-04-05", "2027-04-07"]]'::jsonb then raise exception 'dlang-all-girls-camp-2027: published weeks %', v; end if;
  -- U8 minimum age 6 (founder 2026-12-20); 6-7 year olds are regular U8 campers, so the
  -- admin-approval age band (was 6-7, only allowed below the minimum age) is off
  select jsonb_build_array(min_age, max_age, approval_age_min, approval_age_max) into v from public.programs where id = 'c812cf7e-68fd-4d41-a642-19645257f838';
  if v <> '[6, 18, null, null]'::jsonb then raise exception 'dlang-all-girls-camp-2027: programme ages (min, max, approval band) %', v; end if;
  raise notice 'dlang-all-girls-camp-2027: OK, matches the website values';
end $chk$;
commit;

-- (d) ROLLBACK-BEGIN girls (restores every value observed on 2026-12-20)
-- begin;
-- set local timezone = 'UTC';
-- create or replace function pg_temp.cs_snap(p_programs uuid[], p_extra uuid[])
-- returns table (tbl text, id uuid, org_id uuid, row_data jsonb) language sql stable as $f$
--   select 'programs', p.id, p.org_id, to_jsonb(p) - 'updated_at' from public.programs p where p.id = any(p_programs)
--   union all select 'camp_editions', e.id, e.org_id, to_jsonb(e) - 'updated_at' from public.camp_editions e where e.program_id = any(p_programs)
--   union all select 'camp_time_slots', s.id, s.org_id, to_jsonb(s) - 'updated_at' from public.camp_time_slots s where s.program_id = any(p_programs) or s.id = any(p_extra)
--   union all select 'camp_age_groups', a.id, a.org_id, to_jsonb(a) - 'updated_at' from public.camp_age_groups a where a.program_id = any(p_programs)
--   union all select 'camp_price_options', o.id, o.org_id, to_jsonb(o) - 'updated_at' from public.camp_price_options o where o.program_id = any(p_programs) or o.id = any(p_extra)
--   union all select 'program_slug_redirects', r.id, r.org_id, to_jsonb(r) - 'updated_at' from public.program_slug_redirects r where r.program_id = any(p_programs) or r.id = any(p_extra)
-- $f$;
-- drop table if exists pg_temp._cs_before;
-- create temp table _cs_before on commit drop as select * from pg_temp.cs_snap(array['c812cf7e-68fd-4d41-a642-19645257f838']::uuid[], array[]::uuid[]);
-- update public.programs
--    set min_age = null,
--        approval_age_min = 6,
--        approval_age_max = 7
--  where id = 'c812cf7e-68fd-4d41-a642-19645257f838' and org_id = '00000000-0000-0000-0000-000000000001';
-- update public.camp_age_groups
--    set min_age = null
--  where id = '9ec090bb-44d6-4b8e-be27-eac608cfa756' and org_id = '00000000-0000-0000-0000-000000000001';
-- insert into public.audit_logs (org_id, actor_id, action, target_table, target_id, old_data, new_data)
-- select coalesce(a.org_id, b.org_id), null, 'catalogue.sync.rollback', coalesce(a.tbl, b.tbl), coalesce(a.id, b.id),
--        case when b.row_data is null then null else
--          (select jsonb_object_agg(k, b.row_data -> k) from jsonb_object_keys(coalesce(b.row_data, '{}') || coalesce(a.row_data, '{}')) k
--            where (a.row_data -> k) is distinct from (b.row_data -> k)) end,
--        (select coalesce(jsonb_object_agg(k, a.row_data -> k), '{}'::jsonb) from jsonb_object_keys(coalesce(b.row_data, '{}') || coalesce(a.row_data, '{}')) k
--          where (a.row_data -> k) is distinct from (b.row_data -> k))
--        || jsonb_build_object('_source', 'website master, audit 2026-12-20', '_ref', 'U8 minimum age 6 (founder 2026-12-20)')
--   from pg_temp.cs_snap(array['c812cf7e-68fd-4d41-a642-19645257f838']::uuid[], array[]::uuid[]) a
--   full join _cs_before b on b.tbl = a.tbl and b.id = a.id
--  where a.row_data is distinct from b.row_data;
-- commit;
-- ROLLBACK-END

-- ---------------------------------------------------------------------------
-- 5) Summer Camps 2027 (Lausanne 5–9 Jul, Zurich 12–16 Jul, Zurich 2–6 Aug)   [WEB-02, WEB-03, WEB-09]
--    programme 13815c1a-e08f-4b89-a2c1-1f939052b0c9 (dlang-summer-camp-2027)
--    website source: https://dlangbasketball.ch/product/summer-camps-2027/ and https://dlangbasketball.ch/camps/summer-camps/
-- ---------------------------------------------------------------------------
-- (a) PREVIEW: current values (read-only; safe to run on its own)
select slug, name, status, is_public, starts_on, ends_on, price_chf, location, schedule->>'summary' as hours, min_age, max_age,
       registration_closes_at,
       (select count(*) from public.registrations r where r.program_id = p.id) as registrations,
       (select count(*) from public.waitlist_entries w where w.program_id = p.id) as waitlist,
       (select count(*) from public.invoices i where i.program_id = p.id) as invoices
  from public.programs p where p.id = '13815c1a-e08f-4b89-a2c1-1f939052b0c9';
select e.name, e.starts_on, e.ends_on, coalesce(v.name, e.location_name) as venue, coalesce(v.address, e.address) as address, coalesce(e.city, v.city) as city,
       e.status, e.registration_closes_at, (select count(*) from public.registrations r where r.camp_edition_id = e.id) as registrations
  from public.camp_editions e left join public.venues v on v.id = e.venue_id
 where e.program_id = '13815c1a-e08f-4b89-a2c1-1f939052b0c9' order by e.starts_on;
select 'slot' as kind, label, starts_at::text as a, ends_at::text as b, null::boolean as active from public.camp_time_slots where program_id = '13815c1a-e08f-4b89-a2c1-1f939052b0c9'
union all select 'age', label, min_age::text, max_age::text, is_active from public.camp_age_groups where program_id = '13815c1a-e08f-4b89-a2c1-1f939052b0c9'
union all select 'price', label, days_count::text || ' d' || case when includes_lunch then ' +lunch' else '' end, price::text, is_active from public.camp_price_options where program_id = '13815c1a-e08f-4b89-a2c1-1f939052b0c9'
order by 1, 2;

begin;
set local timezone = 'UTC';
create or replace function pg_temp.cs_snap(p_programs uuid[], p_extra uuid[])
returns table (tbl text, id uuid, org_id uuid, row_data jsonb) language sql stable as $f$
  select 'programs', p.id, p.org_id, to_jsonb(p) - 'updated_at' from public.programs p where p.id = any(p_programs)
  union all select 'camp_editions', e.id, e.org_id, to_jsonb(e) - 'updated_at' from public.camp_editions e where e.program_id = any(p_programs)
  union all select 'camp_time_slots', s.id, s.org_id, to_jsonb(s) - 'updated_at' from public.camp_time_slots s where s.program_id = any(p_programs) or s.id = any(p_extra)
  union all select 'camp_age_groups', a.id, a.org_id, to_jsonb(a) - 'updated_at' from public.camp_age_groups a where a.program_id = any(p_programs)
  union all select 'camp_price_options', o.id, o.org_id, to_jsonb(o) - 'updated_at' from public.camp_price_options o where o.program_id = any(p_programs) or o.id = any(p_extra)
  union all select 'program_slug_redirects', r.id, r.org_id, to_jsonb(r) - 'updated_at' from public.program_slug_redirects r where r.program_id = any(p_programs) or r.id = any(p_extra)
$f$;
do $guard$
declare n_reg int; n_wl int; n_inv int;
begin
  select count(*) into n_reg from public.registrations r
   where r.program_id = '13815c1a-e08f-4b89-a2c1-1f939052b0c9' or r.camp_edition_id in (select id from public.camp_editions where program_id = '13815c1a-e08f-4b89-a2c1-1f939052b0c9');
  select count(*) into n_wl from public.waitlist_entries where program_id = '13815c1a-e08f-4b89-a2c1-1f939052b0c9';
  select count(*) into n_inv from public.invoices where program_id = '13815c1a-e08f-4b89-a2c1-1f939052b0c9';
  if n_reg + n_wl + n_inv > 0 then
    raise exception 'CAMP_HAS_BOOKINGS: dlang-summer-camp-2027 has % registrations, % waitlist, % invoices. STOP: flag to the founder; families who booked must be told about the change first.', n_reg, n_wl, n_inv;
  end if;
end $guard$;
do $stale$
begin
  if (select jsonb_build_object('name', name, 'description', description, 'price_chf', price_chf, 'starts_on', starts_on, 'location', location, 'schedule', schedule, 'min_age', min_age, 'max_age', max_age, 'approval_age_min', approval_age_min, 'approval_age_max', approval_age_max, 'registration_closes_at', registration_closes_at) from public.programs where id = '13815c1a-e08f-4b89-a2c1-1f939052b0c9') is distinct from '{"name": "Summer Camp 2027", "description": "Monday to Friday. Boys & girls. Choose 2 to 5 days, with or without lunch.", "price_chf": 550, "starts_on": "2027-07-12", "location": "Lausanne", "schedule": {"summary": "Mon–Fri · 09:00–12:00 / 13:30–16:00"}, "min_age": 8, "max_age": 18, "approval_age_min": 6, "approval_age_max": 7, "registration_closes_at": "2027-07-16T20:43:00+00:00"}'::jsonb then
    raise exception 'STALE_ROW: public.programs 13815c1a-e08f-4b89-a2c1-1f939052b0c9 no longer has the values observed on 2026-12-20; re-run the preview and regenerate this block';
  end if;
  if (select jsonb_build_object('name', name, 'starts_on', starts_on, 'ends_on', ends_on, 'venue_id', venue_id, 'location_name', location_name, 'address', address, 'city', city, 'registration_closes_at', registration_closes_at) from public.camp_editions where id = '7e66bd0d-4cdd-47e2-a9df-45f8c4918fbf') is distinct from '{"name": "Summer All Star Camp Lausanne 2027 · 1", "starts_on": "2027-07-12", "ends_on": "2027-07-16", "venue_id": "2bd7ae59-1abb-4dc7-a680-2a9782531166", "location_name": null, "address": null, "city": "Lausanne", "registration_closes_at": "2027-07-12T21:59:00+00:00"}'::jsonb then
    raise exception 'STALE_ROW: public.camp_editions 7e66bd0d-4cdd-47e2-a9df-45f8c4918fbf no longer has the values observed on 2026-12-20; re-run the preview and regenerate this block';
  end if;
  if (select jsonb_build_object('name', name, 'starts_on', starts_on, 'ends_on', ends_on, 'venue_id', venue_id, 'location_name', location_name, 'address', address, 'city', city, 'registration_closes_at', registration_closes_at) from public.camp_editions where id = '54a968d0-3b9d-4c43-85ca-c3e2ec383efc') is distinct from '{"name": "Summer All Star Camp Zurich 2027 · 2", "starts_on": "2027-07-19", "ends_on": "2027-07-23", "venue_id": "633bd520-1dfd-4bc4-985b-7e1fbab08f23", "location_name": null, "address": null, "city": "Zürich", "registration_closes_at": "2027-07-19T21:59:00+00:00"}'::jsonb then
    raise exception 'STALE_ROW: public.camp_editions 54a968d0-3b9d-4c43-85ca-c3e2ec383efc no longer has the values observed on 2026-12-20; re-run the preview and regenerate this block';
  end if;
  if (select jsonb_build_object('name', name, 'venue_id', venue_id, 'location_name', location_name, 'address', address, 'city', city) from public.camp_editions where id = '5bb69abf-1bb6-4fe7-abd2-e9b1272cb167') is distinct from '{"name": "Summer All Star Camp Zurich 2027 · 3", "venue_id": "633bd520-1dfd-4bc4-985b-7e1fbab08f23", "location_name": null, "address": null, "city": "Zürich"}'::jsonb then
    raise exception 'STALE_ROW: public.camp_editions 5bb69abf-1bb6-4fe7-abd2-e9b1272cb167 no longer has the values observed on 2026-12-20; re-run the preview and regenerate this block';
  end if;
  if (select jsonb_build_object('label', label, 'min_age', min_age, 'max_age', max_age) from public.camp_age_groups where id = '458a7cb1-022e-4226-ba46-617ac7f0d1f6') is distinct from '{"label": "8–12", "min_age": 8, "max_age": 12}'::jsonb then
    raise exception 'STALE_ROW: public.camp_age_groups 458a7cb1-022e-4226-ba46-617ac7f0d1f6 no longer has the values observed on 2026-12-20; re-run the preview and regenerate this block';
  end if;
  if (select jsonb_build_object('is_active', is_active, 'time_slot_id', time_slot_id) from public.camp_age_groups where id = '22fac99d-4031-42dc-8347-e10d2fcb816f') is distinct from '{"is_active": true, "time_slot_id": "bec76a8d-abc1-4858-b51d-789b9b6795f4"}'::jsonb then
    raise exception 'STALE_ROW: public.camp_age_groups 22fac99d-4031-42dc-8347-e10d2fcb816f no longer has the values observed on 2026-12-20; re-run the preview and regenerate this block';
  end if;
  if (select jsonb_build_object('label', label, 'starts_at', starts_at, 'ends_at', ends_at) from public.camp_time_slots where id = 'ff866e49-3c2b-4689-9a66-ed161d4b267b') is distinct from '{"label": "Morning", "starts_at": "09:00:00", "ends_at": "12:00:00"}'::jsonb then
    raise exception 'STALE_ROW: public.camp_time_slots ff866e49-3c2b-4689-9a66-ed161d4b267b no longer has the values observed on 2026-12-20; re-run the preview and regenerate this block';
  end if;
  if (select jsonb_build_object('program_id', program_id) from public.camp_time_slots where id = 'bec76a8d-abc1-4858-b51d-789b9b6795f4') is distinct from '{"program_id": "13815c1a-e08f-4b89-a2c1-1f939052b0c9"}'::jsonb then
    raise exception 'STALE_ROW: public.camp_time_slots bec76a8d-abc1-4858-b51d-789b9b6795f4 no longer has the values observed on 2026-12-20; re-run the preview and regenerate this block';
  end if;
  if (select jsonb_build_object('label', label, 'price', price, 'includes_lunch', includes_lunch, 'sort', sort) from public.camp_price_options where id = 'bddf305d-dfbb-44a6-a13a-00e22a4e6a4b') is distinct from '{"label": "2 days – with lunch", "price": 250, "includes_lunch": true, "sort": 1}'::jsonb then
    raise exception 'STALE_ROW: public.camp_price_options bddf305d-dfbb-44a6-a13a-00e22a4e6a4b no longer has the values observed on 2026-12-20; re-run the preview and regenerate this block';
  end if;
  if (select jsonb_build_object('label', label, 'price', price, 'includes_lunch', includes_lunch, 'sort', sort) from public.camp_price_options where id = '0595f426-84be-438b-8cd3-453e493d421f') is distinct from '{"label": "3 days – with lunch", "price": 350, "includes_lunch": true, "sort": 3}'::jsonb then
    raise exception 'STALE_ROW: public.camp_price_options 0595f426-84be-438b-8cd3-453e493d421f no longer has the values observed on 2026-12-20; re-run the preview and regenerate this block';
  end if;
  if (select jsonb_build_object('label', label, 'price', price, 'includes_lunch', includes_lunch, 'sort', sort) from public.camp_price_options where id = '0ebbb029-d412-4dcb-8a4d-37a665b5c989') is distinct from '{"label": "4 days – with lunch", "price": 450, "includes_lunch": true, "sort": 5}'::jsonb then
    raise exception 'STALE_ROW: public.camp_price_options 0ebbb029-d412-4dcb-8a4d-37a665b5c989 no longer has the values observed on 2026-12-20; re-run the preview and regenerate this block';
  end if;
  if (select jsonb_build_object('label', label, 'price', price, 'includes_lunch', includes_lunch, 'sort', sort) from public.camp_price_options where id = '4a10525c-7317-4bbe-8ea2-f1c8ac3f0086') is distinct from '{"label": "5 days – with lunch", "price": 550, "includes_lunch": true, "sort": 7}'::jsonb then
    raise exception 'STALE_ROW: public.camp_price_options 4a10525c-7317-4bbe-8ea2-f1c8ac3f0086 no longer has the values observed on 2026-12-20; re-run the preview and regenerate this block';
  end if;
  if (select jsonb_build_object('is_active', is_active) from public.camp_price_options where id = '845dc333-8a0a-42fa-bf86-1135326e583c') is distinct from '{"is_active": true}'::jsonb then
    raise exception 'STALE_ROW: public.camp_price_options 845dc333-8a0a-42fa-bf86-1135326e583c no longer has the values observed on 2026-12-20; re-run the preview and regenerate this block';
  end if;
  if (select jsonb_build_object('is_active', is_active) from public.camp_price_options where id = '231fa34e-768c-465f-8fb6-46b9babddcaf') is distinct from '{"is_active": true}'::jsonb then
    raise exception 'STALE_ROW: public.camp_price_options 231fa34e-768c-465f-8fb6-46b9babddcaf no longer has the values observed on 2026-12-20; re-run the preview and regenerate this block';
  end if;
  if (select jsonb_build_object('is_active', is_active) from public.camp_price_options where id = '9fcc08a8-e3ba-45eb-9f00-827a78562d35') is distinct from '{"is_active": true}'::jsonb then
    raise exception 'STALE_ROW: public.camp_price_options 9fcc08a8-e3ba-45eb-9f00-827a78562d35 no longer has the values observed on 2026-12-20; re-run the preview and regenerate this block';
  end if;
  if (select jsonb_build_object('is_active', is_active) from public.camp_price_options where id = 'e62ec857-954d-456d-8f33-81d2b7941497') is distinct from '{"is_active": true}'::jsonb then
    raise exception 'STALE_ROW: public.camp_price_options e62ec857-954d-456d-8f33-81d2b7941497 no longer has the values observed on 2026-12-20; re-run the preview and regenerate this block';
  end if;
end $stale$;
drop table if exists pg_temp._cs_before;
create temp table _cs_before on commit drop as select * from pg_temp.cs_snap(array['13815c1a-e08f-4b89-a2c1-1f939052b0c9']::uuid[], array['ff866e49-3c2b-4689-9a66-ed161d4b267b', 'bec76a8d-abc1-4858-b51d-789b9b6795f4']::uuid[]);

-- (b) changes to the website values
update public.programs
   set name = 'Summer Camps 2027',
       description = 'Three weeks of basketball this summer for boys and girls U8–U19: Lausanne 5–9 July, Zurich 12–16 July and Zurich 2–6 August 2027. 09:30–16:00, lunch included. Two training sessions a day, games and competitions, led by SPSA-approved coaches.',
       price_chf = 250,
       starts_on = '2027-07-05',
       location = 'Lausanne · Zurich',
       schedule = '{"summary": "Mon–Fri · 09:30–16:00"}'::jsonb,
       min_age = 6,
       max_age = 18,
       approval_age_min = null,
       approval_age_max = null,
       registration_closes_at = '2027-08-02T21:59:00+00:00'
 where id = '13815c1a-e08f-4b89-a2c1-1f939052b0c9' and org_id = '00000000-0000-0000-0000-000000000001';
update public.camp_editions
   set name = 'Lausanne · 5–9 July',
       starts_on = '2027-07-05',
       ends_on = '2027-07-09',
       venue_id = null,
       location_name = 'UNIL/EPFL Centre Sportif, SOS1 & SOS2',
       address = '1015 Lausanne',
       city = 'Lausanne',
       registration_closes_at = '2027-07-05T21:59:00+00:00'
 where id = '7e66bd0d-4cdd-47e2-a9df-45f8c4918fbf' and org_id = '00000000-0000-0000-0000-000000000001';
update public.camp_editions
   set name = 'Zurich · 12–16 July',
       starts_on = '2027-07-12',
       ends_on = '2027-07-16',
       venue_id = null,
       location_name = 'Zurich International School',
       address = 'Moosstrasse 15, 8134 Zurich',
       city = 'Zurich',
       registration_closes_at = '2027-07-12T21:59:00+00:00'
 where id = '54a968d0-3b9d-4c43-85ca-c3e2ec383efc' and org_id = '00000000-0000-0000-0000-000000000001';
update public.camp_editions
   set name = 'Zurich · 2–6 August',
       venue_id = null,
       location_name = 'Zurich International School',
       address = 'Moosstrasse 15, 8134 Zurich',
       city = 'Zurich'
 where id = '5bb69abf-1bb6-4fe7-abd2-e9b1272cb167' and org_id = '00000000-0000-0000-0000-000000000001';
update public.camp_age_groups
   set label = 'U8–U19',
       min_age = 6,
       max_age = 18
 where id = '458a7cb1-022e-4226-ba46-617ac7f0d1f6' and org_id = '00000000-0000-0000-0000-000000000001';
update public.camp_age_groups
   set is_active = false,
       time_slot_id = null
 where id = '22fac99d-4031-42dc-8347-e10d2fcb816f' and org_id = '00000000-0000-0000-0000-000000000001';
update public.camp_time_slots
   set label = 'Day',
       starts_at = '09:30:00',
       ends_at = '16:00:00'
 where id = 'ff866e49-3c2b-4689-9a66-ed161d4b267b' and org_id = '00000000-0000-0000-0000-000000000001';
update public.camp_time_slots
   set program_id = 'dd010006-0000-4000-8000-000000000005'
 where id = 'bec76a8d-abc1-4858-b51d-789b9b6795f4' and org_id = '00000000-0000-0000-0000-000000000001';
update public.camp_price_options
   set label = '2 days – lunch included',
       price = 250,
       includes_lunch = true,
       sort = 1
 where id = 'bddf305d-dfbb-44a6-a13a-00e22a4e6a4b' and org_id = '00000000-0000-0000-0000-000000000001';
update public.camp_price_options
   set label = '3 days – lunch included',
       price = 350,
       includes_lunch = true,
       sort = 2
 where id = '0595f426-84be-438b-8cd3-453e493d421f' and org_id = '00000000-0000-0000-0000-000000000001';
update public.camp_price_options
   set label = '4 days – lunch included',
       price = 450,
       includes_lunch = true,
       sort = 3
 where id = '0ebbb029-d412-4dcb-8a4d-37a665b5c989' and org_id = '00000000-0000-0000-0000-000000000001';
update public.camp_price_options
   set label = '5 days (full week) – lunch included',
       price = 550,
       includes_lunch = true,
       sort = 4
 where id = '4a10525c-7317-4bbe-8ea2-f1c8ac3f0086' and org_id = '00000000-0000-0000-0000-000000000001';
update public.camp_price_options
   set is_active = false
 where id = '845dc333-8a0a-42fa-bf86-1135326e583c' and org_id = '00000000-0000-0000-0000-000000000001';
update public.camp_price_options
   set is_active = false
 where id = '231fa34e-768c-465f-8fb6-46b9babddcaf' and org_id = '00000000-0000-0000-0000-000000000001';
update public.camp_price_options
   set is_active = false
 where id = '9fcc08a8-e3ba-45eb-9f00-827a78562d35' and org_id = '00000000-0000-0000-0000-000000000001';
update public.camp_price_options
   set is_active = false
 where id = 'e62ec857-954d-456d-8f33-81d2b7941497' and org_id = '00000000-0000-0000-0000-000000000001';

-- (b2) SIBLING DISCOUNT (founder 2026-12-20): Summer Camps 2027 = exactly 10 % off for the
--      2nd and every further child of the same family, applied automatically by the
--      camp basket (src/lib/pricing/discounts.ts rule 'sibling'; checked again by
--      public.register_camp_basket, which accepts rule 'sibling' with scope all | camps |
--      program = this camp). public.discount_evaluate and settings.sibling_discount_pct
--      are NOT used by camps (the latter only by the non-camp register_public flow).
--      Observed read-only on prod 2026-12-20: one active rule already covers this camp,
--      e0e87727-0596-4b40-821d-5b7f721c5215 'Sibling discount', percent 10, scope camps
--      (= every camp of the club), from the 2nd child, stackable. Adding a second rule
--      would give 20 %, so nothing is inserted while a sibling rule covers this camp.
--      Only if none is active at run time, a summer-only rule (scope program) is inserted.
with ins as (
  insert into public.discounts (id, org_id, name, description, kind, value, currency, scope, scope_program_id, rule,
                                sibling_min_position, stackable, is_active)
  select 'c5a70000-2027-4a11-8000-000000000010', '00000000-0000-0000-0000-000000000001', 'Sibling discount – Summer Camps 2027',
         '10% for the second and every further child of the same family.', 'percent', 10, null, 'program', '13815c1a-e08f-4b89-a2c1-1f939052b0c9', 'sibling',
         2, true, true
   where not exists (select 1 from public.discounts
                      where org_id = '00000000-0000-0000-0000-000000000001' and is_active and rule = 'sibling'
         and (valid_from is null or valid_from <= now()) and (valid_until is null or valid_until >= now())
         and (scope in ('all', 'camps') or (scope = 'program' and scope_program_id = '13815c1a-e08f-4b89-a2c1-1f939052b0c9')))
  on conflict (id) do update set kind = 'percent', value = 10, currency = null, scope = 'program', scope_program_id = excluded.scope_program_id,
                                 rule = 'sibling', sibling_min_position = 2, stackable = true, is_active = true, valid_from = null, valid_until = null
   where public.discounts.org_id = excluded.org_id
  returning *
)
insert into public.audit_logs (org_id, actor_id, action, target_table, target_id, old_data, new_data)
select ins.org_id, null, 'catalogue.sync', 'discounts', ins.id, null,
       to_jsonb(ins) - 'created_at' - 'updated_at' - 'created_by' || jsonb_build_object('_source', 'founder 2026-12-20', '_ref', 'summer sibling 10%')
  from ins;

-- (c) audit: one row per changed row
insert into public.audit_logs (org_id, actor_id, action, target_table, target_id, old_data, new_data)
select coalesce(a.org_id, b.org_id), null, 'catalogue.sync', coalesce(a.tbl, b.tbl), coalesce(a.id, b.id),
       case when b.row_data is null then null else
         (select jsonb_object_agg(k, b.row_data -> k) from jsonb_object_keys(coalesce(b.row_data, '{}') || coalesce(a.row_data, '{}')) k
           where (a.row_data -> k) is distinct from (b.row_data -> k)) end,
       (select coalesce(jsonb_object_agg(k, a.row_data -> k), '{}'::jsonb) from jsonb_object_keys(coalesce(b.row_data, '{}') || coalesce(a.row_data, '{}')) k
         where (a.row_data -> k) is distinct from (b.row_data -> k))
       || jsonb_build_object('_source', 'website master, audit 2026-12-20', '_ref', 'WEB-02, WEB-03, WEB-09')
  from pg_temp.cs_snap(array['13815c1a-e08f-4b89-a2c1-1f939052b0c9']::uuid[], array['ff866e49-3c2b-4689-9a66-ed161d4b267b', 'bec76a8d-abc1-4858-b51d-789b9b6795f4']::uuid[]) a
  full join _cs_before b on b.tbl = a.tbl and b.id = a.id
 where a.row_data is distinct from b.row_data;

-- post-check: equals the website values, else everything above is rolled back
do $chk$
declare v jsonb;
begin
  select coalesce(jsonb_agg(jsonb_build_array(label, starts_at::text, ends_at::text) order by sort, starts_at), '[]') into v
    from public.camp_time_slots where program_id = '13815c1a-e08f-4b89-a2c1-1f939052b0c9';
  if v <> '[["Day", "09:30:00", "16:00:00"]]'::jsonb then raise exception 'dlang-summer-camp-2027: time slots %', v; end if;
  select coalesce(jsonb_agg(jsonb_build_array(label, min_age, max_age) order by sort), '[]') into v
    from public.camp_age_groups where program_id = '13815c1a-e08f-4b89-a2c1-1f939052b0c9' and is_active;
  if v <> '[["U8–U19", 6, 18]]'::jsonb then raise exception 'dlang-summer-camp-2027: active age groups %', v; end if;
  select coalesce(jsonb_agg(jsonb_build_array(days_count, includes_lunch, price) order by days_count, includes_lunch, price), '[]') into v
    from public.camp_price_options where program_id = '13815c1a-e08f-4b89-a2c1-1f939052b0c9' and is_active;
  if v <> '[[2, true, 250], [3, true, 350], [4, true, 450], [5, true, 550]]'::jsonb then raise exception 'dlang-summer-camp-2027: active price options %', v; end if;
  select coalesce(jsonb_agg(jsonb_build_array(starts_on::text, ends_on::text) order by starts_on), '[]') into v
    from public.camp_editions where program_id = '13815c1a-e08f-4b89-a2c1-1f939052b0c9' and status = 'published';
  if v <> '[["2027-07-05", "2027-07-09"], ["2027-07-12", "2027-07-16"], ["2027-08-02", "2027-08-06"]]'::jsonb then raise exception 'dlang-summer-camp-2027: published weeks %', v; end if;
  -- U8 minimum age 6 (founder 2026-12-20); 6-7 year olds are regular U8 campers, so the
  -- admin-approval age band (was 6-7, only allowed below the minimum age) is off
  select jsonb_build_array(min_age, max_age, approval_age_min, approval_age_max) into v from public.programs where id = '13815c1a-e08f-4b89-a2c1-1f939052b0c9';
  if v <> '[6, 18, null, null]'::jsonb then raise exception 'dlang-summer-camp-2027: programme ages (min, max, approval band) %', v; end if;
  raise notice 'dlang-summer-camp-2027: OK, matches the website values';
end $chk$;
do $sib$
declare n int; v_ok int; r record;
begin
  -- exactly one active sibling rule covers this camp: percent 10, from the 2nd child
  select count(*), count(*) filter (where kind = 'percent' and value = 10 and coalesce(sibling_min_position, 2) = 2)
    into n, v_ok
    from public.discounts
   where org_id = '00000000-0000-0000-0000-000000000001' and is_active and rule = 'sibling'
         and (valid_from is null or valid_from <= now()) and (valid_until is null or valid_until >= now())
         and (scope in ('all', 'camps') or (scope = 'program' and scope_program_id = '13815c1a-e08f-4b89-a2c1-1f939052b0c9'));
  if n <> 1 or v_ok <> 1 then
    raise exception 'dlang-summer-camp-2027: sibling discount is not exactly 10%% from the 2nd child (% active sibling rules in scope, % matching)', n, v_ok;
  end if;
  for r in select name, rule, kind, value from public.discounts
            where org_id = '00000000-0000-0000-0000-000000000001' and is_active and rule in ('early_bird', 'multi_week')
              and (valid_until is null or valid_until >= now())
              and (scope in ('all', 'camps') or (scope = 'program' and scope_program_id = '13815c1a-e08f-4b89-a2c1-1f939052b0c9')) loop
    raise notice 'dlang-summer-camp-2027: also active, stacks with the sibling rule: % (rule %, % %)', r.name, r.rule, r.kind, r.value;
  end loop;
  raise notice 'dlang-summer-camp-2027: OK, sibling discount 10%% from the 2nd child';
end $sib$;
commit;

-- (d) ROLLBACK-BEGIN summer (restores every value observed on 2026-12-20)
-- begin;
-- set local timezone = 'UTC';
-- create or replace function pg_temp.cs_snap(p_programs uuid[], p_extra uuid[])
-- returns table (tbl text, id uuid, org_id uuid, row_data jsonb) language sql stable as $f$
--   select 'programs', p.id, p.org_id, to_jsonb(p) - 'updated_at' from public.programs p where p.id = any(p_programs)
--   union all select 'camp_editions', e.id, e.org_id, to_jsonb(e) - 'updated_at' from public.camp_editions e where e.program_id = any(p_programs)
--   union all select 'camp_time_slots', s.id, s.org_id, to_jsonb(s) - 'updated_at' from public.camp_time_slots s where s.program_id = any(p_programs) or s.id = any(p_extra)
--   union all select 'camp_age_groups', a.id, a.org_id, to_jsonb(a) - 'updated_at' from public.camp_age_groups a where a.program_id = any(p_programs)
--   union all select 'camp_price_options', o.id, o.org_id, to_jsonb(o) - 'updated_at' from public.camp_price_options o where o.program_id = any(p_programs) or o.id = any(p_extra)
--   union all select 'program_slug_redirects', r.id, r.org_id, to_jsonb(r) - 'updated_at' from public.program_slug_redirects r where r.program_id = any(p_programs) or r.id = any(p_extra)
-- $f$;
-- drop table if exists pg_temp._cs_before;
-- create temp table _cs_before on commit drop as select * from pg_temp.cs_snap(array['13815c1a-e08f-4b89-a2c1-1f939052b0c9']::uuid[], array['ff866e49-3c2b-4689-9a66-ed161d4b267b', 'bec76a8d-abc1-4858-b51d-789b9b6795f4']::uuid[]);
-- update public.camp_time_slots
--    set label = 'Morning',
--        starts_at = '09:00:00',
--        ends_at = '12:00:00'
--  where id = 'ff866e49-3c2b-4689-9a66-ed161d4b267b' and org_id = '00000000-0000-0000-0000-000000000001';
-- update public.camp_time_slots
--    set program_id = '13815c1a-e08f-4b89-a2c1-1f939052b0c9'
--  where id = 'bec76a8d-abc1-4858-b51d-789b9b6795f4' and org_id = '00000000-0000-0000-0000-000000000001';
-- update public.programs
--    set name = 'Summer Camp 2027',
--        description = 'Monday to Friday. Boys & girls. Choose 2 to 5 days, with or without lunch.',
--        price_chf = 550,
--        starts_on = '2027-07-12',
--        location = 'Lausanne',
--        schedule = '{"summary": "Mon–Fri · 09:00–12:00 / 13:30–16:00"}'::jsonb,
--        min_age = 8,
--        max_age = 18,
--        approval_age_min = 6,
--        approval_age_max = 7,
--        registration_closes_at = '2027-07-16T20:43:00+00:00'
--  where id = '13815c1a-e08f-4b89-a2c1-1f939052b0c9' and org_id = '00000000-0000-0000-0000-000000000001';
-- update public.camp_editions
--    set name = 'Summer All Star Camp Lausanne 2027 · 1',
--        starts_on = '2027-07-12',
--        ends_on = '2027-07-16',
--        venue_id = '2bd7ae59-1abb-4dc7-a680-2a9782531166',
--        location_name = null,
--        address = null,
--        city = 'Lausanne',
--        registration_closes_at = '2027-07-12T21:59:00+00:00'
--  where id = '7e66bd0d-4cdd-47e2-a9df-45f8c4918fbf' and org_id = '00000000-0000-0000-0000-000000000001';
-- update public.camp_editions
--    set name = 'Summer All Star Camp Zurich 2027 · 2',
--        starts_on = '2027-07-19',
--        ends_on = '2027-07-23',
--        venue_id = '633bd520-1dfd-4bc4-985b-7e1fbab08f23',
--        location_name = null,
--        address = null,
--        city = 'Zürich',
--        registration_closes_at = '2027-07-19T21:59:00+00:00'
--  where id = '54a968d0-3b9d-4c43-85ca-c3e2ec383efc' and org_id = '00000000-0000-0000-0000-000000000001';
-- update public.camp_editions
--    set name = 'Summer All Star Camp Zurich 2027 · 3',
--        venue_id = '633bd520-1dfd-4bc4-985b-7e1fbab08f23',
--        location_name = null,
--        address = null,
--        city = 'Zürich'
--  where id = '5bb69abf-1bb6-4fe7-abd2-e9b1272cb167' and org_id = '00000000-0000-0000-0000-000000000001';
-- update public.camp_age_groups
--    set label = '8–12',
--        min_age = 8,
--        max_age = 12
--  where id = '458a7cb1-022e-4226-ba46-617ac7f0d1f6' and org_id = '00000000-0000-0000-0000-000000000001';
-- update public.camp_age_groups
--    set is_active = true,
--        time_slot_id = 'bec76a8d-abc1-4858-b51d-789b9b6795f4'
--  where id = '22fac99d-4031-42dc-8347-e10d2fcb816f' and org_id = '00000000-0000-0000-0000-000000000001';
-- update public.camp_price_options
--    set label = '2 days – with lunch',
--        price = 250,
--        includes_lunch = true,
--        sort = 1
--  where id = 'bddf305d-dfbb-44a6-a13a-00e22a4e6a4b' and org_id = '00000000-0000-0000-0000-000000000001';
-- update public.camp_price_options
--    set label = '3 days – with lunch',
--        price = 350,
--        includes_lunch = true,
--        sort = 3
--  where id = '0595f426-84be-438b-8cd3-453e493d421f' and org_id = '00000000-0000-0000-0000-000000000001';
-- update public.camp_price_options
--    set label = '4 days – with lunch',
--        price = 450,
--        includes_lunch = true,
--        sort = 5
--  where id = '0ebbb029-d412-4dcb-8a4d-37a665b5c989' and org_id = '00000000-0000-0000-0000-000000000001';
-- update public.camp_price_options
--    set label = '5 days – with lunch',
--        price = 550,
--        includes_lunch = true,
--        sort = 7
--  where id = '4a10525c-7317-4bbe-8ea2-f1c8ac3f0086' and org_id = '00000000-0000-0000-0000-000000000001';
-- update public.camp_price_options
--    set is_active = true
--  where id = '845dc333-8a0a-42fa-bf86-1135326e583c' and org_id = '00000000-0000-0000-0000-000000000001';
-- update public.camp_price_options
--    set is_active = true
--  where id = '231fa34e-768c-465f-8fb6-46b9babddcaf' and org_id = '00000000-0000-0000-0000-000000000001';
-- update public.camp_price_options
--    set is_active = true
--  where id = '9fcc08a8-e3ba-45eb-9f00-827a78562d35' and org_id = '00000000-0000-0000-0000-000000000001';
-- update public.camp_price_options
--    set is_active = true
--  where id = 'e62ec857-954d-456d-8f33-81d2b7941497' and org_id = '00000000-0000-0000-0000-000000000001';
-- insert into public.audit_logs (org_id, actor_id, action, target_table, target_id, old_data, new_data)
-- select coalesce(a.org_id, b.org_id), null, 'catalogue.sync.rollback', coalesce(a.tbl, b.tbl), coalesce(a.id, b.id),
--        case when b.row_data is null then null else
--          (select jsonb_object_agg(k, b.row_data -> k) from jsonb_object_keys(coalesce(b.row_data, '{}') || coalesce(a.row_data, '{}')) k
--            where (a.row_data -> k) is distinct from (b.row_data -> k)) end,
--        (select coalesce(jsonb_object_agg(k, a.row_data -> k), '{}'::jsonb) from jsonb_object_keys(coalesce(b.row_data, '{}') || coalesce(a.row_data, '{}')) k
--          where (a.row_data -> k) is distinct from (b.row_data -> k))
--        || jsonb_build_object('_source', 'website master, audit 2026-12-20', '_ref', 'WEB-02, WEB-03, WEB-09')
--   from pg_temp.cs_snap(array['13815c1a-e08f-4b89-a2c1-1f939052b0c9']::uuid[], array['ff866e49-3c2b-4689-9a66-ed161d4b267b', 'bec76a8d-abc1-4858-b51d-789b9b6795f4']::uuid[]) a
--   full join _cs_before b on b.tbl = a.tbl and b.id = a.id
--  where a.row_data is distinct from b.row_data;
-- -- the summer-only fallback sibling rule exists only if the sync had to insert it; switched off, not deleted
-- with upd as (
--   update public.discounts set is_active = false
--    where id = 'c5a70000-2027-4a11-8000-000000000010' and org_id = '00000000-0000-0000-0000-000000000001' and is_active
--   returning id, org_id
-- )
-- insert into public.audit_logs (org_id, actor_id, action, target_table, target_id, old_data, new_data)
-- select org_id, null, 'catalogue.sync.rollback', 'discounts', id, '{"is_active": true}', '{"is_active": false, "_ref": "summer sibling 10%"}' from upd;
-- commit;
-- ROLLBACK-END

-- ---------------------------------------------------------------------------
-- 6) Back to School Camp 2027 (matches the websites; only the U8 minimum age 6 is added)   [U8 minimum age 6 (founder 2026-12-20)]
--    programme bda5f06d-0f8c-4536-a739-cccf8acb642e (dlang-back-to-school-camp-2027)
--    website source: https://dlangbasketball.ch/product/back-to-school-camp-2027-lausanne-16-20-august/
--    Only change: minimum age 6 for the youngest (U8) group, confirmed by the founder on 2026-12-20; the admin-approval age band 6-7 is switched off (6-7 year olds book directly). The French website page still shows the October text (WEB-18, website-side fix).
-- ---------------------------------------------------------------------------
-- (a) PREVIEW: current values (read-only; safe to run on its own)
select slug, name, status, is_public, starts_on, ends_on, price_chf, location, schedule->>'summary' as hours, min_age, max_age,
       registration_closes_at,
       (select count(*) from public.registrations r where r.program_id = p.id) as registrations,
       (select count(*) from public.waitlist_entries w where w.program_id = p.id) as waitlist,
       (select count(*) from public.invoices i where i.program_id = p.id) as invoices
  from public.programs p where p.id = 'bda5f06d-0f8c-4536-a739-cccf8acb642e';
select e.name, e.starts_on, e.ends_on, coalesce(v.name, e.location_name) as venue, coalesce(v.address, e.address) as address, coalesce(e.city, v.city) as city,
       e.status, e.registration_closes_at, (select count(*) from public.registrations r where r.camp_edition_id = e.id) as registrations
  from public.camp_editions e left join public.venues v on v.id = e.venue_id
 where e.program_id = 'bda5f06d-0f8c-4536-a739-cccf8acb642e' order by e.starts_on;
select 'slot' as kind, label, starts_at::text as a, ends_at::text as b, null::boolean as active from public.camp_time_slots where program_id = 'bda5f06d-0f8c-4536-a739-cccf8acb642e'
union all select 'age', label, min_age::text, max_age::text, is_active from public.camp_age_groups where program_id = 'bda5f06d-0f8c-4536-a739-cccf8acb642e'
union all select 'price', label, days_count::text || ' d' || case when includes_lunch then ' +lunch' else '' end, price::text, is_active from public.camp_price_options where program_id = 'bda5f06d-0f8c-4536-a739-cccf8acb642e'
order by 1, 2;

begin;
set local timezone = 'UTC';
create or replace function pg_temp.cs_snap(p_programs uuid[], p_extra uuid[])
returns table (tbl text, id uuid, org_id uuid, row_data jsonb) language sql stable as $f$
  select 'programs', p.id, p.org_id, to_jsonb(p) - 'updated_at' from public.programs p where p.id = any(p_programs)
  union all select 'camp_editions', e.id, e.org_id, to_jsonb(e) - 'updated_at' from public.camp_editions e where e.program_id = any(p_programs)
  union all select 'camp_time_slots', s.id, s.org_id, to_jsonb(s) - 'updated_at' from public.camp_time_slots s where s.program_id = any(p_programs) or s.id = any(p_extra)
  union all select 'camp_age_groups', a.id, a.org_id, to_jsonb(a) - 'updated_at' from public.camp_age_groups a where a.program_id = any(p_programs)
  union all select 'camp_price_options', o.id, o.org_id, to_jsonb(o) - 'updated_at' from public.camp_price_options o where o.program_id = any(p_programs) or o.id = any(p_extra)
  union all select 'program_slug_redirects', r.id, r.org_id, to_jsonb(r) - 'updated_at' from public.program_slug_redirects r where r.program_id = any(p_programs) or r.id = any(p_extra)
$f$;
do $guard$
declare n_reg int; n_wl int; n_inv int;
begin
  select count(*) into n_reg from public.registrations r
   where r.program_id = 'bda5f06d-0f8c-4536-a739-cccf8acb642e' or r.camp_edition_id in (select id from public.camp_editions where program_id = 'bda5f06d-0f8c-4536-a739-cccf8acb642e');
  select count(*) into n_wl from public.waitlist_entries where program_id = 'bda5f06d-0f8c-4536-a739-cccf8acb642e';
  select count(*) into n_inv from public.invoices where program_id = 'bda5f06d-0f8c-4536-a739-cccf8acb642e';
  if n_reg + n_wl + n_inv > 0 then
    raise exception 'CAMP_HAS_BOOKINGS: dlang-back-to-school-camp-2027 has % registrations, % waitlist, % invoices. STOP: flag to the founder; families who booked must be told about the change first.', n_reg, n_wl, n_inv;
  end if;
end $guard$;
do $stale$
begin
  if (select jsonb_build_object('min_age', min_age, 'approval_age_min', approval_age_min, 'approval_age_max', approval_age_max) from public.programs where id = 'bda5f06d-0f8c-4536-a739-cccf8acb642e') is distinct from '{"min_age": null, "approval_age_min": 6, "approval_age_max": 7}'::jsonb then
    raise exception 'STALE_ROW: public.programs bda5f06d-0f8c-4536-a739-cccf8acb642e no longer has the values observed on 2026-12-20; re-run the preview and regenerate this block';
  end if;
  if (select jsonb_build_object('min_age', min_age) from public.camp_age_groups where id = '8449b31d-72ac-4f58-8414-5cb14a304631') is distinct from '{"min_age": null}'::jsonb then
    raise exception 'STALE_ROW: public.camp_age_groups 8449b31d-72ac-4f58-8414-5cb14a304631 no longer has the values observed on 2026-12-20; re-run the preview and regenerate this block';
  end if;
end $stale$;
drop table if exists pg_temp._cs_before;
create temp table _cs_before on commit drop as select * from pg_temp.cs_snap(array['bda5f06d-0f8c-4536-a739-cccf8acb642e']::uuid[], array[]::uuid[]);

-- (b) changes to the website values
update public.programs
   set min_age = 6,
       approval_age_min = null,
       approval_age_max = null
 where id = 'bda5f06d-0f8c-4536-a739-cccf8acb642e' and org_id = '00000000-0000-0000-0000-000000000001';
update public.camp_age_groups
   set min_age = 6
 where id = '8449b31d-72ac-4f58-8414-5cb14a304631' and org_id = '00000000-0000-0000-0000-000000000001';

-- (c) audit: one row per changed row
insert into public.audit_logs (org_id, actor_id, action, target_table, target_id, old_data, new_data)
select coalesce(a.org_id, b.org_id), null, 'catalogue.sync', coalesce(a.tbl, b.tbl), coalesce(a.id, b.id),
       case when b.row_data is null then null else
         (select jsonb_object_agg(k, b.row_data -> k) from jsonb_object_keys(coalesce(b.row_data, '{}') || coalesce(a.row_data, '{}')) k
           where (a.row_data -> k) is distinct from (b.row_data -> k)) end,
       (select coalesce(jsonb_object_agg(k, a.row_data -> k), '{}'::jsonb) from jsonb_object_keys(coalesce(b.row_data, '{}') || coalesce(a.row_data, '{}')) k
         where (a.row_data -> k) is distinct from (b.row_data -> k))
       || jsonb_build_object('_source', 'website master, audit 2026-12-20', '_ref', 'U8 minimum age 6 (founder 2026-12-20)')
  from pg_temp.cs_snap(array['bda5f06d-0f8c-4536-a739-cccf8acb642e']::uuid[], array[]::uuid[]) a
  full join _cs_before b on b.tbl = a.tbl and b.id = a.id
 where a.row_data is distinct from b.row_data;

-- post-check: equals the website values, else everything above is rolled back
do $chk$
declare v jsonb;
begin
  select coalesce(jsonb_agg(jsonb_build_array(label, starts_at::text, ends_at::text) order by sort, starts_at), '[]') into v
    from public.camp_time_slots where program_id = 'bda5f06d-0f8c-4536-a739-cccf8acb642e';
  if v <> '[["Day", "09:30:00", "16:00:00"]]'::jsonb then raise exception 'dlang-back-to-school-camp-2027: time slots %', v; end if;
  select coalesce(jsonb_agg(jsonb_build_array(label, min_age, max_age) order by sort), '[]') into v
    from public.camp_age_groups where program_id = 'bda5f06d-0f8c-4536-a739-cccf8acb642e' and is_active;
  if v <> '[["U8–U18", 6, 17]]'::jsonb then raise exception 'dlang-back-to-school-camp-2027: active age groups %', v; end if;
  select coalesce(jsonb_agg(jsonb_build_array(days_count, includes_lunch, price) order by days_count, includes_lunch, price), '[]') into v
    from public.camp_price_options where program_id = 'bda5f06d-0f8c-4536-a739-cccf8acb642e' and is_active;
  if v <> '[[2, true, 250], [3, false, 590], [3, true, 300], [4, false, 790], [4, true, 400], [5, false, 990], [5, true, 495]]'::jsonb then raise exception 'dlang-back-to-school-camp-2027: active price options %', v; end if;
  select coalesce(jsonb_agg(jsonb_build_array(starts_on::text, ends_on::text) order by starts_on), '[]') into v
    from public.camp_editions where program_id = 'bda5f06d-0f8c-4536-a739-cccf8acb642e' and status = 'published';
  if v <> '[["2027-08-16", "2027-08-20"]]'::jsonb then raise exception 'dlang-back-to-school-camp-2027: published weeks %', v; end if;
  -- U8 minimum age 6 (founder 2026-12-20); 6-7 year olds are regular U8 campers, so the
  -- admin-approval age band (was 6-7, only allowed below the minimum age) is off
  select jsonb_build_array(min_age, max_age, approval_age_min, approval_age_max) into v from public.programs where id = 'bda5f06d-0f8c-4536-a739-cccf8acb642e';
  if v <> '[6, 17, null, null]'::jsonb then raise exception 'dlang-back-to-school-camp-2027: programme ages (min, max, approval band) %', v; end if;
  raise notice 'dlang-back-to-school-camp-2027: OK, matches the website values';
end $chk$;
commit;

-- (d) ROLLBACK-BEGIN bts (restores every value observed on 2026-12-20)
-- begin;
-- set local timezone = 'UTC';
-- create or replace function pg_temp.cs_snap(p_programs uuid[], p_extra uuid[])
-- returns table (tbl text, id uuid, org_id uuid, row_data jsonb) language sql stable as $f$
--   select 'programs', p.id, p.org_id, to_jsonb(p) - 'updated_at' from public.programs p where p.id = any(p_programs)
--   union all select 'camp_editions', e.id, e.org_id, to_jsonb(e) - 'updated_at' from public.camp_editions e where e.program_id = any(p_programs)
--   union all select 'camp_time_slots', s.id, s.org_id, to_jsonb(s) - 'updated_at' from public.camp_time_slots s where s.program_id = any(p_programs) or s.id = any(p_extra)
--   union all select 'camp_age_groups', a.id, a.org_id, to_jsonb(a) - 'updated_at' from public.camp_age_groups a where a.program_id = any(p_programs)
--   union all select 'camp_price_options', o.id, o.org_id, to_jsonb(o) - 'updated_at' from public.camp_price_options o where o.program_id = any(p_programs) or o.id = any(p_extra)
--   union all select 'program_slug_redirects', r.id, r.org_id, to_jsonb(r) - 'updated_at' from public.program_slug_redirects r where r.program_id = any(p_programs) or r.id = any(p_extra)
-- $f$;
-- drop table if exists pg_temp._cs_before;
-- create temp table _cs_before on commit drop as select * from pg_temp.cs_snap(array['bda5f06d-0f8c-4536-a739-cccf8acb642e']::uuid[], array[]::uuid[]);
-- update public.programs
--    set min_age = null,
--        approval_age_min = 6,
--        approval_age_max = 7
--  where id = 'bda5f06d-0f8c-4536-a739-cccf8acb642e' and org_id = '00000000-0000-0000-0000-000000000001';
-- update public.camp_age_groups
--    set min_age = null
--  where id = '8449b31d-72ac-4f58-8414-5cb14a304631' and org_id = '00000000-0000-0000-0000-000000000001';
-- insert into public.audit_logs (org_id, actor_id, action, target_table, target_id, old_data, new_data)
-- select coalesce(a.org_id, b.org_id), null, 'catalogue.sync.rollback', coalesce(a.tbl, b.tbl), coalesce(a.id, b.id),
--        case when b.row_data is null then null else
--          (select jsonb_object_agg(k, b.row_data -> k) from jsonb_object_keys(coalesce(b.row_data, '{}') || coalesce(a.row_data, '{}')) k
--            where (a.row_data -> k) is distinct from (b.row_data -> k)) end,
--        (select coalesce(jsonb_object_agg(k, a.row_data -> k), '{}'::jsonb) from jsonb_object_keys(coalesce(b.row_data, '{}') || coalesce(a.row_data, '{}')) k
--          where (a.row_data -> k) is distinct from (b.row_data -> k))
--        || jsonb_build_object('_source', 'website master, audit 2026-12-20', '_ref', 'U8 minimum age 6 (founder 2026-12-20)')
--   from pg_temp.cs_snap(array['bda5f06d-0f8c-4536-a739-cccf8acb642e']::uuid[], array[]::uuid[]) a
--   full join _cs_before b on b.tbl = a.tbl and b.id = a.id
--  where a.row_data is distinct from b.row_data;
-- commit;
-- ROLLBACK-END

-- ---------------------------------------------------------------------------
-- 7) Skill & Technical Camp 2027 (app: "Fall Camp 2027") + old-slug redirect   [WEB-05]
--    programme a93acdb1-8047-4007-921e-385c276234a0 (dlang-fall-camp-2027)
--    website source: https://dlangbasketball.ch/product/skill-technical-camp-2027-lausanne-11-15-october/
-- ---------------------------------------------------------------------------
-- (a) PREVIEW: current values (read-only; safe to run on its own)
select slug, name, status, is_public, starts_on, ends_on, price_chf, location, schedule->>'summary' as hours, min_age, max_age,
       registration_closes_at,
       (select count(*) from public.registrations r where r.program_id = p.id) as registrations,
       (select count(*) from public.waitlist_entries w where w.program_id = p.id) as waitlist,
       (select count(*) from public.invoices i where i.program_id = p.id) as invoices
  from public.programs p where p.id = 'a93acdb1-8047-4007-921e-385c276234a0';
select e.name, e.starts_on, e.ends_on, coalesce(v.name, e.location_name) as venue, coalesce(v.address, e.address) as address, coalesce(e.city, v.city) as city,
       e.status, e.registration_closes_at, (select count(*) from public.registrations r where r.camp_edition_id = e.id) as registrations
  from public.camp_editions e left join public.venues v on v.id = e.venue_id
 where e.program_id = 'a93acdb1-8047-4007-921e-385c276234a0' order by e.starts_on;
select 'slot' as kind, label, starts_at::text as a, ends_at::text as b, null::boolean as active from public.camp_time_slots where program_id = 'a93acdb1-8047-4007-921e-385c276234a0'
union all select 'age', label, min_age::text, max_age::text, is_active from public.camp_age_groups where program_id = 'a93acdb1-8047-4007-921e-385c276234a0'
union all select 'price', label, days_count::text || ' d' || case when includes_lunch then ' +lunch' else '' end, price::text, is_active from public.camp_price_options where program_id = 'a93acdb1-8047-4007-921e-385c276234a0'
order by 1, 2;

begin;
set local timezone = 'UTC';
create or replace function pg_temp.cs_snap(p_programs uuid[], p_extra uuid[])
returns table (tbl text, id uuid, org_id uuid, row_data jsonb) language sql stable as $f$
  select 'programs', p.id, p.org_id, to_jsonb(p) - 'updated_at' from public.programs p where p.id = any(p_programs)
  union all select 'camp_editions', e.id, e.org_id, to_jsonb(e) - 'updated_at' from public.camp_editions e where e.program_id = any(p_programs)
  union all select 'camp_time_slots', s.id, s.org_id, to_jsonb(s) - 'updated_at' from public.camp_time_slots s where s.program_id = any(p_programs) or s.id = any(p_extra)
  union all select 'camp_age_groups', a.id, a.org_id, to_jsonb(a) - 'updated_at' from public.camp_age_groups a where a.program_id = any(p_programs)
  union all select 'camp_price_options', o.id, o.org_id, to_jsonb(o) - 'updated_at' from public.camp_price_options o where o.program_id = any(p_programs) or o.id = any(p_extra)
  union all select 'program_slug_redirects', r.id, r.org_id, to_jsonb(r) - 'updated_at' from public.program_slug_redirects r where r.program_id = any(p_programs) or r.id = any(p_extra)
$f$;
do $guard$
declare n_reg int; n_wl int; n_inv int;
begin
  select count(*) into n_reg from public.registrations r
   where r.program_id = 'a93acdb1-8047-4007-921e-385c276234a0' or r.camp_edition_id in (select id from public.camp_editions where program_id = 'a93acdb1-8047-4007-921e-385c276234a0');
  select count(*) into n_wl from public.waitlist_entries where program_id = 'a93acdb1-8047-4007-921e-385c276234a0';
  select count(*) into n_inv from public.invoices where program_id = 'a93acdb1-8047-4007-921e-385c276234a0';
  if n_reg + n_wl + n_inv > 0 then
    raise exception 'CAMP_HAS_BOOKINGS: dlang-fall-camp-2027 has % registrations, % waitlist, % invoices. STOP: flag to the founder; families who booked must be told about the change first.', n_reg, n_wl, n_inv;
  end if;
end $guard$;
do $stale$
begin
  if (select jsonb_build_object('name', name, 'description', description, 'price_chf', price_chf, 'starts_on', starts_on, 'ends_on', ends_on, 'location', location, 'schedule', schedule, 'min_age', min_age, 'max_age', max_age, 'approval_age_min', approval_age_min, 'approval_age_max', approval_age_max) from public.programs where id = 'a93acdb1-8047-4007-921e-385c276234a0') is distinct from '{"name": "Fall Camp 2027", "description": "Monday to Friday. Boys & girls. Choose 2 to 5 days, with or without lunch.", "price_chf": 550, "starts_on": "2027-10-04", "ends_on": "2027-10-08", "location": "Lausanne · Zurich", "schedule": {"summary": "Mon–Fri · 09:00–12:00 / 13:30–16:00"}, "min_age": 8, "max_age": 17, "approval_age_min": 6, "approval_age_max": 7}'::jsonb then
    raise exception 'STALE_ROW: public.programs a93acdb1-8047-4007-921e-385c276234a0 no longer has the values observed on 2026-12-20; re-run the preview and regenerate this block';
  end if;
  if (select jsonb_build_object('name', name, 'starts_on', starts_on, 'ends_on', ends_on, 'venue_id', venue_id, 'location_name', location_name, 'address', address, 'city', city, 'registration_closes_at', registration_closes_at) from public.camp_editions where id = 'e0192568-23d7-4614-9830-3f8213190982') is distinct from '{"name": "Autumn 2027", "starts_on": "2027-10-04", "ends_on": "2027-10-08", "venue_id": "2bd7ae59-1abb-4dc7-a680-2a9782531166", "location_name": null, "address": null, "city": "Lausanne", "registration_closes_at": "2027-10-01T21:59:00+00:00"}'::jsonb then
    raise exception 'STALE_ROW: public.camp_editions e0192568-23d7-4614-9830-3f8213190982 no longer has the values observed on 2026-12-20; re-run the preview and regenerate this block';
  end if;
  if (select jsonb_build_object('label', label, 'min_age', min_age, 'max_age', max_age) from public.camp_age_groups where id = '9d823ab4-9b5b-4da8-bcbd-40ffea1436ea') is distinct from '{"label": "8–12", "min_age": 8, "max_age": 12}'::jsonb then
    raise exception 'STALE_ROW: public.camp_age_groups 9d823ab4-9b5b-4da8-bcbd-40ffea1436ea no longer has the values observed on 2026-12-20; re-run the preview and regenerate this block';
  end if;
  if (select jsonb_build_object('is_active', is_active, 'time_slot_id', time_slot_id) from public.camp_age_groups where id = '9bfc17c5-2a78-45e2-b19d-bd8dbde3308e') is distinct from '{"is_active": true, "time_slot_id": "a8ba3438-9b26-4b67-a59a-62ee95cd0061"}'::jsonb then
    raise exception 'STALE_ROW: public.camp_age_groups 9bfc17c5-2a78-45e2-b19d-bd8dbde3308e no longer has the values observed on 2026-12-20; re-run the preview and regenerate this block';
  end if;
  if (select jsonb_build_object('label', label, 'starts_at', starts_at, 'ends_at', ends_at) from public.camp_time_slots where id = 'a746ccd7-bec8-489b-8b2f-ab17c49ab12d') is distinct from '{"label": "Morning", "starts_at": "09:00:00", "ends_at": "12:00:00"}'::jsonb then
    raise exception 'STALE_ROW: public.camp_time_slots a746ccd7-bec8-489b-8b2f-ab17c49ab12d no longer has the values observed on 2026-12-20; re-run the preview and regenerate this block';
  end if;
  if (select jsonb_build_object('program_id', program_id) from public.camp_time_slots where id = 'a8ba3438-9b26-4b67-a59a-62ee95cd0061') is distinct from '{"program_id": "a93acdb1-8047-4007-921e-385c276234a0"}'::jsonb then
    raise exception 'STALE_ROW: public.camp_time_slots a8ba3438-9b26-4b67-a59a-62ee95cd0061 no longer has the values observed on 2026-12-20; re-run the preview and regenerate this block';
  end if;
  if (select jsonb_build_object('label', label, 'price', price, 'includes_lunch', includes_lunch, 'sort', sort) from public.camp_price_options where id = '60ce2843-924d-449d-909c-d432d0ab74b0') is distinct from '{"label": "2 days – with lunch", "price": 250, "includes_lunch": true, "sort": 1}'::jsonb then
    raise exception 'STALE_ROW: public.camp_price_options 60ce2843-924d-449d-909c-d432d0ab74b0 no longer has the values observed on 2026-12-20; re-run the preview and regenerate this block';
  end if;
  if (select jsonb_build_object('label', label, 'price', price, 'includes_lunch', includes_lunch, 'sort', sort) from public.camp_price_options where id = '10fe8de4-8aab-4ae9-a1f1-9081b04cab0a') is distinct from '{"label": "3 days – with lunch", "price": 350, "includes_lunch": true, "sort": 3}'::jsonb then
    raise exception 'STALE_ROW: public.camp_price_options 10fe8de4-8aab-4ae9-a1f1-9081b04cab0a no longer has the values observed on 2026-12-20; re-run the preview and regenerate this block';
  end if;
  if (select jsonb_build_object('label', label, 'price', price, 'includes_lunch', includes_lunch, 'sort', sort) from public.camp_price_options where id = '0c2b9ad3-302f-4b78-b40d-3f9983963207') is distinct from '{"label": "4 days – with lunch", "price": 450, "includes_lunch": true, "sort": 5}'::jsonb then
    raise exception 'STALE_ROW: public.camp_price_options 0c2b9ad3-302f-4b78-b40d-3f9983963207 no longer has the values observed on 2026-12-20; re-run the preview and regenerate this block';
  end if;
  if (select jsonb_build_object('label', label, 'price', price, 'includes_lunch', includes_lunch, 'sort', sort) from public.camp_price_options where id = '51891012-5b26-4e11-8fa8-6ac6fd5f23c8') is distinct from '{"label": "5 days – with lunch", "price": 550, "includes_lunch": true, "sort": 7}'::jsonb then
    raise exception 'STALE_ROW: public.camp_price_options 51891012-5b26-4e11-8fa8-6ac6fd5f23c8 no longer has the values observed on 2026-12-20; re-run the preview and regenerate this block';
  end if;
  if (select jsonb_build_object('is_active', is_active) from public.camp_price_options where id = '81ff3acb-259c-4e60-908c-98e8e860f60b') is distinct from '{"is_active": true}'::jsonb then
    raise exception 'STALE_ROW: public.camp_price_options 81ff3acb-259c-4e60-908c-98e8e860f60b no longer has the values observed on 2026-12-20; re-run the preview and regenerate this block';
  end if;
  if (select jsonb_build_object('is_active', is_active) from public.camp_price_options where id = 'cb1a9ce5-d606-40d5-a756-fbdf59870918') is distinct from '{"is_active": true}'::jsonb then
    raise exception 'STALE_ROW: public.camp_price_options cb1a9ce5-d606-40d5-a756-fbdf59870918 no longer has the values observed on 2026-12-20; re-run the preview and regenerate this block';
  end if;
  if (select jsonb_build_object('is_active', is_active) from public.camp_price_options where id = 'b7b64cc3-b3c2-42b5-b29d-73d37581529e') is distinct from '{"is_active": true}'::jsonb then
    raise exception 'STALE_ROW: public.camp_price_options b7b64cc3-b3c2-42b5-b29d-73d37581529e no longer has the values observed on 2026-12-20; re-run the preview and regenerate this block';
  end if;
  if (select jsonb_build_object('is_active', is_active) from public.camp_price_options where id = '7999ef02-39f1-40ac-9387-de8a46706f54') is distinct from '{"is_active": true}'::jsonb then
    raise exception 'STALE_ROW: public.camp_price_options 7999ef02-39f1-40ac-9387-de8a46706f54 no longer has the values observed on 2026-12-20; re-run the preview and regenerate this block';
  end if;
  if (select jsonb_build_object('program_id', program_id) from public.program_slug_redirects where id = '35169df1-4753-4d82-a564-5eb3776c826f') is distinct from '{"program_id": "13815c1a-e08f-4b89-a2c1-1f939052b0c9"}'::jsonb then
    raise exception 'STALE_ROW: public.program_slug_redirects 35169df1-4753-4d82-a564-5eb3776c826f no longer has the values observed on 2026-12-20; re-run the preview and regenerate this block';
  end if;
  if exists (select 1 from public.camp_price_options where id = 'c5a70000-2027-4a11-8000-000000000001' and is_active) then
    raise notice 'public.camp_price_options c5a70000-2027-4a11-8000-000000000001 already exists and is active (re-run): it will be re-asserted';
  end if;
  if exists (select 1 from public.camp_price_options where id = 'c5a70000-2027-4a11-8000-000000000002' and is_active) then
    raise notice 'public.camp_price_options c5a70000-2027-4a11-8000-000000000002 already exists and is active (re-run): it will be re-asserted';
  end if;
  if exists (select 1 from public.camp_price_options where id = 'c5a70000-2027-4a11-8000-000000000003' and is_active) then
    raise notice 'public.camp_price_options c5a70000-2027-4a11-8000-000000000003 already exists and is active (re-run): it will be re-asserted';
  end if;
end $stale$;
drop table if exists pg_temp._cs_before;
create temp table _cs_before on commit drop as select * from pg_temp.cs_snap(array['a93acdb1-8047-4007-921e-385c276234a0', '13815c1a-e08f-4b89-a2c1-1f939052b0c9']::uuid[], array['a746ccd7-bec8-489b-8b2f-ab17c49ab12d', 'a8ba3438-9b26-4b67-a59a-62ee95cd0061', '35169df1-4753-4d82-a564-5eb3776c826f', 'c5a70000-2027-4a11-8000-000000000001', 'c5a70000-2027-4a11-8000-000000000002', 'c5a70000-2027-4a11-8000-000000000003']::uuid[]);

-- (b) changes to the website values
update public.programs
   set name = 'Skill & Technical Camp 2027',
       description = 'A week of skill and technical basketball training in Lausanne, 11–15 October 2027, 09:30–16:00. U8–U19, boys and girls. Day options include lunch; overnight options available.',
       price_chf = 250,
       starts_on = '2027-10-11',
       ends_on = '2027-10-15',
       location = 'Salle Omnisport du Vieux Moulin, Lausanne',
       schedule = '{"summary": "Mon–Fri · 09:30–16:00"}'::jsonb,
       min_age = 6,
       max_age = 18,
       approval_age_min = null,
       approval_age_max = null
 where id = 'a93acdb1-8047-4007-921e-385c276234a0' and org_id = '00000000-0000-0000-0000-000000000001';
update public.camp_editions
   set name = '11–15 October',
       starts_on = '2027-10-11',
       ends_on = '2027-10-15',
       venue_id = null,
       location_name = 'Salle Omnisport du Vieux Moulin',
       address = 'Rte des Plaines-du-Loup 6, 1018 Lausanne',
       city = 'Lausanne',
       registration_closes_at = '2027-10-08T21:59:00+00:00'
 where id = 'e0192568-23d7-4614-9830-3f8213190982' and org_id = '00000000-0000-0000-0000-000000000001';
update public.camp_age_groups
   set label = 'U8–U19',
       min_age = 6,
       max_age = 18
 where id = '9d823ab4-9b5b-4da8-bcbd-40ffea1436ea' and org_id = '00000000-0000-0000-0000-000000000001';
update public.camp_age_groups
   set is_active = false,
       time_slot_id = null
 where id = '9bfc17c5-2a78-45e2-b19d-bd8dbde3308e' and org_id = '00000000-0000-0000-0000-000000000001';
update public.camp_time_slots
   set label = 'Day',
       starts_at = '09:30:00',
       ends_at = '16:00:00'
 where id = 'a746ccd7-bec8-489b-8b2f-ab17c49ab12d' and org_id = '00000000-0000-0000-0000-000000000001';
update public.camp_time_slots
   set program_id = 'dd010006-0000-4000-8000-000000000005'
 where id = 'a8ba3438-9b26-4b67-a59a-62ee95cd0061' and org_id = '00000000-0000-0000-0000-000000000001';
update public.camp_price_options
   set label = '2 days – lunch included',
       price = 250,
       includes_lunch = true,
       sort = 1
 where id = '60ce2843-924d-449d-909c-d432d0ab74b0' and org_id = '00000000-0000-0000-0000-000000000001';
update public.camp_price_options
   set label = '3 days – lunch included',
       price = 300,
       includes_lunch = true,
       sort = 2
 where id = '10fe8de4-8aab-4ae9-a1f1-9081b04cab0a' and org_id = '00000000-0000-0000-0000-000000000001';
update public.camp_price_options
   set label = '4 days – lunch included',
       price = 400,
       includes_lunch = true,
       sort = 3
 where id = '0c2b9ad3-302f-4b78-b40d-3f9983963207' and org_id = '00000000-0000-0000-0000-000000000001';
update public.camp_price_options
   set label = '5 days (full week) – lunch included',
       price = 495,
       includes_lunch = true,
       sort = 4
 where id = '51891012-5b26-4e11-8fa8-6ac6fd5f23c8' and org_id = '00000000-0000-0000-0000-000000000001';
update public.camp_price_options
   set is_active = false
 where id = '81ff3acb-259c-4e60-908c-98e8e860f60b' and org_id = '00000000-0000-0000-0000-000000000001';
update public.camp_price_options
   set is_active = false
 where id = 'cb1a9ce5-d606-40d5-a756-fbdf59870918' and org_id = '00000000-0000-0000-0000-000000000001';
update public.camp_price_options
   set is_active = false
 where id = 'b7b64cc3-b3c2-42b5-b29d-73d37581529e' and org_id = '00000000-0000-0000-0000-000000000001';
update public.camp_price_options
   set is_active = false
 where id = '7999ef02-39f1-40ac-9387-de8a46706f54' and org_id = '00000000-0000-0000-0000-000000000001';
update public.program_slug_redirects
   set program_id = 'a93acdb1-8047-4007-921e-385c276234a0'
 where id = '35169df1-4753-4d82-a564-5eb3776c826f' and org_id = '00000000-0000-0000-0000-000000000001';
insert into public.camp_price_options (id, org_id, program_id, edition_id, label, days_count, includes_lunch, price, currency, is_active, sort, member_price)
values ('c5a70000-2027-4a11-8000-000000000001', '00000000-0000-0000-0000-000000000001', 'a93acdb1-8047-4007-921e-385c276234a0', null, 'Overnight – 3 days / 2 nights', 3, false, 590, null, true, 5, null)
on conflict (id) do update set edition_id = excluded.edition_id, label = excluded.label, days_count = excluded.days_count, includes_lunch = excluded.includes_lunch, price = excluded.price, currency = excluded.currency, is_active = excluded.is_active, sort = excluded.sort, member_price = excluded.member_price
  where public.camp_price_options.org_id = excluded.org_id and public.camp_price_options.program_id = excluded.program_id;
insert into public.camp_price_options (id, org_id, program_id, edition_id, label, days_count, includes_lunch, price, currency, is_active, sort, member_price)
values ('c5a70000-2027-4a11-8000-000000000002', '00000000-0000-0000-0000-000000000001', 'a93acdb1-8047-4007-921e-385c276234a0', null, 'Overnight – 4 days / 3 nights', 4, false, 790, null, true, 6, null)
on conflict (id) do update set edition_id = excluded.edition_id, label = excluded.label, days_count = excluded.days_count, includes_lunch = excluded.includes_lunch, price = excluded.price, currency = excluded.currency, is_active = excluded.is_active, sort = excluded.sort, member_price = excluded.member_price
  where public.camp_price_options.org_id = excluded.org_id and public.camp_price_options.program_id = excluded.program_id;
insert into public.camp_price_options (id, org_id, program_id, edition_id, label, days_count, includes_lunch, price, currency, is_active, sort, member_price)
values ('c5a70000-2027-4a11-8000-000000000003', '00000000-0000-0000-0000-000000000001', 'a93acdb1-8047-4007-921e-385c276234a0', null, 'Overnight – 5 days / 4 nights', 5, false, 990, null, true, 7, null)
on conflict (id) do update set edition_id = excluded.edition_id, label = excluded.label, days_count = excluded.days_count, includes_lunch = excluded.includes_lunch, price = excluded.price, currency = excluded.currency, is_active = excluded.is_active, sort = excluded.sort, member_price = excluded.member_price
  where public.camp_price_options.org_id = excluded.org_id and public.camp_price_options.program_id = excluded.program_id;

-- (c) audit: one row per changed row
insert into public.audit_logs (org_id, actor_id, action, target_table, target_id, old_data, new_data)
select coalesce(a.org_id, b.org_id), null, 'catalogue.sync', coalesce(a.tbl, b.tbl), coalesce(a.id, b.id),
       case when b.row_data is null then null else
         (select jsonb_object_agg(k, b.row_data -> k) from jsonb_object_keys(coalesce(b.row_data, '{}') || coalesce(a.row_data, '{}')) k
           where (a.row_data -> k) is distinct from (b.row_data -> k)) end,
       (select coalesce(jsonb_object_agg(k, a.row_data -> k), '{}'::jsonb) from jsonb_object_keys(coalesce(b.row_data, '{}') || coalesce(a.row_data, '{}')) k
         where (a.row_data -> k) is distinct from (b.row_data -> k))
       || jsonb_build_object('_source', 'website master, audit 2026-12-20', '_ref', 'WEB-05')
  from pg_temp.cs_snap(array['a93acdb1-8047-4007-921e-385c276234a0', '13815c1a-e08f-4b89-a2c1-1f939052b0c9']::uuid[], array['a746ccd7-bec8-489b-8b2f-ab17c49ab12d', 'a8ba3438-9b26-4b67-a59a-62ee95cd0061', '35169df1-4753-4d82-a564-5eb3776c826f', 'c5a70000-2027-4a11-8000-000000000001', 'c5a70000-2027-4a11-8000-000000000002', 'c5a70000-2027-4a11-8000-000000000003']::uuid[]) a
  full join _cs_before b on b.tbl = a.tbl and b.id = a.id
 where a.row_data is distinct from b.row_data;

-- post-check: equals the website values, else everything above is rolled back
do $chk$
declare v jsonb;
begin
  select coalesce(jsonb_agg(jsonb_build_array(label, starts_at::text, ends_at::text) order by sort, starts_at), '[]') into v
    from public.camp_time_slots where program_id = 'a93acdb1-8047-4007-921e-385c276234a0';
  if v <> '[["Day", "09:30:00", "16:00:00"]]'::jsonb then raise exception 'dlang-fall-camp-2027: time slots %', v; end if;
  select coalesce(jsonb_agg(jsonb_build_array(label, min_age, max_age) order by sort), '[]') into v
    from public.camp_age_groups where program_id = 'a93acdb1-8047-4007-921e-385c276234a0' and is_active;
  if v <> '[["U8–U19", 6, 18]]'::jsonb then raise exception 'dlang-fall-camp-2027: active age groups %', v; end if;
  select coalesce(jsonb_agg(jsonb_build_array(days_count, includes_lunch, price) order by days_count, includes_lunch, price), '[]') into v
    from public.camp_price_options where program_id = 'a93acdb1-8047-4007-921e-385c276234a0' and is_active;
  if v <> '[[2, true, 250], [3, false, 590], [3, true, 300], [4, false, 790], [4, true, 400], [5, false, 990], [5, true, 495]]'::jsonb then raise exception 'dlang-fall-camp-2027: active price options %', v; end if;
  select coalesce(jsonb_agg(jsonb_build_array(starts_on::text, ends_on::text) order by starts_on), '[]') into v
    from public.camp_editions where program_id = 'a93acdb1-8047-4007-921e-385c276234a0' and status = 'published';
  if v <> '[["2027-10-11", "2027-10-15"]]'::jsonb then raise exception 'dlang-fall-camp-2027: published weeks %', v; end if;
  -- U8 minimum age 6 (founder 2026-12-20); 6-7 year olds are regular U8 campers, so the
  -- admin-approval age band (was 6-7, only allowed below the minimum age) is off
  select jsonb_build_array(min_age, max_age, approval_age_min, approval_age_max) into v from public.programs where id = 'a93acdb1-8047-4007-921e-385c276234a0';
  if v <> '[6, 18, null, null]'::jsonb then raise exception 'dlang-fall-camp-2027: programme ages (min, max, approval band) %', v; end if;
  if not exists (select 1 from public.program_slug_redirects where org_id = '00000000-0000-0000-0000-000000000001' and old_slug = 'dlang-skills-technical-camp-2027' and program_id = 'a93acdb1-8047-4007-921e-385c276234a0') then
    raise exception 'dlang-fall-camp-2027: redirect dlang-skills-technical-camp-2027 not on the expected programme';
  end if;
  raise notice 'dlang-fall-camp-2027: OK, matches the website values';
end $chk$;
commit;

-- (d) ROLLBACK-BEGIN skill (restores every value observed on 2026-12-20)
-- begin;
-- set local timezone = 'UTC';
-- create or replace function pg_temp.cs_snap(p_programs uuid[], p_extra uuid[])
-- returns table (tbl text, id uuid, org_id uuid, row_data jsonb) language sql stable as $f$
--   select 'programs', p.id, p.org_id, to_jsonb(p) - 'updated_at' from public.programs p where p.id = any(p_programs)
--   union all select 'camp_editions', e.id, e.org_id, to_jsonb(e) - 'updated_at' from public.camp_editions e where e.program_id = any(p_programs)
--   union all select 'camp_time_slots', s.id, s.org_id, to_jsonb(s) - 'updated_at' from public.camp_time_slots s where s.program_id = any(p_programs) or s.id = any(p_extra)
--   union all select 'camp_age_groups', a.id, a.org_id, to_jsonb(a) - 'updated_at' from public.camp_age_groups a where a.program_id = any(p_programs)
--   union all select 'camp_price_options', o.id, o.org_id, to_jsonb(o) - 'updated_at' from public.camp_price_options o where o.program_id = any(p_programs) or o.id = any(p_extra)
--   union all select 'program_slug_redirects', r.id, r.org_id, to_jsonb(r) - 'updated_at' from public.program_slug_redirects r where r.program_id = any(p_programs) or r.id = any(p_extra)
-- $f$;
-- drop table if exists pg_temp._cs_before;
-- create temp table _cs_before on commit drop as select * from pg_temp.cs_snap(array['a93acdb1-8047-4007-921e-385c276234a0', '13815c1a-e08f-4b89-a2c1-1f939052b0c9']::uuid[], array['a746ccd7-bec8-489b-8b2f-ab17c49ab12d', 'a8ba3438-9b26-4b67-a59a-62ee95cd0061', '35169df1-4753-4d82-a564-5eb3776c826f', 'c5a70000-2027-4a11-8000-000000000001', 'c5a70000-2027-4a11-8000-000000000002', 'c5a70000-2027-4a11-8000-000000000003']::uuid[]);
-- update public.camp_time_slots
--    set label = 'Morning',
--        starts_at = '09:00:00',
--        ends_at = '12:00:00'
--  where id = 'a746ccd7-bec8-489b-8b2f-ab17c49ab12d' and org_id = '00000000-0000-0000-0000-000000000001';
-- update public.camp_time_slots
--    set program_id = 'a93acdb1-8047-4007-921e-385c276234a0'
--  where id = 'a8ba3438-9b26-4b67-a59a-62ee95cd0061' and org_id = '00000000-0000-0000-0000-000000000001';
-- update public.programs
--    set name = 'Fall Camp 2027',
--        description = 'Monday to Friday. Boys & girls. Choose 2 to 5 days, with or without lunch.',
--        price_chf = 550,
--        starts_on = '2027-10-04',
--        ends_on = '2027-10-08',
--        location = 'Lausanne · Zurich',
--        schedule = '{"summary": "Mon–Fri · 09:00–12:00 / 13:30–16:00"}'::jsonb,
--        min_age = 8,
--        max_age = 17,
--        approval_age_min = 6,
--        approval_age_max = 7
--  where id = 'a93acdb1-8047-4007-921e-385c276234a0' and org_id = '00000000-0000-0000-0000-000000000001';
-- update public.camp_editions
--    set name = 'Autumn 2027',
--        starts_on = '2027-10-04',
--        ends_on = '2027-10-08',
--        venue_id = '2bd7ae59-1abb-4dc7-a680-2a9782531166',
--        location_name = null,
--        address = null,
--        city = 'Lausanne',
--        registration_closes_at = '2027-10-01T21:59:00+00:00'
--  where id = 'e0192568-23d7-4614-9830-3f8213190982' and org_id = '00000000-0000-0000-0000-000000000001';
-- update public.camp_age_groups
--    set label = '8–12',
--        min_age = 8,
--        max_age = 12
--  where id = '9d823ab4-9b5b-4da8-bcbd-40ffea1436ea' and org_id = '00000000-0000-0000-0000-000000000001';
-- update public.camp_age_groups
--    set is_active = true,
--        time_slot_id = 'a8ba3438-9b26-4b67-a59a-62ee95cd0061'
--  where id = '9bfc17c5-2a78-45e2-b19d-bd8dbde3308e' and org_id = '00000000-0000-0000-0000-000000000001';
-- update public.camp_price_options
--    set label = '2 days – with lunch',
--        price = 250,
--        includes_lunch = true,
--        sort = 1
--  where id = '60ce2843-924d-449d-909c-d432d0ab74b0' and org_id = '00000000-0000-0000-0000-000000000001';
-- update public.camp_price_options
--    set label = '3 days – with lunch',
--        price = 350,
--        includes_lunch = true,
--        sort = 3
--  where id = '10fe8de4-8aab-4ae9-a1f1-9081b04cab0a' and org_id = '00000000-0000-0000-0000-000000000001';
-- update public.camp_price_options
--    set label = '4 days – with lunch',
--        price = 450,
--        includes_lunch = true,
--        sort = 5
--  where id = '0c2b9ad3-302f-4b78-b40d-3f9983963207' and org_id = '00000000-0000-0000-0000-000000000001';
-- update public.camp_price_options
--    set label = '5 days – with lunch',
--        price = 550,
--        includes_lunch = true,
--        sort = 7
--  where id = '51891012-5b26-4e11-8fa8-6ac6fd5f23c8' and org_id = '00000000-0000-0000-0000-000000000001';
-- update public.camp_price_options
--    set is_active = true
--  where id = '81ff3acb-259c-4e60-908c-98e8e860f60b' and org_id = '00000000-0000-0000-0000-000000000001';
-- update public.camp_price_options
--    set is_active = true
--  where id = 'cb1a9ce5-d606-40d5-a756-fbdf59870918' and org_id = '00000000-0000-0000-0000-000000000001';
-- update public.camp_price_options
--    set is_active = true
--  where id = 'b7b64cc3-b3c2-42b5-b29d-73d37581529e' and org_id = '00000000-0000-0000-0000-000000000001';
-- update public.camp_price_options
--    set is_active = true
--  where id = '7999ef02-39f1-40ac-9387-de8a46706f54' and org_id = '00000000-0000-0000-0000-000000000001';
-- update public.program_slug_redirects
--    set program_id = '13815c1a-e08f-4b89-a2c1-1f939052b0c9'
--  where id = '35169df1-4753-4d82-a564-5eb3776c826f' and org_id = '00000000-0000-0000-0000-000000000001';
-- update public.camp_price_options set is_active = false where id = 'c5a70000-2027-4a11-8000-000000000001' and org_id = '00000000-0000-0000-0000-000000000001';  -- inserted by the sync; deactivated, not deleted
-- update public.camp_price_options set is_active = false where id = 'c5a70000-2027-4a11-8000-000000000002' and org_id = '00000000-0000-0000-0000-000000000001';  -- inserted by the sync; deactivated, not deleted
-- update public.camp_price_options set is_active = false where id = 'c5a70000-2027-4a11-8000-000000000003' and org_id = '00000000-0000-0000-0000-000000000001';  -- inserted by the sync; deactivated, not deleted
-- insert into public.audit_logs (org_id, actor_id, action, target_table, target_id, old_data, new_data)
-- select coalesce(a.org_id, b.org_id), null, 'catalogue.sync.rollback', coalesce(a.tbl, b.tbl), coalesce(a.id, b.id),
--        case when b.row_data is null then null else
--          (select jsonb_object_agg(k, b.row_data -> k) from jsonb_object_keys(coalesce(b.row_data, '{}') || coalesce(a.row_data, '{}')) k
--            where (a.row_data -> k) is distinct from (b.row_data -> k)) end,
--        (select coalesce(jsonb_object_agg(k, a.row_data -> k), '{}'::jsonb) from jsonb_object_keys(coalesce(b.row_data, '{}') || coalesce(a.row_data, '{}')) k
--          where (a.row_data -> k) is distinct from (b.row_data -> k))
--        || jsonb_build_object('_source', 'website master, audit 2026-12-20', '_ref', 'WEB-05')
--   from pg_temp.cs_snap(array['a93acdb1-8047-4007-921e-385c276234a0', '13815c1a-e08f-4b89-a2c1-1f939052b0c9']::uuid[], array['a746ccd7-bec8-489b-8b2f-ab17c49ab12d', 'a8ba3438-9b26-4b67-a59a-62ee95cd0061', '35169df1-4753-4d82-a564-5eb3776c826f', 'c5a70000-2027-4a11-8000-000000000001', 'c5a70000-2027-4a11-8000-000000000002', 'c5a70000-2027-4a11-8000-000000000003']::uuid[]) a
--   full join _cs_before b on b.tbl = a.tbl and b.id = a.id
--  where a.row_data is distinct from b.row_data;
-- commit;
-- ROLLBACK-END

-- ---------------------------------------------------------------------------
-- 8) OPTIONAL — website_settings row for the /embed/camps widget (WEB-24)
--    Today: 0 rows, so /embed/camps?club=dlang returns 404. Preferred route:
--    admin › Settings › Website (same result, done through the app). Use this
--    SQL only if the founder wants it done in the same change window.
--    Precondition: the club's plan includes the 'website_connect' feature
--    (the embed also checks it); if /embed/camps?club=dlang still returns 404
--    after this, the plan or a feature grant is missing (not a data fix here).
--    Only the 'programs' and 'camps' sections are made public; rosters stay
--    private (roster_public false); no webhook, no secret.
-- ---------------------------------------------------------------------------
select * from public.website_settings where org_id = '00000000-0000-0000-0000-000000000001';   -- expected: 0 rows

begin;
with ins as (
  insert into public.website_settings (org_id, enabled, website_url, allowed_origins, public_sections, roster_public, embed_theme)
  values ('00000000-0000-0000-0000-000000000001', true, 'https://dlangbasketball.ch',
          array['https://dlangbasketball.ch', 'https://www.dlangbasketball.ch',
                'https://dlangsportsbasketballclub.ch', 'https://www.dlangsportsbasketballclub.ch',
                'https://swissprepsportsacademy.ch', 'https://www.swissprepsportsacademy.ch'],
          '{"programs": true, "camps": true, "events": false, "results": false, "teams": false, "coaches": false, "training": false, "shop": false, "campaigns": false, "news": false, "contact": false, "placements": false}'::jsonb,
          false, 'club')
  on conflict (org_id) do nothing   -- never overwrites settings an admin already saved
  returning *
)
insert into public.audit_logs (org_id, action, target_table, target_id, old_data, new_data)
select ins.org_id, 'catalogue.sync', 'website_settings', null, null,
       to_jsonb(ins) - 'created_at' - 'updated_at' || jsonb_build_object('_ref', 'WEB-24')
  from ins;
select org_id, enabled, website_url, allowed_origins, public_sections from public.website_settings where org_id = '00000000-0000-0000-0000-000000000001';
commit;

-- ROLLBACK-BEGIN website_settings (switches the widget off; the row is kept)
-- begin;
-- update public.website_settings set enabled = false where org_id = '00000000-0000-0000-0000-000000000001';
-- insert into public.audit_logs (org_id, action, target_table, old_data, new_data)
-- values ('00000000-0000-0000-0000-000000000001', 'catalogue.sync.rollback', 'website_settings', '{"enabled": true}', '{"enabled": false, "_ref": "WEB-24"}');
-- commit;
-- ROLLBACK-END

-- ---------------------------------------------------------------------------
-- 9) OPTIONAL, PREPARED ONLY (commented out) — sibling discount on Summer Camps 2027 ONLY
--    Today the club's sibling rule e0e87727-0596-4b40-821d-5b7f721c5215 (10 %, from the 2nd child) has
--    scope 'camps', so the app gives 10 % to siblings on EVERY camp (Xmas, Easter,
--    All Girls, Summer, Back to School, October), while only the summer web page
--    advertises it. The founder confirmed 10 % for Summer (section 5 checks it). Run
--    this block only if the founder also wants NO sibling discount on the other camps:
--    it narrows the same rule to the summer programme (scope 'program'); nothing is
--    deleted, the summer price stays exactly 10 % for the 2nd and further children.
-- ---------------------------------------------------------------------------
select id, name, kind, value, scope, scope_program_id, sibling_min_position, stackable, is_active
  from public.discounts where org_id = '00000000-0000-0000-0000-000000000001' and rule = 'sibling';
-- expected: e0e87727-0596-4b40-821d-5b7f721c5215 | Sibling discount | percent | 10.00 | camps | null | 2 | true | true

-- begin;
-- do $stale$ begin
--   if (select jsonb_build_object('scope', scope, 'scope_program_id', scope_program_id, 'kind', kind, 'value', value, 'is_active', is_active)
--         from public.discounts where id = 'e0e87727-0596-4b40-821d-5b7f721c5215' and org_id = '00000000-0000-0000-0000-000000000001')
--      is distinct from '{"scope": "camps", "scope_program_id": null, "kind": "percent", "value": 10.00, "is_active": true}'::jsonb then
--     raise exception 'STALE_ROW: public.discounts e0e87727-0596-4b40-821d-5b7f721c5215 no longer has the values observed on 2026-12-20';
--   end if;
-- end $stale$;
-- update public.discounts
--    set scope = 'program', scope_program_id = '13815c1a-e08f-4b89-a2c1-1f939052b0c9',
--        name = 'Sibling discount – Summer Camps 2027'
--  where id = 'e0e87727-0596-4b40-821d-5b7f721c5215' and org_id = '00000000-0000-0000-0000-000000000001';
-- insert into public.audit_logs (org_id, action, target_table, target_id, old_data, new_data)
-- values ('00000000-0000-0000-0000-000000000001', 'catalogue.sync', 'discounts', 'e0e87727-0596-4b40-821d-5b7f721c5215',
--         '{"scope": "camps", "scope_program_id": null, "name": "Sibling discount"}',
--         '{"scope": "program", "scope_program_id": "13815c1a-e08f-4b89-a2c1-1f939052b0c9", "name": "Sibling discount – Summer Camps 2027", "_ref": "summer sibling 10% only"}');
-- do $chk$ declare n int; begin
--   select count(*) into n from public.discounts where org_id = '00000000-0000-0000-0000-000000000001' and is_active and rule = 'sibling'          and (valid_from is null or valid_from <= now()) and (valid_until is null or valid_until >= now())          and (scope in ('all', 'camps') or (scope = 'program' and scope_program_id = '13815c1a-e08f-4b89-a2c1-1f939052b0c9'))
--      and kind = 'percent' and value = 10 and coalesce(sibling_min_position, 2) = 2;
--   if n <> 1 then raise exception 'summer sibling discount: % matching rules, expected 1', n; end if;
--   if exists (select 1 from public.discounts where org_id = '00000000-0000-0000-0000-000000000001' and is_active and rule = 'sibling' and scope in ('all', 'camps')) then
--     raise exception 'a club-wide sibling rule is still active';
--   end if;
--   raise notice 'OK: sibling discount 10%% on Summer Camps 2027 only';
-- end $chk$;
-- commit;
-- ROLLBACK-BEGIN sibling-scope (back to 10 % on every camp)
-- begin;
-- update public.discounts set scope = 'camps', scope_program_id = null, name = 'Sibling discount'
--  where id = 'e0e87727-0596-4b40-821d-5b7f721c5215' and org_id = '00000000-0000-0000-0000-000000000001';
-- insert into public.audit_logs (org_id, action, target_table, target_id, old_data, new_data)
-- values ('00000000-0000-0000-0000-000000000001', 'catalogue.sync.rollback', 'discounts', 'e0e87727-0596-4b40-821d-5b7f721c5215',
--         '{"scope": "program", "scope_program_id": "13815c1a-e08f-4b89-a2c1-1f939052b0c9", "name": "Sibling discount – Summer Camps 2027"}',
--         '{"scope": "camps", "scope_program_id": null, "name": "Sibling discount", "_ref": "summer sibling 10% only"}');
-- commit;
-- ROLLBACK-END

-- ---------------------------------------------------------------------------
-- 10) PREPARED ONLY — SPSA legal name on QR-bills (WEB-13). DO NOT RUN until
--    the founder confirms the registered name (Commercial Register: "Swiss
--    Preparatory Sports Academy Sàrl", CHE-298.764.955, per the dlb legal
--    notice). Billing routes (camp/training/shop/selection -> SPSA) are not
--    touched; the EYBL ('selection') routing is a separate founder/counsel decision.
-- ---------------------------------------------------------------------------
select id, name, legal_name, is_default from public.billing_entities where org_id = '00000000-0000-0000-0000-000000000001';
-- expected: 22b2ced9-611c-4989-a5b4-b5ff7e1000c0 | Dlang Powered Swiss Preparatory Sports Academy | Swiss Preparatory Sports Academy | false

-- begin;
-- update public.billing_entities
--    set legal_name = 'Swiss Preparatory Sports Academy Sàrl'
--  where id = '22b2ced9-611c-4989-a5b4-b5ff7e1000c0' and org_id = '00000000-0000-0000-0000-000000000001'
--    and legal_name = 'Swiss Preparatory Sports Academy';
-- insert into public.audit_logs (org_id, action, target_table, target_id, old_data, new_data)
-- values ('00000000-0000-0000-0000-000000000001', 'catalogue.sync', 'billing_entities', '22b2ced9-611c-4989-a5b4-b5ff7e1000c0',
--         '{"legal_name": "Swiss Preparatory Sports Academy"}', '{"legal_name": "Swiss Preparatory Sports Academy Sàrl", "_ref": "WEB-13"}');
-- commit;
-- ROLLBACK:
-- update public.billing_entities set legal_name = 'Swiss Preparatory Sports Academy'
--  where id = '22b2ced9-611c-4989-a5b4-b5ff7e1000c0' and org_id = '00000000-0000-0000-0000-000000000001';

-- End of file.

