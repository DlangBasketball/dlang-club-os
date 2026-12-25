# Release runbook, 2026-12-22 (database 108400 to 109100, then the app)

Status: **ready, not run.** Nothing in this file has been run on production. Each production step needs the founder's approval first: the database change, the deploy, and any rollback (CLAUDE.md §11).

This is the only runbook for this release. It replaces the per-feature rollout sections in `docs/audit/2026-12-20/fixes/` (`SEC-03-hardening.md`, `PAY-wave1-routing.md`, `SPORT-packs-and-signup-gate.md`). Those files still give the background.

## 0. Scope

Production already has `20250420108300_training_rules_override.sql`, applied 2026-12-21. This release applies these migrations, in this order, in **one** transaction:

| Migration | What it does | Notes |
|---|---|---|
| `20250420108400_capture_prod_drift.sql` | Copies the objects that exist only on production into the repo (SEC-03). | **No-op on production by design.** It creates nothing new there. |
| `20250420108500_entity_payment_routing.sql` | Card and TWINT only for the Sàrl's invoices. Association invoices are QR-bill only. | The app needs `invoice_online_account()`. |
| `20250420108600_sport_packs.sql` | Sport packs: 12 catalogue and selection tables are created later in this list, 10 packs are seeded, and `provision_tenant` gets a 9th argument. | The 8-argument `provision_tenant` is dropped. |
| `20250420108700_signup_gate.sql` | Adds `platform_settings` (signup **closed**) and `platform_leads` ("Book a demo"). | `provision_tenant` refuses with `SIGNUP_CLOSED`. |
| `20250420108800_harden_captured_objects.sql` | Hardens the captured objects. 99 policies move to `TO authenticated`, and anon loses the `my_*_ids()` helpers. | Short locks on about 70 tables. |
| `20250420108900_payment_routing_hardening.sql` | Autopay and checkout follow the entity routing. | Replaces `plans_cron_work` and `autopay_begin_charge`. |
| `20250420109000_signup_leads_hardening.sql` | Demo leads: a shared no-IP bucket, an advisory lock, retention, and the inbox RPCs. | |
| `20250420109100_contact_lead_no_ip_bucket.sql` | Club contact form: a shared no-IP bucket and an advisory lock (SF-1). | |

Production has no `supabase_migrations.schema_migrations` table. Record the applied list in the deploy log instead, as for 108300.

## 1. Before the day

1. **Merge and CI.** `wave1/final` is merged, and CI is green: `npx tsc --noEmit`, `npx vitest run`, `node scripts/i18n-check.mjs --strict`, `npm run lint`, `npm run build` and `scripts/db-test.sh`.
2. **Backup.** Confirm the latest Supabase backup and point-in-time recovery in the dashboard. Note the time just before the apply, so a PITR target is ready if needed.
3. **Environment variables.** Set these on the production deployment **before** the app deploy (section 6). Set names only here; never write values into the repo, tickets or chat.

   | Name | Required | Purpose |
   |---|---|---|
   | `CONTACT_FORM_SECRET` | **yes** | HMAC key for the client IP and for the signed form time on the public forms. Use a new random value (`openssl rand -hex 32`). Without it in production, no IP hash is stored: every club contact request falls into the small shared no-IP bucket, and the demo form refuses. |
   | `PLATFORM_SALES_EMAIL` | optional | The inbox that gets an email for each new "Book a demo" lead. |
   | `PLATFORM_PRIVACY_URL` | optional | The operator's privacy notice, linked from the demo form. |
   | `PUBLIC_SIGNUP_ENABLED` | leave unset, or `false` | Controls only whether the UI shows the signup form. Production keeps signup closed. |

4. **Pick the slot.** Choose a quiet hour on a weekday, for example 22:00-23:00 Europe/Zurich. Avoid evening training (17:00-21:00) and the billing cron (05:00). The dead fortnight (21 Dec-4 Jan) is the quietest time of the year.

## 2. Pre-flight (read-only, production)

