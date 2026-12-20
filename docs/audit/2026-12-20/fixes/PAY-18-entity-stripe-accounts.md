# PAY-18: card and TWINT money per legal entity (design note)

Status: design only, nothing built. Date: 2026-12-20. Owner: payments-engineer.
Required sign-off before build: founder, legal-counsel-assistant (who holds which money, Stripe merchant of record), finance-analyst (fees, reporting), security-reviewer.

## Problem

DLang has one organisation (`dlang`) with two issuing legal entities in `billing_entities`:

- the association (DLang Sports Basketball Club): memberships, and every category without a route;
- the SARL (Swiss Preparatory Sports Academy): camps, selection, training, shop.

Bank transfers and QR-bills already go to the right entity, because the invoice snapshot carries the entity IBAN. Card and TWINT payments go to a single Stripe connected account per organisation (`organizations.payment_settings.stripe.account_id`; `connectOptions()` in `src/lib/stripe-connect.ts`; `org_for_stripe_account()`; `apply_stripe_payment(p_account)` checks the org account). So the association's card and TWINT money and the SARL's card and TWINT money land in the same Stripe balance and are paid out to the same bank account. That is commingling between two legal persons. It also means Gate 2 cannot be signed off for both entities.

## Options

### A. One connected account per billing entity (recommended)

Each `billing_entities` row can own a Stripe connected account. A charge goes to the account of the invoice's issuing entity, taken from `invoices.billing_entity_snapshot`. That snapshot is locked at issue, so a re-route never moves money that is already in flight.

- Data: `billing_entities.stripe_account_id text unique`, `stripe_charges_enabled bool`, `stripe_payouts_enabled bool`, `stripe_details_submitted bool`, `stripe_account_type text`. Add `stripe_account_id` to `billing_entity_snapshot_of()`, so new snapshots carry it.
- Charge: replace `profile.stripeAccountId` with `accountForInvoice(invoice)`. The order is: snapshot `stripe_account_id`, then the entity's current account (same entity id), then **refuse**. Never fall back to the org account when the entity has its own legal identity. The only exception is an explicit, audited org setting that says "this entity collects through the org account", and that setting must not be the default.
- Fee: `resolve_application_fee` stays per org (one SaaS customer). Optionally record the entity on the fee row.
- Onboarding: an admin screen in Settings > Billing entities with "Connect Stripe" per entity. It runs `ensureConnectAccount` with `metadata: { org_id, billing_entity_id }`, and the business profile uses the entity's legal name.
- Webhook: resolve the tenant and entity from `event.account`. Use `org_and_entity_for_stripe_account(acct)`, which looks in `billing_entities.stripe_account_id` first and then in the org account. `apply_stripe_payment` checks that `p_account` equals the snapshot account of the invoice (new `ACCOUNT_MISMATCH` rule), instead of the org account. `account.updated` updates the entity row.
- Reporting: the `payments.stripe_account_id` already stored per payment gives the entity of every card and TWINT payment. This feeds PAY-19 (finance per entity).
- Pros: one login, one club, one parent experience. Each entity is merchant of record for its own sales, with its own payouts and statements. It fits the white-label model: any club with several legal entities, such as a club plus an academy or a foundation, gets this for free.
- Cons: two Stripe onboardings (KYC for the association and for the SARL). Disputes, refunds and Connect fees are per account. Every Stripe call site must use the invoice account: Checkout, PaymentIntent route, refunds (`accounting.ts`), autopay (switched off, PAY-27), the shop and donations.

### B. Two organisations (association org and SARL org)

Split DLang into two tenants, each with its own connected account (today's model unchanged).

- Pros: no payment code change. Strongest separation (data, roles, finance).
- Cons: families, athletes, guardians and consents would be duplicated or need cross-org sharing, which the platform deliberately forbids (CLAUDE.md §4). Parents get two accounts or an org switcher for one club. Programmes, teams, attendance and the coach app would be split, and so would the membership-to-camp discount rules. This is a large migration of live data. It fixes the money but breaks "one club OS".

### C. Separate charges and transfers from one platform account

Not acceptable. DLANG would hold club money, which conflicts with doc 05 and PAY-20.

## Migration sketch (option A)

1. `20250420108100_entity_stripe_accounts.sql` (additive): add the columns and a unique index on `billing_entities.stripe_account_id`. Add a `set_entity_stripe_account(p_entity, p_account_id, ...)` service-role RPC (org check). Add `entity_for_stripe_account(p_account)`. Extend `billing_entity_snapshot_of()` with `stripe_account_id`. Write RLS tests: an admin of the same org reads the flags, nobody writes from the client, and a cross-tenant lookup returns null.
2. Code: add `src/lib/payments/accounts.ts` with `accountForInvoice()`. Switch Checkout, the PaymentIntent route, refunds, shop checkout and plan checkouts to it. Make `assertClubAccount()` check the invoice account. In the webhook, add entity resolution and update `account.updated`.
3. `apply_stripe_payment`: base the change on the production definition from `pg_get_functiondef`. The account check becomes `p_account in (snapshot account, entity current account)`. Keep the org account accepted only for invoices issued before cut-over whose snapshot has no account.
4. Onboarding UI per entity, with i18n in 5 languages.
5. Cut-over: onboard the SARL account in test mode, then live. Invoices issued after cut-over carry the SARL account. Open pre-cut-over SARL invoices still charge the org (association) account. Finance must decide whether to accept that for the tail or to re-issue those invoices (credit note plus new invoice, never an edit).

## Webhook mapping (option A)

| Event | `event.account` | Resolution |
|---|---|---|
| `checkout.session.completed`, `payment_intent.succeeded` | entity account | `entity_for_stripe_account` gives (org, entity). The invoice is read by `metadata.invoice_id`. `apply_stripe_payment` requires snapshot account = `event.account`. |
| `charge.refunded`, `refund.updated` | entity account | The payment row is looked up by PI id and must have the same `stripe_account_id`. |
| `account.updated` | entity account | Update the `billing_entities` flags (or the org flags for the legacy org account). |
| any | none (platform) | Ignored for club money (PAY-20). |

## Effort (option A)

| Part | Estimate |
|---|---|
| Migration + RLS tests | 1 day |
| Account resolution, all charge and refund call sites, webhook | 2 days |
| Entity onboarding UI + i18n | 1 day |
| Tests (unit + DB + Stripe test-mode end to end for both entities) | 1.5 days |
| Security review, cut-over runbook | 0.5 day |
| **Total** | **about 6 engineering days**, plus KYC lead time for the second Stripe account (days to weeks, outside our control) |

Option B: about 3 to 4 weeks, with high risk to live family data. Not recommended.

## Interim until option A ships

- Card and TWINT stay on the single org account. Finance must reconcile entity revenue from `invoices.billing_entity_id` and move the SARL share between bank accounts with documented inter-company transfers. Legal and finance must confirm this interim treatment.
- Alternative interim with no commingling: for SARL categories, offer only QR-bill and bank transfer, which already go to the SARL IBAN, and switch off card and TWINT. That would need a per-entity method switch, about half a day of work.
