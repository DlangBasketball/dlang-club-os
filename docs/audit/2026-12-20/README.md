# DLang OS — audit and production-readiness report (2026-12-20)

**Verdict: NOT production-ready for open sales yet.** The fixes below close every P0 the audit found in the code. Several release blockers sit outside the code (backups, payment set-up between the two legal entities, legal texts, live payment test) and need founder action.

## 1. How the audit was done
- Seven specialist reviews: security, payments, website sync, UI/UX, workflows and authentication, performance and reliability, engagement and scalability. Each one tested on a full local staging copy: the production build of the app, its own Supabase stack and synthetic users and data.
- Production was only read: public pages, plus read-only SQL limited to catalogue, configuration and counts. The one production change is listed in §4.
- The real staging site (dlang-staging.vercel.app) could not be used: this session has no Vercel or Supabase access to it.
- Classification rule: VERIFIED only when the reviewer exercised the feature and it worked. Code existing, or a screen rendering, does not count.

**Registers**
- `00-REGISTER.md`: index of all 255 checks, sorted by priority.
- `01-…07-*.md`: full registers, with implementation status, deployment, verified test result, defects, recommended fix, acceptance criteria and evidence (`evidence/`).
- `fixes/*.md`: what was changed, test results, production steps and rollback.

## 2. Results as found (before fixes)

| Area | VERIFIED | PARTIAL | FAILED | NOT IMPL. | BLOCKED |
|---|---|---|---|---|---|
| Security & privacy (SEC) | 12 | 10 | 8 | 2 | 1 |
| Payments (PAY) | 12 | 8 | 9 | 1 | 1 |
| Websites ↔ app sync (WEB) | 1 | 9 | 15 | 2 | 0 |
| UI/UX (UX) | 4 | 13 | 13 | 0 | 1 |
| Workflows & auth (OPS/AUTH) | 26 | 12 | 6 | 7 | 3 |
| Performance & reliability (PERF/OPSX) | 7 | 17 | 12 | 0 | 4 |
| Engagement & scalability (ENG/SCALE) | 14 | 13 | 4 | 3 | 5 |
| **Total (255)** | **76** | **82** | **67** | **15** | **15** |

**P0 found (5)**
- SEC-01: anyone could change a family's contact details and add children and invoices by knowing the parent's e-mail.
- PAY-16: parent invoice page showed demo bank details.
- PAY-15: no QR-bill on any invoice.
- PAY-18: club and SARL card/TWINT money go into one Stripe account.
- PAY-13: online payment never tested in production.

## 3. Fixed in staging (awaiting release approval)
See `fixes/` for files, tests and rollback of each item.

**Security**
- SEC-01, PAY-03: anonymous sign-up never edits an existing family. A family with a login must sign in first. Re-sending the same child creates no duplicate. New medical details on a re-sign-up are flagged for staff review, not dropped.
- SEC-02: 58 more internal functions removed from anonymous access.
- SEC-22: open redirect after login closed.

**Payments**
- PAY-16: invoice page uses the invoice's own legal entity and never shows sample or placeholder bank details.
- PAY-15: QR-bill uses the normal IBAN with an RF reference.
- PAY-10: one checkout per invoice, with an idempotency key.
- PAY-27: automatic card charging is impossible unless a platform flag is switched on.
- PAY-20: a club without its own Stripe account is never charged on the platform account.
- OPS-21: payment recording is safe under parallel webhooks.

**Accounts and tenants**
- ENG-10: parents can never count as staff in messaging.
- SCALE-04: signing in on another club's address is blocked.
- SCALE-09: new-club settings are consistent.
- Announcement e-mails respect opt-out; scheduled alerts are now scheduled.

**Sign-in and workflows**
- Invitation errors, expired sign-in links and raw English errors are handled.
- A camp cannot be published without a bookable age group.
- A camp stays open while any of its weeks is open.
- Document and medical views are audit-logged.
- Photo consent is never mandatory.

