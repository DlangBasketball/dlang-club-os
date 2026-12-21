# TEMPLATE redesign: athletic template on parent and player apps, plus app-wide heading font

Date: 2026-12-21. Status: proposed, not committed. Needs founder review.

## What the founder asked for

The founder sent a parent-screen reference and said "This is the template and the best we like. Fix with this flow on all pages. And fonts for all pages and designs." The screen has five parts, top to bottom:

1. the SHOWING switcher;
2. a red player hero with a round photo, a faded jersey watermark, the eyebrow "TEAM · #9" and the name in big condensed type;
3. a NEXT UP card with a date badge and Going / Can't make it pills;
4. a GAMES card with "Reply" pills;
5. the bottom nav.

## Components (`src/components/athletic/`)

| File | Component | Notes |
|---|---|---|
| `player-hero.tsx` | `PlayerHero` | Brand gradient (`.player-hero`), round photo with a light ring, and a jersey watermark that is left out when there is no number. Shows initials when there is no photo, or when the signed URL fails (through `Avatar`). Optional `href` (stretched link), `compact`, `children` and `actions`. |
| `section-card.tsx` | `SectionCard` | A condensed uppercase title, an optional icon, an optional right-side link or actions, then the children. |
| `date-badge.tsx` | `DateBadge` | Tones `brand` and `muted`. The weekday and day use `Intl` with the club locale and time zone. A screen-reader label gives the full date. |
| `event-row.tsx` | `EventRow`, `EventList` | Badge, title (wraps to two lines), muted meta line, optional right action, and content below. |
| `rsvp-pills.tsx` | `RsvpPills`, `EventReplyRow` | Big Going (success) and Can't make it pills, with a small Maybe below. RSVP behaviour matches `RsvpButtons`: an optimistic choice, the `setRsvp` server action (imported, not changed), a revert on error, then `router.refresh()`. `EventReplyRow` puts a red "Reply" pill on an `EventRow` that opens the pills (`aria-expanded`). |

`home-header.tsx` already existed. Its `NumberTile` is reused unchanged.

## Pages changed

- `src/app/(parent)/parent/home/page.tsx`: full template.
  - The active athlete shows as one hero. In "All" mode every athlete gets a swipeable strip of compact heroes, each linking to `/parent/children/<id>`.
  - Then NEXT UP and GAMES, then balance due as a SectionCard, notification and registration tiles, the install prompt, and the shortcut tiles.
  - The old "My children" list is gone; the heroes replace it.
  - The programme "Upcoming sessions" card now shows only for families with no team, because team events are already in NEXT UP and GAMES.
- `src/components/schedule/next-up-rsvp.tsx` (`NextUpRsvp`): rewritten into the NEXT UP card and the GAMES card.
  - It has a new optional `athleteId` prop for the switcher.
  - It still uses `getChildrenSchedule` and `setRsvp`.
  - **Future events only:** the query is `events.ends_at >= now()`, which is a UTC instant and so time-zone safe. The card also drops anything with `startsAt < now`.
  - NEXT UP is the first scheduled event in the next 14 days, matching the existing "next two weeks" empty text. GAMES lists up to 4 later games and tournaments.
  - Times are shown in the club's time zone (`f.timeZone`).
- `src/app/(player)/player/home/page.tsx`: the same template for the player.
  - The hero comes from `player_me`. The photo is signed with `signAthletePhotos`.
  - NEXT UP and GAMES come from `player_attendance_overview`, future and scheduled only. The player's own RSVPs are read through RLS.
  - Below that: teams as a SectionCard, shortcut tiles, the member card, and the existing upcoming list (which keeps absence reports).
- `src/components/athlete/player-card.tsx` (parent `children/[id]`, admin athlete page, coach view):
  - The hero is now `PlayerHero`, with position, age, family, status and team chips under the name.
  - The cover photo and its editor move below the hero, and show only when there is a cover image or the user can edit it.
  - **Props are unchanged**, so the admin page compiles untouched.
- `src/app/(parent)/parent/schedule/page.tsx`:
  - Events now use `EventRow` + `DateBadge`, and RSVP uses `RsvpPills`.
  - New `?type=game` filter (games and tournaments) with "All events" / "Games only" chips. This is the target of the "All games" link.
- `src/app/(parent)/parent/invoices/page.tsx`: the open and settled lists are now SectionCards with divided rows. Amounts use the condensed number font.
- `src/app/(parent)/parent/refunds/page.tsx`, `src/app/(parent)/parent/programmes/[programId]/page.tsx`: section headings now use `.section-title`.
- **All other parent and player pages** (calendar, messages, documents, bookings, attendance, notifications, account, family, camps, forms, and so on) changed through shared styling, not per-page rewrites:
  - `PageHeader` was already condensed uppercase.
  - Inside the parent and player apps, `AppShell` adds `.app-athletic`. Every shared `Card` / `StatCard` then takes the section-card radius (`--radius-card`), and every `CardTitle` and `h2.font-display` becomes condensed uppercase. To make that targetable, `Card`, `CardHeader`, `CardTitle`, `CardBody`, `CardFooter` and `StatCard` got a `data-slot` attribute. Admin and coach do not get `.app-athletic`.
  - The calendar grid itself (`src/components/calendar/calendar-view.tsx`) is shared with admin and coach and was left as it is.
