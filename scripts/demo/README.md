# Demo sandbox clubs (roadmap N21)

Four fictional clubs for sales demos, rebuilt every night. **Synthetic data only. Staging / demo projects only: never run these scripts on production.**

| Slot | Slug | Sport | Language | Currency | Shows |
|---|---|---|---|---|---|
| 1 | `demo-basket` | Basketball youth academy | French | CHF | Teams U8 to seniors, two billing entities (Association: QR-bill only; Sàrl: card / TWINT) |
| 2 | `demo-fussball` | Football club | German | CHF | G-Junioren to 1. Mannschaft, German terminology |
| 3 | `demo-volley` | Volleyball school programme | Italian | CHF | Courses and lessons, Italian terminology |
| 4 | `demo-tennis` | Tennis academy | English | CHF | Group lessons plus private lessons, coach availability and bookings |

Each club has:
- its sport pack (primary) and its own terminology and colours (`organizations.branding.colors`, the CSS variable overrides);
- seven teams or groups from U8 to adults, four coaches, 32 families and 40 players;
- the current season with four breaks (autumn, Christmas, sports week, Easter);
- the schedule from six weeks back to four weeks ahead (trainings skip the breaks), games with results, RSVPs for the coming games;
- submitted attendance for past trainings and an open register for today's;
- two camps with registrations (confirmed, pending, waiting list);
- invoices in every state: draft, sent, paid, overdue, partially paid and cancelled, paid by QR-bill, card and TWINT;
- one demo admin, coach and parent login (see below).

The people are obviously invented (surnames such as Exemple, Muster, Esempio, Sample). E-mails use `example.com`. Phone numbers use the unassigned `+41 00` pattern. There are no photos: the app shows initials.

## Guards (why a demo club can never reach a real person or real money)

`organizations.is_demo = true` (only the platform operator can set it; a club admin cannot, enforced by a trigger):
- e-mail: `sendEmail()` needs the org and sends nothing for a demo club; `email_logs` shows status `suppressed`, error "suppressed (demo)". Web Push is not sent either. There is no SMS channel;
- Stripe: `getStripeForOrg()` gives a demo club a TEST-mode client only (`STRIPE_DEMO_SECRET_KEY`, or the main key when it is a test key). With live keys only, online payment is unavailable in the demo;
- payment reminders: `dunning_run` does nothing for a demo club (no notice, no fee, no QR-bill reminder), and the billing and accounting crons skip demo clubs;
- platform: no usage snapshots, left out of MRR / tenant KPIs and add-on revenue, and `createCheckoutSession` refuses to bill a demo club.

## Install on a staging / demo project

1. Apply the migrations (including `20250420109500_demo_orgs_and_dunning_claims.sql`).
2. Seed the clubs (installs `demo_reset_org` and builds the four clubs, dated around today):
   ```
   psql "$STAGING_DB_URL" -v ON_ERROR_STOP=1 -f scripts/demo/seed-demo-clubs.sql
   ```
   It is idempotent: run it again any time.
3. Create the demo logins (new random passwords, printed once to your console, stored nowhere else):
   ```
   DEMO_TARGET=staging SUPABASE_URL=https://<staging-ref>.supabase.co SUPABASE_SERVICE_ROLE_KEY=... \
   DEMO_LOGIN_DOMAIN=example.com node scripts/demo/create-demo-logins.mjs
   ```
   Logins are `demo-<admin|coach|parent>+<slug>@<DEMO_LOGIN_DOMAIN>`. With `example.com` they sign in with the password (staging sets `NEXT_PUBLIC_AUTH_PASSWORD_LOGIN=true`). With a domain the founder controls, magic links work too. Run the script again to rotate the passwords.

## Nightly reset

`GET /api/platform/cron/demo-reset` (Vercel Cron `30 2 * * *` UTC = 03:30 in winter, 04:30 in summer, Europe/Zurich), protected by `CRON_SECRET`. For each org with `is_demo = true` **and** an id in the reserved range `0de3<slot>000-0000-4000-a000-000000000000`, it calls `public.demo_reset_org(org)`: one transaction that wipes that org only (`platform_demo_wipe` refuses any other org), re-seeds it around today and re-links the demo logins. A real club flagged `is_demo` by mistake is never wiped: its id is outside the reserved range. Where the seed script was never run (production), the route does nothing.

Manual reset of one club: `select public.demo_reset_org('0de31000-0000-4000-a000-000000000000');`

## Fixed ids

Every row the seed creates has an id `public.demo_id(slot, kind, n)` = `0de3<slot><kind, 3 hex>-0000-4000-a000-<n, 12 digits>`. Kind 0 is the organisation. Rows created by triggers (audit logs, team memberships, calendar events of bookings) get their own ids; the wipe removes them by `org_id`.

## Tests

- `tests/db/demo_sandbox.sql` (via `scripts/db-test.sh`): loads this script into a database that holds real (synthetic) clubs, resets every demo club twice and proves that every org-scoped table of every non-demo club has the same row counts; `is_demo` is platform-only; the wipe refuses a non-demo org, an `is_demo` org outside the reserved range and any non-service caller; parent / coach / cross-tenant visibility; no dunning, no usage snapshot.
- `tests/unit/demo-sandbox.test.ts`: e-mail, push, Stripe, platform billing / MRR guards, the reset runner and the "Send demo access" draft.

## "Send demo access" (leads inbox)

`/platform/leads` has a "Send demo access" button per lead. It drafts the e-mail (in the lead's language, with the demo club that fits the lead's sport, its sign-in address and the reset note) for the operator to copy into their own mail client. Nothing is sent and nothing is stored. The password is never in the draft: add it from the login sheet.
