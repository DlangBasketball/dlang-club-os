# SEC-03 follow-up: hardening the captured production objects (2026-12-22)

Status: **in the repo, not applied to production.** Migration: `supabase/migrations/20250420108800_harden_captured_objects.sql`. Rollback: `docs/audit/2026-12-20/fixes/rollback/20250420108800_rollback.sql`. Tests: `tests/db/harden_captured_objects.sql`.

Owner: backend-db-engineer. Reviews needed: security-reviewer (grants, policies), privacy-compliance-officer (audit of notes about minors; the open question at the end).

`20250420108400_capture_prod_drift.sql` copied the production-only objects into the repo exactly as they are (see `SEC-03-drift.md`). The security review of that capture found the gaps below. This migration closes them. It is additive and idempotent, and it changes no data.

## What changes

| # | Change | Objects |
|---|---|---|
| 1 | `anon` loses every table privilege. | `growth_months`, `growth_notes`, `player_badges`, `problem_reports`, `session_pulses`, `skill_tags`, `ride_passengers`, `ride_vehicles` (8 tables) |
| 1 | `authenticated` loses `TRUNCATE`, `REFERENCES` and `TRIGGER`. It keeps `SELECT/INSERT/UPDATE/DELETE`, so RLS still decides. | the 8 above plus `attendance_sheet_reminders` and `member_offers` (10 tables) |
| 2 | Restrictive `platform_tenant_isolation` (`org_id = current_org_id()`) and `platform_suspension_guard` (org not suspended). The text is the same as `20250420091700` section 9. | the 10 tables |
| 3 | `audit_trigger()` added. The free text is redacted in the audit copy through `audit_sensitive_columns()`: `growth_notes.note`, `growth_months.glow_text/grow_text`, `session_pulses.quick_cue`, `problem_reports.message/device`. The audit row keeps who, when and which row, and `_changed_sensitive` on updates. | `growth_notes`, `growth_months`, `session_pulses`, `player_badges`, `problem_reports` |
| 4 | `ride_on_roster()` and `growth_notes_shared()` only answer for the caller's org (`org_id = current_org_id()`), unless `is_service_caller()`. The rest of each body is the production body. | 2 functions |
| 4 | `player_min_ride_age(uuid)` and `player_self_booking_min_age(uuid)`: EXECUTE is revoked from `authenticated` (and anon/public). `service_role` keeps it. | 2 functions |
| 5 | EXECUTE is revoked from `anon` and `authenticated` on the trigger functions captured or redefined in 108400. | `member_offers_check_program`, `program_applications_team_rules`, `ride_rsvp_guard`, `ride_rsvp_release`, `ta_reply_to_absence`, `billing_link_activity_trigger` |
| 6 | The 99 policies that call a `my_*_ids()` helper and applied `TO public` now apply `TO authenticated`. Then anon EXECUTE is revoked on the 10 helpers, and they are removed from the anon allowlist in `tests/db/rpc_tenant_isolation.sql`. | 99 policies on 62 tables; 10 helpers |
| 7 | `player_self_join()` allows at most 5 calls per hour per signed-in user. The 6th call raises `RATE_LIMITED` (P0001). | 1 function |

### Notes on the choices

- **Item 4, the two org-setting lookups.** Grep of `src/` and of every migration finds no client caller and no policy. The only callers are security-definer functions: `game_day`, `player_can_ride_alone` (which `ride_claim_seat` calls) and `player_self_join`. A definer function calls them as the owner, so the revoke does not affect those callers. The alternative, `p_org = current_org_id()`, would break `player_self_join`, because a new player has no org yet when the function checks the minimum age. The app code for the growth and carpool features is not in this repo. The pre-flight below therefore checks production for direct RPC calls.
- **Item 6.** `ALTER POLICY name ON table TO authenticated` changes only the roles. USING, WITH CHECK, the command and the permissive flag cannot change.
  - The policy list is explicit in the migration (99 `(table, policy)` pairs).
  - A safety check then aborts the migration if any policy, in **any** schema including `storage`, still applies a `my_*_ids()` helper to `public` or `anon`. Only then is EXECUTE revoked.
  - Every one of the 99 expressions needs `auth.uid()` or `current_org_id()`, so anon could never match a row through them.
