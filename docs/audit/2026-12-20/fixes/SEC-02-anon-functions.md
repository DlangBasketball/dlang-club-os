# SEC-02: SECURITY DEFINER functions executable by `anon` (production)

Date: 2026-12-20. Source: read-only catalog query on production (no table data):

```sql
select p.oid::regprocedure, p.prorettype::regtype
  from pg_proc p join pg_namespace n on n.oid = p.pronamespace
 where n.nspname = 'public' and p.prosecdef and has_function_privilege('anon', p.oid, 'execute');
```

Result before the fix: **106** functions (58 trigger functions, 48 callable functions).
Local Supabase before: 94; local after applying `20250420107900_public_entry_hardening.sql`: **36**.
Production after applying the migration (expected): **46** (106 - 58 triggers - `register_public` - `billing_entity_set_online_payments`).

Why the gap exists: Supabase's default privileges grant EXECUTE on every new function in `public` to `anon`,
`authenticated` and `service_role` explicitly. `revoke all ... from public` in a migration does not remove that
explicit `anon` grant. The test harness (`testing/supabase_stub.sql`) has no such default privileges, so
`tests/db/rpc_tenant_isolation.sql` (allow-list check) passes in CI while production differs.

## What the migration revokes (certain never to be called anonymously)

| Group | Count | Reason |
|---|---|---|
| `register_public(jsonb)` | 1 | Called only through the service-role client (`src/lib/actions/registration.ts`). Revoked from `public`, `anon` and `authenticated`; the body now also refuses non-service callers. |
| `billing_entity_set_online_payments(uuid,boolean)` | 1 | Admin-only mutation (`current_org_id()` + `is_admin()`). **Production drift**: this function exists in production but in no repo migration and no `src` caller. Revoked from `public`, `anon` (guarded with `to_regprocedure`, so the migration also runs where it does not exist). |
| SECURITY DEFINER trigger functions | 58 | Cannot be invoked as an RPC ("trigger functions can only be called as triggers"), and Postgres does not check EXECUTE when a trigger fires (verified on Postgres 16 in a throwaway DB: a role without EXECUTE inserted into a table whose BEFORE trigger is a revoked SECURITY DEFINER function, and the trigger ran; the full DB suite (76 suites) passes with the revocation in place). Revoked from `public`, `anon` by a loop over `pg_proc where prorettype = 'trigger'`. |

## What stays executable by `anon`, and why

### Public by design (allow-list)

Called with the anon key or a server client without a session on public pages:

| Function | Caller |
|---|---|
| `get_public_tenant(text,text)` | `src/lib/tenant/server.ts` (tenant resolution of every public request) |
| `is_slug_available(text)` | `src/lib/platform/signup-actions.ts` (club sign-up, visitor not signed in) |
| `training_public_catalog(text,timestamptz,timestamptz)` | `src/lib/training/data.ts` (public training page) |
| `website_embed_origins(text,text)` | `src/lib/website/embed-csp.ts` (REST call with the anon key for the CSP header) |
| `site_is_live`, `site_public_settings`, `site_public_page`, `site_public_pages`, `site_public_post`, `site_public_posts`, `site_public_redirect` | `src/lib/site/server.ts` (public club website; published content only, `tests/db/site.sql`) |

### RLS helpers (keep for now; follow-up)

`current_org_id`, `current_user_email`, `current_coach_id`, `current_active_mode`, `has_role`, `is_admin`, `is_finance`,
`is_any_guardian`, `is_platform_admin`, `is_org_admin`, `is_guardian_of_athlete`, `is_guardian_of_family`,
`is_invoice_payer`, `coach_can_access_athlete`, `coach_coaches_program`, `coach_coaches_team`,
`coach_leads_attendance_session`, `guardian_has_athlete_in_program`, `guardian_has_athlete_on_team`,
`can_manage_event`, `can_read_event`, `event_team`, `mode_allows_role`, `mode_allows_scope`, `suspended_org_ids`,
`my_coach_program_ids`, `my_coach_team_ids`, `my_coached_athlete_ids`, `my_guarded_athlete_ids`,
`my_guarded_family_ids`, `my_guardian_program_ids`, `my_guardian_team_ids`, `my_linked_athlete_ids`,
`my_readable_event_ids`, `my_viewer_session_ids` (35).

