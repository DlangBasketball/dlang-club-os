# Sales kit: Swiss committee window, January to March 2027 (roadmap N23)

**Status:** draft, 22 Dec 2026. Owner: gtm-strategist. **Founder approval of the wording is needed before anything is sent** (roadmap N23, "Founder action: approve the wording; book the audits").
**Sources:** `docs/company/00_EXECUTIVE_PLAN.md`, `01_BUSINESS_MODEL.md`, `02_GO_TO_MARKET.md`, `07_BRAND_AND_MARKETING.md`, `docs/roadmap/2026-12-performance-saas-plan.md` (incl. founder decisions of 22 Dec 2026), `docs/audit/2026-12-20/README.md` §4 and §6, `docs/audit/2026-12-20/fixes/SPORT-packs-and-signup-gate.md`, `docs/demo/README.md`.
**Labels:** [Founder] from the founder's August 2026 materials · [Est.] estimate · [Verify] needs a live source, lawyer or fiduciary · **[confirm]** needs the founder's confirmation before use.

---

## Founder decisions 2026-12-22 (applied throughout the kit)

1. **Legal name on proposals and contracts:** Swiss Prep Sports Academy Sàrl.
2. **Product name for January–March 2027:** DLANG Sports OS.
3. **AI assistant:** free for founding clubs for 24 months (the August offer is kept); CHF 69 per month for other clubs. Still opt-in per club and not on sale before Jun 2027 (downside Sep).
4. **Contract terms for other clubs:** 3-month, 6-month and 12-month subscriptions. The discount ladder is a **draft for founder approval** in `pricing-page-copy.md` only. Founding clubs stay month-to-month.
5. **VAT:** the company is not VAT-registered. Wording: **"No VAT charged (not VAT-registered)"**. Never "excl. VAT".
6. **German one-pager:** use it now, starting with bilingual and warm German-speaking contacts.
7. **Custom domain:** not an included feature of any plan; listed as "Coming (planned Q3 2027)".
8. **DLang proof points:** "saves admin hours" stated qualitatively, no number until measured. Payment collection: families get automatic payment reminders **3 and 7 days after the due date** (the founder's schedule). Note: the scheduled reminders are being built (roadmap N08, release ask ~13 Jan 2027; the roadmap row still says 7/14 days and must be updated to 3/7). Until N08 is live, say "rolling out in January 2027".

---

## 1. What is in the kit

| File | Use it for | When |
|---|---|---|
| `one-pager-fr.md` | Leave-behind and email attachment for Romandie (main market) | After the first call, and in the comité pack |
| `one-pager-de.md` | Same, Swiss Standard German (ss, never ß) | In use now (founder, 22 Dec): bilingual clubs (FR/VS/BE) and warm German-speaking contacts first |
| `gate1-audit-template.md` | **The opening offer:** a free 20-minute club admin audit, the time-cost calculator and the report outline | Stage 2 of the sales motion (`02` §4.5). Every deal starts here |
| `demo-script.md` | 20-minute demo by persona, on the demo clubs, with objection handling | Stage 3, after the audit, using the club's own numbers |
| `outreach-sequence.md` | 4 touches over 3 weeks (email, LinkedIn, phone), FR and DE, plus target-list criteria per segment and sport | From Tue 12 Jan 2027. **No sends 21 Dec 2026 to 4 Jan 2027** |
| `pricing-page-copy.md` | Copy for a future pricing page, EN/FR/DE | **Draft. Not to be published before gate 4.2 and founder approval** (roadmap X18) |

## 2. How to use it (the motion in one line)

**Reach → free audit → demo on their numbers → comité pack → written price acceptance → contract once gate 4.2 is passed.**

1. **Reach** with `outreach-sequence.md`. Offer the audit, never a "trial".
2. **Audit** with `gate1-audit-template.md`. Write their numbers down. Run the calculator together.
3. **Demo** with `demo-script.md`. Show only what is live (§3 below). Use their programme names on the demo club where possible.
4. **Comité pack:** the one-pager in their language + the audit report + the data-protection summary (once counsel has signed the compliance pack, target 15 Jan 2027 [Verify]).
5. **Close:** until gate 4.2 is passed, ask for **written price acceptance** and a reserved founding slot with a named decision date. Do not sign paid contracts or import another club's real data before 4.2 (roadmap §5 "What we will NOT do yet"; realistic 4.2 date **31 Mar 2027**, the downside date in `00` §4.2).

**Qualification rule [Founder]:** proceed only when the club's **own audited value is at least 3× the price**. Never qualify on generic numbers: the generic value case is 2.0× and fails the rule (`01` §3).

**Calendar:** committees decide Jan–Apr; summer-camp registration opens around March; registration peaks Jun–Sep; last safe onboarding is end of May; no migrations 1 Jun – 15 Sep except clubs already live (`02` §4.2, §7.4).

**WIP caps:** max 2 clubs onboarding at once, max about 8 open proposals (`02` §4.5).

## 3. What is live today vs. coming (honest table)

Rule: **if it is not in the "Live" column, do not demo it as working and do not write it in a proposal without the "planned" label and its date.** Dates are base / downside from `00` and the roadmap; never quote an earlier one.

"Live" means deployed on the production app (release of 22 Dec 2026, version de37cc7) and, unless noted, working at DLang. It does **not** mean proven with measured results; those come with the DLang case study (target 31 Mar 2027, downside 30 Apr [Est.]).

### 3.1 Live on production

| Capability | Status and caveat | Evidence |
|---|---|---|
| Programmes, camps and **public registration pages** | Live. DLang's Easter, summer (Lausanne 5–9 Jul; Zurich 12–16 Jul and 2–6 Aug), back-to-school and autumn camps match its websites | Audit README §4 (21 Dec) |
| Families and athletes, guardian sign-up, consents | Live. Photo consent is separate and never mandatory; medical and document views are audit-logged | Audit README §3 |
| **Invoicing with Swiss QR-bill** (IBAN + RF reference) | Live. QR-bill layout v2.4 polish and bank-scanner test (N05) in progress, so do not hand a prospect a printed QR-bill as "bank-tested" before N05 closes | Audit §3 PAY-15; roadmap N05 |
| **Card and TWINT** via Stripe | Live for DLang's academy (Sàrl) services: camps, personal training, EYBL programmes. Club membership (association) is QR-bill only, by design. **The first live TWINT payment and the 10-payment reconciliation test (Gate 2) are still open**, target mid/late Jan 2027, by 31 Jan at the latest. Per the claim rule (`07` §3.4) say "TWINT payments matched automatically" **only after Gate 2** | Roadmap D1, N09; audit §6 item 3 |
| Payment routing per legal entity | Live: association invoices bank/QR-bill only; academy invoices online | Audit §4 (22 Dec release) |
| Attendance | Live (online). Coach marks attendance on the phone; parents and admins see it | Coach and admin attendance routes |
| **Coach app** (web, mobile first) | Live: home, schedule, attendance, roster. Installable as a web app (PWA); no store app in 2027 (founder D4) | `src/app/(coach)` |
| **Parent app** (web, mobile first) | Live: children, invoices (with QR-bill download), bookings, documents, schedule | `src/app/(parent)` |
| **Sport packs** (10) | Live: basketball, football, volleyball, handball, tennis, swimming, athletics, martial arts, dance/gymnastics, multi-sport (schools). Positions, stats, session types, levels and the club's words (team/squad/class, match/meet) come from the pack | `fixes/SPORT-packs-and-signup-gate.md`; audit §4 (22 Dec) |
| Club branding and terminology | Live: logo, colours, app name, the club's own words | Settings → branding; terminology layer |
| Languages | French and English live; German largely live **[confirm: parts of the DE dashboard were still English in Nov 2026, `docs/demo/README.md`]**; Italian later (2028) | Audit §3 (FR ~40 screens) |
| "Book a demo" on `/signup` + private leads inbox | Live. Public self-signup is **closed** until gate 4.2 (founder decision 22 Dec) | Audit §4 (22 Dec) |

### 3.2 Coming (being built now, or planned)

| Capability | Status | Target (base / downside) | Roadmap |
|---|---|---|---|
| **Demo clubs** that reset nightly (no real email, no real money) | Being built. Until then demo on the staging clubs (DLang staging, FC Seeblick) with synthetic data | Wave 3, release ask ~20 Jan 2027 | N21 |
| **SaaS self-checkout** (trial → checkout → plan; founding CHF 290) | Being built on staging. Public signup stays closed until 4.2 | Staging run ~20 Jan; public after 4.2 (31 Mar realistic) | N22, N13 |
| **Offline attendance** (sheet opens offline, syncs safely) | Being built. Today attendance keeps a local draft and retries, but the sheet itself needs a connection | Wave 3 (~20 Jan); OKR 28 Feb 2027 | N20 |
| **MFA** for admin and finance staff, password reset | Being built. Today sign-in is by e-mail link | Wave 2 (~13 Jan release ask) | N10 |
| Automatic payment reminders 3 and 7 days after the due date (founder decision 22 Dec) | Being built | Wave 2 (~13 Jan) | N08 (row says 7/14; to be updated) |
| Custom domain for the club | Planned, add-on (not included in any plan) | Q3 2027 | L06 |
| Per-entity Stripe accounts (two legal entities, two payout accounts) | Being built | Wave 2 | N07 |
| CSV import with preview and dedupe (self-serve) | Partial. Until then onboarding uses **assisted import** | Q1 2027 (by 31 Mar) | X12 |
| Finance report per legal entity | Planned | Q1 2027 | X01 |
| Push notifications (PWA) | Planned | Q1 2027 | X07 |
| AI assistant | **Opt-in per club.** Free for founding clubs (24 months); CHF 69/month for other clubs (founder, 22 Dec). DLang beta Q1 2027; **not available to clubs before Jun 2027** (downside Sep). Never the lead message | Jun / Sep 2027 | X02, L09 |
| Google / Apple sign-in, passkeys | Planned | Q1 2027 / later | X04, L05 |
| Game-day live stats, player cards, team feed, native store apps, custom domains, public API, accounting connectors, J+S export | **Later or not committed. Do not mention in sales** | From Apr 2027 or later; J+S only if validated | §2.3 |

### 3.3 Blockers outside the code (affect what we may promise)

From audit README §6 and `00` §4.2: backups/point-in-time recovery to switch on; legal texts and compliance pack (counsel); external security review; insurance; VAT position; IP assignment; first live payment. **Until 4.2 is passed: audits, demos and written price acceptance only.**

## 4. Claim rules (short form of `07` §3.4)

| Say | Do not say |
|---|---|
| "Built by the team that runs DLang Basketball in Lausanne (145+ athletes)" [Founder] | Name any club as a customer before it signs |
| "The cheapest payment rail in Switzerland for clubs that collect real money: QR-bill is free and the default" | "Cheaper than [any competitor]" on total cost (false, `01` §5.4) |
| "QR-bill included" | "TWINT matched automatically" before Gate 2 |
| "Designed for the Swiss data protection act (nFADP)" | "nFADP-compliant", "GDPR-compliant", "certified", "Swiss data residency" (hosting region [Verify]) |
| "Pilot programme: 5 founding clubs" | "Available now" for external clubs before gate 4.2 |
| "French, German and English" | "Four languages", "worldwide", native apps, any module in §3.2 as live |
| Measured DLang figures after the case study | Industry benchmarks presented as our results |

Also: no brand names of sportswear or other companies, no logos or implied affiliation; no AI model names; no real personal data in any asset; no photos of children without written guardian media consent; never target minors in outreach.

## 5. Hand-offs

| Topic | To |
|---|---|
| Any price, tier or offer change | finance-analyst, then founder |
| Unsolicited e-mail rules (UWG), comparative claims, founding addendum, data-protection wording | legal-counsel-assistant (and privacy-compliance-officer) |
| Native review of FR and DE-CH copy | i18n-localization, then a paid native reviewer (`07` §3.3) |
| Demo club content (N21), anything shown as "planned" | product-manager, backend-db-engineer |
| Layout of one-pagers and pricing page | ux-designer |

## 6. Open questions for the founder

1. **Approve the wording** of every file (N23 founder action) and book the January audits.
2. **TWINT in prospect material before Gate 2?** The kit keeps TWINT behind a footnote until 10 live payments reconcile.
3. **Discount ladder for 3/6/12-month terms:** approve or change the draft in `pricing-page-copy.md` (finance-analyst to check).
4. **Gate 1 at which price?** An audit can fail 3× at list but pass at the founding CHF 290 (see the worked example in `gate1-audit-template.md` §3.3). Does a founding-price pass count towards Gate 1? The kit records both ratios.
5. **Company docs to align (hand-off):** `01`/`02` still say "Swiss Preparatory Sports Academy GmbH", "excl. VAT" and AI CHF 69 [Confirm]; roadmap N08 says 7/14-day reminders. The kit follows the 22 Dec decisions above.

Resolved on 22 Dec 2026: legal name, product name, AI for founding clubs, contract terms, VAT, DE one-pager, custom domain, proof points (see the top of this file).
