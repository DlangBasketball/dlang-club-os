# PAY wave 1: card / TWINT only for the Sàrl, QR-bill for the Association (2026-12-22)

Owner: payments-engineer. Branches `wave1/pay` and `wave1/pay2` (security-review fixes, section 2.6). Nothing is deployed, applied or run on production.
Covers: PAY-13/14/15/16/17/18 (interim) /19/20/27, ENG-15, and the security-review findings S1-S3, N1-N6 on this release.
Hand-off: security-reviewer (all of it), legal-counsel-assistant and finance-analyst (who holds which money, see "Open points"), backend-db-engineer (migration review).

## Founder decision (binding, 2026-12-22)

- There is one Stripe account. It belongs to the Sàrl (Swiss Prep Sports Academy). Card and TWINT are offered only for Sàrl services: camps, personal training and bookings, EYBL programmes.
- DLang Club membership (the Association, all teams and team fees) is paid by Swiss QR-bill only. Card and TWINT are never offered on Association invoices, and these invoices never go to Stripe.

This replaces PAY-18 option A (one account per entity) for now. It is the "no commingling" interim from `PAY-18-entity-stripe-accounts.md`.

## 1. Production facts (read-only, `pq.sh`, 2026-12-22; no personal data read)

| Fact | Value |
|---|---|
| Organisations | 1 (`dlang`, CH, CHF, time zone Europe/Zurich) |
| Stripe connection | `organizations.payment_settings.stripe`: one account (`acct_1Uc…`, 21 characters), `charges_enabled=true`, `payouts_enabled=true`, keys `account_id, account_type, charges_enabled, payouts_enabled, details_submitted, updated_at`. The database does not record which legal person owns the account. The founder states it is the Sàrl. **Check this in the Stripe dashboard (Settings > Business details) before go-live.** |
| Billing entities | 2. "DLang Sports Basketball Club" (default, Lausanne 1018) and "Dlang Powered Swiss Preparatory Sports Academy" (legal name "Swiss Preparatory Sports Academy", Froideville 1055). Each has its **own** IBAN (2 different IBANs, both IID 80808, so normal IBANs and not QR-IBANs). `qr_iban` is null on both (the PAY-15 data fix was applied). No VAT numbers. |
| **Online flag (prod-only column)** | `billing_entities.accepts_online_payments` exists on production only (captured into the repo by `20250420108400_capture_prod_drift.sql`, default `true`). Values: **Association = false, Sàrl = true** (set 2026-12-17, re-saved 2026-12-21; audit log). Setter RPC `billing_entity_set_online_payments(p_entity, p_accepts)` (admin, same org). **No code in this repository read the flag before this change**, so the Association flag was not enforced anywhere. |
| Category to entity routes | `camp`, `selection`, `training`, `shop` go to the Sàrl. `club_membership` and everything without a route (`other`, which includes recurring team and clinic programmes) go to the default entity, the Association. EYBL programmes are `kind=selection`, so they go to the Sàrl. Personal training and bookings are `training`, so they also go to the Sàrl. |
| Programmes | 6 published camps, 1 published selection, 1 published recurring team. 3 published programmes have `currency` null (PAY-31, still open). |
| Invoices | 6, all `paid`. Association: 4 × `club_membership` (CHF 4,700). Sàrl: 2 × `selection` (CHF 6,000). All have QRR references. |
| Payments / Stripe | `payments` 0 rows. `stripe_events` 2 rows, both `payment_intent.succeeded`, `ignored`, with no connected account (platform events, not club money). `invoice_checkout_sessions` 0. Gate 2 (PAY-13) is still not met. |
| App settings | `app_settings.settings.payments`: no demo values left. IBAN, QR-IBAN and TWINT are empty. `reference_type=QRR`. |
| Autopay | `payment_plan_settings.autopay_enabled=false` (PAY-27 data fix applied). |
| Reminders | `dunning_settings` has **no row** for `dlang`, so no payment reminder is ever sent. |
| Schema | `20250420108000` is applied (the `invoice_checkout_sessions` table exists). Triggers on the tables this release touches: `billing_entities` has audit and updated_at; `invoice_checkout_sessions` has `trg_invoice_checkout_sessions_guard`; `payments` has 7 triggers (audit, immutable, currency, receipts, accounting lock). None of the new names exist yet. `billing_entity_snapshot_of` matches the repo exactly (md5 `2a9690c6…`). |

