-- ============================================================================
-- Roadmap N10 / N11 (migration 20250420109300_auth_mfa_invites):
--   * require_mfa_for_staff: false for existing clubs, true for clubs created
--     in a signed-in session; changed only through the audited RPC, which
--     needs AAL2; admin / finance powers need AAL2 while it is on; coaches
--     and parents are not affected; cross-tenant denial.
--   * token invitations: 7 days, accepted only through the link by the owner
--     of the invited e-mail, idempotent, role from the row, renew rotates the
--     token, expired / revoked refused, test invites grant nothing, org-scoped.
-- Fixture identities (seed): org A …0001 (admin …f1, coach …f3, parent …f4),
-- org B = Riverside 10000000-…0002 (its admin is created here).
-- Synthetic data only. Every assertion prints PASS/FAIL.
-- ============================================================================
\set ON_ERROR_STOP on
set client_min_messages = notice;

create schema w2a;
grant usage on schema w2a to authenticated, anon, service_role;

create function w2a.ok(p_cond boolean, p_msg text) returns void language plpgsql as $$
begin
  raise notice '%', case when coalesce(p_cond, false) then 'PASS — ' else 'FAIL — ' end || p_msg;
end $$;

-- Sign in as p with the given assurance level (aal1 | aal2).
create function w2a.as_user(p uuid, p_aal text default 'aal1') returns void language plpgsql as $$
begin
  perform set_config('request.jwt.claim.sub', coalesce(p::text, ''), true);
  perform set_config('request.jwt.claims',
    case when p is null then '' else jsonb_build_object('sub', p, 'role', 'authenticated', 'aal', p_aal)::text end, true);
  if p is null then execute 'set local role anon'; else execute 'set local role authenticated'; end if;
end $$;

create function w2a.as_service() returns void language plpgsql as $$
begin
  perform set_config('request.jwt.claim.sub', '', true);
  perform set_config('request.jwt.claims', jsonb_build_object('role', 'service_role')::text, true);
  execute 'set local role service_role';
end $$;

create function w2a.as_super() returns void language plpgsql as $$
begin
  execute 'reset role';
  perform set_config('request.jwt.claim.sub', '', true);
  perform set_config('request.jwt.claims', '', true);
end $$;

create function w2a.h(p text) returns text language sql as $$ select encode(sha256(convert_to(p, 'UTF8')), 'hex') $$;
grant execute on all functions in schema w2a to authenticated, anon, service_role;

-- Org B admin (cross-tenant actor) and two invitees without a club yet.
insert into auth.users (id, email) values
  ('b0000000-0000-0000-0000-00000000a0b1', 'admin-w2a@riverside.test')
on conflict do nothing;
update public.profiles set org_id = '10000000-0000-0000-0000-000000000002'
 where id = 'b0000000-0000-0000-0000-00000000a0b1';
insert into public.staff_roles (org_id, profile_id, role) values
  ('10000000-0000-0000-0000-000000000002', 'b0000000-0000-0000-0000-00000000a0b1', 'admin')
on conflict do nothing;

-- ---------------------------------------------------------------------------
-- 1. The setting
-- ---------------------------------------------------------------------------
do $$
begin
  perform w2a.ok(not exists (select 1 from public.organizations where require_mfa_for_staff),
                 'existing clubs start with require_mfa_for_staff = false (nobody locked out)');
end $$;

