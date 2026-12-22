# Spec: Player portal (schedule, bookings, coach messaging, minors' accounts)

Status: draft for founder approval · Owner: product-manager · Date: 2026-12-22
Branch analysed: `wave2/player` (merged wave 2). Hand-off: cto-architect -> backend-db-engineer, frontend-engineer, ux-designer, i18n-localization, privacy-compliance-officer, qa-test-engineer, security-reviewer.

Founder request (22 Dec 2026): players log in on their phone to see practices, book camps and personal training (PT), and talk with coaches. Minors can have their own email or a "joint" setup through the parent. Under-12s need a parent to click Approve.

---

## 0. Gap analysis (what exists today)

### 0.1 Player app
| Area | Path | State |
|---|---|---|
| Route group, role gate | `src/app/(player)/layout.tsx` (`requireRole(["player"])`, mobile `AppShell`) | exists |
| Home | `src/app/(player)/player/home/page.tsx`: hero, NEXT UP with RSVP (`RsvpPills`), games with RSVP, teams + jersey, member card, upcoming list with absence reports. Uses `src/components/athletic/*` | exists |
| Attendance history | `src/app/(player)/player/attendance/page.tsx` | exists |
| Bookings | `src/app/(player)/player/bookings/page.tsx`: **read-only** (`player_booking_overview`: upcoming booked sessions, changes, attendance). No price/payer/invoice. No way to book | partial |
| Notifications | `src/app/(player)/player/notifications/page.tsx` | exists |
| Nav | `src/components/layout/nav-config.ts` `player:` Home, Attendance, Bookings, Notifications. No Schedule, Camps, Messages | partial |
| Week schedule view | none for players (parent has `src/app/(parent)/parent/schedule`, `/calendar`) | missing |
| Teammates | no player roster RPC | missing |

### 0.2 DB functions (player_*)
| Function | File | What it does |
|---|---|---|
| `current_player_athlete_id()`, `is_player()`, `is_player_of_athlete()`, `player_on_team()` | `20250420104000_team_attendance.sql` | The athlete linked through `athletes.player_profile_id = auth.uid()`. **No status/approval check**: a link is live at once |
| `ta_link_player()` (internal), `athlete_player_link/unlink()` (admin) | same | Links a login to an athlete; refuses guardians (`PLAYER_IS_GUARDIAN`) |
| `player_me()`, `player_attendance_overview()` | same | Own record (no contacts, medical, money) |
| `player_sees_event()` | `20250420104400_booking_workflow.sql` (latest) | Team events (by roster date), club-wide events, own booked sessions |
| `player_booking_overview()` | same | Own booked sessions |
| `player_app_can_pair(athlete)` | `20250420108400_capture_prod_drift.sql` | Only a **permission check**: is caller a family member of the athlete? |
| `player_app_unlink(athlete)` | same | Guardian unlinks the child's login (audited) |
| `player_self_booking_min_age(org)` | same (default 12, `app_settings.settings`) | Threshold for self sign-up |
| `player_self_join(slug, payload)` | same, hardened in `20250420108800_harden_captured_objects.sql` (5/h) | 12-17 self sign-up with guardian name + email: `TOO_YOUNG` < min age, `ADULT_AGE` >= 18, `ALREADY_IN_CLUB` for known children. Creates a guest family with no members, **links the login immediately**, creates a `guardian_consent_requests` row (`relation='self'`) |

Findings:
- There is **no `player_link` function, no pairing-code/QR table, no redeem RPC and no parent UI**. Only the permission check and unlink exist. The pairing is **missing**.
- `invitePlayer()` / `unlinkPlayerAccount()` in `src/lib/actions/team-attendance.ts` (admin-only, invitation role `player`, `src/lib/auth/invitations.ts`) exist, but **no component calls them**.
- `player_self_join` is **not called anywhere in `src/`**.
- **Bug risk (P1).** `guardian_consent_accept()` (`20250420105900_public_entry_guardian_consent.sql`) invoices the *booker* (`gc_booker_payer(org, booker_profile_id)`). For a `relation='self'` request the booker is the minor, so **a minor would be invoiced**. This is unreachable from the app today, but it must be fixed before any player booking ships.

