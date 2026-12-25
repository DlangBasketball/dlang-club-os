# ENG / SCALE / OPS fixes (audit 2026-12-20)

Owner: backend-db-engineer. These changes are staged in the working tree only. Nothing has been committed, deployed or applied to production.
Items: ENG-10, SCALE-04, SCALE-09, ENG-05 (announcement opt-out), ENG-11/OPSX-04 (crons), OPSX-02 (health version), OPSX-14 (smoke test), PERF-13 (club-admin counts).

## 1. Changes

### ENG-10: parents counted as staff in messaging
- Production check (read-only, counts only): `staff_roles` holds `admin` 1 and `coach` 1. There are **no `parent` rows**, so the finding stays P1 and does not need to be raised to P0.
- In the migration `supabase/migrations/20250420108100_messaging_tenant_hardening.sql`, "staff" now means `role in ('admin','finance','coach')`. The enum also has `parent` and `player`. The following functions are fixed:
  - `msg_profile_is_staff`: decides the thread side, recipient lists and staff-only message powers. Every `msg_*` function inherits the fix.
  - `msg_contacts`: the staff contacts offered to everyone.
  - `club_alert_recipients`: audiences `all` and `staff`.
  - `org_within_limit` and `capture_usage_snapshot`: staff seats and billed seats.
  - `src/lib/platform/features.ts` `countUsage('staff')`: the app-side seat count.
- I checked every other function that reads `staff_roles` in the production catalog (27 functions). None of the following affects access, so they are unchanged:
  - Already role-filtered: `msg_conversation_audience`, `bk_enqueue_notifications`, `club_request_notify_ids`, `staff_hours`, `staff_save_time_entry`, `available_modes`, `current_active_mode`, `has_role`.
  - Conservative "already has an account" refusals, where counting parents is harmless: `training_guest_checkout`, `player_self_join`, `provision_tenant`.
  - Display only: `platform_tenant_overview`, `session_context`.
  - No RLS policy references `staff_roles` directly (checked with `pg_policies`).
- I added no constraint, trigger or data cleanup on `staff_roles`. The `parent` rows are a documented and tested mechanism: person-delete detaches them and restore re-inserts them (`tests/db/person_delete.sql`). Production has none anyway.

### SCALE-04: host tenant vs session tenant
- `src/lib/tenant/host-guard.ts` adds a pure function, `decideHostAccess`. It returns `wrong_club` only when the host names a club (subdomain or custom domain resolved to an org id) and that club is not the session's `profiles.org_id`. Platform hosts, unknown hosts and sessions without a club pass.
- `requireAuth()` in `src/lib/auth/get-user.ts` redirects to `/auth/wrong-club` on a mismatch. Every app layout (admin, coach, parent, player, board, switch-mode) reaches it through `requireRole` or `requireArea`.
- The new page `src/app/auth/wrong-club/page.tsx` (with `switch-club-button.tsx`) offers three actions:
  - "Switch to {host}": shown only with an active `org_memberships` row, and uses the existing `switchOrg` action.
  - "Open {own}": links to the user's own club host.
  - "Sign out".
  - The page shows no data from the session's club except its name. It lives under `/auth`, which is reserved and public, so `RESERVED_SEGMENTS` and `site_path_reserved()` need no change.
- New `hostGuard.*` catalog keys in en, de, fr, it and es were added by a script that re-reads each JSON file just before writing it. `npm run -s i18n:sync` was then run.

### SCALE-09: one source of truth for new-club configuration
- New SQL functions `country_default_timezone(country)` and `country_default_languages(country)` mirror `COUNTRY_TIMEZONE` and `defaultLanguagesForCountry` in `src/lib/i18n/config.ts`. `tests/unit/tenant-config-sync.test.ts` parses the migration and fails if the two drift apart.
- `provision_tenant` now writes the same values to both `organizations` and `app_settings`:
  - time zone, derived from the country;
  - default locale: the chosen one, or the country's first language when none is given;
  - language list: the chosen locale first, then the country's languages.
  - It also sets `organizations.plan = plans.code`.
- Plan: entitlements read `subscriptions.plan_code` (`src/lib/platform/features.ts`), so that is the source of truth.
  - `organizations.plan` now mirrors it via the trigger `trg_subscriptions_sync_org_plan` on insert or plan change.
  - The `founding` marker is never overwritten, because the AI add-on entitlement reads it.
  - `organizations_plan_check` is widened from a fixed list to the plan-code format, so plan codes such as `club` and `academy` fit.
  - A one-off backfill aligns rows that disagree. On production this is a no-op: the only org is `founding`/`academy`.
