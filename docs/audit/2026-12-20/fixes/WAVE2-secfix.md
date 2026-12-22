# WAVE2-secfix: invitation claim by confirmed e-mail (B1), SF1, SF2, SF3, SF5, SF6

The security review of wave 2 said NO-GO. This change fixes the blocker, B1, which is also live on production today, and the should-fix items SF1, SF2, SF3, SF5 and SF6.

## B1: what was wrong
`claim_my_invitations()` and `consume_invitation()` matched an invitation against `profiles.email`. The `profiles_update_self` policy lets every user edit that column. So a signed-in user could:
1. write a pending invite's address into their own `profiles.email`;
2. claim that invite: admin, coach or guardian, in any club.

The production bodies come from:
- `consume_invitation()`: `20250420104000_team_attendance.sql`;
- `claim_my_invitations()`: `20250420101400_family_multi_club.sql`.

The unapplied `20250420109300` re-created both bodies with the same flaw.

## What changed
**Migration `20250420109700_invite_claim_auth_email.sql`** works in both of these cases:
- applied alone on production, which has the schema up to `109100`;
- applied after `109300`/`109500`/`109600` in the wave 2 release.

Function bodies do not depend on which schema is present: the columns added by 109300 are read through `to_jsonb(row)`. Objects that need 109300 are created in guarded `do` blocks. The migration does the following:
- `auth_confirmed_email(uuid)` returns the confirmed address from `auth.users`, where `email_confirmed_at is not null`. Only the service role and definer functions can call it.
- `consume_invitation()` checks that address for `p_profile`. This covers the service-role call from `inviteSecondGuardian` for another profile. A test invite grants nothing.
- `claim_my_invitations()` checks the same address for the caller. It skips token invites and test invites.
- The trigger `trg_profiles_email_guard` (BEFORE INSERT/UPDATE OF email):
  - refuses a change by `authenticated`/`anon` unless the new value is the caller's own confirmed address, which keeps a sync from auth working;
  - leaves the service role, the auth system and SECURITY DEFINER functions unaffected.
  - No app code writes `profiles.email`. I checked with grep: the account page, onboarding, `handle_new_user` and person-delete do not.
- SF3: when 109300 is present, `staff_invite_accept()` uses `gc_auth_email()`, the confirmed address, and `staff_invite_view().email_matches` uses the confirmed address too.
- SF1: when `require_mfa_for_staff` exists, `msg_profile_is_office()` requires the club's MFA (aal2) whenever the profile is the caller.
- SF6: adds `billing_events.claimed_at`, a nullable column.

**`20250420109300` edited** (it is unapplied, so editing is allowed). It now has the same secure bodies, plus the SF1 gate. So applying 109300 after the hotfix does not reopen anything. I tested that order.

**App changes:**
- **SF2, `adminResetMfa`** (`src/lib/actions/auth.ts`). It now:
  - requires a `staff_roles` row in the admin's club;
  - refuses a person who is staff of another club (`OTHER_CLUB`);
  - needs the acting admin at AAL2 when the club requires MFA;
  - is audited;
  - e-mails the person at their confirmed address, in their language. New keys `authFlows.security.resetEmail.*` and `errors.otherClub|needsMfa` are in all 5 catalogs.
- **SF5, `src/lib/auth/auth-links.ts`.** On the Resend path, the lookup, `generateLink` and send run in `after()`. The GoTrue fallback (local/preview only) stays inline because it must set the PKCE cookie.
- **SF6, platform billing:**
  - `invoice.payment_failed` is ignored while the live subscription is active or trialing;
  - it is also ignored when the event is older than the last applied one;
  - the webhook claims each event with `upsert(..., { ignoreDuplicates: true })`, which runs `INSERT … ON CONFLICT DO NOTHING RETURNING`;
  - a retry re-claims with a conditional UPDATE (claim released, or lease of 5 minutes over); otherwise it answers 409.

## Tests
- `tests/db/invite_claim_auth_email.sql` (21 assertions). It covers:
  - the PoC: cross-tenant guardian and admin, and same-tenant admin, with legacy invites that have no token;
  - an already-tampered `profiles.email`;
  - `consume_invitation()` called by the service role;
  - confirmed address claims, unconfirmed does not;
  - the guard: self change refused, admin change refused, sync allowed, service role allowed;
  - grants;
  - the MFA gate in messaging;
  - token invites;
  - `staff_invite_accept()` with an unconfirmed address.
  - Before the fix it gives 9 FAIL; after the fix, 0.
- In `tests/db/auth_mfa_invites.sql`, the invitees now have confirmed addresses.
- Full DB suite: everything passes on the whole chain.
- **Hotfix alone:** schema up to 109100 plus 109700 only. These suites pass: the new suite, family_features, relative_invites, public_entry_consent, messaging, messaging_tenant_hardening, rls_test_suite, tenant_isolation, person_delete, team_attendance and rpc_tenant_isolation.
- **Order "hotfix first, then 109300/500/600":** these suites pass: the new suite, auth_mfa_invites, messaging and saas_billing.
- **Rollback:**
  - applying 109700 twice is idempotent;
  - after the rollback, the PoC test fails again (expected, B1 reopens);
  - rollback followed by re-apply gives 0 FAIL.