Run each query read-only, through the HTTP query runner or `psql`. Stop if any result differs from the expected value.

```sql
-- 2.1 Baseline: 108300 is applied, and this release's objects do not exist yet.
select exists (select 1 from information_schema.columns where table_schema = 'public' and table_name = 'events'
                and column_name = 'rules_override')                as has_108300,                    -- expected true
       to_regclass('public.skill_tags')        is not null         as has_captured_skill_tags,      -- expected true (108400 captured it)
       to_regclass('public.sport_packs')       is null             as no_sport_packs_yet,           -- expected true
       to_regclass('public.platform_settings') is null             as no_platform_settings_yet,     -- expected true
       to_regclass('public.platform_leads')    is null             as no_platform_leads_yet,        -- expected true
       to_regprocedure('public.invoice_online_account(uuid, uuid)') is null as no_routing_rpc_yet;  -- expected true
```

(`has_108300` is a quick sign only. The catalog compare in 2.2 is the authoritative check.)

**2.2 Catalog fingerprint (SEC-03).**
- Run `scripts/ops/schema-catalog.sql` on production.
- Build a local reference database: `testing/supabase_stub.sql`, then every migration up to and including `20250420108400`.
- Diff the two outputs. Expected: **no differences**, except the known Postgres 16/17 parenthesis differences in a few `CHECK` constraints (see `SEC-03-drift.md`).
- If production changed since the 2026-12-22 capture, stop. Re-capture first: regenerate 108400 and re-check the rollback bodies.

```sql
-- 2.3 Functions that this release replaces. The md5 of pg_get_functiondef must equal the
--     body the rollback files restore. Values from Postgres 16 on the repo bodies; the PAY
--     pre-flight (2026-12-22) matched production for billing_entity_snapshot_of.
select p.oid::regprocedure as fn, md5(pg_get_functiondef(p.oid)) as md5
  from pg_proc p
 where p.pronamespace = 'public'::regnamespace
   and p.proname in ('plans_cron_work', 'autopay_begin_charge', 'billing_entity_snapshot_of',
                     'provision_tenant', 'growth_install_default_tags', 'contact_lead_submit')
 order by 1;
-- expected:
--   autopay_begin_charge(uuid,date)                         d822635c858882720c5bffa39241c31c
--   billing_entity_snapshot_of(uuid)                        2a9690c6f543ba89d4a540c07b8020ad
--   contact_lead_submit(uuid,text,...,uuid)                 f6be97884387bba31e35de5b802156ee
--   growth_install_default_tags()                           cc527e2dca58245ea4d0be341d7589bb
--   plans_cron_work(uuid,date)                              839630bd406585a5c582355609b067b8
--   provision_tenant(text,text,text,text,text,text,text,text)  3a0cc459c2ea1b9e6554f381ba02809a   (exactly ONE overload)
```

If an md5 differs:
- Print `pg_get_functiondef` of that function on production and diff it with the repo body.
- A deparse-only difference (whitespace) is fine.
- A real difference means production has its own body. Copy the production body into the matching rollback file (`rollback/20250420108900_rollback.sql` for `plans_cron_work` and `autopay_begin_charge`; `20250420108600_rollback.sql` for `provision_tenant` and `growth_install_default_tags`; `20250420109100_rollback.sql` for `contact_lead_submit`) **before** the apply.

