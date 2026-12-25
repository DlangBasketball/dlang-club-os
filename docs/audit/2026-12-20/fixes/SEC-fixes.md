# Security fixes: SEC-01, SEC-02, SEC-22 and PAY-03

Date: 2026-12-20. Owner: backend-db-engineer. Status: implemented and tested locally (staging-ready).
**Not applied to production.** Production application needs founder approval (CLAUDE.md section 11) and a
security-reviewer pass on the migration.

## 1. What changed

### Database: `supabase/migrations/20250420107900_public_entry_hardening.sql` (additive, idempotent)

Base of every function body: the **production** definition (`pg_get_functiondef`, read-only). For
`register_public`, `register_camp` and `register_camp_basket` the production bodies are byte-identical to the latest
repo definitions (`20250420105900`, `20250420100100`, `20250420101200`); local Supabase is identical too. No
production-only logic had to be carried over for these three functions.

| Finding | Change |
|---|---|
| SEC-01 (P0) | New helper `pe_public_family(org, parent, family_name, membership)` used by the anonymous (public) path of all three functions. It **never updates** an existing family (the `phone` / `address` / `contact_name` overwrite is gone). If any family of the org with that contact e-mail has a sign-in (a `family_members` row, i.e. a guardian login, or `primary_contact_id`), it raises `SIGN_IN_REQUIRED` (P0001) before anything is written. An unclaimed family (no login) is reused as before, contact fields untouched. A new e-mail creates a family as before (`register_public`: column default; camps: `guest`). An advisory lock per (org, e-mail) stops two concurrent first submissions from creating two families. |
| PAY-03 (P1) | New helper `pe_match_athlete(org, family, child)`: on the public path the same child (same family, `bk_norm` first + last name, same DOB, not archived / erased; the rule `gc_resolve_children` already uses for signed-in parents) is reused instead of inserting a duplicate athlete. The existing checks then fire: `register_public` / `register_camp` raise `ALREADY_REGISTERED`; `register_camp_basket` returns `BASKET_INVALID` with the line code `ALREADY_REGISTERED`. No new invoice is created. Registrations were already unique per athlete (`registrations_athlete_program_uidx`, `registrations_athlete_edition_uidx`). |
| SEC-02 (P1) | `register_public`: EXECUTE revoked from `public`, `anon`, `authenticated`; granted to `service_role` only; the body refuses non-service callers (`is_service_caller()`), so the payload `ip` and `account_profile_id` can only come from the server. `anon` EXECUTE revoked from `billing_entity_set_online_payments` (admin-only RPC) and from all 58 SECURITY DEFINER trigger functions. The other anon-executable functions are classified in `SEC-02-anon-functions.md` and left alone (public RPCs and RLS helpers). |

Not added: a unique index on athletes `(family_id, name, dob)`. Production has 0 duplicate groups, but local has 1,
and admin create / CSV import paths insert athletes without this rule, so an index could break them. The
function-level reuse with the advisory lock covers the public path. Revisit as an expand / contract change if needed.

### App

| File | Change |
|---|---|
| `src/lib/actions/registration.ts` | `SIGN_IN_REQUIRED` maps to `registration.errors.signInRequired` with `signIn: true`; `ALREADY_REGISTERED` maps to `registration.errors.alreadyRegistered`. The hard-coded English messages (programme closed, missing agreements, VPC, generic) now use i18n keys. RPC errors are logged with `logError` (redacted) instead of `console.error`. |
| `src/lib/actions/camp-registration.ts`, `src/lib/actions/camp-basket.ts`, `src/lib/camps/validation.ts` | Public camp and basket checkout: `SIGN_IN_REQUIRED` maps to `camps.errors.db.SIGN_IN_REQUIRED` with `signIn: true` (also added to the `campErrorKey` code list). |
| `src/components/forms/sign-in-required.tsx` (new) | Sign-in link `/login?redirect=<this page>` (current path and query, validated by `isSafeNextPath`). |
| `src/app/register/[programSlug]/register-client.tsx`, `src/components/camps/camp-register.tsx`, `src/components/camps/basket/camp-basket.tsx` | Show the link under the error when `signIn` is set. The basket is kept in session storage, so it is still there after sign-in. |
| `src/messages/{en,fr,de,it,es}.json` (+ generated `en-GB.json`) | New keys `registration.errors.{signInRequired, signInLink, alreadyRegistered, vpcRequired, generic}` and `camps.errors.db.SIGN_IN_REQUIRED`. |
| SEC-22: `src/lib/auth/safe-next.ts` | `isSafeNextPath` now rejects any whitespace or control character (tab / CR / LF, which browsers strip, turning `/\t/host` into `//host`), Unicode separators, any backslash, `//`, `/%2F` / `/%5C` at the start, scheme-like first segments, empty strings and strings over 512 characters. As a final check the path must resolve to the same origin (WHATWG URL against a sentinel origin). New `safeRedirectPath(next, fallback)`. |
| `src/app/(auth)/login/page.tsx` | The local `safeRedirect` (the vulnerable check) is replaced by `safeRedirectPath`. An unsafe `redirect` is no longer forwarded into the magic-link callback URL. |
| `src/lib/public-entry/shared.ts` | `safeNext` delegates to `isSafeNextPath`, so login, auth callback, join, role switch and public entry share one rule set. |

