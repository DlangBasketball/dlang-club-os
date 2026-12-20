-- Rollback for the grant changes of 20250420107900_public_entry_hardening.sql.
-- Restores the production EXECUTE grants captured 2026-12-20 (catalog only).
-- Each grant is skipped when the function does not exist in the target database.
do $$
declare r record;
begin
  for r in select * from (values
    ('public.register_public(jsonb)', 'anon, authenticated, service_role'),
    ('public.billing_entity_set_online_payments(uuid,boolean)', 'anon'),
    ('public.accounting_lock_expenses()', 'public, anon'),
    ('public.accounting_lock_invoice_items()', 'public, anon'),
    ('public.accounting_lock_invoices()', 'public, anon'),
    ('public.accounting_lock_payments()', 'public, anon'),
    ('public.alumni_audit()', 'anon'),
    ('public.alumni_child_guard()', 'anon'),
    ('public.alumni_guard()', 'anon'),
    ('public.applied_discounts_family_support_guard()', 'public, anon'),
    ('public.audit_logs_acting_mode()', 'public, anon'),
    ('public.audit_trigger()', 'public, anon'),
    ('public.bootstrap_org_compliance()', 'public, anon'),
    ('public.carpool_post_guard()', 'public, anon'),
    ('public.committee_child_guard()', 'public, anon'),
    ('public.contracts_guard()', 'public, anon'),
    ('public.development_same_org_guard()', 'public, anon'),
    ('public.dunning_pause_same_org()', 'public, anon'),
    ('public.enforce_same_org_refs()', 'public, anon'),
    ('public.evaluation_scores_rollup()', 'public, anon'),
    ('public.evaluation_scores_validate()', 'public, anon'),
    ('public.external_reimbursements_same_org()', 'public, anon'),
    ('public.family_consent_events_guard()', 'public, anon'),
    ('public.family_members_apply_invite()', 'public, anon'),
    ('public.finance_same_org_guard()', 'public, anon'),
    ('public.form_submissions_guard()', 'public, anon'),
    ('public.forms_audit_trigger()', 'public, anon'),
    ('public.forms_same_org_guard()', 'public, anon'),
    ('public.forms_version_guard()', 'public, anon'),
    ('public.game_results_guard()', 'public, anon'),
    ('public.handle_new_user()', 'public, anon'),
    ('public.invitations_same_org_guard()', 'public, anon'),
    ('public.invoices_currency_tax()', 'public, anon'),
    ('public.invoices_program_currency()', 'public, anon'),
    ('public.invoices_selection_enroll()', 'public, anon'),
    ('public.journey_same_org_guard()', 'public, anon'),
    ('public.member_offers_check_program()', 'public, anon'),
    ('public.ops_same_org_guard()', 'public, anon'),
    ('public.ops_space_in_venue_guard()', 'public, anon'),
    ('public.org_memberships_from_family_members()', 'public, anon'),
    ('public.org_memberships_from_profiles()', 'public, anon'),
    ('public.org_memberships_from_staff_roles()', 'public, anon'),
    ('public.payments_set_currency()', 'public, anon'),
    ('public.placement_status_log()', 'public, anon'),
    ('public.programs_delete_guard()', 'public, anon'),
    ('public.registrations_program_rules()', 'public, anon'),
    ('public.selection_same_org_refs()', 'public, anon'),
    ('public.selection_tournament_refs()', 'public, anon'),
    ('public.set_invoice_payment_reference()', 'public, anon'),
    ('public.site_form_rate_guard()', 'public, anon'),
    ('public.site_pages_lang_guard()', 'public, anon'),
    ('public.site_pages_same_org_guard()', 'public, anon'),
    ('public.site_settings_home_guard()', 'public, anon'),
    ('public.site_settings_lang_guard()', 'public, anon'),
    ('public.site_versions_same_org_guard()', 'public, anon'),
    ('public.snapshot_consent_text()', 'public, anon'),
    ('public.sportsops_same_org()', 'public, anon'),
    ('public.staff_same_org_guard()', 'public, anon'),
    ('public.training_plan_completions_validate()', 'public, anon'),
    ('public.wellness_checkins_validate()', 'public, anon')
  ) v(sig, roles) loop
    if to_regprocedure(r.sig) is not null then
      execute format('grant execute on function %s to %s', r.sig, r.roles);
    end if;
  end loop;
end $$;
