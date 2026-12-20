-- ============================================================================
-- Public entry hardening suite
-- (migration 20250420107900_public_entry_hardening.sql; audit 2026-12-20
--  SEC-01, SEC-02, PAY-03)
--
--   1. Grants: anon / authenticated cannot execute register_public or the new
--      helpers; no SECURITY DEFINER trigger function is anon-executable.
--   2. register_public, anonymous path:
--      a. the e-mail of a family with a sign-in -> SIGN_IN_REQUIRED, the
--         family's contact fields, children and invoices are unchanged;
--      b. the e-mail of an unclaimed guest family -> attached, contact fields
--         unchanged;
--      c. re-submitting the same child -> ALREADY_REGISTERED, no duplicate
--         athlete / registration / invoice; another programme reuses the child.
--   3. register_camp (public): same three rules.
--   4. register_camp_basket (public): same three rules.
--   5. Cross-tenant: an e-mail known in another club neither matches nor
--      changes that club's family.
--
-- Fixtures: seed.sql org A …0001; org B 10000000-…0002 (seed_tenants.sql).
-- SYNTHETIC DATA ONLY. Every assertion prints PASS/FAIL.
-- ============================================================================
\set ON_ERROR_STOP on
set client_min_messages = notice;

create schema ph;
grant usage on schema ph to authenticated, anon, service_role;
create table ph.ctx (k text primary key, v text);
grant all on ph.ctx to authenticated, anon, service_role;

create function ph.ok(p_cond boolean, p_msg text) returns void language plpgsql as $$
begin
  raise notice '%', case when coalesce(p_cond, false) then 'PASS — ' else 'FAIL — ' end || p_msg;
end $$;
create function ph.put(p_k text, p_v text) returns void language sql as $$
  insert into ph.ctx (k, v) values (p_k, p_v) on conflict (k) do update set v = excluded.v;
$$;
create function ph.get(p_k text) returns uuid language sql stable as $$ select v::uuid from ph.ctx where k = p_k $$;
create function ph.txt(p_k text) returns text language sql stable as $$ select v from ph.ctx where k = p_k $$;
-- Run p_sql as 'anon', 'authenticated' (p_user) or 'svc' (service role): 'OK:<result>' / 'ERR:<message>|<detail>'.
create function ph.run(p_role text, p_sql text, p_user uuid default null) returns text language plpgsql as $$
declare v_msg text; v_det text; v_res text;
begin
  begin
    perform set_config('request.jwt.claim.sub', coalesce(p_user::text, ''), true);
    if p_role = 'svc' then execute 'set local role service_role';
    elsif p_role = 'anon' then execute 'set local role anon';
    else execute 'set local role authenticated'; end if;
    execute p_sql into v_res;
    execute 'reset role';
    perform set_config('request.jwt.claim.sub', '', true);
    return 'OK:' || coalesce(v_res, '<null>');
  exception when others then
    get stacked diagnostics v_msg = message_text, v_det = pg_exception_detail;
    execute 'reset role';
    perform set_config('request.jwt.claim.sub', '', true);
    return 'ERR:' || coalesce(v_msg, 'error') || '|' || coalesce(v_det, '');
  end;
end $$;
create function ph.j(p_res text) returns jsonb language sql immutable as $$
  select case when p_res like 'OK:%' and p_res <> 'OK:<null>' then substr(p_res, 4)::jsonb end
$$;
-- Contact fields of a family as one comparable string.
create function ph.contact(p_family uuid) returns text language sql stable as $$
  select concat_ws('|', name, phone, address, contact_name, contact_email::text, membership_status) from public.families where id = p_family
$$;
grant execute on all functions in schema ph to authenticated, anon, service_role;

-- Fixtures ---------------------------------------------------------------------
select ph.put('ORGA', '00000000-0000-0000-0000-000000000001');
select ph.put('ORGB', '10000000-0000-0000-0000-000000000002');
select ph.put('start', (current_date + 30)::text);
select ph.put('dob', (current_date - interval '10 years')::date::text);

-- A parent with a login in org A, guardian of the "claimed" family.
insert into auth.users (id, email, email_confirmed_at, raw_user_meta_data) values
  ('00000000-0000-0000-0000-0000000f70a1', 'ph-claimed@example.test', now(), '{"full_name":"Synthetic Claimed"}');
update public.profiles set org_id = '00000000-0000-0000-0000-000000000001' where id = '00000000-0000-0000-0000-0000000f70a1';

insert into public.families (id, org_id, name, address, phone, contact_name, contact_email, membership_status) values
  ('00000000-0000-0000-0000-0000000f7061', '00000000-0000-0000-0000-000000000001', 'Synthetic Claimed Family',
   'Synthetic street 1', '+41 00 000 01 01', 'Claimed Parent', 'ph-claimed@example.test', 'member'),
  ('00000000-0000-0000-0000-0000000f7062', '00000000-0000-0000-0000-000000000001', 'Synthetic Guest Family',
   'Synthetic street 2', '+41 00 000 02 02', 'Guest Parent', 'ph-guest@example.test', 'guest'),
  -- org B: a family with the same guest e-mail, and one that is claimed in B only
  ('10000000-0000-0000-0000-0000000f7063', '10000000-0000-0000-0000-000000000002', 'Synthetic B Family',
   'Synthetic street 3', '+41 00 000 03 03', 'B Parent', 'ph-guest@example.test', 'guest');
