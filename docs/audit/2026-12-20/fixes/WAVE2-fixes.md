# Wave 2 fixes, 2026-12-20: OPS-21, AUTH-19, AUTH-15, AUTH-13, AUTH-09/OPS-19, OPS-13, WEB-09, WEB-27, OPS-25/SEC-19, OPS-27

Owner: payments-engineer (with backend and auth scope for this wave). Scope: staging and local only.
Nothing is committed, deployed or run on production. The production database was read only, with counts and flags and no personal data.
Hand-off: security-reviewer (every change), privacy-compliance-officer (OPS-25/SEC-19, OPS-27), qa-test-engineer (UI walk-through of the invitations, camp publishing and login flows).

## 1. Findings and changes

### OPS-21 (P1): duplicate `payments` rows per Stripe PaymentIntent
**Cause.** The rows on DL-2026-0228 are not webhook double inserts. The 6 `succeeded` rows carry 6 different PaymentIntent and charge ids (`pi_<x>_1` / `pi_<x>_2`, `ch_<x>_1` / `ch_<x>_2`). They are synthetic: another agent's webhook test posted two separate payments for each run. Both `checkout.session.completed` and `payment_intent.succeeded` call `apply_stripe_payment` for the same PI. That function was already idempotent per PI: it ran an `exists` check, and `payments_stripe_pi_uidx` existed in prod and local. There was still a real race, though. The two events arrive about 0.5 s apart, so two concurrent calls could both pass the `exists` check. The loser then hit a `unique_violation`, which returned a webhook 500 and made Stripe retry. A charge recorded under a second PI id was also not caught.

**Production (read-only, 2026-12-20).** There are 0 duplicate positive rows per PI and 0 per charge. Production holds 0 Stripe payment rows at all.

**Changes.**
- `supabase/migrations/20250420108200_payments_auth_wave2.sql`:
  - Adds the unique partial index `payments_stripe_charge_uidx (stripe_charge_id) where stripe_charge_id is not null and amount_chf > 0`. It is created only if no duplicates exist; otherwise it raises a notice.
  - Replaces `apply_stripe_payment`. The base is the **production** definition (md5 `454a806c…`, identical to local). Only three things change:
    - `pg_advisory_xact_lock` per PI;
    - a known charge also counts as a duplicate;
    - `insert … on conflict do nothing`, which returns `duplicate: true` instead of raising.
  - Grants are unchanged: `service_role` only.
- `src/lib/payments/stripe-webhook.ts`: `duplicate: true` returns `processed` with "payment already recorded". The overpayment alert is not sent a second time.

### AUTH-19 (P1): invitation send failures
`src/lib/auth/invitations.ts`:
- Every error has a code and a translated message under `adminInvitations.errors.*`. Raw GoTrue and Postgres text is only logged (`logError`).
- If the e-mail fails and no account exists, the just-created `pending` row is deleted (scoped by id, org and pending status), so no orphan row is left. The message then says no invitation was created.
- `uniq_invitations_pending` maps to `ALREADY_PENDING` ("use Resend").
- New `resendInvitation(id)`: admin only, RLS read and org-pinned. It re-sends the e-mail or links an existing account, and renews `expires_at`.
- `revokeInvitation` returns translated errors.

UI:
- `src/app/(admin)/admin/invitations/invite-row-actions.tsx` (new): Resend and Revoke buttons on pending rows, wired into `page.tsx`.
- `src/lib/actions/team-attendance.ts`: `invitePlayer` uses the new `code`.

### AUTH-15 (P2): expired or invalid e-mail link
- `src/app/auth/callback/route.ts`: errors from `verifyOtp` and `exchangeCodeForSession` are now checked. So are GoTrue's `?error=` and `?error_code=` and a callback with no token.
  - A visitor who is not signed in goes to `/login?error=link`, and a safe `redirect` is kept.
  - A visitor who is already signed in continues as before.
- `src/app/(auth)/login/page.tsx`: `?error=link` shows the existing `auth.linkExpired` message.

### AUTH-13 (P3): `/join` sign-out
`src/app/join/page.tsx`: the GET link is replaced by a `<form method="post" action="/auth/signout">`.

### AUTH-09 / OPS-19 (P2/P3): raw English error text
- Login page: shows `auth.errorGeneric`, or the new `auth.errorRateLimited` on HTTP 429. The raw message only goes to `console.warn`.
- `src/lib/actions/invoice.ts`: every user-facing string now comes from `invoices.actionErrors.*`. Zod issues are mapped to keys that name the field and line by `src/lib/billing/invoice-form-errors.ts` (new, pure). For example, "Line 2: enter a description." DB errors map to `billing.errors.*` or go to the log with a generic message.

### OPS-13 (P2): camps that cannot be booked
New pure rules in `src/lib/camps/logic.ts`:
- `editionBookable`: the week needs an active price option (its own or a camp-wide one) and the camp needs an active age group.
- `campPublishIssues`: the reasons that block publishing.

