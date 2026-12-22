# WAVE2 pp-parent: player portal, guardian side (stream C)

Spec: `docs/specs/2026-12-player-portal.md` §3.2, §3.3, §12 stream C, §13. Branch `wave2/pp-parent` (merged with `wave2/pp-db` at e1c5b4c).

## What changed

Pages (all mobile first, athletic template, theme tokens only):
- `src/app/(parent)/parent/children/[id]/player/` shows the status of the child's player login, approve or restore (restore only for the guardian who revoked, through `canReapprove`), invite by e-mail, revoke with an optional reason, and the signed-in phones with "Sign out this phone".
- `.../player/pair/` is "Set up my child's phone". The guardian ticks the approval, then gets the QR (rendered server-side) and the 8-character code. A 10-minute countdown runs; screen readers hear it once a minute through `aria-live`. When the code expires, a "New code" button appears.
- `src/app/(parent)/parent/requests/` is the requests inbox. Guardians see the price (formatted with Intl in the record currency). They approve after ticking the required consents, then "Pay the invoice" opens `payPath` (the existing invoice page: card, TWINT or QR-bill). They can also decline with an optional note.
- `src/app/consent/player/[token]/` is the e-mail link. Signed out, it shows only the club, what the account allows and a sign-in button. Signed in, a guardian sees the child's first name and can Approve (pending) or Revoke (12–17 notice). Unknown or other-club tokens get one neutral message. The page is noindex with no-referrer.
- `src/app/(admin)/admin/settings/player-app/` holds the club switch, the approval age (the floor is shown and enforced, the ceiling is 18), requests, messaging, replies, quiet hours and retention.
- Loading states exist for every page. Error and empty states exist too.

Components and libraries:
- `src/components/player-access/*`:
  - wrappers over stream A: `load.ts` and `actions.ts`;
  - pure rules, unit tested: `rules.ts` and `pairing.ts`;
  - UI components;
  - `mock.ts`, which is for development only (see below).
- E-mails:
  - `src/lib/notifications/templates.ts` gets 5 entries: `player_account_approval`, `player_account_notice`, `player_account_revoked`, `player_request_received`, `player_request_decided`. Subjects carry the club name only.
  - E-mail CTAs carry the one-time token (`token_path`). The stored in-app link never carries it.
  - The player decision has no money in it.
- `src/lib/notifications/player-access.ts` holds the senders for stream A to call. They go through `dispatchNotification`, which calls `sendEmail({ orgId })`, so the demo guard applies.
- i18n: `playerAccess.*` was added to the 5 catalogs (204 keys). Then I ran sync and regenerated the client keys. The e-mail keys use a prefix constant, so they stay out of the client catalogs.

Small edits outside the stream C list (a coordinator merge point):
- the parent home renders `<PlayerAccessHomeCard />`;
- the child page renders `<PlayerAccessChildLink />`;
- `settings-nav.tsx` gets a "Player app" tab;
- `tests/unit/notification-templates.test.ts` gets an exception for the reused enum labels.

Both parent components render nothing unless the `player_portal` feature AND `app_settings.settings.player_portal_enabled` are on. This is the same rule as `public.player_portal_on`.

## Tests
- `tests/unit/player-access.test.ts` (plus a snapshot) covers:
  - the pairing helpers;
  - the account and request rules;
  - settings validation (US/EU floor, ceiling, quiet hours, retention);
  - the e-mails in 5 languages: subjects have no child or guardian name, links carry the token and not the id, there is no money to the player, FR text is checked, and subject/title/body are snapshotted (synthetic names).
- `npx tsc --noEmit` passes.
- `npx vitest run` passes.
- i18n strict gives 0/0, and the client keys are up to date.
- Lint is clean for my files. `npm run build` compiles (✓ Compiled successfully). The build then fails only on lint in stream A's stubs `src/lib/player/{actions,data}.ts`: their `eslint-disable @typescript-eslint/no-unused-vars` comments name a rule that is not configured. That is for stream A to fix.
- `e2e/player-portal-parent.mjs` runs at 390×844 in FR and EN as parent1 and admin:
  - with mocks: 46/46;
  - flag-off phase (no mock): 3/3. There is no card, `/parent/requests` is not found, and the child page has no entry.
  - Screenshots are in `docs/audit/2026-12-20/evidence/player-portal/parent-*.png`.

**Mocks.** Stream A's TS loaders and actions were still stubs (`NOT_IMPLEMENTED`), and its migrations are not on 54322. So the e2e ran with `PLAYER_ACCESS_MOCK=1` in `next dev`. The mock is inert when `NODE_ENV=production`. It uses parent1's own synthetic children and in-memory state.

Still to do against the real backend:
- run the e2e once A's TS and migrations are on a local stack;
- delete `mock.ts` and the mock branches.

The second-guardian check ("guardian 2 cannot re-approve") is UI-driven by `canReapprove`; the DB enforces it (A's tests).

## Contract requests to stream A
1. `declineRequest(id, note?)`: the decline note to the player is collected but not sent yet. See `declinePlayerRequest` in `actions.ts`.
2. A token-only preview (`getPlayerAccountTokenPreview(token)`: first name, club, status, no sign-in) and `revokePlayerAccountByToken(token)`. These enable one-click revoke from the e-mail while signed out, as the brief asks. Today revoke and approve from the link need sign-in, per the current contract (more protective).
3. Call the `src/lib/notifications/player-access.ts` senders after link, approve, revoke, request and decision. Pass a per-recipient raw token; store only its hash.
4. Optional: add `notification_type` enum labels for the 5 types. They are now stored as `consent_required` / `system`.
5. The guardian requests inbox needs a "Requests" item in the parent nav. Today the entry is the home card only.

## Production / rollback
- No migrations and no environment changes. Never set `PLAYER_ACCESS_MOCK` in production (it is ignored there anyway).
- Nothing is visible to families until the feature is granted and an admin turns on the club switch.
- Rollback: revert the commit. The 3 small integration edits revert with it.

## Founder actions
- Review the FR/DE wording of the consent text ("What the player account allows"), with the privacy-compliance officer.
- Decide on signed-out one-click revoke from the e-mail (contract request 2).
