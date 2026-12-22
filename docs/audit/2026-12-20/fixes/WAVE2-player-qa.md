# WAVE2 pp-qa: player portal, end-to-end on the real backend

Spec: `docs/specs/2026-12-player-portal.md` §4 and §13. Branch `wave2/pp-qa`, which includes `wave2/pp-sec` (migration 109840).
Setup: local Supabase stack (GoTrue on 54321, Postgres on 54322) with migrations 109800 to 109840, and a production build of the app on port 3111. Screen size 390×844, in French and English. All data is synthetic.

## How to run
```
node scripts/e2e/seed-player-portal.mjs                  # creates the qa.pp.* users (local GoTrue admin API), then reset + seed
E2E_CRON_SECRET=<server's CRON_SECRET> E2E_BASE_URL=http://localhost:3111 node e2e/player-portal-real.mjs   [flow ...]
E2E_MOCK=0 E2E_BASE_URL=http://localhost:3111 node e2e/player-portal-ui.mjs
E2E_PHASE=real E2E_BASE_URL=http://localhost:3111 node e2e/player-portal-parent.mjs
node scripts/e2e/seed-player-portal.mjs undo             # clean up
```
- **Seed** (`scripts/e2e/seed-player-portal.{sql,mjs}`): idempotent, and it has an undo section. Every seed run starts with the undo, so it also resets the data to its starting state. It creates:
  - the family "QA Portail Famille", with two guardians;
  - Lina, 9: login **pending**;
  - Tom, 14: own e-mail login, **active**;
  - Max, 20: player-only login;
  - Zoe, 10: no login, used as the pairing target;
  - a team with Derrick as coach, and events over 3 weeks;
  - a camp with a whole-week option and a "pick 2 days" option;
  - group PT slots with Derrick;
  - a pending camp + PT request from Tom (`SEED_REQUESTS=both|camp|none`);
  - a team channel, and a coach↔Tom DM that includes both guardians;
  - an event of another club, for the cross-tenant check.
- **Undo:**
  - The athletes, the family and the camp programme are archived, not deleted. Consent acceptances are immutable by design and reference them.
  - The undo also removes the top-level `bookings_enabled` key, which the seed sets.
- **Scripts:**
  - The scripts handle the cookie banner (a "necessary only" cookie is set before the run).
  - They wait for streamed pages to settle (`networkidle`). The coordinator's "week strip … undefined" failure was a skeleton screen that had not finished loading yet.
  - They reuse one session per user, because the shared GoTrue rate-limits password sign-ins.
  - E-mail link tokens are minted with the same service-role RPC the notice e-mail uses, because there is no mail server locally.

## Results (real backend, FR + EN)

| Flow | Result | Notes |
|---|---|---|
| Device pairing | PASS | See the details below. |
| Under-12 approval | PASS | Pending child sees the waiting screen. `player_schedule` is refused (`NOT_ACTIVE`). The parent card appears, the guardian approves while signed in, the consent is recorded (approver, version, time), and the child then sees the week. |
| 12–17 | PASS | See the details below. |
| Requests: camp | PASS | See the details below. |
| Requests: PT | PASS | The minor asks for PT. The guardian declines with a note, and the slot is freed. The player now sees the note (fixed, bug 2). |
| 18+ | PASS after fix | A player-only 18+ login used to get "Book" links into `/parent/*`, which bounce back (bug 5). It now asks the family (billing stays with the family, Q5), with no dead links. |
| Messaging | PASS | See the details below. |
| Privacy | PASS | See the details below. |
| Cross-tenant | PASS | See the details below. |
| Flag off | PASS | See the details below. |
| `player-portal-ui.mjs` (`E2E_MOCK=0`) | PASS 58/58 | The week-strip tap target passes once the page has loaded. |
| `player-portal-parent.mjs` (`E2E_PHASE=real`) | PASS 48/48 (FR + EN) | The pending card is seeded and the request cards are pinned by id. |
| Regression `homes.mjs` / `round3.mjs` | round3 PASS 18/18. homes: every check passed across two runs, no FAIL; each run was cut short by the shared GoTrue sign-in limit (429, a stack limit, not the app) | Copies in `e2e/regression/`, with BASE taken from `E2E_BASE_URL`. |

