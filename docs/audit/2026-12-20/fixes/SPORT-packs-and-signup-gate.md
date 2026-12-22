# Sport packs v1 + signup gate (roadmap X10, L11, N13)

Owner: backend-db-engineer. Branches `wave1/sport` and `wave1/leads` (security review fixes, §2b), not pushed. Nothing has been applied to production.

Founder decisions (2026-12-22) applied here:
- No single second sport. Instead, a mix of sport packs, each covering the full range within its sport (clubs, academies, camps, schools).
- Public club signup stays closed on production until the SaaS is ready to sell.

## 1. Sport packs as versioned data

### Schema (`supabase/migrations/20250420108600_sport_packs.sql`)

**Global catalogue.** RLS is on. `SELECT` is open to `anon` and `authenticated`. There are no client write grants or write policies.

| Table | Content |
|---|---|
| `sport_packs` | `code` + `version` (unique), `name_key`, `description_key`, `labels` (fallback jsonb), `kind` (team / individual / multi), `result_format` (score / sets / time / mark / bout / judged), `has_positions`, rubric scale (`rubric_scale_min/max/key`), `is_active` |
| `sport_pack_positions` | positions (none for individual sports) |
| `sport_pack_stats` | `key`, `label_key`, `value_type` (integer, decimal, duration, distance, percentage, boolean), `aggregation` (sum, avg, max, min, last, count), `unit` |
| `sport_pack_session_types` | session or game types, `is_competition`, `default_duration_min` |
| `sport_pack_rubric_skills` | rubric skills, `category` (technical, tactical, physical, mindset, artistic), `skill_tag_category` (offense / defense / iq_mindset, see §1.4) |
| `sport_pack_season_phases` | default season shape (start and end month, Swiss calendar) |
| `sport_pack_events` | events / disciplines: swim events, track and field events, gymnastics apparatus, dance routines, tennis singles / doubles; `measure`, `distance_m` |
| `sport_pack_levels` | progression ladders: belts, gymnastics levels, tennis red / orange / green stages, swim stages |
| `sport_pack_terms` | terminology per term key: the platform keys plus `group` (team / squad / class / group) and `competition` (game / match / meet / competition). Each row holds a catalog word (`termPresets.<word>`) and its English forms. |

**Org selection: `org_sport_packs`.**
- Columns: `org_id` (not null, FK, cascade), `pack_code` and `pack_version` (composite FK to the catalogue, which pins the version), `is_primary` (unique per org).
- Policies:
  - select: `org_id = current_org_id()`. Any member can read, because the shell needs the terms.
  - insert / update / delete: `org_id = current_org_id() and is_admin()`.
  - Plus the restrictive `platform_tenant_isolation` and `platform_suspension_guard` policies.
- `anon` has no grant. The table has an audit trigger.
- A guard trigger refuses a new pin on an inactive version. Existing pins stay valid when a version is retired.

**RPCs**
- `set_org_sport_packs(codes[], primary)` (admins only, org from the session):
  - Replaces the selection.
  - Codes the org already has keep their pinned version. New codes get the latest active version.
  - Accepts 1 to 10 packs.
- `upgrade_org_sport_pack(code)`: an explicit, admin-only upgrade to the latest active version.
- `get_public_sport_pack(org)`: anon-executable. It returns only the primary pack code, its version and its terminology words, which are public-safe. It is added to the anon allowlist in `tests/db/rpc_tenant_isolation.sql`.
- `sport_pack_latest_version(code)` and `sport_pack_code_for_sport(sport)`: helpers. The second maps the legacy `organizations.sport` value to a pack.

**Labels**
- Every row has a `label_key`, resolved through the message catalogs, and a `labels` jsonb fallback (`{"en": ...}`, more locales allowed).
- `packLabel()` uses the catalog when it knows the key. Otherwise it falls back to the row's label for the locale, then English, then the key.
- So **a new pack, or a new version of a pack, is data only**: insert the rows as the database owner or service role. No deploy is needed. Catalog entries can follow in the next release for polished translations.

### Seeded packs (version 1)