## 2. Changes

### 2.1 Database: `supabase/migrations/20250420108500_entity_payment_routing.sql` (additive, idempotent)

It is built on the production column `accepts_online_payments`. It adds no new column.

1. `billing_entities_online_guard` (trigger): at most **one** entity per organisation takes online payments, because the single Stripe account belongs to one legal person. If another entity is already online, a new entity starts as bank / QR-bill only (the column default is `true`). Switching on a second online entity raises `ONLINE_ENTITY_EXISTS`. Production already satisfies the rule (1 online entity).
2. `billing_entity_snapshot_of()`: the snapshot also records `accepts_online_payments` at issue. Its base is the live definition.
3. `invoice_online_account(p_invoice, p_org)` (security definer, **service role only**) is the single source of truth. It returns the org's connected account only when all of these hold:
   - the org has an account;
   - the invoice's entity accepts online payments now, and also did at issue (older snapshots without the key count as "yes");
   - exactly one entity of the org is online.

   An invoice without an entity is online only in an org with at most one entity. In every other case it returns null, which means bank transfer / QR-bill only.
4. `invoice_checkout_sessions` trigger `trg_invoice_checkout_sessions_route`: a stored Checkout session must name exactly that account. Otherwise it raises `ENTITY_OFFLINE_ONLY`, and a null (platform) account is refused too. The trigger name sorts after the existing org guard.
5. `payments` trigger `trg_payments_entity_route_flag`: a Stripe payment that still arrives on an invoice that is not routed online is **booked** (money that has moved is never refused). It also raises an open `data_review_flags` row `PAYMENT_ENTITY_MISMATCH` for finance (inter-company settlement or refund). Any error in this step is swallowed with a warning, so booking can never fail because of it.
6. `finance_entity_report(p_from, p_to)` (PAY-19): totals per entity and currency. It checks admin / finance of `current_org_id()`, uses the org's time zone, and caps the range at 10 years.
7. Trigger functions are revoked from `public`, `anon` and `authenticated` (this keeps `public_entry_hardening` green).

### 2.2 Code: checkout, pay options and server actions

- `src/lib/payments/entity-routing.ts` (new, pure): `routeProfile(profile, onlineAccount)`. Card / TWINT stay only when the account equals the org's connected account. Otherwise the profile becomes `offlineOnly`, with `offlineReason: "entity"` (Association) or `"no_account"`. For the `entity` case the TWINT number is removed too.
- `src/lib/payments/invoice-settings.ts`: `invoiceOnlineAccount()` (RPC, fails closed) and `getInvoicePaymentProfile(orgId, invoiceId)`.
- `src/lib/stripe-connect.ts`: `createInvoiceCheckout` and `createInvoicePaymentIntent` **look up the route again from the database themselves**, whatever profile the caller passes. `assertClubAccount` throws `ENTITY_OFFLINE_ONLY`, or `CONNECT_REQUIRED` when the club has no account. The test-mode platform fallback (PAY-20) can no longer charge any invoice.
- Callers use the routed profile and refuse with a translated message before any Stripe call: `createCheckoutSession` (`src/lib/actions/invoice.ts`), `payInstalment` / `payPlanBalance` (`src/lib/actions/plans.ts`), `payGuestOrder` (`src/lib/actions/shop.ts`), `/api/stripe/payment-intent`.
- The pay options follow the route:
  - parent invoice page (`src/app/(parent)/parent/invoices/[id]/page.tsx`): no Pay button, no TWINT line and a clear notice for Association invoices: "Pay this invoice by bank transfer or with the QR-bill to {creditor}… Card and TWINT are not available for it" (`payments.bankOnly` / `bankOnlyQr`). The Stripe hint names the issuing entity, not the club;
  - admin invoice page: shows the methods of this invoice instead of the org list;
  - PDF footer (`invoice-pdf-response.ts`): bank only for the Association;
  - shop guest order page: now uses the **entity's** creditor and IBAN, where it used the org settings before.
- Unchanged and still guaranteed: one Checkout session per invoice (PAY-10 reuse); no automatic charge (PAY-27); no second invoice.
- Admin: Settings > Billing entities shows "Card & TWINT" or "Bank / QR-bill only" per entity, with a toggle (`setBillingEntityOnline` → production RPC `billing_entity_set_online_payments`, error `ONLINE_ENTITY_EXISTS` translated). The data-review page lists `PAYMENT_ENTITY_MISMATCH` as a billing flag (finance can see it).
- Not changed: the webhook. `apply_stripe_payment` still checks the org account. The DB trigger (2.1 step 5) flags the case.

