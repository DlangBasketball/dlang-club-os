-- ============================================================================
-- Sport packs + signup gate
-- (migrations 20250420108600_sport_packs.sql, 20250420108700_signup_gate.sql)
--
--   A. Catalogue: readable by anon and authenticated, never writable by them;
--      seeded packs are complete; basketball matches today's behaviour.
--   B. Org selection: same-org read, admin-only writes, other-org denied,
--      wrong role denied, anon denied; version pin + opt-in upgrade.
--   C. Terminology: basketball changes no platform term; football does.
--   D. Growth skill tags from the pack: identical to the previous hard-coded
--      basketball defaults.
--   E. Signup gate: closed by default; provision_tenant refuses public calls;
--      platform admins still provision (with packs); open state seeds packs.
--   F. Platform leads: service role only, rate limited, platform admins read.
--
-- Fixtures (seed.sql): org A …0001 (admin …f1, finance …f2, coach …f3,
-- guardian …f4). Org B …0002 (seed_tenants.sql). SYNTHETIC DATA ONLY.
-- ============================================================================
\set ON_ERROR_STOP on
set client_min_messages = notice;

create schema spk;
grant usage on schema spk to authenticated, anon, service_role;

create function spk.ok(p_cond boolean, p_msg text) returns void language plpgsql as $$
begin
  raise notice '%', case when coalesce(p_cond, false) then 'PASS — ' else 'FAIL — ' end || p_msg;
end $$;

-- Run p_sql as user p (null = anon). Returns 'OK:<first column>' or 'ERR:<message>'.
create function spk.run_as(p uuid, p_sql text) returns text language plpgsql as $$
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

-- Run p_sql as the service role (server-only code paths).
create function spk.run_service(p_sql text) returns text language plpgsql as $$
declare v_msg text; v_res text;
begin
  begin
    perform set_config('request.jwt.claim.sub', '', true);
    perform set_config('request.jwt.claim.role', 'service_role', true);
    execute 'set local role service_role';
    execute p_sql into v_res;
    execute 'reset role';
    perform set_config('request.jwt.claim.role', '', true);
    return 'OK:' || coalesce(v_res, '<null>');
  exception when others then
    get stacked diagnostics v_msg = message_text;
    execute 'reset role';
    perform set_config('request.jwt.claim.role', '', true);
    return 'ERR:' || coalesce(v_msg, 'error');
  end;
end $$;
grant execute on all functions in schema spk to authenticated, anon, service_role;

-- ---------------------------------------------------------------------------
-- Fixtures
-- ---------------------------------------------------------------------------
insert into auth.users (id, email) values
  ('b2000000-0000-0000-0000-0000000000c1', 'spk-admin-b@example.test'),
  ('e2000000-0000-0000-0000-000000000001', 'spk-ops@example.test'),
  ('e2000000-0000-0000-0000-000000000002', 'spk-founder@example.test'),
  ('e2000000-0000-0000-0000-000000000003', 'spk-founder-2@example.test');
update public.profiles set org_id = '10000000-0000-0000-0000-000000000002', full_name = 'Synthetic Admin B'
 where id = 'b2000000-0000-0000-0000-0000000000c1';
insert into public.staff_roles (org_id, profile_id, role) values
  ('10000000-0000-0000-0000-000000000002', 'b2000000-0000-0000-0000-0000000000c1', 'admin');
-- A platform operator who belongs to no club.
insert into public.platform_admins (profile_id) values ('e2000000-0000-0000-0000-000000000001');
-- The backfill may or may not have seen these orgs (seeds load after
-- migrations): pin a known state.
delete from public.org_sport_packs where org_id in ('00000000-0000-0000-0000-000000000001', '10000000-0000-0000-0000-000000000002');
insert into public.org_sport_packs (org_id, pack_code, pack_version, is_primary) values
  ('00000000-0000-0000-0000-000000000001', 'basketball', 1, true),
  ('10000000-0000-0000-0000-000000000002', 'football', 1, true);