- Unit tests:
  - `tests/unit/secfix-auth.test.ts`: SF2 and SF5;
  - `tests/unit/saas-billing-webhook.test.ts`: SF6, using the fake Stripe and a fake `ignoreDuplicates`.
- `tsc`, `vitest`, lint and i18n strict all pass. i18n strict gives 0/0.

## Production hotfix (needs founder approval)
Run with the SQL editor or `psql` against production. Steps 1 and 2 change nothing.

**1. Read-only pre-check**
```sql
select max(version) from supabase_migrations.schema_migrations;          -- expect 20250420109100
select proname, position('from public.profiles where id = v_me' in prosrc) > 0 as matches_profile_email
  from pg_proc where proname = 'claim_my_invitations' and pronamespace = 'public'::regnamespace;  -- expect true (vulnerable)
select to_regprocedure('public.gc_auth_email()') is not null as gc_auth_email;        -- expect true
select count(*) filter (where status = 'pending') as pending_invites from public.invitations;
-- Forensics, counts only: was B1 used?
select count(*) as profiles_email_differs_from_auth
  from public.profiles p join auth.users u on u.id = p.id
 where p.email is distinct from u.email::citext;
select count(*) as invites_accepted_by_other_address
  from public.invitations i join auth.users u on u.id = i.accepted_by
 where i.status = 'accepted' and lower(u.email) <> lower(i.email::text);
```
If either forensic count is above 0, stop. List the rows with ids only (no e-mails) and review them with the founder before going on.

**2. Dry run.** Run it as the migration role, in one session:
```sql
begin;
\i supabase/migrations/20250420109700_invite_claim_auth_email.sql
-- the verify queries of step 4
rollback;
```

**3. Apply.** Use `psql -1 -v ON_ERROR_STOP=1 -f supabase/migrations/20250420109700_invite_claim_auth_email.sql`, then record the version:
```sql
insert into supabase_migrations.schema_migrations(version, name) values ('20250420109700', 'invite_claim_auth_email') on conflict do nothing;
```
Ordering: the wave 2 release then applies 109300, 109500 and 109600, which sort lower than 109700. Use `supabase db push --include-all` or apply them by hand. 109300 is safe after 109700.

**4. Verify**
```sql
select position('auth_confirmed_email' in prosrc) > 0 from pg_proc where proname in ('claim_my_invitations','consume_invitation') and pronamespace = 'public'::regnamespace;  -- 2 x true
select tgname from pg_trigger where tgname = 'trg_profiles_email_guard';                                 -- 1 row
select has_function_privilege('authenticated','public.auth_confirmed_email(uuid)','execute');            -- false
select column_name from information_schema.columns where table_name = 'billing_events' and column_name = 'claimed_at';  -- 1 row
```

**5. Exploit re-test.** It runs inside a transaction that is rolled back, so nothing persists. Replace `<a parent profile id>` with a real parent's profile id. The invite uses a synthetic address.
```sql
begin;
insert into public.invitations (org_id, email, role)
  select id, 'b1-retest@invalid.test', 'admin' from public.organizations limit 1;
select set_config('request.jwt.claims', json_build_object('sub','<a parent profile id>','role','authenticated')::text, true);
set local role authenticated;
do $$ begin
  update public.profiles set email = 'b1-retest@invalid.test' where id = auth.uid();
  raise notice 'FAIL: profile e-mail was writable';
exception when insufficient_privilege then raise notice 'PASS: %', sqlerrm; end $$;
select public.claim_my_invitations() as claimed;   -- expect 0
rollback;
```

## Rollback
Run `docs/audit/2026-12-20/fixes/rollback/20250420109700_rollback.sql` with `psql -1 -f`. **On the hotfix-alone schema it reopens B1.** In the wave 2 case, it only removes the profile e-mail guard, because 109300 carries the secure bodies. Revert the app changes with the release.

## Founder actions and residual risks
- Approve the production hotfix, steps 1 to 5. Do it today: production is exploitable now. There are 0 pending invites, so the window is small, but it is real.
- Leftovers I did not change:
  - The guardian-consent functions (`105900`, `106500`, `108400`, `108800`) also accept `profiles.email` as an alternative to `gc_auth_email()`. With the guard in place, that column can only hold the address given at sign-up, which may be unconfirmed, or a confirmed one. Follow-up: drop the alternative.
  - `handle_new_user()` consumes legacy invites at sign-up using the not-yet-confirmed auth address. This is safe only while e-mail confirmation is on in Supabase Auth, so keep it on.