**UI/UX**
- French translation of the cookie banner and about 40 screens.
- Translated 404 and error pages.
- Phone overflow fixed; contrast fixed (15 of 20 screens → 0 contrast issues on the pages touched).
- Labels added; duplicate menu entry removed; club terms translated.
- Light / dark / system theme switch.
- Event times use the club's own time zone; reports use the club currency.

**Performance and dependencies**
- Next.js 15.5.31 fixes the critical advisory. `npm audit --omit=dev`: 1 critical + 8 high → 0 critical + 1 high (zod; mitigated, upgrade planned).
- Smaller translation payload per page.
- CI i18n check is green again.

### Regression results (local staging, final combined build)
- `npx tsc --noEmit`: pass.
- `npm run build`: pass.
- Unit tests (`npx vitest run`): 1,682/1,682 pass.
- i18n strict check: 0 errors, 0 warnings.
- DB suite (`scripts/db-test.sh`): 79 suites, 6,245 assertions, 111 migrations, all pass. Includes cross-tenant denial tests for every new table and policy.
- Click-through tests:
  - Parent, coach and admin homes: 34/34.
  - Sponsorship, fees, back button and archived teams: 18/18.
  - Coach club visibility: 13/13 in English and 13/13 in French.
  - Coach walkthrough: functional steps pass. The "listed on team page / parent calendar" checks depend on the test date window.
- Security review of the full diff: no blockers. Its should-fix item (dropped medical updates) is fixed. Known low risk: the public forms can reveal whether an e-mail already has an account (consider rate limiting).
- Not clicked through in the browser: the new "please sign in" prompt on the multi-step camp form. It is covered by 71 database assertions and unit tests.

## 4. Production changes already made (founder-approved)
- 2026-12-20: demo programme "Winter Skills Clinic" archived and hidden (0 registrations). Audit row written. It can be restored.

- 2026-12-21 release (founder-approved "Yes"):
  - Database migrations `20250420107900`, `108000`, `108100`, `108200` were applied to production in order, after a full dry run in a rolled-back transaction on production.
  - Code deployed: `dlang-production-aa4y39b80` (version `eb7bd8c`). Rollback point: previous deployment `dlang-production-qj56a3snm` (`dpl_AhtKpbZGgNdNtmKx5eiE3CV7vbWm`).
  - `scripts/deploy/smoke-test.sh`: passed. Public pages return 200, staff areas 307, unknown pages give a branded 404, and the Stripe webhook rejects unsigned requests.
  - `prod-data-pay.sql` applied:
    - Demo creditor, QR-IBAN and TWINT cleared.
    - The QR-IBAN fields that held normal IBANs were cleared; both real IBANs were kept.
    - Autopay is off.
    - An audit row was written.
  - `prod-data-camps.sql` sections 1–7 applied, with 52 `catalogue.sync` audit rows. Easter, All Girls, Summer, Back to School and Skill & Technical now match the websites. The summer page opens with Lausanne 5–9 Jul, Zurich 12–16 Jul and Zurich 2–6 Aug, 09:30–16:00. The old Skill & Technical link redirects to the October camp. Optional sections 8–10 (embed widget, summer-only sibling rule, SPSA legal name) were not run.
- **2026-12-21 (second release, founder said yes):** training rules override + athletic parent/player template.
  - DB: `20250420108300_training_rules_override.sql`. Live definitions re-captured and unchanged, trial run in BEGIN...ROLLBACK (nothing left behind), then applied in one transaction with `lock_timeout 5s`. Verified: column `events.rules_override` (default false, not null), guard and `ta_apply_break` updated, trigger recreated; 77 events untouched, 0 overrides.
  - App: `dlang-production-1k5k1zf1j` (`dpl_FGRR8K4rYiJGgxhYGvz8dJ1zWjmY`), version 81f5e76. Health ok, smoke test passed, public routes 200, staff areas 307, unknown 404.
  - Rollback: promote `dpl_D5ZyG9oZK1hZ3yZVVtzKHtmDdkCa` (aa4y39b80); DB rollback SQL with the live definitions in `fixes/TRAINING-override.md`.