-- ===========================================================================
-- A. Catalogue
-- ===========================================================================
do $$
declare v text;
  admin_a constant uuid := '00000000-0000-0000-0000-0000000000f1';
  guardian_a constant uuid := '00000000-0000-0000-0000-0000000000f4';
begin
  perform spk.ok((select count(*) from public.sport_packs where version = 1 and is_active) = 10, '10 packs seeded');
  perform spk.ok((select array_agg(code order by sort_order) from public.sport_packs)
                 = array['basketball','football','volleyball','handball','tennis','swimming','athletics','martial_arts','dance_gymnastics','multi_sport'],
                 'pack codes and order');
  v := spk.run_as(guardian_a, 'select count(*)::text from public.sport_packs');
  perform spk.ok(v = 'OK:10', 'authenticated (guardian) reads the catalogue (' || v || ')');
  v := spk.run_as(null, 'select count(*)::text from public.sport_pack_stats');
  perform spk.ok(v <> 'OK:0' and v like 'OK:%', 'anon reads the catalogue (' || v || ')');

  v := spk.run_as(admin_a, $q$insert into public.sport_packs (code, version, name_key, kind) values ('hack', 1, 'x', 'team') returning code$q$);
  perform spk.ok(v like 'ERR:%', 'club admin cannot insert a pack (' || v || ')');
  v := spk.run_as(admin_a, $q$update public.sport_packs set is_active = false where code = 'basketball' returning code$q$);
  perform spk.ok(v like 'ERR:%', 'club admin cannot update a pack (' || v || ')');
  v := spk.run_as(admin_a, $q$delete from public.sport_pack_stats returning key$q$);
  perform spk.ok(v like 'ERR:%', 'club admin cannot delete stat definitions (' || v || ')');
  v := spk.run_as(admin_a, $q$update public.sport_pack_terms set one_en = 'X' returning term_key$q$);
  perform spk.ok(v like 'ERR:%', 'club admin cannot change pack terminology (' || v || ')');
  v := spk.run_as(null, $q$insert into public.sport_pack_levels (pack_id, key, label_key) select id, 'x', 'x' from public.sport_packs limit 1 returning key$q$);
  perform spk.ok(v like 'ERR:%', 'anon cannot write the catalogue (' || v || ')');
  perform spk.ok((select bool_and(is_active) from public.sport_packs where code = 'basketball'), 'catalogue unchanged after denied writes');

  -- Completeness
  perform spk.ok(not exists (
      select 1 from public.sport_packs p
       where not exists (select 1 from public.sport_pack_stats s where s.pack_id = p.id)
          or (select count(*) from public.sport_pack_rubric_skills s where s.pack_id = p.id) < 6
          or not exists (select 1 from public.sport_pack_session_types s where s.pack_id = p.id and s.is_competition)
          or not exists (select 1 from public.sport_pack_season_phases s where s.pack_id = p.id)
          or not exists (select 1 from public.sport_pack_terms s where s.pack_id = p.id and s.term_key = 'competition')),
    'every pack has stats, >= 6 rubric skills, a competition session type, a season shape and a competition term');
  perform spk.ok(not exists (
      select 1 from (
        select labels from public.sport_pack_positions union all select labels from public.sport_pack_stats
        union all select labels from public.sport_pack_session_types union all select labels from public.sport_pack_rubric_skills
        union all select labels from public.sport_pack_season_phases union all select labels from public.sport_pack_events
        union all select labels from public.sport_pack_levels) x
       where coalesce(x.labels->>'en', '') = ''),
    'every child row has an English fallback label');
  perform spk.ok((select array_agg(pp.key order by pp.sort_order) from public.sport_pack_positions pp join public.sport_packs p on p.id = pp.pack_id where p.code = 'basketball')
                 = array['point_guard','shooting_guard','small_forward','power_forward','center'],
                 'basketball positions = POSITION_SUGGESTIONS (src/lib/participants/validation.ts)');
  perform spk.ok((select bool_and(not has_positions) and count(*) = 2 from public.sport_packs where code in ('tennis', 'swimming')),
                 'tennis and swimming: individual, no positions flag');
  perform spk.ok(not exists (select 1 from public.sport_pack_positions pp join public.sport_packs p on p.id = pp.pack_id where p.code in ('tennis', 'swimming')),
                 'tennis and swimming have no positions');
  perform spk.ok((select count(*) from public.sport_pack_events e join public.sport_packs p on p.id = e.pack_id where p.code = 'swimming' and e.measure = 'time') = 17,
                 'swimming: 17 timed events');
  perform spk.ok((select count(*) from public.sport_pack_levels l join public.sport_packs p on p.id = l.pack_id where p.code = 'martial_arts') = 7,
                 'martial arts: 7 belts');
  perform spk.ok((select result_format from public.sport_packs where code = 'tennis') = 'sets', 'tennis results are sets');
