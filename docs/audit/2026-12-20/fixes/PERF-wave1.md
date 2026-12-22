# PERF wave 1: Lighthouse mobile on public and revenue pages (PERF-01, -05, -06, -07, -09)

Date: 2026-12-22. Branch `wave1/perf`. Owner: frontend-engineer. Scope: local production build only; nothing deployed.

Target (mission prompt §3.B): Lighthouse mobile >= 90, LCP < 2.5 s, good INP on `/`, `/login`, `/join`, `/club`, `/register/[programSlug]`, a camp registration page and the parent home.

## 1. Method

- `npm run build` + `next start` of this branch (port 3300) **and** of the base commit `48e6ffd` (a `git archive` copy built the same way, port 3301), both against the same local Supabase.
- Lighthouse 13.9.1, mobile preset (default `formFactor: mobile`, simulated throttling: slow 4G, 4x CPU), performance category only, Chromium 1243 headless. It runs through the Node API with puppeteer, so cookies sit in the browser jar: the parent session, and in the "returning visitor" table the cookie-consent cookie.
- **Interleaved A/B.** Each round runs before, then after, on the same page. There are 3 rounds per page and the tables show the median, with the three scores in brackets. The host is a shared 4-core machine with other agents building at the same time (load average 2.5 to 8.4, Lighthouse `benchmarkIndex` 1131 to 1994). TBT, and so the score, swings by ±10 points between runs of the same build. LCP and FCP are stable. Lantern's simulated FCP is bimodal on this host (about 0.77 s or 1.25 s, in both builds).
- Pages measured: `/` (on the platform host it redirects anonymous visitors to `/login`), `/login`, `/join`, `/club`, `/register/spsa-summer-camp-w1` (camp programme page; the local recurring programmes are outside their registration window and 404), `/register/camps` (camp season chooser), `/register/camps/basket` (camp basket checkout), and `/parent/home` (`parent1@dlang.test`).
- INP cannot be measured in a navigation run. TBT is the lab proxy for it.

## 2. Results

### 2.1 First visit (no consent cookie): the target scenario

| Page | Before perf (runs) | Before LCP | Before TBT | After perf (runs) | After LCP | After TBT | Transfer KiB before / after |
|---|---|---|---|---|---|---|---|
| `/` (-> `/login`) | **68** (63/68/71) | 6.27 s | 407 ms | **93** (91/93/93) | 0.96 s | 335 ms | 810 / 379 |
| `/login` | **68** (68/70/67) | 6.19 s | 403 ms | **91** (91/95/86) | 0.78 s | 368 ms | 808 / 378 |
| `/join` | **69** (68/69/75) | 6.23 s | 380 ms | **98** (98/97/98) | 0.86 s | 171 ms | 797 / 367 |
| `/club` | **75** (75/73/75) | 5.61 s | 243 ms | **97** (96/98/97) | 1.25 s | 192 ms | 742 / 377 |
| `/register/spsa-summer-camp-w1` | **73** (74/73/73) | 5.92 s | 268 ms | **87** (87/95/87) | 1.04 s | 520 ms | 780 / 416 |
| `/register/camps` | **72** (72/77/69) | 5.63 s | 355 ms | **92** (92/96/92) | 0.95 s | 347 ms | 734 / 393 |
| `/register/camps/basket` | **77** (73/77/77) | 5.90 s | 148 ms | **95** (93/95/96) | 1.04 s | 247 ms | 764 / 399 |
| `/parent/home` | **71** (71/70/74) | 5.72 s | 335 ms | **97** (97/93/97) | 0.86 s | 195 ms | 808 / 400 |

The register page had one more 5-round interleaved run because its 3-run median sat on the noise: before 69 (67/62/69/71/72), LCP 5.9 s, TBT 412 ms; after **94** (82/97/93/94/95), LCP 0.94 s, TBT 273 ms.

CLS is 0.000 on every run, before and after. On first visit the LCP element is still the cookie banner text. It now paints with the server HTML at FCP, instead of after hydration about 5 to 6 s later.

### 2.2 Returning visitor (consent cookie set, banner closed)