Totals of `player-portal-real.mjs`: **170 passed, 0 failed, 4 notes** (notes: no card/TWINT locally ×2; the 18+ "Myself" flow is the existing parent flow ×2). Screenshots are in `docs/audit/2026-12-20/evidence/player-portal/real/` (`ui/` and `parent/` for the two older scripts).

### Flow details

**Device pairing**
- The guardian gets the code and the QR code.
- On the phone, signed out, a wrong code shows "not valid".
- The code typed with its dash (fixed, bug 3) lands on `/player/home`.
- The DB row is `active` / `device`, with `approved_by` set to the guardian and the consent recorded. The managed login uses a `.invalid` address.
- A used code is refused on a second phone.
- The 6th wrong code gives "Too many wrong codes. Please wait 15 minutes."
- The guardian sees the phone in the device list (label fixed, bug 4).
- **The managed auth user works on real GoTrue:** `admin.createUser`, then `generateLink` (magiclink), then `verifyOtp(token_hash)`. The phone gets a cookie session and lands in the app. This path had never been tested before.

**12–17**
- The account is active at once.
- The messaging cron sends the "now has a login" notice to both guardians in the app, and marks it as sent.
- The signed-out revoke link shows only the club and the first name.
- Revoking from that link works: the account is revoked and its sessions are deleted.
- The link is single use.
- The child's app is paused: the next request goes to `/login`, and signing in again shows the paused screen.
- Guardian 2 gets no restore button, and the RPC refuses with `REVOKED_BY_OTHER`.
- An admin can restore the account.

**Requests: camp**
- The day-pick option shows a day picker (fixed, bug 1).
- The hold stores the 2 picked days.
- The player screens show no amounts.
- The guardian sees the price, ticks the consents and approves. "Pay the invoice" stays after the refresh (fixed, bug 6).
- The invoice goes to the **QA family, never the minor**. It is billed by the "DLang Basketball" entity, which accepts online payments. The amount is the day-pick price (110.00 CHF).
- The player sees "approved, waiting for payment".

**Messaging**
- The contact picker shows only "Club office" and Derrick, with no e-mail or phone.
- The "parents can read" banner is shown.
- The minor sends a message, and guardian 2 sees and reads the thread.
- Contacting another parent or another player: `NOT_ALLOWED`.
- **Quiet hours:** a coach message sent in quiet hours writes `msg_deferred_notifications` for the minor, with `deliver_after` set to the end of the window. The message is still visible in the app.
- Reporting stores the report. Blocking blocks the thread, and the coach then gets `BLOCKED`.

**Privacy**
- Teammates show the first name and last initial, plus the number and position.
- The raw HTML (including the RSC payload) of 13 player pages contains no:
  - medical marker;
  - notes marker;
  - phone;
  - other person's e-mail;
  - teammate surname;
  - amount.
- It does contain the player's own login e-mail (account menu) and the club currency code (locale context).

**Cross-tenant**
- Another team's event and another club's event:
  - the `.ics?event=` URL gives 404;
  - `player_sees_event` returns false;
  - RLS shows 0 rows.
- The player's own event gives 200.
- An unknown conversation id shows nothing.

**Flag off**
- The player gets the 4 classic tabs, with no portal sections, and `/player/schedule` is not found.
- The pending child gets no waiting screen.
- The parent sees no card, `/parent/requests` is not found, and the child page has no entry.
- The switch was restored to `true`, and `player_portal_on` was checked afterwards.

## Bugs fixed (each with tests)

1. **Day-pick camp was a dead end** (high).
   - Before: the option was selectable but had no day picker, so the request failed with "Please pick the days you want to attend" (`DAYS_REQUIRED`).
   - Fix: `src/components/player/camp-card.tsx` adds a weekday picker (exactly `daysCount`, Intl labels, 44 px targets, the button is disabled until the count is complete). Helpers `campWeekdays` and `needsDayPick` are in `src/components/player/view.ts`. Key `playerPortal.camps.pickDays` is added in 5 languages.
2. **The guardian's decline note never reached the player** (medium).
   - Before: `player_requests()` returned the note, but `RequestList` did not render it.
   - Fix: `src/components/player/request-list.tsx` renders the note (key `playerPortal.requests.parentNote`). It also keys rows per item: the DB groups items under one consent request, which gave duplicate React keys.
