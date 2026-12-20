# Performance and dependency fixes: SEC-05 / OPSX-08, PERF-05, PERF-08 (prep), PERF-01 re-run

Date: 2026-12-20. Owner: devops-sre. Scope: staging/local only; nothing deployed. Production deploy needs founder approval.

## 1. SEC-05 / OPSX-08: dependency vulnerabilities

### Changes
- `next` 15.5.18 -> **15.5.31** (latest 15.x; fixes the critical Server Actions DoS GHSA-m99w-x7hq-7vfj and the custom-server SSRF). `eslint-config-next` -> 15.5.31. No major upgrade.
- `npm audit fix` (no `--force`): qs, semver, brace-expansion (1.1.22), source-map-js, nanoid, zip-stream and others updated in the lockfile.
- `package.json` `overrides` (all within the parents' compatible ranges, or with verified-compatible APIs):
  - `postcss ^8.5.35` (next pins 8.4.31)
  - `sharp ^0.35.6` (next 15.5.31 declares `^0.34.3 || ^0.35.5`)
  - `unzipper ^0.12.5` (Zip Slip fix; exceljs 4.4.0 wants ^0.10). Checked: `Workbook.xlsx.load` (used by `src/lib/import/xlsx.ts`) and the streaming `WorkbookReader` (the only unzipper user) both round-trip a generated workbook.
  - `uuid ^11.1.1` (exceljs only calls `v4`, which uuid 11 still exports for CommonJS).
- `next.config.mjs`: `serverExternalPackages: ["exceljs"]`. unzipper 0.12's optional S3 reader lazily requires `@aws-sdk/client-s3`; bundling exceljs made webpack try to resolve it and failed the build. Node now loads exceljs at runtime (only the lazy branch is never hit).

### `npm audit --omit=dev`
| | critical | high | moderate | total |
|---|---|---|---|---|
| Before | 1 (next) | 8 (sharp, unzipper, zod, postcss, nanoid, brace-expansion, source-map-js, +1) | 8 | 17 |
| After | 0 | 1 (zod) | 5 (exceljs -> archiver -> archiver-utils / zip-stream -> glob 7) | 6 |

Remaining, with reasons:
- **zod** (high, GHSA-mrhx-c7xc-m3w5, memory exhaustion on oversized constrained collections): fixed only in zod 4.6.6; 3.x has no fix. Zod 4 is a major with API changes and 101 source files import zod (many in payment/auth/camp actions another agent is editing right now). Not done here. Mitigation in place: server-action bodies capped at 6 MB (`experimental.serverActions.bodySizeLimit`); Next rejects larger bodies before validation. Follow-up: backend-db-engineer plans the zod 4 migration (`zod/v4` subpath is available in 3.25 for a gradual move). `npm audit --omit=dev --audit-level=high` therefore still exits 1.
- **glob / archiver chain** (moderate): only fix is `exceljs@1.7.0` (a downgrade, breaking). exceljs uses archiver for writing workbooks with fixed internal paths; the glob advisory (absolute `ignore` patterns with braces in cwd) is not reachable. Accepted until exceljs releases a fix.
- Dev-only (not in `--omit=dev`): `vitest` / `tinypool` (critical, needs vitest 5 major; test runner only, never deployed).

## 2. PERF-05: translation catalog in every HTML page

### Design
- `scripts/i18n-client-keys.mjs` (new, `npm run i18n:client-keys`, also runs as `prebuild`): parses `src/**` with the TypeScript compiler, builds the client module graph (`"use client"` files plus everything they import), and per **provider scope** collects catalog keys and key prefixes:
  - client-graph files: every string / template-literal prefix that names a catalog key or subtree (`t("a.b")`, `` t.dynamic(`status.${s}`) ``, key constants in shared lib helpers);
  - other reachable files (server components, server actions, lib): key literals that are *not* the first argument of a translator call, i.e. keys that cross to the client as props, config tables or action results.
  - Scopes = layouts that render a provider: `root` (`src/app/layout.tsx`; everything not below), `admin`, `coach`, `parent`, `player` (route-group layouts), `flows` (`/register`, `/book`, `/waitlist`). Route handlers / API are excluded. Scopes are tied to layouts, never to the request path, so client-side navigation across scopes always re-renders the right provider.
  - Output: `src/lib/i18n/client-keys.generated.ts` (committed). `--check` fails if stale (unit test), `--report` lists fully dynamic translator calls (26, all resolved from literals in client-reachable files).
- `src/lib/i18n/client-catalog.ts` (new): `getClientMessages(scope, locale)` prunes the merged catalog server-side (cached per scope + locale). Runtime kill switch `I18N_CLIENT_FULL_CATALOG=1` (in `.env.example`) restores the full catalog without a rebuild.
- `src/lib/i18n/scoped-provider.tsx` (new): `<ScopedI18nProvider scope>`; wrapped around the `(admin)`, `(coach)`, `(parent)`, `(player)` layouts and new `register/`, `book/`, `waitlist/` layouts.
- `src/app/layout.tsx`: root provider gets `getClientMessages("root", ...)`.
- `src/lib/i18n/server.ts`: `getI18n().messages` (used only by the nested providers in register/book/waitlist pages) is now the `flows` client catalog; `t` still uses the full catalog.
- `src/lib/i18n/client.tsx`: optional `devFallback` (development only, full catalog): a key missing from the allow-list still renders and logs `[i18n] client key not in allow-list: "..."`. Production behaviour of a missing key is unchanged (raw key, as before for any missing key).

Client keys per scope: root 830, flows 1 730, player 620, coach 3 434, parent 4 056, admin 7 876 (of 13 064). French catalog payload: root 36 KB (13 KB gzip) instead of 632 KB (193 KB gzip).

### HTML size, French, local production build (`next start`, same build; "before" = same build with `I18N_CLIENT_FULL_CATALOG=1`, which reproduces the old provider)
| Page | Before raw / gzip | After raw / gzip | Change (gzip) |
|---|---|---|---|
| `/` | 774 KB / 213 KB | 108 KB / 26 KB | -88 % |
| `/login` | 732 KB / 207 KB | 67 KB / 21 KB | -90 % |
| `/join` | 732 KB / 207 KB | 66 KB / 20 KB | -90 % |
| `/parent/home` (parent1) | 791 KB / 215 KB | 337 KB / 91 KB | -58 % |
| `/admin/dashboard` (admin) | 1 203 KB / 250 KB | 946 KB / 186 KB | -26 % |

Production for reference (before, via proxy): `/` 784 KB / 207 KB gzip, `/login` 705 KB / 199 KB, `/join` 705 KB / 199 KB.
Acceptance: login < 60 KB gzip **met** (21 KB). Admin < 80 KB gzip **not met**: the admin scope alone is 121 KB gzip (7 876 keys) plus the dashboard's own RSC data. Follow-up (frontend-engineer): split the admin scope per section layout (finance, people, operations, settings) with the same script, and stream dashboard data with Suspense.

### Behaviour check
French Playwright crawl (iPhone 13, `fr-CH`, synthetic seed users) of 20 pages on the production build, run twice: full catalog vs pruned. Pages: `/`, `/login`, `/join`, `/signup`, `/register/camps`, `/register/camps/basket`, a camp registration page, `/shop`, `/legal/dlang`, `/parent/home|invoices|athletes|camps`, `/coach`, `/coach/attendance`, `/admin` (dashboard), `/admin/invoices|programs|families|settings`.
Result: **0 raw catalog keys** visible (body text + aria-label/placeholder/title), **0 console errors** except one pre-existing 404 sub-resource on `/` (identical in both runs), and the visible text of **all 20 pages identical** between the two runs.
Limits: strings shown only after interaction (validation errors, dialogs) are covered by the static analysis, not by the crawl.

## 3. PERF-08 (prepared, not run)
- Runbook: `docs/audit/2026-12-20/fixes/PERF-08-storage-move.md` (list -> dry-run copy -> copy -> rewrite links -> verify, rollback). Needs founder approval before any production step.
- Code: `src/components/layout/tenant-logo.tsx` (new) renders storage-hosted raster logos with `next/image` and explicit sizes; SVGs / other hosts keep `<img>` with explicit width/height. Used by `brand-mark.tsx` (36x36, priority) and `site-shell.tsx` (header 160x56 priority, footer 192x64 lazy). Host check in `src/lib/media/optimizable-image.ts` (unit-tested). Not exercised visually locally (no logo configured in the local seed).

## 4. PERF-01: Lighthouse mobile (12.8, simulated throttling, 2 runs each, median-ish)
| Page | Before (prod, audit) perf / LCP / TBT | After (local prod build) perf / LCP / TBT |
|---|---|---|
| `/` | 47 / 7.7 s / 1 260 ms | 77 / 5.5-5.6 s / 160-190 ms |
| `/login` | 56 / 7.7 s / 640 ms | 69-73 / 6.2-6.3 s / 230-360 ms |
| `/join` | 57 / 7.5 s / 550 ms | 75-76 / 6.1-6.2 s / 170-190 ms |

FCP 2.6 s -> 1.2 s; a11y 100, BP 96, SEO 100. Caveat: before = production through the agent proxy, after = localhost, so part of the gain is network; the TBT drop and HTML size are the PERF-05 effect. **PERF-01 is still FAILED** (target perf >= 80, LCP <= 2.5 s): the LCP element on all three pages is still the client-only cookie-banner `<p>` (PERF-06, frontend-engineer), plus render-blocking tenant Google Font (PERF-07).

Raw Lighthouse JSON was written to the session scratchpad only (not committed).

## Verification
- `npx tsc --noEmit`: pass (after the concurrent agent's in-progress catalog keys landed).
- `npx vitest run`: 110 files, 1 681 tests pass (incl. new `tests/unit/i18n-client-catalog.test.ts`).
- `npm run build`: pass (Next 15.5.31). `npm run i18n:check`: 0 errors. `next lint` on changed files: clean.
- `scripts/db-test.sh`: not run (no schema change).

## Rollback
1. Dependencies: `git checkout -- package.json package-lock.json && npm ci`, and remove `serverExternalPackages` from `next.config.mjs` (only needed for unzipper 0.12).
2. PERF-05, immediate, no rebuild: set `I18N_CLIENT_FULL_CATALOG=1` in the environment and restart. Full code rollback: revert `src/app/layout.tsx`, the four group layouts, `src/lib/i18n/{client.tsx,server.ts}`, delete `src/app/{register,book,waitlist}/layout.tsx`, `src/lib/i18n/{client-catalog.ts,scoped-provider.tsx,client-keys.generated.ts}`, `scripts/i18n-client-keys.mjs`, the `prebuild` / `i18n:client-keys` scripts and the test.
3. PERF-08 code: revert `brand-mark.tsx` / `site-shell.tsx`; delete `tenant-logo.tsx`, `optimizable-image.ts`.

## Changed files
`package.json`, `package-lock.json`, `next.config.mjs`, `.env.example`, `scripts/i18n-client-keys.mjs` (new), `src/lib/i18n/client-keys.generated.ts` (new, generated), `src/lib/i18n/client-catalog.ts` (new), `src/lib/i18n/scoped-provider.tsx` (new), `src/lib/i18n/client.tsx`, `src/lib/i18n/server.ts`, `src/app/layout.tsx`, `src/app/(admin|coach|parent|player)/layout.tsx`, `src/app/{register,book,waitlist}/layout.tsx` (new), `src/components/layout/tenant-logo.tsx` (new), `src/lib/media/optimizable-image.ts` (new), `src/components/layout/brand-mark.tsx`, `src/components/site/site-shell.tsx`, `tests/unit/i18n-client-catalog.test.ts` (new), `docs/audit/2026-12-20/fixes/PERF-08-storage-move.md` (new).
