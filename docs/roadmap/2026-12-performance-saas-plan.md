# DLang OS: performance app and multi-sport SaaS plan

**Date:** 22 Dec 2026. **Status:** proposal for the founder to approve. Nothing in it is built yet.
**Brief:** `docs/prompts/2026-12-22-performance-app-and-saas-mission.md`, §4 step 1 ("Plan").
**Baseline:** audit of 20 Dec 2026 (`docs/audit/2026-12-20/README.md`, `00-REGISTER.md`). There are 179 open rows: 82 PARTIAL, 67 FAILED, 15 NOT IMPLEMENTED and 15 BLOCKED. A row closes only with evidence (a test, a screenshot or a log). Appendix A maps every open row to an item in this plan.
**Dates:** taken from `docs/company/00_EXECUTIVE_PLAN.md` §4, shown as base / downside.

---

## 0. Founder summary (one page)

**Where we are.** The app already does most of what a club needs. The 21 Dec releases fixed the worst security and payment bugs. Two things still stop us from going live properly. First, a real payment has not yet gone all the way through. Second, the safety basics are not switched on: backups, error alerts and branch protection. Some features look finished but have never been tested, because the agents cannot reach staging.

**Now (22 Dec – 19 Jan, which includes the 21 Dec – 4 Jan holiday).**
- Holiday weeks: work on staging only, with no release. We fix the QR-bill layout so banks accept it. We record the database objects that exist only on production. We build the phone test suite (FR and EN, phone and desktop, dark and light). We write the design rules for the new athletic look.
- 5 – 13 Jan: card and TWINT money for the association and the Sàrl go into separate Stripe accounts. Payment reminders after 7 and 14 days run on their own. Staff get two-step login. Backups and monitoring go on. First release around 13 Jan, only if you say yes.
- 14 – 19 Jan: the coach "Today" screen with attendance that works offline. A demo club that resets every night, for sales meetings. Club subscriptions tested end to end on staging. Public club signup closed on production until we are allowed to sell. Second release around 20 Jan, only if you say yes.

**Next (20 Jan – 31 Mar).** Finance report per legal entity. The AI assistant made safe for the DLang beta. The new parent home and push notifications. Fast pages on phones. Sport packs: basketball plus a second sport. Better self-service onboarding with CSV import. A first version of the platform admin.

**Later (from April 2027).** Game-day live stats, player cards, the team feed, native apps, a public API, custom domains, accounting connectors, more sports, and the EU and US pilots.

**What only you can do (each takes minutes, and the click paths are in §4).**
1. Turn on backups and point-in-time recovery in Supabase.
2. Turn on branch protection for `main` in GitHub.
3. Create an EU Sentry project and put its key into Vercel yourself. Never paste a key in chat.
4. Put Stripe test keys on staging, and give the agents scoped staging access.
5. Decide about Stripe (question D1), then complete the Sàrl's Stripe identity check.
6. Scan two test QR-bills in each bank's e-banking app.
7. Make one live TWINT payment yourself.
8. Legal: assign the IP by 31 Dec, have counsel review the compliance pack by 15 Jan, book the external security review, get insurance quotes, and settle VAT with the fiduciary.
9. Website: remove the duplicate and CHF 0 WooCommerce products and fix the French pages.
10. Send authentic photos that have media consent.
11. Answer the 5 decisions in §4 and say yes or no to each release.

**Dates against the gates (honest view).**
- *Gate 2, a real TWINT payment reconciling:* the 18 Dec target was missed. New target: first live TWINT about 15–20 Jan, and 10 real payments by **31 Jan** (the downside date). This is at risk if Stripe access arrives late.
- *Gate 4.1, DLang live (base 14 Feb / downside 31 Mar):* **14 Feb is possible** if your actions above are done by 9 Jan. **28 Feb is the realistic date.** It slips to 31 Mar if the Sàrl Stripe check or the bank QR test is slow.
- *Gate 4.2, first paid external club (base 31 Jan / downside 31 Mar):* **we will not make 31 Jan.** Most of the conditions are legal and business ones: IP, counsel, security review, insurance and VAT (VAT is planned for 31 Mar). Plan for **31 Mar**. Until then: audits, demos and written price acceptance are fine. Signed paid contracts and imports of another club's real data are not. A signed club goes live only on workflows DLang has already run.

---

## 1. How to read the roadmap

- **Workstreams:** A = go-live blockers, B = performance app, C = sellable SaaS, D = built to evolve.
- **Status:** *built* = the code exists and the audit verified it. *Partial* = the code exists but is unverified or incomplete. *Missing* = no code. The path is the evidence.
- **Effort** (agent work plus review): S ≤ 1 day, M 2–4 days, L 1–2 weeks, XL more than 2 weeks.
- **Gate:** 4.1 = DLang live, 4.2 = sell in Switzerland, G1 = Gate 1 audits, OKR = `00_EXECUTIVE_PLAN.md` §5.
- **Rows are in dependency order** within each horizon. Every item follows the CLAUDE.md definition of done. Each one closes its register rows only with evidence in `docs/audit/<date>/evidence/`.

## 2. Dependency-ordered roadmap

### 2.1 Now (22 Dec 2026 – 19 Jan 2027)

