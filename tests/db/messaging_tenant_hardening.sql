-- ============================================================================
-- Messaging staff classification + tenant provisioning consistency
-- (migration 20250420108100_messaging_tenant_hardening.sql)
--
--   A. ENG-10: a guardian holding a legacy staff_roles 'parent' row (and a
--      'player' row) is NOT staff: not in staff contact lists, cannot message
--      another family, joins threads on the family side, is not a 'staff'
--      alert recipient and does not use a staff seat.
--   B. Real staff (admin / finance / coach) still are staff; cross-tenant
--      denial (another club's admin is never staff here and sees none of our
--      people).
--   C. SCALE-09: provision_tenant writes one time zone / language / plan to
--      organizations, app_settings and subscriptions; plan changes on the
--      subscription follow to organizations.plan (founding marker kept);
--      tenant users still cannot change organizations.plan; the new club's
--      admin cannot read another club's settings.
--
-- Fixtures (seed.sql): org A …0001 (admin …f1, finance …f2, coach …f3,
-- guardian …f4 of family …061). Org B …0002 (seed_tenants.sql).
-- SYNTHETIC DATA ONLY. Every assertion prints PASS/FAIL.
-- ============================================================================
\set ON_ERROR_STOP on
set client_min_messages = notice;

create schema mth;
grant usage on schema mth to authenticated, anon, service_role;

create function mth.ok(p_cond boolean, p_msg text) returns void language plpgsql as $$
begin
  raise notice '%', case when coalesce(p_cond, false) then 'PASS — ' else 'FAIL — ' end || p_msg;
end $$;

-- Run p_sql as user p (null = anon). Returns 'OK:<first column>' or 'ERR:<message>'.
create function mth.run_as(p uuid, p_sql text) returns text language plpgsql as $$
declare v_msg text; v_res text;
begin
  begin
    perform set_config('request.jwt.claim.sub', coalesce(p::text, ''), true);
    perform set_config('request.jwt.claim.role', case when p is null then 'anon' else 'authenticated' end, true);
    if p is null then execute 'set local role anon'; else execute 'set local role authenticated'; end if;
    execute p_sql into v_res;
    execute 'reset role';
    perform set_config('request.jwt.claim.sub', '', true);
    perform set_config('request.jwt.claim.role', '', true);
    return 'OK:' || coalesce(v_res, '<null>');
  exception when others then
    get stacked diagnostics v_msg = message_text;
    execute 'reset role';
    perform set_config('request.jwt.claim.sub', '', true);
    perform set_config('request.jwt.claim.role', '', true);
    return 'ERR:' || coalesce(v_msg, 'error');
  end;
end $$;
grant execute on all functions in schema mth to authenticated, anon, service_role;

-- ---------------------------------------------------------------------------
-- Fixtures
-- Self-serve signup is closed by default (20250420108700); section C needs it open.
update public.platform_settings set value = 'true'::jsonb where key = 'public_signup_enabled';
-- ---------------------------------------------------------------------------
insert into auth.users (id, email) values
  ('a1000000-0000-0000-0000-0000000000d1', 'mth-guardian@example.test'),
  ('b1000000-0000-0000-0000-0000000000c1', 'mth-admin-b@example.test'),
  ('c1000000-0000-0000-0000-000000000001', 'mth-founder-de@example.test'),
  ('c1000000-0000-0000-0000-000000000002', 'mth-founder-fr@example.test');
update public.profiles set org_id = '00000000-0000-0000-0000-000000000001', full_name = 'Synthetic Guardian MTH'
 where id = 'a1000000-0000-0000-0000-0000000000d1';
update public.profiles set org_id = '10000000-0000-0000-0000-000000000002', full_name = 'Synthetic Admin B'
 where id = 'b1000000-0000-0000-0000-0000000000c1';