do $$
declare v_on boolean; v_off boolean;
begin
  -- Created without a session (seed, import, service role): default false.
  insert into public.organizations (id, name, slug, country, currency)
  values ('c0000000-0000-0000-0000-0000000000a1', 'W2A Seeded', 'w2a-seeded', 'CH', 'CHF');
  -- Created inside a signed-in session (provision_tenant path): true.
  perform set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000000f1', true);
  insert into public.organizations (id, name, slug, country, currency)
  values ('c0000000-0000-0000-0000-0000000000a2', 'W2A Provisioned', 'w2a-provisioned', 'CH', 'CHF');
  perform set_config('request.jwt.claim.sub', '', true);
  select require_mfa_for_staff into v_off from public.organizations where id = 'c0000000-0000-0000-0000-0000000000a1';
  select require_mfa_for_staff into v_on from public.organizations where id = 'c0000000-0000-0000-0000-0000000000a2';
  perform w2a.ok(v_off = false, 'a club created without a session keeps the default (false)');
  perform w2a.ok(v_on = true, 'a club created in a signed-in session (provision_tenant) requires MFA for staff');
end $$;

do $$
begin
  perform w2a.ok(exists (select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
                          where n.nspname = 'public' and p.proname = 'provision_tenant'),
                 'provision_tenant exists (its organizations insert fires the MFA default trigger)');
end $$;

-- Direct updates are refused; the RPC needs AAL2.
do $$
declare ok boolean; v boolean;
begin
  perform w2a.as_user('00000000-0000-0000-0000-0000000000f1', 'aal2');
  ok := false;
  begin
    update public.organizations set require_mfa_for_staff = true where id = '00000000-0000-0000-0000-000000000001';
  exception when others then ok := sqlerrm like '%MFA_SETTING_RPC_ONLY%';
  end;
  perform w2a.as_super();
  select require_mfa_for_staff into v from public.organizations where id = '00000000-0000-0000-0000-000000000001';
  perform w2a.ok(ok and v = false, 'an admin cannot flip the setting with a direct update (RPC only)');
end $$;

do $$
declare ok boolean; v boolean;
begin
  perform w2a.as_user('00000000-0000-0000-0000-0000000000f1', 'aal1');
  ok := false;
  begin
    perform public.set_require_mfa_for_staff(true);
  exception when others then ok := sqlerrm like '%MFA_FACTOR_REQUIRED%';
  end;
  perform w2a.as_super();
  select require_mfa_for_staff into v from public.organizations where id = '00000000-0000-0000-0000-000000000001';
  perform w2a.ok(ok and v = false, 'switching it on needs a verified factor (AAL2 session)');
end $$;

do $$
declare ok boolean;
begin
  perform w2a.as_user('00000000-0000-0000-0000-0000000000f3', 'aal2');  -- coach
  ok := false;
  begin
    perform public.set_require_mfa_for_staff(true);
  exception when others then ok := sqlerrm like '%NOT_AUTHORIZED%';
  end;
  perform w2a.as_super();
  perform w2a.ok(ok, 'a coach cannot change the setting');
end $$;

do $$
declare r jsonb; v boolean; n int;
begin
  perform w2a.as_user('00000000-0000-0000-0000-0000000000f1', 'aal2');
  r := public.set_require_mfa_for_staff(true);
  perform w2a.as_super();
  select require_mfa_for_staff into v from public.organizations where id = '00000000-0000-0000-0000-000000000001';
  select count(*) into n from public.audit_logs
   where org_id = '00000000-0000-0000-0000-000000000001' and action = 'security.mfa_required.on'
     and actor_id = '00000000-0000-0000-0000-0000000000f1';
  perform w2a.ok(v = true and (r ->> 'changed')::boolean, 'an AAL2 admin switches it on');
  perform w2a.ok(n = 1, 'the change is audited');
  select require_mfa_for_staff into v from public.organizations where id = '10000000-0000-0000-0000-000000000002';
  perform w2a.ok(v = false, 'cross-tenant: the other club is not affected');
end $$;