### 2.3 QR-bill (PAY-14/15)

`src/lib/swiss-payments.ts`:
- `qrSafeText()`: the SIX character set (Basic Latin, Latin-1, Latin Extended-A, Ș ș Ț ț, €). Other characters are folded to the base letter or replaced with ".". Lengths are counted in code points.
- `buildSpcPayload` refuses currencies other than CHF / EUR and amounts outside 0.01 to 999,999,999.99. Every caller already guarded both.
- `validateSpcPayload(payload)` checks the payload against the spec:
  - element count, header and EPD trailer;
  - a CH/LI IBAN with a valid checksum;
  - creditor type `S` with name, postcode, town and ISO country; the debtor is either `S` complete or all empty; the ultimate creditor is empty;
  - amount format and currency;
  - QRR needs a QR-IBAN and a 27-digit mod-10 reference; SCOR needs a normal IBAN and ISO 11649; NON needs a normal IBAN and an empty reference;
  - field lengths and the 997-character limit.
- Production shape: both entities have normal IBANs and the invoices store QRR. The slip therefore uses the entity's own IBAN with the RF reference derived from the invoice number. Reconciliation accepts it (PAY-15).

### 2.4 Finance per legal entity (PAY-19)

- `/admin/finance/entities` (new tab "By entity"): for each entity and currency, invoices, invoiced, credit / debit notes, collected, refunded and open, plus the club total. The total is the sum of the entities, computed in integer cents.
  - Definitions: invoices issued in the period (not draft / cancelled / void); payments and refunds dated in the period (voided payments are excluded); open = still due today on the invoices of the period.
- CSV: `/admin/finance/export?kind=entities&from=&to=`. Admin / finance only, existing feature gate, audit-logged like the other exports. Headers are translated and amounts are plain decimals.
- Files: `src/lib/finance/entity-report.ts` (pure), `src/lib/finance/entity-report-data.ts`, `src/app/(admin)/admin/finance/entities/page.tsx`, `src/components/finance/finance-nav.tsx`, `src/app/(admin)/admin/finance/export/route.ts`.

### 2.5 Reminders (ENG-15)

- Dunning e-mails (`src/lib/accounting/notify.ts`) add a "How to pay" row from `src/lib/accounting/reminder-payment.ts`:
  - online entity: "By card or TWINT with the button below, or by bank transfer";
  - Association: "By bank transfer or QR-bill to {entity}, IBAN {entity IBAN}, reference {RF / QRR}";
  - no usable account: "Please contact the club".

  It is never a sample IBAN, and it is in each guardian's language.
- **Local check of `/api/billing/cron`**:
  - Setup: dev server on port 3400, dummy `CRON_SECRET` in the shell only. Local `dlang` dev org with dunning set to 7/14/30/60 and synthetic invoices due 7 and 14 days ago.
  - No header → **401**; wrong secret → **401**; dummy secret → **200**.
  - Run 1 created reminder 1 for both invoices (2 notices). Run 2 the same day created 1 notice (reminder 2 for the 14-day invoice) and **no duplicate** of reminder 1 (unique per invoice and level).
  - E-mail: local Resend is not configured, so the result was `email-not-configured`. The notice is kept for retry (`send_attempts` 2) and `email_logs` holds the rendered HTML. Its "How to pay" row read "Please contact the club for the payment details". This is expected: the local Supabase stack does not have migration 108500, so the route lookup fails closed, and the local entity has no IBAN.
  - The bank and online wording is covered by unit tests.
  - All synthetic rows (4 invoices, notices, cases, e-mail logs, the dunning row) were deleted afterwards; audit-log rows of the inserts remain. The server was stopped.
- Behaviour to know: dunning moves **one level per run**. An invoice that is already 14 days late when reminders are switched on gets reminder 1 on day one and reminder 2 the next day (daily cron). There is no minimum gap between levels. Product decision: add one (for example 5 days) if wanted.

### 2.6 Security-review fixes (`wave1/pay2`, migration `20250420108900_payment_routing_hardening.sql`)

The migration is additive and idempotent (only `create or replace`, no table change). It does not edit 108500.