| ID | WS | Item | Status today (evidence) | Owner agent | Acceptance criteria | Gate | Effort | Depends on | Founder action |
|---|---|---|---|---|---|---|---|---|---|
| N01 | D | ADRs 0001–0006: module boundaries; one source of truth per tenant setting (plan, locale, time zone, currency); plan entitlements vs per-org rollout flags; sport packs as versioned data; domain-event outbox; per-entity Stripe accounts | Missing: no `docs/adr/`. Duplicated config is shown by SCALE-09/12 in `07-engagement-scalability.md` | cto-architect | 6 ADRs in `docs/adr/`, status "Proposed", each citing its register rows and giving an expand → migrate → contract path | 4.1, 4.2 | S | none | N |
| N02 | A | Safety switches: backups + PITR + logged restore drill; branch protection; Sentry (EU); uptime monitors; release record + rollback procedure | Partial: code is ready (`src/lib/observability/error-reporting.ts`, `src/instrumentation.ts`, `src/app/api/health`), but the settings are off (README §6 items 1, 5, 6) | devops-sre | PITR on (screenshot); restore into a throwaway project logged; a test error visible in EU Sentry; monitors alert on a forced failure; a direct push to `main` is rejected | 4.1 | S | none | **Y:** the clicks in §4 F1 |
| N03 | A | Real staging access for agents (staging parity) | Blocked: OPSX-13, UX-30; 15 BLOCKED rows trace back to this (`00-REGISTER.md`) | devops-sre | Agents run Stripe test mode, crons with `CRON_SECRET`, VAPID push and email on staging; tokens are scoped and live in env only, never in chat or the repo | 4.1 | S | none | **Y:** create scoped Vercel/Supabase staging tokens and set them in the agent environment |
| N04 | A | Capture production-only schema in a migration (10 tables incl. `player_badges`, `skill_tags`, `problem_reports`, `session_pulses`, `ride_vehicles`; about 50 functions incl. `billing_entity_set_online_payments`) | Failed: SEC-03 in `01-security.md` | backend-db-engineer (+ devops-sre) | The migration is a no-op on production (dry-run diff empty); it rebuilds the same objects locally; RLS and cross-tenant tests for every captured table; `src/types/database.ts` updated; db-test green | 4.1 (rebuildable DB), 4.2 (security review) | L | none | **Y:** approve a read-only schema dump of production |
| N05 | A | QR-bill v2.4: receipt + payment part (A6), Swiss cross, grouped IBAN, valid structured debtor address | Partial: the payload is valid, but the layout is not compliant and the debtor address is invalid at `src/lib/swiss-payments.ts:202` (PAY-14/15, `02-payments.md`) | payments-engineer | Unit tests against SIX samples; PDFs for both entities' IBANs; 2 test bills per bank accepted by the e-banking scanner (screenshot) | 4.1 | M | none | **Y:** scan the test bills in e-banking |
| N06 | A | Card + TWINT on staging in Stripe test mode: checkout → webhook → paid → reconciled; duplicate and failure cases | Blocked: PAY-06, OPS-15, SEC-14. Code: `src/app/api/stripe/{webhook,payment-intent,connect}`, `src/lib/payments/stripe-webhook.ts` | payments-engineer | Recorded run: one checkout per invoice (PAY-10), a replayed webhook gives no second payment, a failed payment leaves the invoice open, autopay stays off (PAY-27), no platform-account fallback (PAY-20) | 4.1 (Gate 2) | S–M | N03 | **Y:** Stripe test keys, webhook secret and test-mode TWINT on staging |
| N07 | A | Per-entity Stripe Connect (option A): association and Sàrl each have their own connected account; charges follow the invoice's entity snapshot | Missing: design only in `fixes/PAY-18-entity-stripe-accounts.md`; today one account per org (`src/lib/stripe-connect.ts`) | payments-engineer + backend-db-engineer (migration) + frontend-engineer (settings UI) | As in the design note: snapshot account first, refuse otherwise; webhook `ACCOUNT_MISMATCH`; `account.updated` per entity; cross-tenant test; a Sàrl test-mode account receives a Sàrl invoice payment. Until live, Sàrl categories offer QR-bill only | 4.1 | L | N01, N06, decision D1 | **Y:** D1; Sàrl Stripe KYC |
| N08 | A | 7/14-day payment reminders on cron | Blocked/partial: ENG-15, PAY-23, OPSX-04. Code: `src/lib/accounting/dunning.ts`; `/api/billing/cron` in `vercel.json` | backend-db-engineer | On staging, synthetic invoices 7 and 14 days overdue get exactly one reminder each, in the recipient's language; nothing for paid or credited invoices; never an automatic charge | 4.1 | M | N03 | N |
| N09 | A | First live TWINT payment, then ≥10 real DLang payments reconciled automatically (Gate 2) | Failed: PAY-13 | payments-engineer | Log of ≥10 live payments with zero manual steps; the first one is on an association invoice, so it does not wait for N07 | 4.1 (Gate 2) | S | N05, N06; Sàrl payments wait for N07 | **Y:** pay one live TWINT invoice yourself; send spring-term invoices |
| N10 | A | Password reset, expired-link handling, MFA (TOTP) required for admin and finance | Missing: AUTH-10, SEC-23. Partial: AUTH-14/15. Login is magic-link only (`src/app/(auth)/login`) | frontend-engineer (auth) + security-reviewer | Admin and finance cannot reach `/admin` without AAL2, checked on the server; reset flow works in FR and EN; e2e in the matrix | 4.2 (security review) | M | N03 (email on staging) | N |
| N11 | A | Reliable coach invites, with a test invite first | Partial: AUTH-19 (fix in `fixes/WAVE2-fixes.md`, released 21 Dec, not re-verified) | backend-db-engineer + qa-test-engineer | A test invite to the founder's own inbox arrives and is accepted, and the coach lands on `/coach`; a failed send shows a translated error and "Resend" | 4.1 | S | N03 | **Y:** decision D5; a test inbox |
| N12 | A | Re-verify every row fixed in the 21 Dec releases (about 45 rows, see Appendix A) and update the register | Partial: the fixes are released but have no evidence of closure | qa-test-engineer | Each row is VERIFIED with an evidence path, or reopened with a reason | 4.1, 4.2 | M | N03 | N |
| N13 | C | Close public self-serve signup on production until gate 4.2 (waitlist/contact page instead); open on staging and demo | Partial: `/signup` returns 200 on production (SCALE-09 evidence); no flag in `src/app/signup/*` or `middleware.ts` | backend-db-engineer | A platform setting, off by default in production; `/signup` shows the waitlist; e2e covers both states | 4.2 | S | none | N (recommended; see §4 F-extra) |
| N14 | A | Move brand and cover images off staging storage | Failed: PERF-08, WEB-14; steps in `fixes/PERF-08-storage-move.md` | devops-sre | Production pages load images only from production storage, through `next/image` | 4.1 | S | N02 | **Y:** release yes |
| N15 | A | Compliance pack: privacy notice FR/DE/EN naming the AI sub-processor, imprint, DPA, ROPA, DPIA (minors) + AI addendum, breach procedure; localised legal pages | Partial: templates in `docs/legal/*`; SEC-06, UX-07 failed or partial; `src/app/legal` | privacy-compliance-officer + legal-counsel-assistant | Dated drafts ready for counsel; counsel sign-off recorded; legal pages in FR/DE/EN | 4.2 (and the AI beta in 4.1) | M | none | **Y:** counsel review by 15 Jan; sign the AI provider's DPA |
| N16 | A | Websites: every "Register" button reaches the right app page; no duplicate or CHF 0 products | Failed: WEB-01, WEB-11, WEB-18; list in `fixes/camps-sync-table.md`; embed exists (`src/app/embed/[...widget]`, `src/app/embed.js`) but is not wired on the sites | gtm-strategist + frontend-engineer | Link-check output with 0 wrong targets; product list clean | 4.1 | S | none | **Y:** WordPress edits (or hand the list to the web editor) |
| N17 | B | Playwright matrix (FR/EN × 390 px/desktop × dark/light) + offline attendance e2e | Partial: `e2e/smoke.spec.ts` (51 lines); CI job in `.github/workflows/ci.yml`; PERF-20 not exercised | qa-test-engineer | Matrix green in CI for parent home, invoice payment, coach attendance, admin dashboard and public registration; the offline test proves one mark per athlete | 4.1 | M | none | N |
| N18 | D | Lighthouse CI budgets + `npm audit` high = 0 (zod upgrade) | Missing in CI; PERF-01 scored 47–69; OPSX-08/SEC-05 still have 1 high | devops-sre | CI reports mobile Lighthouse for `/`, `/login`, `/join`, `/register/camps`; it warns now and fails below 90 once X09 lands; audit has 0 high | 4.2 | S | none | N |
| N19 | B | Athletic design system v1: tokens, primitives, one display face, contrast checker for tenant palettes | Partial: `src/components/athletic/*` (7 components) used in about 6 files; 3 display faces (UX-17); contrast failures (UX-11) | ux-designer + frontend-engineer | Tokens only in `src/app/globals.css` / `tailwind.config.ts`; `scripts/contrast-check.mjs` passes default dark/light and 2 sample palettes; reference in `docs/design/` | 4.1 | M | founder OK on the font (CLAUDE.md §7 names Fraunces) | **Y:** approve the display face and the CLAUDE.md §7 edit |
| N20 | B | Coach "Today" + attendance in under 20 s, opening offline and syncing safely | Partial: localStorage draft and retry in `src/components/attendance/coach/attendance-sheet.tsx`; the sheet itself is not cached (PERF-20) | frontend-engineer | e2e at 390 px: 15 athletes marked in < 20 s; today's sheet opens offline once prefetched; no duplicate marks after sync | OKR Q1 O2 KR1 (28 Feb), 4.1 | M | N17, N19 | N |
| N21 | C | Demo sandbox club: `is_demo` flag (Stripe test only, no email or push), nightly reset, synthetic data | Partial: seeds and `docs/demo/README.md` exist; no flag and no reset (SCALE-13) | backend-db-engineer + tenant-onboarding-specialist | The demo login shows a full club; it resets nightly; it cannot send real email or take real money; cross-tenant test | G1 audits, 4.2 | M | N03 | N |
| N22 | C | SaaS billing end to end on staging: trial → checkout → active → entitlements; portal; founding CHF 290; onboarding fee waived; dunning grace; `subscriptions` is the single plan source (expand step) | Partial/blocked: `plans`/`plan_prices`/`subscriptions` (`20250420091700_platform_saas.sql`), `src/lib/platform/billing.ts`, `src/app/api/billing/{checkout,portal,webhook}`; SCALE-10 blocked, SCALE-12 failed | payments-engineer | A recorded run on staging in Stripe test mode; no code reads `organizations.plan` | 4.2 | M | N03, D2 | **Y:** create the SPSA platform Stripe account (separate from club accounts); D2 |
| N23 | C | Sales kit for the January–March committee window: FR/DE one-pagers, demo script, outreach sequence, Gate 1 audit template | Missing as assets (strategy only in `02_GO_TO_MARKET.md` §4) | gtm-strategist + ux-designer | Assets in `docs/gtm/`; claims checked against the claims policy in `07_BRAND_AND_MARKETING.md`; no "available now" wording before 4.2 | G1, 4.2 | S–M | N21 | **Y:** approve the wording; book the audits |