-- Enforcement in RLS.
do $$
declare a1 boolean; a2 boolean; f1 boolean; n1 int; n2 int; c1 boolean; st jsonb;
begin
  perform w2a.as_user('00000000-0000-0000-0000-0000000000f1', 'aal1');
  a1 := public.is_admin(); f1 := public.is_finance();
  select count(*) into n1 from public.invoices;
  st := public.staff_mfa_state();
  perform w2a.as_super();
  perform w2a.as_user('00000000-0000-0000-0000-0000000000f1', 'aal2');
  a2 := public.is_admin();
  select count(*) into n2 from public.invoices where org_id = '00000000-0000-0000-0000-000000000001';
  perform w2a.as_super();
  perform w2a.ok(a1 = false and f1 = false, 'admin at AAL1 loses admin / finance powers while MFA is required');
  perform w2a.ok(n1 = 0, 'admin at AAL1 reads no invoices (RLS)');
  perform w2a.ok(a2 = true and n2 > 0, 'admin at AAL2 keeps full access');
  perform w2a.ok((st ->> 'required')::boolean and (st ->> 'staff')::boolean and st ->> 'aal' = 'aal1',
                 'staff_mfa_state tells the app to send the admin to the challenge');

  perform w2a.as_user('00000000-0000-0000-0000-0000000000f3', 'aal1');  -- coach
  c1 := public.has_role('coach');
  perform w2a.as_super();
  perform w2a.ok(c1, 'coaches are not forced: coach role works at AAL1');
end $$;

do $$
declare n int; ok boolean;
begin
  -- Cross-tenant: org B admin (AAL2) cannot touch org A's setting.
  perform w2a.as_user('b0000000-0000-0000-0000-00000000a0b1', 'aal2');
  perform public.set_require_mfa_for_staff(true);  -- acts on org B only
  update public.organizations set name = name where id = '00000000-0000-0000-0000-000000000001';
  get diagnostics n = row_count;
  perform w2a.as_super();
  perform w2a.ok(n = 0, 'cross-tenant: another club''s admin cannot update this club''s row');
  select require_mfa_for_staff into ok from public.organizations where id = '10000000-0000-0000-0000-000000000002';
  perform w2a.ok(ok, 'org B admin switched it on for org B only');
end $$;

-- Switch both clubs back off (AAL2) so the invite tests run as before.
do $$
begin
  perform w2a.as_user('00000000-0000-0000-0000-0000000000f1', 'aal2');
  perform public.set_require_mfa_for_staff(false);
  perform w2a.as_super();
  perform w2a.as_user('b0000000-0000-0000-0000-00000000a0b1', 'aal2');
  perform public.set_require_mfa_for_staff(false);
  perform w2a.as_super();
  perform w2a.ok(not (select require_mfa_for_staff from public.organizations where id = '00000000-0000-0000-0000-000000000001'),
                 'an AAL2 admin can switch it off again');
end $$;

-- ---------------------------------------------------------------------------
-- 2. Token invitations
-- ---------------------------------------------------------------------------
do $$
declare v_exp timestamptz; v_id uuid;
begin
  perform w2a.as_user('00000000-0000-0000-0000-0000000000f1');
  insert into public.invitations (org_id, email, role, coach_id, invited_by, token_hash, send_count, last_sent_at)
  values ('00000000-0000-0000-0000-000000000001', 'new.coach@w2a.test', 'coach', '00000000-0000-0000-0000-000000000012',
          '00000000-0000-0000-0000-0000000000f1', w2a.h('tok-coach-1'), 1, now() - interval '1 hour')
  returning id, expires_at into v_id, v_exp;
  perform w2a.as_super();
  perform w2a.ok(v_exp between now() + interval '6 days 23 hours' and now() + interval '7 days 1 minute',
                 'a new invite expires after 7 days');
end $$;

do $$
declare n int; st text; c int;
begin
  -- The account is created (invite e-mail, magic link or OAuth): nothing is granted yet.
  insert into auth.users (id, email, email_confirmed_at) values ('d0000000-0000-0000-0000-00000000a0c1', 'new.coach@w2a.test', now());
  select count(*) into n from public.staff_roles where profile_id = 'd0000000-0000-0000-0000-00000000a0c1';
  select status::text into st from public.invitations where token_hash = w2a.h('tok-coach-1');
  perform w2a.ok(n = 0 and st = 'pending', 'creating the account does not consume a token invite');

  perform w2a.as_user('d0000000-0000-0000-0000-00000000a0c1');
  c := public.claim_my_invitations();
  perform w2a.as_super();
  select status::text into st from public.invitations where token_hash = w2a.h('tok-coach-1');
  perform w2a.ok(c = 0 and st = 'pending', 'claim_my_invitations() skips token invites (link only)');