### 0.3 Messaging
`20250420100700_messaging_alerts_leads.sql` + `src/lib/messaging/*`: conversations (direct + team/programme/camp channels), participants, messages, attachments, read state, reports (`msg_reports`), per-club settings with quiet hours (`messaging_settings.quiet_start/end`, not read by `msg_setting()`).
- The header says: "athletes have no messaging identity; their messages go through guardians". `msg_can_contact`, `msg_is_member` and `msg_scope_*` know only staff and guardians. `src/lib/messaging/paths.ts` routes a `player` to the parent app.
- **A player cannot message anyone today**, and channels are not visible to players. Parents being copied is therefore not applicable yet. There is no block feature and no retention job.

### 0.4 Camps and PT booking
- Camps: `src/app/register/camps`, `/register/camps/basket`, `/register/[programSlug]`, parent `src/app/(parent)/parent/camps/*` (feature `camp_basket`). PT: `src/app/(parent)/parent/bookings/{new,request}`, `/book/[clubSlug]`.
- Third-party holds: `third_party_camp_hold` / `third_party_training_request` (`src/lib/public-entry/server.ts`) hold a place with `guardian_consent_status='awaiting'`. The guardian accepts through `/consent/[token]` (e-mail token only; no in-app accept).
- 18+ "Myself" booking exists in the parent app (`isAdultOn`, `src/lib/participants/validation.ts`).
- **Players cannot book or request anything.** Parents book and pay.

### 0.5 Consent records
`guardian_consent_requests` (hashed token, status, `accepted_by/at`, `consent_forms` versions), `consent_acceptances` (per form + version + `accepted_by`), `parental_consents` (COPPA `email_plus`, `20250420091900_compliance_regions.sql`), `org_requires_vpc()` (`20250420095400_minors_privacy_fixes.sql`), `audit_logs` via `ca_audit`. These are reusable for the account approval.

### 0.6 Verdict per founder need
| # | Need | State | Why |
|---|---|---|---|
| 1 | See practices on the phone, with RSVP | **partial** | Home has next-up + games RSVP + upcoming list. No week schedule, and no install/PWA prompt in the player shell |
| 2 | Book camps | **missing** | No player path. The third-party hold machinery is reusable |
| 3 | Book PT | **missing** | `/player/bookings` is read-only |
| 4 | Talk with coaches | **missing** | Players have no messaging identity |
| 5 | Accounts for minors (own email or joint) | **partial** | Admin email invite (no UI). Self-join 12-17 (no UI). Pairing missing |
| 6 | Parent Approve click for under-12s | **missing** | Links go live immediately. There is no approval state |

---

## 1. Problem and who has it
- **Players** (DLang: mostly 8-18, most have phones) ask parents "when is practice?". They cannot RSVP, ask for a PT slot or reach their coach without the parent's phone.
- **Parents** relay everything and want control: approve the account, see what the coach writes, pay for anything booked.
- **Coaches** chase RSVPs through parents and use private WhatsApp with minors, which is a safeguarding risk the club cannot see.
- **Admins** need a compliant, auditable minors' account model.

Club types: DLang first (basketball academy, Sàrl), then academies, camps and multi-sport clubs (the same model).

## 2. Gate / OKR served
- **Gate 3 (DLang full cycle, base 14 Feb 2027 / downside 31 Mar 2027, `00_EXECUTIVE_PLAN.md` §4.1)**: "admins active weekly" and attendance in the cycle. RSVP by players directly lifts attendance data quality.
- **Q1 2027 O1 KR3**: case study with admin hours before/after. Fewer RSVP chases and fewer "when is practice" messages.
- **Summer-camp registration opens ~March**: player-initiated camp requests that the parent approves and pays are a revenue lever for DLang camps (Sàrl card/TWINT).
- This feature is **not** a Gate 2 (payments) item. It must not take engineering time from Gate 2/3 blockers. See Rollout.

## 3. Key decisions

### 3.1 Account model: two ways for a minor to get a login