-- Guardian of family …062 with legacy 'parent' and 'player' staff_roles rows.
insert into public.family_members (family_id, profile_id, relation, is_primary) values
  ('00000000-0000-0000-0000-000000000062', 'a1000000-0000-0000-0000-0000000000d1', 'father', true);
insert into public.staff_roles (org_id, profile_id, role) values
  ('00000000-0000-0000-0000-000000000001', 'a1000000-0000-0000-0000-0000000000d1', 'parent'),
  ('00000000-0000-0000-0000-000000000001', 'a1000000-0000-0000-0000-0000000000d1', 'player'),
  ('10000000-0000-0000-0000-000000000002', 'b1000000-0000-0000-0000-0000000000c1', 'admin');

-- ===========================================================================
-- A. ENG-10: parent with a staff_roles row is not staff
-- ===========================================================================
do $$
declare v text; v_id uuid;
  g  constant uuid := 'a1000000-0000-0000-0000-0000000000d1';
  f4 constant uuid := '00000000-0000-0000-0000-0000000000f4';
  oa constant uuid := '00000000-0000-0000-0000-000000000001';
begin
  perform mth.ok(not public.msg_profile_is_staff(oa, g), 'parent with staff_roles parent+player rows is not staff');
  perform mth.ok(public.msg_profile_is_guardian(oa, g), 'that person is a guardian');

  v := mth.run_as(g, $q$select count(*)::text from public.msg_contacts() where kind = 'guardian'$q$);
  perform mth.ok(v = 'OK:0', 'parent''s recipient list contains no other family (' || v || ')');
  v := mth.run_as(g, format($q$select count(*)::text from public.msg_contacts() where profile_id = %L$q$, f4));
  perform mth.ok(v = 'OK:0', 'parent does not see another family''s guardian as a contact');
  v := mth.run_as(g, format($q$select public.msg_can_contact(%L)::text$q$, f4));
  perform mth.ok(v = 'OK:false', 'parent may not message another parent');
  v := mth.run_as(g, format($q$select public.msg_start_direct(%L, 'Synthetic text')::text$q$, f4));
  perform mth.ok(v like 'ERR:%NOT_ALLOWED%', 'parent cannot start a thread with another parent (' || v || ')');

  v := mth.run_as(f4, format($q$select count(*)::text from public.msg_contacts() where profile_id = %L$q$, g));
  perform mth.ok(v = 'OK:0', 'other parents do not see this parent as staff contact');
  v := mth.run_as(f4, format($q$select public.msg_can_contact(%L)::text$q$, g));
  perform mth.ok(v = 'OK:false', 'another parent may not message this parent');

  v := mth.run_as(g, $q$select public.msg_start_direct(null, 'Synthetic office question', 'Office')::text$q$);
  perform mth.ok(v like 'OK:%', 'parent writes to the office (' || v || ')');
  if v like 'OK:%' then
    v_id := substr(v, 4)::uuid;
    perform mth.ok((select side from public.msg_participants where conversation_id = v_id and profile_id = g) = 'family',
                   'parent joins the office thread on the family side');
    perform mth.ok((select family_id from public.msg_conversations where id = v_id) = '00000000-0000-0000-0000-000000000062',
                   'office thread is tied to the parent''s family');
  end if;
end $$;

-- Alerts: audience 'staff' excludes the parent; 'parents' includes them.
do $$
declare v_staff uuid; v_par uuid;
  g constant uuid := 'a1000000-0000-0000-0000-0000000000d1';
