-- ROLLBACK of prod-data-easter-terms.sql. Stops if someone already booked the new Easter options.
begin;
set local lock_timeout = '5s';
do $g$ begin
  if exists (select 1 from public.registrations where program_id = '54ea639b-4d49-413e-883e-be62b3e6aa2f') then
    raise exception 'CAMP_HAS_BOOKINGS: families booked the Easter Showcase Camp. Do not roll back the data; tell the founder.';
  end if;
end $g$;
delete from public.camp_price_options where program_id = '54ea639b-4d49-413e-883e-be62b3e6aa2f' and id in ('c5a70000-2027-4a12-8000-000000000011', 'c5a70000-2027-4a12-8000-000000000012', 'c5a70000-2027-4a12-8000-000000000013');
delete from public.camp_age_groups where program_id = '54ea639b-4d49-413e-883e-be62b3e6aa2f' and id = 'c5a70000-2027-4a12-8000-000000000001';
update public.camp_age_groups set label = 'U8–U18' where id = '44c4de63-3e78-4605-b9ff-da9ac46cd9e0' and program_id = '54ea639b-4d49-413e-883e-be62b3e6aa2f';
update public.programs set name = 'Easter All Star Camp 2027', description = 'Easter All Star Camp in Lausanne, 5–9 April 2027, 09:30–16:00. U8–U18, boys and girls. Choose 2 to 5 days; lunch included.', max_age = 17 where id = '54ea639b-4d49-413e-883e-be62b3e6aa2f' and org_id = '00000000-0000-0000-0000-000000000001';
-- The cancellation terms stay: removing them would hide the terms from parents again.
insert into public.audit_logs (org_id, action, target_table, target_id, new_data)
values ('00000000-0000-0000-0000-000000000001', 'catalogue.sync.rollback', 'programs', '54ea639b-4d49-413e-883e-be62b3e6aa2f', '{"_ref": "WEB-04, release 2026-12-25"}');
commit;