- **Item 7, rate limit.** The repo has no generic rate-limit table. The existing pattern (`athlete_link_invitations`, `platform_lead_submit`) counts recent rows of a ledger, so this change does the same.
  - Every successful `player_self_join` call writes one `participant.self_join` row to `audit_logs`. The check counts this user's rows in the same org during the last hour.
  - The count uses the existing `idx_audit_logs_org (org_id, created_at desc)` index, so no new index is built on the hot `audit_logs` table.
  - Limitation 1: a call that fails (for example `ALREADY_IN_CLUB`) rolls back its own transaction, so it cannot be counted inside the database. Probing a club roster through `ALREADY_IN_CLUB` therefore still needs an app-side limit on the server action (frontend-engineer follow-up).
  - Limitation 2: the limit is per org. After the first success the user's profile is bound to the club (`OTHER_CLUB`), so in practice it is per user.
- **`growth_notes` has no `id` column** (its primary key is `month_id`). Its audit rows therefore have `target_id = null`, and `month_id` and `athlete_id` are in `new_data`/`old_data`. The shared `audit_trigger()` is not changed.

## Evidence (local, Postgres 16, throwaway `zzH*` databases, all dropped)

- **Full suite:** `PGPASSWORD=postgres PGHOST=localhost PGUSER=postgres DB_TEST_PREFIX=zzH bash scripts/db-test.sh` gives **84 suites, 6,974 assertions, 117 migrations, all pass**. The migrations also apply to an empty database.
  - The new suite `tests/db/harden_captured_objects.sql` has 289 assertions.
  - `prod_drift_capture.sql` (254), `rpc_tenant_isolation.sql` (70) and `tenant_isolation.sql` (24) also pass.
- **Policy diff (proof of no change for authenticated).** The full `pg_policies` table (`row_to_json`, all schemas) was compared between a database with every migration up to 108700 and the same database plus 108800:
  - 1,200 policies before and 1,220 after;
  - exactly **99 changed**, and for every one of them the only difference is `roles {public}` -> `{authenticated}`;
  - `qual`, `with_check`, `cmd` and `permissive` are byte-identical;
  - 20 added (the restrictive pair on the 10 tables), 0 removed.
- **Anon behaviour diff.** `select count(*)` as anon was run on every public table and view, before and after:
  - The only new refusals are the 8 tables in item 1 ("permission denied for table").
  - 9 tables that used to fail with "permission denied for function <helper>" now return 0 rows, because those policies no longer apply to anon.
  - No anon read reaches a `my_*_ids()` helper.
- **Idempotency.** The migration was applied twice. The second apply changes no policy, function body, function or table ACL, or trigger. This is asserted in the suite (section I).
- **Dry run.** `begin; set local lock_timeout = '5s'; \i 108800; rollback;` leaves the catalog fingerprint unchanged. The commit run takes about 0.2 s locally.
- **Rollback.** All migrations, then the rollback file in one transaction. The fingerprint (policies with roles and expressions, function bodies and sorted ACLs, table ACLs, triggers) is **identical** to the database before 108800: 3,689 objects, 0 differences.
- **App checks.** `npx tsc --noEmit` passes. `npx vitest run` gives 117 files and 1,762 tests, all passing.

Test changes in existing suites:

- `tests/db/rpc_tenant_isolation.sql`: the 10 `my_*_ids` helpers are no longer on the anon allowlist. The allowlist check now fails if anon regains EXECUTE on them.
- `tests/db/prod_drift_capture.sql`:
  - The anon check on the helpers accepts "permission denied for function", because anon still gets nothing.
  - The re-apply check ignores the three functions that 108800 redefines on purpose: `ride_on_roster`, `growth_notes_shared` and `player_self_join`.

## Production rollout (only after the founder says yes)

1. **Pre-flight, read only:**
   - Confirm that the 108400 capture still matches production. Re-run `scripts/ops/schema-catalog.sql` and compare it with the 2026-12-22 capture.
   - Policies that would break anon. The result must be exactly the 99 policies in the migration list:
     `select schemaname, tablename, policyname, roles from pg_policies where (coalesce(qual,'')||coalesce(with_check,'')) ~ 'my_[a-z_]+_ids\(' and roles && array['public','anon']::name[];`
     A row in `storage` or any other schema means the migration would abort; stop there.
   - Direct client calls of the two age helpers. This query must return no rows:
     `select query, calls from pg_stat_statements where query ~ '(player_min_ride_age|player_self_booking_min_age)\(' and query !~ 'CREATE';`
     `pg_stat_statements` tracks top-level statements, so calls made inside definer functions do not show up.
   - The owner of the ride tables must bypass RLS (`ride_passengers` and `ride_vehicles` use FORCE RLS, and their RPCs write through the owner):
     `select rolname, rolbypassrls from pg_roles where rolname = (select pg_get_userbyid(relowner) from pg_class where oid = 'public.ride_passengers'::regclass);`
     The result must be `true`.