Both create a normal Supabase auth user linked through `athletes.player_profile_id`, so all existing player RLS keeps working. Two auth accounts can never share one email. So "joint" means the **parent sets up the child's device**, not a shared email.

| | A. Own email | B. Device pairing ("joint") |
|---|---|---|
| Who starts it | The guardian in the parent app ("Invite by email"), the admin, or a 12+ child through self-join | The guardian in the parent app ("Set up phone") |
| How | Invitation e-mail to the child, who signs in. The link becomes `pending` or `active` by the approval rule | The parent app shows a QR plus an 8-character code (one-use, 10 min). The child's phone opens `/player/pair` and scans or types it. The server creates a **managed** auth user (no deliverable email; internal placeholder address, `app_metadata.managed_by_guardian=true`) and signs the device in |
| Child needs an email | Yes | No |
| Login on a new phone | Normal login | Parent re-pairs (a new code) |
| Lost phone | Child changes password; guardian can revoke | Guardian taps "Sign out this phone" (revokes sessions) and re-pairs |
| Approval | Under approval age: **pending until a guardian approves** | The guardian *is* the actor. Pairing records the approval in the same step (one screen with the consent text + Approve) |
| Later | Keeps working | Can be upgraded to own email (the child adds an email; the guardian approves) |

"Child logs in with the parent's own account" already works (the parent app shows the children's schedules). We **do not recommend** it for children, because the child would see invoices and medical fields and could act as the parent. The pairing replaces it.

Rules (DB-enforced):
- One player login per athlete. A guardian or staff member of the same family can never be the player login (`PLAYER_IS_GUARDIAN`, existing).
- A pairing code is bound to org + athlete + creating guardian. It is stored hashed, single use, expires after 10 min, max 5 active per guardian per hour.

### 3.2 Approval rule
New table `player_accounts` (one row per linked athlete) with `status in ('pending','active','revoked')`. `current_player_athlete_id()` returns the athlete **only when status = 'active'**. This one choke point gates every existing player RLS policy and RPC.

- **Under the approval age** (org setting `player_guardian_approval_age`, default **12**): the account stays `pending`. While pending, the player can sign in but sees only "Waiting for your parent's approval", and no data is readable. Approval comes from (a) an e-mail link to every guardian with a login or the family contact e-mail (`/consent/player/[token]`, sign-in required, guardian of the athlete or confirmed matching e-mail), and (b) an "Approve [name]'s account" card in the parent app home and the child page. Approval writes `player_accounts.approved_by/at/consent_version` and a `consent_acceptances` row for the active "player account" consent form (new key `player_account`, versioned, per org, 5 languages). If COPPA applies, it also writes a `parental_consents` row (method `email_plus`). Pending requests expire after 14 days. Then the pending login is unlinked and the pre-approval data is deleted.
- **From the approval age to 17: recommendation is notify + one-click revoke** (not a second approval). Every guardian gets an e-mail and parent-app notice "[name] now has a player login" with **Revoke** (one click, effective at once).
  - Why: the data shown is the club's own schedule of the child, held under the family's membership. Bookings and payments still need a guardian. DMs are parent-copied. A 12-17 approval gate would stall most teen accounts during the season rush (Jun-Sep).
- **Law basis** (privacy-compliance-officer to confirm before go-live):
  - **nFADP (CH):** no fixed age. A minor with capacity of judgement can consent; 12-14 is a common practical floor. Processing rests mainly on the membership contract with the parents, so a guardian approval under 12 and a notification from 12 are proportionate.
  - **GDPR Art. 8 (EU, later):** applies to consent-based information-society services offered directly to a child. The age is set by member state: 13-16 (e.g. DE 16, FR 15, IT/ES/AT 14). EU orgs default the approval age to their member-state age, and the setting cannot go below it.
  - **COPPA (US, < 13, later market):** verifiable parental consent is required before collecting personal information from a child. The DB clamps the approval age to **>= 13** when `org_requires_vpc()` is true or the org region is US. For US under-13s, player DMs and channel posting stay **off** (chat counts as disclosure and needs a stronger VPC method than email-plus). Read-only schedule and RSVP only.
- The setting lives in `app_settings.settings.player_guardian_approval_age`, with a DB floor (US 13; EU member-state age) and a ceiling of 18. The self sign-up minimum (`player_self_booking_min_age`, default 12) stays as is. Under the approval age, accounts are created only by a guardian (pairing or invite) or an admin invite. Children never self-join.
- **Existing links (backfill):** current linked athletes get `active` (method `legacy`). Their guardians receive the notify + revoke message once. For under-12s, the message asks them to confirm and gives them a 30-day window, after which unconfirmed accounts go `pending`. This avoids a DLang lock-out on release day.

### 3.3 Bookings by minors: request, parent approves and pays
- A player can **request** a camp (edition + option) or a PT slot from the player app. This reuses `third_party_camp_hold` / `third_party_training_request` with the player as `participant_bookers.relation='self'` (as `player_self_join` already set up). The place is held: camp registration `pending`, booking `requested`, both `guardian_consent_status='awaiting'`, and the existing guard triggers block invoices and rosters. The hold lasts 48 h (`gc_hold_hours_for('self')` exists).
- Guardians approve in the parent app (new in-app accept, no token needed: `guardian_consent_accept_in_app(request, payload)` checks `is_guardian_of_athlete`) or through the e-mailed link. The approver then sees the price and chooses the payment method.
- **Payer fix:** when `relation='self'` and the athlete is under 18 on the activity date, the invoice goes to the **family's default payer** (the approving guardian's family billing), never to the booker. Card/TWINT/QR-bill go through the existing Sàrl invoice and payment routing. Minors never see prices, never pay and are never invoiced. This holds in the DB, not only in the UI.
- 18+: the player app links to the existing parent-app "Myself" flow (book + pay as an adult). The player portal itself stays money-free.
- Decline, expiry or a cancel by the player frees the place (existing `gc_cancel_items`).

