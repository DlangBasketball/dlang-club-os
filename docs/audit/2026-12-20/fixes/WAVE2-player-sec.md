# Wave 2: player portal, security fixes (pp-sec)

Branch `wave2/pp-sec`. Answers the NO-GO security review of the player portal (PoCs p1 to p9).
Status: tested locally on throwaway databases only. **Not applied anywhere.** Production changes need founder approval.

## What changed

### Migration `20250420109840_player_portal_security.sql` (additive, idempotent)

**B1. Direct writes to `athletes.player_profile_id` (p8, p9)**
- New BEFORE trigger `trg_athletes_player_link_guard` (security invoker). It refuses any change to the column from an API session (`authenticated` / `anon`). Error: `PLAYER_LINK_RPC_ONLY`.
- Inside definer RPCs it allows:
  - writes carrying the transaction-local flag `app.player_link_ok`. `ta_link_player` sets this flag, so every link path is covered (admin link, invitation, self-join, self-link decision, pairing);
  - unlinks;
  - club admins (`athlete_merge`, admin unlink);
  - an adult's own `participant_self_ensure` insert;
  - service role, jobs and migrations.
- The flag check comes after the API-role check, so an API session cannot forge the flag.
- `player_accounts_sync`:
  - an unlink keeps an existing revoke (who and why);
  - a re-link over a protective revoke raises `REVOKED_BY_OTHER` unless a club admin or the guardian who revoked does it;
  - a minor's player login can never be a staff login or a guardian login.
- A revoke now also voids open pairing codes, revokes pending player invitations and drops queued quiet-hour pushes.

**B2. Self branches that bypassed the choke point (p1)**
- `my_athlete_ids` (and through it `my_athletes` and `my_athlete_resolve`), `participant_can_manage` (and through it `participant_sports_profile`, `participant_update_sports` and `participant_update`), and `member_card_courtside` now use `current_player_athlete_id()`, which only returns active accounts.
- Every other `player_profile_id = auth.uid()/v_me` match was reviewed. None of them is a data path:
  - labels in `my_athletes` and `game_day`;
  - the adult-only check in `participant_update`;
  - the id lookups in `participant_self_ensure` and `player_self_join`;
  - `has_player_login` / `player_account_state` (waiting screen, by design).
- No RLS policy uses the pattern.

**Should-fix items**
1. **(p3)** The revoke reason becomes `email_link` (the audit records the family contact and the family id). A typed reason can never take a reserved value. Any revoke except `unlinked` / `expired` / `repaired` blocks every guardian who did not revoke, using the shared `player_revoke_blocks()` in approve, pair, invite and the guardian list. An admin can still restore.
2. **(p2)** A revoke deletes the `self` booker rows. They are re-created on demand by `player_request_prepare` / `player_self_join`. `gc_is_booker` refuses `self` unless the account is active and, when the portal is on, `player_requests_enabled` is on.
3. **(p4)** Guardians read a thread only while the athlete is a minor, in `msg_can_read`, `msg_is_member` (family side) and `msg_conversation_audience`. **Decision:** from the 18th birthday, guardians lose the whole thread (old and new messages) and get no more notifications. The player and staff keep it. `athlete_id` stays set on adult threads, because it binds the player login for membership, audience and block checks. Clearing it would lock the adult out of their own thread.
4. **(p5)** A rerouted invoice gets the family billing e-mail (the contact e-mail, else the primary guardian's) and `payer_address = null` (the PDF then uses the family address). New reroute triggers on `membership_payers` and `booking_order_participants.payer_id`. Nothing charges automatically.
5. **(p6)** An admin approval writes no consent rows; it is recorded in the audit log only. In a VPC club, an admin approval for an under-13 raises `GUARDIAN_REQUIRED`.
6. **(p7)** The window job covers every active, unconfirmed account under the approval age, whatever the method.
7. `approve` tokens can be issued for accounts in their 30-day window and expire with it. Approving such an account sets `approved_at` and records the consent.

**Notes**
- `player_account_revoke_view` returns `NOT_FOUND` for used, expired or superseded links.
- Re-pairing the same managed login signs out its old devices.

### App
- `src/lib/auth/throttle.ts`: new kind `pairing` (40 per IP, 10 per device, per 15 minutes). It is checked in `redeemPairingCode`.
- `src/lib/messaging/notify.ts`: deferred pushes re-check `msg_conversation_audience` (active account, minor or adult, messaging switch) when they are sent.
- `src/components/player-access/token-decision.tsx`: a successful revoke keeps its confirmation on screen instead of refreshing, because a used link no longer resolves.

## Tests
- `tests/db/player_portal_security.sql`: 135 assertions, one transaction per scenario.
  - Before the fix (DB at 109820): 42 FAIL, then it aborts.
  - After the fix: 0 FAIL.
  - Includes cross-tenant cases.
- 109840 applied twice on a DB built to 109820: `player_portal.sql` 197/197, new suite 135/135.
- Full `scripts/db-test.sh` (prefix zzPS): 95 suites, 7643 assertions, all green.
- `tests/unit/player-pairing-throttle.test.ts`. Full vitest run: 2069 passed. `tsc`, lint and strict i18n (0/0) all pass.
- Rollback verified: migration + rollback leaves functions, ACLs, triggers and policies identical to 109820.

## Production steps
Apply 109840 right after 109800/109810/109820, in the same release window, before any club switches the portal on.

## Rollback
`docs/audit/2026-12-20/fixes/rollback/20250420109840_player_portal_security_rollback.sql`. Run it first if the earlier ones are rolled back too.

## Risks / founder actions
- 109840 redefines 21 functions (see the rollback file). If `20250420109830_player_portal_fixes.sql` (QA) changes any of them, 109840 wins. Its edits must be merged into 109840 before release.
- Founder: confirm the adult-thread rule (guardians lose the whole thread at 18).
- Privacy-compliance review: admin approvals without consent rows, and the VPC rule.