end $$;

-- ===========================================================================
-- B. Org selection
-- ===========================================================================
do $$
declare v text;
  org_a constant uuid := '00000000-0000-0000-0000-000000000001';
  org_b constant uuid := '10000000-0000-0000-0000-000000000002';
  admin_a constant uuid := '00000000-0000-0000-0000-0000000000f1';
  finance_a constant uuid := '00000000-0000-0000-0000-0000000000f2';
  coach_a constant uuid := '00000000-0000-0000-0000-0000000000f3';
  guardian_a constant uuid := '00000000-0000-0000-0000-0000000000f4';
  admin_b constant uuid := 'b2000000-0000-0000-0000-0000000000c1';
begin
  v := spk.run_as(admin_a, 'select string_agg(pack_code, '','') from public.org_sport_packs');
  perform spk.ok(v = 'OK:basketball', 'same org: admin A sees only its own selection (' || v || ')');
  v := spk.run_as(admin_b, 'select string_agg(pack_code, '','') from public.org_sport_packs');
  perform spk.ok(v = 'OK:football', 'same org: admin B sees only its own selection (' || v || ')');
  v := spk.run_as(guardian_a, 'select count(*)::text from public.org_sport_packs');
  perform spk.ok(v = 'OK:1', 'guardian reads the own org selection (shell terminology)');

  v := spk.run_as(admin_a, $q$select public.set_org_sport_packs(array['basketball','volleyball','swimming'], 'basketball')->>'primary'$q$);
  perform spk.ok(v = 'OK:basketball', 'admin sets 3 packs (' || v || ')');
  perform spk.ok((select count(*) from public.org_sport_packs where org_id = org_a) = 3, 'org A now has 3 packs');
  perform spk.ok((select count(*) from public.org_sport_packs where org_id = org_a and is_primary) = 1, 'exactly one primary');
  v := spk.run_as(admin_a, $q$select public.set_org_sport_packs(array['basketball','volleyball'], 'volleyball')->>'primary'$q$);
  perform spk.ok(v = 'OK:volleyball' and (select pack_code from public.org_sport_packs where org_id = org_a and is_primary) = 'volleyball'
                 and (select count(*) from public.org_sport_packs where org_id = org_a) = 2, 'admin removes a pack and changes the primary');
  v := spk.run_as(admin_a, $q$select public.set_org_sport_packs(array['basketball','volleyball'], 'basketball')->>'primary'$q$);
  perform spk.ok(v = 'OK:basketball', 'primary back to basketball');
  v := spk.run_as(admin_a, $q$select public.set_org_sport_packs(array['curling'], null)::text$q$);
  perform spk.ok(v like '%UNKNOWN_SPORT_PACK%', 'unknown pack refused (' || v || ')');
  v := spk.run_as(admin_a, $q$select public.set_org_sport_packs(array['basketball'], 'tennis')::text$q$);
  perform spk.ok(v like '%INVALID_PRIMARY_PACK%', 'primary must be selected (' || v || ')');
  v := spk.run_as(admin_a, $q$select public.set_org_sport_packs(array[]::text[], null)::text$q$);
  perform spk.ok(v like '%INVALID_SPORT_PACKS%', 'at least one pack (' || v || ')');

  -- Cross-tenant denial
  v := spk.run_as(admin_a, format($q$insert into public.org_sport_packs (org_id, pack_code, pack_version) values (%L, 'tennis', 1) returning id::text$q$, org_b));
  perform spk.ok(v like 'ERR:%', 'other org: admin A cannot insert into org B (' || v || ')');
  v := spk.run_as(admin_a, format($q$update public.org_sport_packs set is_primary = false where org_id = %L returning id::text$q$, org_b));
  perform spk.ok(v = 'OK:<null>', 'other org: admin A updates no org B row (' || v || ')');
  v := spk.run_as(admin_a, format($q$delete from public.org_sport_packs where org_id = %L returning id::text$q$, org_b));
  perform spk.ok(v = 'OK:<null>', 'other org: admin A deletes no org B row');
  perform spk.ok((select pack_code from public.org_sport_packs where org_id = org_b and is_primary) = 'football', 'org B selection intact');
  v := spk.run_as(admin_b, 'select public.set_org_sport_packs(array[''handball''], null)->>''org_id''');
  perform spk.ok(v = 'OK:' || org_b::text, 'set_org_sport_packs works on the caller''s org only (' || v || ')');
  perform spk.ok((select count(*) from public.org_sport_packs where org_id = org_a) = 2, 'org A untouched by org B admin');
  v := spk.run_as(admin_b, 'select public.set_org_sport_packs(array[''football''], null)->>''primary''');

  -- Wrong role
  v := spk.run_as(coach_a, $q$select public.set_org_sport_packs(array['tennis'], null)::text$q$);
  perform spk.ok(v like '%NOT_AUTHORIZED%', 'wrong role: coach cannot change packs (' || v || ')');
  v := spk.run_as(finance_a, format($q$insert into public.org_sport_packs (org_id, pack_code, pack_version) values (%L, 'tennis', 1) returning id::text$q$, org_a));
  perform spk.ok(v like 'ERR:%', 'wrong role: finance cannot insert (' || v || ')');
  v := spk.run_as(guardian_a, format($q$delete from public.org_sport_packs where org_id = %L returning id::text$q$, org_a));
  perform spk.ok(v = 'OK:<null>', 'wrong role: guardian deletes nothing');
  v := spk.run_as(coach_a, format($q$update public.org_sport_packs set is_primary = false where org_id = %L returning id::text$q$, org_a));
  perform spk.ok(v = 'OK:<null>', 'wrong role: coach updates nothing');
  perform spk.ok((select count(*) from public.org_sport_packs where org_id = org_a) = 2, 'org A selection intact after denied writes');

  -- Anon
  v := spk.run_as(null, 'select count(*)::text from public.org_sport_packs');
  perform spk.ok(v like 'ERR:%', 'anon cannot read org selections (' || v || ')');
  v := spk.run_as(null, format($q$insert into public.org_sport_packs (org_id, pack_code, pack_version) values (%L, 'tennis', 1) returning id::text$q$, org_a));
  perform spk.ok(v like 'ERR:%', 'anon cannot write org selections');
  v := spk.run_as(null, $q$select public.set_org_sport_packs(array['tennis'], null)::text$q$);
  perform spk.ok(v like 'ERR:%', 'anon cannot call set_org_sport_packs');

  -- Version pin + opt-in upgrade
  insert into public.sport_packs (code, version, name_key, kind, result_format, has_positions, sort_order)
  values ('basketball', 2, 'sportPacks.packs.basketball.name', 'team', 'score', true, 10);
  perform spk.ok((select pack_version from public.org_sport_packs where org_id = org_a and pack_code = 'basketball') = 1,
                 'a new version does not move existing pins');
  v := spk.run_as(admin_a, $q$select public.set_org_sport_packs(array['basketball','volleyball','tennis'], 'basketball')->>'primary'$q$);
  perform spk.ok((select pack_version from public.org_sport_packs where org_id = org_a and pack_code = 'basketball') = 1,
                 'saving the selection keeps the pinned version');
  v := spk.run_as(coach_a, $q$select public.upgrade_org_sport_pack('basketball')::text$q$);
  perform spk.ok(v like '%NOT_AUTHORIZED%', 'coach cannot upgrade');
  v := spk.run_as(admin_a, $q$select public.upgrade_org_sport_pack('basketball')::text$q$);
  perform spk.ok(v = 'OK:2' and (select pack_version from public.org_sport_packs where org_id = org_a and pack_code = 'basketball') = 2,
                 'admin opts in to v2 (' || v || ')');
  perform spk.ok((select pack_version from public.org_sport_packs where org_id = org_b and pack_code = 'football') = 1, 'other org pins untouched');
  update public.sport_packs set is_active = false where code = 'basketball' and version = 2;
  perform spk.ok((select pack_version from public.org_sport_packs where org_id = org_a and pack_code = 'basketball') = 2,
                 'retiring a version keeps existing pins');
  begin
    insert into public.org_sport_packs (org_id, pack_code, pack_version) values (org_b, 'basketball', 2);
    perform spk.ok(false, 'new pin on an inactive version refused');
  exception when others then
    perform spk.ok(sqlerrm = 'SPORT_PACK_INACTIVE', 'new pin on an inactive version refused');
  end;
  -- Back to v1 for the following sections.
  update public.org_sport_packs set pack_version = 1 where org_id = org_a and pack_code = 'basketball';
