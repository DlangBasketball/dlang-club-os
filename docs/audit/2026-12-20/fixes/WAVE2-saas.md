# WAVE2-saas: SaaS billing end to end (roadmap N22; register SCALE-10, SCALE-12)

Other clubs can pay for the software: trial, Checkout, active, entitlements, Customer Portal, dunning grace, read-only, suspension. Everything sits behind **`PLATFORM_BILLING_ENABLED` (default off)**. Production stays off until the founder supplies the platform Stripe keys.

## What changed

**Database: `supabase/migrations/20250420109600_saas_billing_entitlements.sql`** (additive, idempotent; expand step only)
- `subscriptions.billing_source` can be `stripe`, `manual` (annual invoice or QR-bill, status set by a platform admin) or `internal` (never billed, never gated).
- `subscriptions.past_due_since` is the dunning clock. A trigger sets it on `past_due`/`unpaid` and clears it on `active`/`trialing`.
- `platform_settings` gets three rows:
  - `billing_enforcement_enabled` = false. This is the database switch: both switches must be on, as for signup.
  - `dunning_grace_days` = 14.
  - `dunning_suspend_days` = 60.
- **`org_entitlements(org)`** is the single gate. It returns the plan, status, trial days left, dunning dates and an access level: `full`, `grace`, `read_only` or `suspended`.
  - Who gets a row: members of that org, the service role and platform admins. Anyone else gets no row (cross-tenant denial). Anon is refused.
  - The inner `org_billing_access()` is not callable by clients.
- Access rules:
  - Trial running or active: `full`.
  - Trial ended, canceled or paused: `read_only`.
  - Past due under 14 days: `grace` (full access plus a banner).
  - Past due 14 to 60 days: `read_only`.
  - Past due 60 days or more: `suspended`.
  - `internal`, or no subscription row: `full`.
  - Enforcement off: `full`.
- Write guard trigger on `invoices`, `registrations` and `events`. It raises `ORG_READ_ONLY` on INSERT while the club is read-only or suspended. Updates still work. It is inert while enforcement is off.
- **Nothing is ever deleted.**
  - Dunning never sets `organizations.suspended_at`, so RLS is unchanged.
  - Parents and coaches keep read access throughout.
- `org_subscription_is_live()`: `internal` counts as live.
- `platform_tenant_overview()` gains `billing_source`, `past_due_since`, `access` and `is_demo`. MRR excludes internal and demo orgs.
- New RPC `platform_set_billing_source()`: platform admins only, audit-logged.
- Customer zero: its existing subscription row (org `…0001`) becomes `internal`. This is data guarded by the org id, the same pattern as 20250420102100.

**App**
- `src/lib/platform/billing-config.ts`: the flag and the platform keys.
  - Env: `PLATFORM_STRIPE_SECRET_KEY`, `PLATFORM_STRIPE_WEBHOOK_SECRET`, and the price ids `PLATFORM_STRIPE_PRICE_<PLAN>_<CUR>_<INT>`.
  - The legacy `STRIPE_BILLING_*` names are still read as a fallback.
  - The club Connect keys are never read here.
  - The names are also in `env.ts` and `.env.example`.
- `src/lib/platform/access.ts`: a pure mirror of the SQL access rules, plus banner selection.
- `src/lib/platform/org-entitlements.ts`: `getOrgEntitlements()`, `orgCanWrite()` and `assertOrgWritable()`.
  - They read the `org_entitlements` RPC.
  - With the flag off there is no RPC call and access is full.
  - If the RPC is missing (deploy order), a fallback runs with enforcement off.
- `src/lib/platform/billing.ts`:
  - Every entry point is flag-gated.
  - Org mapping uses **stored Stripe ids only** (subscription id, then customer id). Metadata that disagrees with them is refused, and metadata alone never maps.
  - Checkout: `internal` and `manual` clubs are refused.
  - Founding price comes from `subscriptions.custom_amount`.
  - Price order: env price id, then DB price id, then an inline price from the DB amount. Amounts are in minor units.
  - `invoice.payment_failed` sets `past_due` (and starts the clock); `invoice.paid` sets `active` (and clears it); `customer.subscription.deleted` sets `canceled`.
  - Invoices in the 2025+ API shape (`parent.subscription_details`) are handled.
- The webhook route `/api/billing/webhook` is unchanged in shape:
  - It is a separate route with its own secret from `/api/stripe/webhook`.
  - It verifies the raw-body signature and is idempotent through `billing_events`.
  - It returns 503 while the flag is off.
