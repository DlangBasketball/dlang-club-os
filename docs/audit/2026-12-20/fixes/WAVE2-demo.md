# Wave 2 `demo`: demo sandbox clubs (N21) and 7/14-day payment reminders (N08)

Owner: backend-db-engineer. Branch `wave2/demo`, not pushed. Nothing has been applied to production or to the shared 54322 stack. Tests ran in throwaway `zzD*` databases.

## 1. What changed

### Migration `supabase/migrations/20250420109500_demo_orgs_and_dunning_claims.sql` (additive, idempotent)

- `organizations.is_demo boolean not null default false`. The trigger `trg_organizations_is_demo_guard` lets only the platform operator set or clear it: the service role, migrations or a platform admin. A club admin gets `42501 IS_DEMO_PLATFORM_ONLY`.
- Helpers: `is_demo_org(org)` and `is_reserved_demo_org_id(id)`. The reserved range is `0de3<slot>000-0000-4000-a000-000000000000`.
- `demo_logins` maps the demo admin, coach and parent user of each demo org. It is a platform table: platform admins can read it, only the service role can write it, and a guard accepts reserved demo orgs only.
- `platform_demo_wipe(org)` deletes every row of one org. It needs the service role, and the org must be `is_demo`, in the reserved range and have no platform-admin profile. It keeps the org row, `demo_logins`, `tenant_domains` and `platform_*`. Triggers and FK cascades are off (`session_replication_role = replica`) for that transaction only. Every table is then deleted explicitly by `org_id`, plus `family_members` through `families`.
- `dunning_run` v2 (N08):
  - demo orgs get nothing;
  - invoices with a card, TWINT or SEPA payment in progress are skipped: an open Checkout session, a completed session in the last 7 days, or a `pending` payment row;
  - unsent notices are claimed (`dunning_notices.send_claimed_at`, `FOR UPDATE SKIP LOCKED`), so two runs at the same time never e-mail the same notice;
  - `dunning_mark_sent` releases the claim when the e-mail failed;
  - a dry run (`p_dry_run`, read-only) now previews even while reminders are off.
- **Bug fixed (N08):**
  - Problem: "one step per run" let a second run on the same day send the next level. This happens with a cron retry plus the finance "run now" button. Any invoice already past 14 days got reminder 1 and reminder 2 the same day.
  - Fix: levels 2 and 3 now wait for the gap between thresholds (`level2_days - level1_days`, and so on), counted from `dunning_notices.notice_date`.
  - `tests/db/accounting.sql` was updated to the new spacing: run 2 is now 20 days later instead of the same day.
- `capture_all_usage_snapshots` skips demo orgs.
- `email_status` gets the new value `suppressed`.

### Seed script `scripts/demo/seed-demo-clubs.sql` and `scripts/demo/README.md` (staging and demo projects only)

- **Clubs:** four demo clubs:
  - `demo-basket`: basketball, FR. It has two entities: an Association that is QR-bill only, and a Sàrl that takes card and TWINT.
  - `demo-fussball`: football, DE.
  - `demo-volley`: volleyball school, IT.
  - `demo-tennis`: tennis with lessons, availability and bookings, EN.
- **Content of each club:**
  - sport pack, terminology and colours;
  - U8 to adult teams;
  - season with breaks;
  - schedule from −6 to +4 weeks;
  - attendance, RSVPs, camps with registrations;
  - invoices in every state, paid by QR-bill, card and TWINT.
- **Rebuild:** `demo_reset_org(org)` does the wipe, the re-seed and the re-link of logins in one transaction. Fixed ids use `demo_id(slot, kind, n)`. Data is synthetic only (`example.com`, `+41 00`, no photos).
- **Logins:** `scripts/demo/create-demo-logins.mjs` creates or rotates the demo logins `demo-<role>+<slug>@<DEMO_LOGIN_DOMAIN>`. Passwords are random and printed once to the operator console. It refuses to run without `DEMO_TARGET=staging`.

### App guards (server-side, dispatch layer)

- **E-mail:** `sendEmail()` now **requires** `orgId` (all 26 call sites updated). For a demo club it sends nothing and returns `suppressed`. `email_logs` gets status `suppressed`, error "suppressed (demo)". If the lookup fails, the e-mail is not sent and is retried later.
- **Push:** `deliverPush()` sends nothing for a demo club. There is no SMS channel in the code.
- **Stripe:** the new `getStripeForOrg(org)` replaces `getStripe()` everywhere a Stripe object is created: Connect, Checkout, PaymentIntent, autopay, refunds, shop and donations. A demo club only ever gets a test key: `STRIPE_DEMO_SECRET_KEY`, or the main key if that is a test key. Otherwise it gets `null`.
- **Crons:** the billing and accounting crons skip demo clubs.
- **Platform:**
  - `createCheckoutSession` refuses demo clubs (409);
  - demo clubs are left out of MRR, tenant KPIs and add-on revenue;
  - the tenant list still shows them, with `is_demo`.
- **Reset route:** `src/app/api/platform/cron/demo-reset/route.ts` uses `CRON_SECRET` and `src/lib/demo/reset.ts`. It runs one RPC (= one transaction) per org, for reserved demo orgs only. `vercel.json` runs it at `30 2 * * *` UTC: 03:30 Zurich in winter, 04:30 in summer.
- **Leads inbox:** `/platform/leads` has a new "Send demo access" button. It **drafts** the e-mail in FR, DE, IT, EN or ES, picks the demo club that matches the lead's sport, and gives a copy button. Nothing is sent or stored, and the draft never contains a password. New keys `platformLeads.demoAccess.*` and `status.suppressed` are in all 5 catalogs.

