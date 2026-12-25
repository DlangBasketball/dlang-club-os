# Wave 2: player self-booking and self-pay (pp-selfpay)

Branch `wave2/pp-selfpay` (based on b0a4d17, player portal through 109890). Founder decisions of 2026-12-22, plus the coordinator's clarification that camps follow exactly the same rules as training.

## What changed

### Migration `20250420109900_player_self_booking.sql`
The migration is additive and idempotent. A rollback file is provided (see below).

**1. Split approvals (QA A).**
- A player's own requests are now one guardian decision each. The old one-pending-request-per-booker index is limited to third-party bookers (`relation <> 'self'`).
- `player_request_prepare` always opens a new request. `gc_open_request` is pinned to that request through `app.gc_request_id`.
- Reading the PT catalog no longer opens an empty request (`player_request_booker`).

**2. Private 1-on-1 (QA B).**
- `player_training_availability(service, from, days)` returns times only for the coaches of an individual service: templates, windows, blackouts (without reasons), busy counts, venue hours and the slot step / lead time. Players only.
- The request still goes through `third_party_training_request`, which re-checks availability, capacity and lead time.
- `player_requests_enabled` and `bookings_enabled` both apply.
- The UI builds the slots with the same generator as the parent flow (`src/lib/training/slots.ts`).

**3. Self-booking and self-pay, the same rules for camps (including day-pick) and 1-on-1.**
- **Club settings:**
  - `player_self_booking_enabled` (default on);
  - `player_selfpay_min_age` (default 13, never below the legal floor, US 13 / EU member-state age, max 18). The settings API exposes it as `self_booking_min_age`.
  - **Name collision avoided:** `player_self_booking_min_age` already exists (captured from production in 108400). It is the minimum age for a player's self sign-up (`player_self_join`, default 12) and is left untouched.
- **Table `player_self_booking_permissions`** (one row per child):
  - `org_id`, RLS forced on every verb, restrictive tenant and suspension policies, audit trigger;
  - writes go only through the RPCs (guard trigger plus a per-athlete transaction flag; even the service role gets `SELF_BOOKING_LOCKED`); no TRUNCATE.
  - The row is removed when the athlete is deleted (cascade).
- **Defaults:** on at or above the club age, off below it. Below the legal floor nobody can switch it on (`BELOW_LEGAL_AGE`). 18+ book as adults.
- **"Most protective wins"** (mirrors 109870/109890):
  - any guardian can switch it off; the first guardian's `off_by` stays;
  - only that guardian (`SELF_BOOKING_OFF_BY_OTHER`), or an admin using the assisted form naming that guardian, can switch it back on;
  - the assisted form follows the existing rules: confirmation tick, date not in the future, a real guardian, not staff, in the family for 24 hours.
- **Monthly limit** (optional, in the record currency):
  - above the limit, the request goes to the guardians;
  - another guardian's limit can be lowered but not raised or removed (`LIMIT_SET_BY_OTHER`);
  - the player only learns that a limit exists, never its amount.
- **When self-booking applies** (`player_self_book_try`):
  - the place is held or confirmed exactly as for a parent booking (the 109810 self branch of `gc_accept_core`: club approval band, age range, capacity / `EDITION_FULL`, picked days);
  - the invoice goes on the FAMILY account (a minor is never the payer), with one invoice per registration and no second invoice on replay;
  - 1-on-1 stays "requested" until the coach confirms, and the club invoices the family afterwards, as today.
- **Guardian-only forms:** if a required consent form is not on file (latest accepted version), the place is held and the request goes to the guardians. The child never signs.
- **Pay only my own:**
  - `player_invoice_payable` allows an invoice only if every item on it comes from the player's own self-booked request (otherwise `NOT_FOUND`);
  - `player_requests` shows an amount only for those items.
- **Never charged automatically:**
  - no payment and no checkout at booking time;
  - a trigger forces `payment_plans.autopay = false` for invoices of self-booked requests;
  - Checkout runs in "payment" mode with no saved card.
- **Notification type `player_self_booked`:** the facts come from the service-role-only function `player_self_booked_notice` (org-filtered, first name only).

### App
- **Player:**
  - minors with permission and all 18+ see **Book** (QA F); `bookingMode` returns "self";
  - the result message says booked, or why the parents were asked (limit / form / switched off);
  - private 1-on-1 sections are added on `/player/book/training`;
  - **Pay now** appears for the player's own self-booked items (`payMyInvoice` → the club's Stripe checkout, receipt to the family billing e-mail, return to `/player/book?paid=1`).
  - The money display is isolated in `src/components/player/pay-own.tsx`, the only exception to the "no money in the portal" guard rail (the test lists it explicitly).