| Finding | Fix |
|---|---|
| **S1** Autopay bypassed routing | SQL: `plans_cron_work` puts an instalment in `charges` only when `invoice_online_account()` is not null. A bank-only instalment gets the normal QR-bill reminders: before the due date even with a saved card, and overdue even if an earlier attempt left `autopay_status = 'failed'`. `autopay_begin_charge` returns null (claims nothing) for a bank-only invoice. Code: `chargeOne` (`src/lib/plans/cron.ts`) looks up the route first. If it is not the profile's account, it returns `bank_only`: no claim, no Stripe call, no notice. Finance "retry now" shows "Not charged: this invoice is paid by bank transfer or QR-bill only". `chargeOffSession` re-checks the route before the PaymentIntent. `createAutopaySetupSession` refuses an offline or platform profile. `startAutopaySetup` (`src/lib/actions/plans.ts`) saves a card only for a family with at least one open plan invoice routed to the club account. Otherwise it returns `AUTOPAY_BANK_ONLY` (translated). |
| **S2** Refused checkout row not fatal | `createInvoiceCheckout` hands out the URL only after the `invoice_checkout_sessions` row is stored. If the insert fails (the `ENTITY_OFFLINE_ONLY` trigger or any other error), the new session is expired at Stripe before anyone has its URL. The checkout then throws `CheckoutRefused("ENTITY_OFFLINE_ONLY")`, or an error for other failures. A failed store also no longer falls through to a second (automatic-methods) session. Choice: post-create + expire, rather than a pending row before Stripe. Reasons: no URL is released without the durable row (same money safety), no schema change to `invoice_checkout_sessions`, and PAY-10 reuse stays as it is. Known edge (UX only), fixed by SF-3 on `wave1/final`: after a transient store failure, a retry within the same 30-minute idempotency window used to replay the expired session. Now a replayed create whose session is no longer open moves on to a numbered key (`-a1`, `-a2`, ...), so the retry gets a fresh session. |
| **S3** Single offline entity | `invoice_online_account`: an invoice without an entity gets the account only if the org has no entity, or has exactly one entity and that entity is online. |
| **N1** English in `/api/stripe/payment-intent` | All responses are translated (`invoices.actionErrors.*`, `payments.checkoutErrors.*`, new `payments.payableErrors.*`). `loadPayableInvoice` now also returns a `code`, which `createCheckoutSession` and `markInvoicePaid` translate too. |
| **N2** Report errors | `loadEntityReport` returns `NOT_AUTHORIZED` / `INVALID_RANGE` / `generic` (the raw message is only logged). The page and the CSV export show `finance.entities.errors.*`. The export answers 403 / 400 / 500. |
| **N3** CSV negatives | `toCsv` does not prefix plain decimals (`^-?\d+(\.\d+)?$`). Formulas (`=`, `+`, `@`, `-1+1`, `-cmd`) are still neutralised. |
| **N4** Parent plans page | Card / TWINT buttons appear only for plans and instalments whose invoice is routed online (`onlineInvoiceIds`). The autopay panel is offered only to a family with a routed plan. Association plans show the QR-bill only. |
| **N5** Platform payments | `payments_entity_route_flag` now also handles Stripe payments without a connected account (`stripe_payment_intent_id` / `stripe_charge_id`). It flags any Stripe money on a bank-only invoice, and money on any account other than the routed one. The details record `platform_account` and `bank_only_invoice`. |
| **N6** Online-toggle race | `billing_entities_online_guard` takes `pg_advisory_xact_lock(hashtext('billing_entities_online:' \|\| org_id))` before the check. The key is namespaced so it cannot collide with other per-org locks. Checked with two concurrent sessions on a throwaway database: the second session waited for the first to commit and then got `ONLINE_ENTITY_EXISTS`. One entity stayed online. |

Replaced definitions and rollback: `invoice_online_account`, `billing_entities_online_guard` and `payments_entity_route_flag` go back to their 108500 bodies. `plans_cron_work` and `autopay_begin_charge` go back to their 101000 bodies. Rollback file: `docs/audit/2026-12-20/fixes/rollback/20250420108900_rollback.sql`. It was checked on a throwaway database: after the rollback, the md5 of `pg_get_functiondef` of the 5 functions equals a database built without 108900 (`7e04fb9f…`). Re-applying 108900 twice gives the same result (idempotent).

## 3. Verification (exact)