end $$;

-- ===========================================================================
-- C. Terminology
-- ===========================================================================
do $$
declare j jsonb;
begin
  j := public.get_public_sport_pack('00000000-0000-0000-0000-000000000001');
  perform spk.ok(j->>'code' = 'basketball', 'org A primary pack = basketball');
  perform spk.ok(not (j->'terms' ?| array['organization','athlete','coach','program','session','season','family','guardian']),
                 'basketball changes no platform term (DLang output identical)');
  perform spk.ok(j->'terms'->'competition'->>'one' = 'Game' and j->'terms'->'group'->>'one' = 'Team', 'basketball: game / team');
  j := public.get_public_sport_pack('10000000-0000-0000-0000-000000000002');
  perform spk.ok(j->'terms'->'athlete'->>'one' = 'Player' and j->'terms'->'competition'->>'word' = 'match', 'football: player / match');
  perform spk.ok(spk.run_as(null, $q$select public.get_public_sport_pack('10000000-0000-0000-0000-000000000002')->>'code'$q$) = 'OK:football',
                 'anon can resolve the public pack (tenant shell)');
  perform spk.ok(public.get_public_sport_pack(gen_random_uuid()) is null, 'unknown org: null');
end $$;

-- ===========================================================================
-- D. Growth skill tags from the pack
-- ===========================================================================
do $$
declare v text;
begin
  delete from public.skill_tags where org_id = '00000000-0000-0000-0000-000000000001';
  v := spk.run_as('00000000-0000-0000-0000-0000000000f1', 'select public.growth_install_default_tags()::text');
  perform spk.ok(v = 'OK:12', 'basketball installs 12 tags (' || v || ')');
  perform spk.ok((select string_agg(code || ':' || category || ':' || sort_order, ',' order by sort_order)
                    from public.skill_tags where org_id = '00000000-0000-0000-0000-000000000001')
     = 'dribbling:offense:1,finishing:offense:2,shooting:offense:3,passing:offense:4,on_ball_defense:defense:5,help_defense:defense:6,'
       'rebounding:defense:7,transition_defense:defense:8,effort:iq_mindset:9,communication:iq_mindset:10,spacing:iq_mindset:11,composure:iq_mindset:12',
     'tags identical to the previous hard-coded defaults');
  v := spk.run_as('00000000-0000-0000-0000-0000000000f3', 'select public.growth_install_default_tags()::text');
  perform spk.ok(v like 'ERR:%NOT_AUTHORIZED%', 'coach cannot install tags');
