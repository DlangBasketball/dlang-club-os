# WAVE2-perf: Lighthouse CI (N18), npm audit plan, camp basket speed, N02 wiring

Date: 2026-12-22. Branch `wave2/perf`. Owner: devops-sre. Nothing deployed, no migration.

## 1. What changed

| Area | Files |
|---|---|
| Lighthouse CI (N18) | `lighthouserc.json`, `.github/workflows/ci.yml` (new `lighthouse` job, report-only), `scripts/ops/lh-stack.mjs`, `docs/ops/lighthouse-ci.md`, `.gitignore` |
| Camp basket speed | `tailwind.config.ts` (`fade-up` starts at opacity 0.01), `src/components/camps/basket/camp-basket.tsx` (loading placeholder keeps the empty-basket box) |
| N02 error reporting | `src/lib/observability/scrub.ts` (new), `src/lib/observability/sentry-region.ts` (new), `error-reporting.ts`, `index.ts`, `env-check.ts`, `src/app/api/health/route.ts`, `scripts/deploy/check-env.mjs`, `docs/ops/monitoring-setup.md` |
| Tests | `tests/unit/error-reporting-scrub.test.ts` (12), `tests/unit/camp-basket-first-paint.test.ts` (2) |

`package.json` and `package-lock.json` are **not** changed (see §3).

## 2. Camp basket for returning visitors

**Cause.** Measured with the consent cookie in the browser's cookie jar. The LCP element was the "add weeks" intro of the basket adder. It is in the server HTML, but it sits inside the page wrapper's `animate-fade-up`, and that animation starts at `opacity: 0`. Chrome does not count an element with opacity 0 as painted. The next main-thread frame with opacity above 0 came only after hydration had finished. So LCP was about 4 s (simulated), with "element render delay" being the main part of it. This was confirmed in Playwright with 6x CPU throttling: with the animation, LCP was 1.4-1.9 s; without it, or starting at 0.01, LCP equalled FCP (0.6-1.0 s).

**Fix.**
1. `fade-up` now starts at `opacity: 0.01`. It looks the same. It helps every page that uses the class (235 files).
2. Once the text was counted at first paint, a layout shift became visible (CLS 0.072 in 2 of 3 runs): the "Loading…" line was swapped for the larger empty-basket card. The loading state now renders in the same card box, with the empty-basket content invisible and `aria-hidden`, and the loading text on top of it (`role="status"`). The behaviour is the same: loading, then the empty basket or the stored lines. Only the placeholder now has the card frame.

**Numbers.** Local production build (`next build` + `next start -p 3106`), Lighthouse 13.9.1 mobile, Chromium 1243 headless. The data came from my own seeded throwaway database through PostgREST, because the shared Supabase stack was down while I measured. Runs were interleaved before and after on the same port. The host was shared: `benchmarkIndex` 765-1744, load average 5-10.

| `/register/camps/basket`, returning visitor | Perf (runs) | LCP | TBT | CLS |
|---|---|---|---|---|
| Before | median **71** (75/71/67; earlier 61/66/74) | 3.77-4.44 s | 553-1156 ms | 0.000 |
| After (fade fix only) | 77/89/72 | 0.95-1.36 s | 455-1652 ms | **0.072** in 2/3 runs |
| After (both fixes) | median **88** (91/83/80/89/88) | **0.96-1.15 s** | 387-865 ms | **0.000** |

LCP is fixed (about 3.9 s to about 1.0 s) and CLS is 0. The ≥ 90 target was reached in 1 of 5 runs. The remaining gap is TBT (hydration). It follows the host load: the two runs at benchmark 1600+ scored 88-89. Further reduction is the PERF-05 follow-up: the flows client catalog is 79 KB of the 137 KB HTML.

First visit after the change (no regression; the LCP is the cookie banner, at FCP): `/login` 92, `/join` 81, `/club` 85, `/register/camps` 81. LCP 0.87-0.97 s, CLS 0. These were single runs under load; before the change, at a lower benchmark: 71/72/73/80.

## 3. `npm audit` high = 0: not done, plan instead

- The only high is `zod` (GHSA-mrhx-c7xc-m3w5, range `< 4.6.6`). There is **no patched 3.x**: the advisory covers all of 3.x, and 3.25.76 is the last 3.x.
- The `zod/v3` compatibility path is **not a fix**. I compared the 4.6.5 and 4.6.6 tarballs: the patch (`capSize` in `v4/core/schemas`) touches only the v4 core, and `zod/v3` is the old code unchanged. Bumping to 4.6.7 and importing `zod/v3` would silence `npm audit` while keeping the vulnerable behaviour. Rejected.
- Native zod 4 (trial install of 4.6.7, not committed):
  - `tsc`: 70 errors in 24 files (`invalid_type_error`, `z.record` with one argument, `.default()` typing, website block schemas);
  - vitest: 20 failures in 8 files (alumni, athlete-development, coaches, family-features, finance-math, media-covers, messaging, payment-routing);
  - 104 files import zod, with 115 `.uuid()` calls. zod 4's `.uuid()` is strict RFC 4122, so synthetic or seeded ids such as `00000000-0000-0000-0000-000000000001` would be rejected. They need `z.guid()` or a fixture change.
  This is a large migration across validation of money, consent and people flows, so I did **not** do it.
