# UX fixes - 2026-12-20 (frontend-engineer)

Scope: the defects in `04-ui-ux.md`, plus SCALE-17, the hard-coded CHF in ENG reports, and `/parent/support` from `07-engagement-scalability.md`.
Environment: a staging working tree only. Nothing was committed, pushed or deployed. I did not run `npm run build` (the orchestrator builds).

## Verification (final run)

| Check | Result |
|---|---|
| `npx tsc --noEmit` | 0 errors |
| `npx vitest run` | 107 files, 1651 tests, all passed. New: `global-error-strings`, `theme-contrast-surfaces`, `terminology-locale`, `event-timezone`, `admin-nav` "no duplicate hrefs" |
| `node scripts/i18n-check.mjs --strict` | 0 errors, 0 warnings (5 catalogs) |
| French mobile crawl + axe + overflow on the 34 pages I touched | Run on a dev server at :3100 (iPhone 13, `locale=fr`). Script: `fixes/ux-evidence/check.mjs` and `plan.json`. Results: `ux-evidence/after2.json` and `a4.json` |

### Before / after: French mobile (390 px)

"Before" comes from `evidence/ui/crawl-summary.tsv`, `axe-summary.json` and `mobile-overflow.json`, which were taken on the old :3000 build.

| Page | EN-in-FR before -> after | Unlabelled inputs before -> after | axe colour-contrast nodes before -> after | Width before -> after |
|---|---|---|---|---|
| /admin/dashboard | "Rechercher : Players" + others -> data only (programme names) | 0 -> 0 | 10 -> 0 | 463 -> 390 |
| /admin/memberships | - | 0 -> 0 | - | 782 -> 390 |
| /admin/finance/reports | data only | 0 -> 0 | - | 462 -> 390 |
| /admin/settings, /billing, /privacy | layout subtitle, "Save changes", "Payment instructions" -> 0 | 4 / 4 / 1 -> 0 / 0 / 0 | -> 0 | 390 |
| /admin/credits | Name / Add package / No packages yet -> 0 | 4 -> 0 | -> 0 | 390 |
| /admin/documents | 1 -> 0 | 4 -> 0 | -> 0 | 390 |
| /admin/consents, /invitations, /schedule, /schedule/new, /athletes/new, /families/new | 1-3 each -> 0 | 0 -> 0 | -> 0 | 390 |
| /admin/notifications | 3 -> 1 (stored notification subject, data) | 0 -> 0 | -> 0 | 390 |
| /admin/reports | "Update", 2 hints, CHF hard-coded -> data rows only; money from `f.money` and the invoice currency | 0 -> 0 | -> 0 | 390 |
| /admin/athletes, /admin/programs | "Players" -> data only | 0 -> 0 | 4 -> 0 | 390 |
| /admin/camps | HTTP 404 -> 307 to `/admin/programs?kind=camp` (200) | - | - | 390 |
| /coach | 1 (stored notification body) -> 1 (unchanged, data) | 0 -> 0 | 3 -> 0 | 390 |
| /coach/attendance | - | 0 -> 0 | 2 -> 0 | 390 |
| /coach/carpool | 7 events listed, all of them a soft 404 -> 0 listed, 0 broken | - | - | 390 |
| /parent/home, /athletes, /journey, /account | "Tous les Players / Mes Players" -> "Tous les Joueurs / Mes Joueurs" | 0 -> 0 | 2 -> 0 (home) | 390 |
| /parent/support | 4+ English lines -> 0 | 0 -> 0 | -> 0 | 390 |
| /, /club, /register/camps, /shop, /login, /signup | /signup 2 -> 0 | 0 -> 0 | / 4 -> 0, /club 4 -> 0, /login 1 -> 0 | 390 |
| /admin/does-not-exist | Next.js English 404 -> branded FR 404 with a link to the area home | - | - | 390 |

The axe "serious" violations still present are `label-content-name-mismatch` on the header icon button (1 per page, already there before) and on 6 consent row buttons, plus `definition-list` on /coach in the first run (absent in the re-run, depends on the data shown; not addressed). None of these are colour-contrast. React hydration #418: memberships/new, settings/seasons and parent/journey went from a mismatch to clean. invoices/[id] was clean in dev both times.

## Items