### 3.4 Messaging: safeguarding first (reusing `msg_*` tables)
- **Team / programme / camp channels:** players of the scope can **read**. They post replies only if `allow_replies` and the new setting `player_replies_in_channels` (default on) are set. Guardians already read these channels, so every player post is visible to parents.
- **Coach ↔ player direct messages:** a direct conversation that has a minor player participant **always includes every guardian of that athlete with a login** (side `family`, cannot be removed or muted out of read access). The DB enforces this:
  - new column `msg_conversations.athlete_id`;
  - a trigger refuses a minor player participant without a guardian participant (`NO_GUARDIAN`);
  - `msg_can_read` adds `is_guardian_of_athlete(c.athlete_id)`.
  There is no hidden 1:1 between an adult and a minor. The UI shows "Your parents can read this conversation" to the player, and "Parents copied" to the coach.
- **Who a player can contact:** coaches who coach them (team, programme, PT; new `msg_coach_serves_athlete`) and the club office. Never other players, never other parents. A coach can start a DM to a player they coach.
- **Contact details:** coaches never see a minor's email or phone (`msg_people` already returns display names only; managed accounts have no real email). Players never see staff contact details either.
- **Report and block:**
  - Report: any message can be reported (existing `msg_reports`). Reports by or about a minor notify all admins immediately (safeguarding queue).
  - Block: the player or a guardian can block a DM thread (`msg_participants.blocked_at`). The coach then cannot post there or open a new DM to that player until an admin reviews. Team channels cannot be blocked, only muted.
- **Quiet hours for minors:** setting `player_quiet_start/end`, default 21:00–07:00 club time. Coach → minor messages are stored but **push and e-mail are deferred** to the end of quiet hours. The coach sees a notice before sending.
- **Retention:** conversations with a minor participant are purged **24 months** after the last message (setting, min 12). Reported or hidden messages are kept until the report is resolved + 24 months. A nightly job purges and writes to `audit_logs`. Privacy-compliance-officer to validate.
- US under-13: messaging off (see 3.2).

### 3.5 Player home (athletic template)
`/player/home` order:
1. Hero (exists).
2. NEXT UP with RSVP (exists).
3. **This week**, 7-day strip with all team events + booked sessions (new `components/player/week-strip.tsx` on `DateBadge`/`EventRow`).
4. **Messages**: latest 3 threads + unread count.
5. **Camps open for registration**: open editions matching the player's age, with a "Ask to join" button.
6. **PT slots**: next free slots of the player's coaches, with "Request".
7. Games (exists).
8. Teams (exists).
9. Member card (exists).