end $$;

do $$
declare v jsonb; ok boolean := false; opened timestamptz;
begin
  begin
    perform w2a.as_user('d0000000-0000-0000-0000-00000000a0c1');
    perform public.staff_invite_view(w2a.h('tok-coach-1'), null);
  exception when insufficient_privilege then ok := true;
  end;
  perform w2a.as_super();
  perform w2a.ok(ok, 'staff_invite_view is server only (no EXECUTE for signed-in users)');

  perform w2a.as_service();
  v := public.staff_invite_view(w2a.h('tok-coach-1'), 'd0000000-0000-0000-0000-00000000a0c1');
  perform w2a.as_super();
  select opened_at into opened from public.invitations where token_hash = w2a.h('tok-coach-1');
  perform w2a.ok((v ->> 'found')::boolean and v ->> 'status' = 'pending' and v ->> 'role' = 'coach'
                 and (v ->> 'email_matches')::boolean and v ->> 'email_hint' like 'n%@w2a.test'
                 and v ->> 'email_hint' not like '%new.coach%',
                 'the link view shows club, role, status and a masked e-mail');
  perform w2a.ok(opened is not null, 'opening the link records opened_at');
  perform w2a.as_service();
  v := public.staff_invite_view(w2a.h('nope'), null);
  perform w2a.as_super();
  perform w2a.ok(not (v ->> 'found')::boolean, 'an unknown token is not found');
end $$;

do $$
declare ok boolean := false;
begin
  perform w2a.as_user('00000000-0000-0000-0000-0000000000f4');  -- a parent, other e-mail
  begin
    perform public.staff_invite_accept(w2a.h('tok-coach-1'));
  exception when others then ok := sqlerrm like '%WRONG_ACCOUNT%';
  end;
  perform w2a.as_super();
  perform w2a.ok(ok and not exists (select 1 from public.staff_roles where profile_id = '00000000-0000-0000-0000-0000000000f4' and role = 'coach'),
                 'another account cannot accept the invite');
end $$;

do $$
declare r1 jsonb; r2 jsonb; n int; cp uuid; st text; org uuid;
begin
  perform w2a.as_user('d0000000-0000-0000-0000-00000000a0c1');
  r1 := public.staff_invite_accept(w2a.h('tok-coach-1'));
  r2 := public.staff_invite_accept(w2a.h('tok-coach-1'));
  perform w2a.as_super();
  select count(*) into n from public.staff_roles
   where profile_id = 'd0000000-0000-0000-0000-00000000a0c1' and org_id = '00000000-0000-0000-0000-000000000001' and role = 'coach';
  select profile_id into cp from public.coaches where id = '00000000-0000-0000-0000-000000000012';
  select status::text into st from public.invitations where token_hash = w2a.h('tok-coach-1');
  select org_id into org from public.profiles where id = 'd0000000-0000-0000-0000-00000000a0c1';
  perform w2a.ok(n = 1 and r1 ->> 'role' = 'coach', 'accepting grants the role stored on the invite (coach)');
  perform w2a.ok(cp = 'd0000000-0000-0000-0000-00000000a0c1', 'the coach record is linked to the new login');
  perform w2a.ok(st = 'accepted' and org = '00000000-0000-0000-0000-000000000001', 'the invite is accepted and the club becomes current');
  perform w2a.ok((r2 ->> 'already')::boolean and n = 1, 'accepting twice is idempotent');
end $$;