- **Parent:**
  - the child player page has the card "Allow <first name> to book and pay in the app" with the switch, the lock explanation and the monthly limit;
  - the `/parent/requests` inbox shows a "Booked by your child" badge;
  - each guardian gets an in-app and e-mail copy: first name, item, amount in the record currency, pay link / already paid / invoiced after the coach confirms, "nothing is charged automatically", and how to switch it off. The subject carries the club name only.
- **Admin:**
  - Settings > Player app has the switch and the default age;
  - the athlete page has the self-booking section with the assisted form.
- **Translations:** all 5 catalogs.

## Tests
- **`tests/db/player_self_booking.sql`: 133 assertions, PASS.** Coverage:
  - settings (defaults, US clamp, older self sign-up age untouched, roles);
  - split approvals (approve one, withdraw / decline the other);
  - under-age requests go to the guardians;
  - missing forms: the place is held and the child signs nothing;
  - camp whole week and day-pick, and 1-on-1, with a family invoice;
  - pay only own (another family invoice, a sibling, another club, a guardian-approved request);
  - no automatic charge (no payment, no checkout, autopay forced off, no second invoice, replay);
  - one guardian off: the other cannot switch it on (app or assisted form), plus the reverse case;
  - monthly limit;
  - 1-on-1 availability (times only), capacity and venue hours;
  - 18+, US floor, club switch, camp capacity;
  - RLS and cross-tenant on every RPC and on the table (service role included);
  - lifecycle (sanctioned reset, cascade).
- **Full DB suite (`zzSP`):** 99 suites, 8,056 assertions, PASS. `prod_drift_capture` caught the name collision above before the rename.
- **Idempotency and rollback:**
  - 109900 applied twice to a database built to 109890;
  - the rollback restores byte-identical bodies of the 9 redefined functions; re-apply is green.
- **Unit tests:** `tests/unit/player-self-booking.test.ts` (new), plus the updated `player-access` and `player-portal-ui` tests. `npx vitest run` passes.
- **Other checks:** tsc, lint and `i18n-check --strict` (0/0) are clean.
- **e2e:** new `e2e/player-portal-real-3.mjs` (flows `selfbook`, `selfoff`, `selflimit`, `campforms`), loaded by `player-portal-real.mjs`.
  - Existing flows were updated to the decisions:
    - `requests` switches self-booking off first and asserts the split;
    - `adult` expects "Book".
  - The seed:
    - adds a private 1-on-1 service with coach availability;
    - resets the permission rows on undo;
    - keeps the seeded requests pending (it switches the teen off).
- **e2e run** on port 3115 (production build, en + fr, all flows): 244 PASS, 2 FAIL, 8 notes.
  - Part 3 (self-booking) passes in full: 76 PASS.
  - Both FAILs are the existing `teen` check "12-17: an admin can restore" (`ASSISTED_FORM_REQUIRED`). That check predates 109860, which requires the assisted form for an admin restore. It is unrelated to 109900 and not changed here.
- **109900 applied to the shared stack on 54322** in one transaction, after the DB suite was green and no e2e run was active. Every function it replaces was first checked to be byte-identical to HEAD.

## Founder / human actions
- Approve the default: 13+ book and pay by default in every club, including existing ones. Clubs can change the age or switch the feature off.
- Stripe test mode on staging is needed to verify card/TWINT checkout from the player app and the receipt to the family e-mail. Locally "Pay now" answers "online payment unavailable".
- Privacy review (minors, spending): the copy e-mail and the monthly-limit wording.

## Risks and limits
- 18+ players without the club's required forms on file still go to the family for those forms. In-app consent acceptance by an adult player is a follow-up.
- There are no camp waitlists or camp gender rules in the schema: a full camp is refused (`EDITION_FULL`), as for parents.
- A guardian's "off" stays after that guardian leaves the family (`off_by` has no FK, same as 109870). An admin cannot lift it without naming them, so the club must handle it case by case.
- Training invoices are still created by staff after the coach confirms, so a PT copy says "invoiced after the coach confirms".
- Monthly spend counts self-booked items in the limit's currency only.

## Security review of 109900 (NO-GO) and fixes: `20250420109910_player_self_booking_fixes.sql`