- Not done (frontend-owned): translating the signup UI (`src/app/signup/signup-form.tsx`).

### ENG-05: announcement e-mails honour opt-out
- New pure helper `src/lib/notifications/announcement-recipients.ts`. `broadcastAnnouncement` in `src/lib/actions/notifications-admin.ts` now sends the e-mail only when all of these hold:
  - the admin ticked e-mail;
  - the person has an address;
  - their `notification_preferences` allow e-mail for `announcements` (default on);
  - at least one of their family links has `receives_emails` set.
- The in-app notification is still always recorded.
- Quiet hours are deliberately not applied. The broadcast is sent once, so a quiet-hours rule would drop the e-mail rather than delay it.

### ENG-11 / OPSX-04: crons in `vercel.json`
- `/api/messaging/cron` runs every 5 minutes (`*/5 * * * *`, maxDuration 60). `/api/platform/cron/usage` runs daily at 02:55 UTC. Both keep the existing `Authorization: Bearer $CRON_SECRET` check, which Vercel Cron sends automatically.
- **A cadence under one day needs Vercel Pro** (Pro is what `docs/ops/DEPLOY.md` and `ARCHITECTURE_DEPLOYMENT.md` specify). On Hobby the deployment is rejected; in that case change the schedule to a daily one (e.g. `0 6 * * *`) or use an external scheduler.
- I corrected the "hourly" comment in `src/app/api/club-admin/cron/route.ts`. That job actually runs daily.

### OPSX-14 / OPSX-02: smoke test and health version
- `scripts/deploy/smoke-test.sh` now parses the health JSON with jq, falling back to node. It fails unless the top-level `status` is `ok` and `checks.database.status` is `ok`.
  - `ALLOW_DEGRADED=1` is for local runs only.
  - `EXPECT_VERSION=<sha>` makes it fail unless health reports that version.
  - It also checks `/join`, and `/register/$REGISTER_SLUG` when that variable is set.
  - The only POST is still the unsigned-webhook rejection check.
- In `next.config.mjs`, `APP_VERSION` and `GIT_SHA` are inlined at build time when they are set. Vercel `--build-env` values are not visible to functions at runtime, which is why prod showed `version: "dev"`. Deploy from the git archive with:
  `vercel deploy --prod --build-env APP_VERSION=$(git rev-parse --short HEAD) --build-env GIT_SHA=$(git rev-parse HEAD)`
  and then run `EXPECT_VERSION=$(git rev-parse --short HEAD) scripts/deploy/smoke-test.sh https://app.dlangbasketball.ch`.

### PERF-13: club-admin per-item counts and org filter
- In `src/lib/club-admin/data.ts`:
  - `listWaitlists` and `waitlistTargets` use one grouped RPC, `public.ca_capacity_taken(p_org, p_programs[], p_editions[])`. It is service-role only and enforces `org_id = p_org`.
  - Training-slot counts take one org-scoped read.
  - `parentWaitlist` computes the place in line from one org-scoped read.
  - Every service-role read in these loaders now has `.eq("org_id", orgId)`. The edition count, the programme count and the camp programme, price-option and age-group reads were the ones missing it.
- In `waitlistTargets`, the number of round trips is now constant (5 table reads plus 1 RPC) whatever the number of lists. `tests/unit/club-admin-counts.test.ts` asserts this.

## 2. Test results (2026-12-20, local)

| Check | Result |
|---|---|
| `PGPASSWORD=postgres PGHOST=localhost PGUSER=postgres DB_TEST_PREFIX=zzeng bash scripts/db-test.sh` | **78 suites, 6196 assertions, 110 migrations, exit 0** |
| New suite `tests/db/messaging_tenant_hardening.sql` | 53 passed, 0 failed |
| Migration re-applied on top of itself (throwaway DB) | exit 0 (idempotent) |
| Rollback file applied after all migrations (throwaway DB) | exit 0; `msg_profile_is_staff` back to the prod definition |
| `npx vitest run` | **104 files, 1642 tests passed** (QR-bill tests also green at run time) |
| `npx tsc --noEmit` | exit 0 |
| `npm run -s i18n:check -- --strict` | exit 1: 0 errors, 6 warnings. **All 6 are other agents' keys** (`adminConsents.keyPlaceholder` in de/fr/it/es, `adminDocuments.fallbackName` fr, `adminDocuments.file` it); none are `hostGuard.*` |
| `scripts/deploy/smoke-test.sh http://localhost:3000` (old local build, health `degraded`) | **now FAILS**: "readiness status is 'degraded' (expected ok)", exit 1; with `ALLOW_DEGRADED=1` it passes with warnings |
| Throwaway databases left behind | 0 |

