# Sport packs v1 + signup gate (roadmap X10, L11, N13)

Owner: backend-db-engineer. Branch `wave1/sport`, not pushed. Nothing has been applied to production.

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
- **`provision_tenant`**: raises `SIGNUP_CLOSED` while the setting is off, unless the caller is a platform admin. This is the real boundary, so a stale page or a direct RPC call cannot get around it.
- **The app needs both switches**: env `PUBLIC_SIGNUP_ENABLED=true` (documented in `.env.example`, default false) **and** the database setting.
  - `/signup` shows "Book a demo" unless signup is open or the visitor is a platform admin.
  - `/signup/complete` redirects back to `/signup`.
  - `provisionTenantAction` refuses with a translated message.
- **`platform_leads`**: there is no existing platform-level leads table. `contact_leads` is per club and needs an `org_id`, so a new table was created.
  - RLS is forced. Platform admins can select and update. There are no client inserts.
  - `platform_lead_submit()` is service-role only and enforces consent. Rate limits: 3 per IP hash per 10 minutes, 10 per day, 200 per hour globally.
  - The server action `src/lib/platform/demo-request.ts` adds a honeypot and a fill-time trap, and stores an HMAC of the IP (never the IP). It returns no data.
  - The form asks people not to include data about children or health.

## 3. Tests and results

| Check | Result |
|---|---|
| `PGPASSWORD=postgres PGHOST=localhost PGUSER=postgres DB_TEST_PREFIX=zzSP bash scripts/db-test.sh` | **82 suites, 6654 assertions, 115 migrations: all pass**. The new suite `tests/db/sport_packs_signup_gate.sql` has 90 assertions. |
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

Existing suites that provision tenants (`testing/platform_saas_test.sql`, `tests/db/messaging_tenant_hardening.sql`) now open the gate at the top, because they test the open state.

## 4. Production rollout (founder approval required; not done)

1. **Merge.** The migrations come after `20250420108400`. Apply them in order: `20250420108600_sport_packs.sql`, then `20250420108700_signup_gate.sql`.
2. **Before applying, take a backup.** Confirm that production has `skill_tags` (20250420108400) and the 108100 `provision_tenant`.
3. **Deploy the app** with `PUBLIC_SIGNUP_ENABLED` unset or false on production. Set it to true on staging and demo only.
4. **Apply the migrations** to production (SQL editor or CI), then verify:
   - `select code, version from sport_packs;` returns 10 rows.
   - `select o.slug, x.pack_code from org_sport_packs x join organizations o on o.id = x.org_id;` shows DLang on `basketball`.
   - `select public.public_signup_enabled();` returns false.
   - Signed out, `/signup` shows "Book a demo".
   - The DLang admin shell shows the same words as before; spot-check `/admin/athletes`, `/admin/programs` and the parent home in fr.
5. **Open signup later (gate 4.2).** A platform admin runs `update platform_settings set value = 'true' where key = 'public_signup_enabled';` and the environment sets `PUBLIC_SIGNUP_ENABLED=true`.

## 5. Rollback

- **App only:** redeploy the previous build.
  - The old `/signup` form would then call `provision_tenant` with 8 arguments. PostgREST matches the new 9-argument function because `p_sport_packs` has a default.
  - The database gate still holds, so signup stays closed.
- **Reopen signup quickly:** set the database setting to true. Use this only if the founder decides to.
- **Database** (only if needed; additive, so it is safe to leave in place):
  ```sql
  -- signup gate
  update public.platform_settings set value = 'true'::jsonb where key = 'public_signup_enabled'; -- or recreate the 108100 provision_tenant
  -- sport packs: terminology falls back to the club's own words when no primary pack exists
  delete from public.org_sport_packs;
  ```
  - Dropping the tables is a contract step for a later release. It needs a new migration that restores the 8-argument `provision_tenant` and the 108400 `growth_install_default_tags`.
  - `platform_leads` holds personal data (name, email). Export or delete it according to the privacy officer's retention rule before dropping it.

## 6. Follow-ups and hand-offs

- **security-reviewer:** both migrations, and the new anon-executable functions `get_public_sport_pack` and `public_signup_enabled`.
- **privacy-compliance-officer:**
  - `platform_leads` is personal data of adults (prospects). A retention rule is needed; the proposal is to delete or anonymise 12 months after the lead is closed.
  - Review the consent wording in `signupGate.demo.consent`.
- **frontend-engineer:**
  - New types in `src/types/database.ts`.
  - Signup form multi-select of packs (X12).
  - Use `getOrgSportProfile()` for the group and competition words, positions, stats and the rubric (X11 evaluations).
- **platform console:** a leads inbox and a signup toggle UI. Today these are SQL only, and a platform admin is not notified of a new lead.
- **growth module owner:** widen `skill_tags_category_check` (expand) so that individual-sport packs can install tags.
- **Known limitation:** `provision_tenant` still refuses callers who already belong to a club (`ALREADY_MEMBER`). That applies to platform admins too, so a platform admin who is also a DLang member cannot provision with that login.