end $$;

-- ===========================================================================
-- E. Signup gate
-- ===========================================================================
do $$
declare v text; v_org uuid;
  ops constant uuid := 'e2000000-0000-0000-0000-000000000001';
  founder constant uuid := 'e2000000-0000-0000-0000-000000000002';
  founder2 constant uuid := 'e2000000-0000-0000-0000-000000000003';
  admin_a constant uuid := '00000000-0000-0000-0000-0000000000f1';
begin
  perform spk.ok(spk.run_as(null, 'select public.public_signup_enabled()::text') = 'OK:false', 'signup closed by default (anon can ask)');
  v := spk.run_as(founder, $q$select public.provision_tenant('Synthetic Club', 'zz-spk-club', 'basketball', 'CH', 'CHF')::text$q$);
  perform spk.ok(v like '%SIGNUP_CLOSED%', 'public provision refused while closed (' || v || ')');
  v := spk.run_as(null, $q$select public.provision_tenant('Synthetic Club', 'zz-spk-club', 'basketball', 'CH', 'CHF')::text$q$);
  perform spk.ok(v like 'ERR:%', 'anon provision refused');
  perform spk.ok(not exists (select 1 from public.organizations where slug = 'zz-spk-club'), 'no org created');

  -- Settings: platform admins only
  v := spk.run_as(null, 'select count(*)::text from public.platform_settings');
  perform spk.ok(v like 'ERR:%', 'anon cannot read platform settings');
  v := spk.run_as(admin_a, 'select count(*)::text from public.platform_settings');
  perform spk.ok(v = 'OK:0', 'club admin sees no platform settings');
  v := spk.run_as(admin_a, $q$update public.platform_settings set value = 'true'::jsonb returning key$q$);
  perform spk.ok(v = 'OK:<null>' and not public.public_signup_enabled(), 'club admin cannot open signup');
  v := spk.run_as(ops, $q$select count(*)::text from public.platform_settings where key = 'public_signup_enabled'$q$);
  perform spk.ok(v = 'OK:1', 'platform admin reads settings');

  -- Platform admin can provision while closed, with packs
  v := spk.run_as(ops, $q$select public.provision_tenant('Synthetic Swim Club', 'zz-spk-swim', 'swimming', 'CH', 'CHF', 'fr', null, 'club', array['swimming','multi_sport'])->>'org_id'$q$);
  perform spk.ok(v like 'OK:%' and v <> 'OK:<null>', 'platform admin provisions while closed (' || v || ')');
  v_org := substr(v, 4)::uuid;
  perform spk.ok((select string_agg(pack_code || ':' || is_primary, ',' order by is_primary desc, pack_code) from public.org_sport_packs where org_id = v_org)
                 = 'swimming:true,multi_sport:false', 'chosen packs seeded, first is primary');
  perform spk.ok((select bool_and(pack_version = 1) from public.org_sport_packs where org_id = v_org), 'packs pinned to the latest active version');

  -- Open signup (platform admin), audited
  v := spk.run_as(ops, $q$update public.platform_settings set value = 'true'::jsonb where key = 'public_signup_enabled' returning key$q$);
  perform spk.ok(public.public_signup_enabled(), 'platform admin opens signup');
  perform spk.ok(exists (select 1 from public.platform_audit_log where action = 'platform_setting.update' and actor_id = ops), 'change audited');

  v := spk.run_as(founder, $q$select public.provision_tenant('Synthetic Volley', 'zz-spk-volley', 'volleyball', 'CH', 'CHF', 'de', null, 'club', array['curling'])::text$q$);
  perform spk.ok(v like '%INVALID_SPORT_PACK%', 'unknown pack refused at signup (' || v || ')');
  v := spk.run_as(founder, $q$select public.provision_tenant('Synthetic Volley', 'zz-spk-volley', 'volleyball', 'CH', 'CHF')->>'org_id'$q$);
  perform spk.ok(v like 'OK:%' and v <> 'OK:<null>', 'open: public provision works (' || v || ')');
  v_org := substr(v, 4)::uuid;
  perform spk.ok((select pack_code from public.org_sport_packs where org_id = v_org and is_primary) = 'volleyball', 'no packs given: pack from the sport');
  v := spk.run_as(founder, 'select count(*)::text from public.org_sport_packs');
  perform spk.ok(v = 'OK:1', 'new club admin sees only its own pack');
  v := spk.run_as(founder2, $q$select public.provision_tenant('Synthetic Ice', 'zz-spk-ice', 'ice_hockey', 'CH', 'CHF')->>'org_id'$q$);
  v_org := substr(v, 4)::uuid;
  perform spk.ok(v like 'OK:%' and not exists (select 1 from public.org_sport_packs where org_id = v_org), 'sport without a pack: no pack, default terms');

  update public.platform_settings set value = 'false'::jsonb where key = 'public_signup_enabled';
