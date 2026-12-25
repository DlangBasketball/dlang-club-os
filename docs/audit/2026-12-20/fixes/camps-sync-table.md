# Camp catalogue: app → websites sync (for founder approval)

Date: 2026-12-20. Decision already taken: **the three websites are the master** for camp dates, venues, hours, ages and prices. Camps are sold **both** on WooCommerce and in the app for now.

Script: `docs/audit/2026-12-20/fixes/prod-data-camps.sql`. It is prepared but **not executed**. Production is unchanged.
How it works: each camp is one transaction. Before changing anything, it stops on its own if that camp has a booking, a waitlist entry or an invoice, or if the data has changed since 20 Dec. It deletes nothing (old options are switched off) and writes one `catalogue.sync` audit entry per changed row. Each section ends with a rollback block.

Checked read-only on production on 20 Dec: **every camp has 0 registrations, 0 waitlist entries and 0 invoices**, so no family has to be told about a change.

## What changes, camp by camp

### 1. Easter camp, 5–9 April 2027 (`/register/dlang-spring-camp-2027`)
Source: https://dlangbasketball.ch/product/easter-allstar-camp/

| | App today | App after (= website) |
|---|---|---|
| Name | Spring Camp 2027 | **Easter All Star Camp 2027** (the link stays the same) |
| Dates | 5–9 Apr 2027 | 5–9 Apr 2027 (no change) |
| Venue | "Vieux Moulin, Lausanne" (no address) | **Salle Omnisports du Vieux Moulin, Rte des Plaines-du-Loup 6, 1018 Lausanne** |
| Hours | Morning 09:00–12:00 / Afternoon 13:30–16:00 | **One day slot, 09:30–16:00** |
| Ages | Two groups: 8–12 and 12–17 (6–7 only after admin approval) | **U8–U18**, boys and girls, **from age 6** (6–7 book directly) |
| Prices | 8 options, CHF 200–550, with or without lunch | **2 days 250 · 3 days 300 · 4 days 400 · 5 days 495, lunch included** |
| Price on the home page card | CHF 550 | CHF 250 |
| Description | "Choose 2 to 5 days, with or without lunch." | Website facts (dates, hours, ages, lunch included) |

### 2. Summer camps 2027 (`/register/dlang-summer-camp-2027`)
Source: https://dlangbasketball.ch/product/summer-camps-2027/ and https://dlangbasketball.ch/camps/summer-camps/

| | App today | App after (= website) |
|---|---|---|
| Name | Summer Camp 2027 | **Summer Camps 2027** |
| Week 1 | **12–16 Jul**, Lausanne, Vieux Moulin | **5–9 Jul**, Lausanne, **UNIL/EPFL Centre Sportif, SOS1 & SOS2, 1015 Lausanne** |
| Week 2 | **19–23 Jul**, Zurich International School | **12–16 Jul**, Zurich International School, Moosstrasse 15, 8134 Zurich (postcode 8134 Adliswil confirmed) |
| Week 3 | 2–6 Aug, Zurich International School (no address) | 2–6 Aug (no change), address added: Moosstrasse 15, 8134 Zurich |
| Week names | "Summer All Star Camp Lausanne 2027 · 1" … | "Lausanne · 5–9 July", "Zurich · 12–16 July", "Zurich · 2–6 August" |
| Booking deadline per week | Start day, 23:59 | Start day, 23:59 (same rule, new dates: 5 Jul, 12 Jul, 2 Aug) |
| Whole camp closes | **16 Jul**: after that the page disappears and the Zurich weeks can't be booked (WEB-09) | **2 Aug**, the day of the last week |
| Hours | 09:00–12:00 / 13:30–16:00 | **09:30–16:00** |
| Ages | 8–12 and 12–17 (6–7 only after admin approval) | **U8–U19**, boys and girls, **from age 6** (6–7 book directly) |
| Prices per week | 8 options, CHF 200–550, with or without lunch | **2 days 250 · 3 days 350 · 4 days 450 · 5 days 550, lunch included**. Several weeks add up (5 days × 3 weeks = CHF 1,650, as on the website) |
| Sibling discount | 10% from the 2nd child (club rule for all camps) | **10% from the 2nd child, automatic** (unchanged rule, now checked by the script) |
| Price on the home page card | CHF 550 | CHF 250 |

### 3. October camp, Skill & Technical, 11–15 October 2027 (`/register/dlang-fall-camp-2027`)
Source: https://dlangbasketball.ch/product/skill-technical-camp-2027-lausanne-11-15-october/