New nav (5 tabs at 390 px): Home, Schedule, Book (camps + PT + my bookings), Messages, More (Attendance, Notifications, Account/devices).

### 3.6 Data minimisation
A player reads only:
- their own record (`player_me`);
- events per `player_sees_event`;
- their own RSVPs, bookings and requests;
- channels of their scopes and DMs they are in;
- **teammates' first name + last initial + jersey number + position** (new `player_team_roster(team)`). No photo unless the teammate has media consent; no DOB, contacts, medical data, attendance of others, staff notes, prices or invoices.

Guardians see everything their child sees, plus requests.

---

## 4. User stories and acceptance criteria

**S1. Pair a phone (guardian, no child email).**
- Given I am a guardian of Léa (9) in the parent app, when I open Léa > Player app > Set up phone, then I see a QR + 8-char code valid for 10 min and the consent text (versioned). I tap Approve and show the code.
- When Léa's phone opens `/player/pair` and enters the code, then the phone is signed in as Léa's player login with status `active`, `player_accounts.method='device'`, `approved_by=me`, and consent is recorded.
- Error states:
  - An expired or used code shows "Code expired, ask your parent for a new one".
  - 5 wrong codes per device per 15 min lock it for 15 min.
  - A code from org A cannot be redeemed in org B.
- Permission denied: a non-guardian (coach, other parent, finance) gets `NOT_AUTHORIZED`.

**S2. Invite by own email.**
- Given I am a guardian, when I enter Noah's (14) email, then Noah receives an invite. After sign-in his account is `active`, and all guardians get "Noah now has a player login" with Revoke.
- If Noah is 10, then after sign-in the account is `pending`. Noah sees the waiting screen. Guardians get the Approve e-mail + parent-app card.
- Empty state: no guardian with a login and no family e-mail means the request cannot be sent. The admin sees it in Data review.

**S3. Approve / revoke.**
- Given a pending request, when any guardian clicks Approve (signed in, guardian of the athlete), then status becomes `active` and the consent is recorded (who, when, version).
- When any guardian clicks Revoke, the status becomes `revoked`, sessions are signed out within 1 min, and pending requests are cancelled.
- A revoke can only be undone by the revoking guardian or an admin ("most protective wins").
- Error: a token for another athlete or org, or a non-guardian, gives `NOT_GUARDIAN` / `NOT_FOUND` with no data leak.

**S4. Schedule + RSVP.**
- Given an active player in two teams, then Home and Schedule show events of both teams + booked PT in club time. RSVP writes `event_rsvps` for themselves only.
- Empty state: "No practice this week".
- While pending or revoked, no events are readable.

**S5. Request a camp.**
- Given an open camp edition for the player's age, when the player taps Ask to join and picks an option, then a place is held 48 h and the guardians get a request (in-app + e-mail).
- When a guardian approves, the invoice is issued to the family payer and the guardian pays (card/TWINT/QR). The player sees "Approved, waiting for payment", then "Confirmed", never an amount.
- Decline or expiry frees the place. Edge states: full edition → waitlist offer; age outside band → existing approval band.

**S6. Request PT.**
- Same as S5 with a PT slot (`training_bookings` 'requested' + awaiting). After guardian consent, the coach approval follows the existing workflow. Invoicing is to the family payer.

**S7. Messaging.**
- A player can read their team channel and reply if allowed.
- When a player opens a DM to their coach, all guardians are participants. The banner "Your parents can read this" is shown.
- A coach messaging during quiet hours sees the deferral notice, and no push is sent until 07:00.
- Permission denied: a player messaging another player, another family or an uncoached coach gets `NOT_ALLOWED`.
- Blocked thread: the coach gets `BLOCKED`.

**S8. Settings (admin).**
- Admin > Settings > Player app sets: approval age (floor-clamped, with an error message showing the floor), player replies in channels, quiet hours, retention months, and the requests on/off switch.

