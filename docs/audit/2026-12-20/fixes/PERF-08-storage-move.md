# PERF-08: move production brand images off the staging storage project

Status: PREPARED, NOT RUN. Running any step against production needs explicit founder approval (CLAUDE.md section 11: database changes on production). Owner: devops-sre.

## Problem

Production pages load the club logo / cover (272 KB) from the **staging** Supabase project (`kuuogjlmvxyrsdhrtyxe.supabase.co`). Production `/api/health` reports `storageLinks: foreign_links, count 2`. A staging reset or bucket change would break production branding, and staging receives production visitors' IPs.

## Code change already made (ships with the next deploy, harmless before the move)

- `src/components/layout/tenant-logo.tsx` (new): club logo with explicit `width`/`height`. Storage-hosted raster logos render through `next/image` (resized, AVIF/WebP, `*.supabase.co` is already in `next.config.mjs` `images.remotePatterns`); SVGs and logos on other hosts fall back to a plain `<img>` with the same box.
- `src/components/layout/brand-mark.tsx` (app header / sidebar / login: 36x36, `priority`) and `src/components/site/site-shell.tsx` (website header 160x56 `priority`, footer 192x64 lazy) use it.
- `src/lib/media/optimizable-image.ts`: the host/format check.

## Preconditions

1. Founder approval recorded for "PERF-08 storage move on production".
2. A fresh production backup (Dashboard -> Database -> Backups; PITR window confirmed). Note the timestamp in the change log.
3. You have, from the hosting provider's secret store (never paste into a shell history file, a ticket or git):
   - production project ref `<PROD_REF>` (20 characters) and URL `https://<PROD_REF>.supabase.co`
   - production service-role key
4. The staging project (`kuuogjlmvxyrsdhrtyxe`) still serves the objects (it must not be reset before step 4 is done).

## Steps

### 1. List the foreign links (read-only, production SQL editor)

Paste the whole of `scripts/ops/storage-links.sql` **and** the query below into one SQL editor run (the helper functions live in `pg_temp` and vanish when the session ends):

```sql
select * from pg_temp.foreign_storage_links('<PROD_REF>');
```

Expected: 2 rows (brand logo and cover; tables such as `organizations` / `org_settings` / `media_assets`). Export the `url` column to `urls.txt` (one URL per line) on your machine, outside the repo. If the count is not 2, stop and review each row.

### 2. Dry run the copy (no writes)

```bash
export TARGET_SUPABASE_URL=https://<PROD_REF>.supabase.co
node scripts/ops/copy-storage-objects.mjs urls.txt
```

Each line must read `would copy (...)` or `exists`. `skip (not a public object URL)` means a private/signed URL: copy that object in the dashboard instead (same bucket and path). Any `failed` line: stop.

### 3. Copy

```bash
read -rs TARGET_SERVICE_ROLE_KEY && export TARGET_SERVICE_ROLE_KEY   # paste, not echoed
node scripts/ops/copy-storage-objects.mjs urls.txt --apply
unset TARGET_SERVICE_ROLE_KEY
```

Expected summary: `{"copied":2,...,"failed":0}`. The script never overwrites an existing target object. Re-run the dry run: every line must now say `exists`. Open each target URL in a browser to confirm the image.

### 4. Rewrite the links (production SQL editor, one run with the file)

```sql
-- shows what would change, writes nothing
select * from pg_temp.rewrite_storage_host('kuuogjlmvxyrsdhrtyxe', '<PROD_REF>', dry_run => true);
```

Check the tables / row counts match step 1, then in a new run (paste the file again):

```sql
select * from pg_temp.rewrite_storage_host('kuuogjlmvxyrsdhrtyxe', '<PROD_REF>', dry_run => false);
select * from pg_temp.foreign_storage_links('<PROD_REF>');   -- must return 0 rows
```

### 5. Verify

- `curl -s https://app.dlangbasketball.ch/api/health` -> `storageLinks` is `ok` (no `foreign_links`).
- Load `/`, `/login`, `/join` in a private window with DevTools -> Network: no request to `kuuogjlmvxyrsdhrtyxe.supabase.co`; the logo request is `/_next/image?url=...&w=...` and is <= 30 KB.
- Tenant pages are cached per request only; if a CDN cache is in front, purge it.

## Rollback

- Links: `select * from pg_temp.rewrite_storage_host('<PROD_REF>', 'kuuogjlmvxyrsdhrtyxe', dry_run => false);` (staging objects are untouched by this procedure, so the old URLs keep working), or restore from the backup taken in precondition 2.
- Copied objects can stay; they are only referenced after step 4.
- Code: revert `tenant-logo.tsx` usage in `brand-mark.tsx` / `site-shell.tsx` (the component falls back to `<img>` for any non-storage host, so it is safe either way).

## After the move

- Do not reset or delete staging storage until production has served the new URLs for a week with `storageLinks: ok`.
- Add `storageLinks != ok` as an alert condition on the health check (OPS monitoring).
