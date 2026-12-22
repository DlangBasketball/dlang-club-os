# Free club admin audit (Gate 1 template)

**Status:** draft, 22 Dec 2026. Founder approval needed.
**Purpose:** the opening offer of every deal, and the evidence for **Gate 1** (≥ 6 of 10 audits show ≥ 3× value at the quoted price; base 31 Jan 2027, downside 15 Mar 2027, `00` §4.2, §4.7).
**Format:** 20 minutes by video or at the club; 30 minutes of write-up; report sent within 48 hours. The club keeps the report whether or not it buys.
**Data rule:** collect **counts and francs only**. No names of children or families, no medical or personal data, no copies of the club's spreadsheets. Store the sheet with the club name, role and date only [Verify retention with privacy-compliance-officer].

---

## 1. Opening (1 minute)

> "Twenty minutes, your numbers, no slides. At the end you'll know what your admin costs per year. If our tool is not worth at least three times its price on your numbers, I'll tell you, and you keep the report."

## 2. Questions (15 minutes)

Write the answer **and** who said it (role). Ranges are fine; mark estimates.

### A. The club

| # | Question | Answer |
|---|---|---|
| A1 | Sport(s) and sections | |
| A2 | Active athletes this season (and camp participants per year) | |
| A3 | Programmes: teams, courses, camps (how many of each per year) | |
| A4 | Languages families use (FR / DE / EN / other) | |
| A5 | Legal set-up: association only, or association + company (e.g. Sàrl for camps)? | |
| A6 | Fees collected from families per year (CHF) | |
| A7 | Paid staff: who, how many hours a week on admin, hourly cost (CHF, gross or as charged) | |
| A8 | Volunteer roles doing admin (president, treasurer, secretary, coaches) | |

### B. Today's tools

| # | Question | Answer |
|---|---|---|
| B1 | How do families register? (form, e-mail, paper, website shop, app) | |
| B2 | How are invoices created and sent? Is there a QR-bill? | |
| B3 | How do families pay? (bank/QR, TWINT, card, cash) Share of each | |
| B4 | How are payments matched to families? Who does it, how often? | |
| B5 | How are reminders sent? After how many days? | |
| B6 | How do coaches take attendance? Who collects it? | |
| B7 | Where do consents, medical notes and documents live today? | |
| B8 | Group chats: how many, who runs them? | |
| B9 | Software paid for today (CHF/year) and payment fees paid (CHF/year) | |

### C. Time (per week in season; ask per role)

| # | Task | Hours/week | Weeks/year | Who |
|---|---|---|---|---|
| C1 | Registrations and changes | | | |
| C2 | Invoicing | | | |
| C3 | Matching payments | | | |
| C4 | Chasing unpaid fees | | | |
| C5 | Attendance collection and reporting (incl. any subsidy reporting) | | | |
| C6 | Answering parent questions (dates, invoices, documents) | | | |
| C7 | Camp set-up and camp registration peaks | | | |

### D. Money

| # | Question | Answer |
|---|---|---|
| D1 | Fees still unpaid 30 days after due (CHF or %) | |
| D2 | Written off or never collected last season (CHF) | |
| D3 | Average days from invoice to payment | |
| D4 | Refunds and sibling discounts handled by hand per year (count) | |

### E. Decision

| # | Question | Answer |
|---|---|---|
| E1 | Trigger: what made this a problem now? | |
| E2 | Who decides, and when does the comité meet next? | |
| E3 | When does your next programme (camp, term, season) open for registration? | |
| E4 | What would "success" look like after one season? | |

## 3. Time-cost calculator

Fill it in **with** the club. Their numbers, their estimates of what can be saved. Our defaults are illustrations only and are never quoted as results.

### 3.1 Inputs