- `src/components/participants/active-athlete-switcher.tsx`: the "SHOWING" eyebrow, larger bold pill chips, and a filled (text-colour) selected chip.
- `src/components/layout/app-shell.tsx`: the bottom-nav labels (and More) use `.nav-label`, which is condensed uppercase. The nav items themselves are unchanged.

## Font tokens (`src/app/globals.css`, `src/lib/tenant/theme.ts`)

- `--font-athletic`: Barlow Condensed (next/font `--font-condensed`), then Arial Narrow, then the UI font.
- `--font-heading`: **now `var(--font-athletic)`** (it used to be `var(--font-ui)`), with `--heading-weight: 800` and `--heading-tracking: 0.005em`. Everything that reads it follows automatically, in admin, coach, parent and player alike:
  - `h1`–`h4`;
  - Tailwind `font-display`, used by `CardTitle`, `StatCard` numbers, `EmptyState` titles and others.
- Body text stays on `--font-ui` (Geist). Numbers in tables stay on `.tnum` (Geist Mono).
- **Tenant overrides:** when a club sets its own display font (`branding.fonts.display` other than the built-in Fraunces), `brandingToCssVars` now also writes `--font-heading: var(--font-display)` and `--font-athletic: var(--font-display)`. That club's headings use its own font. Covered by `tests/unit/heading-font-tokens.test.ts`.
- **Fraunces:** after this change, no app page uses the Fraunces serif unless a tenant chooses it. Two places still reference `--font-display`, both on purpose:
  - the public club-website template classes (`.site-h`, `.site-prose`), which have their own per-site font picker (`src/lib/site/theme.ts`);
  - the branding editor's font list.
- New tokens and classes:
  - `--radius-card` (22px);
  - `.player-hero*`, `.section-card`, `.section-title`, `.section-link`;
  - `.date-badge*`, `.nav-label`;
  - `.btn-pill-success`, `.btn-pill-danger`, `.btn-pill-sm`;
  - the `.app-athletic [data-slot=…]` rules.

  All of these use CSS variables only. The hero text sits on `--brand-primary-contrast`, so it reads the same in the dark and light themes and for any tenant colour.

## i18n

New keys under `athletic.*` in en, fr, de, it and es: `games.title`, `games.all`, `games.empty`, `reply`, `noReply`, `schedule.gamesOnly`, `schedule.allEvents`. They were merged by a script that re-reads each catalog just before writing it. Then `npm run i18n:sync` and `scripts/i18n-client-keys.mjs` were run.

## Checks

- `npx tsc --noEmit`: pass.
- `node --no-warnings scripts/i18n-check.mjs --strict`: 0 errors, 0 warnings. The client allow-list is up to date.
- `npx vitest run`: 112 files, 1700 tests pass (including the new `heading-font-tokens.test.ts`).
- I did not run `npm run build`, at the coordinator's request.
- Screenshots: `docs/audit/2026-12-20/evidence/template/`, at 390x844 and scale 1, in dark and light. Files: `parent-home-*`, `parent-child-*`, `parent-calendar-*`, `parent-invoices-*`, `parent-schedule-*`, `player-home-*`.

**Known dev-only issue, not caused by this change.** On `next dev`, parent pages sometimes show the route error "Something went wrong", logged as `TypeError: frame.join is not a function`. It also happens on the unchanged HEAD versions of `/parent/home` and `/parent/calendar`.
- The real server error is hidden by a dev-mode error-stack decoding bug, so I could not see what it is.
- The screenshot script reloads until it gets a clean render.
- This should be investigated separately: check `npm run build && npm start`, and the parallel in-progress changes to `src/lib/sportsops/actions.ts`.

## Rollback

All changes are additive or confined to the listed files. Ways to roll back:

- **Everything:** `git checkout --` the modified files listed above, and delete the new files in `src/components/athletic/` (except `home-header.tsx` and `admin-today.tsx`, which already existed) and `tests/unit/heading-font-tokens.test.ts`. Remove the `athletic` block from the five catalogs, then run `npm run i18n:sync` and `npm run i18n:client-keys`.
- **Font only:** in `globals.css`, set `--font-heading: var(--font-ui); --heading-tracking: -0.025em;` again, and drop the `if (k === "display")` block in `src/lib/tenant/theme.ts`.
- **Card restyle on other parent and player pages only:** remove the `.app-athletic` class in `BottomShell` (`app-shell.tsx`). The `data-slot` attributes are harmless on their own.