These are used in RLS policies that apply `TO public` (catalog check on production `pg_policies`: for example
`my_guarded_family_ids` appears in 33 policies, all `{public}`; `my_coached_athlete_ids` in 33, 26 of them `{public}`). When
an anonymous request reads such a table, Postgres may evaluate the helper as `anon`; without EXECUTE the read
fails with "permission denied for function" instead of returning no rows. They all return false / empty / null
without `auth.uid()`, so the exposure is "can call a function that answers no". They are **not** revoked here.

Recommended follow-up (P2, backend-db-engineer, then security-reviewer):
1. Re-scope the policies that use these helpers to `TO authenticated` (tables with no anonymous use), table by table.
2. Then revoke `anon` EXECUTE on the helpers and add them to a deny list in `tests/db/rpc_tenant_isolation.sql`.
3. Add `alter default privileges for role postgres in schema public revoke execute on functions from anon;`
   so new functions are not anon-executable by default (every public RPC must then grant `anon` explicitly,
   which the existing public RPC migrations already do).
4. Make the CI stub mirror Supabase's default grants (grant EXECUTE to `anon` by default) so
   `rpc_tenant_isolation.sql` catches this class of gap before production.

## Full classification (production, 106 rows)

| Function | Classification | Reason / caller |
|---|---|---|
| register_public(jsonb) | REVOKED (anon + authenticated) | Public form calls it with the service-role client only (src/lib/actions/registration.ts). Now also checks is_service_caller(). |
| billing_entity_set_online_payments(uuid,boolean) | REVOKED (anon) | Admin-only mutation (requires current_org_id() + is_admin()). Not in the repo (prod-only, created outside the migrations); no anon or src caller. |
| get_public_tenant(text,text) | KEEP: public by design | src/lib/tenant/server.ts (anon client: tenant resolution on every public request) |
| is_slug_available(text) | KEEP: public by design | src/lib/platform/signup-actions.ts (server client, visitor not signed in on club sign-up) |
| site_is_live(uuid) | KEEP: public by design | used inside the site_public_* functions (public club website) |
| site_public_page(uuid,text) | KEEP: public by design | src/lib/site/server.ts |
| site_public_pages(uuid) | KEEP: public by design | src/lib/site/server.ts |
| site_public_post(uuid,text) | KEEP: public by design | src/lib/site/server.ts |
| site_public_posts(uuid,integer,integer,text) | KEEP: public by design | src/lib/site/server.ts |
| site_public_redirect(uuid,text) | KEEP: public by design | src/lib/site/server.ts |
| site_public_settings(uuid) | KEEP: public by design | src/lib/site/server.ts (public club website) |
| training_public_catalog(text,timestamp with time zone,timestamp with time zone) | KEEP: public by design | src/lib/training/data.ts (server client on the public training page) |
| website_embed_origins(text,text) | KEEP: public by design | src/lib/website/embed-csp.ts (REST call with the anon key, CSP header) |
| can_manage_event(uuid) | KEEP for now: RLS helper | Referenced by RLS policies granted TO public (anon evaluates them on any anon read of those tables); returns false / empty without auth.uid(). Revoke only after those policies are scoped TO authenticated. |
| can_read_event(uuid) | KEEP for now: RLS helper | Referenced by RLS policies granted TO public (anon evaluates them on any anon read of those tables); returns false / empty without auth.uid(). Revoke only after those policies are scoped TO authenticated. |
| coach_can_access_athlete(uuid) | KEEP for now: RLS helper | Referenced by RLS policies granted TO public (anon evaluates them on any anon read of those tables); returns false / empty without auth.uid(). Revoke only after those policies are scoped TO authenticated. |
| coach_coaches_program(uuid) | KEEP for now: RLS helper | Referenced by RLS policies granted TO public (anon evaluates them on any anon read of those tables); returns false / empty without auth.uid(). Revoke only after those policies are scoped TO authenticated. |
| coach_coaches_team(uuid) | KEEP for now: RLS helper | Referenced by RLS policies granted TO public (anon evaluates them on any anon read of those tables); returns false / empty without auth.uid(). Revoke only after those policies are scoped TO authenticated. |
| coach_leads_attendance_session(uuid) | KEEP for now: RLS helper | Referenced by RLS policies granted TO public (anon evaluates them on any anon read of those tables); returns false / empty without auth.uid(). Revoke only after those policies are scoped TO authenticated. |
| current_active_mode() | KEEP for now: RLS helper | Referenced by RLS policies granted TO public (anon evaluates them on any anon read of those tables); returns false / empty without auth.uid(). Revoke only after those policies are scoped TO authenticated. |
| current_coach_id() | KEEP for now: RLS helper | Referenced by RLS policies granted TO public (anon evaluates them on any anon read of those tables); returns false / empty without auth.uid(). Revoke only after those policies are scoped TO authenticated. |
| current_org_id() | KEEP for now: RLS helper | Referenced by RLS policies granted TO public (anon evaluates them on any anon read of those tables); returns false / empty without auth.uid(). Revoke only after those policies are scoped TO authenticated. |
| current_user_email() | KEEP for now: RLS helper | Referenced by RLS policies granted TO public (anon evaluates them on any anon read of those tables); returns false / empty without auth.uid(). Revoke only after those policies are scoped TO authenticated. |
| event_team(uuid) | KEEP for now: RLS helper | Referenced by RLS policies granted TO public (anon evaluates them on any anon read of those tables); returns false / empty without auth.uid(). Revoke only after those policies are scoped TO authenticated. |
| guardian_has_athlete_in_program(uuid) | KEEP for now: RLS helper | Referenced by RLS policies granted TO public (anon evaluates them on any anon read of those tables); returns false / empty without auth.uid(). Revoke only after those policies are scoped TO authenticated. |
| guardian_has_athlete_on_team(uuid) | KEEP for now: RLS helper | Referenced by RLS policies granted TO public (anon evaluates them on any anon read of those tables); returns false / empty without auth.uid(). Revoke only after those policies are scoped TO authenticated. |
| has_role(app_role) | KEEP for now: RLS helper | Referenced by RLS policies granted TO public (anon evaluates them on any anon read of those tables); returns false / empty without auth.uid(). Revoke only after those policies are scoped TO authenticated. |
| is_admin() | KEEP for now: RLS helper | Referenced by RLS policies granted TO public (anon evaluates them on any anon read of those tables); returns false / empty without auth.uid(). Revoke only after those policies are scoped TO authenticated. |
| is_any_guardian() | KEEP for now: RLS helper | Referenced by RLS policies granted TO public (anon evaluates them on any anon read of those tables); returns false / empty without auth.uid(). Revoke only after those policies are scoped TO authenticated. |
| is_finance() | KEEP for now: RLS helper | Referenced by RLS policies granted TO public (anon evaluates them on any anon read of those tables); returns false / empty without auth.uid(). Revoke only after those policies are scoped TO authenticated. |
| is_guardian_of_athlete(uuid) | KEEP for now: RLS helper | Referenced by RLS policies granted TO public (anon evaluates them on any anon read of those tables); returns false / empty without auth.uid(). Revoke only after those policies are scoped TO authenticated. |
| is_guardian_of_family(uuid) | KEEP for now: RLS helper | Referenced by RLS policies granted TO public (anon evaluates them on any anon read of those tables); returns false / empty without auth.uid(). Revoke only after those policies are scoped TO authenticated. |
| is_invoice_payer(uuid) | KEEP for now: RLS helper | Referenced by RLS policies granted TO public (anon evaluates them on any anon read of those tables); returns false / empty without auth.uid(). Revoke only after those policies are scoped TO authenticated. |
| is_org_admin(uuid) | KEEP for now: RLS helper | Referenced by RLS policies granted TO public (anon evaluates them on any anon read of those tables); returns false / empty without auth.uid(). Revoke only after those policies are scoped TO authenticated. |
| is_platform_admin() | KEEP for now: RLS helper | Referenced by RLS policies granted TO public (anon evaluates them on any anon read of those tables); returns false / empty without auth.uid(). Revoke only after those policies are scoped TO authenticated. |
| mode_allows_role(app_role) | KEEP for now: RLS helper | Referenced by RLS policies granted TO public (anon evaluates them on any anon read of those tables); returns false / empty without auth.uid(). Revoke only after those policies are scoped TO authenticated. |
| mode_allows_scope(text) | KEEP for now: RLS helper | Referenced by RLS policies granted TO public (anon evaluates them on any anon read of those tables); returns false / empty without auth.uid(). Revoke only after those policies are scoped TO authenticated. |
| my_coach_program_ids() | KEEP for now: RLS helper | Referenced by RLS policies granted TO public (anon evaluates them on any anon read of those tables); returns false / empty without auth.uid(). Revoke only after those policies are scoped TO authenticated. |
| my_coach_team_ids() | KEEP for now: RLS helper | Referenced by RLS policies granted TO public (anon evaluates them on any anon read of those tables); returns false / empty without auth.uid(). Revoke only after those policies are scoped TO authenticated. |
| my_coached_athlete_ids() | KEEP for now: RLS helper | Referenced by RLS policies granted TO public (anon evaluates them on any anon read of those tables); returns false / empty without auth.uid(). Revoke only after those policies are scoped TO authenticated. |
| my_guarded_athlete_ids() | KEEP for now: RLS helper | Referenced by RLS policies granted TO public (anon evaluates them on any anon read of those tables); returns false / empty without auth.uid(). Revoke only after those policies are scoped TO authenticated. |
| my_guarded_family_ids() | KEEP for now: RLS helper | Referenced by RLS policies granted TO public (anon evaluates them on any anon read of those tables); returns false / empty without auth.uid(). Revoke only after those policies are scoped TO authenticated. |
| my_guardian_program_ids() | KEEP for now: RLS helper | Referenced by RLS policies granted TO public (anon evaluates them on any anon read of those tables); returns false / empty without auth.uid(). Revoke only after those policies are scoped TO authenticated. |
| my_guardian_team_ids() | KEEP for now: RLS helper | Referenced by RLS policies granted TO public (anon evaluates them on any anon read of those tables); returns false / empty without auth.uid(). Revoke only after those policies are scoped TO authenticated. |
| my_linked_athlete_ids(text) | KEEP for now: RLS helper | Referenced by RLS policies granted TO public (anon evaluates them on any anon read of those tables); returns false / empty without auth.uid(). Revoke only after those policies are scoped TO authenticated. |
| my_readable_event_ids() | KEEP for now: RLS helper | Referenced by RLS policies granted TO public (anon evaluates them on any anon read of those tables); returns false / empty without auth.uid(). Revoke only after those policies are scoped TO authenticated. |
| my_viewer_session_ids() | KEEP for now: RLS helper | Referenced by RLS policies granted TO public (anon evaluates them on any anon read of those tables); returns false / empty without auth.uid(). Revoke only after those policies are scoped TO authenticated. |
| suspended_org_ids() | KEEP for now: RLS helper | Referenced by RLS policies granted TO public (anon evaluates them on any anon read of those tables); returns false / empty without auth.uid(). Revoke only after those policies are scoped TO authenticated. |
| accounting_lock_expenses() | REVOKED (trigger) | Trigger function: cannot be called as an RPC; EXECUTE is not checked when a trigger fires (verified on PG16 and by the full DB suite). |
| accounting_lock_invoice_items() | REVOKED (trigger) | Trigger function: cannot be called as an RPC; EXECUTE is not checked when a trigger fires (verified on PG16 and by the full DB suite). |
| accounting_lock_invoices() | REVOKED (trigger) | Trigger function: cannot be called as an RPC; EXECUTE is not checked when a trigger fires (verified on PG16 and by the full DB suite). |
| accounting_lock_payments() | REVOKED (trigger) | Trigger function: cannot be called as an RPC; EXECUTE is not checked when a trigger fires (verified on PG16 and by the full DB suite). |
| alumni_audit() | REVOKED (trigger) | Trigger function: cannot be called as an RPC; EXECUTE is not checked when a trigger fires (verified on PG16 and by the full DB suite). |
| alumni_child_guard() | REVOKED (trigger) | Trigger function: cannot be called as an RPC; EXECUTE is not checked when a trigger fires (verified on PG16 and by the full DB suite). |
| alumni_guard() | REVOKED (trigger) | Trigger function: cannot be called as an RPC; EXECUTE is not checked when a trigger fires (verified on PG16 and by the full DB suite). |
| applied_discounts_family_support_guard() | REVOKED (trigger) | Trigger function: cannot be called as an RPC; EXECUTE is not checked when a trigger fires (verified on PG16 and by the full DB suite). |
| audit_logs_acting_mode() | REVOKED (trigger) | Trigger function: cannot be called as an RPC; EXECUTE is not checked when a trigger fires (verified on PG16 and by the full DB suite). |
| audit_trigger() | REVOKED (trigger) | Trigger function: cannot be called as an RPC; EXECUTE is not checked when a trigger fires (verified on PG16 and by the full DB suite). |
| bootstrap_org_compliance() | REVOKED (trigger) | Trigger function: cannot be called as an RPC; EXECUTE is not checked when a trigger fires (verified on PG16 and by the full DB suite). |
| carpool_post_guard() | REVOKED (trigger) | Trigger function: cannot be called as an RPC; EXECUTE is not checked when a trigger fires (verified on PG16 and by the full DB suite). |
| committee_child_guard() | REVOKED (trigger) | Trigger function: cannot be called as an RPC; EXECUTE is not checked when a trigger fires (verified on PG16 and by the full DB suite). |
| contracts_guard() | REVOKED (trigger) | Trigger function: cannot be called as an RPC; EXECUTE is not checked when a trigger fires (verified on PG16 and by the full DB suite). |
| development_same_org_guard() | REVOKED (trigger) | Trigger function: cannot be called as an RPC; EXECUTE is not checked when a trigger fires (verified on PG16 and by the full DB suite). |
| dunning_pause_same_org() | REVOKED (trigger) | Trigger function: cannot be called as an RPC; EXECUTE is not checked when a trigger fires (verified on PG16 and by the full DB suite). |
| enforce_same_org_refs() | REVOKED (trigger) | Trigger function: cannot be called as an RPC; EXECUTE is not checked when a trigger fires (verified on PG16 and by the full DB suite). |
| evaluation_scores_rollup() | REVOKED (trigger) | Trigger function: cannot be called as an RPC; EXECUTE is not checked when a trigger fires (verified on PG16 and by the full DB suite). |
| evaluation_scores_validate() | REVOKED (trigger) | Trigger function: cannot be called as an RPC; EXECUTE is not checked when a trigger fires (verified on PG16 and by the full DB suite). |
| external_reimbursements_same_org() | REVOKED (trigger) | Trigger function: cannot be called as an RPC; EXECUTE is not checked when a trigger fires (verified on PG16 and by the full DB suite). |
| family_consent_events_guard() | REVOKED (trigger) | Trigger function: cannot be called as an RPC; EXECUTE is not checked when a trigger fires (verified on PG16 and by the full DB suite). |
| family_members_apply_invite() | REVOKED (trigger) | Trigger function: cannot be called as an RPC; EXECUTE is not checked when a trigger fires (verified on PG16 and by the full DB suite). |
| finance_same_org_guard() | REVOKED (trigger) | Trigger function: cannot be called as an RPC; EXECUTE is not checked when a trigger fires (verified on PG16 and by the full DB suite). |
| form_submissions_guard() | REVOKED (trigger) | Trigger function: cannot be called as an RPC; EXECUTE is not checked when a trigger fires (verified on PG16 and by the full DB suite). |
| forms_audit_trigger() | REVOKED (trigger) | Trigger function: cannot be called as an RPC; EXECUTE is not checked when a trigger fires (verified on PG16 and by the full DB suite). |
| forms_same_org_guard() | REVOKED (trigger) | Trigger function: cannot be called as an RPC; EXECUTE is not checked when a trigger fires (verified on PG16 and by the full DB suite). |
| forms_version_guard() | REVOKED (trigger) | Trigger function: cannot be called as an RPC; EXECUTE is not checked when a trigger fires (verified on PG16 and by the full DB suite). |
| game_results_guard() | REVOKED (trigger) | Trigger function: cannot be called as an RPC; EXECUTE is not checked when a trigger fires (verified on PG16 and by the full DB suite). |
| handle_new_user() | REVOKED (trigger) | Trigger function: cannot be called as an RPC; EXECUTE is not checked when a trigger fires (verified on PG16 and by the full DB suite). |
| invitations_same_org_guard() | REVOKED (trigger) | Trigger function: cannot be called as an RPC; EXECUTE is not checked when a trigger fires (verified on PG16 and by the full DB suite). |
| invoices_currency_tax() | REVOKED (trigger) | Trigger function: cannot be called as an RPC; EXECUTE is not checked when a trigger fires (verified on PG16 and by the full DB suite). |
| invoices_program_currency() | REVOKED (trigger) | Trigger function: cannot be called as an RPC; EXECUTE is not checked when a trigger fires (verified on PG16 and by the full DB suite). |
| invoices_selection_enroll() | REVOKED (trigger) | Trigger function: cannot be called as an RPC; EXECUTE is not checked when a trigger fires (verified on PG16 and by the full DB suite). |
| journey_same_org_guard() | REVOKED (trigger) | Trigger function: cannot be called as an RPC; EXECUTE is not checked when a trigger fires (verified on PG16 and by the full DB suite). |
| member_offers_check_program() | REVOKED (trigger) | Trigger function: cannot be called as an RPC; EXECUTE is not checked when a trigger fires (verified on PG16 and by the full DB suite). |
| ops_same_org_guard() | REVOKED (trigger) | Trigger function: cannot be called as an RPC; EXECUTE is not checked when a trigger fires (verified on PG16 and by the full DB suite). |
| ops_space_in_venue_guard() | REVOKED (trigger) | Trigger function: cannot be called as an RPC; EXECUTE is not checked when a trigger fires (verified on PG16 and by the full DB suite). |
| org_memberships_from_family_members() | REVOKED (trigger) | Trigger function: cannot be called as an RPC; EXECUTE is not checked when a trigger fires (verified on PG16 and by the full DB suite). |
| org_memberships_from_profiles() | REVOKED (trigger) | Trigger function: cannot be called as an RPC; EXECUTE is not checked when a trigger fires (verified on PG16 and by the full DB suite). |
| org_memberships_from_staff_roles() | REVOKED (trigger) | Trigger function: cannot be called as an RPC; EXECUTE is not checked when a trigger fires (verified on PG16 and by the full DB suite). |
| payments_set_currency() | REVOKED (trigger) | Trigger function: cannot be called as an RPC; EXECUTE is not checked when a trigger fires (verified on PG16 and by the full DB suite). |
| placement_status_log() | REVOKED (trigger) | Trigger function: cannot be called as an RPC; EXECUTE is not checked when a trigger fires (verified on PG16 and by the full DB suite). |
| programs_delete_guard() | REVOKED (trigger) | Trigger function: cannot be called as an RPC; EXECUTE is not checked when a trigger fires (verified on PG16 and by the full DB suite). |
| registrations_program_rules() | REVOKED (trigger) | Trigger function: cannot be called as an RPC; EXECUTE is not checked when a trigger fires (verified on PG16 and by the full DB suite). |
| selection_same_org_refs() | REVOKED (trigger) | Trigger function: cannot be called as an RPC; EXECUTE is not checked when a trigger fires (verified on PG16 and by the full DB suite). |
| selection_tournament_refs() | REVOKED (trigger) | Trigger function: cannot be called as an RPC; EXECUTE is not checked when a trigger fires (verified on PG16 and by the full DB suite). |
| set_invoice_payment_reference() | REVOKED (trigger) | Trigger function: cannot be called as an RPC; EXECUTE is not checked when a trigger fires (verified on PG16 and by the full DB suite). |
| site_form_rate_guard() | REVOKED (trigger) | Trigger function: cannot be called as an RPC; EXECUTE is not checked when a trigger fires (verified on PG16 and by the full DB suite). |
| site_pages_lang_guard() | REVOKED (trigger) | Trigger function: cannot be called as an RPC; EXECUTE is not checked when a trigger fires (verified on PG16 and by the full DB suite). |
| site_pages_same_org_guard() | REVOKED (trigger) | Trigger function: cannot be called as an RPC; EXECUTE is not checked when a trigger fires (verified on PG16 and by the full DB suite). |
| site_settings_home_guard() | REVOKED (trigger) | Trigger function: cannot be called as an RPC; EXECUTE is not checked when a trigger fires (verified on PG16 and by the full DB suite). |
| site_settings_lang_guard() | REVOKED (trigger) | Trigger function: cannot be called as an RPC; EXECUTE is not checked when a trigger fires (verified on PG16 and by the full DB suite). |
| site_versions_same_org_guard() | REVOKED (trigger) | Trigger function: cannot be called as an RPC; EXECUTE is not checked when a trigger fires (verified on PG16 and by the full DB suite). |
| snapshot_consent_text() | REVOKED (trigger) | Trigger function: cannot be called as an RPC; EXECUTE is not checked when a trigger fires (verified on PG16 and by the full DB suite). |
| sportsops_same_org() | REVOKED (trigger) | Trigger function: cannot be called as an RPC; EXECUTE is not checked when a trigger fires (verified on PG16 and by the full DB suite). |
| staff_same_org_guard() | REVOKED (trigger) | Trigger function: cannot be called as an RPC; EXECUTE is not checked when a trigger fires (verified on PG16 and by the full DB suite). |
| training_plan_completions_validate() | REVOKED (trigger) | Trigger function: cannot be called as an RPC; EXECUTE is not checked when a trigger fires (verified on PG16 and by the full DB suite). |
| wellness_checkins_validate() | REVOKED (trigger) | Trigger function: cannot be called as an RPC; EXECUTE is not checked when a trigger fires (verified on PG16 and by the full DB suite). |