- UI:
  - `src/components/billing/subscription-banner.tsx`: trial days left, past-due, read-only and suspended banners; a full-page suspended screen (billing link plus CSV exports); and a coach read-only notice.
  - Wired into the `(admin)` and `(coach)` layouts and `/signup/plan`.
  - The Customer Portal button is on `/signup/plan`, and the banner links to it.
  - Strings are in all 5 catalogs (`saasBilling.*`), dates use `Intl`, and the export labels follow the club's terminology.
- Read-only guards (translated error before any insert):
  - `createInvoice`, `submitRegistration`, `createRegistration`;
  - camp public and parent registration, camp basket;
  - event creation in `sportsops`;
  - club billing cron: no new period invoices; reminders and charges for existing invoices continue.
- Console: the `/platform/tenants` table shows plan, status, access, trial end, renewal and MRR. Internal and demo orgs are marked.
- SCALE-12: no code reads `organizations.plan` any more.
  - The branding page now reads `subscriptions`.
  - `compliance/tenant.ts` no longer selects the column.

## Tests

| Suite | Result |
|---|---|
| `tests/db/saas_billing.sql` (new) | 54 assertions pass |
| Full DB suite, 88 suites | Pass (after the two fixes below) |
| `npx vitest run` | Pass. New tests: `saas-billing-access` (20, every state transition), `saas-billing-webhook` (16), `saas-billing-checkout` (12), `saas-billing-gating` (8) |
| `npx tsc --noEmit` | Pass |
| `npm run -s lint` | Clean |
| i18n strict | 0/0 |
| Playwright offline pass (`tests/e2e-offline/n22-billing/`, port 3105, flag on, fake keys, Supabase mocked, no Stripe call) | 8/8 pass |

What `saas_billing.sql` covers:
- enforcement off, and every access state with enforcement on;
- the dunning clock;
- the write guard (event and invoice refused; existing rows still updatable);
- cross-tenant denial both ways, anon refused, and the internal function not callable by clients;
- clients cannot change billing state or the switch;
- `platform_set_billing_source` (admin-only, audited);
- webhook ledger idempotency (duplicate id gives 23505; clients cannot read or forge rows);
- MRR without internal or demo orgs.

What the vitest suites cover:
- `saas-billing-access`: every state transition, the banner choice, the flag, and the env readers.
- `saas-billing-webhook` (fake Stripe plus the real signature library):
  - trial → checkout → active → payment failed → past_due → paid → active → deleted → canceled;
  - mapping by stored ids only, and metadata mismatch refused;
  - signature valid, tampered, wrong secret, the club Connect secret and a missing header;
  - event-id idempotency, a 500 followed by a successful retry, and 503 with the flag off.
- `saas-billing-checkout`: platform key, subscription mode, customer stored before the session, price sources, founding CHF 290, onboarding fee waived on annual, internal and manual clubs refused, portal.
- `saas-billing-gating`: flag off makes no RPC call; read-only blocks `createInvoice` and `createRegistration`; paid again allows them; the deploy-order fallback.

What the Playwright pass checks:
- trial banner ("ends in 10 days");
- past-due banner;
- read-only banner;
- suspended screen with 3 exports;
- no banner when active;
- coach read-only notice;
- billing page reachable while read-only;
- webhook bad signature gives 400.

Screenshots and results are in `docs/audit/2026-12-20/evidence/n22/`. The Checkout click itself is covered by the unit test with a fake Stripe.

Fixes to existing suites:
- `rpc_tenant_isolation`: anon no longer has execute on `billing_enforcement_enabled()`; the grant is service role only.
- `sport_packs_signup_gate`: the "platform admin reads settings" check counted every `platform_settings` row. It now counts the signup key only.

## Release (runbook)

1. Apply the migration `20250420109600_saas_billing_entitlements.sql`. It is additive and changes nothing for anyone while `billing_enforcement_enabled` is false.
2. Check customer zero:
   ```sql
   select billing_source from subscriptions where org_id = '00000000-0000-0000-0000-000000000001';
   ```
   The expected answer is `internal`. If there is no row, DLang is still never gated (`no_subscription`).