2. **Dry run:** `begin; set local lock_timeout = '5s'; \i supabase/migrations/20250420108800_harden_captured_objects.sql; <catalog fingerprint>; rollback;`
   - Expected: no error.
   - Expected NOTICE: `99 policies scoped to authenticated`.
   - The fingerprint inside the transaction must show only the changes listed above.
3. **Apply in a single transaction**, at a quiet hour (not during evening training or the registration peak):
   ```
   begin;
   set local lock_timeout = '5s';
   set local statement_timeout = '60s';
   \i supabase/migrations/20250420108800_harden_captured_objects.sql
   commit;
   ```
   - `ALTER POLICY`, `CREATE POLICY` and `CREATE TRIGGER` take short `ACCESS EXCLUSIVE` / `SHARE ROW EXCLUSIVE` locks on about 70 tables (the 62 with re-scoped policies plus the 10 captured tables).
   - If a lock is not granted within 5 s, the whole transaction rolls back and nothing changes; retry later.
   - No index is built and no row is rewritten.
4. **Verify:**
   - Re-run the catalog fingerprint.
   - Run the SEC-02 query, `has_function_privilege('anon', ...)` on the 10 helpers, which must be false.
   - Smoke-test as a parent (children list, invoices), a coach (sessions, attendance) and an admin (dashboard), and check the public club pages while signed out.

## Rollback

Run `docs/audit/2026-12-20/fixes/rollback/20250420108800_rollback.sql` in one transaction with `lock_timeout = '5s'`. It restores exactly what 108400 captured:

- **Table grants:** the `grant`/`revoke` lines of 108400 section 3d, verbatim, including anon on the 8 tables and TRUNCATE/REFERENCES/TRIGGER for authenticated.
- **Policies:**
  - the 99 policies go back `TO public` (same list);
  - the 20 restrictive policies are dropped;
  - the 5 audit triggers are dropped.
- **Functions:**
  - the production bodies of `ride_on_roster`, `growth_notes_shared` and `player_self_join`, and the 107900 `audit_sensitive_columns`;
  - EXECUTE back for anon on the 10 helpers, for authenticated on the two age helpers, and for authenticated on `member_offers_check_program()`.

Audit rows written while the hardening was live stay in `audit_logs`. They are redacted and hold no note text.

## Open question for the founder (privacy, with privacy-compliance-officer)

Who may read a coach's private development note about a child (`growth_notes`)? The current production rule (`growth_notes_select` + `growth_notes_shared`) is:

- the club's admins and the athlete's coaches: always;
- the player themself: always;
- the guardians:
  - **always if the player is under 15**;
  - from 15 on, only if `athletes.share_self_eval` is true. **It defaults to true**, and only the player can turn it off (`growth_set_note_sharing`, refused under 15);
- other linked adults (`my_linked_athlete_ids('view')`, for example relatives the parent invited): **never** for notes, but they do see the published monthly review (`growth_months`).

Decisions needed:

1. **Is 15 the right age?** nFADP has no fixed age; capacity of judgement is assessed case by case and usually taken to be about 13-16. GDPR Art. 8 uses 16 by default, and member states may lower it to 13.
2. **Default for 15-17-year-olds:** should guardians see the notes by default (opt-out, today), or only when the player opts in?
3. **Should the club be told when a player stops sharing?** Should the guardian be told?
4. **Linked relatives:** should they see the monthly review but not the notes? That is today's behaviour, and it looks intentional.
5. **Retention:** how long are notes and their (redacted) audit rows kept after the player leaves the club?
6. The age is computed with the database `current_date` (UTC), not the club's time zone. This only matters on the birthday itself; confirm that this is acceptable.

The privacy notice for parents and players should describe the rule that is chosen. Nothing in this migration changes who can read a note.

## Pre-flight run on production, 2026-12-22 (read-only)
- Policies applying `my_*_ids()` to public/anon: **99**, all in schema `public`, none in `storage`. Matches the migration list.
- `pg_stat_statements` for the two age helpers: 4 rows, all of them the original `grant`/`revoke` DDL run by `postgres`. **No client calls.**
- Owner of `ride_passengers`: `postgres`, `rolbypassrls = true`.
Result: pre-flight passed.