| Check | Result |
|---|---|
| `scripts/db-test.sh` (`DB_TEST_PREFIX=zzPAY`, throwaway PG16, branch merged with `claude/ultracode-kfui6x` incl. `20250420108400`) | **82 of 82 suites, 6,595 assertions, 114 migrations**. New `tests/db/entity_payment_routing.sql` **31/31**. It covers: a second entity starts offline; a second online entity is refused (direct SQL and the admin RPC); cross-tenant flag change refused; membership invoice issued by the Association and camp by the Sàrl; the snapshot records the flag; Sàrl invoice routed to the account and Association invoice null; cross-org lookup null; checkout row refused for the Association (`ENTITY_OFFLINE_ONLY`) and for a platform/null account, accepted for the Sàrl; resolver not callable by authenticated or anon; two online entities mean nobody online; an invoice issued while bank-only stays bank-only; no account means nothing online; mismatched Stripe payment booked and flagged; a Sàrl payment is not flagged; report totals per entity; coach, guardian and anon refused; other club's finance sees 0 rows; inverted range refused; single-entity club works without set-up. `tests/db/payment_fixes.sql` updated (sessions now name the routed account) 17/17. zzPAY databases dropped by the harness. |
| `npx tsc --noEmit` | 0 errors |
| `npx vitest run` | **114 files, 1,719 tests passed**. New `tests/unit/entity-payment-routing.test.ts` (12): routing; methods without card or TWINT for the Association; **server-side refusal of Checkout and PaymentIntent for an Association invoice with no Stripe call**; one session for a Sàrl invoice; reminder wording; per-entity totals and CSV. New `tests/unit/qr-bill-spec.test.ts` (7): Association and Sàrl payloads against the spec validator, QR-IBAN + QRR, empty debtor, character set and lengths, refusals, validator negatives. `checkout-session-reuse` and `stripe-return-urls` mocks now return the routed account. |
| `node scripts/i18n-check.mjs --strict` | **0 errors, 0 warnings** (en, fr, de, it, es and the CH/GB overlays). Client keys regenerated. |
| `npm run build` | Passes (exit 0). The new route `/admin/finance/entities` is built. |
| **`wave1/pay2`** `scripts/db-test.sh` (`DB_TEST_PREFIX=zzP2`) | **84 of 84 suites, 6,711 assertions, 117 migrations**. New `tests/db/payment_routing_hardening.sql` **26/26**. It covers: S1 (cron list, reminders, overdue after "failed", `autopay_begin_charge` refuses and claims nothing, service-only); S3 (a legacy invoice follows the single entity both ways, cross-tenant, two entities); N5 (platform payment on association and Sàrl invoices flagged, routed Sàrl and QR-bill payments not flagged, finance sees the flags, org B does not); N6 (lock held, second online refused). Without 108900, 11 of these assertions fail. `entity_payment_routing` 31/31, `payment_plans` 161/161, `payment_fixes` 17/17. zzP2 databases dropped. |
| **`wave1/pay2`** `npx tsc --noEmit` / `npx vitest run` / `npm run test:payments` | 0 errors / **118 files, 1,778 tests** / 22 passed. New `tests/unit/payment-routing-hardening.test.ts` (15): S1 (`chargeOne` bank-only and wrong account: no claim, no Stripe call; Sàrl charged; `chargeOffSession` re-check; no card saved on an offline profile; `startAutopaySetup` refusal and success); S2 (trigger refusal and other store failure: the session is expired, refused, never a second session; the automatic-methods path; the happy path still gives one session); N3 (decimals and formulas; the entity CSV keeps -25.50); N2 (code mapping). `tests/unit/billing-cron.test.ts`: route mock added, plus a bank-only case. |
| **`wave1/pay2`** `node scripts/i18n-check.mjs --strict` | 0 errors, 0 warnings. 10 new keys in en / fr / de / it / es, client keys regenerated. |
| **`wave1/pay2`** `npm run build` | Passes (exit 0). |

## 4. Production rollout (founder approval required; nothing done)

Preconditions: release the code and the migrations **108500 and 108900** together, because the code calls `invoice_online_account()`. Run the migrations first (108500, then 108900) and then deploy the code (the old code ignores the new objects). `20250420108400` is a no-op on production by design, and these migrations do not depend on it being recorded.

