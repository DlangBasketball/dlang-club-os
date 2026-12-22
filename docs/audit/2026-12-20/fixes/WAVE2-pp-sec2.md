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
