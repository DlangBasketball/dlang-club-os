# Branch protection for `main` (OPSX-07)

Goal: nothing reaches `main` unless the CI quality gate is green and a human approved it.
CI is defined in `.github/workflows/ci.yml`. Its required check is called **`quality gate`**. That check is green only when these three jobs pass:

- `lint · typecheck · unit · payments · i18n`
- `DB integration (...)`
- `build`

## Founder action (about 5 minutes, repository admin only)

Do this once after the CI workflow has run at least once on a pull request. GitHub only lists check names it has seen.

1. Open https://github.com/DlangBasketball/dlang-club-os.
2. Go to **Settings** (top tab), then **Branches** (left menu, under "Code and automation").
3. Next to "Branch protection rules", click **Add branch protection rule**. If a rule for `main` already exists, click **Edit** on it.
   - If GitHub shows **Rulesets** instead, use **Add ruleset → New branch ruleset**:
     - Name `main`.
     - Enforcement status **Active**.
     - Target branches: **Add target → Include default branch**.
     - Tick the same options as in steps 5–8 below. "Require status checks to pass" is called **Require status checks to pass** there too. Add the check `quality gate`.
4. **Branch name pattern**: `main`.
5. Tick **Require a pull request before merging**:
   - then tick **Require approvals**, with 1 approval;
   - then tick **Dismiss stale pull request approvals when new commits are pushed**.
6. Tick **Require status checks to pass before merging**:
   - then tick **Require branches to be up to date before merging**;
   - in the search box, type `quality gate` and select it. Optionally also add `secret scan`.
7. Tick **Require conversation resolution before merging**.
8. Tick **Do not allow bypassing the above settings**. This applies the rules to admins too. Leave **Allow force pushes** and **Allow deletions** unticked.
9. Click **Create** (or **Save changes**).

### Check that it works

- Open any pull request. The merge box should list `quality gate` as **Required**.
- While the check is pending or red, the merge button should be disabled.

## What the gate runs (same commands locally)

| Step | Command | Blocking |
|---|---|---|
| Typecheck | `npx tsc --noEmit` | yes |
| Lint | `npm run lint` | yes |
| Unit tests | `npx vitest run` | yes |
| Payments tests | `npm run test:payments` | yes |
| i18n | `node --no-warnings scripts/i18n-check.mjs --strict` | yes |
| DB suite | `bash scripts/db-test.sh` on a `postgres:16` service; `EMPTY_DB_CHECK=strict` | yes |
| Build | `npm run build` with dummy `NEXT_PUBLIC_*` values only; no secrets | yes |
| Dependency audit | `npm audit --omit=dev --audit-level=high` | report only (see below) |
| Secret scan | gitleaks | separate check |
| e2e smoke | Playwright, nightly or manual | no |

Run the DB suite locally with:

```
PGPASSWORD=postgres PGHOST=localhost PGUSER=postgres bash scripts/db-test.sh
```

## Known findings (why the audit is report-only)

- As of 2026-12-22, `npm audit --omit=dev --audit-level=high` reports **1 high**: `zod` < 4.6.6 (GHSA-mrhx-c7xc-m3w5, memory exhaustion on oversized constrained collections).
  - The fix is the zod 4 major upgrade, which is a breaking change across every server-action schema.
  - Mitigation: request bodies are size-limited by Next.js server actions.
  - Owner: backend-db-engineer.
  - When it is fixed, remove `continue-on-error` from the `audit` job and add `audit` to the `needs` list of `quality-gate`.
- The secret scan (`gitleaks/gitleaks-action@v2`) needs a free `GITLEAKS_LICENSE` repository secret when the repository is owned by an organisation.
  - Without that secret the job fails, but it does not block `quality gate`.
  - To get one, register at gitleaks.io. Then add it under **Settings → Secrets and variables → Actions → New repository secret**, named `GITLEAKS_LICENSE`. Never paste the value in chat or issues.
