-- Undo of hide.sql: shows the All Girls Camp 2027 again. Check dates and prices first.
begin;
set local lock_timeout = '5s';
with u as (
  update public.programs set is_public = true
   where id = 'c812cf7e-68fd-4d41-a642-19645257f838' and org_id = '00000000-0000-0000-0000-000000000001' and not is_public
  returning id, org_id)
insert into public.audit_logs (org_id, actor_id, action, target_table, target_id, old_data, new_data)
select org_id, null, 'catalogue.unhide', 'programs', id, '{"is_public": false}'::jsonb, '{"is_public": true, "_ref": "T-112"}'::jsonb from u;
commit;