begin
  insert into public.club_alerts (org_id, title, severity, audience, created_by)
  values ('00000000-0000-0000-0000-000000000001', 'Synthetic: staff meeting', 'info', 'staff', '00000000-0000-0000-0000-0000000000f1')
  returning id into v_staff;
  insert into public.club_alerts (org_id, title, severity, audience, created_by)
  values ('00000000-0000-0000-0000-000000000001', 'Synthetic: gym closed', 'info', 'parents', '00000000-0000-0000-0000-0000000000f1')
  returning id into v_par;
  perform mth.ok(not exists (select 1 from public.club_alert_recipients(v_staff) r where r.profile_id = g),
                 'staff alert does not go to a parent with a staff_roles parent row');
  perform mth.ok(exists (select 1 from public.club_alert_recipients(v_staff) r where r.profile_id = '00000000-0000-0000-0000-0000000000f1')
             and exists (select 1 from public.club_alert_recipients(v_staff) r where r.profile_id = '00000000-0000-0000-0000-0000000000f2'),
                 'staff alert reaches admin and finance');
  perform mth.ok(exists (select 1 from public.club_alert_recipients(v_par) r where r.profile_id = g),
                 'parents alert reaches the parent');
  perform mth.ok(not exists (select 1 from public.club_alert_recipients(v_staff) r where r.profile_id = 'b1000000-0000-0000-0000-0000000000c1'),
                 'cross-tenant: org B admin never receives org A staff alert');
end $$;

-- Staff seats: parent/player rows do not use a seat.
do $$
declare v_staff integer;
  oa constant uuid := '00000000-0000-0000-0000-000000000001';
begin
  select count(distinct profile_id) into v_staff from public.staff_roles where org_id = oa and role::text in ('admin', 'finance', 'coach');
  insert into public.subscriptions (org_id, plan_code, status, currency, billing_interval)
  values (oa, 'club', 'active', 'CHF', 'month') on conflict (org_id) do nothing;
  update public.subscriptions set limit_overrides = jsonb_build_object('staff', v_staff) where org_id = oa;
  perform mth.ok(public.org_within_limit(oa, 'staff', 0), 'staff seats count admin/finance/coach only (limit = ' || v_staff || ')');
  perform mth.ok(not public.org_within_limit(oa, 'staff', 1), 'one more staff member exceeds the limit');
  update public.subscriptions set limit_overrides = '{}'::jsonb where org_id = oa;
end $$;

-- ===========================================================================
-- B. Real staff stay staff; cross-tenant denial
-- ===========================================================================
do $$
declare v text;
  oa constant uuid := '00000000-0000-0000-0000-000000000001';
  ob constant uuid := '10000000-0000-0000-0000-000000000002';
begin
  perform mth.ok(public.msg_profile_is_staff(oa, '00000000-0000-0000-0000-0000000000f1'), 'admin is staff');
  perform mth.ok(public.msg_profile_is_staff(oa, '00000000-0000-0000-0000-0000000000f2'), 'finance is staff');
  perform mth.ok(public.msg_profile_is_staff(oa, '00000000-0000-0000-0000-0000000000f3'), 'coach is staff');
  perform mth.ok(not public.msg_profile_is_staff(ob, '00000000-0000-0000-0000-0000000000f1'), 'cross-tenant: org A admin is not staff of org B');
  perform mth.ok(not public.msg_profile_is_staff(oa, 'b1000000-0000-0000-0000-0000000000c1'), 'cross-tenant: org B admin is not staff of org A');

  v := mth.run_as('00000000-0000-0000-0000-0000000000f1', $q$select count(*)::text from public.msg_contacts() where kind = 'guardian'$q$);
  perform mth.ok(v <> 'OK:0' and v like 'OK:%', 'admin still lists guardians (' || v || ')');
  v := mth.run_as('00000000-0000-0000-0000-0000000000f1',
       $q$select count(*)::text from public.msg_contacts() where profile_id = 'a1000000-0000-0000-0000-0000000000d1' and kind = 'guardian'$q$);
  perform mth.ok(v = 'OK:1', 'admin sees the parent as a guardian, not as staff');
  v := mth.run_as('b1000000-0000-0000-0000-0000000000c1',
       $q$select count(*)::text from public.msg_contacts() c join public.profiles p on p.id = c.profile_id where p.org_id = '00000000-0000-0000-0000-000000000001'$q$);
  perform mth.ok(v = 'OK:0', 'cross-tenant: org B admin sees no org A contacts (' || v || ')');
  v := mth.run_as('b1000000-0000-0000-0000-0000000000c1', $q$select public.msg_can_contact('00000000-0000-0000-0000-0000000000f1')::text$q$);
  perform mth.ok(v = 'OK:false', 'cross-tenant: org B admin may not message org A staff');
  v := mth.run_as('a1000000-0000-0000-0000-0000000000d1', $q$select public.has_role('admin')::text$q$);
  perform mth.ok(v = 'OK:false', 'wrong role: the parent has no admin role');