### 2.2 Next (20 Jan – 31 Mar 2027)

| ID | WS | Item | Status today (evidence) | Owner agent | Acceptance criteria | Gate | Effort | Depends on | Founder action |
|---|---|---|---|---|---|---|---|---|---|
| X01 | A | Finance report per legal entity | Missing: PAY-19 | backend-db-engineer + payments-engineer | Revenue, paid, open and fees per entity and month; ties to Stripe payouts and bank QR | 4.1 | M | N07 | N |
| X02 | A | AI assistant hardened for the DLang beta: rate limit and quota, timeout, translated prompts, PII guard, query log retention | Partial/blocked: `src/lib/ai/{client,context,prompts,settings,access}.ts`; ENG-18, SEC-31 | backend-db-engineer + privacy-compliance-officer | Limits tested; FR/DE answers; no medical data, dates of birth or coach notes sent; DPIA addendum signed | 4.1, OKR Q1 O2 KR4 | M | N15 | **Y:** DPIA addendum sign-off |
| X03 | A | Refunds and receipts | Partial: PAY-25/26; `src/lib/accounting/refunds.ts` | payments-engineer | Policy → Stripe or bank refund with an audit row; receipt e-mail in the payer's language | 4.1 | M | N07 | N |
| X04 | A | Google sign-in, then Apple | Missing: AUTH-16/17 | frontend-engineer + security-reviewer | Account linking by verified e-mail only; no tenant switch through OAuth; e2e | 4.2 (convenience) | M each | N10 | **Y:** Google OAuth client; Apple developer account |
| X05 | A | Fix findings of the external security review until 0 critical/high are open | Not started (review booking unconfirmed) | security-reviewer + owners | Report shows 0 open critical/high | 4.2 | L | N04, N10 | **Y:** book and pay the review [Confirm whether it is booked] |
| X06 | B | Parent home v2: all children, Next up, one-tap RSVP, two-tap pay, ICS subscribe, documents and consents | Partial: `src/app/(parent)/parent/home`, `src/lib/calendar/ics.ts`, `/api/calendar/feed`, `parent/carpool`, `parent/messages` | frontend-engineer + ux-designer | Matrix e2e; pay an invoice in ≤ 2 taps from home; Lighthouse ≥ 90 | 4.1 | M | N19, N17 | N |
| X07 | B | PWA push (opt-in, consent-aware) | Blocked: ENG-06, OPS-30, PERF-21; code in `src/lib/push/*`, `src/lib/pwa/service-worker.ts` | devops-sre + frontend-engineer | Test push arrives on iOS PWA and Android; a 410 subscription is pruned; preferences honoured | 4.1 | S–M | N03 | **Y:** VAPID keys into Vercel env |
| X08 | B | Admin command centre: revenue, unpaid, funnel, capacity, attendance risk | Partial: `src/app/(admin)/admin/dashboard`, `admin/finance`, `admin/reports`, `src/components/athletic/admin-today.tsx` | frontend-engineer + backend-db-engineer | Numbers tie to the finance report; loads under 1 s server time on DLang data | 4.1 | M | X01 | N |
| X09 | B | Mobile speed and privacy on public/revenue pages: catalog payload, cookie banner LCP, fonts, bundles, skeletons, no third-party requests before consent | Failed/partial: PERF-01/05/06/07, UX-29, SEC-26 | frontend-engineer | Lighthouse mobile ≥ 90, LCP < 2.5 s on 4G, INP < 200 ms in CI | 4.2 | L | N18 | N |
| X10 | C | Sport packs v1 as versioned data (positions, stat definitions, session/game types, evaluation rubrics, terminology, season shapes); the org pins a version; provisioning seeds it; basketball + second sport | Partial: per-org `sports` table with `terminology` (`20250420100900_shop_search_sports_rollcall.sql`), static `SPORTS` (`src/lib/platform/catalog.ts`), `src/lib/tenant/terms.ts`; provisioning creates none (SCALE-08) | backend-db-engineer + product-manager + i18n-localization | A new volleyball (or D3) org gets its pack and labels with no deploy; a pack upgrade is opt-in per org | 4.2 | L | N01, D3 | **Y:** D3 |
| X11 | B | Evaluations unblocked: rubric templates from the sport pack | Partial: OPS-11 dead end; `src/app/(coach)/coach/development/*` | frontend-engineer | A coach records and shares one evaluation with no admin set-up | 4.1 | M | X10 | N |
| X12 | C | Self-serve onboarding v2: branding with contrast check, Stripe Connect step, CSV import with preview and dedupe, demo-data toggle, go-live checklist | Partial: `src/app/signup/*`, `src/app/onboarding/*`, `src/app/(admin)/admin/import` (`src/lib/import/{families,mapping,xlsx}.ts`), `admin/settings/branding`, `/api/stripe/connect/onboard` | frontend-engineer + backend-db-engineer + tenant-onboarding-specialist | A test club goes from signup to the first invoice in < 30 min on staging; a real club spreadsheet imports cleanly (with a DPA in place) | 4.2 | L | N13, N19, N21, X10 | N |
| X13 | C | Platform admin v2: health score, rollout-flag console, support inbox, consented and audit-logged impersonation, suspension UI | Partial: `src/app/(platform)/platform/{tenants,plans}`, `src/lib/platform/mrr.ts`, `organizations.suspended_at`; the tenant view says "no impersonation" | backend-db-engineer + frontend-engineer + security-reviewer | Impersonation needs the tenant admin's time-boxed consent and writes `platform_audit_log`; health score per tenant | 4.2 | L | N04, X14 | N |
| X14 | D | Per-org rollout flags (DLang → pilots → everyone), separate from plan entitlements | Missing (plan entitlements exist: `src/lib/platform/features.ts`, `src/lib/upgrades/*`) | backend-db-engineer | Every new module ships behind a flag; RLS and cross-tenant test | 4.2 | M | N01 | N |
| X15 | D | Domain-event outbox v1 (registration, invoice, payment, attendance) feeding notifications and analytics | Missing | backend-db-engineer + cto-architect | Exactly-once dispatch test; replay-safe; `org_id` on every event | later API | L | N01 | N |
| X16 | D | Scale hygiene: foreign-key indexes, N+1, unbounded reads, query budgets in tests | Partial: PERF-12/13/14 | backend-db-engineer | Budgets asserted in tests; seeded 50k-athlete run, p95 < 1 s | 4.2 | M | none | N |
| X17 | D | Privacy-respecting product analytics + KPI dashboard (activation, weekly active admins and coaches, payment success, time-to-paid) | Partial: `usage_snapshots`, `src/lib/platform/mrr.ts` | backend-db-engineer + customer-success | First-party only; no trackers on minors' pages | 4.2 | M | X15 | N |
| X18 | C | Pricing page, 2-minute tour, DLang case study | Missing | gtm-strategist + ux-designer | Published only after 4.2; case study with written consent and measured numbers | 4.2 | M | 4.1 passed | **Y:** case-study consent; publish yes |
| X19 | A | Remaining language debt: notifications in the recipient's language, hard-coded strings, audit-log wording | Failed/partial: UX-09, SCALE-15, UX-31 | i18n-localization | `scripts/i18n-check.mjs --strict` 0/0; `untranslated-files.txt` empty outside the platform console | 4.2 | M | none | N |
| X20 | B | Coach practice plans and drill library polish; coach schedules games and training series | Partial: `src/app/(coach)/coach/lesson-plans`, `coach/development/exercises` (with `video_url`); OPS-07 | frontend-engineer | A coach builds a plan from drills in < 2 min on a phone | 4.1 | M | N19 | N |
| X21 | B | Player hub v1: attendance streaks, goals, evaluation timeline, badges | Partial: `src/app/(player)/player/{home,attendance,bookings,notifications}`; `player_badges` exists only on production (N04) | frontend-engineer + backend-db-engineer | Opt-in; only the player and their guardians see it; e2e | 4.1 | L | N04, X11 | N |

