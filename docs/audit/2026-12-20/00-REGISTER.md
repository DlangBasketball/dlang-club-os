# DLang OS audit register (consolidated) — 2026-12-20

Source registers: `01-security.md` … `07-engagement-scalability.md` (full columns: implementation status, deployment, verified test result, defects, recommended fix, acceptance criteria, evidence). This table is the index, sorted by priority. "Audit status" is the status **as found** on 2026-12-20 before fixes. "Fix" names the fix document that addresses the item in staging (pending release approval); "—" means not yet addressed.

Totals: 255 checks — PARTIAL 82, VERIFIED 76, FAILED 67, NOT IMPLEMENTED 15, BLOCKED 15. By priority: - 10, P0 5, P1 42, P1 (raise to P0 if prod has such rows) 1, P2 96, P3 82, P3 (US gate) 1, \ 1, — 17

| ID | Feature / module | Audit status | Priority | Responsible agent | Fix (staging) | Source |
|---|---|---|---|---|---|---|
| PAY-13 | Gate 2: a real TWINT payment reconciling automatically on production | FAILED | P0 | payments-engineer | Needs staging Stripe test + one live TWINT test (founder) | 02-payments.md |
| PAY-15 | QR-bill with the production billing-entity configuration | FAILED | P0 | payments-engineer | PAY-fixes.md | 02-payments.md |
| PAY-16 | Payment instructions on the parent invoice page | FAILED | P0 | payments-engineer | PAY-fixes.md | 02-payments.md |
| PAY-18 | Association vs SARL: card / TWINT money (Stripe) | FAILED | P0 | payments-engineer | PAY-18-entity-stripe-accounts.md; PAY-fixes.md | 02-payments.md |
| SEC-01 | Public registration RPC `register_public` (anonymous family write) | FAILED | P0 | backend-db-engineer | SEC-fixes.md | 01-security.md |
| AUTH-19 | Coach invitation | PARTIAL | P1 | backend-db-engineer | WAVE2-fixes.md | 05-workflows-auth.md |
| ENG-10 | Messaging staff/family classification (`public.msg_profile_is_staff`) | FAILED | P1 (raise to P0 if prod has such rows) | backend-db-engineer | ENG-SCALE-OPS-fixes.md | 07-engagement-scalability.md |
| ENG-15 | Unpaid invoice reminders / dunning (billing cron) | BLOCKED | P1 | payments-engineer | BLOCKED here (no CRON_SECRET); run on staging | 07-engagement-scalability.md |
| OPS-15 | Card / TWINT online payment and webhook | BLOCKED | P1 | payments-engineer | BLOCKED here; run on real staging | 05-workflows-auth.md |
| OPS-21 | Finance dashboard mappings | PARTIAL | P1 | payments-engineer | WAVE2-fixes.md | 05-workflows-auth.md |
| OPS-27 | Consents and permissions | PARTIAL | P1 | privacy-compliance-officer | WAVE2-fixes.md | 05-workflows-auth.md |
| OPSX-01 | Error reporting / monitoring | FAILED | P1 | devops-sre | Founder action: create EU Sentry project + set SENTRY_DSN | 06-performance-reliability.md |
| OPSX-03 | Uptime checks and paging | BLOCKED | P1 | devops-sre | Founder/devops action: uptime monitors | 06-performance-reliability.md |
| OPSX-06 | CI quality gate | FAILED | P1 | devops-sre | Fixed (scripts/lib/i18n.mjs allow-list; strict check 0/0) | 06-performance-reliability.md |
| OPSX-07 | Branch protection / merge approval | FAILED | P1 | devops-sre | Founder action: GitHub branch protection | 06-performance-reliability.md |
| OPSX-08 | Dependency vulnerabilities | FAILED | P1 | security-reviewer | PERF-fixes.md | 06-performance-reliability.md |
| OPSX-12 | Backups, PITR and restore drill | FAILED | P1 | devops-sre | Founder/devops action: backups + restore drill | 06-performance-reliability.md |
| PAY-03 | Duplicate prevention: same parent and same child submitted again | FAILED | P1 | backend-db-engineer | SEC-fixes.md | 02-payments.md |
| PAY-06 | Stripe Checkout (card / TWINT) live on the app | BLOCKED | P1 | payments-engineer | BLOCKED here (no Stripe keys/checkout host); run on real staging | 02-payments.md |
| PAY-10 | Two checkout sessions or intents for one invoice | FAILED | P1 | payments-engineer | PAY-fixes.md | 02-payments.md |
| PAY-14 | QR-bill PDF generation (layout and payload) | PARTIAL | P1 | payments-engineer | PAY-fixes.md | 02-payments.md |
| PAY-17 | Association vs SARL: issuing entity per category | PARTIAL | P1 | finance-analyst | Founder/finance decision (entity mapping, VAT) | 02-payments.md |
| PAY-19 | Finance reporting per legal entity | NOT IMPLEMENTED | P1 | backend-db-engineer | PAY-18-entity-stripe-accounts.md | 02-payments.md |
| PAY-20 | Platform-account fallback (DLANG must never hold club money) | FAILED | P1 | payments-engineer | PAY-18-entity-stripe-accounts.md; PAY-fixes.md | 02-payments.md |
| PAY-27 | "Never charge anyone automatically" | FAILED | P1 | payments-engineer | PAY-18-entity-stripe-accounts.md; PAY-fixes.md | 02-payments.md |
| PERF-01 | Mobile performance of public and revenue pages (home, login, join, camp registration) | FAILED | P1 | frontend-engineer | PERF-fixes.md | 06-performance-reliability.md |
| PERF-05 | Full translation catalog serialized into every HTML page | FAILED | P1 | frontend-engineer (+ i18n-localization) | PERF-fixes.md | 06-performance-reliability.md |
| PERF-08 | Production brand image served from staging Supabase project, unoptimised | FAILED | P1 | devops-sre | PERF-08-storage-move.md; PERF-fixes.md | 06-performance-reliability.md |
| SCALE-04 | Host vs session tenant mismatch | FAILED | P1 | cto-architect | ENG-SCALE-OPS-fixes.md | 07-engagement-scalability.md |
| SCALE-09 | Self-serve club signup and provisioning (`/signup`, `provision_tenant`) | PARTIAL | P1 | backend-db-engineer | ENG-SCALE-OPS-fixes.md | 07-engagement-scalability.md |
| SCALE-10 | SaaS subscription billing for clubs (Stripe Checkout, portal, webhook, `plans`/`plan_prices`) | BLOCKED | P1 | payments-engineer | WAVE2-saas.md (code + tests behind PLATFORM_BILLING_ENABLED, off; staging run in Stripe test mode needs the founder's platform keys) | 07-engagement-scalability.md |
| SCALE-17 | Time zones per org | FAILED | P1 | backend-db-engineer | UX-fixes.md | 07-engagement-scalability.md |
| SEC-02 | Function grants: `revoke ... from public` does not remove the Supabase `anon` default grant | FAILED | P1 | backend-db-engineer | SEC-02-anon-functions.md; SEC-fixes.md | 01-security.md |
| SEC-03 | Schema drift: production vs repo migrations | FAILED | P1 | devops-sre | Follow-up: capture prod-only schema in a migration (see SEC-02 doc) | 01-security.md |
| SEC-04 | Backups / PITR / restore drill | FAILED | P1 | devops-sre | Founder/devops action: enable PITR + backups in Supabase | 01-security.md |
| SEC-05 | Dependencies (`npm audit --omit=dev`) | FAILED | P1 | devops-sre | PERF-fixes.md | 01-security.md |
| SEC-06 | Privacy notice, sub-processors, AI disclosure | PARTIAL | P1 | privacy-compliance-officer | Counsel review of privacy notice; sub-processor list | 01-security.md |
| UX-06 | French UI has no English strings | FAILED | P1 | i18n-localization | UX-fixes.md | 04-ui-ux.md |
| UX-07 | Legal pages localised and complete | FAILED | P1 | legal-counsel-assistant | UX-fixes.md | 04-ui-ux.md |
| WEB-01 | Website → app registration journey (discovery → app registration → account) | FAILED | P1 | gtm-strategist (sites) + frontend-engineer (app links) | Website change; founder decision 2026-12-20: keep WooCommerce + app in parallel | 03-websites-sync.md |
| WEB-02 | Summer camps 2027: dates and venues | FAILED | P1 | backend-db-engineer (data) + gtm-strategist (confirm) | prod-data-camps.sql (prepared, awaiting approval) | 03-websites-sync.md |
| WEB-03 | Summer camps 2027: hours, ages, prices | FAILED | P1 | backend-db-engineer + gtm-strategist | prod-data-camps.sql (prepared, awaiting approval) | 03-websites-sync.md |
| WEB-04 | Easter / Spring camp 2027 (5–9 Apr) | FAILED | P1 | backend-db-engineer + gtm-strategist | prod-data-camps.sql (prepared, awaiting approval) | 03-websites-sync.md |
| WEB-05 | Autumn: Skill & Technical camp vs app "Fall Camp 2027" | FAILED | P1 | backend-db-engineer | prod-data-camps.sql (prepared, awaiting approval) | 03-websites-sync.md |
| WEB-07 | Unlisted demo offer live in prod: "Winter Skills Clinic" | FAILED | P1 | backend-db-engineer | DONE IN PRODUCTION 2026-12-20 (founder-approved archive, audit row) | 03-websites-sync.md |
| WEB-09 | Multi-week camp registration window | FAILED | P1 | backend-db-engineer | WAVE2-fixes.md; camps-sync-table.md | 03-websites-sync.md |
| WEB-11 | Duplicate products / duplicate-order risk | FAILED | P1 | gtm-strategist + payments-engineer | camps-sync-table.md | 03-websites-sync.md |
| WEB-18 | FR Back-to-School page content | FAILED | P1 | gtm-strategist | Website change (camps-sync-table.md list) | 03-websites-sync.md |
| AUTH-10 | Password recovery | NOT IMPLEMENTED | P2 | frontend-engineer | — | 05-workflows-auth.md |
| AUTH-11 | E-mail verification | BLOCKED | P2 | devops-sre | — | 05-workflows-auth.md |
| AUTH-14 | Session lifetime and expiry | PARTIAL | P2 | security-reviewer | — | 05-workflows-auth.md |
| AUTH-15 | Expired or invalid e-mail link | FAILED | P2 | frontend-engineer | WAVE2-fixes.md | 05-workflows-auth.md |
| AUTH-16 | Google sign-in | NOT IMPLEMENTED | P2 | cto-architect | — | 05-workflows-auth.md |
| AUTH-17 | Apple sign-in | NOT IMPLEMENTED | P2 | cto-architect | — | 05-workflows-auth.md |
| AUTH-18 | Passkeys / WebAuthn / biometrics | NOT IMPLEMENTED | P2 | security-reviewer | — | 05-workflows-auth.md |
| AUTH-21 | New parent sign-up (/join) | PARTIAL | P2 | devops-sre | — | 05-workflows-auth.md |
| ENG-05 | Preferences honoured by every sender | PARTIAL | P2 | backend-db-engineer | ENG-SCALE-OPS-fixes.md | 07-engagement-scalability.md |
| ENG-06 | Web Push delivery (`src/lib/push/*`, `sw.js` push handler, `push_subscriptions`) | BLOCKED | P2 | devops-sre | — | 07-engagement-scalability.md |
| ENG-11 | Scheduled message alerts (`/api/messaging/cron`) | PARTIAL | P2 | devops-sre | ENG-SCALE-OPS-fixes.md | 07-engagement-scalability.md |
| ENG-12 | FAQ / help / support | PARTIAL | P2 | customer-success | — | 07-engagement-scalability.md |
| ENG-13 | Bug reporting / in-app feedback | NOT IMPLEMENTED | P2 | product-manager | — | 07-engagement-scalability.md |
| ENG-14 | Membership renewal reminders | PARTIAL | P2 | backend-db-engineer | — | 07-engagement-scalability.md |
| ENG-18 | AI assistant answering and privacy controls (`src/lib/ai/client.ts`, `context.ts`, `src/lib/actions/ai.ts`) | BLOCKED | P2 | privacy-compliance-officer | — | 07-engagement-scalability.md |
| OPS-11 | Player development evaluations | PARTIAL | P2 | product-manager | — | 05-workflows-auth.md |
| OPS-13 | Camp published without an age group | FAILED | P2 | backend-db-engineer | WAVE2-fixes.md | 05-workflows-auth.md |
| OPS-16 | EYBL / selection programmes | PARTIAL | P2 | qa-test-engineer | — | 05-workflows-auth.md |
| OPS-17 | EYBL travel (itineraries, travel consents, trip costs) | NOT IMPLEMENTED | P2 | product-manager | — | 05-workflows-auth.md |
| OPS-20 | Invoice and notification e-mails | BLOCKED | P2 | devops-sre | — | 05-workflows-auth.md |
| OPS-25 | Document access audit log | FAILED | P2 | backend-db-engineer | WAVE2-fixes.md | 05-workflows-auth.md |
| OPS-30 | Push notifications and preferences | PARTIAL | P2 | devops-sre | — | 05-workflows-auth.md |
| OPS-33 | DB and RLS suite | PARTIAL | P2 | backend-db-engineer | — | 05-workflows-auth.md |
| OPSX-02 | Health endpoint and build traceability | PARTIAL | P2 | devops-sre | ENG-SCALE-OPS-fixes.md | 06-performance-reliability.md |
| OPSX-04 | Scheduled jobs (cron) | FAILED | P2 | devops-sre | ENG-SCALE-OPS-fixes.md | 06-performance-reliability.md |
| OPSX-05 | Stripe webhook / email delivery failure alerts | BLOCKED | P2 | payments-engineer | — | 06-performance-reliability.md |
| OPSX-09 | Security headers / CSP | PARTIAL | P2 | security-reviewer | — | 06-performance-reliability.md |
| OPSX-10 | Deploy method and release record | PARTIAL | P2 | devops-sre | — | 06-performance-reliability.md |
| OPSX-11 | Rollback procedure | PARTIAL | P2 | devops-sre | — | 06-performance-reliability.md |
| OPSX-13 | Staging parity | BLOCKED | P2 | devops-sre | — | 06-performance-reliability.md |
| OPSX-14 | Post-deploy smoke test script | FAILED | P2 | devops-sre | ENG-SCALE-OPS-fixes.md | 06-performance-reliability.md |
| OPSX-17 | Hosting region / data residency | PARTIAL | P2 | devops-sre | — | 06-performance-reliability.md |
| PAY-01 | Public camp page -> 4-step registration form (guest) | VERIFIED | P2 | frontend-engineer | — | 02-payments.md |
| PAY-02 | Registration -> invoice creation | VERIFIED | P2 | payments-engineer | — | 02-payments.md |
| PAY-05 | Registration and invoice visible in the parent account | PARTIAL | P2 | frontend-engineer | — | 02-payments.md |
| PAY-09 | Real Stripe test-mode event reconciles the invoice | VERIFIED | P2 | payments-engineer | — | 02-payments.md |
| PAY-21 | Finance dashboard totals reconcile with invoices, payments and credits | VERIFIED | P2 | frontend-engineer | — | 02-payments.md |
| PAY-22 | Manual partial payment and credit note | VERIFIED | P2 | payments-engineer | PAY-fixes.md | 02-payments.md |
| PAY-23 | Reminders and dunning | PARTIAL | P2 | qa-test-engineer | — | 02-payments.md |
| PAY-25 | Refund workflow (policy -> Stripe refund or bank refund) | PARTIAL | P2 | payments-engineer | — | 02-payments.md |
| PAY-26 | Receipt after payment | PARTIAL | P2 | backend-db-engineer | — | 02-payments.md |
| PAY-30 | Registration window: past camps still open | FAILED | P2 | backend-db-engineer | — | 02-payments.md |
| PERF-04 | Authenticated page web vitals (parent, coach, admin) | PARTIAL | P2 | frontend-engineer | — | 06-performance-reliability.md |
| PERF-06 | Cookie consent banner rendered client-only (becomes the LCP element) | FAILED | P2 | frontend-engineer | PERF-fixes.md | 06-performance-reliability.md |
| PERF-07 | Fonts: render-blocking Google Fonts + 4 next/font families | PARTIAL | P2 | frontend-engineer (+ privacy-compliance-officer) | PERF-fixes.md | 06-performance-reliability.md |
| PERF-12 | Foreign keys without supporting index | PARTIAL | P2 | backend-db-engineer | — | 06-performance-reliability.md |
| PERF-13 | N+1 sequential queries in loops | FAILED | P2 | backend-db-engineer | ENG-SCALE-OPS-fixes.md | 06-performance-reliability.md |
| PERF-14 | Unbounded reads / PostgREST 1000-row cap | PARTIAL | P2 | backend-db-engineer | — | 06-performance-reliability.md |
| PERF-20 | Offline attendance with safe sync | PARTIAL | P2 | qa-test-engineer | — | 06-performance-reliability.md |
| PERF-21 | Web push notifications | BLOCKED | P2 | qa-test-engineer | — | 06-performance-reliability.md |
| PERF-22 | Error boundaries and not-found pages | PARTIAL | P2 | frontend-engineer | — | 06-performance-reliability.md |
| SCALE-06 | Custom domains (`tenant_domains`, `/api/platform/domains`) | BLOCKED | P2 | devops-sre | — | 07-engagement-scalability.md |
| SCALE-12 | Plan model single source of truth | FAILED | P2 | cto-architect | WAVE2-saas.md (expand step: `org_entitlements`, no code reader of `organizations.plan`; contract step later) | 07-engagement-scalability.md |
| SCALE-13 | Demonstration environments | PARTIAL | P2 | tenant-onboarding-specialist | — | 07-engagement-scalability.md |
| SCALE-15 | Hard-coded user-facing strings | PARTIAL | P2 | i18n-localization | — | 07-engagement-scalability.md |
| SCALE-16 | Currency per org | PARTIAL | P2 | i18n-localization | — | 07-engagement-scalability.md |
| SCALE-18 | International deployment / data region | PARTIAL | P2 | devops-sre | — | 07-engagement-scalability.md |
| SEC-14 | Stripe webhooks (club + SaaS billing) | PARTIAL | P2 | payments-engineer | — | 01-security.md |
| SEC-19 | Audit log of sensitive **reads** (medical, documents) | NOT IMPLEMENTED | P2 | backend-db-engineer | WAVE2-fixes.md | 01-security.md |
| SEC-20 | Public pages: child names/photos | PARTIAL | P2 | qa-test-engineer | — | 01-security.md |
| SEC-22 | Open redirect after password login (`/login?redirect=`) | FAILED | P2 | frontend-engineer | SEC-fixes.md | 01-security.md |
| SEC-23 | Auth methods: password reset, Google/Apple, passkeys, MFA | NOT IMPLEMENTED | P2 | cto-architect | — | 01-security.md |
| SEC-24 | Session configuration (JWT expiry, refresh rotation, timebox) | BLOCKED | P2 | devops-sre | — | 01-security.md |
| SEC-25 | Security headers | PARTIAL | P2 | frontend-engineer | — | 01-security.md |
| SEC-26 | Third-party requests before consent | FAILED | P2 | frontend-engineer | — | 01-security.md |
| SEC-27 | Error reporting / monitoring | FAILED | P2 | devops-sre | — | 01-security.md |
| SEC-30 | Erasure, correction requests and retention | PARTIAL | P2 | privacy-compliance-officer | — | 01-security.md |
| UX-01 | Role crawl: every reachable route renders (admin/coach/parent/player/public, phone + desktop) | PARTIAL | P2 | qa-test-engineer | — | 04-ui-ux.md |
| UX-02 | Internal links resolve (no 404 or dead ends) | FAILED | P2 | frontend-engineer | UX-fixes.md | 04-ui-ux.md |
| UX-03 | Not-found page (branded, translated) | FAILED | P2 | frontend-engineer | UX-fixes.md | 04-ui-ux.md |
| UX-04 | Client runtime errors | FAILED | P2 | frontend-engineer | UX-fixes.md | 04-ui-ux.md |
| UX-05 | Mobile layout: no sideways scroll | FAILED | P2 | frontend-engineer | UX-fixes.md | 04-ui-ux.md |
| UX-08 | Org terminology per locale | FAILED | P2 | i18n-localization | UX-fixes.md | 04-ui-ux.md |
| UX-10 | Accessibility: axe-core serious/critical (20 key screens) | FAILED | P2 | ux-designer | UX-fixes.md | 04-ui-ux.md |
| UX-11 | Colour-token contrast (AA) | FAILED | P2 | ux-designer | — | 04-ui-ux.md |
| UX-14 | Form inputs have labels | FAILED | P2 | frontend-engineer | UX-fixes.md | 04-ui-ux.md |
| UX-18 | Light / dark mode | PARTIAL | P2 | ux-designer | UX-fixes.md | 04-ui-ux.md |
| UX-19 | Admin navigation (role-based, no redundancy) | PARTIAL | P2 | ux-designer | UX-fixes.md | 04-ui-ux.md |
| UX-20 | Parent navigation (phone) | PARTIAL | P2 | ux-designer | — | 04-ui-ux.md |
| UX-27 | Error boundaries with retry | PARTIAL | P2 | frontend-engineer | — | 04-ui-ux.md |
| UX-29 | Page weight: i18n catalog shipped on every page | FAILED | P2 | frontend-engineer | — | 04-ui-ux.md |
| UX-30 | Public pages reachable on staging host | FAILED | P2 | devops-sre | UX-fixes.md | 04-ui-ux.md |
| WEB-06 | Christmas camp 2026–27 (known hours discrepancy) | PARTIAL | P2 | gtm-strategist (FR page) + frontend-engineer (lunch field) | camps-sync-table.md | 03-websites-sync.md |
| WEB-08 | Mini-Ballers | FAILED | P2 | backend-db-engineer + gtm-strategist | — | 03-websites-sync.md |
| WEB-10 | App hub price display | FAILED | P2 | frontend-engineer | camps-sync-table.md | 03-websites-sync.md |
| WEB-12 | Availability / full state | NOT IMPLEMENTED | P2 | backend-db-engineer + gtm-strategist | — | 03-websites-sync.md |
| WEB-13 | Legal-entity / financial separation | PARTIAL | P2 | legal-counsel-assistant + payments-engineer | camps-sync-table.md | 03-websites-sync.md |
| WEB-14 | Staging asset on production | FAILED | P2 | devops-sre + backend-db-engineer | — | 03-websites-sync.md |
| WEB-15 | Broken / dead links | PARTIAL | P2 | gtm-strategist | — | 03-websites-sync.md |
| WEB-16 | USA Summer Camp 2027 (Las Vegas) | PARTIAL | P2 | gtm-strategist | — | 03-websites-sync.md |
| WEB-19 | Language consistency | FAILED | P2 | i18n-localization + gtm-strategist | camps-sync-table.md | 03-websites-sync.md |
| WEB-20 | SEO basics | PARTIAL | P2 | frontend-engineer (app) + gtm-strategist (sites) | — | 03-websites-sync.md |
| WEB-22 | Personal training and shop catalogue | FAILED | P2 | gtm-strategist + backend-db-engineer | — | 03-websites-sync.md |
| WEB-24 | App embed widgets for the websites (single source of truth) | NOT IMPLEMENTED | P2 | frontend-engineer + gtm-strategist | camps-sync-table.md | 03-websites-sync.md |
| WEB-26 | Public page weight / response time | PARTIAL | P2 | frontend-engineer (app) / gtm-strategist (WP hosting) | — | 03-websites-sync.md |
| WEB-27 | Public registration slug lookup is not host-scoped | PARTIAL | P2 | backend-db-engineer (cross-ref security) | WAVE2-fixes.md | 03-websites-sync.md |
| AUTH-01 | Password sign-in, admin | VERIFIED | P3 | devops-sre | — | 05-workflows-auth.md |
| AUTH-06 | "Management" role | NOT IMPLEMENTED | P3 | product-manager | — | 05-workflows-auth.md |
| AUTH-07 | Mode switching (one login, several roles) | VERIFIED | P3 | qa-test-engineer | — | 05-workflows-auth.md |
| AUTH-13 | "Sign out" link on /join | FAILED | P3 | frontend-engineer | WAVE2-fixes.md | 05-workflows-auth.md |
| AUTH-20 | Public browsing before registering | VERIFIED | P3 | devops-sre | — | 05-workflows-auth.md |
| ENG-01 | Global search (header command palette, `src/components/search/command-palette.tsx`, `src/lib/actions/search.ts`, RPC `global_search`) | VERIFIED | P3 | frontend-engineer | — | 07-engagement-scalability.md |
| ENG-03 | List filtering (admin athletes: q, licence and sponsorship chips; invoices filters) | VERIFIED | P3 | qa-test-engineer | — | 07-engagement-scalability.md |
| ENG-04 | Notification preferences (per category in-app/email/push + quiet hours; `/parent/messages/preferences`, `/coach/...`, `/admin/...`) | VERIFIED | P3 | ux-designer | — | 07-engagement-scalability.md |
| ENG-07 | Player app notification preferences | NOT IMPLEMENTED | P3 | product-manager | — | 07-engagement-scalability.md |
| ENG-08 | Calendar sync (ICS subscription per user, `src/app/api/calendar/feed/[token]`) | VERIFIED | P3 | backend-db-engineer | — | 07-engagement-scalability.md |
| ENG-16 | Camp recommendations | NOT IMPLEMENTED | P3 | product-manager | — | 07-engagement-scalability.md |
| OPS-03 | Team enrolment without payment, partial/overdue/paid, coach confirm | VERIFIED | P3 | qa-test-engineer | — | 05-workflows-auth.md |
| OPS-04 | Legacy request/approve script (flows.mjs) | FAILED | P3 | qa-test-engineer | — | 05-workflows-auth.md |
| OPS-06 | Coach attendance roll call, offline | VERIFIED | P3 | frontend-engineer | — | 05-workflows-auth.md |
| OPS-07 | Coach schedules games and training series | PARTIAL | P3 | frontend-engineer | — | 05-workflows-auth.md |
| OPS-08 | Assistant coach club view | VERIFIED | P3 | qa-test-engineer | — | 05-workflows-auth.md |
| OPS-10 | Player development bookings (availability, services, booking) | VERIFIED | P3 | frontend-engineer | — | 05-workflows-auth.md |
| OPS-18 | Invoices: admin create, send, PDF, payment, credit note, paid | VERIFIED | P3 | payments-engineer | — | 05-workflows-auth.md |
| OPS-19 | Invoice form validation message | FAILED | P3 | i18n-localization | WAVE2-fixes.md | 05-workflows-auth.md |
| OPS-22 | Sponsorship value report (/admin/sponsorships) | PARTIAL | P3 | qa-test-engineer | — | 05-workflows-auth.md |
| OPS-24 | Documents: upload, guardian access, isolation | VERIFIED | P3 | frontend-engineer | — | 05-workflows-auth.md |
| OPS-26 | Coach access to documents | NOT IMPLEMENTED | P3 | privacy-compliance-officer | — | 05-workflows-auth.md |
| OPSX-15 | Unit test suite | VERIFIED | P3 | qa-test-engineer | — | 06-performance-reliability.md |
| OPSX-16 | DB migrations + RLS + tenant isolation suite | VERIFIED | P3 | backend-db-engineer | — | 06-performance-reliability.md |
| PAY-04 | Duplicate prevention: double-click on Submit | VERIFIED | P3 | frontend-engineer | — | 02-payments.md |
| PAY-08 | Webhook idempotency: redelivery, and `checkout.session.completed` plus `payment_intent.succeeded` for one PI in parallel | VERIFIED | P3 | payments-engineer | — | 02-payments.md |
| PAY-11 | Tenant and currency guard in the webhook | VERIFIED | P3 | payments-engineer | — | 02-payments.md |
| PAY-12 | Refund via webhook (charge.refunded twice) | VERIFIED | P3 | finance-analyst | — | 02-payments.md |
| PAY-24 | Sponsorship credits | PARTIAL | P3 | qa-test-engineer | — | 02-payments.md |
| PAY-28 | Payments append-only and audit-logged | VERIFIED | P3 | devops-sre | — | 02-payments.md |
| PAY-29 | Payment unit tests and DB suite | VERIFIED | P3 | qa-test-engineer | — | 02-payments.md |
| PAY-31 | Currency from org or record (no hard-coded CHF) | PARTIAL | P3 | i18n-localization | — | 02-payments.md |
| PERF-02 | Desktop performance of public pages | VERIFIED | P3 | frontend-engineer | — | 06-performance-reliability.md |
| PERF-03 | Lighthouse accessibility / best practices / SEO | VERIFIED | P3 | ux-designer | — | 06-performance-reliability.md |
| PERF-09 | Client JS bundles | PARTIAL | P3 | frontend-engineer | — | 06-performance-reliability.md |
| PERF-10 | Image optimisation | PARTIAL | P3 | frontend-engineer | — | 06-performance-reliability.md |
| PERF-11 | Core query indexes (invoices, registrations, payments, notifications, audit_logs, waitlist) | VERIFIED | P3 | backend-db-engineer | — | 06-performance-reliability.md |
| PERF-15 | Server render time (TTFB) | VERIFIED | P3 | backend-db-engineer | — | 06-performance-reliability.md |
| PERF-16 | Caching | PARTIAL | P3 | cto-architect | — | 06-performance-reliability.md |
| PERF-17 | Skeleton loading screens | PARTIAL | P3 | frontend-engineer | — | 06-performance-reliability.md |
| PERF-18 | Lazy loading / code splitting | PARTIAL | P3 | frontend-engineer | — | 06-performance-reliability.md |
| PERF-19 | PWA: service worker, manifest, offline fallback | VERIFIED | P3 | frontend-engineer | — | 06-performance-reliability.md |
| PERF-23 | Empty and error states | PARTIAL | P3 | qa-test-engineer | — | 06-performance-reliability.md |
| SCALE-02 | Org switching (`switch_current_org`, `ShellOrgSwitcher`) | PARTIAL | P3 | frontend-engineer | — | 07-engagement-scalability.md |
| SCALE-05 | Unknown tenant slug | PARTIAL | P3 | frontend-engineer | — | 07-engagement-scalability.md |
| SCALE-08 | Multi-sport configuration | PARTIAL | P3 | product-manager | — | 07-engagement-scalability.md |
| SCALE-19 | US COPPA readiness | PARTIAL | P3 (US gate) | privacy-compliance-officer | — | 07-engagement-scalability.md |
| SCALE-20 | Per-customer code paths | VERIFIED | P3 | cto-architect | — | 07-engagement-scalability.md |
| SEC-07 | RLS coverage on every public table | VERIFIED | P3 | backend-db-engineer | — | 01-security.md |
| SEC-08 | Security-definer functions set `search_path` | VERIFIED | P3 | backend-db-engineer | — | 01-security.md |
| SEC-09 | DB test suite (RLS + cross-tenant) | VERIFIED | P3 | qa-test-engineer | — | 01-security.md |
| SEC-10 | Cross-tenant isolation via PostgREST (2 orgs) | VERIFIED | P3 | qa-test-engineer | — | 01-security.md |
| SEC-11 | Role isolation: parent vs parent, coach, finance | VERIFIED | P3 | qa-test-engineer | — | 01-security.md |
| SEC-12 | Server actions: authz + zod + no client `org_id`/role | PARTIAL | P3 | backend-db-engineer | — | 01-security.md |
| SEC-13 | Service-role client usage | PARTIAL | P3 | backend-db-engineer | — | 01-security.md |
| SEC-15 | Cron routes protected by `CRON_SECRET` | VERIFIED | P3 | devops-sre | — | 01-security.md |
| SEC-16 | Health route | VERIFIED | P3 | devops-sre | — | 01-security.md |
| SEC-17 | Storage buckets private + signed URLs | VERIFIED | P3 | backend-db-engineer | — | 01-security.md |
| SEC-18 | Consent recording (version, time, who; media separate) | VERIFIED | P3 | privacy-compliance-officer | — | 01-security.md |
| SEC-21 | Middleware auth gate | VERIFIED | P3 | frontend-engineer | — | 01-security.md |
| SEC-28 | Secrets in repo / client bundle | VERIFIED | P3 | devops-sre | — | 01-security.md |
| SEC-29 | DSAR export (self-service) | VERIFIED | P3 | privacy-compliance-officer | — | 01-security.md |
| SEC-31 | AI assistant privacy | PARTIAL | P3 | privacy-compliance-officer | — | 01-security.md |
| SEC-32 | Cross-org oracle helpers | PARTIAL | P3 | backend-db-engineer | — | 01-security.md |
| SEC-33 | Seed data with a consumer-style email address | PARTIAL | P3 | qa-test-engineer | — | 01-security.md |
| UX-09 | Notifications rendered in the recipient's language | FAILED | P3 | i18n-localization | — | 04-ui-ux.md |
| UX-12 | Keyboard focus visible | VERIFIED | P3 | ux-designer | — | 04-ui-ux.md |
| UX-13 | Tap targets at least 44 px on phone | PARTIAL | P3 | ux-designer | — | 04-ui-ux.md |
| UX-15 | Heading structure (one h1 per page, ordered) | PARTIAL | P3 | frontend-engineer | — | 04-ui-ux.md |
| UX-16 | Theming rule: no hex or arbitrary colours in components (CLAUDE.md §7) | PARTIAL | P3 | ux-designer | — | 04-ui-ux.md |
| UX-17 | Design-system consistency (old vs "athletic" redesign) | PARTIAL | P3 | ux-designer | — | 04-ui-ux.md |
| UX-21 | Coach navigation (phone) | PARTIAL | P3 | ux-designer | — | 04-ui-ux.md |
| UX-22 | Player navigation | VERIFIED | P3 | product-manager | — | 04-ui-ux.md |
| UX-23 | Back navigation / no dead ends | VERIFIED | P3 | frontend-engineer | — | 04-ui-ux.md |
| UX-24 | Photography: source, authenticity, optimisation | BLOCKED | P3 | ux-designer | — | 04-ui-ux.md |
| UX-25 | Image alt text | VERIFIED | P3 | frontend-engineer | — | 04-ui-ux.md |
| UX-26 | Loading skeletons | PARTIAL | P3 | frontend-engineer | — | 04-ui-ux.md |
| UX-28 | Empty states | PARTIAL | P3 | qa-test-engineer | — | 04-ui-ux.md |
| UX-31 | Audit log readability | PARTIAL | P3 | i18n-localization | — | 04-ui-ux.md |
| WEB-17 | Autumn camps (second October venue) | FAILED | P3 | gtm-strategist | — | 03-websites-sync.md |
| WEB-21 | Public browsing before registering (app) | VERIFIED | P3 | frontend-engineer | — | 03-websites-sync.md |
| WEB-23 | Photos / images per camp | PARTIAL | P3 | gtm-strategist + ux-designer | — | 03-websites-sync.md |
| WEB-25 | Ages and overlapping dates | PARTIAL | P3 | gtm-strategist | — | 03-websites-sync.md |
| AUTH-02 | Finance role sign-in and scope | VERIFIED | — | security-reviewer | — | 05-workflows-auth.md |
| AUTH-03 | Coach sign-in, role denial | VERIFIED | — | security-reviewer | — | 05-workflows-auth.md |
| AUTH-04 | Parent sign-in, role denial | VERIFIED | — | security-reviewer | — | 05-workflows-auth.md |
| AUTH-05 | Athlete/player sign-in | VERIFIED | — | security-reviewer | — | 05-workflows-auth.md |
| AUTH-08 | Wrong-password handling | VERIFIED | — | frontend-engineer | — | 05-workflows-auth.md |
| AUTH-09 | Magic-link sign-in (the only production method) | PARTIAL | \ | t(...)`) | WAVE2-fixes.md | 05-workflows-auth.md |
| AUTH-12 | Sign-out and session gate | VERIFIED | — | security-reviewer | — | 05-workflows-auth.md |
| ENG-02 | Search cross-tenant denial | VERIFIED | - | backend-db-engineer | — | 07-engagement-scalability.md |
| ENG-09 | In-app messages, parent to coach direct thread (`msg_start_direct`) | VERIFIED | - | qa-test-engineer | — | 07-engagement-scalability.md |
| ENG-17 | AI assistant access gating (`src/lib/ai/access.ts`, `settings.ts`) | VERIFIED | - | - | — | 07-engagement-scalability.md |
| ENG-19 | Cron endpoints authentication | VERIFIED | - | - | — | 07-engagement-scalability.md |
| OPS-01 | Family registration: parent adds 2 children | VERIFIED | — | frontend-engineer | — | 05-workflows-auth.md |
| OPS-02 | One parent manages several children | VERIFIED | — | frontend-engineer | — | 05-workflows-auth.md |
| OPS-05 | Membership administration (/admin/memberships, roster sync) | VERIFIED | — | backend-db-engineer | — | 05-workflows-auth.md |
| OPS-09 | Team management: create team, place players, join | VERIFIED | — | frontend-engineer | — | 05-workflows-auth.md |
| OPS-12 | Camp configuration (admin) | VERIFIED | — | frontend-engineer | — | 05-workflows-auth.md |
| OPS-14 | Camp booking (basket, consents, registration, invoice) | VERIFIED | — | payments-engineer | — | 05-workflows-auth.md |
| OPS-23 | Sponsor CRM (/admin/operations/sponsors) | VERIFIED | — | backend-db-engineer | — | 05-workflows-auth.md |
| OPS-28 | In-app messages parent ↔ club | VERIFIED | — | frontend-engineer | — | 05-workflows-auth.md |
| OPS-29 | In-app notifications | VERIFIED | — | frontend-engineer | — | 05-workflows-auth.md |
| OPS-31 | Role home pages and admin links | VERIFIED | — | qa-test-engineer | — | 05-workflows-auth.md |
| OPS-32 | Unit tests | VERIFIED | — | qa-test-engineer | — | 05-workflows-auth.md |
| PAY-07 | Webhook signature verification (raw body) | VERIFIED | - | payments-engineer | — | 02-payments.md |
| SCALE-01 | Multi-club data isolation (RLS, `current_org_id()`) | VERIFIED | - | backend-db-engineer | — | 07-engagement-scalability.md |
| SCALE-03 | Host to tenant routing, per-tenant theme, name and locale | VERIFIED | - | - | — | 07-engagement-scalability.md |
| SCALE-07 | Terminology per tenant | VERIFIED | - | - | — | 07-engagement-scalability.md |
| SCALE-11 | Feature flags / entitlements (`hasFeature`, upgrades, `org_feature_grants`) | VERIFIED | - | - | — | 07-engagement-scalability.md |
| SCALE-14 | Locales en/fr/de/it/es (catalogs) | VERIFIED | - | - | — | 07-engagement-scalability.md |
