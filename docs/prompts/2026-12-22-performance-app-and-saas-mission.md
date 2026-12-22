# Mission prompt: DLang OS → elite performance club app + sellable multi-sport SaaS

Paste everything below the line into a new Claude Code session on `DlangBasketball/dlang-club-os`.
Use it with "ultracode" (or "use a workflow") if you want the multi-agent run.

---

You are the product and engineering team for **DLang OS** (repo `DlangBasketball/dlang-club-os`).
Read `CLAUDE.md` first. Every rule in it is binding: multi-tenancy, RLS, i18n, theming, minors' data, governance.

## 0. Where we start (do not redo this work)

- The audit of 2026-12-20 is the baseline:
  - production-readiness report: `docs/audit/2026-12-20/README.md`
  - 255 checks, with owner and fix per row: `00-REGISTER.md`
  - area registers `01`–`07`
  - fix notes: `fixes/`
- Already live on https://app.dlangbasketball.ch:
  - the security, payment and registration fixes of release A + B + C
  - the training-rules override
  - the athletic parent/player template: player hero with jersey watermark, Next up and Games cards with RSVP pills, condensed headings app-wide
- Re-read §6 "Outstanding blockers" of the README. Re-check every row that is still PARTIAL, FAILED, NOT IMPLEMENTED or BLOCKED. Each one is closed only when there is evidence (a test, a screenshot or a log). A code change on its own does not close a row.
- Business context: `docs/company/`. Gates and dates: `00_EXECUTIVE_PLAN.md` §4. Pricing: `01_BUSINESS_MODEL.md`. Sales motion: `02_GO_TO_MARKET.md`.

## 1. Goal

Ship two products from one codebase. Neither may fork from the other.

1. **DLang's own club app: elite athletic look and feel, and fully functional end to end.**
   - DLang Basketball and Swiss Prep Sports Academy run their whole operation on it: registration, payments, teams, training, games, attendance, development, communication.
   - It should feel like a top sports brand's performance app: fast, bold, mobile-first, one-tap actions, real photography.
   - The look is our own. Use no Nike (or other brand) names, logos, swooshes, fonts or assets. Use a "Nike-level polish" as the quality bar only.
2. **A white-label, multi-sport SaaS that other clubs, academies, schools and camps can buy.**
   - A club can self-onboard in under 30 minutes, brand it, pick its sport and terminology, take payments into its *own* Stripe account, and go live.
   - DLang never holds club money.

The product must be built to evolve for years: modular, configurable per tenant, testable, observable, and ahead of competitors (see §6).

## 2. Non-negotiables

- **Production.**
  - Nothing goes to production, and no member or club receives anything, without the founder's explicit "yes" for that specific release.
  - Production DB changes are additive and idempotent. Each one is dry-run in BEGIN…ROLLBACK, captures the live definitions for rollback first, and is applied in one transaction with `lock_timeout`.
  - Before every deploy, record the rollback deployment id.
- **Data and money.**
  - Delete no production data.
  - Never charge anyone automatically.
  - Never create a second invoice when one already exists.
  - No keys, `.env` files or real personal data in the repo, logs, prompts or issues. Use synthetic data in tests.
- **Photography.** Authentic DLang photography only; never alter athletes' faces; no child photos or full names on public pages without media consent.
- **i18n.** Every string is in the 5 catalogs (fr, de, it, en, es), and `scripts/i18n-check.mjs --strict` reports 0/0.
- **Styling.** Colours, fonts and radii come only from tokens. No hex literals in components. Every tenant palette passes a contrast check.
- **Tenancy.** Every new table has `org_id`, RLS for every verb, an `org_id` index, an audit trigger if it holds personal data, and a cross-tenant denial test. Nothing per customer (`if org === 'dlang'`); differences live in settings and feature flags.
- **Definition of done.**
  - `npx tsc --noEmit`, `npm run build` and `npx vitest run` pass, plus the DB suite (`scripts/db-test.sh`).
  - Playwright flows pass in FR and EN, at a 390 px mobile width and on desktop, in dark and light themes.
  - security-reviewer has signed off (privacy-compliance-officer too if personal data is touched).
- **Git.** Push only to the working branch. No PRs unless asked. No AI model names in code, commits or docs.

## 3. Workstreams

