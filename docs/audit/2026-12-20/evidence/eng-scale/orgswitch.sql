\set ON_ERROR_STOP 0
begin;
\d org_memberships
select 'existing memberships for parent1', count(*) from org_memberships m join profiles p on p.id=m.profile_id where p.email='parent1@dlang.test';
insert into org_memberships(org_id, profile_id, status) select '20000000-0000-0000-0000-000000000002', id, 'active' from profiles where email='parent1@dlang.test';
select set_config('request.jwt.claims', json_build_object('sub',(select id from profiles where email='parent1@dlang.test'),'role','authenticated')::text, true);
set local role authenticated;
select 'before', public.current_org_id();
savepoint s1;
select public.switch_current_org('10000000-0000-0000-0000-000000000002');
rollback to s1;
select 'after denied switch (riverside, no membership)', public.current_org_id();
select public.switch_current_org('20000000-0000-0000-0000-000000000002');
select 'after allowed switch (seeblick)', public.current_org_id();
select 'dlang athletes visible after switch', count(*) from athletes where org_id='00000000-0000-0000-0000-000000000001';
reset role;
rollback;
