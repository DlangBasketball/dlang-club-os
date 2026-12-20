# Payment fixes, 2026-12-20 (PAY-10, PAY-14, PAY-15, PAY-16, PAY-18, PAY-20, PAY-27)

Owner: payments-engineer. Scope: staging/local code only. Nothing is deployed, committed or run on production.
Production data changes are prepared in `prod-data-pay.sql` and **not executed**. They need founder approval.
Hand-off: security-reviewer (every change). legal-counsel-assistant and finance-analyst for PAY-18 and PAY-20/27 (who holds funds, automatic charging).

## Changes

### PAY-16 (P0): parent invoice page uses the invoice's issuing entity; no sample data is ever shown
- `src/lib/swiss-payments.ts`: new validators
  - `isValidIbanChecksum`, `isPlaceholderIban` (SIX documentation samples such as `CH4431999123000889012`, plus all-zero accounts), `isUsableIban`
  - `isPlaceholderTwint` (`+41 00 000 00 00`, a leading 0 after the country code, repeated digits, numbers that are too short)
  - `isPlaceholderText` (Demo / Sample / Example / Exemple / Beispiel / Muster / Esempio / Ejemplo / Placeholder / Lorem as whole words)
  - `paymentDataIssues`, `sanitizePaymentSettings`, `resolveInvoicePaymentSettings` (= `applyBillingEntity`, then sanitize; the same step the PDF uses).
- `src/lib/data/payment-settings.ts`: the payer-facing club settings are sanitised at the source. A Demo creditor name falls back to the organisation name. The canonical `creditor_name`/`twint_number` keys are read, and so are the legacy `creditor`/`twint` keys written by the settings form.
- `src/lib/payments/settings.ts`: `organizations.payment_settings` IBAN, QR-IBAN, TWINT and creditor name are sanitised. `methodsForInvoice(profile, currency, swiss?)` takes the invoice's own creditor settings, so bank and QR methods follow the entity IBAN.
- `src/lib/payments/invoice-settings.ts` (new): `invoicePaymentSettings(invoiceId, orgId, club)`. It reads the snapshot with the service role, after the caller's RLS read has authorised the invoice.
- `src/app/(parent)/parent/invoices/[id]/page.tsx`: uses `invoicePaymentSettings`, the entity creditor name, the RF reference when PAY-15 applies, and an IBAN grouped in blocks of 4. TWINT and bank lines show only real values. When nothing valid is left and there is no online method, the page shows `payments.noValidInstructions` ("contact the club", 5 languages). The QR-bill download and instalment QR show only when a valid QR-bill can be built.
- `src/app/(admin)/admin/invoices/[id]/page.tsx`: same entity-aware settings. Shows the RF slip reference under the stored QRR.
- Save-time rejection: `src/lib/payments/account-validation.ts` (`paymentAccountError` returns `INVALID_IBAN` / `PLACEHOLDER_PAYMENT_DATA` / `QR_IBAN_NOT_QR`). It is used in `saveBillingEntity` (`src/lib/actions/billing.ts`) and `updatePaymentInstructions` (`src/lib/actions/settings.ts`). The latter now also writes the canonical keys, and `src/lib/data/settings.ts` reads them.

### PAY-15 (P0): a QR-bill is produced when the entity has only a normal IBAN
- `resolveQrBillAccount(settings, reference, { invoiceNumber })`: a QRR invoice with no real QR-IBAN (QR-IID 30000–31999) now uses the normal IBAN with an **RF creditor reference derived from the invoice number** (`scorFallbackReference`, mirrors `public.scor_reference`). Without a number it uses NON. Previously the result was null, so no QR-bill was printed.
- Sanitising moves a normal IBAN stored as QR-IBAN to the IBAN field. This covers the prod-shape entities and the existing locked invoice snapshots.
- Reconciliation still works automatically:
  - `src/lib/accounting/matching.ts` accepts the RF fallback reference.
  - Migration `20250420108000_payment_fixes.sql` replaces `find_invoice_by_reference`. The base is the **production** definition (`pg_get_functiondef`), plus the RF clause. Exact stored-reference matches are preferred.
- Validation on save: a normal IBAN in the QR-IBAN field is refused with `QR_IBAN_NOT_QR`.
- Callers updated: PDF (`src/lib/invoice-pdf-response.ts`), shop order page, operations PDF (guarded with `hasQrCreditorAddress`).

### PAY-14 (P1): QR-bill slip conforms to the Swiss Payment Standards layout
- `src/lib/invoice-pdf.ts`: an A6 slip of 210 × 105 mm at the bottom of the page. It moves to its own page when the invoice body reaches the slip area.
  - Receipt (62 mm): title 11 pt; headings 6 pt bold and values 8 pt; Account / Payable to, Reference, Payable by (or a blank field with corner marks); Currency/Amount; Acceptance point.
  - Payment part (148 mm): QR 46 × 46 mm with error correction M and a Swiss cross of 7 × 7 mm (white border, black square, white cross); amount section; information section (headings 8 pt, values 10 pt) with Additional information.
  - Dashed separation lines and "Separate before paying in".
  - IBAN and RF are grouped in blocks of 4, and QRR in blocks of 5. Amounts use a space as thousands separator.
  - New labels in 5 languages: `pdf.qrBill.receipt`, `acceptancePoint`, `additionalInfo`, `payableByBlank`, `separate`.