```sql
-- 2.4 The 99-policy check (108800). Must be exactly 99 rows, all in schema public.
--     A row in storage (or any other schema) makes 108800 abort: stop.
select schemaname, count(*) from pg_policies
 where (coalesce(qual, '') || coalesce(with_check, '')) ~ 'my_[a-z_]+_ids\('
   and roles && array['public', 'anon']::name[]
 group by 1;
-- expected: public | 99

-- 2.5 No client calls the two age helpers directly (108800 revokes them from authenticated).
select query, calls from pg_stat_statements
 where query ~ '(player_min_ride_age|player_self_booking_min_age)\(' and query !~* '(create|grant|revoke)';
-- expected: no rows

-- 2.6 The owner of the ride tables bypasses RLS (FORCE RLS on these tables).
select rolname, rolbypassrls from pg_roles
 where rolname = (select pg_get_userbyid(relowner) from pg_class where oid = 'public.ride_passengers'::regclass);
-- expected: postgres | true

-- 2.7 Payment routing facts (PAY wave 1): one Stripe account, held by the Sàrl entity.
select count(*) as online_entities from public.billing_entities where accepts_online_payments;   -- expected 1
select count(*) as orgs from public.organizations;                                               -- expected 1 (dlang)

-- 2.8 No long transaction that would hold locks during the apply.
select pid, state, now() - xact_start as xact_age, left(query, 80) as query
  from pg_stat_activity
 where datname = current_database() and xact_start is not null and now() - xact_start > interval '1 minute';
-- expected: no rows (or only your own session)
```

## 3. Dry run (production, rolled back)

The dry run runs all 8 migrations in lexical order inside one `begin; set local lock_timeout = '5s'; ... rollback;`.

**Option A: HTTP query runner.** Send `docs/audit/2026-12-22-release/prod-dryrun.sql` as one request.
- The runner returns only the last result set, so the file ends with a single summary row.
- The numbers survive the rollback because they are kept in session temp sequences, and `setval` is not transactional.
- The runner must not wrap the request in its own transaction. If the summary query fails with `relation ... does not exist`, use option B.

Expected summary:

| Column | Expected | Meaning |
|---|---|---|
| `completed` | 1 | Every migration ran (an error aborts the request instead). |
| `new_tables_before` / `new_tables_after` | 0 / 12 | The sport-pack tables (10) plus `platform_settings` and `platform_leads`. |
| `provision_tenant_overloads` | **1** | 2 would make PostgREST calls ambiguous. |
| `my_ids_policies_public_before` / `_after` | 99 / 0 | 108800 moved the 99 policies to `TO authenticated`. |
| `policies_before` / `policies_after` / `policies_delta` | (production) / (production) / **38** | Locally the counts are 1181 / 1219. Production counts differ, but the delta must be 38. |
| `anon_exec_my_ids_helpers_after` | 0 | anon cannot execute any `my_*_ids()` helper. |
| `sport_packs_after` | 10 | |
| `public_signup_enabled_after` | 0 | Signup stays closed. |
| `new_tables_now` | 0 | After the rollback nothing remains. |

**Option B: psql.** Run the same file: `psql "$PROD_DB_URL" -X -v ON_ERROR_STOP=1 -f docs/audit/2026-12-22-release/prod-dryrun.sql`. For the extra routing checks from PAY wave 1, run this instead:

```sql
begin;
set local lock_timeout = '5s';
set local statement_timeout = '120s';
\i supabase/migrations/20250420108400_capture_prod_drift.sql
\i supabase/migrations/20250420108500_entity_payment_routing.sql
\i supabase/migrations/20250420108600_sport_packs.sql
\i supabase/migrations/20250420108700_signup_gate.sql
\i supabase/migrations/20250420108800_harden_captured_objects.sql
\i supabase/migrations/20250420108900_payment_routing_hardening.sql
\i supabase/migrations/20250420109000_signup_leads_hardening.sql
\i supabase/migrations/20250420109100_contact_lead_no_ip_bucket.sql
-- expected NOTICE during 108800: "SEC-03 hardening: 99 policies scoped to authenticated"
select public.invoice_online_account(i.id, i.org_id) is not null as online, i.activity, count(*)
  from public.invoices i group by 1, 2;                -- expected: club_membership -> false, selection -> true
select jsonb_array_length(public.plans_cron_work(o.id)->'charges') from public.organizations o;   -- expected 0
select o.slug, x.pack_code, x.is_primary from public.org_sport_packs x join public.organizations o on o.id = x.org_id;
                                                       -- expected: dlang | basketball | true
rollback;
select to_regclass('public.sport_packs');              -- expected null: nothing remains
```