### 2.3 Later (from April 2027; each item still waits for its gate)

| ID | WS | Item | Status today | Owner agent | Acceptance (short) | Gate | Effort | Depends on | Founder action |
|---|---|---|---|---|---|---|---|---|---|
| L01 | B | Game day: lineup, minutes, live stats, quick notes (offline) | Missing (no stat or lineup tables) | product-manager → backend/frontend | A game tracked offline by one coach; the box score appears in the player hub | growth | XL | X10, X21 | N |
| L02 | B | Shareable player card image, gated on consent | Partial: `src/lib/member-cards/*` | frontend-engineer + privacy-compliance-officer | No share without guardian media consent | growth | M | X21 | N |
| L03 | B | Achievements, team feed, game recaps, milestones (opt-in) | Missing | product-manager | Consent-aware; off by default | growth | L | X15 | N |
| L04 | B | Native wrapper | Not started; `03_CTO` §4 says decide Q1 2028 | cto-architect | Per D4 | — | XL | D4 | **Y:** D4 |
| L05 | A | Passkeys | Missing: AUTH-18 | security-reviewer + frontend-engineer | Staff and parents can enrol | — | L | N10 | N |
| L06 | C | Custom domains and sender domains | Blocked: SCALE-06; `tenant_domains`, `/api/platform/domains` exist | devops-sre | A throwaway domain verifies and gets TLS | Q3 2027 | M | N03 | N |
| L07 | D | Public REST API + outgoing webhooks + per-tenant API keys | Missing | cto-architect + backend-db-engineer | Scoped keys, rate limits, audit | 2028 | XL | X15 | N |
| L08 | D | Integrations: Bexio/Abacus/Xero (when ≥ 3 clubs ask), federation licence sync, video uploads | Partial: accounting export (`admin/accounting/exports`), camt.054 (`src/lib/accounting/camt.ts`), licence fields (`20250420102300_federation_licences.sql`) | backend-db-engineer | Per integration | demand | L each | X15 | N |
| L09 | D | AI extensions: practice-plan generator, recap drafts, churn and attendance risk; a human approves every message | Partial: rule-based alerts in `src/lib/attendance/alerts.ts` | backend-db-engineer + privacy-compliance-officer | Sold as an add-on from Jun 2027 (downside Sep) | AI on sale | L | X02 | N |
| L10 | C | EU pilot (EUR, SEPA, GDPR Art. 27) and US pilot (USD, COPPA) | Partial: SCALE-19 | privacy-compliance-officer + payments-engineer | Go/no-go 30 Jun 2027 per §4.6 | 4.6 | L each | ≥ 3 paying CH clubs | **Y:** go/no-go |
| L11 | C | More sport packs (volleyball, handball, swimming, tennis, martial arts, dance, schools) | Missing | product-manager | Data only, no deploy | demand | S–M each | X10 | N |
| L12 | B | Player video highlights | Missing | product-manager | Private storage, signed URLs, consent | growth | L | L02 | N |