| | App today | App after (= website) |
|---|---|---|
| Name | Fall Camp 2027 | **Skill & Technical Camp 2027** |
| Dates | **4–8 Oct 2027** | **11–15 Oct 2027** |
| Booking deadline | Fri 1 Oct, 23:59 | Fri 8 Oct, 23:59 (moved by one week, same as the camp) |
| Venue | "Vieux Moulin"; card says "Lausanne · Zurich" | **Salle Omnisport du Vieux Moulin, Rte des Plaines-du-Loup 6, 1018 Lausanne** (Lausanne only) |
| Hours | 09:00–12:00 / 13:30–16:00 | **09:30–16:00** |
| Ages | 8–12 and 12–17 (6–7 only after admin approval) | **U8–U19**, boys and girls, **from age 6** (6–7 book directly) |
| Prices | 8 options, CHF 200–550 | **2 days 250 · 3 days 300 · 4 days 400 · 5 days 495, lunch included**, plus **overnight: 3 days/2 nights 590 · 4 days/3 nights 790 · 5 days/4 nights 990** (3 new options) |
| Old link `/register/dlang-skills-technical-camp-2027` | Opens the **Summer** camp | Opens **this** camp |

### 4. Camps that already match the websites
All Girls and Back to School get only one change: **minimum age 6** for the U8 group (today: no minimum, and the 6–7 approval setting has no effect). Xmas and the Winter Skills Clinic: no change.

| Camp | Checked against the website |
|---|---|
| Xmas Camp 2026–27 | 28–30 Dec 2026 and 4–6 Jan 2027, DLang gym, Chemin d'Entre-Bois 21, 1018 Lausanne, **10:00–12:00**, ages 8–14, CHF 50 / 100 / 150 per week. "Both weeks, CHF 300" = both weeks in the app basket (2 × 150). |
| All Girls Camp 2027 | 5–7 Apr, Salle Omnisports du Vieux-Moulin, 09:30–16:00, girls 8U–19U (**from age 6**), CHF 175 (2 days) / 250 (3 days). |
| Back to School Camp 2027 | 16–20 Aug, EHL Hospitality Business School, Route de Berne 301, 1000 Lausanne, 09:30–16:00, U8–U18 (**from age 6**), CHF 250/300/400/495 lunch included + overnight 590/790/990. |
| Winter Skills Clinic (demo) | Already hidden on 20 Dec (archived, not public). The script only checks it and re-hides it if needed. |

### 5. Optional
- **Website widget (WEB-24).** This switches on `/embed/camps?club=dlang` so the three websites can show the app's camp list. It shows only camps and programmes, no team lists, and allows only the 3 domains. It is better done in admin › Settings › Website. It only works if the club's plan includes "Website connection".
- **Sibling discount on Summer only.** Today the club's sibling rule (10% from the 2nd child) applies to **every camp** in the app, but only the summer web page advertises it. If siblings should get 10% on Summer only, run the prepared section 9 (commented out). It narrows the same rule to Summer; nothing is deleted and Summer stays at exactly 10%.
- **SPSA legal name (WEB-13).** Prepared but commented out, so it won't run: "Swiss Preparatory Sports Academy" → **"Swiss Preparatory Sports Academy Sàrl"** on QR-bills. Run it only after you confirm the registered name. No billing routes are changed.

## Founder answers (confirmed by founder 2026-12-20)
1. **Summer lunch: confirmed by founder 2026-12-20.** Lunch is included in the summer price. All 4 summer options are labelled "lunch included" (`includes_lunch = true`), the same as Easter.
2. **Zurich address: confirmed by founder 2026-12-20.** Postcode 8134 (Adliswil) is the right venue location. The script keeps "Moosstrasse 15, 8134 Zurich", word for word as on the website.
3. **Youngest age ("U8") is 6: confirmed by founder 2026-12-20.** Minimum age 6 on Easter, Summer, October, All Girls and Back to School (programme and age group). Children aged 6 and 7 are now regular U8 campers, so the app's "admin approval for ages 6–7" setting is switched off on these 5 camps. The app only allows that setting below the minimum age. Xmas (8–14) keeps it. If you would rather review 6–7 year olds before they get a place, say so: the script would then keep minimum age 8 with the 6–7 approval step instead.
4. **Summer sibling discount, 10%: confirmed by founder 2026-12-20.** It is automatic for the 2nd and every further child. Production already has this rule ("Sibling discount", 10%, from the 2nd child). The camp basket applies it on its own, so the script adds no second rule, which would make it 20%. The summer section checks that exactly one 10% sibling rule covers Summer. If none is active when the script runs, it adds a Summer-only 10% rule. Today the rule covers all camps; to limit it to Summer, see Optional above.

## Other points (unchanged)
1. **Overnight options** (October camp) are not marked as "lunch included", the same as Back to School (the website says overnight includes three meals a day).
2. **Old time slots.** The app has no "inactive" switch for time slots, and the rule is no deletions. So each replaced afternoon slot (Easter, Summer, October) is moved onto the archived demo camp "Easter Camp 2027", where families never see it. This can be undone. The alternative is to delete those 3 rows, but only with your explicit OK.
3. **Text is English only.** Names and descriptions exist only in English in the app (no French/German fields yet, WEB-19), so the script writes English.

