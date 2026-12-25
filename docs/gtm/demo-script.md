# Demo script: 20 minutes, by persona

**Status:** draft, 22 Dec 2026. Founder approval needed. Stage 3 of the sales motion (`02` §4.5): run it **after** the audit, with the club's own numbers on screen.
**Rule:** demo only what is live (`README.md` §3.1). Anything else is said out loud as "planned", with its date.

---

## 0. Before the call (10 minutes)

| Check | Why |
|---|---|
| Audit report open, with their numbers (`gate1-audit-template.md` §4) | The demo argues from their figures, not ours |
| Right demo club for their sport and language (§1) | They should see their own world |
| Programme names from the audit typed into the demo club (one camp, one team) | "Built for [club]" moment ([Est.]: 5 minutes of set-up) |
| Phone ready for the coach and parent parts (390 px) | Coaches and parents live on phones |
| Never show DLang's real production data | Real children's data. Demo clubs hold synthetic data only |
| Who is in the room: president/comité, treasurer, coach, parent rep | Pick the persona blocks in §3 |

## 1. Demo clubs

The nightly-reset demo clubs are **being built** (roadmap N21, release ask about 20 Jan 2027). Names below are placeholders for the N21 owner; all data is synthetic.

| Demo club (placeholder) | Sport pack | Language | Shows best | Use for |
|---|---|---|---|---|
| "Demo Basket Romandie" | `basketball` | FR | Teams + camps + private sessions, two legal entities | Academies, camp operators, basketball and multi-sport clubs |
| "FC Seeblick" (fictional, exists on staging) | `football` | DE | Junioren, Mannschaften, Trainingsplan, Easter football camp | Football clubs and academies, bilingual clubs |
| "Demo Volley-Hand" | `volleyball` + `handball` | FR | Set-based results, beach season, two packs in one club | Team-sport clubs with several sections |
| "Demo Tennis & Natation" | `tennis` + `swimming` | FR (DE switch) | Levels (red/orange/green ball; learn-to-swim to squad), courses, no positions | Tennis schools, swim schools, individual-sport schools |
| (school variant, optional) | `multi_sport` | EN | Student / teacher / class / term | International-school sport programmes |

**Until N21 ships:** use the staging clubs (DLang staging, FC Seeblick) per `docs/demo/README.md`. Known staging gaps: no e-mail, **no online payment buttons** (Stripe not configured on staging), parts of the German dashboard still in English [confirm whether fixed]. Say so up front: "This is a sandbox; card payment buttons are switched off here."

## 2. Agenda (20 minutes)

| Min | Block | Who it is for |
|---|---|---|
| 0–2 | Their numbers back to them: hours, unpaid fees, tools (from the audit) | Everyone |
| 2–7 | **Registration to paid**: public camp page → family signs up → invoice with QR-bill | President, treasurer, parent |
| 7–11 | **Treasurer view**: invoices, payments, who is overdue | Treasurer |
| 11–14 | **Coach on the phone**: today, roster, attendance | Coach |
| 14–16 | **Parent on the phone**: home, invoice, documents | Parent rep |
| 16–18 | **Your club, your words**: branding, sport pack, languages | President / comité |
| 18–20 | Value case on their numbers, price, founding offer, next step with a date | President, treasurer |

Cut to fit the room: if there is no coach, give the time to the treasurer.

## 3. Persona blocks: click path and "aha"

Routes are the app's real routes. Admin = `demo-admin`, finance = `demo-finance`, coach = `demo-coach`, parent = `demo-parent` (staging accounts; passwords are held privately by the founder, never in this repo).

### 3.1 President / comité (strategic: "will this take the club off two people's shoulders?")

**Click path**
1. Signed out, open the public camp page: `/register/<camp-slug>` (on the phone). Point out the club's logo, colours, language.
2. Sign in as admin → `/admin/dashboard`: open and overdue CHF totals, today's attendance, upcoming sessions, latest registrations.
3. `/admin/programs`: teams, camps and courses side by side.
4. `/admin/settings/sport-packs`: the sport tiles; show the vocabulary preview (e.g. football: "match", tennis: ball-colour levels).
5. `/admin/settings` → branding: logo and colours.

**Aha:** "One screen tells the comité what is registered, paid and overdue, without asking the treasurer."

**Say:** "Every workflow you see runs at DLang first. Nothing is sold to you before our own club has run it."

### 3.2 Treasurer (the money: "will every franc match?")

**Click path**
1. `/admin/invoices`: filter paid / open / overdue / partially paid.
2. Open one invoice → PDF with **Swiss QR-bill** (IBAN + RF reference). *Do not call it bank-tested until N05 closes.*
3. `/admin/payments` (or sign in as finance): payment ledger by method: QR-bill/bank, card, TWINT.
4. Two-entity routing (basketball demo club): membership invoice = QR-bill only; camp invoice = online payment offered.
5. `/admin/reports` or `/admin/finance`: totals in the club's currency.

**Aha:** "QR-bill is free and the default. Card and TWINT only where you switch them on. The money goes to your account, not ours." *(Connect: "DLANG never holds club funds" is the design; say it only with the counsel view on AML [Verify], `07` §3.2.)*