## 3. Wave plan for Now

**Rules for every wave.**
- Each shared file has one owner per wave:
  - `supabase/migrations/`, `tests/db/`, `src/types/database.ts` → backend-db-engineer;
  - `src/messages/*.json` → the wave's catalog owner (other agents hand over namespaced keys);
  - `vercel.json`, `.env.example`, `src/lib/env.ts`, `.github/workflows/` → devops-sre;
  - `docs/audit/2026-12-20/00-REGISTER.md` → qa-test-engineer;
  - `package.json` / lockfile → devops-sre.
- Each wave ends with:
  - qa-test-engineer running `npx tsc --noEmit`, `npm run build`, `npx vitest run`, `scripts/db-test.sh`, `i18n-check --strict` and the Playwright matrix;
  - then security-reviewer on the whole diff (plus privacy-compliance-officer if personal data is touched).
- Production changes:
  - none without your "yes" for that release;
  - DB changes are dry-run in BEGIN…ROLLBACK with live definitions captured first, then applied in one transaction with `lock_timeout`;
  - the rollback deployment id is recorded before each deploy.

### Wave 1: 22 Dec – 3 Jan (holiday: staging and local only, no release)

| Agent | Items | File areas (exclusive this wave) |
|---|---|---|
| cto-architect | N01 | `docs/adr/**` |
| payments-engineer | N05 | `src/lib/swiss-payments.ts`, `src/lib/invoice-pdf.ts`, `src/lib/invoice-pdf-response.ts`, `src/lib/payments/__tests__/qr-*`; catalog owner for `invoicePdf.*` keys in `src/messages/*.json` |
| backend-db-engineer | N04 (once the read-only dump is approved; until then the diff script) | `supabase/migrations/**`, `tests/db/**`, `src/types/database.ts`, `scripts/ops/schema-diff*` |
| qa-test-engineer | N17, start N12 on local staging | `e2e/**`, `playwright.config.ts`, `tests/fixtures/e2e/**` (synthetic only), `docs/audit/2026-12-20/evidence/**`, `00-REGISTER.md` |
| ux-designer (+ frontend-engineer) | N19 | `src/app/globals.css`, `tailwind.config.ts`, `src/components/athletic/**`, `scripts/contrast-check.mjs`, `docs/design/athletic-system.md` |

