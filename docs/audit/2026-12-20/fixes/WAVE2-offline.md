# WAVE2-offline: offline attendance with safe sync (roadmap N20, register PERF-20)

Goal: a coach opens "Today" and takes attendance in under 20 seconds, even in a gym basement with no signal. No mark is ever lost or counted twice.

## What changed

### Server
- **Migration `20250420109400_offline_attendance_sync.sql`** (additive and idempotent):
  - New column `team_attendance_mark_history.client_key uuid`, with a unique partial index `(org_id, client_key)`.
  - `attendance_save` is replaced with the same signature and grants. Each mark can now carry `key` (the tap's idempotency key) and `client_at` (the tap time on the device).
    - A key that was already applied is never applied again, even under a new request id. The current value is returned as a conflict.
    - Last writer wins when the base revision is stale. The tap is applied only if `least(client_at, now()) > marks.updated_at`; otherwise it is a conflict and the server value stays. A device clock set in the future counts as `now()`.
    - Saves without `client_at` keep the old strict revision rule, so the existing callers (member card check-in and others) are unchanged.
    - Tenant and access checks (`ta_event_for_write`), request-id replay and the sheet lock are unchanged.
- **`saveAttendance`** (`src/lib/actions/team-attendance.ts`): passes `key` and `clientAt`, which zod validates. On `SHEET_NOT_FOUND` (a sheet that was marked offline from the read-only preview) it opens the sheet and saves once more with the same request id.
- **`POST /api/attendance/offline-sync`**: used by the queue agent and by the service worker's Background Sync.
  - Same-origin check and session required.
  - Refuses with 409 a queue record that belongs to another user; that record stays on the device.
  - Then calls `saveAttendance`.

### Client
- **Queue** (`src/lib/attendance/offline/queue.ts`): one IndexedDB record per (user, sheet). Each mark holds the athlete id, status, base revision, key and tap time. No names and no notes are stored. The pure merge rules are:
  - applied or no-op: the tap is done;
  - newer tap made while the batch was being sent: kept and rebased;
  - conflict: the server value stands and the tap waits for review (it is never resent on its own);
  - `NOT_AUTHORIZED` or `EVENT_NOT_FOUND`: the marks are dropped and shown as rejected;
  - other refusals: the marks are kept and the record is blocked until the coach opens the sheet.
- **Sheet**:
  - `sheet-state.ts`: each tap gets a key and a time. Drafts move from localStorage to IndexedDB; old localStorage drafts are migrated.
  - `attendance-sheet.tsx`: the rows are memoised (a tap re-renders only its own row). The sheet shows a per-sheet "N marks waiting to sync" / "Synced" chip. Rejected marks are dropped with a notice. The offline copy is refreshed after an online save.
- **Agent and banner** (`src/components/attendance/offline/coach-offline-layer.tsx`, in the coach layout):
  - Shows "Offline, changes will sync" (also when the page is a device copy) and a rejected banner.
  - Syncs on load, on `online`, on visibility change, and on retry with backoff from 2 s to 60 s. It also registers Background Sync.
- **Offline copies** (`snapshot.ts`, `client.ts`, `offline-precache.tsx`):
  - When the coach home loads online, it stores the home and today's and tomorrow's team sheets (at most 12) in the cache `club-app-user-<userId>`. It runs at most every 10 minutes.
  - The server renders these copies in a reduced "snapshot" mode (header `x-club-offline-snapshot: 1`):
    - no notifications and no "needs you" list;
    - the sheet comes from the read-only preview, so **no sheet is created ahead of time**;
    - notes and free-text absence reasons are removed, and illness or injury is shown as "other";
    - only open sheets are stored.
- **Service worker**:
  - Serves those copies only for `/coach` and `/coach/trainings/<uuid>/attendance`, when the network fails or hangs for more than 6 s, and only if the copy is less than 36 h old.
  - Drops the per-user caches on `POST /auth/signout`, when another user signs in, and on every new deployment.
  - Handles the Background Sync tag `club-attendance-sync`.
- **i18n**: 11 new keys `coachOffline.*` in all 5 catalogs. i18n check `--strict` gives 0/0 and the client keys were regenerated.

## Tests
- Unit tests: `tests/unit/offline-attendance-queue.test.ts` (24 tests: queue, merge rules, taps, snapshot sanitising, service worker serve/expiry/logout, serialised functions). `coach-sheet-state.test.ts` and `pwa.test.ts` were updated. `npx vitest run`: see the final report.
- DB test: `tests/db/offline_attendance_sync.sql`, 22 assertions:
  - a key is applied once across 3 sends;
  - unique key per org;
  - last writer wins in both directions, and a future device clock is clamped;
  - the strict rule without `client_at`;
  - a coach without access or removed from the team gets NOT_AUTHORIZED with nothing written;
  - another org gets EVENT_NOT_FOUND and sees no history rows (RLS);
  - re-running the migration is idempotent.
- The existing attendance, member card, family, admin and repair suites still pass (518 assertions).
- E2E: `e2e/offline-attendance.mjs` (Playwright, production build on port 3103, 390x844 mobile, CPU throttled 4x, signed in as derrick@dlang.test). Screenshots and `results.json` are in `docs/audit/2026-12-20/evidence/offline-attendance/`. It covers:
  - online pre-cache;
  - offline reload, open the sheet, mark 12 players;
  - go back online and check the DB rows;
  - repeat the sync twice (same request id, then a new request id with the same keys): still 12 rows and 12 history rows, nothing changed;
  - conflict and last-writer-wins against coach2;
  - access removed: the marks are rejected and nothing is written;
  - logout clears the cache, so offline the sheet is no longer served.
  - Result: 22 of 22 checks pass.
  - **Backend note:** the shared stack on 54322 was down while I was testing, and it does not have this migration. So the E2E ran against my own throwaway DB `zzO_e2e` (all migrations + seeds + synthetic fixtures), with PostgREST and a small password-auth stand-in on 31030/31031. It is not committed; the scripts are in the scratchpad `w2-offline-stack/`.

### Speed (390 px, CPU throttle 4x, 12 players)
| Flow | Home tap to sheet open | Home tap to 12 marks saved | Per-tap reaction (tap to painted frame) |
|---|---|---|---|
| Online | 2.4 s | 5.6 s (all 12 confirmed by the server) | 26–47 ms, median 31 ms |
| Offline | 1.7 s (from the device) | 3.5 s (12 marks in the IndexedDB queue) | 19–49 ms, median 39 ms |
| Back online | sync of 12 queued marks: 0.8 s | | |

These times exclude human think time. Each tap is under 100 ms; before the row memoisation, taps took up to 219 ms.

## Production steps (release runbook)
1. Apply `supabase/migrations/20250420109400_offline_attendance_sync.sql` (additive; it replaces `attendance_save` with the same signature).
2. Deploy the app. The new service worker version drops the old caches on its own.

## Rollback
- App: redeploy the previous build. Old clients ignore `key` and `client_at`.
- DB: re-apply the `attendance_save` definition from `20250420104000_team_attendance.sql`. The column and index can stay.

## Founder / privacy decisions
- Coach devices now store a reduced copy of today's and tomorrow's rosters: names, jersey numbers, photos already shown with media consent, and statuses, for up to 36 h. These copies are removed at logout. Privacy-compliance-officer review is recommended (minors' names on a device). Unsent queue records (ids and statuses only) stay after logout so that nothing is lost; they sync at the same user's next sign-in.
- Last-writer-wins applies to queued taps; the old strict per-revision conflict remains for any save that does not send a tap time.
- Known limits:
  - only team sheets (`/coach/trainings/...`) work offline, not the legacy programme-session roll call;
  - finalising needs a connection.