Run these through the agents in `.claude/agents/`, using the usual chain from `CLAUDE.md` §10. Within each workstream, list acceptance criteria before building.

### A. Close the go-live blockers (Gate 2 + 3, DLang live)

1. **Payments.**
   - Per-entity Stripe Connect (PAY-18/19/20): Association vs SPSA Sàrl. Design: `fixes/PAY-18-entity-stripe-accounts.md`.
   - QR-bill v2.4 with a structured address, accepted by the bank (PAY-14/15).
   - TWINT and card on real staging, then one live TWINT payment that reconciles automatically (PAY-13).
   - 7/14-day reminders on a cron (ENG-15).
   - Finance report per legal entity.
2. **Operations.**
   - Backups/PITR plus a logged restore drill (SEC-04/OPSX-12).
   - Sentry (EU) and uptime monitors (OPSX-01/03).
   - Branch protection (OPSX-07).
   - Capture prod-only schema drift in a migration (SEC-03; e.g. `events.rsvp_deadline`, `events.enable_carpool`).
   - Move storage off staging (PERF-08).
3. **Auth.**
   - Google and Apple sign-in, passkeys, MFA for staff.
   - Reliable coach invites, with a test invite before sending to real coaches.
4. **Legal (counsel review).** Privacy notice FR/DE/EN with the AI sub-processor, imprint, DPA, ROPA, DPIA for minors' data.
5. **Websites.**
   - Every website "Register" button reaches the right app registration page.
   - WooCommerce and the app run in parallel until the founder decides otherwise.
   - Clean up duplicate and CHF 0 products. List: `fixes/camps-sync-table.md`.

Several of these need a founder action: an account, a key, a legal signature. Surface each one as a short, specific ask with the exact click path. Never ask for secrets in chat.

### B. The performance app experience (all roles)

Extend the athletic template (`src/components/athletic/*`: PlayerHero, SectionCard, DateBadge, EventRow, RsvpPills) to every screen. That covers parent, player, coach and admin, plus registration, onboarding, login, emails and PDFs.

- **Player.**
  - Personal performance hub: attendance streaks, development goals, coach evaluations over time, skill badges, highlights and video clips, stats per game.
  - Season timeline.
  - Shareable "player card" image that needs consent before sharing.
- **Parent.**
  - One home for all children, with a Next up card and one-tap RSVP.
  - Pay in two taps (TWINT, card, QR-bill), carpool, documents and consents, a messages inbox, a calendar feed (ICS).
- **Coach (mobile first, one hand, on court).**
  - Today's session.
  - Attendance in under 20 seconds, working offline and syncing when the signal returns.
  - Practice plans and drill library.
  - Game-day: lineup, minutes, live stat tracking, quick notes.
  - Player evaluations.
  - Messages to team or parents with read receipts.
- **Admin and finance.**
  - Command-centre dashboard: revenue, unpaid, registrations funnel, capacity, attendance risk.
  - Bulk actions, camp and season builder, an exports and accounting bridge.
- **Engagement.**
  - Push notifications (PWA, then native via Capacitor or Expo wrapper).
  - Achievements, team feed, game recaps, birthday and milestone moments. All of it is opt-in and consent-aware.
- **Performance budgets.**
  - Lighthouse mobile ≥ 90 on public and revenue pages.
  - LCP < 2.5 s on 4G.
  - Interaction to next paint < 200 ms.
  - Measured in CI.

### C. Sellable multi-sport SaaS

1. **Sports as configuration, not code.** Sport packs (basketball first, then football, volleyball, handball, swimming, tennis, martial arts, dance and schools) define:
   - positions and stat definitions;
   - session and game types and evaluation rubrics;
   - terminology (player/athlete/student, team/class/squad);
   - default season shapes.

   Store them as versioned data. Adding a sport must need no deploy.
2. **Self-serve onboarding** (`/signup`, `provision_tenant`):
   - club details, sport pack, branding (logo, colours with a contrast check, fonts), languages, currency;
   - Stripe Connect onboarding;
   - CSV import of families and athletes, with preview and dedupe;
   - a demo-data toggle and a go-live checklist.
3. **SaaS billing:**
   - plans and prices from `01_BUSINESS_MODEL.md` (founding offer: CHF 290/month for life, 60-day refund, month-to-month);
   - Stripe Billing with a customer portal;
   - usage limits and feature flags by plan;
   - dunning;
   - invoices from SPSA.