- **QA / security:** full suite; security-reviewer focuses on the RLS of the captured tables.
- **Production touchpoints:** DB migration **no**. Only a read-only schema dump, if you approve it. No deploy.

### Wave 2: 5 – 13 Jan (first release request about 13 Jan)

Prerequisites: N02, N03 and the Stripe test keys done by you; D1 and D5 answered.

| Agent | Items | File areas (exclusive this wave) |
|---|---|---|
| payments-engineer | N06, N07 (code paths) | `src/lib/stripe.ts`, `src/lib/stripe-connect.ts`, `src/lib/payments/**` (new `accounts.ts`), `src/app/api/stripe/**`, `src/lib/accounting/refunds.ts`, `src/lib/shop/cart.ts` |
| backend-db-engineer | N07 (migration), N08, N11 | `supabase/migrations/**`, `tests/db/**`, `src/types/database.ts`, `src/lib/accounting/{dunning,cron}.ts`, `src/lib/auth/invitations.ts` |
| frontend-engineer | N07 (per-entity "Connect Stripe" screen), N10 | `src/app/(admin)/admin/settings/billing-entities/**`, `src/app/(auth)/**`, `src/app/auth/**`, `src/lib/auth/get-user.ts`, `middleware.ts` |
| devops-sre | N02 wiring, N14, N18 | `.github/workflows/**`, `lighthouserc.json`, `vercel.json`, `.env.example`, `src/lib/env.ts`, `package.json`, `scripts/deploy/**`, `scripts/ops/**`, `docs/ops/**` |
| i18n-localization | catalog owner (merges keys from the agents above) | `src/messages/*.json` |

- **Parallel docs track (no code):** privacy-compliance-officer and legal-counsel-assistant on N15 in `docs/legal/` (new dated files); gtm-strategist on N16 lists.
- **QA / security:** e2e for staging payments (N06); security-reviewer on PAY-18, MFA and the webhook; privacy-compliance-officer on invites and MFA.
- **Production touchpoints:**
  - DB migration **yes**: the N04 capture (a no-op on production) and the additive N07 columns and functions. `apply_stripe_payment` is rebuilt from its live definition.
  - Code deploy and storage move (N14).
  - One yes/no release question.

### Wave 3: 14 – 19 Jan (second release request about 20 Jan)

| Agent | Items | File areas (exclusive this wave) |
|---|---|---|
| payments-engineer | N22, support N09 (live TWINT) | `src/lib/platform/billing.ts`, `src/lib/platform/entitlements.ts`, `src/app/api/billing/{checkout,portal,webhook}/**` |
| backend-db-engineer | N21, N13, SCALE-12 expand step | `supabase/migrations/**`, `tests/db/**`, `src/types/database.ts`, `supabase/seed*.sql`, `scripts/demo-reset.sh`, `src/lib/platform/signup-*.ts`, `src/app/signup/page.tsx` |
| frontend-engineer | N20 | `src/app/(coach)/**`, `src/components/attendance/coach/**`, `src/lib/pwa/service-worker.ts`, `src/lib/attendance/coach-data.ts` |
| gtm-strategist + ux-designer | N23 | `docs/gtm/**` (new) |
| i18n-localization | catalog owner; start X19 on signup, support and account pages | `src/messages/*.json`, `src/app/(parent)/parent/{support,account}/**` |

- **QA / security:** offline e2e; security-reviewer on the billing webhook, `is_demo` and the signup gate.
- **Production touchpoints:**
  - DB migration **yes**, additive only: the `is_demo` flag, the signup setting and the plan-source expand.
  - Code deploy.
  - One yes/no release question.

## 4. Founder decisions

**D1. Stripe structure for the association and the Sàrl.** Options:
- (A) one connected account per legal entity inside the one DLang club;
- (B) two separate organisations.

**Recommended: A.** One login and one club for parents. Each entity is merchant of record for its own sales. It also works for any future club with several entities. B would split families, consents and teams. Design: `fixes/PAY-18-entity-stripe-accounts.md`.

