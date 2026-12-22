# Wave 2: player portal, stream A (database and backend)

Spec: `docs/specs/2026-12-player-portal.md` §7 and §12 (stream A). Branch `wave2/pp-db`.
Status: implemented and tested locally on throwaway databases. **Not applied anywhere.** Production changes need founder approval.

## What changed

### Migrations (additive and idempotent; none of them are applied anywhere yet)

| File | Content |
|---|---|
| `20250420109800_player_accounts.sql` | **Feature and switch**<br>- `player_portal` feature: in no plan; on through a platform grant.<br>- Club switch `app_settings.player_portal_enabled`, default **off**.<br>- The portal is live only when both are on (`player_portal_on`).<br><br>**Player accounts**<br>- New table `player_accounts` (`pending` / `active` / `revoked`).<br>- A trigger on `athletes.player_profile_id` keeps it in step, so `ta_link_player`, `player_self_join`, invitations and admin linking all create the row.<br>- Existing links are backfilled as `legacy` / `active`.<br>- `current_player_athlete_id()` now requires an **active** account. This is the choke point.<br><br>**Session role**<br>- `has_player_login()`: pending and revoked logins keep the player app; `is_player()` is unchanged.<br><br>**Pairing**<br>- Codes are stored hashed, single use, valid 10 minutes.<br>- Limit of 5 codes per guardian per hour; a device is locked after 5 failed attempts.<br><br>**Guardian actions and consent**<br>- Approve, revoke ("most protective wins": another guardian cannot undo a revoke; an admin can), e-mail token, device list and sign-out.<br>- A guardian's e-mail invite counts as approval: the consent is recorded when the invite is sent.<br>- Consent goes to `consent_acceptances` against an **inactive** form with key `player_account`, plus `parental_consents` where COPPA applies.<br><br>**Settings**<br>- Approval age clamped to a floor: US 13; EU per member state; otherwise 0. Founder default 12.<br>- Quiet hours 21:00–07:00; retention 24 months; requests, messaging and channel replies switched on.<br><br>**Reads for the player**<br>- `player_team_roster`: first name, last initial, jersey number, position only.<br>- `player_schedule`.<br><br>**Jobs**<br>- Expiry of pending accounts.<br>- 30-day confirmation window for legacy links of under-age players. |
| `20250420109810_player_requests_payer.sql` | **Payer fix**<br>- `guardian_consent_accept` is split into `gc_accept_core` + the token entry point + `guardian_consent_accept_in_app`.<br>- A player's own (`self`) camp or PT request is invoiced to the **family**.<br>- New invariant triggers on `invoices` and `training_bookings`: any payer that resolves to a minor's login is rerouted to the family and audited (`invoice.payer.minor_rerouted`).<br>- At 18+ the family still pays unless `self_pay` is set.<br><br>**Player requests**<br>- Camp and PT requests reuse the third-party holds (48 h).<br>- The player-facing reads carry no prices.<br>- Camp days: no `days` means the whole camp; a day-pick option without days returns `DAYS_REQUIRED`.<br>- New guardian inbox `guardian_requests()`. |
| `20250420109820_player_messaging.sql` | **Schema**<br>- New column `msg_conversations.athlete_id`; participant side `player`.<br><br>**Thread rules**<br>- Every guardian with a login is added to a coach↔minor DM.<br>- A deferred constraint trigger refuses a minor's DM that has no guardian (`NO_GUARDIAN`).<br>- Contact rules: player → office or a coach who serves them; never another player or another parent; staff → player only office or a serving coach.<br><br>**Safety and retention**<br>- Block / unblock: only the player, a guardian or an admin.<br>- Quiet hours: the push is held back in `msg_deferred_notifications`; the in-app notification still arrives.<br>- Purge job for minors' threads: threads with open reports, or reports resolved within the retention period, are kept. |

### TypeScript
- **Contract and server code:** `src/lib/player/{contract,data,actions,server,db,validation,jobs}.ts`. The contract only changed additively, in separate commits.
- **Messaging:**
  - `src/lib/messaging/notify.ts`: player thread path; no e-mail to `.invalid` or player recipients; quiet-hour deferral; `deliverDeferredMessagePushes()`, called from the messaging cron.
  - `src/lib/messaging/permissions.ts` (mirror of the player rules) and `db.ts` (row types).
- **Auth:** `src/lib/auth/get-user.ts` uses `has_player_login()` and falls back to `is_player()`.
- **Cron:** `src/app/api/player/cron/route.ts` plus the `vercel.json` cron entry (06:25 UTC daily).
- **Feature catalog:** `src/lib/upgrades/catalog.ts` gets the `player_portal` entry.
- **i18n:** `playerPortal.errors.*` and `upgrades.features.player_portal` in en, fr, de, it, es.

## Tests
- `tests/db/player_portal.sql`: 175 assertions. They cover all §7 cases, including cross-tenant denial for each new table and RPC (org B is a US org).
- Full `scripts/db-test.sh`: all suites green.
- `tests/unit/player-portal.test.ts`, with the full vitest run green.
- `npx tsc --noEmit`, `npm run -s lint` and the strict i18n check (0/0) all pass.
- Rollbacks were verified: applying the three rollback files to a migrated database gives functions, triggers, policies, tables and columns identical to a database built from the migrations up to 109799.

## Production steps (founder approval required)
1. Take a backup or PITR marker.
2. Apply 109800, 109810, 109820 in order. Nothing changes for users: the club switch is off, and every existing link becomes `legacy` / `active`.
3. Deploy the app (crons: `/api/player/cron`; the messaging cron also sends deferred pushes).
4. Middleware: add `/api/player/cron` and `/player/pair` to the public prefixes. The coordinator does this at integration.
5. Turn it on for DLang:
   - platform grant `org_feature_grants (feature_key 'player_portal', kind 'complimentary')`, which DLang's `complimentary_all` already covers;
   - an admin switches on "Player portal" in settings (stream C).
6. After the switch is on, the daily job starts a 30-day confirmation window for legacy players under 12, then sets them to pending.

## Rollback
Run these in this order (transaction-free, statement by statement):
1. `docs/audit/2026-12-20/fixes/rollback/20250420109820_player_messaging_rollback.sql`
2. `docs/audit/2026-12-20/fixes/rollback/20250420109810_player_requests_payer_rollback.sql`
3. `docs/audit/2026-12-20/fixes/rollback/20250420109800_player_accounts_rollback.sql`

Notes:
- Consent records are kept on purpose.
- Rolling back 109810 brings back the old payer routing. Roll back only with the portal off.
- The fastest safe stop is to switch off `player_portal_enabled`. No rollback is needed for that.

## Risks and open points
- Device sign-in (`generateLink` magic link for a `.invalid` address, then `verifyOtp` with the token hash) has not been checked against a real Supabase Auth server. Test it on staging first.
- After a revoke, a device JWT stays valid until it expires. The choke point blocks all data at once, and the revoke deletes the auth sessions.
- `player_pair_attempts` has no `org_id` by design: the device lock applies before the org is known. It is service-role only, with deny-all RLS.
- The notification templates `player_account_approval`, `player_account_notice`, `player_account_revoked` and `player_request` belong to stream C. Until they exist, those notices are logged and skipped.
- `src/types/database.ts` was not regenerated; the RPCs use small local typed views. Run `npm run types` after deploy.
- Payments-engineer should review the payer fix; privacy-compliance-officer should review consent, retention and the age floors.