- **2026-12-22 (wave 1 release, founder said "YES RELEASE LIVE"):** CI gate, schema drift capture + hardening, Sàrl/Association payment routing, sport packs, signup gate + demo leads inbox, coach/admin athletic template, mobile performance.
  - Pre-flight (read-only): baseline, function md5s, 99-policy check, no client calls to age helpers, ride-table owner, 1 online entity, no long transactions. Full catalog fingerprint vs repo at 108400: identical except the known PG16/17 CHECK deparse (`program_divisions_genders_chk`).
  - Env: `CONTACT_FORM_SECRET` set on production (sensitive, generated in-session, never displayed).
  - DB: dry run (`prod-dryrun.sql`) matched every expected value and left nothing behind; then 108400–109100 applied in one transaction (lock_timeout 5s) at 08:03 UTC. Verify block all as expected (1 `provision_tenant` overload, 0 anon helpers, 12 new tables with RLS, 10 sport packs, signup off, 1 online entity). Routing: club_membership invoices bank-only, selection invoices online. DLang = basketball.
  - App: `dlang-production-taq77ejfc` (`dpl_mrtmr6Zn1GQs4Ch49y8WGTYouG9c`), version de37cc7. Health ok, smoke test passed, public routes 200, `/signup` shows "Book a demo", staff and platform areas 307, unknown 404. Lighthouse mobile on production: /login 90, /join 91, /club 94.
  - Rollback: promote `dpl_FGRR8K4rYiJGgxhYGvz8dJ1zWjmY` (1k5k1zf1j); DB rollback in `docs/audit/2026-12-22-release/RUNBOOK.md` §8 (app-only first).

- **2026-12-22 12:31 UTC (urgent hotfix, founder said "yes fix"):** migration `20250420109700_invite_claim_auth_email.sql` applied alone to production (database only, no app deploy).
  - Why: security review B1. Invitations were claimed by matching the user-editable `profiles.email`, so any signed-in user could take over a pending invite.
  - Pre-check: vulnerable; 0 invitations ever; 0 profiles whose e-mail differs from the confirmed auth e-mail; 0 invites accepted by another address (no sign of abuse).
  - Dry run in one transaction ending in a raised exception (nothing persisted): profile e-mail write refused (42501), `claim_my_invitations()` = 0.
  - Apply in one transaction (lock_timeout 5s). Verify: both functions use `auth_confirmed_email`, `trg_profiles_email_guard` present, helper not executable by `authenticated`, `billing_events.claimed_at` present, invitations 0.
  - Exploit re-test on production, rolled back: refused, claimed 0. Health ok, smoke test passed.
  - Rollback: `fixes/rollback/20250420109700_rollback.sql` (reopens B1).

- **2026-12-22 21:53 UTC (wave 2 + player portal + self-booking; founder: "release the round to the live site and also the player portal switched on. And self booking"):**
  - Pre-check: none of 109300-109920 present, 109700 hotfix present, 1 org, 4 athletes, 1 family, 0 linked players, 0 invitations, no long transactions.
  - Dry run of all 17 files (109300-109920, 109700 re-run, idempotent) in one transaction ending in a raised exception: no club requires MFA, 0 demo orgs, billing enforcement off, DLang access internal/full, 0 tables without RLS, hotfix intact, data counts unchanged (4/1/6 invoices). Nothing persisted (re-checked).
  - Applied in one transaction (lock_timeout 5s) at 21:53 UTC; verify identical to the dry run; public policies 1179 -> 1226.
  - App deployed `dpl_3N7HMiceUzpKr5TDdMUG9Vb2u8Yo`, version 54ad713. Health ok, smoke passed, `/player/pair` 200, protected pages 307. Rollback point: `dpl_mrtmr6Zn1GQs4Ch49y8WGTYouG9c` (de37cc7).
  - Player portal switched on for DLang (`app_settings.player_portal_enabled = true`; feature already available to DLang), audit-logged. Self-booking on, min age 13 (defaults). No notifications triggered (0 linked players).
  - Fastest safe stop: set `player_portal_enabled` to false in Admin > Settings > Player app (no rollback needed). Full rollback files: `fixes/rollback/` (109300-109920), apply in reverse order.
  - Not yet proven on production: real e-mail delivery of player notices, Stripe card/TWINT checkout from the player app, device pairing on hosted Supabase Auth, push after quiet hours. Staff TOTP enrolment depends on TOTP being enabled in Supabase Auth (not readable from here).