end $$;

-- ===========================================================================
-- F. Platform leads
-- ===========================================================================
do $$
declare v text; i int;
  ops constant uuid := 'e2000000-0000-0000-0000-000000000001';
  admin_a constant uuid := '00000000-0000-0000-0000-0000000000f1';
begin
  v := spk.run_as(admin_a, $q$select public.platform_lead_submit('Synthetic Lead', 'lead@example.test', 'Synthetic FC', true)::text$q$);
  perform spk.ok(v like 'ERR:%', 'authenticated user cannot call platform_lead_submit (' || v || ')');
  v := spk.run_as(null, $q$select public.platform_lead_submit('Synthetic Lead', 'lead@example.test', 'Synthetic FC', true)::text$q$);
  perform spk.ok(v like 'ERR:%', 'anon cannot call platform_lead_submit');
  v := spk.run_as(null, $q$insert into public.platform_leads (name, email, organization, consent_contact) values ('a', 'a@example.test', 'b', true) returning id::text$q$);
  perform spk.ok(v like 'ERR:%', 'anon cannot insert leads directly');
  v := spk.run_service($q$select public.platform_lead_submit('Synthetic Lead', 'lead@example.test', 'Synthetic FC', false)::text$q$);
  perform spk.ok(v like '%CONSENT_REQUIRED%', 'consent required');
  for i in 1..3 loop
    v := spk.run_service($q$select public.platform_lead_submit('Synthetic Lead', 'Lead@Example.test', 'Synthetic FC', true, null, 'Coach', 'handball', 'CH', '75_180', 'Demo please', 'fr', '/signup', 'hash-1')::text$q$);
    perform spk.ok(v like 'OK:%' and v <> 'OK:<null>', 'service role stores lead ' || i);
  end loop;
  v := spk.run_service($q$select public.platform_lead_submit('Synthetic Lead', 'lead@example.test', 'Synthetic FC', true, p_ip_hash => 'hash-1')::text$q$);
  perform spk.ok(v like '%RATE_LIMITED%', '4th lead from the same IP hash in 10 minutes refused (' || v || ')');
  v := spk.run_service($q$select public.platform_lead_submit('Other Lead', 'other@example.test', 'Other FC', true, p_ip_hash => 'hash-2')::text$q$);
  perform spk.ok(v like 'OK:%', 'another IP still accepted');
  perform spk.ok((select email from public.platform_leads where ip_hash = 'hash-1' limit 1) = 'lead@example.test', 'email normalised');
  v := spk.run_as(null, 'select count(*)::text from public.platform_leads');
  perform spk.ok(v like 'ERR:%', 'anon cannot read leads');
  v := spk.run_as(admin_a, 'select count(*)::text from public.platform_leads');
  perform spk.ok(v = 'OK:0', 'club admin sees no platform leads');
  v := spk.run_as(ops, 'select count(*)::text from public.platform_leads');
  perform spk.ok(v = 'OK:4', 'platform admin reads leads (' || v || ')');
end $$;