| Code | Kind | Content |
|---|---|---|
| `basketball` | team | Same as today: positions PG/SG/SF/PF/C (reusing `participants.positions.*`), 14 box-score stats, game / tournament / camp / private lesson, 12 rubric skills identical to the growth skill-tag defaults |
| `football` | team | 8 positions, goals / assists / cards / saves / clean sheets, Swiss first and second half of the season with a winter break |
| `volleyball` | team | Setter / outside / opposite / middle / libero, set-based results, attack / block / ace / dig stats, beach season |
| `handball` | team | 7 positions, 7-meter goals, 2-minute suspensions |
| `tennis` | individual | No positions, sets / games / aces / double faults / first serve %, singles / doubles / mixed, red / orange / green / yellow-ball stages |
| `swimming` | individual | No positions, 17 timed events, meets and time trials, short-course and long-course seasons, learn-to-swim to competitive-squad levels |
| `athletics` | individual | 19 events (time, distance, height), wind, combined-event points, indoor and outdoor seasons |
| `martial_arts` | individual | Belts white to black, gradings, bouts, kata score |
| `dance_gymnastics` | individual | Levels 1 to 6, apparatus and routines, E / D / total scores, show season |
| `multi_sport` | multi | School / academy: student / teacher / class / lesson / term, PE lessons, fitness tests, autumn and spring semesters |

**Labels and i18n**
- All labels are in en, fr, de, it and es: 278 `sportPacks.*` keys and 7 new `termPresets` words.
- The en-GB and de-CH overlays were regenerated by `i18n:sync`.
- Words that are spelled the same as in English (Basketball, Tennis, Match, Libero, ...) are allow-listed in `scripts/lib/i18n.mjs`.
- `npm run i18n:check -- --strict`: **0 errors, 0 warnings**.

### Terminology wiring (basketball output identical)

- `src/lib/tenant/server.ts`: after `get_public_tenant`, the lookup calls `get_public_sport_pack` (best effort, cached with the tenant).
- `src/lib/tenant/normalize.ts` `rowToTenant` computes the effective terminology as platform defaults, then the primary pack, then **the club's own words**:
  - A term the club renamed always wins.
  - A term left at the platform default takes the pack's word.
- `Tenant.sportPack` (code + version) is new and optional.
- **The basketball pack sets no platform term.** It only sets `group = Team` and `competition = Game`, which are exposed through the data layer. So DLang's terminology is unchanged, whatever DLang has stored.
- Regression tests in `tests/unit/sport-packs.test.ts`:
  - `rowToTenant` with and without the basketball pack gives an identical tenant (apart from `sportPack`), for default and for custom terminology, and identical localised terms in fr, de, it and en.
  - The seed is parsed to prove that basketball sets only `group` and `competition`.
- New pack words (`swimmer`, `instructor`) were added to the localisation map in `terms.ts`, so "Swimmer" shows as "Nageur" / "Schwimmer".

### 1.4 Growth skill tags (reuse of `skill_tags` from 20250420108400)

`growth_install_default_tags()` now installs the tags from the org's primary pack: the rubric rows that have a `skill_tag_category`.
- Without a pack it uses basketball. The basketball rows are exactly the previous hard-coded 12 codes, with the same categories and order (DB test D).
- Football, volleyball and handball map their skills to offense / defense / iq_mindset.
- Individual sports have no mapping, because the production `skill_tags_category_check` only allows those three basketball-shaped categories. For them the function installs nothing. Widening that check (expand step) is a follow-up for the growth module owner.
- `tests/db/prod_drift_capture.sql` re-applies 20250420108400 and expects no function to change. It now excludes `growth_install_default_tags()`, which a later migration redefines on purpose.

### Data layer, settings page, provisioning
- `src/lib/sport-packs/core.ts`: pure helpers (merge, parse, labels, `sportPackCodeForSport` mirroring the SQL; a test checks the mirror).
- `src/lib/data/sport-packs.ts`: `listSportPackCatalogue`, `getOrgSportPacks`, `getSportPackDetail`, `getOrgSportProfile`.
- `src/lib/actions/sport-packs.ts`: `saveOrgSportPacks`, `upgradeOrgSportPack`. These are admin-only and check that the tenant matches the session. They invalidate the tenant cache.
- Admin page `/admin/settings/sport-packs` (a new "Sports" tab in the existing settings nav), built with `SectionCard` and the UI primitives:
  - pack tiles to multi-select, with a primary radio and an "Update to version N" button;
  - a preview of the primary pack: vocabulary, positions, stats, session types, rubric and scale, season months, events, levels.