- `buildSpcPayload`:
  - The debtor block is `S` only with name, postcode and town; otherwise all 7 lines are empty. This removes the invalid `S` with empty postcode and town.
  - The creditor needs name, postcode and town (`hasQrCreditorAddress`); otherwise no slip is printed.
  - Fields are truncated to the SIX lengths.
  - The PDF fills the debtor from the payer record or the family address (same org).
- Still open, needs manual checks: validation in the SIX validation portal and a scan with two bank apps (acceptance criterion PAY-14). The QR content is verified (see below). The visual check used the locally rendered PNG.

### PAY-10 (P1): one open Stripe Checkout session per invoice; overpayment alert
- Migration `20250420108000_payment_fixes.sql` adds the table `invoice_checkout_sessions`:
  - columns: org, invoice, instalment, session id, account, amount_minor, currency, url, status, expires_at
  - RLS: read by admin/finance of the same org only. Insert, update and delete policies are `false` for clients; writes happen server-side with the service role.
  - Org guard trigger (`CROSS_ORG_REFERENCE`), unique session id, and checks on amount, currency and status.
  - Types are added by hand to `src/types/database.ts`.
- `src/lib/payments/checkout-reuse.ts` (pure):
  - `planCheckout` reuses an open session for the same invoice, instalment, account, amount and currency when more than 10 min remain. Every other open session is expired.
  - `blocksNewCheckout`: a session completed in the last 3 days for at least the amount due refuses a new one.
  - `checkoutIdempotencyKey`: per invoice, instalment, amount, currency, 30-minute window and payer hash. No email appears in the key.
  - `checkoutExpiresAt`: 60 to 90 min, fixed per window, so Stripe idempotent replays have identical parameters.
- `src/lib/stripe-connect.ts` `createInvoiceCheckout`:
  - Checks every stored open session at Stripe. It reuses a session or expires it; if expiring fails because the session completed, no new session is created.
  - Refuses with `NOTHING_DUE` when the balance is 0.
  - Passes `expires_at` and the idempotency key on every create, including the automatic-methods fallback with its own key variant.
  - Stores the new session.
  - `createInvoicePaymentIntent` also refuses with `NOTHING_DUE`.
- `CheckoutRefused` (`NOTHING_DUE`, `PAYMENT_IN_PROGRESS`, `CONNECT_REQUIRED`) is mapped to translated messages (`payments.checkoutErrors.*`) in `createCheckoutSession`, the plan checkouts, the shop and `/api/stripe/payment-intent`.
- Webhook (`src/lib/payments/stripe-webhook.ts`):
  - `checkout.session.completed` and `checkout.session.expired` update the stored row, scoped by `event.account`.
  - After a payment is applied, `notifyOverpayment` (`src/lib/payments/overpayment.ts`) inserts an in-app `notifications` row (type `payment`, link `/admin/invoices/:id`) for every admin and finance user of the invoice's org. The org comes from the invoice row. Text is in the user's language (`payments.overpaidAlert.*`). The alert is idempotent per recipient and amount, never refunds anything, and never fails the event.
- Not covered: the separate PaymentIntent route (`/api/stripe/payment-intent`, embedded element) remains a second way to pay the same invoice. It is idempotent per invoice and amount. Decide whether to keep both entry points (product decision).

### PAY-27 (P1): never charge anyone automatically
- `src/lib/plans/autopay-gate.ts`: `autopayPlatformEnabled()` is true only when `AUTOPAY_ENABLED=true`. `autopayAllowed(clubSetting)` requires the env flag AND the club setting.
- Off by default everywhere:
  - `toPlanSettings` (effective `autopayEnabled`)
  - cron: no `autopay_begin_charge` and no charge step; families with saved cards still get the period invoice email
  - `chargeInstalmentNow` / `chargeOne` return `skipped`
  - `chargeOffSession` throws before any Stripe call (defence in depth)
  - `startAutopaySetup` and `setAutopayEnabled(true)` return `AUTOPAY_DISABLED`
  - saving plan settings stores `autopay_enabled=false` while the flag is off
  - the admin settings form hides the autopay controls and shows `plans.settings.autopayPlatformOff`.
- `.env.example`: `AUTOPAY_ENABLED=false` (name only). `src/lib/env.ts`: `env.autopayEnabled()`.
- The prod setting is not changed. `prod-data-pay.sql` §3 sets `autopay_enabled=false`; prepared, not executed.