- Exposure today: the advisory is memory exhaustion on oversized `.max()`-constrained arrays, maps and sets, because elements are parsed before the size check. Request bodies are capped (`serverActions.bodySizeLimit: 6mb`; route handlers parse JSON bodies first). Risk: low to medium. The CI audit job stays report-only.
- **Plan (1 sprint, backend-db-engineer with qa-test-engineer):**
  1. Codemod: `invalid_type_error`/`required_error` to `error`; `z.record(v)` to `z.record(z.string(), v)`; `.errors` to `.issues`; `message:` to `error:` (optional, since it is deprecated but works).
  2. Decide `.uuid()` vs `z.guid()`. Production ids come from `gen_random_uuid()` (v4, valid). Seeds and tests use non-RFC ids. Use `z.guid()` in a shared `idSchema` helper.
  3. Check `.default()` and `.catch()` semantics (zod 4 short-circuits on `undefined`) in form schemas, and the error-message mapping (`flatten()` still exists).
  4. Full vitest, db-test, e2e on staging; then drop the report-only flag from the audit job.

## 4. N02 wiring

- **Scrubber** (`scrub.ts`): everything the log redactor masks, plus `Bearer` tokens, Supabase auth cookies, secret URL parameters (`token`, `code`, `signature`, ...), Postgres row echoes (`Key (...)=(...)`, `Failing row contains (...)`), and person-named keys (name, child, guardian, address, birth, health, note, cookie, session, IP) replaced by `[redacted]`. UUIDs are preserved; the log redactor's phone pattern used to mangle them. Applied to the exception, the stack, tags, extra and `user.id`. The user never has an email, name or IP.
- **EU only:** only `*.ingest.de.sentry.io` DSNs are used. Other DSNs are ignored and reported.
- **`/api/health`:** `checks.errorReporting.status` is one of `ok`, `not_configured`, `invalid` or `rejected_non_eu`. The env check and `scripts/deploy/check-env.mjs` warn on a non-EU DSN.
- **Founder steps:** `docs/ops/monitoring-setup.md` (Sentry EU, uptime on `/api/health`, Supabase PITR, with costs).

## 5. Crons (report only, `vercel.json`; times are UTC)

`billing` runs at 05:00 (`maxDuration` 300 s, done by 05:05).
- The only overlap is `messaging` (`*/5`), which also fires at 05:00. That is safe: alerts are claimed before sending, so concurrent runs never send twice. The two compete for the DB only briefly.
- `website` runs at 04:40 with the default duration and ends well before 05:00.
- `family` runs at 05:30, outside billing's 5-minute limit.
- No other job runs between 04:40 and 06:15.
- Note: 05:00 UTC is 06:00 in Zurich in winter and 07:00 in summer.

## 6. Verification

- `npx tsc --noEmit`: pass.
- `npx vitest run`: 123 files, 1 831 tests pass.
- `npm run -s lint`: clean.
- i18n strict: 0/0; client keys up to date.
- `npm run build`: pass.
- `actionlint` 1.7.12 on `ci.yml`: no findings. shellcheck is not installed, so the embedded scripts were checked by reading them.
- The PostgREST + proxy stack used in the CI job was exercised locally (all four pages return 200 with seeded data).
- The CI job itself has not run on GitHub yet (no push).

## 7. Release / rollback / founder

- **Release:** no production step. Merging adds the report-only CI job. The scrubber and EU check take effect on the next deploy; `SENTRY_DSN` is unset in production today, so there is no behaviour change until the founder sets an EU DSN.
- **Main checkout:** this branch ran `npm ci` in its own worktree (`node_modules` is a real directory here). The dependencies are unchanged, so the main checkout does **not** need `npm ci`.
- **Rollback:** revert the commit. Partial rollbacks:
  - fade: set `opacity: "0"` back;
  - placeholder: restore the one-line loading `<p>`;
  - CI: delete the `lighthouse` job.
- **Founder:**
  - the 3 steps in `monitoring-setup.md` (about USD 100-125/month, mostly PITR);
  - approve the zod 4 migration sprint;
  - after 2026-12-29, approve making Lighthouse blocking.