insert into public.family_members (family_id, profile_id, relation, is_primary) values
  ('00000000-0000-0000-0000-0000000f7061', '00000000-0000-0000-0000-0000000f70a1', 'guardian', true);

insert into public.programs (id, org_id, slug, name, kind, price_chf, is_public, is_active, status, currency, requires_club_approval) values
  ('00000000-0000-0000-0000-0000000f7051', '00000000-0000-0000-0000-000000000001', 'ph-tour-1', 'Synthetic PH Tournament 1', 'tournament', 50, true, true, 'published', 'CHF', false),
  ('00000000-0000-0000-0000-0000000f7052', '00000000-0000-0000-0000-000000000001', 'ph-tour-2', 'Synthetic PH Tournament 2', 'tournament', 40, true, true, 'published', 'CHF', false),
  ('10000000-0000-0000-0000-0000000f7053', '10000000-0000-0000-0000-000000000002', 'ph-tour-b', 'Synthetic PH Tournament B', 'tournament', 30, true, true, 'published', 'CHF', false);

-- A public camp of org A: one week, one age group, a one-day option.
do $$
declare s date := ph.txt('start')::date;
begin
  insert into public.programs (id, org_id, slug, name, kind, price_chf, is_public, is_active, status, currency)
  values ('00000000-0000-0000-0000-0000000f7041', '00000000-0000-0000-0000-000000000001', 'ph-camp', 'Synthetic PH Camp',
          'camp', 0, true, true, 'published', 'CHF');
  insert into public.camp_editions (id, org_id, program_id, name, starts_on, ends_on, capacity, status) values
    ('00000000-0000-0000-0000-0000000f70e1', '00000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-0000000f7041', 'W1', s, s + 4, null, 'published');
  insert into public.camp_age_groups (id, org_id, program_id, label, min_age, max_age) values
    ('00000000-0000-0000-0000-0000000f70a0', '00000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-0000000f7041', '6-14', 6, 14);
  insert into public.camp_price_options (id, org_id, program_id, edition_id, label, days_count, includes_lunch, price) values
    ('00000000-0000-0000-0000-0000000f70c1', '00000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-0000000f7041', null, 'One day', 1, false, 80);
end $$;

-- Payload builders.
create function ph.reg(p_program uuid, p_email text, p_first text default 'Kid', p_last text default 'Synthetic') returns jsonb
language sql stable as $$
  select jsonb_build_object(
    'program_id', p_program,
    'parent', jsonb_build_object('name', 'Attacker Name', 'email', p_email, 'phone', '+41 00 000 99 99',
                                 'address', 'Attacker street 9', 'emergency_name', 'Synthetic Contact', 'emergency_phone', '+41 00 000 99 98'),
    'children', jsonb_build_array(jsonb_build_object('first_name', p_first, 'last_name', p_last, 'dob', ph.txt('dob'))),
    'consents', '[]'::jsonb, 'ip', '203.0.113.9')
$$;
create function ph.camp(p_email text, p_first text default 'Camper') returns jsonb language sql stable as $$
  select jsonb_build_object(
    'mode', 'public', 'program_id', '00000000-0000-0000-0000-0000000f7041', 'edition_id', '00000000-0000-0000-0000-0000000f70e1',
    'parent', jsonb_build_object('name', 'Attacker Name', 'email', p_email, 'phone', '+41 00 000 99 99', 'address', 'Attacker street 9'),
    'children', jsonb_build_array(jsonb_build_object(
      'first_name', p_first, 'last_name', 'Synthetic', 'dob', ph.txt('dob'),
      'age_group_id', '00000000-0000-0000-0000-0000000f70a0', 'price_option_id', '00000000-0000-0000-0000-0000000f70c1',
      'days', jsonb_build_array(ph.txt('start')), 'list_amount', 80, 'discounts', '[]'::jsonb)),
    'consents', '[]'::jsonb)
$$;
create function ph.basket(p_email text, p_first text default 'Basketer') returns jsonb language sql stable as $$
  select jsonb_build_object(
    'org_id', '00000000-0000-0000-0000-000000000001', 'mode', 'public',
    'parent', jsonb_build_object('name', 'Attacker Name', 'email', p_email, 'phone', '+41 00 000 99 99', 'address', 'Attacker street 9'),
    'children', jsonb_build_array(jsonb_build_object('ref', 'g1', 'first_name', p_first, 'last_name', 'Synthetic', 'dob', ph.txt('dob'))),
    'lines', jsonb_build_array(jsonb_build_object(
      'key', 'l00', 'child_ref', 'g1', 'program_id', '00000000-0000-0000-0000-0000000f7041',
      'edition_id', '00000000-0000-0000-0000-0000000f70e1', 'age_group_id', '00000000-0000-0000-0000-0000000f70a0',
      'price_option_id', '00000000-0000-0000-0000-0000000f70c1', 'days', jsonb_build_array(ph.txt('start')),
      'list_amount', 80, 'discounts', '[]'::jsonb)),
    'consents', '[]'::jsonb)