To regenerate `prod-dryrun.sql` after a migration changes, concatenate the 8 files in the same order, keeping the header, the temp sequences and the summary of the current file. Re-test it on a throwaway database built up to 108400 (section 9).

## 4. Apply (production, one transaction)

At the quiet hour, with the founder's go:

```sh
psql "$PROD_DB_URL" -X -v ON_ERROR_STOP=1 -1 \
  -c "set local lock_timeout = '5s'" \
  -c "set local statement_timeout = '120s'" \
  -f supabase/migrations/20250420108400_capture_prod_drift.sql \
  -f supabase/migrations/20250420108500_entity_payment_routing.sql \
  -f supabase/migrations/20250420108600_sport_packs.sql \
  -f supabase/migrations/20250420108700_signup_gate.sql \
  -f supabase/migrations/20250420108800_harden_captured_objects.sql \
  -f supabase/migrations/20250420108900_payment_routing_hardening.sql \
  -f supabase/migrations/20250420109000_signup_leads_hardening.sql \
  -f supabase/migrations/20250420109100_contact_lead_no_ip_bucket.sql
```

- `-1` with several `-c`/`-f` options needs psql 15 or later: one `BEGIN` before the first option and one `COMMIT` after the last. In the SQL editor, paste the same content between `begin; set local lock_timeout = '5s'; set local statement_timeout = '120s';` and `commit;`.
- If a lock is not granted within 5 s, or a statement runs longer than 120 s, the whole transaction rolls back and nothing changes. Check 2.8 again, then retry later.
- Locally the whole apply takes about 0.6 s. No large table is rewritten. Index builds are on new or small tables (`contact_leads`, `platform_leads`).
- Write the 8 file names and the time in the deploy log.

## 5. Verify (production, read-only, right after the commit)

```sql
select 'provision_tenant overloads' as check, count(*)::text as value
  from pg_proc where proname = 'provision_tenant' and pronamespace = 'public'::regnamespace           -- 1
union all select 'provision_tenant signature', string_agg(p.oid::regprocedure::text, ', ')
  from pg_proc p where proname = 'provision_tenant' and pronamespace = 'public'::regnamespace         -- (..., text[])
union all select 'my_*_ids helpers executable by anon', count(*)::text from pg_proc p
  where p.pronamespace = 'public'::regnamespace and p.proname ~ '^my_[a-z_]+_ids$'
    and has_function_privilege('anon', p.oid, 'execute')                                             -- 0
union all select 'policies applying my_*_ids to public/anon', count(*)::text from pg_policies
  where (coalesce(qual, '') || coalesce(with_check, '')) ~ 'my_[a-z_]+_ids\('
    and roles && array['public', 'anon']::name[]                                                    -- 0
union all select 'server-only RPCs executable by anon/authenticated', count(*)::text from (values
    ('public.contact_lead_submit(uuid, text, text, text, text, text, boolean, text, text, text, uuid)'),
    ('public.platform_lead_submit(text, text, text, boolean, text, text, text, text, text, text, text, text, text)'),
    ('public.invoice_online_account(uuid, uuid)'),
    ('public.player_min_ride_age(uuid)'),
    ('public.player_self_booking_min_age(uuid)')) f(sig)
  where has_function_privilege('anon', f.sig::regprocedure, 'execute')
     or has_function_privilege('authenticated', f.sig::regprocedure, 'execute')                     -- 0
union all select 'new tables with RLS on', count(*)::text from pg_class
  where relnamespace = 'public'::regnamespace and relrowsecurity and relname = any (array['sport_packs',
    'sport_pack_positions','sport_pack_stats','sport_pack_session_types','sport_pack_rubric_skills',
    'sport_pack_season_phases','sport_pack_events','sport_pack_levels','sport_pack_terms',
    'org_sport_packs','platform_settings','platform_leads']::name[])                                 -- 12
union all select 'sport_packs rows', count(*)::text from public.sport_packs                          -- 10
union all select 'public_signup_enabled()', public.public_signup_enabled()::text                     -- false
union all select 'authenticated can UPDATE platform_leads',
  has_table_privilege('authenticated', 'public.platform_leads', 'update')::text                      -- false
union all select 'anon can SELECT platform_leads',
  has_table_privilege('anon', 'public.platform_leads', 'select')::text                               -- false
union all select 'contact_lead_limits() has the no-IP bucket',
  (public.contact_lead_limits() ? 'no_ip_10min')::text                                               -- true
union all select 'billing entities taking card/TWINT', count(*)::text
  from public.billing_entities where accepts_online_payments;                                        -- 1
```

