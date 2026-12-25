# Wave 2: player portal, security review round 2 fixes (pp-sec2)

Branch `wave2/pp-sec2` (based on 262f1af). The full description is in `WAVE2-player-admin.md`, section "Revoke protection, notice lease, 24 h rule (109870)".

## What changed
- **B1** (migration `20250420109870_player_revoke_protection.sql`):
  - The revoker is stored at revoke time and is immutable while the account is revoked.
  - The restore rule reads only the stored values.
  - A re-link of the same athlete carries a protective revoke forward.
  - A guard trigger allows a protective revoke to end only through the sanctioned guardian paths.
  - A guardian's pause on a staff-revoked account becomes the guardian's.
  - Existing revoked rows are backfilled (best effort).
  - The incorrect "unlink + re-link" route in `WAVE2-player-admin.md` is corrected.
- **S1:**
  - The outbox now uses a lease (`notice_claimed_at`). `notice_sent_at` is set only through `player_assisted_notice_settle`, after a complete send.
  - The notice is never sent without a pause link: if a token cannot be issued, nothing is sent and the row is retried.
  - The incorrect cron comment is fixed.
- **S2:** `scripts/e2e/seed-player-portal.sql` has an in-SQL guard (`-v local_ok=1` and a local server). The `.mjs` driver passes `local_ok=1`. It is the only e2e SQL file that writes data.
- **N1:** `GUARDIAN_TOO_NEW`: a guardian must have been in the family for 24 hours. `family_members.created_at` is locked against API writes.
- **N2:** a pending or paused player's own record is not offered as "Myself".

## Tests
- On a database built to 109860, the round-2 PoCs `q1`–`q3` each ended `FINAL status=active`. After applying 109870 they end `revoked`.
- New suite `tests/db/player_revoke_protection.sql`: 104 assertions, PASS.
- 109870 was applied to a database built to 109860 (twice, so it is idempotent). The player suites (`player_portal`, `player_portal_security`, `player_admin_assisted`, `player_revoke_protection`, `player_portal_qa_fixes`) then ran with 0 FAIL.
- The backfill was checked on 109860 data:
  - a guardian revoke whose guardian was later removed becomes a guardian revoke;
  - a staff revoke stays a staff revoke;
  - a contact-link revoke gets the contact hash.
- Rollback then re-apply: green.
- Full `scripts/db-test.sh` (prefix zzS2): 98 suites, 7878 assertions, 132 migrations, green.
- `tsc` and lint are clean. vitest: 2122 passed, including the new `tests/unit/player-assisted-notice.test.ts`. i18n strict: 0/0.
- 109870 was applied to the shared local stack (54322) in one transaction, as the brief allows.

## Production steps (founder approval required)
1. Apply 109870 after 109860, in the same release.
2. Deploy the app: the notice settle RPC is required by the new `jobs.ts`.

## Rollback
`docs/audit/2026-12-20/fixes/rollback/20250420109870_player_revoke_protection_rollback.sql`, run with `psql -1`. It restores the 109800/109840/109860 bodies and drops the guards and helpers. The new columns are kept. Rolling back reopens the round-2 findings.

## Founder / platform decisions
- **Removed revoker:** if the guardian who paused the account is removed from the family, the account stays paused. Nobody can lift it in the app. Resolving it (for example after a court order) needs a platform-level process.
- **Residual risk:** an admin can still create a duplicate athlete record for the same child and set up a new login. The safeguard notice goes to every guardian, including the one who paused, with a pause link, and the action is audit-logged. The database cannot prevent this case.
- **Seed guard:** the local docker stack shows server address `172.18.x.x`, so a loopback-only check would refuse it. The guard also accepts the docker bridge when the synthetic `admin@dlang.test` marker user exists.

## Round 3 (migration `20250420109880_player_revoke_protection_2.sql`)
The round-3 review was NO-GO. Its PoCs were `r2/q5` and `r2/q6`. On 109870:
- q5 re-activated a paused login through a copy of the child: new family, fake backdated "guardian" (the finance user), link the login to the copy, assisted approve. Only the fake guardian was notified.
- q6 let the service role delete a paused account.

On 109880:
- q5 stops at "link P1 to the copy: `RESTORE_REQUIRED`".
- q6 delete gets `RESTORE_REQUIRED`; the account stays revoked.

Both are now tests R6/R7 in `tests/db/player_revoke_protection.sql` (134 assertions). They fail on 109870 and pass on 109880.