do $$
declare ok boolean := false;
begin
  perform w2a.as_user('00000000-0000-0000-0000-0000000000f4');
  begin
    perform public.staff_invite_accept(w2a.h('tok-coach-1'));
  exception when others then ok := sqlerrm like '%ALREADY_USED%';
  end;
  perform w2a.as_super();
  perform w2a.ok(ok, 'an accepted invite cannot be used by anyone else');
end $$;

-- Expired, revoked, renew (new token kills the old link), throttle.
do $$
declare ok1 boolean := false; ok2 boolean := false; v jsonb; r jsonb; ok3 boolean := false; vold jsonb; vnew jsonb;
begin
  insert into auth.users (id, email, email_confirmed_at) values ('d0000000-0000-0000-0000-00000000a0c2', 'late.coach@w2a.test', now());
  insert into public.invitations (org_id, email, role, invited_by, token_hash, expires_at, last_sent_at)
  values ('00000000-0000-0000-0000-000000000001', 'late.coach@w2a.test', 'coach', '00000000-0000-0000-0000-0000000000f1',
          w2a.h('tok-late'), now() - interval '1 minute', now() - interval '8 days');
  perform w2a.as_service();
  v := public.staff_invite_view(w2a.h('tok-late'), null);
  perform w2a.as_super();
  perform w2a.ok(v ->> 'status' = 'expired', 'a pending invite past its date shows as expired');

  perform w2a.as_user('d0000000-0000-0000-0000-00000000a0c2');
  begin
    perform public.staff_invite_accept(w2a.h('tok-late'));
  exception when others then ok1 := sqlerrm like '%EXPIRED%';
  end;
  perform w2a.as_super();
  perform w2a.ok(ok1 and not exists (select 1 from public.staff_roles where profile_id = 'd0000000-0000-0000-0000-00000000a0c2'),
                 'an expired invite is refused');

  -- The invitee asks for a new one (server), once a day.
  perform w2a.as_service();
  r := public.staff_invite_request_renewal(w2a.h('tok-late'));
  v := public.staff_invite_request_renewal(w2a.h('tok-late'));
  perform w2a.as_super();
  perform w2a.ok((r ->> 'notify')::boolean and not (v ->> 'notify')::boolean
                 and r ->> 'invited_by' = '00000000-0000-0000-0000-0000000000f1',
                 '"Ask for a new invite" notifies the inviter once a day');

  -- Cross-tenant renew is refused.
  perform w2a.as_user('b0000000-0000-0000-0000-00000000a0b1');
  begin
    perform public.staff_invite_renew((select id from public.invitations where token_hash = w2a.h('tok-late')), w2a.h('tok-late-b'));
  exception when others then ok2 := sqlerrm like '%NOT_FOUND%';
  end;
  perform w2a.as_super();
  perform w2a.ok(ok2, 'cross-tenant: another club''s admin cannot renew this invite');

  perform w2a.as_user('00000000-0000-0000-0000-0000000000f1');
  r := public.staff_invite_renew((select id from public.invitations where token_hash = w2a.h('tok-late')), w2a.h('tok-late-2'));
  begin
    perform public.staff_invite_renew((select id from public.invitations where token_hash = w2a.h('tok-late-2')), w2a.h('tok-late-3'));
  exception when others then ok3 := sqlerrm like '%TOO_SOON%';
  end;
  perform w2a.as_super();
  perform w2a.as_service();
  vold := public.staff_invite_view(w2a.h('tok-late'), null);
  vnew := public.staff_invite_view(w2a.h('tok-late-2'), null);
  perform w2a.as_super();
  perform w2a.ok(not (vold ->> 'found')::boolean and vnew ->> 'status' = 'pending', 'resend issues a new token: the old link stops working');
  perform w2a.ok(ok3, 'resending is throttled (30 s)');
  perform w2a.ok((select send_count from public.invitations where token_hash = w2a.h('tok-late-2')) = 1
                 and (select renewal_requested_at from public.invitations where token_hash = w2a.h('tok-late-2')) is null,
                 'resend counts the send and clears the renewal request');

  -- Revoked.
  perform w2a.as_user('00000000-0000-0000-0000-0000000000f1');
  update public.invitations set status = 'revoked' where token_hash = w2a.h('tok-late-2');
  perform w2a.as_super();
  perform w2a.as_user('d0000000-0000-0000-0000-00000000a0c2');
  ok1 := false;
  begin
    perform public.staff_invite_accept(w2a.h('tok-late-2'));
  exception when others then ok1 := sqlerrm like '%REVOKED%';
  end;
  perform w2a.as_super();
  perform w2a.ok(ok1, 'a revoked invite is refused');