- Provisioning:
  - `provision_tenant(..., p_sport_packs text[] default null)`. The old 8-argument signature is dropped, so calls stay unambiguous.
  - Without packs, it uses the pack mapped from `p_sport`, if any.
  - The packs are validated and pinned to the latest version. The first one is primary.
  - `provisionTenantAction` and the `tenantSignupSchema` (`sportPacks`) pass them through. The signup form UI still sends the sport only; a multi-select can come with onboarding v2 (X12).

### Backfill
Each existing org whose `organizations.sport` maps to a pack gets that pack as primary.
- Production today is DLang only (`basketball`), so terminology does not change.
- Orgs whose sport has no pack (for example ice hockey) get no pack and keep the default words.

## 2. Signup gate (`supabase/migrations/20250420108700_signup_gate.sql`)

- **`platform_settings`**: key/value. RLS is forced. Only platform admins can read or update it; there are no anon grants. Every change is written to `platform_audit_log`. It is seeded with `public_signup_enabled = false`.
- **`public_signup_enabled()`**: returns a single boolean and is anon-callable (allowlisted).
- **`provision_tenant`**: raises `SIGNUP_CLOSED` while the setting is off, unless the caller is a platform admin. **This database setting is the gate.** A stale page or a direct RPC call with the public anon key cannot get around it.
- **The env flag `PUBLIC_SIGNUP_ENABLED` is UI only.** Per deployment, it decides whether `/signup` shows the signup form or "Book a demo". Setting it to true opens nothing by itself: `provision_tenant` still refuses while the database setting is off. The form is shown only when both are on.
  - `/signup` shows "Book a demo" unless both are on or the visitor is a platform admin.
  - `/signup/complete` redirects back to `/signup`.
  - `provisionTenantAction` refuses early with a translated message (convenience; the database refuses anyway).
- **`platform_leads`**: there is no existing platform-level leads table. `contact_leads` is per club and needs an `org_id`, so a new table was created.
  - RLS is forced. Platform admins can select. Since 109000 there are no client writes at all (update, insert and delete are revoked); changes go through the RPCs in §2b.
  - `platform_lead_submit()` is service-role only and enforces consent. Rate limits: 3 per IP hash per 10 minutes, 10 per day, 200 per hour globally.
  - The server action `src/lib/platform/demo-request.ts` adds a honeypot and a fill-time trap, and stores an HMAC of the IP (never the IP). It returns no data.
  - The form asks people not to include data about children or health.

## 2b. Security review fixes (`supabase/migrations/20250420109000_signup_leads_hardening.sql`)

108600 and 108700 are unchanged. 109000 is additive and idempotent (re-applied twice on a throwaway database).

**Rate limits on the demo form**
- **No IP never skips the check.** A request without an IP hash goes into one shared, small bucket: 2 per 10 minutes and 5 per day across all such requests. A blank hash counts as no hash. Anonymised rows do not count.
- **Trusted IP header.** `clientIpFrom()` (`src/lib/messaging/rate-limit.ts`):
  - On Vercel (env `VERCEL` set), it reads `x-vercel-forwarded-for`, then `x-real-ip`. It never uses a client-sent `x-forwarded-for` there.
  - Elsewhere (local development, self-hosting), it reads `x-real-ip`, then the first `x-forwarded-for`.
  - A value that is not a valid IPv4 or IPv6 address counts as no IP.
  - The change also applies to the club "Contact us" form and the website forms, which use the same helper.
- **Signed render time.**
  - `/signup` renders a token `"<epoch ms>.<HMAC>"` (`issueDemoFormToken()` in `src/lib/platform/demo-request-token.ts`). The form posts it back unchanged as `renderedToken`.
  - `verifyRenderedAt()` rejects a changed time, a forged MAC, another scope or a missing secret. The fill-time trap only trusts a verified time, so a bot cannot choose its own.
- **Lock.** `platform_lead_submit()` takes `pg_advisory_xact_lock(hashtext('platform_lead_submit'))` before counting, so the count and the insert are atomic across concurrent requests. A DB test proves that a second session waits for the lock (dblink).

**IP hash key**
- `env.contactFormSecret()` in `src/lib/env.ts`:
  - It returns `CONTACT_FORM_SECRET`.
  - In production there is no fallback. If the secret is missing, no IP hash is stored (fail closed: shared no-IP bucket), and the demo form refuses requests with the generic error and logs a configuration error.
  - Outside production, `CRON_SECRET` may stand in.
  - The service-role key and the constant fallbacks are removed, including in `hashClientIp`, which now returns null without a secret.