**D2. SaaS plans and prices.** Options:
- (A) keep the published tiers: Starter CHF 290, Club 490, Academy 890, Multi-site 1,690 (EUR 279/469/849/1,590). Founding offer: 5 clubs at CHF 290 a month for life, 60-day refund, month-to-month. The AI assistant is a separate add-on at CHF 69;
- (B) use the Gate 1 fallback card (low subscription plus a fee on programme value).

**Recommended: A** for now, and switch to B only if Gate 1 fails (`01_BUSINESS_MODEL.md` §4, §5.5). A is already seeded in `plan_prices`.

**D3. Second sport after basketball.** Options:
- (A) football;
- (B) volleyball;
- (C) a generic "multi-sport camps" pack.

**Recommended: A, football.** It has the largest pool of paid academies and camp operators in Romandie, and the second demo club is already a football club. Confirm it against the sports in the January audit list before X10 starts.

**D4. Native app wrappers in 2027.** Options:
- (A) PWA only in 2027 and decide on native in Q1 2028;
- (B) a Capacitor shell in 2027;
- (C) an Expo app in 2027.

**Recommended: A.** This follows `03_CTO_TECHNOLOGY_STRATEGY.md` §4. Revisit early only if iOS push or retention is a measured problem, or if two paying clubs ask for a store app.

**D5. When to send coach invites and open parent sign-ups.** Options:
- (A) coach invites in the week of 5 Jan, after the test invite passes (N11); parent sign-ups open with the spring-term invoices about 13–20 Jan, after backups and monitoring are on (N02);
- (B) both now;
- (C) after gate 4.1.

**Recommended: A.**

**Also needed (short).**
- **F-extra 1:** keep public club signup closed on production until gate 4.2 (N13)? Recommended: yes.
- **F-extra 2:** approve one display face for the athletic look, and the matching CLAUDE.md §7 edit (N19). Recommended: a condensed display face for headings, Geist for UI.
- **F-extra 3:** approve a read-only production schema dump (N04). Recommended: yes.

**F1. Click paths for your actions.** Never paste a key in chat.
- **Supabase** (production project): Settings → Add-ons → Point in Time Recovery → enable; Database → Backups → confirm daily backups.
- **GitHub:** repo Settings → Rules → Rulesets → New branch ruleset for `main`. Require a pull request with 1 approval and the CI status checks, and block force pushes.
- **Sentry:** create an organisation with data region EU → new Next.js project → copy the DSN. Then Vercel → production project → Settings → Environment Variables → `SENTRY_DSN` (Production and Preview).
- **Uptime:** any monitor service, with checks on `/api/health` and `/login` every minute and e-mail or SMS alerts.
- **Stripe (test mode):** Developers → API keys, and Developers → Webhooks → add the staging endpoint `/api/stripe/webhook`. Settings → Payment methods → enable TWINT. Put the keys into the Vercel staging env vars.
- **Sàrl Connect:** after D1, open the onboarding link the app generates, and have the Sàrl's register extract, beneficial-owner details and IBAN ready.
- **Banks:** scan the two test QR-bills per IBAN in the e-banking app and screenshot the result.

## 5. Risks, and what we will not do yet