end $$;

-- Org scoping of the table itself.
do $$
declare n int; ok boolean := false;
begin
  perform w2a.as_user('b0000000-0000-0000-0000-00000000a0b1');
  select count(*) into n from public.invitations where org_id = '00000000-0000-0000-0000-000000000001';
  begin
    insert into public.invitations (org_id, email, role, token_hash)
    values ('00000000-0000-0000-0000-000000000001', 'x@w2a.test', 'admin', w2a.h('tok-x'));
  exception when others then ok := true;
  end;
  perform w2a.as_super();
  perform w2a.ok(n = 0, 'cross-tenant: another club''s admin sees none of these invites');
  perform w2a.ok(ok and not exists (select 1 from public.invitations where token_hash = w2a.h('tok-x')),
                 'cross-tenant: another club''s admin cannot create an invite here');
end $$;

-- Test invites grant nothing and do not block a real invite.
do $$
declare r jsonb; n_before int; n_after int; ok boolean;
begin
  select count(*) into n_before from public.staff_roles where profile_id = '00000000-0000-0000-0000-0000000000f1';
  perform w2a.as_user('00000000-0000-0000-0000-0000000000f1');
  insert into public.invitations (org_id, email, role, invited_by, token_hash, is_test)
  values ('00000000-0000-0000-0000-000000000001', 'admin@dlang.test', 'coach', '00000000-0000-0000-0000-0000000000f1', w2a.h('tok-test'), true);
  insert into public.invitations (org_id, email, role, invited_by, token_hash, is_test)
  values ('00000000-0000-0000-0000-000000000001', 'admin@dlang.test', 'finance', '00000000-0000-0000-0000-0000000000f1', w2a.h('tok-real-admin'), false);
  r := public.staff_invite_accept(w2a.h('tok-test'));
  perform w2a.as_super();
  select count(*) into n_after from public.staff_roles where profile_id = '00000000-0000-0000-0000-0000000000f1';
  perform w2a.ok((r ->> 'is_test')::boolean and n_after = n_before, 'a test invite is accepted without granting anything');
  ok := public.consume_invitation((select id from public.invitations where token_hash = w2a.h('tok-test')), '00000000-0000-0000-0000-0000000000f1');
  perform w2a.ok(not ok, 'consume_invitation never consumes a test invite');
  delete from public.invitations where token_hash = w2a.h('tok-real-admin');
end $$;

-- Legacy invitations (no token, e.g. guest checkout) keep working at sign-up.
do $$
declare n int;
begin
  insert into public.invitations (org_id, email, role)
  values ('00000000-0000-0000-0000-000000000001', 'legacy.coach@w2a.test', 'coach');
  insert into auth.users (id, email) values ('d0000000-0000-0000-0000-00000000a0c3', 'legacy.coach@w2a.test');
  select count(*) into n from public.staff_roles where profile_id = 'd0000000-0000-0000-0000-00000000a0c3' and role = 'coach';
  perform w2a.ok(n = 1, 'legacy invitations without a token are still consumed at sign-up');
end $$;

do $$ begin perform w2a.ok(true, 'auth_mfa_invites suite finished'); end $$;