- The existing callers (`src/lib/actions/leads.ts`, `src/lib/actions/site-forms.ts`) use the same accessor. Without a hash they already skip the per-IP count and keep the per-club limits.

**Retention and erasure of `platform_leads`**
- New columns `closed_at` and `anonymised_at`. A trigger sets `closed_at` when a lead is closed and clears it when the lead is reopened. Leads already closed get `updated_at` as their close date.
- An audit trigger writes every insert, update and delete to `platform_audit_log`. It records the lead id, the old and new status and the names of the changed columns, never the values.
- RPCs for platform admins only (they check `is_platform_admin()` in the database; club admins of any org, coaches and anon are refused):
  - `platform_lead_set_status(lead, status)` sets the status and `handled_by`.
  - `platform_lead_erase(lead, 'delete' | 'anonymise')`. Anonymising clears name, email, phone, role, message, IP hash, source and locale. It keeps the club name, sport, country, size band, status and dates.
  - `platform_set_public_signup(enabled)` is the console switch. The existing `platform_settings` trigger audits it with the actor.
- `platform_leads_purge()` deletes closed leads 12 months after closing and never-closed leads 24 months after they arrived. It runs as the service role or a platform admin and writes one audit row with the count.
  - It is wired into the existing daily cron `GET /api/platform/cron/usage` (02:55 UTC, `vercel.json`). A purge failure is logged with its error code only and does not fail the usage capture.
- **Consent text.** It now says the data is deleted at the latest 12 months after the request is closed, and it links to a privacy notice (`signupGate.demo.privacyLink`, in en, fr, de, it and es).
  - The link uses env `PLATFORM_PRIVACY_URL` when it is set. Otherwise it points to `/legal/<tenant of the request host>/privacy`.

**Leads inbox: `/platform/leads`**
- The page is in the platform console, with a "Leads" entry in the nav. It follows the pattern of the tenants and plans pages.
- It lists date, club (with country and size band), sport, contact (name, role, email, phone, and the message in a collapsible block) and status (new / contacted / closed).
- Changing the status, anonymising and deleting go through `src/lib/platform/lead-actions.ts`. Each action re-checks the platform admin, then calls the RPC under the operator's own session. Anonymise and delete ask for confirmation.
- The signup switch shows the database setting and the deployment's env flag, and explains that the database setting is the gate. Opening or closing asks for confirmation and is audited.
- Access: the `(platform)` layout calls `requirePlatformAdmin()` (everyone else gets a 404), and the data helpers check it again. RLS limits the table to platform admins.

**Notification**
- After a lead is stored, `notifySalesOfLead()` (`src/lib/platform/lead-notify.ts`, run in `after()`) emails `PLATFORM_SALES_EMAIL` through the existing Resend helper.
- The email holds only the club name, sport, country and size band, plus a link to `/platform/leads`. The contact person's name, email, phone and message stay in the console.
- If the address is unset or invalid, it skips quietly. It never logs lead data: on error it logs only the error code.
- The wording comes from the catalogs (`platformLeads.email.*`).

**Suspended clubs**
- `set_org_sport_packs()` and `upgrade_org_sport_pack()` raise `ORG_SUSPENDED` for an org in `suspended_org_ids()`. They are SECURITY DEFINER, so the restrictive suspension policy did not cover them.

## 3. Tests and results

| Check | Result |
|---|---|
| `PGPASSWORD=postgres PGHOST=localhost PGUSER=postgres DB_TEST_PREFIX=zzSP bash scripts/db-test.sh` | **82 suites, 6654 assertions, 115 migrations: all pass**. The new suite `tests/db/sport_packs_signup_gate.sql` has 90 assertions. |
| Same, after 109000 (`DB_TEST_PREFIX=zzL`) | **84 suites, 6746 assertions, 117 migrations: all pass**. The new suite `tests/db/signup_leads_hardening.sql` has 61 assertions. |
| 108600 + 108700 + 109000 in one transaction (`psql -1`) on a database at 108500 | pass; `provision_tenant` has exactly one overload afterwards |
| `npx vitest run` after 109000 | 118 files, 1779 tests pass (new: `tests/unit/demo-request-hardening.test.ts`) |
| Migration re-applied twice on a throwaway DB | idempotent |
| `npx vitest run` | 114 files, 1734 tests pass (new: `tests/unit/sport-packs.test.ts`, `tests/unit/signup-gate.test.ts`) |
| `npx tsc --noEmit` | pass |
| `npm run i18n:check -- --strict` | 0 errors, 0 warnings |
| `npm run build` | pass (`/admin/settings/sport-packs` and `/signup` built) |