Publishing checks:
- `src/lib/camps/publish-check.ts` (new).
- `src/lib/actions/programs.ts`: `setProgramStatus('published')`, and `updateProgram` on the transition to published, refuse a camp that has weeks or options but no active age group or price option. The translated reason is under `camps.errors.publish.*`. A new camp with no weeks yet can still be published, because there is nothing to book.
- `src/lib/actions/camps.ts`: a week can only be saved as published if the camp has an active age group. Age groups are camp-wide, so they can be created first. Weeks are drafts by default.

Public pages hide such weeks gracefully:
- `src/lib/camps/data.ts`: `loadCamp` (public, member and basket) and `listSeasonCamps` drop weeks that cannot be booked. The camp page then shows the existing "no weeks" note instead of a dead-end basket.
- `src/lib/data/club-hub.ts`: hides the card.

Production check: all 6 published camps have age groups and price options on every live week, so nothing visible changes in production.

### WEB-09 (P1): a camp stays open while any week is open
- `campOpenFromEditions` (pure).
- `src/lib/data/public-registration.ts:46`: for `kind = 'camp'` with published weeks, the window comes from the weeks. The programme close date only applies to camps without weeks.
- `src/lib/data/club-hub.ts:40`: `isOpenCamp(row, now, today, weeks?)` lists a camp while any bookable week is open and not finished. Without weeks it behaves as before.
- Prod `dlang-summer-camp-2027` (close 16 Jul 2027, 3 live weeks) therefore stays listed and bookable after 16 Jul. The camp page (`getPublicCamp`) already used the week windows. **No data change is needed.** Setting the programme close date to null remains optional tidying.

### WEB-27 (P2): slug lookup pinned to the host's organisation
- `src/lib/tenant/public-scope.ts` (new): `hostPinnedOrgId(tenant)` gives the org for `subdomain` and `custom_domain` hosts. Platform hosts (`default` / `fallback`) stay unpinned, and an ambiguous slug finds nothing (`maybeSingle`).
- Applied in `getPublicProgram`, `getPublicCamp`, `getPublicSelection` (`src/lib/selection/data.ts`) and `submitRegistration` (`src/lib/actions/registration.ts`). The pages keep their `orgMatchesTenant` check.

### OPS-25 / SEC-19 (P2): audit of document downloads and medical views
- `src/lib/audit/sensitive-read.ts` (new): `auditSensitiveRead()` writes one `audit_logs` row through the existing `writeAudit`.
  - Recorded: actor, the record's org, the action, the target table and id, and the time. `acting_mode` is filled by the existing trigger.
  - `new_data` holds only `{ttl_s}` or `{scope, view}`. No medical content and no file name.
- `src/lib/actions/documents.ts` `getDocumentUrl`: writes `document.download` before signing. Its errors are translated (`adminDocuments.errors.*`).
- `src/lib/data/athletes.ts` `getAthleteDetail`: writes `medical.view` when the full record or the coach safety summary is returned (scope `full` / `safety`).
- `src/lib/data/parent.ts` `getChildProfile`: writes `medical.view` for the guardian view.

### OPS-27 (P1): media and photo consent separate and optional
Production `consent_forms` (counts and flags only): there are 3 forms, all for `dlang`.

| key | is_required | body length |
|---|---|---|
| `health` | true | 54 |
| `media` | **false** | 64 |
| `terms` | true | 50 |

Media consent is already optional in production, so **`prod-data-consent.sql` is not needed and was not created**. Flag for privacy-compliance-officer: the three bodies are only 50–64 characters long. Check that they hold the real wording and not a placeholder.

Code changes:
- `src/lib/consents/media.ts` (new): `isMediaConsentKey` and `consentRequired`. Media and photo keys are never required.
- Applied in the public registration consents, the camp consents (single and basket checks), the server-side required check in `submitRegistration`, and onboarding "accept required consents" (`src/lib/auth/onboarding.ts`).
- Admin side (`src/lib/actions/consents-admin.ts` and `consent-manager.tsx`):
  - publishing or toggling a media form to required is refused with a translated message;
  - a form can only be made required if it has a body of at least 10 characters;
  - toggle errors are now shown.

Migration:
- Existing media forms are set to optional. This affects 0 production rows and 1 local seed row.
- New trigger `trg_consent_forms_media_optional`:
  - INSERT stores the form as optional, because the column default is `true`;
  - UPDATE to required, or re-keying a required form, raises `MEDIA_CONSENT_OPTIONAL`.
- `supabase/seeds/seed.sql:40`: the media seed is now `is_required=false`.

### Catalogs
44 new keys in en, fr, de, it and es, added by a script that re-reads each JSON just before writing, then `npm run -s i18n:sync`:
- `auth.errorRateLimited`
- `invoices.actionErrors.*`
- `adminInvitations.errors.*`, `resend`, `revoke`, `resent`, `revoked`, `revokeConfirm`
- `camps.errors.publish.*`
- `adminDocuments.errors.*`
- `adminConsents.errors.*`

