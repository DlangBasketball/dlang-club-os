# Wave 2: sign-in, staff MFA and coach invites (roadmap N10 + N11)

Branch `wave2/auth`. Migration `20250420109300_auth_mfa_invites.sql`.

## What changed

### Password sign-in, forgot password, link errors (N10)
- `/login` always shows an optional password field next to the magic link, plus "Forgot password?". Password sign-in runs through a server action (`src/lib/actions/auth.ts`, `passwordSignIn`). It is throttled per IP and per address, and every failure gets one generic message.
- `/auth/security` (every role): set or change the password, two-step sign-in (TOTP), and "sign out everywhere". The app header menu and the parent account page link to it.
- `/auth/forgot-password` always gives the same answer, whether or not the address has an account. `/auth/update-password` sets the new password and shows an "expired link" state with a one-tap "Send me a new link".
- `/auth/callback` recognises GoTrue `otp_expired`, used or invalid `token_hash`, and failed code exchanges. It sends people to a translated message with a one-tap "Send a new link" (`/login?error=link&reason=…`). A failed reset link goes back to forgot-password, and a failed invite link goes back to the invite page.
- When `RESEND_API_KEY` is set, sign-in and reset e-mails are branded and translated (`auth_link` template, via `admin.generateLink` and a `token_hash` link that works on another device). Their bodies are not stored in `email_logs`. Without Resend, they fall back to GoTrue's own mailer.

### Staff MFA (N10)
- New org setting `organizations.require_mfa_for_staff`. Existing clubs default to false. Clubs created by `provision_tenant` (signed-in founder) default to true (trigger `organizations_mfa_guard`). The setting can only be changed through `set_require_mfa_for_staff()`. That function needs an admin, and turning it ON needs an AAL2 session (the admin has a verified factor). Every change is written to `audit_logs`.
- Enforcement happens in three places:
  1. `getSessionUser` removes admin and finance from the roles of an AAL1 session and sets `mfaGate`.
  2. `requireAuth`, `/` and the signup pages send that user to enrol (`/auth/security?setup=required`) or to the challenge (`/auth/mfa`).
  3. In the DB, `has_role()` also checks `staff_mfa_ok()`, so RLS refuses admin and finance powers at AAL1 even to a direct API caller.
- Coaches and parents are never forced to use MFA, but they can turn it on. Anyone with a verified factor is asked for the code after an AAL1 sign-in.
- Enrolling and removing a factor are audit-logged (`auth.mfa.enrol` / `auth.mfa.remove`). Settings → Security also lists staff with their MFA badge. An admin can reset another person's factors (`auth.mfa.admin_reset`); this is the recovery path for a lost phone.

### Google / Apple
- The buttons appear only when `NEXT_PUBLIC_AUTH_GOOGLE` / `NEXT_PUBLIC_AUTH_APPLE` are `"true"`. They go through `/auth/callback?flow=oauth`. An OAuth login never creates an org and never matches an org by e-mail domain. It only claims invitations for its own verified address, or it lands on the existing "no access yet" page.

### Coach invites (N11)
- Each invite has its own link token (32 random bytes; only the SHA-256 hash is stored) and is valid for 7 days. Accounts are no longer created at invite time.
- The admin page shows each invite's status (sent / opened / accepted / expired / revoked / failed), how many times it was sent, when it was opened, and whether a new invite was requested. It also offers a copy-link button.
- Resend rotates the token, so the old link stops working, and gives the invite 7 more days. It is throttled to once per 30 s. Revoke is also available.
- "Send a test invite to myself" creates a test invite. Accepting a test invite grants nothing.
- `/auth/invite/[token]`:
  - The person must be signed in with the invited address; signing in by e-mail link works from that page.
  - The role always comes from the invite row.
  - Accepting is idempotent and scoped to the inviting org.
  - Expired and revoked invites show a translated page with "Ask for a new invite". That button notifies the inviter in the app, at most once a day.
- Older invites without a token (legacy invites) keep working as before.

## How it was tested
- `tests/db/auth_mfa_invites.sql` has 45 assertions. They cover defaults, the trigger, the RPC-only change, the AAL2 requirement, the audit rows, RLS at AAL1 versus AAL2, cross-tenant denial (setting, invites, renew), the 7-day expiry, token invites not being consumed at sign-up or claim, view and masking, wrong account, idempotent accept, used / expired / revoked invites, renew rotation and throttle, test invites, and legacy invites.
  - The full suite passes: 88 suites, 7141 assertions. The migration re-applies cleanly.
  - `testing/platform_saas_test.sql` now expects a new club to require MFA.
- Unit tests:
  - `tests/unit/auth-n10-n11.test.ts`: the gate, link errors, password policy, invite status and the e-mail templates.
  - `tests/unit/get-user.test.ts`: role withholding at AAL1.
  - `tests/unit/auth-wave2.test.ts`: callback and invite tokens.
  - Result: 122 files and 1840 tests passing.
