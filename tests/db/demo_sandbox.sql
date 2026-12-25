-- ============================================================================
-- Demo sandbox clubs (roadmap N21, migration 20250420109500 +
-- scripts/demo/seed-demo-clubs.sql). Synthetic data only.
--
--  A. organizations.is_demo: a club admin can neither set nor clear it; the
--     service role / migrations can.
--  B. The nightly reset never touches a non-demo org: row counts of every
--     org-scoped table for every non-demo org are identical before and after
--     the seed + two resets; the wipe refuses a non-demo org, an is_demo org
--     outside the reserved id range, and any caller without the service role.
--  C. The demo clubs: four clubs, data in every state, dates moved to today on
--     reset, logins re-linked; parent sees only their family, coach only their
--     programmes; cross-tenant denial both ways.
--  D. Hard guards in SQL: no dunning, no usage snapshot for demo orgs.
-- Fixtures (seed.sql): org A 00000000-…-0001 (admin …f1, coach …f3, parent …f4).
-- Every assertion prints PASS/FAIL.
-- ============================================================================
\set ON_ERROR_STOP on
set client_min_messages = notice;

create schema me;
grant usage on schema me to authenticated, anon;

create function me.ok(p_cond boolean, p_msg text) returns void language plpgsql as $$
begin
  raise notice '%', case when coalesce(p_cond, false) then 'PASS — ' else 'FAIL — ' end || p_msg;
end $$;

create function me.as_user(p uuid) returns void language plpgsql as $$
begin
  perform set_config('request.jwt.claim.sub', coalesce(p::text, ''), true);
  if p is null then execute 'set local role anon'; else execute 'set local role authenticated'; end if;
end $$;

create function me.as_super() returns void language plpgsql as $$
begin
  execute 'reset role';
  perform set_config('request.jwt.claim.sub', '', true);
end $$;

create function me.run_as(p uuid, p_sql text) returns text language plpgsql as $$
declare v_msg text; v_res text;
begin
  begin
    perform me.as_user(p);
    execute p_sql into v_res;
    perform me.as_super();
    return 'OK:' || coalesce(v_res, '<null>');
  exception when others then
    get stacked diagnostics v_msg = message_text;
    perform me.as_super();
    return 'ERR:' || coalesce(v_msg, 'error');
  end;
end $$;
grant execute on all functions in schema me to authenticated, anon;

