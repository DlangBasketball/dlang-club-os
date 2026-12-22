# Lighthouse CI (roadmap N18)

Job `lighthouse` in `.github/workflows/ci.yml`, config in `lighthouserc.json`. Added 2026-12-22.

## What it does

1. Builds a throwaway Postgres 16 database with every migration and the synthetic seeds (`scripts/db-test.sh` with `KEEP_DB=1`, one suite).
2. Serves it with PostgREST (`postgrest/postgrest:v12.2.3`) behind `scripts/ops/lh-stack.mjs proxy`, which maps the `/rest/v1` paths that supabase-js uses. `/auth/v1` answers 401, so every page is seen by an anonymous first-time visitor.
3. Signs per-run anon and service-role tokens with a random secret (`lh-stack.mjs keys`). They are useless outside the run. No repository secret is used, and no real data is involved.
4. Runs `next build` against that stack, then `@lhci/cli@0.18.0 autorun` (Lighthouse 13.9, **mobile** preset, simulated slow 4G and 4x CPU). Pages: `/login`, `/join`, `/club`, `/register/camps`. 3 runs per page; the assertions use the median run.
5. Writes a table to the job summary and uploads the reports as the `lighthouse-reports` artifact (14 days). Reports are not uploaded to any public server.

## Budgets

| Assertion | Level | Value | Source |
|---|---|---|---|
| Performance score | warn | >= 85 | Production measured 90/91/94 on 2026-12-22; local medians 91-98 (`docs/audit/2026-12-20/fixes/PERF-wave1.md`) |
| LCP | error | <= 2.5 s | Core Web Vitals "good"; local LCP 0.8-1.3 s |
| CLS | error | <= 0.1 | Core Web Vitals "good"; local CLS 0.000 |
| Script transfer `/login` | error | <= 266 000 B | measured 238 KiB (243 700 B) + about 9 % |
| Script transfer `/join` | error | <= 254 000 B | measured 227 KiB + about 9 % |
| Script transfer `/club` | error | <= 252 000 B | measured 225 KiB + about 9 % |
| Script transfer `/register/camps` | error | <= 228 000 B | measured 203 KiB + about 9 % |

The script sizes are gzip transfer sizes, as Lighthouse reports them in `resource-summary`. They were measured on a local production build on 2026-12-22.

## Report-only until 2026-12-29

The job has `continue-on-error: true` and is **not** in the `quality gate` needs, so a red Lighthouse run never blocks a merge. CI runners are shared machines and TBT, and so the score, varies by about ±10 points between runs. The first week is for collecting the spread.

To make it blocking after the first week (devops-sre, with founder approval for the branch-protection change):

1. Check the job summaries of the week. Every page's median must pass every budget.
2. In `ci.yml`, remove `continue-on-error: true` from `lighthouse`, add `lighthouse` to `quality-gate.needs`, and add `test "${{ needs.lighthouse.result }}" = success`.
3. When X09 lands, raise the performance score assertion to `error` at `0.9` (roadmap N18).

## Run it locally

```
PGPASSWORD=postgres PGHOST=localhost PGUSER=postgres DB_TEST_PREFIX=zzLH KEEP_DB=1 EMPTY_DB_CHECK=off bash scripts/db-test.sh tests/db/tenant_isolation.sql
eval "$(node scripts/ops/lh-stack.mjs keys | sed 's/^/export /')"
PGRST_DB_URI=postgres://postgres:postgres@localhost:5432/<the zzLH_..._tpl db> PGRST_DB_SCHEMAS=public PGRST_DB_ANON_ROLE=anon \
  PGRST_JWT_SECRET=$LH_JWT_SECRET PGRST_SERVER_PORT=54406 postgrest &
node scripts/ops/lh-stack.mjs proxy 54407 54406 &
NEXT_PUBLIC_SUPABASE_URL=http://127.0.0.1:54407 NEXT_PUBLIC_SUPABASE_ANON_KEY=$LH_ANON_KEY SUPABASE_SERVICE_ROLE_KEY=$LH_SERVICE_KEY \
  DEFAULT_ORG_SLUG=dlang NEXT_PUBLIC_DEFAULT_ORG_SLUG=dlang npm run build
# then the same variables + npx @lhci/cli@0.18.0 autorun
```

Drop the `zzLH_*` databases afterwards.

A "returning visitor" (consent cookie already set) must have the cookie in the browser's cookie jar, not only in a request header. Otherwise the client opens the cookie banner after hydration and the banner becomes the LCP element.
