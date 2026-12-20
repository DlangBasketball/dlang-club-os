\set ON_ERROR_STOP 0
begin;
insert into auth.users(id, instance_id, aud, role, email, encrypted_password, email_confirmed_at, raw_user_meta_data, raw_app_meta_data, created_at, updated_at)
values ('99999999-0000-0000-0000-00000000aaaa','00000000-0000-0000-0000-000000000000','authenticated','authenticated','zz-signup@audit.test','x',now(),'{"full_name":"Zz Signup"}','{}',now(),now());
select 'profile created', count(*), max(coalesce(org_id::text,'null')) from profiles where id='99999999-0000-0000-0000-00000000aaaa';
select set_config('request.jwt.claims', '{"sub":"99999999-0000-0000-0000-00000000aaaa","role":"authenticated","email":"zz-signup@audit.test"}', true);
set local role authenticated;
select 'provision', public.provision_tenant('Zz Audit Volleyball','zz-audit-volley','volleyball','DE','EUR','de',  'Zz Signup','club');
select 'current_org slug', (select slug from organizations where id=public.current_org_id());
reset role;
select 'org row', slug, country, currency, timezone, default_locale, sport, plan, status, data_region from organizations where slug='zz-audit-volley';
select 'subscription', plan_code, s.status, s.currency, trial_ends_at is not null, stripe_subscription_id is null from subscriptions s join organizations o on o.id=s.org_id where o.slug='zz-audit-volley';
select 'app_settings', a.currency, a.timezone, a.default_locale from app_settings a join organizations o on o.id=a.org_id where o.slug='zz-audit-volley';
select 'roles', string_agg(role::text, ',') from staff_roles r join organizations o on o.id=r.org_id where o.slug='zz-audit-volley';
select 'sports rows', count(*) from sports s join organizations o on o.id=s.org_id where o.slug='zz-audit-volley';
select 'second provision same user'; set local role authenticated;
select public.provision_tenant('Zz Second','zz-second','tennis','CH','CHF','fr','Zz','starter');
reset role;
rollback;