## 5. Released 2026-12-21 (was: waiting for approval)
: production release package
1. Deploy the code (this branch) to app.dlangbasketball.ch.
2. Apply the 4 database migrations (`20250420107900` … `108200`), in order. Rollback SQL: `fixes/rollback/`.
3. Data fixes:
   - `fixes/prod-data-pay.sql`: clear the demo payment settings; correct the QR-IBAN fields; autopay off.
   - `fixes/prod-data-camps.sql`: Easter, Summer and October camps to match the websites, with the founder's answers on lunch, Zurich 8134, U8 minimum age 6 and 10% siblings. Dry-run passed; it stops itself if anything has changed.
4. After deploy: smoke test (`scripts/deploy/smoke-test.sh`), then a check of the parent invoice page, a camp page and login.

Rollback:
- Code: Vercel "promote previous deployment" (the current production deployment id is recorded at release).
- Database: `fixes/rollback/*.sql`.
- Data: rollback blocks inside each data script.

## 6. Outstanding blockers before open sales (owner)
1. **Backups (SEC-04 / OPSX-12) — founder.** Point-in-time recovery is off and there are 0 backups. Enable them in Supabase, then run and log a restore drill.
2. **Money separation (PAY-18) — founder, finance and counsel.** Choose one Stripe account per legal entity, or two organisations. Design: `fixes/PAY-18-entity-stripe-accounts.md`. Also confirm the entity mapping and VAT (PAY-17) and the legal name "Swiss Preparatory Sports Academy Sàrl".
3. **First real payment (PAY-13) — founder.** Run a test-mode card and TWINT payment on the real staging site, then one live TWINT payment.
4. **Legal texts (SEC-06, UX-07) — counsel.** Review the privacy notice (and add the AI provider), fill in the imprint e-mail, and correct the sub-processor region. Provide FR and DE legal pages.
5. **Monitoring (OPSX-01/03) — devops.** Set SENTRY_DSN (EU region) and uptime monitors on health, login and the webhook.
6. **GitHub (OPSX-07) — founder.** Turn on branch protection for `main`.
7. **Websites (WEB-01, WEB-11, WEB-18) — web editor.**
   - Fix the French Christmas and Back-to-School pages.
   - Unpublish the duplicate WooCommerce camp products and the CHF 0 Pro Camp.
   - Add app booking links if wanted (decision: WooCommerce and the app run in parallel for now).
   - Full list: `fixes/camps-sync-table.md`.
8. **Storage (PERF-08) — devops.** Move the logo and cover images off the staging storage. Steps: `fixes/PERF-08-storage-move.md`.
9. **Not built yet:**
   - Google and Apple sign-in, passkeys, MFA for staff, password reset for password accounts (production uses e-mail links).
   - Bug reporting, camp recommendations.
   - Offline-safe attendance sync.
   - Finance report per legal entity (PAY-19).
   - Per-route Lighthouse targets on mobile (public pages scored 47–69 before the fixes).
10. **Coach invites — founder.** Send to Eric, Ademir, Vincent and Paulo after a test invite confirms e-mail delivery.