## 2. Tests

| Check | Result |
|---|---|
| `scripts/db-test.sh` (prefix zzD) | 89 suites, 7168 assertions, all pass; the migrations also apply to an empty DB |
| `tests/db/demo_sandbox.sql` (new, 40) | See the list below the table |
| `tests/db/payment_reminders_n08.sql` (new, 32) | See the list below the table |
| `tests/unit/demo-sandbox.test.ts` (20), `tests/unit/payment-reminders-n08.test.ts` (6) | Pass. They cover: e-mail, push and Stripe guards; platform billing and MRR; the reset runner; the draft; the reminder e-mail per entity (Association: IBAN and QR-bill; Sàrl: card and TWINT); no Stripe or autopay import |
| `npx vitest run` | 123 files, 1843 tests, all pass |
| `npx tsc --noEmit`, `npm run -s lint`, `i18n-check --strict` | All pass; i18n is 0/0 |

`tests/db/demo_sandbox.sql` proves:
- a seed plus two resets of all four demo clubs leave the row counts of **every org-scoped table of every non-demo org** identical;
- the wipe refuses a non-demo org, an `is_demo` org outside the reserved range, and any caller without the service role;
- `is_demo` cannot be changed by a club admin, including a demo club's own admin;
- the parent sees only their family; the coach sees only their own registers;
- cross-tenant denial holds in both directions;
- demo clubs get no dunning and no usage snapshot.

`tests/db/payment_reminders_n08.sql` proves:
- day 7 gives reminder 1 and day 14 gives reminder 2, exactly once each: re-runs, the days in between and day 20 add nothing;
- an invoice that is already 14 days late gets one reminder that day;
- claims work: a failed e-mail is retried, and a stale claim is taken over after 30 minutes;
- **two real concurrent sessions** (dblink) never return the same notice;
- paid, cancelled, credited, open Checkout, SEPA-pending and pending-payment invoices get none;
- reminders off means nothing happens, and the dry run previews without writing;
- no payment, autopay charge or checkout session is created by any run;
- cross-tenant denial holds.

## 3. Production steps (runbook)

1. Apply `20250420109500_demo_orgs_and_dunning_claims.sql` to production. It is additive. On production it adds the flag, the guards and the fixed `dunning_run`. The wipe is inert there because there are no reserved demo orgs. **Do not** run `scripts/demo/*` on production.
2. Deploy. The new cron calls `/api/platform/cron/demo-reset`. On production it finds no demo org (and no `demo_reset_org` function) and does nothing.
3. Staging:
   1. run `psql "$STAGING_DB_URL" -f scripts/demo/seed-demo-clubs.sql`;
   2. run `DEMO_TARGET=staging ... node scripts/demo/create-demo-logins.mjs`;
   3. optionally set `STRIPE_DEMO_SECRET_KEY=sk_test_...`.
4. **Verify on staging first:** Supabase must allow `session_replication_role` inside the `security definer` function (owner `postgres`). If it refuses, the reset fails and rolls back, and nothing is deleted. Tell me and I will switch the wipe to ordered deletes.

## 4. Rollback

- **Code:** revert the commit.
- **Migration:** it is additive, so leaving it in place is harmless. To restore the old `dunning_run`, re-run its body from `20250420101300`. That brings back the same-day double reminder.
- **Removing the demo clubs (staging):** for each demo org, run `select platform_demo_wipe(id)`, then `delete from organizations where id = ...`, then `drop function demo_reset_org, demo_seed_org, demo_club_spec, demo_id`.

## 5. Founder actions

- **5 Jan, switching the reminders on for DLang:**
  - Where: as a finance user on production, **Admin → Accounting → Dunning** (`/admin/accounting/dunning`).
  - Set reminder 1 = **7**, reminder 2 = **14**, final notice = 50 (it must be above 14; it is never reached before day 50), collection = 80.
  - Set fees to 0, then tick **"Send reminders automatically every day"**.
  - The setting saved is `dunning_settings.enabled = true` (`level1_days = 7`, `level2_days = 14`) for the DLang org. It is off today.
  - Look at what will go out before you switch on: every family with an invoice at least 7 days late gets reminder 1 the next morning, then reminder 2 a week later. The screen has no preview. Use the read-only dry run instead: `select public.dunning_run('<DLang org id>', current_date, true)`. Save the settings with the switch still off first; the dry run then works and changes nothing.
- **Demo logins:** which domain should they use? `example.com` works only with a password on staging. With `+demo` addresses at a domain you control (for example `demo-admin+demo-basket@<yourdomain>`), magic links work too. Tell me the domain.
- Optional: provide a Stripe **test** key for the demo clubs (`STRIPE_DEMO_SECRET_KEY`).

## 6. Risks and open points

- **Wipe on Supabase:** `session_replication_role` in the wipe is unverified on Supabase (see §3.4).
- **Instalment plans:** these still get the separate plans-cron "overdue" notice when the `reminders` module is on. DLang has it through `complimentary_all`. That notice is not tied to `dunning_settings`. Its `plan_mark_reminded('overdue')` result is ignored, so two concurrent runs can send it twice. Not changed here; it needs a payments-engineer decision.
- **Bulk reminders on 5 Jan:** switching on sends reminders for every overdue invoice at once.
- **Reset time:** the reset hour moves with daylight saving time (Vercel cron is UTC).