- `scripts/e2e/auth-n10.mjs` is a browser script for port 3102 with its own RFC 6238 TOTP. It deletes any factor it creates.
  - Run here: the expired, invalid and reset link pages, and the unknown-invite page, plus EN and FR at 390 px with no overflow. All checks pass.
  - Not run here: the password, forgot-password-by-mail and MFA steps. The local Supabase stack was down. Note also that the local `config.toml` has `[auth.mfa.totp] enroll_enabled = false`.

### Browser run against the local stack (2026-12-22)
`SKIP_MFA=1 node scripts/e2e/auth-n10.mjs` against port 3102 and the shared local stack: **all checks pass**. Covered:
- Password: a throw-away synthetic user signs in with a password, sets a new password in `/auth/security`, signs out, and signs in again with the new password. A wrong password gets the generic error.
- Forgot-password: an existing address and an unknown address get the identical answer.
- Reset link:
  - The mail catcher on 54324 is not exposed on this stack, so the `token_hash` recovery link came from admin `generate_link` instead.
  - The link lands on `/auth/update-password`, the new password is saved and works for sign-in, and opening the same link again shows the used/expired state.

The throw-away user is deleted afterwards. The shared users were never modified: all five still sign in with `password123` (checked).

Not run:
- **MFA:** TOTP is off in the shared stack's config, which was left unchanged.
- **Invite flows** (test invite, accept, accept twice, expired): they need migration 109300, which is not applied to the shared stack. The same behaviour is covered by `tests/db/auth_mfa_invites.sql` on a throwaway DB.

## Production runbook
1. Apply migration `20250420109300`. It is additive and idempotent, and it adds the enum values `staff_invitation` and `auth_link`.
2. In the Supabase dashboard, open Auth → Multi-Factor and turn on TOTP (enrol and verify).
3. In Auth → URL configuration, add `https://<app>/auth/callback` to the redirect allow-list.
4. Check that `RESEND_API_KEY` is set. Without it, invite e-mails fail: the admin can still copy the link, but the e-mail is not sent.
5. Update the GoTrue fallback e-mail templates to use the `token_hash` form: `{{ .SiteURL }}/auth/callback?token_hash={{ .TokenHash }}&type=recovery&next=/auth/update-password`. Use `type=magiclink` for the magic-link template.
6. Before deploying, send each existing admin to Settings → Security. The setting stays off for existing clubs until an admin turns it on.

## Founder actions
- **Google:**
  1. In Google Cloud, create an OAuth client (Web).
  2. Set the redirect URI to `https://<project-ref>.supabase.co/auth/v1/callback`.
  3. Paste the client ID and secret into Supabase Auth → Providers → Google.
  4. Set `NEXT_PUBLIC_AUTH_GOOGLE=true`.
- **Apple:**
  1. In the Apple Developer account, create a Services ID with Sign in with Apple.
  2. Add the domain and the same Supabase callback URL.
  3. Create a key (Key ID, Team ID, .p8 file).
  4. Enter them in Supabase Auth → Providers → Apple.
  5. Set `NEXT_PUBLIC_AUTH_APPLE=true`.
  6. The secret has to be renewed every 6 months.
- Decide whether DLang turns on "Require two-step sign-in for staff". The admin needs a verified factor first.
- Do the dashboard steps 2–5 above.

## Rollback
- **App:** revert the branch. The DB stays compatible.
- **DB (new migration):**
  1. Drop the functions `staff_mfa_ok`, `staff_mfa_state`, `set_require_mfa_for_staff`, `staff_invite_view`, `staff_invite_accept`, `staff_invite_renew` and `staff_invite_request_renewal`.
  2. Re-create `has_role` from `20250420107000`, `handle_new_user` from `20250420105900`, and `consume_invitation` / `claim_my_invitations` from their last earlier bodies.
  3. Drop the trigger `organizations_mfa_guard` and the column `require_mfa_for_staff`.
  4. Set `invitations.expires_at` back to its 14-day default and re-create `uniq_invitations_pending` without the `is_test` filter.
  5. The enum values and the invitation columns can stay.
- The quickest safe switch-off is `update organizations set require_mfa_for_staff=false`. Run it as service role, which the trigger allows.

## Risks / open
- The throttles are in memory, per server instance.
- Users who already have an account now accept invites through the link instead of being attached at once.
- The idle timeout for the auth cookie (AUTH-14) is not part of this change.
- The `/join` password flag (`NEXT_PUBLIC_PASSWORD_LOGIN`) is unchanged.
- The MFA and invite browser steps still need one run against a stack with TOTP enabled and migration 109300 applied.