The new DB suite covers:
- The catalogue is readable by anon and authenticated users. It is not writable by club admins or anon (insert, update, delete).
- Completeness of every pack. Basketball positions equal `POSITION_SUGGESTIONS`.
- Org selection:
  - same-org read for admin, coach and guardian;
  - admin-only writes;
  - **cross-tenant denial** on insert, update, delete and the RPC;
  - wrong role (coach, finance, guardian) denied;
  - anon denied;
  - the version pin is kept on save, the upgrade is opt-in, and a retired version keeps its existing pins but refuses new ones.
- Terminology (basketball changes no platform term; football: player / match).
- Growth tags identical to the old defaults.
- Signup gate:
  - closed by default;
  - public and anon provisioning refused;
  - club admins cannot open it;
  - a platform admin provisions while it is closed, with packs;
  - opening is audited;
  - open: the pack comes from the sport, and an unknown pack is refused.
- Leads: service role only, consent, rate limit, platform admins read, club admins and anon do not.

`tests/db/signup_leads_hardening.sql` (109000) covers:
- the shared no-IP bucket (10-minute and daily caps, a blank hash counts as none, anonymised rows do not count), and the per-IP bucket unchanged;
- the lock: the submit holds the advisory lock until commit, and a second session (dblink) blocks on it and stores nothing;
- the inbox RPCs (status, anonymise, delete, signup switch): platform admin allowed; club admins of org A and **org B (cross-tenant)**, a coach, anon and the bare service role refused; direct table writes refused even for platform admins; every change audited with no personal data in the log;
- the purge: closed for more than 12 months and never closed for more than 24 months are removed, the rest is kept; club admins and anon cannot run it;
- suspended-org refusal for both sport-pack RPCs, and that they work again after reactivation;
- `provision_tenant` has exactly one overload.

`tests/unit/demo-request-hardening.test.ts` covers the HMAC render time (round trip, tampering, scope, secret, expiry, bot check), the IP header parsing (Vercel and elsewhere, spoofed `x-forwarded-for`, invalid values), the secret accessor (no fallback in production, never the service-role key) and `PLATFORM_SALES_EMAIL`.

Existing suites that provision tenants (`testing/platform_saas_test.sql`, `tests/db/messaging_tenant_hardening.sql`) now open the gate at the top, because they test the open state.

## 4. Production rollout (founder approval required; not done)

1. **Merge** `wave1/sport` and `wave1/leads`. The migrations come after `20250420108500`.
2. **Before applying, take a backup.** Confirm that production has `skill_tags` (20250420108400) and the 108100 `provision_tenant`.
3. **Set the environment** on production before the deploy:
   - `CONTACT_FORM_SECRET`: a new random value (`openssl rand -hex 32`). Without it the demo form refuses requests and no IP hash is stored.
   - `PLATFORM_SALES_EMAIL`: the inbox for new-lead emails (optional).
   - `PLATFORM_PRIVACY_URL`: the operator's privacy notice (optional; see §6).
   - `PUBLIC_SIGNUP_ENABLED` unset or false. Set it to true on staging and demo only.
4. **Apply the three migrations in one transaction**, so production never sees the sport packs without the gate, or the gate without the hardening:
   ```sh
   psql "$PROD_DB_URL" -v ON_ERROR_STOP=1 -1 \
     -f supabase/migrations/20250420108600_sport_packs.sql \
     -f supabase/migrations/20250420108700_signup_gate.sql \
     -f supabase/migrations/20250420109000_signup_leads_hardening.sql
   ```
   (Or paste the three files, in this order, between `begin;` and `commit;` in the SQL editor.)
5. **Check, in the same session, before you consider it done:**
   - `select count(*) from pg_proc where proname = 'provision_tenant' and pronamespace = 'public'::regnamespace;` returns **exactly 1**. If it returns 2, an old overload survived, and PostgREST calls would be ambiguous. Drop the extra signature in a new migration.
   - `select code, version from sport_packs;` returns 10 rows.
   - `select o.slug, x.pack_code from org_sport_packs x join organizations o on o.id = x.org_id;` shows DLang on `basketball`.
   - `select public.public_signup_enabled();` returns false.
   - `select has_table_privilege('authenticated', 'public.platform_leads', 'update');` returns false.