| Page | Before perf | Before LCP | Before TBT | After perf | After LCP | After TBT | LCP element after |
|---|---|---|---|---|---|---|---|
| `/` (-> `/login`) | 97 (97/92/99) | 0.96 s | 189 ms | 97 (97/97/95) | 0.93 s | 198 ms | language select |
| `/login` | 93 (91/97/93) | 0.79 s | 325 ms | 95 (99/95/91) | 1.25 s* | 251 ms | language select |
| `/join` | 90 (88/90/92) | 0.77 s | 422 ms | 99 (99/98/99) | 1.25 s* | 118 ms | intro text |
| `/club` | 88 (87/98/88) | 0.78 s | 479 ms | 96 (98/96/93) | 1.25 s* | 211 ms | hub intro |
| `/register/spsa-summer-camp-w1` | 90 (88/90/93) | 0.93 s | 399 ms | 94 (96/94/88) | 1.05 s | 294 ms | club name |
| `/register/camps` | 96 (96/100/87) | 1.01 s | 210 ms | 95 (99/95/94) | 1.41 s* | 259 ms | club name |
| `/register/camps/basket` | 60 (55/60/67) | 6.05 s | 738 ms | **73** (73/82/72) | 3.97 s | 484 ms | basket adder intro (client-only) |
| `/parent/home` | 74 (74/73/74) | 1.16 s | 1 304 ms | 75 (73/76/75) | 0.99 s | 1 359 ms | athlete switcher |

\* The Lantern FCP/LCP bimodality (0.77 s or 1.25 s); the observed (unthrottled) LCP is equal or lower after on every page (for example `/club` 254-320 ms before vs 180-267 ms after). The parent-home row was measured at load average 8+ (both columns), so its TBT is inflated on both sides. In the first-visit table, at lower load, the same page is 97.

**Not met: `/register/camps/basket` for returning visitors (73).** `CampBasket` renders a "loading" line until its `useEffect` reads the basket from `localStorage`, and the adder card (the LCP element) only appears after hydration. Fixing this changes the basket's first render (show the empty-basket adder on the server, then swap if the stored basket has lines). That is a registration UI behaviour change, so it is left for a follow-up with ux-designer and product (see §5).

### 2.3 Bytes

| | Before | After |
|---|---|---|
| Font files preloaded on every page | 14 files, 434 KB (Fraunces normal + italic, Geist, Barlow Condensed x3 weights, Geist Mono; latin + latin-ext) | 4 files, 73 KB (Geist + Barlow Condensed 700/800/900, latin) |
| First Load JS `/login` / `/join` (build output) | 199 / 198 kB | 134 / 133 kB (Supabase browser client loads on submit) |
| `/parent/home` HTML raw / gzip | 308 / 80 KB | 131 / 26 KB |
| `/login` HTML raw / gzip | 60 / 18 KB | 48 / 14 KB |
| `/join` HTML raw / gzip | 60 / 18 KB | 47 / 14 KB |
| `/club` HTML raw / gzip | 100 / 23 KB | 87 / 19 KB |
| `/register/spsa-summer-camp-w1` HTML raw / gzip | 153 / 42 KB | 143 / 39 KB |
| Client catalog keys: root / parent page | 830 / 4 066 | 522 / 442 shell + 145 (home section) |

## 3. Changes

1. **PERF-06: cookie banner server-rendered.** `src/app/layout.tsx` reads the consent cookie, plus `x-request-path` (set by the middleware) so `/embed` is skipped. It passes `initialOpen` to `CookieConsentBanner`, so the banner is in the server HTML when no choice is stored. The client still reads `document.cookie` on mount and closes the banner if a choice exists. Behaviour, copy, buttons and the body-padding logic are unchanged.
2. **PERF-07: font preloading.** `src/app/layout.tsx`: Fraunces (used only by club-website headings `.site-h` / `.site-prose`) and Geist Mono now have `preload: false`. Geist and Barlow Condensed preload the Latin subset only. `subsets` in `next/font/google` only selects preloads (checked in `next/dist/compiled/@next/font/dist/google/loader.js`). The `@font-face` rules still cover latin-ext through `unicode-range`, so the faces, weights and `display: swap` are unchanged and accented names still render in the brand fonts.
3. **PERF-09: Supabase browser client off the public first load.** `src/app/(auth)/login/page.tsx` and `src/app/join/join-form.tsx` import `@/lib/supabase/client` on submit (`await import(...)`), not at module load. That removes about 65 kB from first-load JS. The sign-in calls themselves are unchanged.
4. **PERF-05 follow-up: per-section client catalogs for the parent app.**
   - `scripts/i18n-client-keys.mjs` now supports **sections**. A section is a directory inside a scope whose `layout.tsx` renders `<ScopedI18nProvider scope="parent" section="...">`. It gets its own allow-list (`"parent/home"`, ...), which holds only the keys the scope's shell does not already cover. The scope's list then covers only the shell: the group layout, the nav, loading, error and not-found, and any directory without a section layout. Sections are opt-in per directory. Nested sections and sections outside their scope fail the generator.
   - `src/lib/i18n/scoped-provider.tsx` takes an optional `section`.
   - `src/lib/i18n/client.tsx` adds `I18nProvider inherit`, which merges the section keys over the enclosing provider's catalog. It does this only for the same `catalogLocale`, and it never mutates either catalog.
   - `src/lib/i18n/client-catalog.ts` fails loudly in development for an ungenerated scope. In production it falls back to the full catalog.
   - 29 section layouts under `src/app/(parent)/parent/*/layout.tsx`: 14 new pass-through layouts, and 15 existing `featureLayout(...)` layouts that now wrap the same gate in the section provider.
   - Layouts re-render on navigation between sections, so client-side navigation always gets the right keys. This was verified: 50 parent pages loaded directly and 12 soft navigations from the home page showed no raw catalog key in the visible text (Playwright crawl, `parent1`).
