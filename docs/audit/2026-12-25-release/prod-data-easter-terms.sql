-- ============================================================================
-- PRODUCTION DATA: Easter Showcase Camp + cancellation terms (25 Dec 2026)
--
-- STATUS: PREPARED, NOT EXECUTED. Needs the founder's yes (CLAUDE.md §11).
-- Run AFTER migration 20250420110000_camp_cancellation_terms.sql.
-- Source: the camp pages on dlangbasketball.ch, read 25 Dec 2026 (the websites
-- are the master for camp facts, founder decision of 20 Dec 2026).
--
-- One transaction. It stops by itself, and changes nothing, when
--   * the Easter camp has a registration, waitlist entry or invoice, or
--   * a row no longer has the value seen on the public page on 25 Dec 2026.
-- Rollback: rollback/prod-data-easter-terms.sql
-- ============================================================================
begin;
set local lock_timeout = '5s';
set local statement_timeout = '60s';

do $guard$
declare n int; v jsonb;
begin
  select (select count(*) from public.registrations where program_id = '54ea639b-4d49-413e-883e-be62b3e6aa2f')
       + (select count(*) from public.waitlist_entries where program_id = '54ea639b-4d49-413e-883e-be62b3e6aa2f')
       + (select count(*) from public.invoices where program_id = '54ea639b-4d49-413e-883e-be62b3e6aa2f') into n;
  if n > 0 then raise exception 'CAMP_HAS_BOOKINGS: the Easter camp has % registrations, waitlist entries or invoices. STOP: tell the founder first.', n; end if;
  if not exists (select 1 from public.programs where id = '54ea639b-4d49-413e-883e-be62b3e6aa2f' and org_id = '00000000-0000-0000-0000-000000000001' and slug = 'dlang-spring-camp-2027'
                    and name = 'Easter All Star Camp 2027' and description = 'Easter All Star Camp in Lausanne, 5–9 April 2027, 09:30–16:00. U8–U18, boys and girls. Choose 2 to 5 days; lunch included.' and min_age = 6 and max_age = 17) then
    raise exception 'STALE_ROW: the Easter programme changed since 25 Dec 2026';
  end if;
  select coalesce(jsonb_agg(jsonb_build_array(days_count, includes_lunch, price) order by days_count), '[]') into v
    from public.camp_price_options where program_id = '54ea639b-4d49-413e-883e-be62b3e6aa2f' and is_active;
  if v <> '[[2, true, 250], [3, true, 300], [4, true, 400], [5, true, 495]]' then raise exception 'STALE_ROW: Easter prices are %', v; end if;
  select coalesce(jsonb_agg(jsonb_build_array(label, min_age, max_age) order by sort), '[]') into v
    from public.camp_age_groups where program_id = '54ea639b-4d49-413e-883e-be62b3e6aa2f' and is_active;
  if v <> '[["U8–U18", 6, 17]]' then raise exception 'STALE_ROW: Easter age groups are %', v; end if;
  select count(*) into n from public.programs where org_id = '00000000-0000-0000-0000-000000000001' and status = 'published' and cancellation_terms is null
     and slug in ('dlang-spring-camp-2027', 'dlang-all-girls-camp-2027', 'dlang-summer-camp-2027', 'dlang-back-to-school-camp-2027', 'dlang-fall-camp-2027', 'dlang-xmas-camp-2026-27');
  if n <> 6 then raise exception 'STALE_ROW: expected 6 published camps without terms, found %', n; end if;
end $guard$;

create temp table _before on commit drop as
  select id, org_id, jsonb_build_object('name', name, 'description', description, 'max_age', max_age, 'cancellation_terms', cancellation_terms) as d
    from public.programs where org_id = '00000000-0000-0000-0000-000000000001' and slug in ('dlang-spring-camp-2027', 'dlang-all-girls-camp-2027', 'dlang-summer-camp-2027', 'dlang-back-to-school-camp-2027', 'dlang-fall-camp-2027', 'dlang-xmas-camp-2026-27');

-- 1) Easter: name, text, Showcase group (13–18) next to the camp group, overnight stays.
--    The programme's top age goes to 18 for the Showcase; the camp group stays U8–U18.
update public.programs set name = 'Easter Showcase Camp 2027', description = 'Easter Showcase Camp in Lausanne, 5–9 April 2027, 09:30–16:00. U8–U18, boys and girls. Choose 2 to 5 days; lunch included. Overnight options available.

Showcase: Wednesday 7 to Friday 9 April, ages 13–18. Book 3, 4 or 5 days and include these three dates.', max_age = 18
 where id = '54ea639b-4d49-413e-883e-be62b3e6aa2f' and org_id = '00000000-0000-0000-0000-000000000001';
