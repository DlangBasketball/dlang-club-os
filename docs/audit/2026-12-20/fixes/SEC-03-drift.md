# SEC-03: production schema drift captured in the repo (2026-12-22)

Status: **fixed in the repo, not applied to production.** The migration is `supabase/migrations/20250420108400_capture_prod_drift.sql`.

Owner: devops-sre. Reviews: security-reviewer (needed: grants and policies), backend-db-engineer.

## How the drift was measured

1. Production was read only, with read-only SQL through the Management API.
2. A reference database was built locally on Postgres 16: the `testing/supabase_stub.sql` stub, then every repo migration up to `20250420108300`, applied fresh.
3. On both sides the same catalog fingerprint ran. It is now in the repo as `scripts/ops/schema-catalog.sql` and covers schema `public`:
   - tables and views (with their RLS flag);
   - `information_schema.columns` (type, nullability, default);
   - functions (name + identity arguments; `md5(prosrc)`, security definer, result type), excluding extension members;
   - non-internal triggers, policies, indexes, constraints and enum values.
4. Both sides also compared: extensions, sequences, enum / composite / domain types, and views.

## Diff: production vs repo (before this migration)

| Object kind | Only in production | Different definition | Only in repo |
|---|---|---|---|
| Tables | 10 | 0 | 0 |
| Columns | 135 (126 on the new tables + 9 on existing tables) | 0 | 0 |
| Functions | 54 | 4 | 0 |
| Triggers | 15 | 0 | 0 |
| Policies | 28 | 638 | 0 |
| Indexes | 37 (14 back constraints) | 0 | 0 |
| Constraints | 101 | 2 | 0 |
| Views, sequences, enum/composite/domain types | 0 | 0 | 0 |
| Extensions (not in `public`) | `pg_stat_statements`, `supabase_vault`, `uuid-ossp` (Supabase-managed) | – | – |

There is no repo object that production lacks. Every migration up to `108300` is reflected in production.

### Production-only tables

All 10 have `org_id not null` and RLS on.

| Table | Columns | Constraints | Extra indexes | Policies (verbs) | Triggers | `anon` table grant in prod |
|---|---|---|---|---|---|---|
| `attendance_sheet_reminders` | 7 | 5 | 1 | DELETE, INSERT, SELECT, UPDATE (writes `false`) | 0 | no |
| `growth_months` | 23 | 17 | 1 | DELETE, SELECT | 1 | yes |
| `growth_notes` | 6 | 5 | 2 | SELECT | 1 | yes |
| `member_offers` | 25 | 18 | 2 | DELETE, INSERT, SELECT, UPDATE | 2 | no |
| `player_badges` | 7 | 7 | 2 | SELECT | 0 | yes |
| `problem_reports` | 12 | 9 | 3 | DELETE, INSERT, SELECT, UPDATE | 1 | yes |
| `ride_passengers` | 8 | 7 | 3 | SELECT | 2 (incl. audit) | yes |
| `ride_vehicles` | 14 | 11 | 4 | SELECT | 2 (incl. audit) | yes |
| `session_pulses` | 14 | 11 | 3 | DELETE, INSERT, SELECT, UPDATE | 1 | yes |
| `skill_tags` | 10 | 7 | 2 | DELETE, INSERT, SELECT, UPDATE | 1 | yes |

If a verb has no policy, it is denied. Those writes go through the security-definer RPCs (`growth_*`, `ride_*`).

### Production-only columns on existing tables

| Column | Type | Default / null |
|---|---|---|
| `events.rsvp_deadline` | timestamptz | null |
| `events.enable_carpool` | boolean | `true`, not null |
| `events.enable_roll_call` | boolean | `true`, not null |
| `athletes.share_self_eval` | boolean | `true`, not null |
| `billing_entities.accepts_online_payments` | boolean | `true`, not null |
| `program_divisions.genders` | text[] | null; check `program_divisions_genders_chk` |
| `program_packages.division_ids` | uuid[] | null; check `program_packages_division_ids_chk` |
| `programs.billing_activity` | text | null; check `programs_billing_activity_chk` |
| `team_absence_reports.source` | text | `'report'`, not null; check `team_absence_reports_source_chk` |