| ID | Status | Change | Main files |
|---|---|---|---|
| UX-06 i18n | DONE (partial scope, see deferred) | Cookie banner, settings layout, ErrorStates, credits, documents, consents, invitations, notifications, reports, schedule, athletes/families new, settings forms/templates/export/staff, team form, parent support/account/privacy/contact, signup. Several hundred keys added in 5 languages | `components/compliance/cookie-consent-banner.tsx`, `admin/settings/layout.tsx`, `components/admin/settings-forms.tsx`, `settings-*.tsx`, `credit-admin.tsx`, `document-manager.tsx`, `consent-manager.tsx`, `notifications-admin-client.tsx`, `app/signup/*`, `parent/support/page.tsx` |
| UX-03/27 | DONE | Branded root `not-found.tsx` plus area 404s (admin, coach, parent, player) with a link to the area home. Root `error.tsx` with retry. `global-error.tsx` has its own html/body and chooses its language from the cookie or the navigator (strings are mirrored in `lib/i18n/global-error-strings.ts`, and a unit test keeps them equal to the catalogs) | `src/app/not-found.tsx`, `error.tsx`, `global-error.tsx`, `components/system/not-found-view.tsx` |
| UX-04 #418 | DONE | (1) The thin-space (U+2009) difference between Node and browser ICU in `formatRange` is removed by normalising it in `lib/format.ts`. (2) Nested `<form>` in PlayerSearch/PayerSearch inside MembershipForm replaced by `role="search"` / group divs; Enter is handled and `reportValidity` is used | `src/lib/format.ts`, `components/player-billing/player-search.tsx` |
| UX-05 overflow | DONE | Absolute `sr-only` spans escaped the scroll boxes, which were not positioned. Added `relative` to the scroll wrappers, and put the chart SR tables inside `.sr-only` | `ui/data-table.tsx`, `finance/fin-table.tsx`, `finance/charts.tsx`, `player-billing/season-memberships.tsx` |
| UX-02 | DONE | `/admin/camps` redirects to the camps filter. The coach carpool list now keeps only events that pass `carpool_can_view` (RLS helper), so no links lead to a 404 | `admin/camps/page.tsx`, `lib/family/data.ts` |
| UX-10/11 contrast | DONE | `ensureContrastOnAll` checks the tenant text tokens against bg, surface and elevated surface. New `--success-contrast` token and `text-on-success` (dark text on green in dark mode: 7.1:1). Used by the attendance roster and the `Button` success variant (was white on #4FAE5F, 2.78:1) | `lib/tenant/theme.ts`, `globals.css`, `tailwind.config.ts`, `ui/button.tsx`, `attendance-roster.tsx` |
| UX-14 labels | DONE on touched screens | `htmlFor`/`useId` on all settings, credit and document fields. `aria-label` on photo, media and staff-role inputs. Unique ids in `ops-form` | `settings-forms.tsx`, `ops-form.tsx`, `person-photo-manager.tsx`, `media-library.tsx` |
| UX-19/20 nav | DONE | Duplicate admin hrefs are dropped (unit test). In the parent bottom bar Invoices moves to slot 4, Family goes into More, and "Help & support" is added. Long labels in the More sheet wrap instead of being truncated | `layout/admin-nav.ts`, `layout/nav-config.ts`, `layout/app-shell.tsx` |
| UX-08 terminology | DONE (interim) | `localizeTerminology()` maps the English preset words (Player, Team, ...) to `termPresets.*` in the user's language. Applied in the root TenantProvider, the main server pages and the dashboard widgets. Custom club words are kept as they are. **Full fix:** per-locale terminology in org settings (backend + ux-designer) | `lib/tenant/terms.ts`, `app/layout.tsx`, `components/dashboard/{shortcuts,kpi-cards,quick-actions}.tsx` |
| SCALE-17 | DONE | The event form builds UTC from the org time zone (`useLocaleContext().timeZone`). The edit and new pages split dates in the org time zone; the fixed CLUB_TZ is no longer used | `components/schedule/event-form.tsx`, admin/coach schedule new/edit pages |
| ENG money/support | DONE | Reports use `f.money(amount, row.currency)` (receivables carry `currency`), with no formatCHF. `/parent/support` is translated and linked from the parent nav | `admin/reports/page.tsx`, `lib/sportsops/reports.ts`, `nav-config.ts` |
| UX-30 | DONE | `defaultOrgSlug()` falls back to `NEXT_PUBLIC_DEFAULT_ORG_SLUG`. `middleware.ts` was left unchanged | `lib/tenant/server.ts` |
| UX-18 light mode | DONE | A `theme` cookie (system/dark/light, 1 year) is read in the root layout. `data-theme` is rendered on the server, so there is no flash. If there is no cookie, the tenant polarity is used (DLang is dark). `brandingForScheme` keeps the tenant brand hues and swaps the surfaces and text, with contrast enforced. For System, a scoped `<style>` with `prefers-color-scheme` is used. The switcher sits in the shell header (next to the language switcher) and there is an Appearance card on the parent account page | `lib/theme/preference.ts`, `lib/tenant/theme.ts`, `app/layout.tsx`, `components/theme/theme-switcher.tsx` |

Theme evidence is in `ux-evidence/parent-home-*.png` (dark, light, system with the OS set to light, system with the OS set to dark, default). Measured: dark bg rgb(10,10,10); light bg rgb(247,247,245) with text rgb(21,21,21); the brand red stays #DA2627 in both. The page body in those shots shows the dev-only issue described below.

## Open / deferred

- **Dev-only render error on `/parent/home`, French only, intermittent (about 1 load in 2 on the dev server).** React dev throws `TypeError: frame.join is not a function` while decoding its own debug info: an element `_debugStack` ("react-stack-top-frame") is serialised as the "object omitted" placeholder string instead of frames. This was traced by temporarily instrumenting `node_modules`; the instrumentation has been reverted. It is not caused by `localizeTerminology` (bisected: it still happens with that change removed). EN and DE never hit it (0 of 10 loads). Production builds do not send this debug info. **The orchestrator must confirm `/parent/home` in French on the production build.** There is also a dev "unique key" warning (BottomShell from ParentGroupLayout); its cause was not found.
- Not yet translated (larger than estimated): `branding-editor.tsx` (~60 strings), signup/plan, signup/complete, onboarding form, platform console, audit page, `settings/payments` (excluded: payment settings), consents/[id], booking actions, activity timeline, medical section, deletion requests, DataTable default `aria-label`.
- Stored notification subjects and bodies are rendered in the language used when they were sent (for example "Open the app to read it."). Owner: backend/i18n (render at read time or store per locale).
- Programme names such as "SPSA Summer Camp 2026 · Week 1" are tenant data, not UI strings.
- Legal page bodies (UX-07): legal-counsel-assistant / privacy-compliance-officer.
- Other screens still use `getTenant().terminology` without `localizeTerminology`. The systemic fix is the per-locale org setting mentioned under UX-08.
- `label-content-name-mismatch` on the header icon button and on the consent row buttons: ux-designer to decide the accessible names.

## Rollback

Every change is source-only. There are no migrations and no environment changes. To roll back, revert the files listed above. The catalog keys are additive (new namespaces), so leaving them in place is harmless.