**Planned, say so:** automatic payment reminders 3 and 7 days after the due date (founder's schedule; N08, rolling out January 2027); finance report per legal entity (X01, Q1 2027).

### 3.3 Coach (time on the pitch: "is it faster than my paper list?")

**Click path** (phone)
1. Sign in as coach → coach home: today's session.
2. `/coach/attendance`: open today's register, tap present/absent for the group, submit.
3. `/coach/schedule`, `/coach/team`: roster with only what the coach needs (no billing; medical only as the club allows).

**Aha:** "The register is done before warm-up ends."

**Planned, say so:** offline attendance (the sheet opens without network and syncs safely), N20, target ~20 Jan, OKR 28 Feb 2027. Today: a local draft with retry, but the sheet needs a connection to open. Do not time it against a stopwatch in the demo until N20 is verified.

### 3.4 Parent (adoption: "will families actually use it?")

**Click path** (phone)
1. Sign in as parent → `/parent/home`: children, next sessions, balance due.
2. `/parent/invoices`: open an overdue invoice → QR reference, bank instructions, QR-bill download (card/TWINT button where the club enables it; not on staging).
3. `/parent/documents`, `/parent/schedule`.
4. Switch language (FR/DE/EN).

**Aha:** "A parent sees what to pay and when the next session is, in their language, without a WhatsApp thread."

**Planned, say so:** push notifications (X07, Q1 2027). Web app only in 2027 (installable to the home screen); no store app (founder D4).

## 4. Close (minutes 18–20)

1. Put their audit numbers next to the tier price: "Your audited value is CHF X a month; the [tier] is CHF Y. That is Z×." Proceed only at **≥ 3×** [Founder rule].
2. Founding offer if slots remain: CHF 290/month for life, any tier, onboarding waived, AI assistant free for 24 months once available, 60-day refund, month-to-month, slots close 30 Sep 2027. Otherwise: list price on a 3-, 6- or 12-month subscription (12 months: 2 months free, onboarding waived). Any other term discount is a draft awaiting founder approval; do not quote it. Prices carry no VAT (not VAT-registered). Contracting party: Swiss Prep Sports Academy Sàrl.
3. **Ask for a decision date** and the comité meeting date. Before gate 4.2: written price acceptance and a reserved slot, not a contract.
4. Send within 24 hours: one-pager (their language), audit report, demo recording if they agreed to recording.

## 5. Objection handling

Answer short. Then return to their numbers.

| Objection | Answer | Do not say |
|---|---|---|
| **"We do it with Excel and WhatsApp, and it works."** | "It works because someone gives it their evenings. Your audit says [X] hours a week and CHF [Y] still open at season end. We replace the parts that cost hours: registration, invoices, matching, reminders. WhatsApp can stay for chat." | "WhatsApp is not allowed" or any data-protection scare |
| **"It's too expensive. [Free app] costs nothing."** | "On software alone we cost more; that is true. We are the cheapest payment rail in Switzerland for clubs that collect real money: QR-bill is free and the default. And we only go ahead if your own numbers show at least three times the price in value. If they don't, we tell you." Then founding price or annual prepay (2 months free). | "Cheaper than [competitor] overall" (false, `01` §5.4). Competitor prices not re-checked since Aug 2026 [Verify]; comparative claims go to counsel (UWG) |
| **"Children's data. nFADP. Where is it stored?"** | "Most of our athletes are children too, so we built for that: each club is sealed off from every other club and that is tested automatically; medical and document views are logged; photo consent is separate and never required; parents see only their own family; coaches see only their groups. You get a data-processing agreement, and you can export your data at any time." Hosting region: [Verify before stating]. | "nFADP-compliant", "certified", "Swiss data residency" (until verified). Say "designed for the nFADP". Security-review statement only after the external review (target 31 Jan 2027) |
| **"Switching is too much work. We're mid-season."** | "We onboard before or after the peak, never in it: last safe go-live is end of May. We do the import with you (assisted import today; self-serve CSV import is coming). One programme first, typically a camp. First real registration within 14 days of starting." | "Self-serve import in five minutes" (X12 not shipped) |
| **"We're volunteers. Nobody has time to learn a new tool."** | "That is exactly why. Volunteers leave; a spreadsheet leaves with them. Here the next treasurer inherits a system, not a file. Coaches only need the phone screen you just saw. You get 24 months of direct founder access on the founding offer." | Promise of a support SLA or hours not in the offer |
| **"You're another club's company. Does DLang see our data?"** | "No. Each club is a separate, sealed tenant: DLang's coaches and admins are users of DLang's club only and cannot see yours. Platform support access is the operator's, not the club's, and will require your time-limited consent and be logged (planned, X13). The contract, the DPA and the security statements are the same for every club." [Verify answer on the SPSA entity with the lawyer, `02` §2; confirm the support-access wording with privacy-compliance-officer] | Anything about carve-out plans as fact |
| **"Do you have TWINT?"** | Before Gate 2: "Yes, TWINT and card are in the product and live for our academy's camps. We'll show you automatic matching once our first live payments have run through, end of January." After Gate 2: "Yes, matched automatically." | "Matched automatically" before Gate 2 |
| **"Is there AI?"** | "An optional assistant is planned from mid-2027; each club switches it on itself. Founding clubs get it free for 24 months; for other clubs it is CHF 69 a month." | AI as a reason to buy; any model name |
| **"Can we start next week?"** | "We can do the audit and the set-up plan now. Contracts open once our legal and security checks are done, planned by end of March. Founding slots are reserved in the order of written acceptance." [confirm wording] | "Available now" before gate 4.2 |

## 6. After the demo

- Log the outcome and the verbatim price reaction (needed for Gate 1 evidence, `00` §4.2).
- No recording, photos or screenshots containing real children's data, ever.