### Changes
- **(a) Carry-forward per login.** `player_accounts.revoked_profile_id` records the paused login at revoke time. It survives an unlink, is immutable while the account is revoked, and is cleared on restore. Backfill: the attached login, else the last unlink audit.
  - `player_accounts_sync` is the trigger every link path goes through (admin link, invitation, self-join, pairing). It refuses (`RESTORE_REQUIRED`) to link a login that a guardian or the contact link paused on another athlete. The assisted approve re-checks this.
  - Re-linking the same athlete still carries the revoke forward.
  - Pairing and invites are refused when they redeem or accept, through the same trigger. They are not refused when created.
- **(b) 24-hour rule.** API inserts into `family_members` (authenticated / anon) get `created_at = now()`. A `family_id` change resets it for any role.
- **(c)** `GUARDIAN_IS_STAFF`: staff of the club (admin / finance / coach) are never the confirming guardian. A real parent who is also staff approves in their own parent app.
- **(d)** `DUPLICATE_OF_PAUSED`: the assisted approve refuses when another athlete of the club with the same normalised name and date of birth has a protective revoke. The admin panel flags it and hides the form.
- **S1.**
  - A BEFORE DELETE guard refuses to delete a protective revoke (any role), except in the cascade when the athlete or the club is deleted.
  - TRUNCATE is revoked on the player tables from authenticated, anon and service_role.
- **S2, seed.**
  - The docker-bridge and `admin@dlang.test` branch is removed. The guard now needs `-v local_ok=1` AND a unix-socket or loopback connection.
  - `seed-player-portal.mjs` runs psql through `docker exec <supabase_db_*> psql` (unix socket).
  - Shown:
    - TCP 54322 with `local_ok=1`: refused ("172.18.0.5 is not a local connection");
    - docker exec without `local_ok`: refused;
    - docker exec with `local_ok=1`: passes.
  - The seed's undo now lifts the pause of its own synthetic accounts before deleting them, using the sanctioned flag.
- i18n: `GUARDIAN_IS_STAFF`, `DUPLICATE_OF_PAUSED` and `playerAccess.admin.duplicateOfPaused` in all 5 catalogs.

### Tests
- Full DB suite (zzS2): 98 suites, 7908 assertions, 133 migrations, green.
- tsc and lint are clean. vitest: 2123 passed. i18n strict: 0/0.
- 109880 is idempotent (applied twice).
- Rollback (`rollback/20250420109880_player_revoke_protection_2_rollback.sql`, `psql -1`) followed by re-apply: green.
- 109880 was applied to the shared stack 54322 in one transaction.

### Accepted residual risk (documented, founder decision)
A malicious club admin can still fabricate a whole fake family with a **new** login and a new child record whose name or date of birth differs. The database cannot tell that from a real new family. The mitigations are:
- the audit log (every link, membership, assisted approval);
- the safeguard notice, which goes to every guardian of the athlete record concerned.

A session with direct SQL access to the database (not the API) can set the transaction flags. That is outside the API threat model.

### Production
Apply 109870 and 109880 in order, in the same release as the app.

## Round 4 (migration `20250420109890_player_revoke_protection_3.sql`)
- **Blocker, PoC `r2/q9b`: "unlink first, then pause".** On 109880 the copy ended up active with the paused login. On 109890 the link is refused with `RESTORE_REQUIRED`. Test R8.
  - New column `player_accounts.last_profile_id`: the last login ever linked, never cleared by an unlink.
    - The revoke guard sets it on every write that carries a login. Every link path writes through that guard, `player_accounts_sync` included, which covers the brief's "set it in sync".
    - Backfill: from `profile_id`, else from the latest `player.unlink` audit row.
  - The guard (also for `player_revoke_upgrade`) now records `revoked_profile_id = coalesce(new.revoked_profile_id, old.revoked_profile_id, new.profile_id, old.profile_id, old.last_profile_id)`.
  - `player_profile_paused` also matches `last_profile_id`.
- **Stricter duplicate check.** Names are folded with `player_name_fold`: `translate()`-based accent folding, lower case, trim. I chose this over `unaccent()` so there is no extension dependency, and because `unaccent()` is only STABLE and depends on the schema. A duplicate is either:
  - the same first name, last name and date of birth; or
  - the same last name with a date of birth within ±1 year.
  
  Known false positive, accepted: a sibling close in age (for example a twin) of a paused child cannot be approved by the office. A guardian can still approve in the app.
- **Cross-club.** The paused-login check still applies across clubs (the safe direction). Another club's admin gets only the bare `RESTORE_REQUIRED`, with no club or athlete detail, and reads no row (test N).
- **Checks:**
  - DB suite (zzS2): 98 suites, 7923 assertions, green.
  - `player_revoke_protection.sql`: 149 assertions.
  - tsc and lint clean; vitest 2123 passed; i18n 0/0.
  - Migration idempotent; rollback then re-apply green.
  - Applied to 54322 in one transaction.