### Production-only functions (54)

The bodies are captured verbatim with `pg_get_functiondef`, together with their production EXECUTE grants.

- **RLS helpers (memoised):** `my_coach_program_ids`, `my_coach_team_ids`, `my_coached_athlete_ids`, `my_guarded_athlete_ids`, `my_guarded_family_ids`, `my_guardian_program_ids`, `my_guardian_team_ids`, `my_linked_athlete_ids(text)`, `my_readable_event_ids`, `my_viewer_session_ids`.
- **Carpool:** `ride_can_view`, `ride_cancel_vehicle`, `ride_claim_seat`, `ride_event_open`, `ride_game`, `ride_offer`, `ride_on_roster`, `ride_release_seat`, `ride_rsvp_guard`, `ride_rsvp_release`, `ride_set_van`, `player_can_ride_alone`, `player_min_ride_age`.
- **Growth / development:** `growth_age`, `growth_bypass_month`, `growth_install_default_tags`, `growth_is_family_of`, `growth_is_staff_of`, `growth_notes_shared`, `growth_open_month`, `growth_publish`, `growth_save_pulse`, `growth_save_wrapup`, `growth_season`, `growth_set_note_sharing`, `growth_submit_mirror`, `growth_tag_ok`.
- **Other:**
  - `attendance_apply_replies`, `attendance_reply_counts`, `attendance_sheet_reminders_claim`;
  - `billing_entity_set_online_payments`, `game_day`, `gc_hold_hours_for`;
  - `member_offers_check_program`, `program_applications_team_rules`;
  - `player_app_can_pair`, `player_app_unlink`, `player_self_booking_min_age`, `player_self_join`;
  - `selection_division_allows`, `selection_division_fits`, `selection_fitting_division`;
  - `session_context`, `ta_reply_to_absence`.

### Triggers on existing tables

- `event_rsvps.trg_event_rsvps_absence`
- `event_rsvps.trg_event_rsvps_ride_guard`
- `event_rsvps.trg_event_rsvps_ride_release`
- `program_applications.trg_program_applications_team_rules`

The other 11 triggers are on the new tables.

### Definitions production changed (production version captured)

| Object | Production difference |
|---|---|
| `billing_link_activity_trigger()` | For `program_applications`, the billing activity comes from `programs.billing_activity`. |
| `gc_attach(uuid,text,uuid,text)` | The hold uses `gc_hold_hours_for(relation)` instead of `gc_hold_hours()`. |
| `is_player_of_athlete(uuid)` | Wrapped in `coalesce(..., false)`, so it never returns null. |
| `ta_sheet_json(uuid)` | Adds a `reply` (RSVP status) field per roster row. |
| `guardian_consent_requests_relation_chk`, `participant_bookers_relation_chk` | Also allow `relation = 'self'`. |
| 638 policies | Performance rewrite. 541 only wrap helpers as `(select f())` initplans. 97 replace `is_guardian_of_athlete(x)`, `coach_can_access_athlete(x)` and similar with `coalesce(x = any((select my_*_ids())), false)`. Command, roles and permissive flag are unchanged. |

## The migration

The migration is additive and idempotent:

- `add column if not exists`;
- `create or replace function`;
- `create table if not exists`;
- constraints and policies guarded by catalog lookups;
- `create index if not exists`;
- `create or replace trigger`;
- `alter policy` for the 638 rewritten policies.

It uses `set check_function_bodies = off`, the same way `pg_dump` does.

The production source is copied verbatim:

- function bodies from `pg_get_functiondef`;
- constraints from `pg_get_constraintdef`;
- indexes from `pg_get_indexdef`;
- triggers from `pg_get_triggerdef`;
- policies from `pg_policies`.