### PAY-20 (P1): no platform-account fallback
- `src/lib/payments/connect-policy.ts`: `connectRequired(flag)` defaults to true. `platformFallbackAllowed(flag, key)` is true only when `STRIPE_CONNECT_REQUIRED=false` AND the key is a Stripe **test** key.
- `getOrgPaymentProfile` uses it. `createInvoiceCheckout` and `createInvoicePaymentIntent` call `assertClubAccount`, which throws `CONNECT_REQUIRED` for a club without a connected account.
- `.env.example` is now `STRIPE_CONNECT_REQUIRED=true`. `src/lib/env.ts` has `env.stripeConnectRequired()`.

### PAY-18 (P0): design only
See `PAY-18-entity-stripe-accounts.md`. It recommends one connected account per billing entity, with about 6 engineering days of effort plus the KYC lead time.

## Test results (exact)

| Check | Result |
|---|---|
| `npx vitest run` | **103 files, 1636 tests passed, 0 failed**. New: `tests/unit/payment-fixes.test.ts` (21), `tests/unit/checkout-session-reuse.test.ts` (5), plus 3 PAY-27 tests in `billing-cron.test.ts`. Updated for the intended behaviour changes: `swiss-payments.test.ts`, `billing-foundation.test.ts`, `billing-cron.test.ts` (flag on for the mechanics), `stripe-return-urls.test.ts` (session-store mock). |
| `npx tsc --noEmit` | **0 errors** (final run). An earlier run showed `src/lib/actions/notifications-admin.ts` errors from another agent's concurrent edit; they were gone in the final run. |
| `npm run -s i18n:sync && node scripts/i18n-check.mjs --strict` | **0 errors**. 1 warning that is not from this change: `es systemPages.notFound.code = "Error 404"`, a key added concurrently by another workstream. All new payment keys are complete in en, fr, de, it, es. |
| `scripts/db-test.sh` (`DB_TEST_PREFIX=zzpay`, throwaway PG16) | All 109 migrations apply, including `20250420108000_payment_fixes.sql`. **77 of 78 suites pass, 6143 assertions.** New `tests/db/payment_fixes.sql`: 17/17 pass (RLS admin/finance read; coach, guardian, anon and other-club read nothing; no client writes; cross-org guard; RF lookup; cross-tenant lookup returns null). **1 failure not from this change**: `tests/db/messaging_tenant_hardening.sql` "programme …043: 2 taken (confirmed)". This is registration capacity (`ca_capacity_taken`), in another workstream's area, and touches no payment object. |
| QR-bill, synthetic (entity IBAN = synthetic normal IBAN `CH9300762011623852957` in both `iban` and `qr_iban`, stored QRR reference, org-level demo settings) | Payload has 31 lines: `SPC/0200/1`, account `CH9300762011623852957`, creditor `S` with entity name and address, amount `1490.00 CHF`, debtor `S` with postcode and town, `SCOR` `RF97CLUB20260004`, message `CLUB-2026-0004`, `EPD`. The sample QR-IBAN, the TWINT placeholder and the Demo name were all removed. PDFs were rendered in fr, de and en (long-body variant, where the slip moves to page 2, blank debtor field with corner marks). The PDFs and PNGs are in the session scratchpad and are not committed. |
| `prod-data-pay.sql` | PREVIEW queries run read-only on prod and return the expected values (demo payments, 2 entities with qr_iban = iban and IID 80808, autopay true with 0 active mandates). The full script was dry-run on local Supabase with every COMMIT replaced by ROLLBACK: syntax OK. |

## Rollback

- **Code:** revert the files listed above. No data depends on them.
  - Without the migration, `createInvoiceCheckout` fails to read `invoice_checkout_sessions`. Revert the code and the migration together, or keep the migration.
- **Migration `20250420108000_payment_fixes.sql`** (additive):
  - `drop table if exists public.invoice_checkout_sessions cascade; drop function if exists public.invoice_checkout_sessions_guard();`
  - Restore `find_invoice_by_reference` from the production definition quoted in the migration header, i.e. the same body without the RF clause and without the `order by`.
  - Dropping the table only removes the session cache. Payments are unaffected.
- **Env:** `AUTOPAY_ENABLED=true` re-enables autopay, but only for clubs whose own setting is also on. Approving that needs the founder. `STRIPE_CONNECT_REQUIRED=false` has no effect with a live key, by design.
- **Prod data:** every section of `prod-data-pay.sql` has its own commented ROLLBACK statement.

## Follow-ups (not done here)
- PAY-14: SIX validation portal and a scan with two bank apps. Pair it with the first real prod QR-bill after the data fix.
- PAY-18: build option A after legal and finance sign-off.
- PAY-10: decide whether to keep the embedded PaymentIntent route next to Checkout.
- Overpayments from manual payments (PAY-22) do not raise the alert yet. Call `notifyOverpayment` from `record_offline_payment` paths if wanted.
- Founder: approve and run `prod-data-pay.sql`, and set the Vercel env (`STRIPE_CONNECT_REQUIRED=true` or unset, `AUTOPAY_ENABLED` unset or false).