end $$;

-- ===========================================================================
-- C. SCALE-09: provisioning writes one configuration
-- ===========================================================================
do $$
declare v text; v_org uuid; v_fr uuid;
  de constant uuid := 'c1000000-0000-0000-0000-000000000001';
  fr constant uuid := 'c1000000-0000-0000-0000-000000000002';
begin
  v := mth.run_as(de, $q$select public.provision_tenant('Synthetic Volley DE', 'zz-mth-volley', 'volleyball', 'DE', 'EUR', 'de', 'Synthetic Founder', 'club')->>'org_id'$q$);
  perform mth.ok(v like 'OK:%', 'DE club provisioned (' || v || ')');
  v_org := substr(v, 4)::uuid;
  perform mth.ok((select timezone from public.organizations where id = v_org) = 'Europe/Berlin', 'organizations.timezone = Europe/Berlin');
  perform mth.ok((select timezone from public.app_settings where org_id = v_org) = 'Europe/Berlin', 'app_settings.timezone = Europe/Berlin');
  perform mth.ok((select default_locale from public.organizations where id = v_org) = 'de', 'organizations.default_locale = de');
  perform mth.ok((select default_locale from public.app_settings where org_id = v_org) = 'de', 'app_settings.default_locale = de');
  perform mth.ok((select supported_locales from public.organizations where id = v_org) = array['de', 'en'], 'organizations.supported_locales = {de,en}');
  perform mth.ok((select enabled_locales from public.app_settings where org_id = v_org) = array['de', 'en'], 'app_settings.enabled_locales = {de,en}');
  perform mth.ok((select o.plan = s.plan_code and s.plan_code = 'club' from public.organizations o join public.subscriptions s on s.org_id = o.id where o.id = v_org),
                 'organizations.plan = subscriptions.plan_code = club');
  perform mth.ok((select locale from public.profiles where id = de) = 'de', 'founder profile locale = de');

  -- No language given: the country's language; French club in Paris.
  v := mth.run_as(fr, $q$select public.provision_tenant('Synthetic Hand FR', 'zz-mth-hand', 'handball', 'FR', 'EUR', null, null, 'starter')->>'org_id'$q$);
  perform mth.ok(v like 'OK:%', 'FR club provisioned without a language (' || v || ')');
  v_fr := substr(v, 4)::uuid;
  perform mth.ok((select o.timezone = 'Europe/Paris' and a.timezone = 'Europe/Paris' and o.default_locale = 'fr' and a.default_locale = 'fr'
                    from public.organizations o join public.app_settings a on a.org_id = o.id where o.id = v_fr),
                 'FR: Europe/Paris and fr in both tables');
  perform mth.ok((select plan from public.organizations where id = v_fr) = 'starter', 'FR: organizations.plan = starter');

  -- Plan change on the subscription follows to organizations.plan.
  update public.subscriptions set plan_code = 'academy' where org_id = v_org;
  perform mth.ok((select plan from public.organizations where id = v_org) = 'academy', 'subscription plan change mirrored to organizations.plan');
  -- The founding marker is never overwritten.
  update public.organizations set plan = 'founding' where id = v_fr;
  update public.subscriptions set plan_code = 'club' where org_id = v_fr;
  perform mth.ok((select plan from public.organizations where id = v_fr) = 'founding', 'founding marker kept on plan change');

  -- Tenant admin still cannot change the platform-managed plan column.
  v := mth.run_as(de, format($q$update public.organizations set plan = 'federation' where id = %L returning plan$q$, v_org));
  perform mth.ok(v like 'ERR:%' or v = 'OK:<null>', 'tenant admin cannot change organizations.plan (' || v || ')');
  perform mth.ok((select plan from public.organizations where id = v_org) = 'academy', 'plan unchanged after the attempt');

  -- Cross-tenant: the new admin reads only their own settings.
  v := mth.run_as(de, $q$select count(*)::text from public.app_settings where org_id = '00000000-0000-0000-0000-000000000001'$q$);
  perform mth.ok(v = 'OK:0', 'cross-tenant: new club admin cannot read org A settings');
  v := mth.run_as(de, $q$select count(*)::text from public.subscriptions where org_id = '00000000-0000-0000-0000-000000000001'$q$);
  perform mth.ok(v = 'OK:0', 'cross-tenant: new club admin cannot read org A subscription');

  -- Country helpers.
  perform mth.ok(public.country_default_timezone('ch') = 'Europe/Zurich' and public.country_default_timezone('US') = 'America/New_York'
                 and public.country_default_timezone('ZZ') = 'Europe/Zurich', 'country_default_timezone');
  perform mth.ok(public.country_default_languages('CH') = array['de', 'fr', 'it', 'en'] and public.country_default_languages('US') = array['en'],
                 'country_default_languages');