3. **A pairing code typed or pasted as shown ("ABCD-EFGH") was cut to 7 characters** (`maxLength=8`), giving a shape error (medium).
   - Fix: `maxLength={9}` in `src/components/player/pair-form.tsx`; the normalisation still strips the dash.
4. **The device list showed "node"** for every session (low).
   - Cause: sign-in and pairing run server-side, so GoTrue stores the server's user agent.
   - Fix: `deviceLabel()` in `src/components/player-access/rules.ts` gives "iPhone · Safari" etc., or the generic "Phone".
5. **18+ player-only login: "Book" linked into the parent app, which redirects back** (high, the 18+ flow did not work).
   - Fix: `bookingMode(account, parentApp)` (`view.ts`) plus `hasParentApp()` (`player/_lib/load.ts`). "Book" appears only when the login has the parent app ("Myself"); otherwise the family is asked (billing stays with the family). The account page link is hidden in the same case.
6b. **A used approve link told the guardian who had just approved "This link is for a parent … sign in with that account"** (medium, misleading).
   - Fix: `src/app/consent/player/[token]/page.tsx` shows "The account is approved" for an active account, and "This request has expired" for a pending one whose link is spent.
6. **"Pay the invoice" disappeared** right after approval (medium).
   - Cause: the refresh moves the request into the history, which mounts a new card without the state.
   - Fix: approved requests now carry a server-side pay link (`requestPayPath()` in `rules.ts`, `invoiceId` on `GuardianRequestItem`, which is additive).
7. **DB: `player_accounts.method` flipped to `self_join`** when an invited player made their first request within a minute; guardians then saw "Signed up themselves" (low).
   - Fix: migration `20250420109830_player_portal_fixes.sql` changes `player_accounts_self_join_mark()` so it marks only when the account was created in the same transaction. It does not overlap 109840.
   - Applied to 54322 (single transaction). Test: `tests/db/player_portal_qa_fixes.sql` (4 assertions, including cross-org).

Tests: `tests/unit/player-portal-qa-fixes.test.ts` (10) and an updated `tests/unit/player-portal-ui.test.ts` (bookingMode).

## Open findings (not fixed here)
- **A. Requests are merged** (product / backend, medium). The DB keeps one pending guardian consent request per (athlete, booker), through a unique index. Because of that:
  - a second camp or PT request from the player joins the first one;
  - the guardian can only approve or decline both together;
  - "Withdraw" withdraws both;
  - the card heading names only the first kind.

  Spec S5/S6 reads as one decision per request.
- **B. Private 1-on-1 PT from coach availability is not offered to players.** The catalog lists only sessions of group-kind services (`family_booking_catalog`). The seed uses a group service.
- **C. No admin UI to restore a revoked player account.** The RPC works.
- **D. Guardians and athletes who accepted a consent cannot be deleted** (privacy-compliance-officer, existing behaviour). `consent_acceptances` is immutable, and `ON DELETE SET NULL` on `accepted_by` is an UPDATE, which the immutability rule refuses. This blocks erasure.
- **E. Device-lock key in production.** `currentDeviceHash()` falls back to a constant key when `CONTACT_FORM_SECRET` is unset (devops: set it).
- **F. 18+ without the parent app sees the minor wording** ("Ask my parent"). The copy needs product input.
- **Need staging:**
  - real e-mail delivery (Resend) of the approval, notice and request e-mails, and their links;
  - Stripe test-mode card/TWINT checkout and the webhook marking the invoice paid (locally the invoice page offers only "Cash / manual", because there is no Stripe account);
  - pairing and `verifyOtp` on hosted Supabase Auth;
  - push delivery after quiet hours (the deferral row was verified, the actual push was not).

## Production steps
1. Apply `20250420109830_player_portal_fixes.sql` after 109820 (with or before 109840; they are independent). It only redefines one trigger function.
2. Deploy the app.

## Rollback
- Revert the commit. For the DB, re-run the 109800 definition of `player_accounts_self_join_mark()` (the `interval '1 minute'` version).
- Remove the e2e data with `node scripts/e2e/seed-player-portal.mjs undo`.

## Founder actions
- Decide on finding A (one decision per request, or one approval for several).
- Decide on the 18+ wording (F).