Then also run these:
- `select o.slug, x.pack_code from public.org_sport_packs x join public.organizations o on o.id = x.org_id;` gives `dlang | basketball`.
- `select public.invoice_online_account(i.id, i.org_id) is not null as online, i.activity, count(*) from public.invoices i group by 1, 2;` gives membership false and Sàrl activities true. These are the same values as the dry run.
- Re-run `scripts/ops/schema-catalog.sql` and keep the output as the new production baseline. Compared with a local database built from every migration up to `20250420109100`, it must show no differences (apart from the known `CHECK` deparse differences).

## 6. Deploy the app (after the database step)

1. Confirm the environment variables in section 1.3 are set on the production deployment.
2. Deploy the `wave1/final` build (the merged commit) to production.
   - The old app still works against the new schema in the minutes between the database step and the deploy. The new objects are additive, and the old `provision_tenant` call with 8 arguments matches the 9-argument function through its default.
3. Watch the error logs for 15 minutes. Look for `invoice_online_account`, `contact_lead_submit`, `provision_tenant` and `RATE_LIMITED`.

## 7. Smoke tests (production, right after the deploy)

Use the founder's own accounts, or clearly marked test data. Do not create real people.

| # | As | Check |
|---|---|---|
| 1 | signed out | The public club pages load: home, programmes, camps and the site pages. No child photo or full name appears without consent. |
| 2 | signed out | `/register` (and one programme's `/register/<slug>`) loads. The form renders, and do not submit it. |
| 3 | signed out | `/join` loads. |
| 4 | signed out | `/signup` shows **"Book a demo"** (not the signup form), with the privacy link. Optional: send one synthetic demo request, check it in `/platform/leads`, then erase it there. |
| 5 | signed out | The club "Contact us" form: one synthetic message arrives in Admin, New contacts. Delete it afterwards. |
| 6 | parent | The children list, the invoices list and one invoice page work. |
| 7 | parent | One **Sàrl** invoice (camp, personal training or EYBL) shows **card and TWINT**. Open Checkout, then cancel without paying. |
| 8 | parent | One **Association** invoice (club membership) shows **QR-bill only**: no card or TWINT button, and the PDF has the Association's QR-bill. |
| 9 | coach | The sessions list and the attendance of one session work. |
| 10 | admin | The dashboard, `/admin/athletes`, `/admin/programs` and `/admin/leads` work. The basketball terminology is unchanged (check fr). |
| 11 | platform admin | `/platform/leads` loads, and the signup switch shows **closed**. |

If 1-3 or 6-9 fail, roll back the app first (section 8.1).

## 8. Rollback

### 8.1 App only (first choice)

Redeploy the previous production build. The database changes are additive, and the previous build works with them:
- signup stays closed at the database level;
- card and TWINT stay limited to Sàrl invoices in the database;
- the contact forms keep working.

### 8.2 Database (only if the database step itself is at fault)

Revert the app to the previous build **in the same window**. The release code calls `invoice_online_account()`, the sport-pack RPCs and the lead RPCs.

Before you run it:
- Export or delete `platform_leads` under the retention rule. It holds the personal data of prospects, and the 108700 rollback **drops** the table.
- Know what the rollback reopens. Without 108700, `provision_tenant` has no signup gate. Use 8.1 if that matters.

All rollback files are transaction-free. They are combined into one transaction with `psql -1`, **newest first**:

```sh
R=docs/audit/2026-12-20/fixes/rollback
psql "$PROD_DB_URL" -X -v ON_ERROR_STOP=1 -1 \
  -c "set local lock_timeout = '5s'" \
  -c "set local statement_timeout = '120s'" \
  -f $R/20250420109100_rollback.sql \
  -f $R/20250420109000_rollback.sql \
  -f $R/20250420108900_rollback.sql \
  -f $R/20250420108800_rollback.sql \
  -f $R/20250420108700_rollback.sql \
  -f $R/20250420108600_rollback.sql \
  -f $R/20250420108500_rollback.sql \
  -f $R/20250420108400_rollback.sql
```

| File | Restores |
|---|---|
| `20250420109100_rollback.sql` | The 100700 `contact_lead_limits` and `contact_lead_submit`. Drops `idx_contact_leads_noip`. |
| `20250420109000_rollback.sql` | The 108700 `platform_lead_*` functions and the 108600 sport-pack RPCs. Puts back the `platform_leads_update` policy and the UPDATE grant. Drops the inbox RPCs, the triggers, the 2 indexes and the `closed_at` / `anonymised_at` columns. |
| `20250420108900_rollback.sql` | The 108500 bodies of the 3 routing functions, and the 101000 bodies of `plans_cron_work` and `autopay_begin_charge`. |
| `20250420108800_rollback.sql` | The exact 108400 capture: grants, the 99 policies back to `TO public`, the restrictive policies and audit triggers dropped, 3 function bodies, and anon EXECUTE on the helpers. |
| `20250420108700_rollback.sql` | The 108600 `provision_tenant` (no gate). Drops `platform_leads`, `platform_settings` and their functions. |
| `20250420108600_rollback.sql` | The 108100 8-argument `provision_tenant`, with its grants and comment, and the 108400 `growth_install_default_tags`. Drops the sport-pack RPCs and tables. |
| `20250420108500_rollback.sql` | The production `billing_entity_snapshot_of`. Drops the routing triggers and functions. |
| `20250420108400_rollback.sql` | **No-op.** 108400 only captures production, so nothing is dropped. |

A partial rollback is always a **suffix** of this list: from 109100 down to the migration you want to undo. Each file assumes that the newer ones were rolled back first.

Data notes:
- `PAYMENT_ENTITY_MISMATCH` review flags and audit rows written while the release was live stay.
- Leads that were already erased or anonymised stay erased.

## 9. Evidence (local, Postgres 16, throwaway `zzF*` databases, all dropped)

- **Full suite:** `PGPASSWORD=postgres PGHOST=localhost PGUSER=postgres DB_TEST_PREFIX=zzF bash scripts/db-test.sh` gives **87 suites, 7,095 assertions and 120 migrations, all passing**. This includes the new `tests/db/contact_lead_no_ip_bucket.sql` (34 assertions). The migrations also apply to an empty database.
- **Combined rollback.** All migrations up to 109100 were applied, then the 8 rollback files with `psql -1` in the order of section 8.2, exit code 0. Compared with a database built up to 108400 (that is, 108300 plus 108400):
  - the catalog fingerprint (`scripts/ops/schema-catalog.sql`, 10,998 rows) has **0 differences**;
  - so do function and table ACLs, `FORCE RLS` flags, function comments and the md5 of every `pg_get_functiondef`.
- **Per step.** After each single rollback file (109100, then 109000, down to 108500), the same fingerprint and ACLs equal a database built up to the previous migration: **0 differences at each of the 7 steps**.
- **Re-apply.** On the rolled-back database, the section 4 apply command gave exit code 0. The result equals a fresh build up to 109100 (0 differences).
- **Apply on the production-shaped base.** The section 4 command on a database at 108400 gave exit code 0 in about 0.6 s, and the section 5 queries returned the expected values. The local database has no billing entity, so that row was 0.
- **Dry run.** `prod-dryrun.sql` was sent as **one simple-query message** (like the HTTP runner) and through `psql -f`. Both returned the summary row `1, 0, 12, 1, 99, 0, 1181, 1219, 38, 0, 10, 0, 0`. The catalog fingerprint before and after is identical (nothing remained).