## Still needed on the WEBSITES (not covered by the script)
| # | Page | What to change |
|---|---|---|
| 1 | https://dlangbasketball.ch/fr/camps/camp-xmas/ | The hero shows only "Du 4 au 6 janvier 2027". Replace it with "28–30 décembre 2026 et 4–6 janvier 2027 · 10 h–12 h". Remove the literal `<strong>` tags. Change the locality "DLang Lab" to "DLang gym, Chemin d'Entre-Bois 21, 1018 Lausanne". Fix the typo "s pour garçons". Translate the English body. Rename the title "Camp Xmas 2027" to "Camp Xmas 2026–27". |
| 2 | https://dlangbasketball.ch/camps/xmas-camp/ | Rename the page title "Xmas Camp 2027 – Lausanne" to "Xmas Camp 2026–27 – Lausanne". |
| 3 | https://dlangbasketball.ch/fr/camps/camp-de-rentree/ | The "À propos" text gives the October camp (du 11 au 15 octobre, Vieux Moulin, U8 à U19). Replace it with: **du 16 au 20 août 2027 · EHL Hospitality Business School, Route de Berne 301, 1000 Lausanne · 9 h 30–16 h · U8–U18**. |
| 4 | https://dlangbasketball.ch/product/summer-camp-2027-lausanne-5-9-july/ (product 24737) and https://dlangbasketball.ch/product/summer-camp-2027-zurich-2-6-august/ (product 24740) | These are duplicate standalone summer products and still show in "Related products" and the shop. Set both to **Draft/Private**. Keep only https://dlangbasketball.ch/product/summer-camps-2027/. |
| 5 | https://swissprepsportsacademy.ch/product/pro-camp/ | Can be bought for **CHF 0.00** and has no dates. Unpublish it, or give it a price and dates. |
| 6 | https://dlangbasketball.ch/product/summer-camps-2027/ | Add "lunch included" to the price lines, as on the camp page (lunch confirmed by founder 2026-12-20). |
| 7 | https://dlangbasketball.ch/camps/summer-camps/ | "A day at camp" says drop-off 8:30–9:45, but the camp day is 9:30–16:00. Make drop-off end by 9:30, or say that early drop-off is included. |
| 8 | https://dlangbasketball.ch/camps/ | Easter card "8U-19" → **U8–U18**. Skill & Technical card "8U–17U" → **U8–U19**. Autumn card "Lugano, Lausanne · October & November" → "Lausanne · Sierre (TBC) · October 2027", to match https://dlangbasketball.ch/autumn-camps. |
| 9 | https://swissprepsportsacademy.ch/ (camp table) | The Easter and Skill & Technical rows show "–" for ages. Fill in **U8–U18** and **U8–U19**. |
| 10 | https://dlangbasketball.ch/fr/camps/camp-de-printemps-cheetah/ | This page is actually the All Girls Camp (5–7 April). Rename the title and slug. |
| 11 | Venue name on all pages | One spelling everywhere, e.g. "Salle Omnisports du Vieux-Moulin". Today there are three: "Omnisports du Vieux-Moulin" (All Girls), "Omnisports du Vieux Moulin" (Easter) and "Omnisport du Vieux Moulin" (Skill & Technical, FR rentrée). The app copies each page; once you pick one, the app is a one-line update. |
| 12 | Both sales channels | WooCommerce and the app don't share places, so one week can be oversold. Until WooCommerce camp sales stop, set a capacity per week in the app and check WooCommerce orders against the app before each camp (WEB-11/12). |

## Still needed in the APP CODE (not data)
- WEB-06: hide the Lunch question when no price option includes lunch (Xmas, All Girls).
- WEB-09: a camp should stay open while any of its weeks is open. The data fix above covers summer 2027 only.
- WEB-10: show "from CHF …" on the home page cards. The data fix makes the card price the lowest option.

## Dry-run evidence (local copy of the production catalogue rows, re-run 20 Dec after the founder answers)
Production was checked read-only first: the camp rows hadn't changed since the first snapshot, and the discount rules were read (no personal data). Then I built a throwaway local Postgres 16 database with all 111 migrations, the prod camp rows and the 2 discount rules. Results:
1. **The whole file inside `BEGIN … ROLLBACK`.** Exit code 0, 0 errors. All post-checks passed: 7 "matches the website values" (3 of them only checked) plus "sibling discount 10% from the 2nd child". 53 `catalogue.sync` audit rows. After the rollback, the checksum matched the original.
2. **Run for real, then run again.** The first run had exit code 0, all checks passed, and no discount rule was added. The second run stopped with STALE_ROW in all 5 camp transactions. Nothing was applied twice: same checksum, still 53 audit rows, still 2 discount rules.
3. **The rollback blocks (October, Back to School, Summer, All Girls, Easter).** The data matched the original snapshot exactly (same checksum), with minimum age 8 or none and the 6–7 approval setting back. The 3 new overnight options were switched off. 52 rollback audit rows.
4. **Sibling safety tests.** (a) With the club rule switched off, the summer section added the Summer-only 10% rule, the check passed, and the summer rollback switched the rule off again. (b) With an extra sibling rule present, the summer transaction stopped ("not exactly 10%"). (c) Optional section 9 and its rollback both worked.
5. **A booking on a camp still blocks it.** The guard is unchanged from the first dry run, where a synthetic registration stopped the summer transaction with `CAMP_HAS_BOOKINGS`.
