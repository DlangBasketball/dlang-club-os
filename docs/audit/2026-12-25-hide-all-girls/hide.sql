-- PRODUCTION DATA: hide the All Girls Camp 2027 (founder decision, 25 Dec 2026, 15:50).
-- STATUS: PREPARED, NOT EXECUTED. Hides only: nothing is deleted, the camp stays as a template.
-- Stops and changes nothing if the camp has a registration, waitlist entry or invoice.
-- Safe to run twice. Undo: unhide.sql
begin;
set local lock_timeout = '5s';
set local statement_timeout = '60s';
do $hide$
declare
  pid constant uuid := 'c812cf7e-68fd-4d41-a642-19645257f838';
  oid constant uuid := '00000000-0000-0000-0000-000000000001';
  n int; v boolean;
begin
  select is_public into v from public.programs
   where id = pid and org_id = oid and slug = 'dlang-all-girls-camp-2027' for update;
  if not found then raise exception 'NOT_FOUND: the All Girls Camp 2027 is not where it is expected'; end if;
  if not v then raise notice 'Already hidden, nothing to do'; return; end if;
  select (select count(*) from public.registrations where program_id = pid)
       + (select count(*) from public.waitlist_entries where program_id = pid)
       + (select count(*) from public.invoices where program_id = pid) into n;
  if n > 0 then raise exception 'CAMP_HAS_BOOKINGS: % registrations, waitlist entries or invoices. STOP: tell the founder first.', n; end if;
  update public.programs set is_public = false where id = pid and org_id = oid;
  insert into public.audit_logs (org_id, actor_id, action, target_table, target_id, old_data, new_data)
  values (oid, null, 'catalogue.hide', 'programs', pid, '{"is_public": true}', '{"is_public": false, "_ref": "T-112"}');
  raise notice 'OK: All Girls Camp 2027 is hidden';
end $hide$;
commit;