$$;
grant execute on all functions in schema ph to authenticated, anon, service_role;

select ph.put('CLAIMED_BEFORE', ph.contact('00000000-0000-0000-0000-0000000f7061'));
select ph.put('GUEST_BEFORE', ph.contact('00000000-0000-0000-0000-0000000f7062'));
select ph.put('B_BEFORE', ph.contact('10000000-0000-0000-0000-0000000f7063'));

-- ===========================================================================
-- 1. Grants (SEC-02)
-- ===========================================================================
do $$
declare r text; n int;
begin
  perform ph.ok(not has_function_privilege('anon', 'public.register_public(jsonb)', 'execute'), 'grants: anon has no EXECUTE on register_public');
  perform ph.ok(not has_function_privilege('authenticated', 'public.register_public(jsonb)', 'execute'), 'grants: authenticated has no EXECUTE on register_public');
  perform ph.ok(has_function_privilege('service_role', 'public.register_public(jsonb)', 'execute'), 'grants: service_role keeps EXECUTE on register_public');
  perform ph.ok(not has_function_privilege('anon', 'public.pe_public_family(uuid,jsonb,text,text)', 'execute')
                and not has_function_privilege('authenticated', 'public.pe_public_family(uuid,jsonb,text,text)', 'execute')
                and not has_function_privilege('anon', 'public.pe_match_athlete(uuid,uuid,jsonb)', 'execute')
                and not has_function_privilege('authenticated', 'public.pe_match_athlete(uuid,uuid,jsonb)', 'execute'),
                'grants: helpers are not executable by anon / authenticated');
  r := ph.run('anon', format('select public.register_public(%L)::text', ph.reg('00000000-0000-0000-0000-0000000f7051', 'ph-anon-direct@example.test')));
  perform ph.ok(r like 'ERR:%permission denied%', 'anon: direct RPC call to register_public refused (' || left(r, 80) || ')');
  r := ph.run('auth', format('select public.register_public(%L)::text', ph.reg('00000000-0000-0000-0000-0000000f7051', 'ph-claimed@example.test')),
              '00000000-0000-0000-0000-0000000f70a1');
  perform ph.ok(r like 'ERR:%permission denied%', 'authenticated: direct RPC call to register_public refused (' || left(r, 80) || ')');
  perform ph.ok(not exists (select 1 from public.families where contact_email = 'ph-anon-direct@example.test'), 'anon: nothing written');
  select count(*) into n
    from pg_proc p join pg_namespace s on s.oid = p.pronamespace
   where s.nspname = 'public' and p.prosecdef and p.prorettype = 'trigger'::regtype
     and has_function_privilege('anon', p.oid, 'execute');
  perform ph.ok(n = 0, 'grants: no SECURITY DEFINER trigger function is anon-executable (' || n || ')');
end $$;

