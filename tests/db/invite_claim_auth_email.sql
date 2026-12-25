-- ============================================================================
-- Security hotfix B1 / SF1 / SF3 (migration 20250420109700_invite_claim_auth_email):
--   * regression of the review PoC: a signed-in user cannot claim another
--     person's invitation (cross-tenant or same-tenant, admin or guardian,
--     legacy invites without a token) by writing that address into
--     profiles.email, and cannot write it in the first place;
--   * even a profile whose e-mail was already tampered with (before the
--     hotfix) claims nothing: only the CONFIRMED auth e-mail counts, also in
--     consume_invitation() called by the service role for another profile;
--   * the legitimate path still works: confirmed address -> claimed;
--     unconfirmed address -> nothing;
--   * profiles.email guard: self change refused, admin change of someone
--     else refused, sync to the own confirmed address allowed, service role
--     allowed;
--   * messaging: the caller's office status honours the MFA requirement
--     (when 20250420109300 is present);
--   * token / test invitations are not claimed by claim_my_invitations()
--     (when 20250420109300 is present).
-- Runs on the full chain AND on a database built up to 20250420109100 plus
-- 20250420109700 alone (the production hotfix case).
-- Fixtures (seed): org A …0001 (admin …f1, parent …f4 with a confirmed
-- address), org B = Riverside 10000000-…0002. Synthetic data only.
-- ============================================================================
\set ON_ERROR_STOP on
set client_min_messages = notice;

create schema icae;
grant usage on schema icae to authenticated, anon, service_role;

create function icae.ok(p_cond boolean, p_msg text) returns void language plpgsql as $$
begin
  raise notice '%', case when coalesce(p_cond, false) then 'PASS — ' else 'FAIL — ' end || p_msg;
end $$;

create function icae.as_user(p uuid, p_aal text default 'aal1') returns void language plpgsql as $$
begin
  perform set_config('request.jwt.claim.sub', p::text, true);
  perform set_config('request.jwt.claims', jsonb_build_object('sub', p, 'role', 'authenticated', 'aal', p_aal)::text, true);
  execute 'set local role authenticated';
end $$;

create function icae.as_service() returns void language plpgsql as $$
begin
  perform set_config('request.jwt.claim.sub', '', true);
  perform set_config('request.jwt.claims', jsonb_build_object('role', 'service_role')::text, true);
  execute 'set local role service_role';
end $$;

create function icae.as_super() returns void language plpgsql as $$
begin
  execute 'reset role';
  perform set_config('request.jwt.claim.sub', '', true);
  perform set_config('request.jwt.claims', '', true);
end $$;
grant execute on all functions in schema icae to authenticated, anon, service_role;