Each proof of concept (SR-1 to SR-4) is now a test in `tests/db/player_self_booking.sql`
(sections R1-R6): 22 assertions fail and 4 blocks error on a database at 109900; all pass at 109910.

| Finding | Fix |
|---|---|
| B1: editing the date of birth undid a guardian's "off" | The state is evaluated "off first". A non-staff user (guardian, player) cannot change the DOB of an athlete with a player account or a self-booking row (`REVIEW_REQUIRED`, translated in `participants.errors`). Admin/finance may. `off_dob` records the DOB on file when the off was set. |
| B2: a self-joined child with no guardian self-booked | Minors need at least one family member of 24 h or more who is not club staff and not the player's own login. Otherwise the reason is `no_guardian` and the request waits for a guardian (place held, no invoice). |
| S1: a duplicate record plus re-link dropped the "off" | The off is carried per login (the current, last or revoked profile on `player_accounts` / `athletes.player_profile_id`) and to `player_name_fold` duplicates, using the 109890 rule. Only the guardian who set it can lift it on the new record (an "on" by that guardian, later than the off). |
| S2: adults' privacy | No guardian copy for an 18+ player: it is never queued, and a queued copy is settled as `adult` if the player turns 18 before it goes out. |
| S3: the guardian copy could be lost | Outbox `player_self_booked_notices` (org_id, RLS: same-club admin reads; no writes through the API). It uses the 109870 lease/settle pattern: `player_self_booked_notices_due` / `_settle`. The existing 5-minute cron (`/api/messaging/cron`) sends it, and the request action also sends it right away. A copy is settled only when every recipient has it. |
| Invoice items (poc4) | `player_invoice_is_own` requires the invoice total to equal the player's own self-booked items. If a family line is added, the invoice is no longer payable by the player. |
| Consent version | `player_consents_on_file` requires an acceptance of the current form version. |
| Autopay | Attaching a self-booked invoice to an autopay plan, or to an instalment of one, is refused with `SELF_BOOKED_NO_AUTOPAY` (translated in `plans.errors`); a manual plan is still allowed. |
| Copy | `playerAccess.child.intro` no longer says "No money". |

### Real ageing vs. a DOB edit

- **Real ageing.** The DOB is the same as when the off was set (`off_dob`) and the 18th birthday is reached. The off ends: by the founder's rule, guardians lose access to an adult player's matters at 18.
- **DOB edit.** The DOB differs from `off_dob`. The off stays, even if the edit makes the player 18 or older. It ends only when the guardian who set it lifts it, in the parent app or through the assisted form naming that guardian. Only staff can make such an edit now.

### Known limits

- **Twins and close siblings.** Twins, or siblings born within a year with the same surname, match the duplicate rule. An off set for one child also holds the other's requests for a guardian, which fails safe. The guardian who set the off can lift it on the other child. (109920: only within the same family; see below.)
- **Parents choosing instalments.** If a parent chooses instalments for a self-booked invoice, `plan_choose` (autopay defaults to on) now gets `SELF_BOOKED_NO_AUTOPAY`.
- **Copies sent twice.** A retry after a partial send can send the copy twice to a guardian who already got it. This matches the 109870 behaviour.
- **Rollback.** `docs/audit/2026-12-20/fixes/rollback/20250420109910_player_self_booking_fixes_rollback.sql` was verified: after 109910 and the rollback, the functions, columns and triggers are identical to 109900, and re-applying 109910 works.

## Re-review of 109910 (GO with conditions): `20250420109920_player_self_booking_fixes_2.sql`

| Finding | Fix |
|---|---|
| S4: an unrelated child of another family got locked by the duplicate rule (PoC SR2-5) | An off is carried across records only for (a) the same login, (b) an exact folded first name + last name + DOB duplicate, or (c) a record of the same family (the sibling rule of the same last name and DOB within a year). If an off is carried from another family, any guardian of the child can lift it, in the app or through the assisted form naming them. That family's guardian is never exposed: `off_by` is null, `off_linked` is true, and the admin sees "Paused (linked record)", translated. |
| N1: adjustments | `player_invoice_is_own` compares the amount due (`total_chf + adjustments_total`) with the player's own items. A late fee or other adjustment makes the invoice the family's. |

Tests: R7 and R8 in `tests/db/player_self_booking.sql` (8 assertions fail on 109910; all pass on 109920).
Rollback: `docs/audit/2026-12-20/fixes/rollback/20250420109920_player_self_booking_fixes_2_rollback.sql`. It was verified: every public function body is identical to 109910 after the rollback, and re-applying 109920 works.