The new DB suite covers:
- **Parent with a staff row:** a guardian with legacy `parent` and `player` `staff_roles` rows is not staff. They have no other family in their recipients, cannot message or start a thread with another parent, sit on the family side of office threads, are not a `staff` alert recipient and use no staff seat.
- **Real staff and roles:** admin, finance and coach remain staff, and the admin sees the parent as a guardian. The wrong-role case (a parent asking for `has_role('admin')`) is denied.
- **Cross-tenant:** the org B admin is not staff in org A, sees no org A contacts, cannot message org A staff and receives no org A alert.
- **Provisioning:**
  - A DE club gets Europe/Berlin, `de` and `{de,en}` in both tables, with plan `club` matching.
  - A FR club with no locale gets Europe/Paris and `fr`.
  - A plan change is mirrored to `organizations.plan`, and `founding` is kept.
  - A tenant admin cannot change `organizations.plan`.
  - The new admin cannot read org A's settings or subscription.
- **`ca_capacity_taken`:**
  - Its counts match the per-programme counts, and cancelled registrations are excluded.
  - It returns nothing to org B.
  - Signed-in users and anon cannot call it.

New unit tests: `tests/unit/host-guard.test.ts`, `tests/unit/require-auth-host.test.ts`, `tests/unit/announcement-opt-out.test.ts`, `tests/unit/tenant-config-sync.test.ts`, `tests/unit/club-admin-counts.test.ts`.

Not done: the e2e (Playwright) cross-host test from the SCALE-04 acceptance criteria. It needs a fresh build, and `npm run build` was not allowed in this session. Suggested e2e: sign in as the DLang admin on `riverside.localhost:3000`, expect `/auth/wrong-club` and no athlete names in the page.

## 3. Production apply steps (founder approval required)

1. Confirm a PITR timestamp or take a manual backup.
2. Re-check the definitions are unchanged since 2026-12-20: compare `pg_get_functiondef` of `msg_profile_is_staff`, `msg_contacts`, `club_alert_recipients`, `org_within_limit`, `capture_usage_snapshot` and `provision_tenant` against `docs/audit/2026-12-20/fixes/rollback/20250420108100_prod_functions.sql`.
3. Apply `supabase/migrations/20250420108100_messaging_tenant_hardening.sql` in one transaction, after `20250420108000_payment_fixes.sql`. Note: `organizations_plan_check` is dropped and re-added, which takes a brief lock on `organizations`.
4. Verify:
   - `select public.country_default_timezone('DE')` returns `Europe/Berlin`;
   - `select plan from organizations` still shows `founding` for DLang;
   - `select count(*) from staff_roles where role::text not in ('admin','finance','coach')` returns 0.
5. Deploy the app with `--build-env APP_VERSION=... --build-env GIT_SHA=...` (Vercel Pro is needed for the 5-minute cron). Run the smoke test with `EXPECT_VERSION`.
6. Check the cron: within 5 minutes, the Vercel Cron logs show `/api/messaging/cron` returning 200.

## 4. Rollback

- **App:** use Vercel Instant Rollback to the previous deployment. The old app works with the new DB functions, because their signatures are unchanged and `ca_capacity_taken` is unused by the old code.
- **DB:** apply `docs/audit/2026-12-20/fixes/rollback/20250420108100_prod_functions.sql`. It does three things:
  - restores the six production function definitions;
  - drops the trigger, `ca_capacity_taken` and the country helpers;
  - restores the narrow plan check only if every row fits it.
  - It was tested on a throwaway database after all migrations.
- **Crons:** remove the two entries from `vercel.json` and redeploy.

## 5. Hand-offs

- security-reviewer: the migration (security-definer functions, the service-only RPC, the widened check constraint) and the `requireAuth` host guard.
- frontend-engineer: the wrong-club page styling; translating the signup UI (SCALE-09 remainder).
- devops-sre: confirm Vercel Pro before merging the `*/5` cron, and adopt the `--build-env` deploy command.
- privacy-compliance-officer: the announcement opt-out now follows the user's preferences (ENG-05).