update public.camp_age_groups set label = 'Camp (U8–U18)' where id = '44c4de63-3e78-4605-b9ff-da9ac46cd9e0' and program_id = '54ea639b-4d49-413e-883e-be62b3e6aa2f' and org_id = '00000000-0000-0000-0000-000000000001';
insert into public.camp_age_groups (id, org_id, program_id, label, min_age, max_age, time_slot_id, is_active, sort)
select 'c5a70000-2027-4a12-8000-000000000001', '00000000-0000-0000-0000-000000000001', '54ea639b-4d49-413e-883e-be62b3e6aa2f', 'Showcase (ages 13–18, 7–9 April)', 13, 18, time_slot_id, true, sort + 10
  from public.camp_age_groups where id = '44c4de63-3e78-4605-b9ff-da9ac46cd9e0';
insert into public.camp_price_options (id, org_id, program_id, edition_id, label, days_count, includes_lunch, price, currency, is_active, sort) values
  ('c5a70000-2027-4a12-8000-000000000011', '00000000-0000-0000-0000-000000000001', '54ea639b-4d49-413e-883e-be62b3e6aa2f', null, 'Overnight – 3 days / 2 nights', 3, false, 590, null, true, 5),
  ('c5a70000-2027-4a12-8000-000000000012', '00000000-0000-0000-0000-000000000001', '54ea639b-4d49-413e-883e-be62b3e6aa2f', null, 'Overnight – 4 days / 3 nights', 4, false, 790, null, true, 6),
  ('c5a70000-2027-4a12-8000-000000000013', '00000000-0000-0000-0000-000000000001', '54ea639b-4d49-413e-883e-be62b3e6aa2f', null, 'Overnight – 5 days / 4 nights', 5, false, 990, null, true, 7);

-- 2) Cancellation terms, word for word from the website.
update public.programs set cancellation_terms = '{"en": "Cancellation: in writing, refund minus CHF 100 per participant up to 14 days before the first camp day; no refund after that. If we cancel the camp, you get a full refund.", "fr": "Annulation : par écrit, remboursement moins CHF 100 par participant jusqu’à 14 jours avant le premier jour du camp ; aucun remboursement ensuite. Si nous annulons le camp, vous êtes remboursé intégralement."}'::jsonb where org_id = '00000000-0000-0000-0000-000000000001' and slug in ('dlang-spring-camp-2027', 'dlang-all-girls-camp-2027', 'dlang-summer-camp-2027', 'dlang-back-to-school-camp-2027', 'dlang-fall-camp-2027');
update public.programs set cancellation_terms = '{"en": "No refunds for the Xmas Camp 2026–27.", "fr": "Aucun remboursement pour le Xmas Camp 2026–27."}'::jsonb where org_id = '00000000-0000-0000-0000-000000000001' and slug = 'dlang-xmas-camp-2026-27';

insert into public.audit_logs (org_id, actor_id, action, target_table, target_id, old_data, new_data)
select p.org_id, null, 'catalogue.sync', 'programs', p.id, b.d,
       jsonb_build_object('name', p.name, 'description', p.description, 'max_age', p.max_age, 'cancellation_terms', p.cancellation_terms, '_source', 'website master, 2026-12-25', '_ref', 'T-104 / WEB-04')
  from public.programs p join _before b on b.id = p.id;

do $chk$
declare v jsonb; n int;
begin
  select jsonb_agg(jsonb_build_array(days_count, includes_lunch, price) order by sort) into v from public.camp_price_options where program_id = '54ea639b-4d49-413e-883e-be62b3e6aa2f' and is_active;
  if v <> '[[2, true, 250], [3, true, 300], [4, true, 400], [5, true, 495], [3, false, 590], [4, false, 790], [5, false, 990]]' then raise exception 'Easter prices after the change: %', v; end if;
  select jsonb_agg(jsonb_build_array(label, min_age, max_age) order by sort) into v from public.camp_age_groups where program_id = '54ea639b-4d49-413e-883e-be62b3e6aa2f' and is_active;
  if v <> '[["Camp (U8–U18)", 6, 17], ["Showcase (ages 13–18, 7–9 April)", 13, 18]]' then raise exception 'Easter groups after the change: %', v; end if;
  select count(*) into n from public.programs where org_id = '00000000-0000-0000-0000-000000000001' and kind = 'camp' and status = 'published' and is_public and cancellation_terms is null;
  if n > 0 then raise exception '% public camps still have no cancellation terms', n; end if;
  raise notice 'OK: Easter Showcase Camp and cancellation terms match the website';
end $chk$;
commit;