The column header reuses `common.actions`.

## 2. Test results (exact)

| Check | Result |
|---|---|
| `PGPASSWORD=postgres PGHOST=localhost PGUSER=postgres DB_TEST_PREFIX=zzw2 bash scripts/db-test.sh` | **79 suites passed, 6213 assertions, 111 migrations, 0 failures**. New `tests/db/payments_auth_wave2.sql`: **17/17**. It covers: the index exists; replaying both events records 1 row and 1 audit row; the same charge under another PI is a duplicate; the index refuses a second positive row for the charge; the refund row still works; two real PIs give 2 rows; a cross-tenant connected account gives `ACCOUNT_MISMATCH`; a signed-in finance user cannot call the function; another club's finance user sees 0 rows; the seeded media form is optional; update to required is refused; inserts are coerced to optional; other forms can still be required; re-keying is refused; another club's admin cannot change the forms. All `zz*` databases were dropped. |
| Concurrency (throwaway PG16, two sessions, same PI) | Session 1 applies and keeps its transaction open for 2 s. Session 2 waits on the advisory lock and returns `duplicate=true`. Result: **1 row**. |
| Migration idempotency | Applied twice in one transaction on local Supabase: exit 0. Re-applied after the rollback on a throwaway DB: no errors. |
| Rollback script `rollback/20250420108200_rollback.sql` | On a throwaway DB, the function md5 returns to `454a806c59fc1e6b9a0cb325035a8690` (production), the index is gone and the trigger is gone. |
| `npx vitest run` | **110 files, 1679 tests passed, 0 failed**. New tests: `tests/unit/payments-auth-wave2.test.ts` (16) and `tests/unit/auth-wave2.test.ts` (9). Updated: `tests/unit/website-public-api.test.ts`, whose fixture gains active age groups because an incomplete camp is now correctly hidden. |
| `npx tsc --noEmit` | **0 errors** |
| `npm run -s i18n:sync && node scripts/i18n-check.mjs --strict` | **0 errors, 0 warnings** |
| `npm run lint` | Not run: ESLint 9 finds no `eslint.config.*`, because the concurrent dependency upgrade is mid-way. |
| `npm run build` | Not run, as instructed. |
| Local Supabase (127.0.0.1:54322) | Migration applied (not recorded in `schema_migrations`, like waves 1 and 2): index present, media `is_required=f`, grants `{postgres, service_role}`. |

## 3. Production steps (after founder approval only)
1. Run a security-reviewer pass on the migration and the diff. Run a privacy-compliance-officer pass on OPS-25 and OPS-27.
2. Re-check that the production `apply_stripe_payment` is unchanged: `select md5(pg_get_functiondef('public.apply_stripe_payment'::regproc))` must be `454a806c59fc1e6b9a0cb325035a8690`.
3. Check there are no duplicates (must be 0): `select count(*) from (select stripe_charge_id from payments where stripe_charge_id is not null and amount_chf>0 group by 1 having count(*)>1) x`.
4. Apply `20250420108200_payments_auth_wave2.sql` after `20250420108000` and `20250420108100` (waves 1 and 2).
5. Deploy the code together with the migration. The code does not depend on the migration: without it, idempotency per PI still holds.
6. Smoke tests:
   - one invitation to a test address;
   - an expired link must show the message;
   - `/join` sign-out;
   - one document download, then check `audit_logs` for `action='document.download'`;
   - camp pages for the three summer weeks.
7. Before inviting the four coaches, send one test invitation to check production SMTP. A failure now leaves no pending row.

No production data SQL is required for this wave.

## 4. Rollback
- **Code:** revert the files listed in section 1. No data depends on them.
  - Audit rows that were already written stay.
  - Deleted failed-send invitation rows were never usable.
- **DB:** run `docs/audit/2026-12-20/fixes/rollback/20250420108200_rollback.sql`. It drops the trigger, the trigger function and the charge index, and restores the production `apply_stripe_payment` verbatim, with the same grants.
  - Media forms switched to optional are deliberately not switched back. Production had 0 such rows.
- **Seed:** revert `supabase/seeds/seed.sql:40` (local and demo only).

## 5. Follow-ups (not done)
- Other direct `inviteUserByEmail` callers keep their own error handling and were outside AUTH-19's scope: `src/lib/actions/guardians.ts`, `src/lib/camps/checkout-helpers.ts`, `src/app/(admin)/admin/import/actions.ts`.
- `src/lib/actions/documents.ts` upload and delete still return English strings ("Admins only", "File too large"). The same applies to `publishConsentVersion`'s zod message.
- Delete the synthetic Stripe rows on local DL-2026-0228 if the local finance dashboard should be reconciled. They are local only.
- Consent wording: production bodies are 50–64 characters long. privacy-compliance-officer to confirm the final texts in French and German.
