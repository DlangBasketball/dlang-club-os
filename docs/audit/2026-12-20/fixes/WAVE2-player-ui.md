# WAVE2 pp-ui: player portal screens (stream B)

Spec: `docs/specs/2026-12-player-portal.md` §3.5, §3.6, §4, §12 stream B. Branch `wave2/pp-ui`, merged with `wave2/pp-db` up to `e1c5b4c`.

## What changed
- **Route layout.** The gated pages moved to `src/app/(player)/player/(app)/`. Their URLs do not change. `(player)/layout.tsx` now renders only the i18n provider. `(app)/layout.tsx` holds the role gate and the shell. `/player/pair` and `/player/pending` sit outside the gate.
- **Account state.** With the flag on and an account that is `pending` or `revoked`, the player sees a friendly full-screen state (`components/player/account-state-screen.tsx`). The nav and data are not shown. `/player/pending` works without the `player` role.
- **New pages.** `schedule` has a week strip, a list view, RSVP, and an `.ics` download per event or per range (`schedule/calendar.ics/route.ts`). Also new: `book`, `book/camps` (Ask my parent / Book 18+), `book/training` (Request / Book), `messages`, `messages/new` (contact picker), `messages/[id]` (banner, quiet hours, report, block), `team` (first name, last initial, number, position), `account` and `pair`.
- **Home.** New sections between NEXT UP and Games: This week, Messages, Camps and PT slots.
- **Nav (`player:` block).** With the flag off, `playerHiddenHrefs()` leaves exactly the classic four tabs. With it on, the tabs are Home, Schedule, Book and Messages, with More holding Attendance, Notifications, Team and Account. Messages is hidden when `messagingAllowed` is false.
- **`src/lib/messaging/paths.ts`.** Adds `recipientAppFor()`, `recipientThreadPath()`, `recipientHome()` and `playerThreadPath()`. `appFor`, `MESSAGES_BASE` and `MessagingApp` are unchanged.
- **i18n.** `playerPortal.*` (about 190 keys) in all 5 catalogs. `playerPortal.errors.*` is left to stream A.
- **Data access.** Pages read through `player/_lib/data.ts` and `_lib/actions.ts`, which forward to stream A. A loader that throws counts as "portal off", so the classic app keeps working.
- **Dev preview.** `_lib/mock.ts` supplies synthetic data only when `NODE_ENV !== "production"` and `PLAYER_PORTAL_UI_MOCK=1`. The schedule and RSVP in the preview still use the real RPCs.

## Tests
- `tests/unit/player-portal-ui.test.ts` (21 tests): the helpers, nav flag on/off, paths, `.ics`, components server-rendered in EN and FR, a static check for no money, contact or medical fields and no hex colours, and a check that every `playerPortal` key exists in all 5 catalogs.
- Results: tsc OK, vitest 134 files / 2010 tests passing, i18n strict 0/0, client keys regenerated. Lint is clean except in stream A's stub files (`src/lib/player/{data,actions}.ts`: unknown rule `@typescript-eslint/no-unused-vars`).
- `e2e/player-portal-ui.mjs`, run in preview mode at 390x844 in EN and FR as player1@dlang.test: **70 passed, 0 failed**. Screenshots and `results.json` are in `docs/audit/2026-12-20/evidence/player-portal/`. The RSVP was written through the app and checked with a read-only SELECT on 54322.
- Not run: integration mode (`E2E_MOCK=0`). Stream A's loaders were still stubs at `e1c5b4c`, and its migrations are not on 54322. The coordinator's integration run should use `E2E_MOCK=0`.

## Needed from others
1. **Middleware.** Add `"/player/pair"` to `PUBLIC_PREFIXES` in `src/middleware.ts`. Without it, the pairing page redirects signed-out users to `/login`. The e2e run records this as a NOTE.
2. **`scripts/i18n-client-keys.mjs`.** The script skips every directory named `messages`, so route files under `.../messages/` are never scanned. That also affects the parent and coach messages routes. Workaround here: `components/player/message-keys.ts`. Fix: skip only `src/messages`.
3. **Contract requests to stream A.**
   - Add `quietStart` and `quietEnd` to `PlayerAccountState`. The UI falls back to 21:00–07:00 until then.
   - Day-pick camps (`daysCount`) need a day picker. The UI sends no `days` today.
   - `featureEnabled` on the account state must mean "feature AND club switch".
   - A pending or revoked login should either keep `is_player()` true or be routed to `/player/pending`.
4. **Merge.** The coordinator merges the `playerPortal` objects of the 5 catalogs (errors from A, the rest from B) and then regenerates the client keys.

## Production / rollback
- **Production.** No migrations and no environment changes. Do not set `PLAYER_PORTAL_UI_MOCK` in production (it is ignored there anyway).
- **Rollback.** Revert the branch. With the flag off, the player app already behaves as before.
- **Founder.** No action needed for this stream.