-- Row counts of every org-scoped table, per org (non-demo orgs only), plus the
-- tables without org_id that hang off org tables.
create function me.snapshot() returns table (tbl text, org text, n bigint) language plpgsql as $$
declare t text;
begin
  for t in
    select c.table_name from information_schema.columns c
      join information_schema.tables tb on tb.table_schema = c.table_schema and tb.table_name = c.table_name
     where c.table_schema = 'public' and c.column_name = 'org_id' and tb.table_type = 'BASE TABLE'
     order by 1
  loop
    return query execute format(
      'select %L::text, coalesce(x.org_id::text, ''<null>''), count(*) from public.%I x
        where x.org_id is null or x.org_id not in (select id from public.organizations where is_demo)
        group by x.org_id', t, t);
  end loop;
  return query select 'family_members'::text, f.org_id::text, count(*) from public.family_members fm
                 join public.families f on f.id = fm.family_id where not public.is_demo_org(f.org_id) group by f.org_id;
  return query select 'organizations'::text, '<all non-demo>'::text, count(*) from public.organizations where not is_demo;
  return query select 'auth.users'::text, '<all but the test demo logins>'::text, count(*) from auth.users where id::text not like '0de31a01-%';
end $$;

create table me.before as select * from me.snapshot();

-- Platform-only demo logins need auth users (created by the operator script on staging).
insert into auth.users (id, email) values
  ('0de31a01-0000-4000-a000-000000000001', 'demo-admin+demo-basket@example.com'),
  ('0de31a01-0000-4000-a000-000000000002', 'demo-coach+demo-basket@example.com'),
  ('0de31a01-0000-4000-a000-000000000003', 'demo-parent+demo-basket@example.com');


-- ============================================================================
-- Load the seed script (creates the four demo orgs and builds them once).
-- ============================================================================
\ir ../../scripts/demo/seed-demo-clubs.sql

insert into public.demo_logins (user_id, org_id, role) values
  ('0de31a01-0000-4000-a000-000000000001', public.demo_id(1, 0, 0), 'admin'),
  ('0de31a01-0000-4000-a000-000000000002', public.demo_id(1, 0, 0), 'coach'),
  ('0de31a01-0000-4000-a000-000000000003', public.demo_id(1, 0, 0), 'parent');

-- ============================================================================
-- C. The demo clubs
-- ============================================================================
do $$
declare v_org uuid := public.demo_id(1, 0, 0);
begin
  perform me.ok((select count(*) from public.organizations where is_demo and public.is_reserved_demo_org_id(id)) = 4, 'four demo orgs in the reserved range');
  perform me.ok((select array_agg(sport order by slug) from public.organizations where is_demo) = array['basketball', 'football', 'tennis', 'volleyball'],
                'one club per sport: basketball, football, volleyball, tennis');
  perform me.ok((select array_agg(default_locale order by slug) from public.organizations where is_demo) = array['fr-CH', 'de-CH', 'en', 'it-CH'],
                'languages FR / DE / IT / EN');
  perform me.ok((select count(*) from public.org_sport_packs p join public.organizations o on o.id = p.org_id where o.is_demo and p.is_primary and p.pack_code = o.sport) = 4,
                'each demo club has its sport pack as primary');
  perform me.ok((select count(*) from public.teams where org_id = v_org) = 7
                and exists (select 1 from public.teams where org_id = v_org and age_group = 'U8')
                and exists (select 1 from public.teams where org_id = v_org and age_group = 'Adults'), 'teams from U8 to adults');
  perform me.ok((select count(distinct status) from public.invoices where org_id = v_org) >= 6
                and exists (select 1 from public.payments p where p.org_id = v_org and p.method = 'qr_bill')
                and exists (select 1 from public.payments p where p.org_id = v_org and p.method = 'card'),
                'invoices in every state (draft, sent, paid, overdue, partially paid, cancelled), QR-bill and card');
  perform me.ok((select count(*) from public.club_training_breaks where org_id = v_org) = 4, 'season with breaks');
  perform me.ok(exists (select 1 from public.events where org_id = v_org and starts_at > now() + interval '20 days'), 'events for the next weeks');
  perform me.ok((select count(*) from public.attendance_marks where org_id = v_org) > 100, 'past attendance');
  perform me.ok((select count(*) from public.event_rsvps where org_id = v_org) > 0, 'a few RSVPs');
  perform me.ok((select count(*) from public.registrations where org_id = v_org and camp_edition_id is not null) >= 10, 'camps with registrations');
  perform me.ok((select count(*) from public.training_bookings where org_id = public.demo_id(4, 0, 0)) > 0, 'tennis club: lessons and bookings');
  perform me.ok(not exists (select 1 from public.families f join public.organizations o on o.id = f.org_id
                             where o.is_demo and f.contact_email not like '%@example.com'), 'demo family e-mails are @example.com only');
  perform me.ok(not exists (select 1 from public.athletes a join public.organizations o on o.id = a.org_id where o.is_demo and a.photo_path is not null),
                'no player photos');
end $$;

-- Reset: re-links logins, moves stale dates to today.
update public.events set starts_at = starts_at - interval '60 days', ends_at = ends_at - interval '60 days' where org_id = public.demo_id(1, 0, 0);
select public.demo_reset_org(public.demo_id(1, 0, 0)) is not null as reset_ok;

do $$
declare v_org uuid := public.demo_id(1, 0, 0);
begin
  perform me.ok((select max(starts_at) from public.events where org_id = v_org) > now() + interval '20 days', 'reset moves the schedule back to today');
  perform me.ok((select org_id from public.profiles where id = '0de31a01-0000-4000-a000-000000000001') = v_org
                and exists (select 1 from public.staff_roles where profile_id = '0de31a01-0000-4000-a000-000000000001' and role = 'admin'),
                'demo admin login linked to its club');
  perform me.ok((select profile_id from public.coaches where id = public.demo_id(1, 2, 1)) = '0de31a01-0000-4000-a000-000000000002', 'demo coach login linked');
  perform me.ok(exists (select 1 from public.family_members where profile_id = '0de31a01-0000-4000-a000-000000000003'), 'demo parent login linked to a family');
end $$;

-- Idempotent: a second reset gives the same rows.
create table me.demo1 as select * from public.invoices where org_id = public.demo_id(1, 0, 0);
select public.demo_reset_org(public.demo_id(1, 0, 0)) is not null as reset_ok;
do $$
begin
  perform me.ok((select count(*) from me.demo1) = (select count(*) from public.invoices where org_id = public.demo_id(1, 0, 0))
                and not exists (select id, number, status from me.demo1 except select id, number, status from public.invoices where org_id = public.demo_id(1, 0, 0)),
                'second reset: same invoices (fixed ids, idempotent)');
end $$;

-- Parent sees only their family; coach only their programmes; cross-tenant denial.
do $$
declare v text; v_org uuid := public.demo_id(1, 0, 0);
begin
  v := me.run_as('0de31a01-0000-4000-a000-000000000003', 'select count(*)::text from public.athletes');
  perform me.ok(v = 'OK:2', 'demo parent sees only the two players of their family (' || v || ')');
  v := me.run_as('0de31a01-0000-4000-a000-000000000003', 'select count(*)::text from public.invoices');
  perform me.ok(v = 'OK:' || (select count(*) from public.invoices where family_id = public.demo_id(1, 7, 1) and status::text <> 'draft'),
                'demo parent sees only their family''s invoices (' || v || ')');
  v := me.run_as('0de31a01-0000-4000-a000-000000000002', $q$select count(*)::text from public.attendance_sessions$q$);
  perform me.ok(v <> 'OK:0' and v = 'OK:' || (select count(*) from public.attendance_sessions s
                  where s.org_id = v_org and s.coach_id = public.demo_id(1, 2, 1))
                and v <> 'OK:' || (select count(*) from public.attendance_sessions s where s.org_id = v_org),
                'demo coach sees only the registers of their own sessions, not the whole club (' || v || ')');
  v := me.run_as('0de31a01-0000-4000-a000-000000000001', $q$select count(*)::text from public.families where org_id = '00000000-0000-0000-0000-000000000001'$q$);
  perform me.ok(v = 'OK:0', 'demo admin cannot read a real club''s families');
  v := me.run_as('00000000-0000-0000-0000-0000000000f1', format('select count(*)::text from public.families where org_id = %L', v_org));
  perform me.ok(v = 'OK:0', 'a real club admin cannot read demo families');
  v := me.run_as('00000000-0000-0000-0000-0000000000f1', 'select count(*)::text from public.demo_logins');
  perform me.ok(v = 'OK:0', 'club admin cannot read demo_logins');
  v := me.run_as('0de31a01-0000-4000-a000-000000000001', 'select count(*)::text from public.demo_logins');
  perform me.ok(v = 'OK:0', 'demo admin cannot read demo_logins (platform table)');
  v := me.run_as('0de31a01-0000-4000-a000-000000000001', $q$insert into public.demo_logins (user_id, org_id, role) values ('00000000-0000-0000-0000-0000000000f4', '0de31000-0000-4000-a000-000000000000', 'parent') returning 'x'$q$);
  perform me.ok(v like 'ERR:%', 'demo admin cannot add a demo login (' || v || ')');
end $$;

-- ============================================================================
-- A. is_demo is platform-only
-- ============================================================================
do $$
declare v text;
begin
  v := me.run_as('00000000-0000-0000-0000-0000000000f1', $q$update public.organizations set is_demo = true where id = '00000000-0000-0000-0000-000000000001' returning id::text$q$);
  perform me.ok(v like 'ERR:%IS_DEMO_PLATFORM_ONLY%', 'club admin cannot flag their club as demo (' || v || ')');
  perform me.ok(not (select is_demo from public.organizations where id = '00000000-0000-0000-0000-000000000001'), 'real club still not demo');
  v := me.run_as('0de31a01-0000-4000-a000-000000000001', format('update public.organizations set is_demo = false where id = %L returning id::text', public.demo_id(1, 0, 0)));
  perform me.ok(v like 'ERR:%IS_DEMO_PLATFORM_ONLY%', 'demo club admin cannot clear is_demo (' || v || ')');
  v := me.run_as('0de31a01-0000-4000-a000-000000000001', format('update public.organizations set name = name where id = %L returning id::text', public.demo_id(1, 0, 0)));
  perform me.ok(v like 'OK:%', 'demo club admin can still edit other club fields');
  v := me.run_as('00000000-0000-0000-0000-0000000000f1', $q$select public.platform_demo_wipe('00000000-0000-0000-0000-000000000001')::text$q$);
  perform me.ok(v like 'ERR:%permission denied%', 'club admin cannot call the wipe (' || v || ')');
  v := me.run_as('0de31a01-0000-4000-a000-000000000001', format('select public.demo_reset_org(%L)::text', public.demo_id(1, 0, 0)));
  perform me.ok(v like 'ERR:%permission denied%', 'demo admin cannot call the reset (' || v || ')');
end $$;

-- ============================================================================
-- B. A reset never touches a non-demo org
-- ============================================================================
do $$
declare v_msg text;
begin
  begin
    perform public.platform_demo_wipe('00000000-0000-0000-0000-000000000001');
    perform me.ok(false, 'wipe refuses a non-demo org');
  exception when others then
    perform me.ok(sqlerrm like 'NOT_A_DEMO_ORG%', 'wipe refuses a non-demo org (' || sqlerrm || ')');
  end;
  begin
    perform public.demo_reset_org('00000000-0000-0000-0000-000000000001');
    perform me.ok(false, 'reset refuses a non-demo org');
  exception when others then
    perform me.ok(sqlerrm like 'NOT_A_DEMO_ORG%', 'reset refuses a non-demo org');
  end;
end $$;

-- The nightly route resets every demo org; do it for all four, twice.
select count(public.demo_reset_org(id)) from public.organizations where is_demo and public.is_reserved_demo_org_id(id);
select count(public.demo_reset_org(id)) from public.organizations where is_demo and public.is_reserved_demo_org_id(id);

do $$
declare v_diff int; v_list text;
begin
  select count(*), string_agg(d.side || ' ' || d.tbl || '/' || d.org || '=' || d.n, '; ') into v_diff, v_list from (
    (select 'before' as side, * from (select * from me.before except select * from me.snapshot()) x)
    union all
    (select 'after' as side, * from (select * from me.snapshot() except select * from me.before) y)) d;
  perform me.ok(v_diff = 0, 'row counts of every table for every non-demo org are unchanged after seed + resets ('
                || v_diff || ' differences' || coalesce(': ' || v_list, '') || ')');
  perform me.ok((select count(*) from me.before where org <> '<all>' and org <> '<all non-demo>') > 30, 'the comparison covered real data (' || (select count(*) from me.before) || ' table/org pairs)');
end $$;

-- Even a real club flagged as demo by mistake is never wiped: its id is outside the reserved range.
do $$
declare v_msg text;
begin
  update public.organizations set is_demo = true where id = '00000000-0000-0000-0000-000000000001';
  begin
    perform public.platform_demo_wipe('00000000-0000-0000-0000-000000000001');
    perform me.ok(false, 'wipe refuses an is_demo org outside the reserved id range');
  exception when others then
    get stacked diagnostics v_msg = message_text;
    perform me.ok(v_msg like 'NOT_A_DEMO_ORG%', 'wipe refuses an is_demo org outside the reserved id range');
  end;
  update public.organizations set is_demo = false where id = '00000000-0000-0000-0000-000000000001';
end $$;

-- ============================================================================
-- D. SQL guards: no dunning, no usage snapshot
-- ============================================================================
insert into public.dunning_settings (org_id, enabled, level1_days, level2_days, level3_days, collection_days)
values (public.demo_id(1, 0, 0), true, 7, 14, 50, 80);
do $$
declare r jsonb;
begin
  r := public.dunning_run(public.demo_id(1, 0, 0), current_date);
  perform me.ok((r->>'enabled')::boolean = false and (r->>'demo')::boolean
                and not exists (select 1 from public.dunning_notices where org_id = public.demo_id(1, 0, 0)),
                'demo club with reminders switched on and overdue invoices: no reminder, no fee');
  perform public.capture_all_usage_snapshots();
  perform me.ok(not exists (select 1 from public.usage_snapshots u join public.organizations o on o.id = u.org_id where o.is_demo)
                and exists (select 1 from public.usage_snapshots where org_id = '00000000-0000-0000-0000-000000000001'),
                'usage snapshots skip demo orgs (platform metrics)');
end $$;