---

## 5. Tenancy and white-label
- Feature flag `player_portal` in `src/lib/upgrades/catalog.ts`, checked with `hasFeature()`. Sub-switches in `app_settings.settings`: `player_guardian_approval_age`, `player_requests_enabled`, `player_messaging_enabled`, `player_replies_in_channels`, `player_quiet_start/end`, `player_message_retention_months`.
- Terminology from `src/lib/tenant/terms.ts` (player/athlete/student, team/class, practice/session). Currency and dates come from the org/record via `Intl` (no "CHF" literal). Theming uses CSS variables only.
- No per-org code paths: DLang is enabled through the flag.

## 6. Data and privacy
- Minors' personal data is touched: accounts, RSVP, messages, requests.
- Consent: the account approval (new consent form key `player_account`, versioned) and the existing per-booking consents. Media consent gates teammates' photos.
- Before approval only the minimum is stored: login + link. Unapproved pending accounts are deleted after 14 days.
- Audit: `player_accounts`, `player_pairing_codes` and `msg_*` changes are audited (message bodies redacted, existing `msg_audit_trigger`).
- Managed accounts: no real e-mail, no marketing e-mail, push only.
- DPIA update + privacy notice text (5 languages) by privacy-compliance-officer **before** DLang go-live. Coach safeguarding guideline for the club (customer-success).

---

## 7. Technical design (for cto-architect to confirm)

Next migration numbers: after `20250420109700_invite_claim_auth_email.sql`. Use `20250420109800_player_accounts.sql`, `20250420109810_player_requests_payer.sql`, `20250420109820_player_messaging.sql` (DB stream only).

**Tables** (org_id + index, RLS every verb, restrictive tenant isolation + suspension guard, updated_at, audit trigger):
- `player_accounts(id, org_id, athlete_id unique, profile_id, method 'email'|'device'|'legacy'|'self_join', status, approval_required bool, approved_by, approved_at, consent_version, revoked_by, revoked_at, revoke_reason, expires_at, created_at, updated_at)`.
  - Select: the player themselves (own row), guardians of the athlete, admin.
  - Write: RPCs only.
- `player_pairing_codes(id, org_id, athlete_id, created_by, code_hash, expires_at, used_at, attempts)`.
  - Select: the creating guardian.
  - Insert / redeem: RPCs. Redeem is service-role only.
- Column `msg_conversations.athlete_id`. Columns `msg_participants.blocked_at/blocked_by`. Participant side value `player`.

**Functions** (security definer, `search_path`, caller-checked):
- `player_guardian_approval_age(org)`: floors as in 3.2.
- Trigger on `athletes.player_profile_id`: upserts `player_accounts` (pending vs active by age on today, org tz). This covers all link paths (`ta_link_player`, admin link, invitation, self-join).
- Change `current_player_athlete_id()`: also requires `exists player_accounts active`. This is the choke point.
- `player_pair_create(athlete)` → code (guardian, uses `player_app_can_pair`). `player_pair_redeem(code_hash, profile)` (service role, from the server action that creates the managed auth user).
- `player_account_approve(athlete)`, `player_account_revoke(athlete, reason)`, `player_account_view(token_hash)` / `player_account_approve_token(token_hash)`, and `player_account_expire()` (job).
- `player_team_roster(team)`.
- `player_request_camp(payload)` / `player_request_training(payload)`: wrappers over the third-party holds that check `is_player()`, the age band and `player_requests_enabled`. `guardian_consent_accept_in_app(request, payload)`.
- Payer routing fix in `guardian_consent_accept` (new `create or replace` in a new migration): `relation='self'` and minor → family payer.
- Messaging:
  - `msg_scope_player(team, program, edition)`;
  - `msg_coach_serves_athlete(profile, athlete)`;
  - extend `msg_can_contact`, `msg_is_member`, `msg_can_read`, `msg_can_post`, `msg_start_direct` (auto-add guardians);
  - trigger `msg_minor_guardian_guard`; `msg_block`;
  - quiet-hours deferral in `src/lib/messaging/notify.ts`;
  - `msg_purge_minor_threads()` (service role, nightly).