3. Deploy the code with `PLATFORM_BILLING_ENABLED` unset or false. No visible change.
4. Later, staging only:
   - set the test-mode keys and price ids and `PLATFORM_BILLING_ENABLED=true`;
   - add the webhook endpoint `https://<host>/api/billing/webhook` (events: `checkout.session.completed`, `customer.subscription.*`, `invoice.paid`, `invoice.payment_failed`);
   - run `update platform_settings set value='true' where key='billing_enforcement_enabled'`;
   - record the run trial → checkout → active → failed card (Stripe test card 4000 0000 0000 0341) → past_due → portal → paid.

## Rollback

- Code: redeploy the previous build, or just set `PLATFORM_BILLING_ENABLED=false` (instant; no gating, no banners).
- Database, gating only: `update platform_settings set value='false' where key='billing_enforcement_enabled'`.
- Database, full rollback: `docs/audit/2026-12-20/fixes/rollback/20250420109600_rollback.sql`.
  - It was tested: apply, re-apply, then `platform_saas_test` passes 37/37.
  - It keeps the two new columns on purpose (dropping them would be destructive).

## Merge notes

- **`organizations.is_demo`** is added by another wave-2 agent. `platform_tenant_overview()` reads it through `to_jsonb(o)->>'is_demo'`, so it works with or without the column. If the other migration also redefines `platform_tenant_overview()`, keep this version (24 columns, with MRR excluding internal and demo orgs) and give it the later timestamp.
- `tests/unit/fixtures/fake-supabase.ts` now treats `id` as unique on insert (23505), like a primary key.

## Later contract step (not in this release)

- Drop the `trg_subscriptions_sync_org_plan` trigger and `organizations.plan` (and the legacy `organizations.status`) once no environment reads them.
- Rewrite `org_ai_assistant_entitled`'s historic `o.plan = 'founding'` branch. It is already superseded in 20250420095600.
- Optionally drop the legacy `STRIPE_BILLING_*` env names.

## Founder actions

1. **Stripe products and prices.** Create the platform Stripe account (separate from every club's Connect account). Create the products and prices in **test mode**, then in **live**, and put the price ids into `PLATFORM_STRIPE_PRICE_*`. Recurring payments are by card. Stripe's TWINT does not support subscriptions, so annual clubs that want TWINT or a QR-bill are billed manually (`billing_source = manual`).
2. **Billing entity.** Decide which company bills SaaS customers: the Sàrl per D1, or a separate platform company. This is a question for legal-counsel-assistant and finance-analyst.
3. **VAT.** Decide on CHF VAT at 8.1%, registration timing, EU reverse charge and non-Union OSS (`01_BUSINESS_MODEL.md` §4.1). Then set up Stripe Tax or tax rates. Checkout already collects tax ids and billing addresses.
4. **Keys.** Add `PLATFORM_STRIPE_SECRET_KEY`, `PLATFORM_STRIPE_WEBHOOK_SECRET` and the price ids in Vercel env (staging first), then set `PLATFORM_BILLING_ENABLED=true` and the database switch.

## Doc disagreements to settle (not guessed)

- **Trial length.** The brief says 30 days "or whatever the docs say". The docs give no SaaS trial length, and GTM says "no free pilots". The code keeps the existing `plans.trial_days` = 14 (and `TRIAL_DAYS` = 14 in the signup copy). To change it, edit `plans.trial_days`.
- **Annual price.** `01_BUSINESS_MODEL.md` §4.1 and `02_GO_TO_MARKET.md` say annual prepay is "2 months free" (10 × monthly) with the onboarding fee waived. The seeded `plan_prices` use 12 × monthly, with the fee waiver as the only benefit. Decide, then edit `plan_prices` (or use the env price ids).
- **Founding offer.** The business model says CHF 290 "on any tier". It is configured per club with `subscriptions.custom_amount = 290` and `onboarding_fee_waived = true`; the platform console already sets both.
- **DLang.** The business model says DLang "pays a documented founding fee", but it is also an internal allocation within one company. The code makes DLang `internal` (never billed, never gated), as the brief asks. Revisit if a carve-out happens.

## Risks

- The read-only state is enforced by app guards on the main entry points, and by the database trigger on every insert into invoices, registrations and events, whatever the path. Paths that end up inserting an invoice (bookings, shop) are refused by the trigger with a generic error message, not the translated one. Records that create no invoice, registration or event are not gated.
- The admin layout adds one RPC per request, only when the flag is on. It is memoised per request.
- Not run against a real Stripe account. SCALE-10 stays open until the staging run.