4. **Platform admin:**
   - tenant list and health score;
   - impersonation that requires consent and is audit-logged;
   - feature-flag console;
   - support inbox;
   - per-tenant suspension.
5. **Sales assets** (gtm-strategist + ux-designer):
   - a sandbox demo tenant that resets nightly;
   - pricing page;
   - 2-minute product tour;
   - case study from DLang's real numbers (with consent);
   - FR/DE one-pagers;
   - outreach sequence aligned to the Swiss club calendar (committees decide Jan–Apr).
6. **Gates.** Respect `00_EXECUTIVE_PLAN.md` §4.2. Before the first external paid club, all of these must be true:
   - IP assigned;
   - compliance pack signed off;
   - external security review with zero open critical/high findings;
   - insurance in place;
   - VAT position decided.

   Build everything else now so that selling can start the day the gate passes. Pilots in the EU and US follow §4.6 (discounted and paid, one per market).

### D. Built to evolve (the next 3–5 years)

- **Architecture.**
  - Clear module boundaries: registration, billing, scheduling, attendance, development, communication, media, AI.
  - A domain event log (outbox) feeding webhooks, analytics and integrations.
  - A public REST API plus webhooks with per-tenant API keys.
  - Integration slots: accounting (Bexio, Abacus, Xero), federation licences (Swiss Basketball), calendar, video (Hudl-style uploads), wearables later.
- **AI layer**, tenant-scoped and minimum-data:
  - an assistant for admins (questions about "who hasn't paid", "who missed 3 sessions");
  - a practice-plan generator from the drill library;
  - game recap drafts;
  - registration and support answers;
  - churn and attendance risk alerts.

  Humans approve every outbound message. No training on tenant data.
- **Quality system.**
  - CI runs typecheck, build, unit, DB/RLS (cross-tenant), Playwright, Lighthouse, `npm audit` and an i18n strict check.
  - Preview deployments per branch.
  - Release notes, feature flags for every new module, staged rollout (DLang first, then pilots, then everyone).
- **Data and insights.**
  - Product analytics that respect privacy (no third-party trackers on minors' pages).
  - KPI dashboards: activation, weekly active admins and coaches, payment success, time-to-paid, NRR, support tickets per club.
- **Scale targets.**
  - 100 tenants and 50k athletes without a redesign.
  - p95 page < 1 s server time.
  - Indexes and query budgets in tests.

## 4. How to run it

1. **Plan.**
   - cto-architect and product-manager turn §3 into a dependency-ordered roadmap: Now (≤ 4 weeks), Next (≤ 3 months), Later. Each item has an owner agent, acceptance criteria, the gate it serves and a rough effort.
   - Write it to `docs/roadmap/2026-12-performance-saas-plan.md`.
   - Show the founder a one-page summary and wait for approval before building.
2. **Build in waves.**
   - Each wave works in parallel agents on separate files, then QA, then security review.
   - Evidence (screenshots, test output) goes in `docs/audit/<date>/evidence/`. Fix notes and rollback go in `docs/audit/<date>/fixes/`.
   - Update the register rows with the new status.
3. **Release.**
   - After each wave, give the founder a short release note: what changed, test results, screenshots, DB changes and rollback.
   - Ask one plain yes/no question. Deploy only on "yes", then smoke-test production and record it in the audit README.
4. **Report** in plain language, short, for a busy founder. Lead with what works now, then what needs their action, then risks. Never claim something works without evidence.

## 5. Founder decisions to ask for (one question each, with a recommended option)

- Stripe structure: one Connect account per legal entity, or two organisations.
- Plan names and prices for the SaaS tiers, and what is included in each.
- Which second sport to support first, for the first external sales target.
- Native app wrappers in 2027 (Capacitor or Expo) or PWA only.
- When to send coach invites and turn on parent sign-ups.

## 6. What "ahead of the curve" means here (use it to prioritise)

Competitors (club management tools, team apps, camp registration tools) each cover part of this. We win by doing all of it in one app:

- **Swiss-native payments** (QR-bill, TWINT, multi-entity), plus player-development data that parents actually open weekly.
- **Coach tools that work on court and offline.**
- **AI** that saves an admin hours each week.
- **Multi-language and multi-sport** setup in minutes.

If a feature doesn't move one of these, or a launch gate, it waits.
