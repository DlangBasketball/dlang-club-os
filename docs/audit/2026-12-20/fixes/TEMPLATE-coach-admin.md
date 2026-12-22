# TEMPLATE: athletic template on the coach and admin apps

Date: 2026-12-22. Branch `wave1/tpl`. Status: proposed. Needs founder review.

This follows `TEMPLATE-redesign.md`, which put the athletic template on the parent and player apps. This pass covers the coach app (mobile first, used one-handed on court) and the admin app.

It is a visual and layout pass only:
- No data-layer or server-action changes.
- `src/lib/sportsops/actions.ts`, migrations and the public pages were not touched.
- New styles use theme tokens only, no hex.

## Shell

`src/components/layout/app-shell.tsx`:
- `BottomShell` (coach, parent, player) now always has `.app-athletic`.
- `SidebarShell` (admin, finance) has `.app-athletic .app-athletic-dense`.
- `.app-athletic-dense` only makes card titles a bit smaller (1.125rem), so dense admin tables and forms keep their rhythm. The table heads stay in small UI caps.
- Every shared `Card`, `DataTable` and `FinTable` in admin and coach now takes the section-card radius and a condensed uppercase title.

## New components and classes

| File | What |
|---|---|
| `src/components/athletic/command-centre.tsx` | `CommandCentre`, `CommandCentreSkeleton`, `KpiTile`. A SectionCard of big condensed KPI tiles. |
| `src/components/athletic/player-tile.tsx` | `PlayerTile`, `PlayerTileGrid`. Photo or initials (through `Avatar`, which falls back when the signed URL fails), a faded jersey number, name, position and status chip. |
| `src/components/athletic/team-event-rows.tsx` | `TeamEventRows`. Team `EventItem`s shown as `EventRow` + `DateBadge`, with the RSVP tally, status or result badge, and a clash warning. |
| `src/app/globals.css` | `.kpi-tile*`, `.kpi-meter`, `.player-tile*`, `.mark-btn`, `.save-bar`, `.filter-chip`, `.app-athletic-dense`. |

## Coach

- **Home** (`src/app/(coach)/coach/page.tsx`):
  - The "Today" hero shows the next session with a brand `DateBadge`, the kind pill, the title (team · type), time and venue, the RSVP counts, and a big brand "Take attendance" pill.
  - "Today" and "Next days" are SectionCards of `EventRow`s with a right-side "Calendar" link. Each of today's rows has full-width "Take attendance" / "Lesson plan" pills (they stack under 420px, and each is at least 44px tall).
  - The time clock and notifications are SectionCards.
- **Link change.** For team trainings, games and tournaments, "Take attendance" now opens the team attendance sheet (`/coach/trainings/<eventId>/attendance`), not the RSVP page.
  - The sheet page already handles the cases where the coach has no access ("request access"), a cancelled event, and a final sheet.
  - Meetings and other team events keep "Open" and go to the event page.
  - No data or action code changed.
- **Attendance, programme sessions** (`src/components/attendance/attendance-roster.tsx`):
  - Condensed title with a 44px back button.
  - Player cards in the section-card shape.
  - The status buttons (`.mark-btn`, at least 52px) are a radio group (`role=radio`, `aria-checked`), one tap each.
  - New "Mark N unmarked players present" pill (client state only, saved with the same `saveAttendance` call).
  - **Bug fix:** the sticky save bar used to sit under the fixed bottom nav (it had no z-index and `bottom: 0`). It now sits above the nav (`.save-bar`, `bottom: 4rem + safe area`), with pill Save / Submit buttons and `aria-live` counts.
  - The hard-coded error title "Couldn't open session" is now `attendanceSheet.openError`.
- **Attendance, team sheet:**
  - `session-header.tsx`: condensed title.
  - `status-picker.tsx`: rounded, bold caps buttons (still at least 52px).
  - `attendance-sheet.tsx`: player rows use the card radius and a bold name.
  - The sheet already had a sticky bar above the nav and "Mark all present".
- **Attendance list** (`coach/attendance/page.tsx`): one SectionCard per day. Each session is an `EventRow` (the badge is in brand colour while attendance is not started) with its status badge.
- **Team** (`coach/team/page.tsx`):
  - "Upcoming" uses `TeamEventRows` with a "Calendar" link.
  - The roster is a grid of `PlayerTile`s (3 across on a phone, sorted by jersey number).
  - Photos are signed with the existing `photoUrlsForAthletes`, the same reader the attendance roster uses. Storage RLS limits them to athletes the coach can access, and the tiles show initials otherwise.
  - The old editable table (`RosterManager`) is unchanged, inside a "Edit numbers, positions and status" disclosure. It is hidden when the roster is empty.