- Server: `src/lib/player/*` (actions, data, zod). Managed auth user creation uses `src/lib/supabase/admin.ts` in server-only code, filtered by org.

**Tests** (`tests/db/player_portal.sql`, run in `scripts/db-test.sh`), all with synthetic data:
- Cross-tenant: org-B guardian cannot approve/revoke/pair an org-A athlete; an org-A code is not redeemable for org B; an org-B player cannot read org-A channels, rosters, events or requests; `player_team_roster` for an org-B team returns 0 rows.
- Pending/revoked player reads 0 rows on events, rsvps, bookings, channels.
- Minor DM without a guardian is refused. A guardian can read every DM of their child. A coach cannot read a player profile email.
- Player → player / other parent contact is refused. US org approval age is clamped to 13.
- Self-request is invoiced to the family payer, never to the player profile.
- Revoke by guardian 1 cannot be undone by guardian 2.

---

## 8. Edge cases
| Case | Behaviour |
|---|---|
| Player turns 12 (approval age) while pending | Stays pending until approved or expired. There is no automatic activation. An already active account is unchanged |
| Player turns 18 | Guardians are no longer auto-added to *new* DMs (existing threads stay visible). The player gets "You're 18" with a link to book and pay as an adult ("Myself"). Billing stays with the family until changed (Q5) |
| A guardian revokes | Immediate lock + session sign-out. Holds awaiting consent are cancelled. Data is kept (club record). Re-approval is by the same guardian or an admin |
| Two guardians disagree | Any guardian can approve. Any guardian can revoke. Revoke wins (most protective) |
| Parent with 3 kids | One card per child. Pairing and approval are per child (no bulk approve, so each consent is explicit). Each child needs their own login and phone |
| Kid in two teams | Schedule, channels and roster cover both (`player_me.teams` is already multiple) |
| Coach who is also a parent | Coach app vs parent app modes stay separate (`src/lib/auth/modes.ts`). A DM with their own child is a family thread with the other guardians copied. Coach rights never widen guardian views |
| Siblings share one phone | Use the parent app, or sign out/in. A player login is one athlete |
| Self-joined teen whose guardian has no login | Account active (12+). DMs are refused until a guardian with a login exists (`NO_GUARDIAN`). Channels and schedule are fine |
| Admin unlinks or archives the athlete | `player_accounts` is revoked and the device is signed out |
| Lost phone (managed account) | Guardian taps "Sign out this phone", then re-pairs |

---

## 9. Out of scope
Native apps (PWA install prompt only). Player-to-player chat. Payments by players under 18. Player-uploaded media. Group DMs with several players. Federation/licence data. US launch work beyond the DB clamp.

## 10. Success metrics (DLang, 6 weeks after enablement)
- >= 60% of DLang players aged 12+ active weekly in the player app.
- >= 70% of team events with RSVP 24 h before start (baseline to be measured in January).
- >= 10 camp/PT requests approved by parents for the summer 2027 camps.
- Zero minors invoiced; zero unsupervised adult–minor DMs (DB invariant + weekly audit query).

## 11. Rollout
- The Christmas dead fortnight (~21 Dec – 4 Jan) is for build only; no DLang family communication.
- **Phase 1** (base 31 Jan 2027 / downside 28 Feb): accounts (pairing, invite, approval, revoke), schedule + RSVP, settings, backfill. DLang behind `player_portal`.
- **Phase 2** (base 28 Feb / downside 31 Mar): camp + PT requests with the payer fix (in time for summer-camp registration ~March), and messaging with safeguarding.
- No external club is offered this until DLang has run a full month of phase 2. Gate 2/3 blockers always take priority over this work.

## 12. Work breakdown (3 parallel streams, exclusive file areas)

**Stream A: DB/backend** (backend-db-engineer; payments-engineer reviews the payer fix)
- Owns:
  - `supabase/migrations/20250420109800*`–`109829*`;
  - `tests/db/player_portal*.sql`;
  - `src/lib/player/**` (new: `server.ts`, `actions.ts`, `data.ts`, `validation.ts`, `db.ts`);
  - `src/lib/messaging/{permissions,notify,db}.ts`;
  - `src/lib/public-entry/server.ts` (in-app accept);
  - `src/types/database.ts`;
  - `src/lib/upgrades/catalog.ts` (flag).