6. **Deploy the app**, then:
   - Signed out, `/signup` shows "Book a demo" with the privacy link. Send one synthetic request: it appears in `/platform/leads`, the sales email arrives, and `platform_audit_log` has a `platform_lead.insert` row. Then delete the test lead from the inbox.
   - The DLang admin shell shows the same words as before; spot-check `/admin/athletes`, `/admin/programs` and the parent home in fr.
   - Call `/api/platform/cron/usage` once with the cron secret: the response has `leadsPurged`.
7. **Open signup later (gate 4.2).** A platform admin uses the switch in `/platform/leads`, which is audited. Set `PUBLIC_SIGNUP_ENABLED=true` on that deployment so the form is shown.

## 5. Rollback

- **App only:** redeploy the previous build.
  - The old `/signup` form would then call `provision_tenant` with 8 arguments. PostgREST matches the 9-argument function because `p_sport_packs` has a default.
  - The database gate still holds, so signup stays closed.
  - The old demo form sends `renderedAt` and no IP-trusting changes. It still works against 109000: `platform_lead_submit` keeps its signature. The old console has no inbox; leads stay readable with SQL.
- **Close signup at once:** the switch in `/platform/leads`, or `select public.platform_set_public_signup(false);` as a platform admin, or `update public.platform_settings set value = 'false'::jsonb where key = 'public_signup_enabled';` as the owner.
- **Reopen signup quickly:** the same switch set to true. Use this only if the founder decides to.
- **Database** (only if needed; everything is additive, so it is safe to leave in place):
  - Undo 109000 without losing data, in a new migration:
    ```sql
    -- platform admins may update leads directly again (108700 behaviour)
    create policy platform_leads_update on public.platform_leads for update to authenticated
      using (public.is_platform_admin()) with check (public.is_platform_admin());
    grant update on public.platform_leads to authenticated;
    -- the 108700 platform_lead_submit and the 108600 sport-pack RPCs: re-run those
    -- function definitions from the original files
    ```
    The new columns, triggers and RPCs can stay. Dropping them is a contract step for a later release.
  - Gate and packs, as before:
    ```sql
    update public.platform_settings set value = 'true'::jsonb where key = 'public_signup_enabled'; -- or recreate the 108100 provision_tenant
    delete from public.org_sport_packs; -- terminology falls back to the club's own words
    ```
  - Dropping the tables is a contract step for a later release. It needs a new migration that restores the 8-argument `provision_tenant` and the 108400 `growth_install_default_tags`.
  - `platform_leads` holds personal data (name, email). Before dropping it, export or delete it under the retention rule (§2b).

## 6. Follow-ups and hand-offs

- **security-reviewer:** the three migrations, and the new anon-executable functions `get_public_sport_pack` and `public_signup_enabled`. For 109000, the new authenticated RPCs `platform_lead_set_status`, `platform_lead_erase`, `platform_leads_purge` and `platform_set_public_signup`, and the changed `clientIpFrom()`, which the club contact forms also use.
- **privacy-compliance-officer:**
  - `platform_leads` is personal data of adults (prospects). The retention rule is now implemented (§2b): 12 months after closing, 24 months if never closed, with delete or anonymise on request. Please confirm it.
  - Review the new consent wording in `signupGate.demo.consent` (it now promises the 12-month deletion).
  - **Privacy notice:** there is no platform-level (operator) privacy notice page yet. Until `PLATFORM_PRIVACY_URL` is set, the link points to the legal page of the tenant that serves the request host, whose notice is written for club members, not prospects. A notice for the operator is needed before the form is promoted.
  - The new-lead email contains no contact details (club name, sport, country, size only).
- **frontend-engineer:**
  - New types in `src/types/database.ts`.
  - Signup form multi-select of packs (X12).
  - Use `getOrgSportProfile()` for the group and competition words, positions, stats and the rubric (X11 evaluations).
- **platform console:** done in §2b (leads inbox, signup switch, email notification). Like the rest of the console, its text is English only and not in the catalogs.
- **growth module owner:** widen `skill_tags_category_check` (expand) so that individual-sport packs can install tags.
- **Known limitation:** `provision_tenant` still refuses callers who already belong to a club (`ALREADY_MEMBER`). That applies to platform admins too, so a platform admin who is also a DLang member cannot provision with that login.