## Admin

- **Dashboard** (`admin/dashboard/page.tsx`): the "Club pulse" row is replaced by the **Command centre** SectionCard, which links to Reports. Its tiles:
  - **Revenue:** money received this month, from `loadFacts` + `reconciledEarnings` (the same calculation as FinanceOverview).
  - **Unpaid:** outstanding balances from `balancesFromFacts`, plus the overdue invoice count from `getKpis`.
  - **Registrations:** active registrations on live programmes, from `listPrograms`, plus the number new in 7 days (`getRecentRegistrations(100)`, so it is capped at 100).
  - **Capacity:** places used out of capped places on live programmes, with a meter and the number of full programmes.
  - **Attendance risk:** players with unexcused absences on finalized sheets in the last 14 days, from `getConfirmedNoShows`. **Admin only**: finance does not see attendance, matching the attendance cards.
  - **Athletes:** active athletes, using the tenant's terminology label, and active families, from `getKpis`.

  Notes on the tiles:
  - Money tiles use a compact number with the club currency in the hint. Nothing is hard-coded to CHF.
  - A source that fails shows "—" without breaking the other tiles.
  - The tiles reuse existing data functions only. ClubPulse is no longer rendered. Its "Sponsored" tile is not on the dashboard any more; the Sponsorships page and the selection revenue card still show that figure.
- `AdminQuickTiles` and `WeekStrip` now use `.section-card` / `.section-title`.
- **Lists:**
  - Page titles were already condensed (`PageHeader`).
  - Tables (`DataTable`, `FinTable`) are Cards, so they now have the section-card radius and a condensed title.
  - The filter chips on Players and Invoices use `.filter-chip` (condensed caps pill, filled when `aria-current`).
  - On Invoices, the invoice number and due date no longer wrap onto three lines (`whitespace-nowrap`).

## i18n

New keys in en, fr, de, it and es:
- `coachHome.takeAttendance`
- `coachTeam.manageRoster`
- `attendanceSheet.back`, `attendanceSheet.eyebrow`, `attendanceSheet.allPresent`, `attendanceSheet.openError`
- `commandCentre.*` (title, reports, revenue, revenueHint, unpaid, unpaidHint, registrations, registrationsHint, capacity, capacityHint, capacityNone, attendanceRisk, attendanceRiskHint, familiesHint)

After adding them, I ran `npm run i18n:sync` and `scripts/i18n-client-keys.mjs`. `i18n-check --strict` reports 0 errors and 0 warnings.

## Checks

- `npx tsc --noEmit`: pass.
- `npx vitest run`: 113 files, 1709 tests pass. This includes the new `tests/unit/athletic-coach-admin.test.ts`, which checks:
  - both shells carry `.app-athletic`;
  - the new classes have no hex;
  - the tap-target minimum;
  - the save bar sits above the nav.

  No existing test needed a markup update.
- `npm run lint`: clean.
- `npm run build`: pass.
- Screenshots were taken on `next start -p 3200`, at 390x844 and 1440x900, in dark and light. They are in `docs/audit/2026-12-20/evidence/template-coach-admin/`:
  - `coach-home-*`
  - `coach-attendance-list-*`
  - `coach-team-attendance-*`
  - `coach-team-*`
  - `admin-dashboard-*`
  - `admin-athletes-*`
  - `admin-invoices-*`

**Seed-data limits.** With `coach2@dlang.test`:
- The coach has no programme sessions, so the programme roster sheet (`AttendanceRoster`) could not be photographed. The list shows its empty state.
- Every team the coach leads has an empty roster, so the team page shows "No players on the roster yet" instead of player tiles.
- The team-sheet screenshot shows the "no access" panel for a U12 Boys game that appears on the coach's calendar.

A coach with roster players is needed to photograph the tiles and the status buttons.

## Rollback

- Revert the commit. Or, to roll back in parts:
  - Shell only: restore the `navKey === "parent" || navKey === "player"` condition in `BottomShell`, and drop the classes on `SidebarShell`.
  - Dashboard only: put `<ClubPulse />` back in place of `<CommandCentre />` (`ClubPulse` is still exported from `admin-today.tsx`).