-- ===========================================================================
-- 2. register_public (service role = the public form's server action)
-- ===========================================================================
do $$
declare r text; v jsonb; n_inv int; n_ath int; v_ath uuid;
begin
  -- a. claimed family: refused, untouched
  select count(*) into n_inv from public.invoices where family_id = '00000000-0000-0000-0000-0000000f7061';
  select count(*) into n_ath from public.athletes where family_id = '00000000-0000-0000-0000-0000000f7061';
  r := ph.run('svc', format('select public.register_public(%L)::text', ph.reg('00000000-0000-0000-0000-0000000f7051', 'ph-claimed@example.test')));
  perform ph.ok(r like 'ERR:SIGN_IN_REQUIRED%', 'register_public: e-mail of a family with a sign-in -> SIGN_IN_REQUIRED (' || left(r, 60) || ')');
  r := ph.run('svc', format('select public.register_public(%L)::text', ph.reg('00000000-0000-0000-0000-0000000f7051', '  PH-Claimed@Example.test ')));
  perform ph.ok(r like 'ERR:SIGN_IN_REQUIRED%', 'register_public: e-mail match is case-insensitive / trimmed (' || left(r, 60) || ')');
  perform ph.ok(ph.contact('00000000-0000-0000-0000-0000000f7061') = ph.txt('CLAIMED_BEFORE'),
                'register_public: claimed family phone / address / contact name unchanged');
  perform ph.ok((select count(*) from public.athletes where family_id = '00000000-0000-0000-0000-0000000f7061') = n_ath
                and (select count(*) from public.invoices where family_id = '00000000-0000-0000-0000-0000000f7061') = n_inv,
                'register_public: no child and no invoice added to the claimed family');

  -- b. unclaimed guest family: attached, contact fields untouched
  r := ph.run('svc', format('select public.register_public(%L)::text', ph.reg('00000000-0000-0000-0000-0000000f7051', 'ph-guest@example.test')));
  v := ph.j(r);
  perform ph.ok((v->>'family_id')::uuid = '00000000-0000-0000-0000-0000000f7062', 'register_public: unclaimed guest family reused (' || left(r, 60) || ')');
  perform ph.ok(ph.contact('00000000-0000-0000-0000-0000000f7062') = ph.txt('GUEST_BEFORE'),
                'register_public: guest family contact fields NOT overwritten by the anonymous payload');
  v_ath := (v->'athlete_ids'->>0)::uuid;
  select count(*) into n_inv from public.invoices where family_id = '00000000-0000-0000-0000-0000000f7062';

  -- c. resubmission: no duplicate
  r := ph.run('svc', format('select public.register_public(%L)::text', ph.reg('00000000-0000-0000-0000-0000000f7051', 'ph-guest@example.test', ' kid ', 'SYNTHETIC')));
  perform ph.ok(r like 'ERR:ALREADY_REGISTERED%', 'register_public: same child, same programme again -> ALREADY_REGISTERED (' || left(r, 60) || ')');
  perform ph.ok((select count(*) from public.athletes where family_id = '00000000-0000-0000-0000-0000000f7062' and dob = ph.txt('dob')::date) = 1,
                'register_public: no duplicate athlete');
  perform ph.ok((select count(*) from public.registrations where athlete_id = v_ath and program_id = '00000000-0000-0000-0000-0000000f7051') = 1
                and (select count(*) from public.invoices where family_id = '00000000-0000-0000-0000-0000000f7062') = n_inv,
                'register_public: no duplicate registration or invoice');
  r := ph.run('svc', format('select public.register_public(%L)::text', ph.reg('00000000-0000-0000-0000-0000000f7052', 'ph-guest@example.test')));
  perform ph.ok((ph.j(r)->'athlete_ids'->>0)::uuid = v_ath, 'register_public: another programme reuses the same child (' || left(r, 60) || ')');
  perform ph.ok((select count(*) from public.athletes where family_id = '00000000-0000-0000-0000-0000000f7062') = 1, 'register_public: still one athlete');

  -- brand-new e-mail: new family as before (+ invitation)
  r := ph.run('svc', format('select public.register_public(%L)::text', ph.reg('00000000-0000-0000-0000-0000000f7051', 'ph-new@example.test')));
  perform ph.ok(ph.j(r)->>'family_id' is not null
                and (select contact_name from public.families where id = (ph.j(r)->>'family_id')::uuid) = 'Attacker Name'
                and exists (select 1 from public.invitations where email = 'ph-new@example.test' and status = 'pending'),
                'register_public: a new e-mail still creates a family + invitation');
end $$;

-- ===========================================================================
-- 3. register_camp (public mode)
-- ===========================================================================
do $$
declare r text; n_ath int; n_inv int;
begin
  r := ph.run('svc', format('select public.register_camp(%L)::text', ph.camp('ph-claimed@example.test')));
  perform ph.ok(r like 'ERR:SIGN_IN_REQUIRED%', 'register_camp: claimed family -> SIGN_IN_REQUIRED (' || left(r, 60) || ')');
  perform ph.ok(ph.contact('00000000-0000-0000-0000-0000000f7061') = ph.txt('CLAIMED_BEFORE'), 'register_camp: claimed family unchanged');
  r := ph.run('svc', format('select public.register_camp(%L)::text', ph.camp('ph-guest@example.test')));
  perform ph.ok((ph.j(r)->>'family_id')::uuid = '00000000-0000-0000-0000-0000000f7062', 'register_camp: guest family attach works (' || left(r, 60) || ')');
  perform ph.ok(ph.contact('00000000-0000-0000-0000-0000000f7062') = ph.txt('GUEST_BEFORE'), 'register_camp: guest contact fields unchanged');
  select count(*) into n_ath from public.athletes where family_id = '00000000-0000-0000-0000-0000000f7062';
  select count(*) into n_inv from public.invoices where family_id = '00000000-0000-0000-0000-0000000f7062';
  r := ph.run('svc', format('select public.register_camp(%L)::text', ph.camp('ph-guest@example.test', 'CAMPER ')));
  perform ph.ok(r like 'ERR:ALREADY_REGISTERED%', 'register_camp: resubmission -> ALREADY_REGISTERED (' || left(r, 60) || ')');
  perform ph.ok((select count(*) from public.athletes where family_id = '00000000-0000-0000-0000-0000000f7062') = n_ath
                and (select count(*) from public.invoices where family_id = '00000000-0000-0000-0000-0000000f7062') = n_inv,
                'register_camp: no duplicate athlete or invoice');
  r := ph.run('anon', format('select public.register_camp(%L)::text', ph.camp('ph-anon-camp@example.test')));
  perform ph.ok(r like 'ERR:%permission denied%', 'register_camp: anon refused');
end $$;

-- ===========================================================================
-- 4. register_camp_basket (public mode)
-- ===========================================================================
do $$
declare r text; n_ath int; n_inv int;
begin
  r := ph.run('svc', format('select public.register_camp_basket(%L)::text', ph.basket('ph-claimed@example.test')));
  perform ph.ok(r like 'ERR:SIGN_IN_REQUIRED%', 'basket: claimed family -> SIGN_IN_REQUIRED (' || left(r, 60) || ')');
  perform ph.ok(ph.contact('00000000-0000-0000-0000-0000000f7061') = ph.txt('CLAIMED_BEFORE'), 'basket: claimed family unchanged');
  r := ph.run('svc', format('select public.register_camp_basket(%L)::text', ph.basket('ph-guest@example.test')));
  perform ph.ok((ph.j(r)->>'family_id')::uuid = '00000000-0000-0000-0000-0000000f7062', 'basket: guest family attach works (' || left(r, 60) || ')');
  perform ph.ok(ph.contact('00000000-0000-0000-0000-0000000f7062') = ph.txt('GUEST_BEFORE'), 'basket: guest contact fields unchanged');
  select count(*) into n_ath from public.athletes where family_id = '00000000-0000-0000-0000-0000000f7062';
  select count(*) into n_inv from public.invoices where family_id = '00000000-0000-0000-0000-0000000f7062';
  r := ph.run('svc', format('select public.register_camp_basket(%L)::text', ph.basket('ph-guest@example.test')));
  perform ph.ok(r like 'ERR:BASKET_INVALID%ALREADY_REGISTERED%', 'basket: resubmission -> line ALREADY_REGISTERED (' || left(r, 90) || ')');
  perform ph.ok((select count(*) from public.athletes where family_id = '00000000-0000-0000-0000-0000000f7062') = n_ath
                and (select count(*) from public.invoices where family_id = '00000000-0000-0000-0000-0000000f7062') = n_inv,
                'basket: no duplicate athlete or invoice');
  -- The child booked through register_camp (same family) is recognised too.
  r := ph.run('svc', format('select public.register_camp_basket(%L)::text', ph.basket('ph-guest@example.test', 'Camper')));
  perform ph.ok(r like 'ERR:BASKET_INVALID%ALREADY_REGISTERED%', 'basket: child already booked via the single-camp form -> ALREADY_REGISTERED');
end $$;

-- ===========================================================================
-- 5. Cross-tenant
-- ===========================================================================
do $$
declare r text; v jsonb;
begin
  -- org B is a US/COPPA club (no under-13 online): use a 14-year-old.
  perform ph.put('dob', (current_date - interval '14 years')::date::text);
  -- org A's claimed e-mail used in org B: a separate org B family; org A untouched.
  r := ph.run('svc', format('select public.register_public(%L)::text', ph.reg('10000000-0000-0000-0000-0000000f7053', 'ph-claimed@example.test')));
  v := ph.j(r);
  perform ph.ok(v is not null and (select org_id from public.families where id = (v->>'family_id')::uuid) = ph.get('ORGB')
                and (v->>'family_id')::uuid <> '00000000-0000-0000-0000-0000000f7061',
                'cross-tenant: an org A family is never matched from an org B form (' || left(r, 60) || ')');
  perform ph.ok(ph.contact('00000000-0000-0000-0000-0000000f7061') = ph.txt('CLAIMED_BEFORE')
                and not exists (select 1 from public.athletes where family_id = '00000000-0000-0000-0000-0000000f7061'
                                  and org_id = ph.get('ORGB')),
                'cross-tenant: org A family unchanged, no org B child in it');
  -- org B's guest family with the shared e-mail is the one reused in B; org A's guest family is not.
  perform ph.ok((select org_id from public.families where id = '10000000-0000-0000-0000-0000000f7063') = ph.get('ORGB')
                and ph.contact('10000000-0000-0000-0000-0000000f7063') = ph.txt('B_BEFORE')
                and not exists (select 1 from public.athletes where family_id = '10000000-0000-0000-0000-0000000f7063'),
                'cross-tenant: org A submissions with a shared e-mail never touch org B''s family');
  r := ph.run('svc', format('select public.register_public(%L)::text', ph.reg('10000000-0000-0000-0000-0000000f7053', 'ph-guest@example.test')));
  perform ph.ok((ph.j(r)->>'family_id')::uuid = '10000000-0000-0000-0000-0000000f7063'
                and ph.contact('00000000-0000-0000-0000-0000000f7062') = ph.txt('GUEST_BEFORE'),
                'cross-tenant: org B form reuses only org B''s family (' || left(r, 60) || ')');
  -- an org A camp cannot be booked through an org B basket
  r := ph.run('svc', format('select public.register_camp_basket(%L)::text',
              jsonb_set(ph.basket('ph-cross@example.test'), '{org_id}', to_jsonb(ph.txt('ORGB')))));
  perform ph.ok(r like 'ERR:BASKET_INVALID%PROGRAM_NOT_FOUND%', 'cross-tenant: org A camp not bookable under org B (' || left(r, 60) || ')');
end $$;

-- ===========================================================================
-- 6. SEC-01b: medical details typed for a reused child (anonymous path)
--    flag created, no overwrite, dedupe/merge, admin-only values,
--    finance / coach / parent / other club denied.
-- ===========================================================================
select ph.put('dob', (current_date - interval '10 years')::date::text);
insert into auth.users (id, email, email_confirmed_at) values
  ('00000000-0000-0000-0000-0000000f7aa1', 'ph-admin-a@example.test', now()),
  ('00000000-0000-0000-0000-0000000f7aa2', 'ph-finance-a@example.test', now()),
  ('00000000-0000-0000-0000-0000000f7aa3', 'ph-coach-a@example.test', now()),
  ('10000000-0000-0000-0000-0000000f7ab1', 'ph-admin-b@example.test', now());
update public.profiles set org_id = '00000000-0000-0000-0000-000000000001'
 where id in ('00000000-0000-0000-0000-0000000f7aa1', '00000000-0000-0000-0000-0000000f7aa2', '00000000-0000-0000-0000-0000000f7aa3');
update public.profiles set org_id = '10000000-0000-0000-0000-000000000002' where id = '10000000-0000-0000-0000-0000000f7ab1';
insert into public.staff_roles (org_id, profile_id, role) values
  ('00000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-0000000f7aa1', 'admin'),
  ('00000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-0000000f7aa2', 'finance'),
  ('00000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-0000000f7aa3', 'coach'),
  ('10000000-0000-0000-0000-000000000002', '10000000-0000-0000-0000-0000000f7ab1', 'admin');

-- An unclaimed family with two children created by staff: one WITHOUT an
-- athlete_medical row, one whose stored allergy equals what the form sends.
insert into public.families (id, org_id, name, contact_email, membership_status) values
  ('00000000-0000-0000-0000-0000000f7d01', '00000000-0000-0000-0000-000000000001', 'Synthetic Med Family', 'ph-med@example.test', 'guest');
insert into public.athletes (id, org_id, family_id, first_name, last_name, dob, status) values
  ('00000000-0000-0000-0000-0000000f7d11', '00000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-0000000f7d01', 'Nomed', 'Synthetic', (current_date - interval '10 years')::date, 'active'),
  ('00000000-0000-0000-0000-0000000f7d12', '00000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-0000000f7d01', 'Same', 'Synthetic', (current_date - interval '10 years')::date, 'active');
insert into public.athlete_medical (org_id, athlete_id, allergies) values
  ('00000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-0000000f7d12', 'Synthetic same allergy');

-- Payload with medical fields on the (single) child.
create function ph.med(p jsonb, p_path text, p_med jsonb) returns jsonb language sql immutable as $$
  select jsonb_set(p, array[p_path, '0'], (p->p_path->0) || p_med)
$$;
grant execute on all functions in schema ph to authenticated, anon, service_role;

do $$
declare r text; v_ath uuid; f public.data_review_flags; s public.athlete_medical_submissions; n int;
begin
  perform ph.ok(not has_function_privilege('anon', 'public.pe_medical_update(uuid,uuid,jsonb,jsonb,uuid[])', 'execute')
                and not has_function_privilege('authenticated', 'public.pe_medical_update(uuid,uuid,jsonb,jsonb,uuid[])', 'execute'),
                'medical: pe_medical_update not executable by anon / authenticated');

  -- New child with an allergy: stored directly, no flag.
  r := ph.run('svc', format('select public.register_public(%L)::text',
         ph.med(ph.reg('00000000-0000-0000-0000-0000000f7051', 'ph-med@example.test', 'Medkid'), 'children',
                '{"allergies":"Synthetic allergy A"}')));
  v_ath := (ph.j(r)->'athlete_ids'->>0)::uuid;
  perform ph.put('MEDKID', v_ath::text);
  perform ph.ok(v_ath is not null and (select allergies from public.athlete_medical where athlete_id = v_ath) = 'Synthetic allergy A'
                and not exists (select 1 from public.data_review_flags where entity_id = v_ath),
                'medical: a new child''s medical details are stored, no flag (' || left(r, 60) || ')');

  -- Reused child, new allergy + condition: NOT overwritten, one flag, values admin-side.
  r := ph.run('svc', format('select public.register_public(%L)::text',
         ph.med(ph.reg('00000000-0000-0000-0000-0000000f7052', 'ph-med@example.test', 'Medkid'), 'children',
                '{"allergies":"Synthetic allergy B","conditions":"Synthetic condition"}')));
  perform ph.ok((ph.j(r)->'athlete_ids'->>0)::uuid = v_ath, 'medical: register_public reuses the child (' || left(r, 60) || ')');
  perform ph.ok((select allergies from public.athlete_medical where athlete_id = v_ath) = 'Synthetic allergy A'
                and (select conditions from public.athlete_medical where athlete_id = v_ath) is null,
                'medical: register_public does NOT overwrite athlete_medical of a reused child');
  select * into f from public.data_review_flags where entity_table = 'athletes' and entity_id = v_ath
     and reason_code = 'MEDICAL_UPDATE_SUBMITTED' and resolved_at is null;
  perform ph.ok(f.id is not null and f.org_id = ph.get('ORGA')
                and f.details->'fields' @> '["allergies","conditions"]'::jsonb
                and f.details->'program_ids' @> to_jsonb(array['00000000-0000-0000-0000-0000000f7052']),
                'medical: MEDICAL_UPDATE_SUBMITTED flag created (fields + programme id)');
  perform ph.ok(f.details::text not ilike '%Synthetic allergy%' and f.details::text not ilike '%Synthetic condition%'
                and f.details::text not ilike '%Medkid%',
                'medical: flag details carry no medical values and no names');
  select * into s from public.athlete_medical_submissions where flag_id = f.id;
  perform ph.ok(s.allergies = 'Synthetic allergy B' and s.conditions = 'Synthetic condition' and s.athlete_id = v_ath
                and s.emergency_contact_name is null,
                'medical: submitted values kept in athlete_medical_submissions (only the differing fields)');

  -- Dedupe / merge: register_camp for the same child adds notes; still ONE open flag.
  r := ph.run('svc', format('select public.register_camp(%L)::text',
         ph.med(ph.camp('ph-med@example.test', 'Medkid'), 'children',
                '{"allergies":"Synthetic allergy C","medical_notes":"Synthetic note"}')));
  perform ph.ok(r like 'OK:%', 'medical: register_camp with a reused child succeeds (' || left(r, 60) || ')');
  select count(*) into n from public.data_review_flags where entity_id = v_ath and reason_code = 'MEDICAL_UPDATE_SUBMITTED' and resolved_at is null;
  select * into f from public.data_review_flags where entity_id = v_ath and reason_code = 'MEDICAL_UPDATE_SUBMITTED' and resolved_at is null;
  select * into s from public.athlete_medical_submissions where flag_id = f.id;
  perform ph.ok(n = 1 and (f.details->>'submissions')::int = 2
                and f.details->'fields' @> '["allergies","conditions","medical_notes"]'::jsonb
                and f.details->'program_ids' @> to_jsonb(array['00000000-0000-0000-0000-0000000f7052', '00000000-0000-0000-0000-0000000f7041']),
                'medical: resubmission merges into the open flag (no unique-index failure)');
  perform ph.ok(s.allergies = 'Synthetic allergy C' and s.conditions = 'Synthetic condition' and s.notes = 'Synthetic note'
                and s.submission_count = 2 and (select count(*) from public.athlete_medical_submissions where athlete_id = v_ath) = 1,
                'medical: submission values merged (latest wins per field)');
  perform ph.ok((select allergies from public.athlete_medical where athlete_id = v_ath) = 'Synthetic allergy A'
                and (select notes from public.athlete_medical where athlete_id = v_ath) is null,
                'medical: register_camp does NOT overwrite athlete_medical');

  -- Basket: reused child WITHOUT an athlete_medical row -> row created, no flag.
  r := ph.run('svc', format('select public.register_camp_basket(%L)::text',
         ph.med(ph.basket('ph-med@example.test', 'Nomed'), 'children', '{"allergies":"Synthetic nomed allergy"}')));
  perform ph.ok(r like 'OK:%' and (select allergies from public.athlete_medical where athlete_id = '00000000-0000-0000-0000-0000000f7d11') = 'Synthetic nomed allergy'
                and not exists (select 1 from public.data_review_flags where entity_id = '00000000-0000-0000-0000-0000000f7d11'),
                'medical: basket, reused child without medical row -> athlete_medical created, no flag (' || left(r, 60) || ')');
  perform ph.ok((select count(*) from public.athletes where family_id = '00000000-0000-0000-0000-0000000f7d01' and first_name = 'Nomed') = 1,
                'medical: basket reused the child (no duplicate)');

  -- Same value as stored -> nothing to review.
  r := ph.run('svc', format('select public.register_public(%L)::text',
         ph.med(ph.reg('00000000-0000-0000-0000-0000000f7051', 'ph-med@example.test', 'Same'), 'children', '{"allergies":" Synthetic same allergy "}')
           #- '{parent,emergency_name}' #- '{parent,emergency_phone}'));
  perform ph.ok(r like 'OK:%' and not exists (select 1 from public.data_review_flags where entity_id = '00000000-0000-0000-0000-0000000f7d12'
                                                and reason_code = 'MEDICAL_UPDATE_SUBMITTED'),
                'medical: unchanged values raise no flag (' || left(r, 60) || ')');

  -- Basket: reused child with a medical row and a new emergency phone -> flag.
  r := ph.run('svc', format('select public.register_camp_basket(%L)::text',
         jsonb_set(ph.basket('ph-med@example.test', 'Same'), '{parent,emergency_phone}', '"+41 00 000 77 77"')));
  perform ph.ok(r like 'OK:%' and exists (select 1 from public.data_review_flags where entity_id = '00000000-0000-0000-0000-0000000f7d12'
                                            and reason_code = 'MEDICAL_UPDATE_SUBMITTED' and resolved_at is null
                                            and details->'fields' = '["emergency_contact_phone"]'::jsonb)
                and (select emergency_contact_phone from public.athlete_medical where athlete_id = '00000000-0000-0000-0000-0000000f7d12') is null,
                'medical: basket, reused child -> flag, emergency contact not overwritten (' || left(r, 60) || ')');
end $$;

-- Visibility: admin only (finance / coach / parent / other club denied).
do $$
declare r text; v_ath uuid := ph.get('MEDKID'); v_flag uuid;
begin
  select id into v_flag from public.data_review_flags where entity_id = v_ath and reason_code = 'MEDICAL_UPDATE_SUBMITTED' and resolved_at is null;
  r := ph.run('auth', format('select count(*)::text from public.data_review_flags where id = %L', v_flag), '00000000-0000-0000-0000-0000000f7aa1');
  perform ph.ok(r = 'OK:1', 'medical RLS: admin of the club sees the flag (' || r || ')');
  r := ph.run('auth', format('select allergies from public.athlete_medical_submissions where athlete_id = %L', v_ath), '00000000-0000-0000-0000-0000000f7aa1');
  perform ph.ok(r = 'OK:Synthetic allergy C', 'medical RLS: admin of the club reads the submitted values (' || r || ')');

  r := ph.run('auth', format('select count(*)::text from public.data_review_flags where id = %L', v_flag), '00000000-0000-0000-0000-0000000f7aa2');
  perform ph.ok(r = 'OK:0', 'medical RLS: finance cannot see a MEDICAL_UPDATE_SUBMITTED flag (' || r || ')');
  r := ph.run('auth', 'select count(*)::text from public.athlete_medical_submissions', '00000000-0000-0000-0000-0000000f7aa2');
  perform ph.ok(r = 'OK:0', 'medical RLS: finance cannot read submitted medical values (' || r || ')');
  r := ph.run('auth', 'select count(*)::text from public.data_review_flags where reason_code <> ''MEDICAL_UPDATE_SUBMITTED''', '00000000-0000-0000-0000-0000000f7aa2');
  perform ph.ok(r like 'OK:%' and r <> 'OK:0', 'medical RLS: finance still sees the other flags (' || r || ')');
  r := ph.run('auth', format('select public.data_review_flag_resolve(%L)::text', v_flag), '00000000-0000-0000-0000-0000000f7aa2');
  perform ph.ok(r like 'ERR:NOT_AUTHORIZED%', 'medical: finance cannot resolve it through data_review_flag_resolve (' || left(r, 40) || ')');
  r := ph.run('auth', format('with u as (update public.data_review_flags set resolved_at = now() where id = %L returning 1) select count(*)::text from u', v_flag),
              '00000000-0000-0000-0000-0000000f7aa2');
  perform ph.ok(r = 'OK:0', 'medical: finance cannot update it directly (' || r || ')');

  r := ph.run('auth', format('select count(*)::text from public.data_review_flags where id = %L', v_flag), '00000000-0000-0000-0000-0000000f7aa3');
  perform ph.ok(r = 'OK:0', 'medical RLS: coach cannot see the flag (' || r || ')');
  r := ph.run('auth', 'select count(*)::text from public.athlete_medical_submissions', '00000000-0000-0000-0000-0000000f7aa3');
  perform ph.ok(r = 'OK:0', 'medical RLS: coach cannot read submitted medical values (' || r || ')');
  r := ph.run('auth', 'select count(*)::text from public.athlete_medical_submissions', '00000000-0000-0000-0000-0000000f70a1');
  perform ph.ok(r = 'OK:0', 'medical RLS: a parent cannot read submitted medical values (' || r || ')');
  r := ph.run('anon', 'select count(*)::text from public.athlete_medical_submissions');
  perform ph.ok(r like 'ERR:%permission denied%', 'medical RLS: anon has no access (' || left(r, 50) || ')');

  r := ph.run('auth', format('select count(*)::text from public.data_review_flags where id = %L', v_flag), '10000000-0000-0000-0000-0000000f7ab1');
  perform ph.ok(r = 'OK:0', 'medical cross-tenant: admin of another club cannot see the flag (' || r || ')');
  r := ph.run('auth', 'select count(*)::text from public.athlete_medical_submissions', '10000000-0000-0000-0000-0000000f7ab1');
  perform ph.ok(r = 'OK:0', 'medical cross-tenant: admin of another club cannot read the values (' || r || ')');
  r := ph.run('auth', format('select public.data_review_flag_resolve(%L)::text', v_flag), '10000000-0000-0000-0000-0000000f7ab1');
  perform ph.ok(r like 'ERR:FLAG_NOT_FOUND%', 'medical cross-tenant: admin of another club cannot resolve it (' || left(r, 40) || ')');

  r := ph.run('auth', 'with u as (insert into public.athlete_medical_submissions (org_id, athlete_id, flag_id) select org_id, entity_id, id from public.data_review_flags limit 1 returning 1) select count(*)::text from u',
              '00000000-0000-0000-0000-0000000f7aa1');
  perform ph.ok(r like 'ERR:%', 'medical RLS: even admin cannot insert submissions directly (' || left(r, 50) || ')');

  -- Admin resolves: values deleted; a later submission opens a fresh flag.
  r := ph.run('auth', format('select public.data_review_flag_resolve(%L, ''applied'')::text', v_flag), '00000000-0000-0000-0000-0000000f7aa1');
  perform ph.ok(r like 'OK:%' and (select resolved_at from public.data_review_flags where id = v_flag) is not null
                and not exists (select 1 from public.athlete_medical_submissions where flag_id = v_flag),
                'medical: admin resolves -> submitted values deleted (' || left(r, 40) || ')');
  r := ph.run('svc', format('select public.register_public(%L)::text',
         ph.med(ph.reg('00000000-0000-0000-0000-0000000f7051', 'ph-med@example.test', 'Medkid'), 'children', '{"allergies":"Synthetic allergy D"}')));
  perform ph.ok(r like 'ERR:ALREADY_REGISTERED%'
                and not exists (select 1 from public.data_review_flags where entity_id = v_ath and resolved_at is null),
                'medical: a refused submission (ALREADY_REGISTERED) leaves no flag behind');
end $$;
