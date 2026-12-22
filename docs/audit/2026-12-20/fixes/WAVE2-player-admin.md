# Wave 2: player portal, admin-assisted set-up and approval (pp-admin)

Founder request (2026-12-22): "admin should be able to add the child if parent has problem adding the child and be able confirm with admin". Branch `wave2/pp-admin` (merged with `claude/ultracode-kfui6x` at e9c8882, including QA's 109830).
Status: tested on throwaway databases. 109860 was applied to the shared local stack (54322) in one transaction, at the coordinator's request, for the integration e2e. **Not applied to production.**

## What changed

### Migration `20250420109860_player_admin_assisted.sql` (additive, idempotent)
- **Admin set-up (no approval given):**
  - `player_invite_create_admin` sends an invite to the child's own e-mail. It refuses guardian or staff addresses, accounts that are already linked, and accounts that need a restore. Limit: 5 per admin per hour.
  - `player_pair_create_admin` creates a pairing code. Same rules as the guardian code: 10 minutes, single use, 5 per hour, and it voids any earlier open code. The code is flagged `created_by_admin`.
  - `player_pair_redeem` is redefined (a copy of 109840, plus the admin branch). An admin code sets no approver and writes no consent row. Under the approval age the account is `pending`, and the guardians get the usual approval request. A minor's login still can never be a staff or guardian login.
- **Assisted approval:** `player_account_assisted_approve(athlete, guardian, channel, confirmed_on, note, confirmed)`.
  - Who: an admin of the athlete's club only. The named person must be a guardian of that athlete. Channel is `in_person`, `phone`, `email` or `paper_form`. The date cannot be in the future (club day) and must be within the last 365 days. The note is optional, up to 300 characters. The tick is mandatory.
  - What it writes:
    - a `consent_acceptances` row: `accepted_by` = the guardian, `recorded_by` = the admin, `source` = paper/email/verbal, dated on the confirmation date;
    - a row in the new table `player_account_assisted_consents`: `method='admin_assisted'`, `guardian_profile_id`, `recorded_by`, `channel`, `confirmed_on`, `consent_version`, `note`. The row is immutable, readable by admins only, and also serves as the **outbox** for the guardians' notice (`notice_sent_at`);
    - an `audit_logs` entry `player.account.assisted_approve` (without the note text).
  - Open approve links are voided.
- **A plain admin approve is refused.** `player_account_approve` now raises `ASSISTED_FORM_REQUIRED` for an admin who is not a guardian. This replaces 109840's "audit only" path, which can no longer be reached.
- **COPPA:** in a club with `org_requires_vpc`, the assisted form for an under-13 raises `GUARDIAN_REQUIRED` ("Only a parent can approve in this club"). CH/EU clubs follow the approval-age setting.
- **Restore rule ("most protective wins"):** a restore needs the assisted form, and who may be named depends on who turned the account off:

  | Turned off by | Guardian who may be named |
  |---|---|
  | A guardian | **only that guardian** (`RESTORE_GUARDIAN_ONLY`) |
  | The family-contact e-mail link (nobody known) | only the guardian whose login e-mail is the family contact address |
  | Staff, an unlink or an expiry | any guardian of the athlete |

  **Superseded by 109870** (section "Revoke protection" below): the revoker is stored at revoke time and the rule reads only the stored values, so removing the guardian from the family or changing the contact e-mail no longer moves the right to restore, and a re-link keeps the revoke.

  Admin pairing or invite over a protective revoke raises `RESTORE_REQUIRED`.
- **Reads:**
  - `player_account_admin_view`: the panel. Names only, no e-mail addresses, never the typed revoke reason.
  - `player_accounts_admin_list(status, search)`: the follow-up list.
  - `player_assisted_notices_due`: service role only; claims each outbox row once.
- New enum value `notification_type 'player_account_assisted'`.

### App
- **Athlete page "Player app" panel** (`src/components/player-access/admin-panel.tsx`, `admin-forms.tsx`). It shows only when the user is an admin and the portal is on (feature + club switch). It shows the status, the login method, approved by/when, the revoke info, the last assisted record and the devices. Actions:
  - invite by e-mail;
  - pairing code + QR (`PairingPanel mode="admin"`, with no consent tick);
  - the assisted approve / **restore** form (QA finding C);
  - pause access;
  - sign out the phones.
- **Follow-up list:** `/admin/settings/player-app/accounts`, filtered by status (pending by default, confirmation window, turned off, active, all) and by name or family. It is linked from the Player app settings and from the panel.
- **Server code:**
  - `src/lib/player/admin.ts`: schemas, mappers and panel rules;
  - `admin-actions.ts`, `admin-data.ts`;
  - `server.ts` `noticeAccountAssisted`;
  - `jobs.ts` `deliverAssistedNotices`, called right after an approval and by the messaging cron.
- **Safeguard notice:** template `player_account_assisted`. Every guardian gets it, in-app and by e-mail, with their own one-click signed-out pause link. The subject contains the club name only.
- **i18n:** `playerAccess.admin.*`, `playerAccess.email.assisted.*` and 7 new `playerPortal.errors.*` in all 5 catalogs. Sync done, strict check 0/0, client keys regenerated.
- **Turning 18:** the founder's rule (guardians lose the coach thread, older messages included) is already the behaviour. It is confirmed by test G.

## Tests
- `tests/db/player_admin_assisted.sql`: 123 assertions.
  - Access: cross-tenant denial; coach, finance, parent and player refused.
  - Guardian must belong to the athlete.
  - Record contents and immutability.
  - Outbox claimed once.
  - Restore rules for all three revoke kinds.
  - US under-13 refused; US 13+ allowed.
  - Admin pairing and invite give no approval.
  - A minor's login is never a staff or guardian login.
  - Plain approve refused.
  - Turning 18.
- `player_portal.sql` and `player_portal_security.sql`: the admin-approve assertions were updated to the new rule.
- Full `scripts/db-test.sh` (prefix zzPD): 97 suites, 7772 assertions, green.
- Re-applying 109860 is a no-op. Migration + rollback gives functions, ACLs, columns, policies and triggers identical to 109840.
- `tests/unit/player-admin-assisted.test.ts`: 26 tests. Full vitest: 2106 passed. `tsc`, lint and i18n strict are clean.
- `e2e/player-admin-assisted.mjs`: 109/109, desktop and 390 px, EN and FR, as admin@dlang.test. It covered the list, set-up, code + QR, form validation, assisted approval, pause and restore. It ran against a throwaway copy of the local stack (own Postgres, PostgREST and GoTrue containers, since removed). Evidence: `docs/audit/2026-12-20/evidence/player-portal/admin-assisted-*`.
- Guardian notices were checked in that copy: one in-app row per guardian. The e-mail was logged as `email-not-configured` locally.

## Production steps (founder approval required)
1. Apply 109860 after 109830 and 109840, in the same release.
2. Deploy the app. The messaging cron delivers the assisted notices.

## Rollback
Run `docs/audit/2026-12-20/fixes/rollback/20250420109860_player_admin_assisted_rollback.sql` first.
- Export `player_account_assisted_consents` before running it.
- The `consent_acceptances` rows stay.
- The enum value stays.

## Risks / founder and privacy actions
- Privacy-compliance review: assisted consent as a lawful record of a guardian's consent; the 365-day limit; who can see the note (admins only).
- Edge case (corrected by 109870): a family-contact revoke where no guardian's login matches the contact address that received the link **cannot be undone by staff**. Unlink + re-link is **not** a route: since 109870 a re-link keeps the revoke. The account stays paused until a guardian whose login is that address is named, or the club resolves it outside the app (see "Revoke protection").
- 109860 redefines `player_pair_redeem` and `player_account_approve`. Any later change to them must start from this version.

## Revoke protection, notice lease, 24 h rule (109870, security review round 2)

Round 2 returned NO-GO (B1: three ways for an admin to override a guardian's pause; S1: the safeguard notice could be lost; S2: the e2e seed had no production guard). Branch `wave2/pp-sec2`. Note: `WAVE2-pp-sec2.md`.

Rule: **most protective wins.** Once a guardian has paused a minor's player account, no staff action re-activates it. Only the guardian who paused it can lift it: from their own parent app (while still a guardian), or through the assisted restore form naming that guardian.

### Migration `20250420109870_player_revoke_protection.sql`
- **Stored revoker.** New columns `player_accounts.revoked_by_guardian` and `revoke_contact_hash` (sha256 of the lower-cased family contact address that received a family-contact link). They are set by a `BEFORE` trigger at revoke time, never by the caller. They cannot change while the account stays revoked (`IMMUTABLE`). `revoked_by` may only go to null, when the profile is deleted.
- **`player_restore_guardian_ok` reads only the stored values:**
  - guardian revoke: only that profile;
  - family-contact link: only a guardian whose login e-mail hashes to the stored address;
  - staff revoke: any guardian.
  
  Current family membership and the current contact address play no part.
- **Re-link carries the revoke forward.** `player_accounts_sync` now keeps the revoke on a re-link of the same athlete, by anyone, admins included. The new login is attached and the status stays `revoked` with the same revoker. Then only the assisted form naming the right guardian restores it.
  - Exception: a link approved by the revoking guardian (their own pairing code or invite) lifts the revoke, as before.
  - Why carry forward rather than refuse with `RESTORE_REQUIRED`: a refusal would leave a staff-revoked, unlinked account with no way back, because the assisted restore needs a login.
- **Guard trigger.** A protective revoke can end only through a sanctioned path, which sets a transaction-local flag for that athlete:
  - the guardian's own approve;
  - their pairing code (same login);
  - the assisted restore after the stored-revoker check;
  - the revoker's own re-link.
  
  Anything else gets `RESTORE_REQUIRED`, including the service role and the dead admin branch of `player_account_approve_core`.
- **Staff cannot pre-empt a guardian.** Suppose staff turns the account off first, then a guardian pauses it (in the app or from the e-mail link). The revoke becomes the guardian's (`player_revoke_upgrade`). Before 109870, the guardian's pause was a no-op, and an admin could then restore by naming the other guardian.
- **Removing the revoking guardian from the family** keeps their revoke, and nobody else can be named. If they become a guardian again, they can lift it. If not, **the account stays paused**. The admin panel says so (`restoreRevokerLeft`). Resolving that case (for example after a court order) needs a platform-level decision; there is no in-app route.
- **N1:** an assisted approval or restore names only a guardian who has been a family member for at least 24 hours (`GUARDIAN_TOO_NEW`; the panel flags `too_new`). `family_members.created_at` cannot be changed through the API.
- **S1, notice lease:**
  - `notice_claimed_at` holds the claim. `player_assisted_notices_due` returns each row with its lease (`claimed_at`).
  - `player_assisted_notice_settle(id, claimed_at, sent)` sets `notice_sent_at` once, and only with the matching lease.
  - The app settles only when every guardian got the notice with their own pause link. All tokens are issued before anything is sent; if one fails, nothing is sent.
  - Otherwise the lease lapses and the row is retried. Back-off: 15 minutes, then as long as the row has waited. The row is given up after 14 days and the panel keeps showing it as queued.
  - A row whose account is no longer active is settled without a notice (nothing to pause).
  - The record trigger allows only `notice_claimed_at` (while unsent) and one `notice_sent_at`.
- `guardian_player_accounts.can_reapprove` no longer says "yes" to an admin who is also a guardian.
- **Backfill (best effort, from current data).** It runs on existing revoked rows:
  - unlink, expiry or re-pair: not protective;
  - `email_link` with no person: guardian revoke, hashed from the contact address **as it is now** (the address at revoke time was never stored);
  - known revoker: a guardian revoke unless they are staff of the club and not a guardian of the athlete today;
  - revoker unknown (profile deleted): guardian revoke with nobody to restore it, so the account stays paused.

### App
- `src/lib/player/notice.ts` (new): the all-or-nothing check, plus claim parsing and settling.
- `server.ts`: `noticeAccountAssisted` now returns `true` only for a complete send. A recipients read error, a token error or a failed e-mail returns `false`. It no longer swallows errors as success.
- `jobs.ts`: `deliverAssistedNotices` claims, sends and settles.
- The comment in `admin-actions.ts` is corrected.
- Admin panel:
  - "the revoker left the family" message;
  - "guardian added in the last 24 h" hint.
- `getParticipantChoices` no longer lists a pending or paused player's own record as "Myself" (N2).
- `scripts/e2e/seed-player-portal.sql` refuses to run without `-v local_ok=1` and a local server. The server must be loopback or unix socket, or the local Supabase docker bridge with the synthetic marker user. `seed-player-portal.mjs` passes `local_ok=1`.
- i18n: `playerPortal.errors.GUARDIAN_TOO_NEW`, `playerAccess.admin.restoreRevokerLeft` and `playerAccess.admin.guardianTooNew` in all 5 catalogs.

### Tests
- `tests/db/player_revoke_protection.sql` (new): 104 assertions.
  - R1–R3 are the round-2 PoCs (`r2/q1–q3`). They reproduced on 109860 (FINAL status active) and pass on 109870 (FINAL status revoked).
  - R4: the guard. R5: staff pre-emption. N1. S1: lease, settle, back-off, give-up and immutability. X: cross-tenant and wrong-role.
- `player_portal_security.sql`: the B1 "admin re-link -> pending" assertion is now "re-link keeps the revoke; only naming guardian 2 restores". The S1 contact address is set before the link revoke.
- The player suites backdate the fixture guardians (N1).