end $$;

-- ===========================================================================
-- D. PERF-13: grouped capacity counts (service role only, org-scoped)
-- ===========================================================================
do $$
declare v text;
  oa constant uuid := '00000000-0000-0000-0000-000000000001';
  ob constant uuid := '10000000-0000-0000-0000-000000000002';
  p41 constant uuid := '00000000-0000-0000-0000-000000000041';
  p43 constant uuid := '00000000-0000-0000-0000-000000000043';
begin
  perform mth.ok((select taken from public.ca_capacity_taken(oa, array[p41, p43], null) where target_id = p43)
                 = (select count(*) from public.registrations where org_id = oa and program_id = p43 and camp_edition_id is null and status::text in ('pending', 'confirmed')),
                 'programme …043: grouped count equals the per-programme count');
  perform mth.ok((select taken from public.ca_capacity_taken(oa, array[p41, p43], null) where target_id = p41)
                 = (select count(*) from public.registrations where org_id = oa and program_id = p41 and camp_edition_id is null and status::text in ('pending', 'confirmed')),
                 'programme …041: grouped count equals the per-programme count');
  insert into public.registrations (org_id, athlete_id, program_id, status)
  values (oa, '00000000-0000-0000-0000-000000000071', p43, 'cancelled');
  perform mth.ok((select taken from public.ca_capacity_taken(oa, array[p43], null))
                 = (select count(*) from public.registrations where org_id = oa and program_id = p43 and camp_edition_id is null and status::text in ('pending', 'confirmed')),
                 'cancelled registrations do not take a place');
  perform mth.ok((select count(*) from public.ca_capacity_taken(ob, array[p41, p43], null)) = 0,
                 'cross-tenant: org B gets no counts for org A programmes');
  v := mth.run_as('00000000-0000-0000-0000-0000000000f1', format($q$select count(*)::text from public.ca_capacity_taken(%L, array[%L]::uuid[], null)$q$, oa, p43));
  perform mth.ok(v like 'ERR:%', 'signed-in admin cannot call the service-only RPC (' || v || ')');
  v := mth.run_as(null, format($q$select count(*)::text from public.ca_capacity_taken(%L, array[%L]::uuid[], null)$q$, oa, p43));
  perform mth.ok(v like 'ERR:%', 'anon cannot call the service-only RPC');
end $$;

select 'messaging_tenant_hardening suite done' as result;