- Delivers first, on **day 1**: the RPC signatures and TS types (stub returning typed errors), so B and C can build against them.
- Acceptance: §7 tests green; `npx tsc --noEmit`, `npm run build`, `npm test`, `scripts/db-test.sh` pass.

**Stream B: Player UI** (frontend-engineer + ux-designer)
- Owns:
  - `src/app/(player)/**` (home additions; new `schedule`, `book`, `book/camps`, `book/training`, `messages`, `messages/[id]`, `pair`, `pending`, `account`);
  - `src/components/player/**`;
  - the `player:` block of `src/components/layout/nav-config.ts`;
  - `src/lib/messaging/paths.ts` (player app route);
  - i18n namespace **`playerPortal.*` only**.
- Acceptance: S1 (phone side), S4, S5/S6 (player side), S7 (player side); empty, error and pending states; 390 px; no money shown.

**Stream C: Parent approval UI + emails + admin settings** (frontend-engineer #2 + i18n-localization)
- Owns:
  - `src/app/(parent)/parent/children/[id]/player/**` (pair, invite, approve, revoke, devices);
  - a parent-home approval card component in `src/components/player-access/**`;
  - `src/app/consent/player/[token]/**`;
  - the parent requests inbox `src/app/(parent)/parent/requests/**`;
  - `src/lib/notifications/templates.ts` entries + e-mail templates for approve/notify/request/revoked;
  - `src/app/(admin)/admin/settings/player-app/**`;
  - i18n namespace **`playerAccess.*` only**.
- Acceptance: S1 (guardian side), S2, S3, S5/S6 (approve + pay), S8.

i18n: FR, DE, IT, EN, ES (the 5 catalogs in `src/messages/`). Each stream edits only its own namespace, and the coordinator merges the JSON files. Run `client-keys.generated.ts` regeneration after the merge.

## 13. QA checklist (qa-test-engineer; Playwright at 390×844, FR and EN; synthetic data)
1. Guardian pairs a 9-year-old: QR/code → child context redeems → home shows the week. An expired code shows an error. The 6th wrong code is locked.
2. Guardian invites a 10-year-old by email → child signs in → pending screen. A second guardian approves through the e-mail link → home loads. Consent row has version + approver.
3. 14-year-old invite → active at once → both guardians get the notice. Revoke → child session ends within 1 min. Guardian 2 cannot re-approve.
4. RSVP from player home and schedule. The parent app shows the same RSVP.
5. Player requests a camp → parent card → approve → card/TWINT checkout (test mode) → the invoice payer is the family. The player screen never shows an amount (assert no currency string in the DOM).
6. Player requests PT → parent approves → coach approves → confirmed.
7. Player DM to coach: guardian sees the thread. Coach sends at 22:00 club time → no push until 07:00. Player blocks → coach gets `BLOCKED`. Report → admin alert.
8. Player → another player: no entry point. The direct RPC call gives `NOT_ALLOWED`.
9. Teammate roster shows only first name + initial + number.
10. US test org: approval age setting cannot go below 13; under-13 player has no Messages tab.
11. Cross-tenant: an org-B session using org-A ids/codes gets denials everywhere (UI + RPC).
12. Accessibility: tap targets >= 44 px; RSVP pills keyboard/screen-reader labelled; contrast with the DLang palette and the default theme.

## 14. Questions for the founder (building starts on the defaults)
1. **12–17: notify + one-click revoke, or approval like under-12?** Default: notify + revoke.
2. **Under-12 direct messages with coaches, or team channels only?** Default: DMs allowed, always parent-copied, with quiet hours 21:00–07:00.
3. **Can players reply in team channels?** Default: yes (parents read along). Coaches can turn replies off per channel.
4. **Message retention for threads with minors?** Default: 24 months after the last message (to be validated by privacy).
5. **At 18, who pays?** Default: billing stays with the family until the player chooses "Pay myself". Parents stop being auto-copied on new DMs.