### Tests

| File | Content |
|---|---|
| `tests/db/public_entry_hardening.sql` (new, 39 assertions) | anon / authenticated cannot execute `register_public` or the helpers; no SECURITY DEFINER trigger function is anon-executable; claimed family gives `SIGN_IN_REQUIRED` with contact fields, children and invoices unchanged (e-mail match is case-insensitive and trimmed); guest family attach works with contact fields unchanged; resubmission gives `ALREADY_REGISTERED` with no duplicate athlete, registration or invoice; another programme reuses the child; a new e-mail still creates family + invitation; the same rules for `register_camp` and `register_camp_basket`; cross-tenant: an e-mail known in another org neither matches nor changes that org's family, and org A camps are not bookable under org B. |
| `tests/db/public_entry_consent.sql` | The "account id from a client is never trusted" case now expects the non-service caller to be refused outright. |
| `tests/db/rpc_tenant_isolation.sql` | `register_public` removed from the anon allow-list (the allow-list check now enforces it). |
| `tests/unit/safe-next.test.ts` | 7 tests: the audit payloads (`/%09/`, `/%0a/`, `/%0d/`, `//`, `/%5C`, encoded slashes, `/\`) through `URLSearchParams` and `safeRedirectPath`, plus `safeNext` parity. |

## 2. Test results (2026-12-20, local)

| Check | Result |
|---|---|
| `scripts/db-test.sh` (throwaway Postgres 16, prefix `zzsec`, all databases dropped afterwards) | **76 suites passed, 6126 assertions, 108 migrations, 0 failures** |
| `tests/db/public_entry_hardening.sql` alone | 39 passed, 0 failed |
| `npx tsc --noEmit` | pass (0 errors) |
| `npx vitest run` | 1588 tests: **1584 passed, 4 failed**. The 4 failures are in `tests/unit/swiss-payments.test.ts` (3) and `tests/unit/billing-foundation.test.ts` (1), QR-bill code that the payments agent was editing at the same time (`src/lib/swiss-payments.ts`); none of the files touched here. `safe-next.test.ts` and `public-entry.test.ts`: 30 / 30 passed. |
| `npm run -s i18n:sync` then `node --no-warnings scripts/i18n-check.mjs --strict` | 0 errors, 0 warnings |
| Applied to local Supabase (127.0.0.1:54322) in one transaction | OK. `register_public`: anon false, authenticated false, service_role true. Anon-executable SECURITY DEFINER functions: 94 before, 36 after. |
| `npm run build` | Not run (instruction: the local app on :3000 must not be disturbed). |

## 3. Applying to production (after approval only)

Pre-checks (read-only):

```sql
-- Bodies must still match the captured rollback files (no new drift since 2026-12-20)
select md5(pg_get_functiondef('public.register_public(jsonb)'::regprocedure)),
       md5(pg_get_functiondef('public.register_camp(jsonb)'::regprocedure)),
       md5(pg_get_functiondef('public.register_camp_basket(jsonb)'::regprocedure));
```

Apply in one transaction:

```
psql "$PROD_DB_URL" -v ON_ERROR_STOP=1 -1 -f supabase/migrations/20250420107900_public_entry_hardening.sql
```

(or `supabase db push` with the normal migration pipeline). Deploy the app changes in the same release: the
old app works with the new database too (it shows a generic error instead of the sign-in link for
`SIGN_IN_REQUIRED`).

Post-checks:

```sql
select has_function_privilege('anon', 'public.register_public(jsonb)', 'execute')          as anon_reg,      -- false
       has_function_privilege('authenticated', 'public.register_public(jsonb)', 'execute') as auth_reg,      -- false
       has_function_privilege('service_role', 'public.register_public(jsonb)', 'execute')  as svc_reg;       -- true
select count(*) from pg_proc p join pg_namespace n on n.oid = p.pronamespace
 where n.nspname = 'public' and p.prosecdef and has_function_privilege('anon', p.oid, 'execute');            -- expected 46
```

Then a smoke test on staging: a public registration with a new e-mail (works), again with the same child
(ALREADY_REGISTERED), and with the e-mail of a test parent who has a login (sign-in message and link back).

## 4. Rollback

Function bodies as they were in production on 2026-12-20 (code only, from `pg_get_functiondef`):

- `docs/audit/2026-12-20/fixes/rollback/register_public.sql`
- `docs/audit/2026-12-20/fixes/rollback/register_camp.sql`
- `docs/audit/2026-12-20/fixes/rollback/register_camp_basket.sql`
- `docs/audit/2026-12-20/fixes/rollback/grants.sql` (restores the previous EXECUTE grants, including
  `register_public` to `anon` / `authenticated` and the trigger functions)

```
psql "$PROD_DB_URL" -v ON_ERROR_STOP=1 -1 \
  -f docs/audit/2026-12-20/fixes/rollback/register_public.sql \
  -f docs/audit/2026-12-20/fixes/rollback/register_camp.sql \
  -f docs/audit/2026-12-20/fixes/rollback/register_camp_basket.sql \
  -f docs/audit/2026-12-20/fixes/rollback/grants.sql
-- then, once nothing references them:
drop function if exists public.pe_public_family(uuid, jsonb, text, text);
drop function if exists public.pe_match_athlete(uuid, uuid, jsonb);
```

The four rollback files were dry-run on local Supabase inside a transaction that was rolled back: they apply
cleanly and restore `anon` EXECUTE on `register_public`. `grants.sql` skips functions that do not exist; local
lacks the production-only `member_offers_check_program()`, which is more drift.

Rolling back reopens SEC-01 / SEC-02 / PAY-03. Prefer rolling forward. The app changes can be reverted on their own;
they degrade to a generic error message.

## 5. Notes, residual risk and follow-ups

- **Production drift found:** `public.billing_entity_set_online_payments(uuid, boolean)` exists in production but in
  no repo migration. Its anon EXECUTE is revoked (guarded). The owner of that change should add it to a migration
  (devops-sre / payments-engineer).
- Unclaimed families (no login) are still reused by e-mail on the anonymous path. This covers both guest families and
  admin-created member families whose parents never signed in, because otherwise those parents could not register at
  all. Contact fields are never changed. The confirmation e-mail goes to the family's own address, and an invitation
  lets them claim the family. Someone who knows an unclaimed family's e-mail can still add a child and an invoice to
  it (the earlier behaviour, minus the overwrite). Closing that fully needs e-mail verification before the
  registration is attached (product decision).
- `family_id` is still returned by the RPCs, but only to the service-role server actions, which do not pass it to the
  browser. Anonymous direct RPC calls are no longer possible.
- The zod field messages in `registration.ts` ("First name is required", ...) are still English and outside this
  change's scope (i18n-localization follow-up).
- SEC-02 follow-ups (re-scope `TO public` policies, then revoke the RLS helpers from anon, default privileges, CI stub
  parity) are listed in `SEC-02-anon-functions.md`.
- Hand-offs: security-reviewer (migration and safe-next), privacy-compliance-officer (no new personal-data columns,
  but the claimed-family rule changes how guardian data is protected), frontend-engineer (sign-in link UI), and
  payments-engineer (duplicate-invoice prevention on the public path).

## 6. SEC-01b: medical details for a reused child (child-safety follow-up to PAY-03)

**Problem.** After PAY-03, the anonymous paths of `register_public`, `register_camp` and `register_camp_basket` reuse an
existing child (`pe_match_athlete`: same family, normalised name, DOB) and skipped the `athlete_medical` insert.
Allergies, conditions, medical notes or an emergency contact typed by a parent were silently dropped.

**Fix (same unreleased migration, edited in place: `supabase/migrations/20250420107900_public_entry_hardening.sql`,
section 1b).** For a reused child, the three RPCs call the new `public.pe_medical_update(org, athlete, child, parent,
program_ids[])`. It is SECURITY DEFINER, limited to `is_service_caller()`, and EXECUTE is granted to `service_role` only.
- If the child has **no** `athlete_medical` row, the row is created from the payload, as for a new child.
- If a row exists, it is **never overwritten** (anonymous caller). Each non-empty submitted field that differs from the
  stored value (`allergies`, `conditions`, `medical_notes`, emergency contact name or phone) produces:
  - one open `data_review_flags` row: `reason_code = 'MEDICAL_UPDATE_SUBMITTED'`, `entity_table = 'athletes'`,
    `entity_id = <athlete>`. `details` holds `fields` (field **names** only), `program_ids`, `submissions` and
    `source`. It has no medical values and no names. A resubmission while a flag is open merges into that flag
    (`on conflict` on `data_review_flags_open_uidx`), so it never fails on the unique index;
  - the submitted **values**, stored in a new table `public.athlete_medical_submissions` (one row per open flag,
    `unique(flag_id)`; the latest value wins per field on a merge).
- Unchanged values (after trimming) raise nothing.

**Why a separate table, not `details` and not `athlete_change_requests`.** The `data_review_flags` SELECT and UPDATE
policies allow `is_finance()`, which is admin or finance. Putting medical values in `details` would expose them to
finance (CLAUDE.md section 8: finance sees billing, never medical data). `athlete_change_requests` was ruled out for two
reasons: it has a different workflow (approve applies DOB/gender to `athletes`), and it allows one pending row per
athlete, which would collide with eligibility requests. The new table:
- has `org_id`, indexes, `enable` and `force row level security`, and RLS SELECT only for
  `org_id = current_org_id() and is_admin()`;
- blocks insert, update and delete for clients (`false`); only the definer function writes to it;
- revokes all access from `anon` and grants SELECT only to `authenticated`;
- has an `updated_at` trigger and an audit trigger. The values are redacted in `audit_logs` because
  `audit_sensitive_columns` now lists the table.

Defence in depth on the flag itself:
- the `data_review_flags` select and update policies now hide `MEDICAL_UPDATE_SUBMITTED` from non-admin staff;
- a BEFORE UPDATE trigger, `data_review_flags_medical_guard`, refuses a signed-in non-admin. This matters because
  `data_review_flag_resolve` is SECURITY DEFINER and finance can call it;
- when the flag is resolved, the trigger **deletes** the submitted values (data minimisation).

**Admin UI.**
- `src/lib/attendance/review-flags.ts`: `MEDICAL_UPDATE_SUBMITTED` is in the `people` group (admin only). `flagHref`
  links to `/admin/athletes/<id>/edit#medical`.
- `src/app/(admin)/admin/data-review/page.tsx` shows the translated label and hint from
  `adminAttendance.review.codes|hints.MEDICAL_UPDATE_SUBMITTED`.
- The athlete edit page (`src/app/(admin)/admin/athletes/[id]/edit/page.tsx`) shows a card with the submitted values
  above the medical form, together with the resolve form. The values are read through
  `getPendingMedicalSubmission` (`src/lib/data/athletes.ts`; RLS admin-only), and each read is audit-logged as
  `medical.view` with `scope: submission`.
- The new strings are in all 5 catalogs, and `i18n:sync` was run. `src/types/database.ts` was updated by hand.

**Tests.** `tests/db/public_entry_hardening.sql`, section 6, adds 32 assertions covering:
- a new child's medical details are stored;
- a reused child gets a flag, with no overwrite, in `register_public`, `register_camp` and the basket;
- the details hold no values or names, and the values are in the side table;
- a resubmission merges into the open flag (no unique-index failure);
- a reused child without an `athlete_medical` row gets one, with no flag;
- unchanged values raise no flag;
- the admin can read the flag and the values;
- finance, coach and parent cannot read the flag or the values; finance can still read the other flags;
- finance cannot resolve the flag, either through the RPC or with a direct update;
- an admin of another club cannot read or resolve it;
- nobody can insert into the side table directly;
- when the admin resolves the flag, the values are deleted;
- a refused submission (`ALREADY_REGISTERED`) leaves no flag.

Results:
- `scripts/db-test.sh`: 79 suites, 6245 assertions, all passed (the suite has 71).
- `npx vitest run`: 1682 passed, with a new unit test in `tests/unit/participants.test.ts`.
- `npx tsc --noEmit`: clean.
- `i18n-check --strict`: 0 errors, 0 warnings.
- The migration was re-applied to local Supabase (127.0.0.1:54322).

**Residual risk and follow-ups.**
- `anonymise_family` and person erasure do not yet delete `athlete_medical_submissions` rows. A pending submission
  stays until an admin resolves the flag. The row cascades on athlete or org delete, but not on anonymisation. Add a
  delete to the erasure path in the next migration (privacy-compliance-officer).
- Finance cannot see the flag, so it never sees `details.fields`. Admins see which kinds
  of field changed.
- Hand-offs:
  - security-reviewer: the new table, the policy change on `data_review_flags`, and the guard trigger;
  - privacy-compliance-officer: the new store of minors' health data and the retention rule (deleted on resolve);
  - frontend-engineer: the edit-page card.