| Code | Input | Source |
|---|---|---|
| H | Admin hours per year = Σ (C1…C7 hours/week × weeks/year) | Section C |
| R | Hourly cost, CHF. Paid staff: their real cost. Volunteers: the club chooses a value (default CHF 30–40 [Est.], `01` §4.3) or excludes them | A7 |
| S | Share of those hours the club believes the tool removes (club's estimate, %) | Ask: "Which of these tasks would disappear if registration, invoice, payment and reminder were one chain?" |
| U | Uncollected fees per year, CHF | D2 (or D1 if no D2) |
| V | Share of U the club believes timely automatic reminders would recover (club's estimate, %) | Ask, do not suggest |
| F | Payment fees and software paid today that would stop, CHF/year | B9 (only what really stops) |
| P | Monthly price of the matching tier, CHF (Starter 290 / Club 490 / Academy 890 / Multi-site from 1,690; above the cap CHF 149 + 1.90 per active athlete) [Founder] | `01` §4.1 |

### 3.2 Formulas

- Time value per year: **T = H × R × S**
- Cash recovered per year: **C = U × V**
- Tools replaced per year: **F**
- Audited value per month: **M = (T + C + F) ÷ 12**
- **Value ratio = M ÷ P**. Qualify at **≥ 3.0** [Founder rule]. Record the ratio at list price and, separately, at the founding price (CHF 290).
- Do not include our payment fees as a saving unless the club pays more today (QR-bill is free in both cases).

### 3.3 Worked example (synthetic club, not a result)

Fictional youth academy, 170 athletes, CHF 150,000 fees per year, one paid coordinator.

| Step | Value |
|---|---|
| H = 12 h/week × 42 weeks | 504 h |
| R (coordinator) | CHF 40 |
| S (club's estimate) | 40% |
| T = 504 × 40 × 0.40 | CHF 8,064 |
| U (written off last season) | CHF 6,000 |
| V (club's estimate) | 50% |
| C = 6,000 × 0.50 | CHF 3,000 |
| F (form tool + spreadsheet add-on that stop) | CHF 600 |
| M = (8,064 + 3,000 + 600) ÷ 12 | CHF 972 |
| Ratio at Club list (P = 490) | **2.0× → does not qualify** |
| Ratio at founding price (P = 290) | **3.4× → qualifies for a founding slot** |

What to do when the ratio is under 3× at list: say so. Offer a founding slot if one is left, or the Gate 1 fallback card in order (`01` §5.5): Starter cap raised to 120 for academies and camps; annual prepay with onboarding waived; camp-season plan [Est.]. **Never cut the list price.** Fallback options need finance-analyst and founder approval before they are offered.

### 3.4 Spreadsheet version

A simple sheet with the inputs above and the formulas in §3.2 (one tab per audit, one summary tab counting audits at ≥ 3×) is enough. Keep it in the founder's private drive, not in the repo, because it holds prospect data [confirm location].

## 4. Report outline (sent within 48 hours, 2 pages, in the club's language)

1. **Your club in numbers:** athletes, programmes, fees collected, languages (A).
2. **How it works today:** one line per step: registration → invoice → payment → matching → reminder → attendance (B).
3. **What it costs you:** hours per year by task and by role; CHF value; uncollected fees (C, D).
4. **Where the time goes:** the three biggest items, in their words.
5. **What could change:** per item, what a single chain would remove. Live features only; anything planned is marked "planned" with its date (`README.md` §3).
6. **Value against price:** the calculator, the ratio at list and at the founding price, and the honest verdict (qualifies / does not qualify).
7. **If you go ahead:** onboarding plan (set-up days 0–7, assisted import, first real registration within 14 days), the timing against your calendar (last safe go-live end of May), the founding offer if slots remain.
8. **Next step:** comité date, decision date, who to send the comité pack to.

Footer: "Designed for the Swiss data protection act (nFADP). This report contains no personal data about your members." No competitor comparison. No photos.

## 5. After the audit (internal)

- Log: date, segment, sport, athletes, ratio at list, ratio at founding price, verbatim reaction to the price, decision date.
- Gate 1 count: audits at ≥ 3× / audits done. Report weekly to the founder.
- If fewer than 6 of the first 10 reach 3×: trigger the Gate 1 review (`00` §4.7), do not lower list prices.