1. **Dry run** on production, as one transaction that is rolled back:
   ```sql
   begin;
   \i supabase/migrations/20250420108500_entity_payment_routing.sql
   select public.invoice_online_account(i.id, i.org_id) is not null as online, i.activity, count(*) from public.invoices i group by 1, 2;
   -- expected: club_membership -> false (4), selection -> true (2)
   select count(*) from public.billing_entities where accepts_online_payments;  -- expected 1
   -- 108900: first compare the live bodies it replaces with the repo (rollback base)
   select p.proname, md5(pg_get_functiondef(p.oid)) from pg_proc p
    where p.pronamespace = 'public'::regnamespace and p.proname in ('plans_cron_work', 'autopay_begin_charge');
   -- expected (repo bodies of 20250420101000, PG 16 local): autopay_begin_charge d822635c858882720c5bffa39241c31c,
   -- plans_cron_work 839630bd406585a5c582355609b067b8. If different, capture the live bodies into the 108900 rollback file first.
   \i supabase/migrations/20250420108900_payment_routing_hardening.sql
   select public.invoice_online_account(i.id, i.org_id) is not null as online, i.activity, count(*) from public.invoices i group by 1, 2;
   -- expected unchanged: club_membership -> false (4), selection -> true (2)
   select jsonb_array_length(public.plans_cron_work(o.id)->'charges') from public.organizations o;  -- expected 0 (autopay off)
   rollback;
   ```
2. **Apply** in a single transaction: `begin; \i …20250420108500_entity_payment_routing.sql; \i …20250420108900_payment_routing_hardening.sql; commit;`. Record both in the migration history as for the earlier releases.
3. **Deploy the code**. Smoke test with test data or the founder's own account:
   - a Sàrl camp invoice shows Card / TWINT; an Association membership invoice shows only the bank / QR-bill notice and the QR-bill PDF with the Association IBAN;
   - `POST /api/stripe/payment-intent` for an Association invoice returns 409, with the message in the user's language;
   - parent "Payment plans": no card buttons and no autopay offer for an Association plan.
4. **Data**: `docs/audit/2026-12-20/fixes/prod-data-pay-wave1.sql`.
   - §0 preview: the entity flags and routes are **already correct**, so no change is needed.
   - §1 enables reminders at 7/14 days (30 final, 60 collection, no fees). It is a separate approval, recommended for 5 Jan 2027 (after the dead fortnight). It sends nothing at once (0 open invoices).
   - Also check that the `dlang` plan includes the `accounting` feature, because the dunning cron only runs for clubs with it.
5. **Rollback**: first `docs/audit/2026-12-20/fixes/rollback/20250420108900_rollback.sql` (restores the 108500 / 101000 bodies of the 5 functions; it can also be applied alone, since the code keeps refusing bank-only invoices itself), then, if needed, `docs/audit/2026-12-20/fixes/rollback/20250420108500_rollback.sql`. It drops the 3 triggers and 5 functions and restores `billing_entity_snapshot_of` from the captured live definition. Revert the code together with it: without the RPC the lookup fails closed, so card and TWINT would be off for everyone, while QR-bill keeps working.

## 5. Open points (not done here)

- **Stripe account owner**: confirm in Stripe that the connected account's legal entity is the Sàrl (legal-counsel-assistant, finance-analyst).
- **Donations** (`src/lib/actions/operations-sponsors.ts`) and **SaaS / plan checkouts** are not invoice-based, so they still charge the org account (the Sàrl). If a fundraising campaign belongs to the Association, that is commingling. Decide before any campaign is published (legal / finance).
- **Instalment overdue reminders** (`src/lib/plans/cron.ts`, `notifyFamily("overdue")`) do not carry the "How to pay" row yet. Only the dunning e-mails do. Their link goes to the invoice page, which is routed correctly.
- **Webhook**: `apply_stripe_payment` still accepts the org account for any invoice of the org. The new DB flag makes the case visible. Adding a hard `ENTITY_MISMATCH` refusal would leave money unbooked, so it is not recommended.
- **Gate 2 (PAY-13)** is still open: a first live TWINT payment on a **Sàrl** invoice (for example a camp). It can no longer be an Association invoice, as the roadmap N09 assumed before this decision.
- PAY-14 manual step: SIX validation portal and a scan with two bank apps of one Association slip and one Sàrl slip.
- The local dev Supabase does not have `20250420108400` / `108500`. Other agents testing locally will see card / TWINT off until they apply them, because the lookup fails closed.