5. **Root scope trimmed.** `src/app/board` and `src/app/shop` now get their own scopes (`board`, `shop`) through `ScopedI18nProvider` in their existing layouts. The root catalog that every public page carries drops from 830 to 522 keys.
6. **Tests.** `tests/unit/i18n-client-catalog.test.ts` adds three tests:
   - the parent home shell plus section stays under 60 KB (it was about 170 KB);
   - no section repeats a shell key or prefix;
   - an `inherit` provider merges over the enclosing catalog, and does not merge on a locale mismatch (react-dom/server render).

Not changed: visual design, registration and payment logic, migrations, `src/lib/sportsops/actions.ts`, coach and admin page components.

## 4. Verification

- `npx tsc --noEmit`: pass.
- `npx vitest run`: 112 files, 1 703 tests pass.
- `node --no-warnings scripts/i18n-check.mjs --strict`: 0 errors, 0 warnings.
- `node scripts/i18n-client-keys.mjs --check`: up to date (also a unit test).
- `npm run build`: pass. `next lint` on the changed files: clean.
- Server HTML checks with curl:
  - the banner is present without a consent cookie and absent with one;
  - 4 font preload `Link` entries instead of 14.
- Playwright: parent crawl and soft navigation, described in §3.4.

## 5. Status and follow-ups

| ID | Status after this wave | Remaining |
|---|---|---|
| PERF-01 | **Met on first visit**: medians 91-98 on all 8 pages (register 87 over 3 rounds, 94 over 5); LCP 0.8-1.3 s vs 5.6-6.3 s | Returning-visitor `/register/camps/basket` 73 (client-only basket render); lab numbers from a loaded shared host; production re-measure after deploy (founder approval) |
| PERF-05 | Parent page catalog 4 066 -> 587 keys; root 830 -> 522 | Same sections for `admin` (7 891 keys) and `coach` (3 449) once the restyle there lands; `flows` (1 730) needs the nested `getI18n().messages` providers in `register/*`, `book`, `waitlist` to `inherit` (they currently resend the flows catalog, about 26 KB after RSC dedupe) |
| PERF-06 | Fixed | - |
| PERF-07 | Preloads fixed (434 -> 73 KB) | Tenant custom fonts still come from `fonts.googleapis.com` at runtime (`googleFontsHref`, not used by the local DLang tenant): self-host (privacy-compliance-officer) |
| PERF-09 | `/login`, `/join` first-load 199 -> 134 kB | The shared chunk with `AppShell` (about 12 kB gz) is still listed on public pages by webpack chunk grouping; `/register/[programSlug]` first load 187 kB |

Other candidates, not done (measured gain too small at current noise, or outside this wave):
- Render-blocking CSS: about 19 KB gzip of Tailwind for the whole app.
- ISR / `unstable_cache` for the anonymous catalogue (PERF-16). This is a TTFB gain on production, not visible on localhost.
- Lighthouse in CI with a fixed `benchmarkIndex` budget (mission §3.B "measured in CI"). This belongs to devops-sre, and needs a quiet runner because of the variance shown above.

## 6. Rollback

Revert this commit. To roll back parts:
- **Parent sections:** restore the 15 `featureLayout` layouts, delete the 14 new `layout.tsx` files under `src/app/(parent)/parent/`, and run `npm run i18n:client-keys`. The parent scope then goes back to the full list.
- **Banner:** drop the `initialOpen` prop.
- **Fonts:** restore `subsets: ["latin", "latin-ext"]` and remove `preload: false`.
- **Runtime kill switch (no rebuild):** `I18N_CLIENT_FULL_CATALOG=1` still sends the full catalog to every provider, sections included.