-- Org B family with a pending LEGACY guardian invite, a legacy ADMIN invite;
-- org A (the attacker's own club) a legacy admin invite for someone else.
insert into public.families (id, org_id, name) values
  ('f0000000-0000-0000-0000-0000000000b9', '10000000-0000-0000-0000-000000000002', 'ICAE victim family')
on conflict do nothing;
insert into public.invitations (org_id, email, role, family_id) values
  ('10000000-0000-0000-0000-000000000002', 'victim@icae.test', 'parent', 'f0000000-0000-0000-0000-0000000000b9');
insert into public.invitations (org_id, email, role) values
  ('10000000-0000-0000-0000-000000000002', 'boss@icae.test', 'admin'),
  ('00000000-0000-0000-0000-000000000001', 'sameclub.boss@icae.test', 'admin');

-- ---------------------------------------------------------------------------
-- 1. The PoC: the attacker cannot write profiles.email, and claims nothing
-- ---------------------------------------------------------------------------
do $$
declare blocked boolean := false; n int;
begin
  perform icae.as_user('00000000-0000-0000-0000-0000000000f4');
  begin
    update public.profiles set email = 'victim@icae.test' where id = auth.uid();
  exception when insufficient_privilege then blocked := sqlerrm like '%PROFILE_EMAIL_READ_ONLY%';
  end;
  n := public.claim_my_invitations();
  perform icae.as_super();
  perform icae.ok(blocked, 'a user cannot set their own profiles.email to an invited address');
  perform icae.ok(n = 0 and not exists (select 1 from public.family_members
                   where family_id = 'f0000000-0000-0000-0000-0000000000b9' and profile_id = '00000000-0000-0000-0000-0000000000f4'),
                  'PoC cross-tenant guardian: attacker NOT attached to the org-B family');
end $$;

-- Even when profiles.email already says so (tampered before the hotfix).
update public.profiles set email = 'victim@icae.test' where id = '00000000-0000-0000-0000-0000000000f4';
do $$
declare n int;
begin
  perform icae.as_user('00000000-0000-0000-0000-0000000000f4');
  n := public.claim_my_invitations();
  perform icae.as_super();
  perform icae.ok(n = 0 and not exists (select 1 from public.family_members
                   where family_id = 'f0000000-0000-0000-0000-0000000000b9' and profile_id = '00000000-0000-0000-0000-0000000000f4')
                  and exists (select 1 from public.invitations where email = 'victim@icae.test' and status = 'pending'),
                  'a tampered profiles.email claims nothing (legacy invite stays pending)');
end $$;

update public.profiles set email = 'boss@icae.test' where id = '00000000-0000-0000-0000-0000000000f4';
do $$
declare n int;
begin
  perform icae.as_user('00000000-0000-0000-0000-0000000000f4');
  n := public.claim_my_invitations();
  perform icae.as_super();
  perform icae.ok(n = 0 and not exists (select 1 from public.staff_roles
                   where org_id = '10000000-0000-0000-0000-000000000002' and profile_id = '00000000-0000-0000-0000-0000000000f4'),
                  'PoC cross-tenant admin: attacker NOT admin of org B');
end $$;

update public.profiles set email = 'sameclub.boss@icae.test' where id = '00000000-0000-0000-0000-0000000000f4';
do $$
declare n int;
begin
  perform icae.as_user('00000000-0000-0000-0000-0000000000f4');
  n := public.claim_my_invitations();
  perform icae.as_super();
  perform icae.ok(n = 0 and not exists (select 1 from public.staff_roles
                   where org_id = '00000000-0000-0000-0000-000000000001' and profile_id = '00000000-0000-0000-0000-0000000000f4' and role = 'admin'),
                  'same-tenant: a parent cannot claim an admin invite of their own club');
end $$;

-- consume_invitation() from server code for ANOTHER profile: same rule.
do $$
declare r boolean; inv uuid;
begin
  select id into inv from public.invitations where email = 'sameclub.boss@icae.test';
  perform icae.as_service();
  r := public.consume_invitation(inv, '00000000-0000-0000-0000-0000000000f4');
  perform icae.as_super();
  perform icae.ok(not r and not exists (select 1 from public.staff_roles
                   where profile_id = '00000000-0000-0000-0000-0000000000f4' and role = 'admin'),
                  'consume_invitation (service role) refuses a profile whose confirmed e-mail differs');
end $$;
-- Restore the seed address (superuser, bypasses the guard).
update public.profiles p set email = u.email from auth.users u
 where p.id = u.id and p.id = '00000000-0000-0000-0000-0000000000f4';

-- ---------------------------------------------------------------------------
-- 2. Legitimate claims: confirmed works, unconfirmed does not
-- ---------------------------------------------------------------------------
-- Accounts first (handle_new_user then finds no invite), invitations after.
insert into auth.users (id, email, email_confirmed_at) values
  ('e1000000-0000-0000-0000-0000000000c1', 'confirmed.guardian@icae.test', now()),
  ('e1000000-0000-0000-0000-0000000000c2', 'unconfirmed.guardian@icae.test', null);
insert into public.families (id, org_id, name) values
  ('f0000000-0000-0000-0000-0000000000c9', '10000000-0000-0000-0000-000000000002', 'ICAE legit family')
on conflict do nothing;
insert into public.invitations (org_id, email, role, family_id) values
  ('10000000-0000-0000-0000-000000000002', 'confirmed.guardian@icae.test', 'parent', 'f0000000-0000-0000-0000-0000000000c9'),
  ('10000000-0000-0000-0000-000000000002', 'unconfirmed.guardian@icae.test', 'parent', 'f0000000-0000-0000-0000-0000000000c9');

do $$
declare n1 int; n2 int;
begin
  perform icae.as_user('e1000000-0000-0000-0000-0000000000c1');
  n1 := public.claim_my_invitations();
  perform icae.as_super();
  perform icae.as_user('e1000000-0000-0000-0000-0000000000c2');
  n2 := public.claim_my_invitations();
  perform icae.as_super();
  perform icae.ok(n1 = 1 and exists (select 1 from public.family_members
                   where family_id = 'f0000000-0000-0000-0000-0000000000c9' and profile_id = 'e1000000-0000-0000-0000-0000000000c1'),
                  'a confirmed sign-in address claims its own invitation');
  perform icae.ok(n2 = 0 and not exists (select 1 from public.family_members
                   where family_id = 'f0000000-0000-0000-0000-0000000000c9' and profile_id = 'e1000000-0000-0000-0000-0000000000c2'),
                  'an unconfirmed sign-in address claims nothing');
end $$;

-- Once confirmed, it works (service-role path, as inviteSecondGuardian does).
update auth.users set email_confirmed_at = now() where id = 'e1000000-0000-0000-0000-0000000000c2';
do $$
declare r boolean; inv uuid;
begin
  select id into inv from public.invitations where email = 'unconfirmed.guardian@icae.test';
  perform icae.as_service();
  r := public.consume_invitation(inv, 'e1000000-0000-0000-0000-0000000000c2');
  perform icae.as_super();
  perform icae.ok(r, 'consume_invitation (service role) links a profile with the confirmed invited e-mail');
end $$;

-- ---------------------------------------------------------------------------
-- 3. profiles.email guard
-- ---------------------------------------------------------------------------
do $$
declare blocked boolean := false; synced boolean := false;
begin
  -- Admin of org A edits a member's e-mail: refused.
  perform icae.as_user('00000000-0000-0000-0000-0000000000f1');
  begin
    update public.profiles set email = 'other@icae.test' where id = '00000000-0000-0000-0000-0000000000f4';
  exception when insufficient_privilege then blocked := true;
  end;
  perform icae.as_super();
  perform icae.ok(blocked, 'an admin cannot change another profile''s e-mail through the API');

  -- Sync to the own confirmed address (e.g. after an auth e-mail change): allowed.
  update public.profiles set email = 'stale@icae.test' where id = 'e1000000-0000-0000-0000-0000000000c1';
  perform icae.as_user('e1000000-0000-0000-0000-0000000000c1');
  begin
    update public.profiles set email = 'confirmed.guardian@icae.test' where id = auth.uid();
    synced := found;
  exception when others then synced := false;
  end;
  perform icae.as_super();
  perform icae.ok(synced, 'a user may sync profiles.email to their own confirmed sign-in address');

  -- Other columns stay editable.
  perform icae.as_user('00000000-0000-0000-0000-0000000000f4');
  update public.profiles set full_name = 'ICAE Renamed' where id = auth.uid();
  perform icae.as_super();
  perform icae.ok((select full_name from public.profiles where id = '00000000-0000-0000-0000-0000000000f4') = 'ICAE Renamed',
                  'other profile columns stay editable by the user');

  -- Service role: allowed.
  perform icae.as_service();
  update public.profiles set email = 'service.set@icae.test' where id = 'e1000000-0000-0000-0000-0000000000c1';
  perform icae.as_super();
  perform icae.ok((select email::text from public.profiles where id = 'e1000000-0000-0000-0000-0000000000c1') = 'service.set@icae.test',
                  'the service role can change profiles.email');
end $$;

do $$
begin
  perform icae.ok(not has_function_privilege('authenticated', 'public.auth_confirmed_email(uuid)', 'execute')
              and not has_function_privilege('anon', 'public.auth_confirmed_email(uuid)', 'execute'),
                  'auth_confirmed_email is not callable by signed-in users or anon');
  perform icae.ok(not has_function_privilege('authenticated', 'public.consume_invitation(uuid, uuid)', 'execute'),
                  'consume_invitation stays service-role only');
  perform icae.ok(not has_function_privilege('anon', 'public.claim_my_invitations()', 'execute'),
                  'anon cannot call claim_my_invitations');
end $$;

-- ---------------------------------------------------------------------------
-- 4. 20250420109300 objects (skipped on the hotfix-alone schema)
-- ---------------------------------------------------------------------------
do $$
declare a1 boolean; a2 boolean; other boolean; n int;
begin
  if not exists (select 1 from information_schema.columns
                  where table_schema = 'public' and table_name = 'organizations' and column_name = 'require_mfa_for_staff') then
    perform icae.ok(true, 'hotfix-alone schema: MFA gate / token checks not applicable');
    return;
  end if;

  -- SF1: messaging office status of the caller follows the MFA requirement.
  execute 'update public.organizations set require_mfa_for_staff = true where id = ''00000000-0000-0000-0000-000000000001''';
  perform icae.as_user('00000000-0000-0000-0000-0000000000f1', 'aal1');
  a1 := public.msg_profile_is_office('00000000-0000-0000-0000-000000000001', auth.uid());
  perform icae.as_super();
  perform icae.as_user('00000000-0000-0000-0000-0000000000f1', 'aal2');
  a2 := public.msg_profile_is_office('00000000-0000-0000-0000-000000000001', auth.uid());
  perform icae.as_super();
  perform icae.as_user('00000000-0000-0000-0000-0000000000f4', 'aal1');
  other := public.msg_profile_is_office('00000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-0000000000f1');
  perform icae.as_super();
  execute 'update public.organizations set require_mfa_for_staff = false where id = ''00000000-0000-0000-0000-000000000001''';
  perform icae.ok(not a1, 'messaging: an admin at AAL1 is not office while the club requires MFA');
  perform icae.ok(a2, 'messaging: the same admin at AAL2 is office');
  perform icae.ok(other, 'messaging: another user still sees the admin as office (recipient side)');

  -- Token and test invitations are not claimed by claim_my_invitations().
  insert into auth.users (id, email, email_confirmed_at) values
    ('e1000000-0000-0000-0000-0000000000c3', 'token.coach@icae.test', now());
  execute $q$insert into public.invitations (org_id, email, role, token_hash) values
    ('00000000-0000-0000-0000-000000000001', 'token.coach@icae.test', 'coach', repeat('ab', 32))$q$;
  perform icae.as_user('e1000000-0000-0000-0000-0000000000c3');
  n := public.claim_my_invitations();
  perform icae.as_super();
  perform icae.ok(n = 0 and not exists (select 1 from public.staff_roles where profile_id = 'e1000000-0000-0000-0000-0000000000c3'),
                  'a token invitation is accepted through the link only');

  -- SF3: staff_invite_accept refuses an unconfirmed address.
  insert into auth.users (id, email, email_confirmed_at) values
    ('e1000000-0000-0000-0000-0000000000c4', 'unconf.token@icae.test', null);
  execute $q$insert into public.invitations (org_id, email, role, token_hash) values
    ('00000000-0000-0000-0000-000000000001', 'unconf.token@icae.test', 'coach', repeat('cd', 32))$q$;
  perform icae.as_user('e1000000-0000-0000-0000-0000000000c4');
  begin
    perform public.staff_invite_accept(repeat('cd', 32));
    a1 := false;
  exception when others then a1 := sqlerrm like '%WRONG_ACCOUNT%';
  end;
  perform icae.as_super();
  perform icae.ok(a1 and not exists (select 1 from public.staff_roles where profile_id = 'e1000000-0000-0000-0000-0000000000c4'),
                  'staff_invite_accept refuses an unconfirmed sign-in address');
end $$;