**Points for the reviewer**

1. **Constraint swap.** The two widened CHECK constraints are dropped and re-added, but only where the definition differs from production. On production this is a no-op. On an older database it widens the allowed values. It is the only `drop` statement in the file, and it never touches data.
2. **Grants follow production exactly.**
   - For each new table and function, privileges production lacks are revoked and the ones it has are granted.
   - `MAINTAIN` (Postgres 17 only; production runs 17, CI runs 16) is left untouched.
   - Production grants `anon` table privileges on 8 of the new tables (full privileges on 6; `SELECT`, `REFERENCES`, `TRIGGER` on `ride_passengers` and `ride_vehicles`), as the last column of the table above shows. RLS denies anon in practice: all their policies are `to authenticated`, or need `current_org_id()`. It is still the same pattern as SEC-02. Follow-up for security-reviewer: revoke `anon` on these tables in a later migration, applied to production with approval. Done in the repo by `20250420108800_harden_captured_objects.sql` (see `SEC-03-hardening.md`).
3. **anon EXECUTE.** The 10 `my_*_ids()` helpers are executable by `anon`, because policies `to public` call them.
   - They were added to the allowlist in `tests/db/rpc_tenant_isolation.sql`.
   - `tests/db/prod_drift_capture.sql` proves that each one returns an empty array for anon.
   - Superseded by `20250420108800`: the 99 policies are now `to authenticated`, anon EXECUTE is revoked and the helpers are off the allowlist.
4. **No audit trigger on `growth_notes`.** It holds free-text coach notes about minors. This is a privacy follow-up for privacy-compliance-officer and backend-db-engineer. It is not changed here, because the repo must equal production. Follow-up done in the repo by `20250420108800` (audit trigger on `growth_notes`, `growth_months`, `session_pulses`, `player_badges` and `problem_reports`).

## Evidence

- Re-run of the catalog diff after applying the migration to the reference database:
  - 0 prod-only objects;
  - 0 repo-only objects;
  - 1 textual difference: `program_divisions_genders_chk`. Postgres 16 and 17 put the parentheses of `a AND b AND c` differently; the meaning is the same.
- A second apply of the migration succeeds and changes nothing. This is asserted in the test.
- `tests/db/prod_drift_capture.sql` (254 assertions) checks:
  - that every captured table, column, function, trigger and policy exists;
  - that RLS is on, with `org_id` not null and indexed;
  - that security-definer functions set `search_path`;
  - the anon behaviour of the RLS helpers;
  - spot checks of the production alignment;
  - cross-tenant denial on `skill_tags`, `problem_reports` and `member_offers`: read, insert, update, delete and move, for club B admin and for anon;
  - idempotency.

  The existing `tests/db/tenant_isolation.sql` also covers all 10 new tables automatically, because they carry `org_id`.
- Full `scripts/db-test.sh` run: 81 suites, 6,564 assertions, 113 migrations, all pass. The migrations also apply to an empty database.

## Production steps (only after the founder says yes)

1. Re-run `scripts/ops/schema-catalog.sql` on production and compare it with the 2026-12-22 capture. If production changed since then, regenerate the migration first.
2. Dry run: `begin; set lock_timeout = '5s'; \i 20250420108400_capture_prod_drift.sql; <catalog fingerprint>; rollback;`. The fingerprint must be identical before and after.
3. On production the apply is expected to be a no-op. Recording it closes the "no migrations ledger" part of SEC-03.

Rollback: none needed. Every statement recreates the definition production already has.

## Still open (SEC-03 acceptance)

- The prod-vs-repo catalog diff is not yet in CI, because it needs read-only production credentials in the CI secret store (a founder decision).
- Production still has no migrations ledger table.
- Manual production DDL is still possible. Policy: all changes go through migrations (`docs/ops/MIGRATIONS.md`).