**Risks.**
1. **Your time is the bottleneck.** The founder actions above land in the same weeks as the January audits. If they slip past 9 Jan, gate 4.1 moves to 28 Feb or 31 Mar.
2. **Sàrl Stripe identity check lead time** (days to weeks). Mitigation: Sàrl categories stay QR-bill-only until it is live. The Gate 2 test runs on association invoices.
3. **Production has objects that are not in git** (SEC-03). Building badges, feedback or carpool on top of them before N04 risks collisions and an unrebuildable database.
4. **No real staging access** keeps rows BLOCKED and evidence missing (N03).
5. **Holiday weeks:** no releases, and support at Stripe, Supabase and the banks is slow.
6. **Scope pull of "Nike-level".** Game-day stats and the engagement features are big, and they do not move a gate this quarter. They stay Later.
7. **Brand and IP.** No Nike (or other brand) names, assets or fonts. Fonts must be licensed for SaaS use.
8. **Minors' data in new features** (player cards, highlights, push, AI). Each one needs consent, minimisation and review by privacy-compliance-officer before build.
9. **Selling early.** `/signup` is open on production today, so a stranger could start a trial before gate 4.2 (N13 closes this).
10. **One company for the academy and the software** (risk #11 in `00_EXECUTIVE_PLAN.md`), and VAT is undecided. Both affect who invoices clubs (N22).
11. **Thin end-to-end coverage today** (one smoke spec). Regressions are likely until N17 lands.

**What we will NOT do yet.**
- Sign paid external contracts, open public signup, publish pricing or import another club's real data before gate 4.2.
- Native apps, game-day live stats, video highlights, the team feed or achievements (Later).
- Public API, outgoing webhooks, custom domains, Bexio/Abacus/Xero.
- Sport packs beyond basketball and one second sport.
- EU/US pilot work before the 30 Jun 2027 go/no-go; selling the AI add-on to clubs before Jun 2027; the parent AI add-on.
- Impersonation before the consent and audit design (X13).
- Automatic charging (autopay stays off), and shutting down WooCommerce.
- Per-club code paths, or any release without your yes.

---

## Appendix A: open register rows → roadmap item

| Item | Register rows (status as found on 20 Dec) |
|---|---|
| N02 | SEC-04, OPSX-12, OPSX-07, OPSX-01, SEC-27, OPSX-03, OPSX-05, OPSX-02, OPSX-10, OPSX-11 |
| N03 | OPSX-13, UX-30, AUTH-11, SEC-24, OPS-20, OPSX-17, SCALE-18 |
| N04 | SEC-03, OPS-33, SEC-12, SEC-13, SEC-32 |
| N05 | PAY-14, PAY-15, PAY-16 |
| N06 | PAY-06, OPS-15, SEC-14, PAY-10, PAY-20, PAY-27 |
| N07 | PAY-18, PAY-17 (decision), WEB-13 |
| N08 | ENG-15, PAY-23, OPSX-04, ENG-11, ENG-14, ENG-05 |
| N09 | PAY-13 |
| N10 | AUTH-10, AUTH-14, AUTH-15, SEC-23 (MFA part), AUTH-09, AUTH-13, SEC-22 |
| N11 | AUTH-19, AUTH-21 |
| N12 (re-verify releases of 21 Dec) | SEC-01, SEC-02, PAY-03, PAY-30, ENG-10, SCALE-04, SCALE-09, SCALE-17, OPS-13, OPS-19, OPS-21, OPS-25, OPS-27, SEC-19, SEC-20, SEC-33, WEB-02, WEB-03, WEB-04, WEB-05, WEB-07, WEB-09, WEB-27, UX-02, UX-03, UX-04, UX-05, UX-06, UX-08, UX-10, UX-14, UX-18, UX-19, PERF-13, PERF-22, UX-27, OPSX-06, OPSX-14 |
| N14 | PERF-08, WEB-14, PERF-10, UX-24 |
| N15 | SEC-06, UX-07, SEC-30, OPS-26 |
| N16 | WEB-01, WEB-06, WEB-08, WEB-10, WEB-11, WEB-12, WEB-15, WEB-16, WEB-17, WEB-18, WEB-19, WEB-20, WEB-22, WEB-23, WEB-24, WEB-25 |
| N17 | PERF-20, UX-01, OPS-04, OPS-16, OPS-22, PAY-05, PAY-24, PERF-23, UX-28 |
| N18 | PERF-04, OPSX-08, SEC-05 |
| N19 | UX-11, UX-13, UX-15, UX-16, UX-17, UX-20, UX-21 |
| N21 | SCALE-13 |
| N22 | SCALE-10, SCALE-12, SCALE-16, PAY-31 |
| X01 | PAY-19 |
| X02 | ENG-18, SEC-31 |
| X03 | PAY-25, PAY-26 |
| X04 | AUTH-16, AUTH-17 |
| X07 | ENG-06, OPS-30, PERF-21, ENG-07 |
| X09 | PERF-01, PERF-05, PERF-06, PERF-07, PERF-09, PERF-16, PERF-17, PERF-18, UX-26, UX-29, WEB-26, SEC-25, SEC-26, OPSX-09 |
| X10 | SCALE-08 |
| X11 | OPS-11 |
| X13 | ENG-12, ENG-13, SCALE-02, SCALE-05 |
| X16 | PERF-12, PERF-14 |
| X19 | UX-09, SCALE-15, UX-31 |
| X20 | OPS-07 |
| L05 | AUTH-18 |
| L06 | SCALE-06 |
| L10 | SCALE-19 |
| Later, product-manager to decide | OPS-17 (EYBL travel), ENG-16 (camp recommendations), AUTH-06 ("management" role) |

## Founder decisions recorded 2026-12-22
- **D1 Stripe:** one Stripe account, for the Sàrl (Swiss Prep Sports Academy). Card/TWINT only for Sàrl services: camps, personal training, EYBL programmes (already active in the live app). DLang Club membership (Association, all teams) is paid by QR-bill only, never card/TWINT.
- **D3 Sports:** no single second sport. Ship a mix of sport packs to test across sports, and cover the full range within each sport (clubs, academies, camps, schools).
- **D4 Native:** web app (PWA) only in 2027.
- **Signup:** close public "Create your club" on production until gate 4.2 (show "Book a demo"); goes out with the next approved release.

## Founder decisions recorded 2026-12-22 (sales kit and billing)

1. Legal name on proposals and contracts: **Swiss Prep Sports Academy Sàrl**.
2. Product name for January to March 2027: **DLANG Sports OS** (the naming decision of 15 Feb can still change it).
3. AI assistant: **free for founding clubs** (24 months, as in the August offer); **CHF 69 per month** for other clubs.
4. Subscription terms for other clubs: **3, 6 and 12 months**. The discount per term is a draft until the founder approves it. SaaS billing (N22) needs Stripe prices with `interval_count` 3 and 6 for these terms.
5. VAT: the company is not VAT-registered, so **no VAT is charged**. Prices are final amounts.
6. German one-pager: approved. Use it first with bilingual and warm German-speaking contacts.
7. Custom domain: not included in any plan yet; listed as "coming, planned Q3 2027" (chosen by the team at the founder's request).
8. Proof points: "saves admin hours" (no number until measured). **Payment reminders at 3 and 7 days after the due date.** DLang's dunning settings when reminders are switched on: level 1 = 3 days, level 2 = 7 days. The spacing rule from N08 uses the gap between the levels (4 days), so it works with this schedule.

## Founder decisions recorded 2026-12-22 (player portal)

- When a player turns 18, guardians lose access to the player's coach conversations, **including messages sent before 18**.
- Admins may add a child's player login and confirm the guardian's approval on the parent's behalf when the parent has trouble doing it. The admin records which guardian confirmed, how, and when; the guardian is notified and can pause access. (US under-13 still needs the guardian's own action, COPPA.)
- Parents approve each player request on its own (camp yes, training no), or give the child standing permission to book and pay in the app.
- Players can request private 1-on-1 training with a coach.
- Players aged 13 and over can book and pay themselves (they have their own bank cards from their parents). Parents get a copy of every booking and can switch this off per child.
