-- ROLLBACK of supabase/migrations/20250420109800_player_accounts.sql (player portal, stream A).
-- Transaction-free on purpose: run statement by statement (psql -f) or wrap it
-- yourself. Order: 109820 rollback, then 109810, then 109800.
-- Restored bodies are the exact definitions before this migration
-- (pg_get_functiondef of a database built from the migrations up to 109799).

-- 1) Link triggers.
drop trigger if exists trg_athletes_player_accounts on public.athletes;
drop trigger if exists trg_participant_bookers_player_self on public.participant_bookers;

-- 2) Previous choke point (any linked login is a player again).

CREATE OR REPLACE FUNCTION public.current_player_athlete_id()
 RETURNS uuid
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select a.id from public.athletes a
   where a.player_profile_id = auth.uid() and a.org_id = public.current_org_id() and a.archived_at is null
   limit 1;
$function$;

-- 3) Functions (before the tables: player_token_row returns a table row type).
drop function if exists public.guardian_player_accounts();
drop function if exists public.has_player_login();
drop function if exists public.player_account_approve(uuid);
drop function if exists public.player_account_approve_core(uuid, uuid, boolean);
drop function if exists public.player_account_approve_token(text);
drop function if exists public.player_account_consent_form(uuid);
drop function if exists public.player_account_expire();
drop function if exists public.player_account_issue_token(uuid, uuid, text, text, uuid);
drop function if exists public.player_account_revoke(uuid, text);
drop function if exists public.player_account_revoke_core(uuid, uuid, uuid, text);
drop function if exists public.player_account_revoke_token(text);
drop function if exists public.player_account_revoke_view(text);
drop function if exists public.player_account_state();
drop function if exists public.player_account_view(text);
drop function if exists public.player_accounts_self_join_mark();
drop function if exists public.player_accounts_sync();
drop function if exists public.player_accounts_to_notify(integer);
drop function if exists public.player_age_on(date, date);
drop function if exists public.player_approval_age_floor(uuid);
drop function if exists public.player_devices(uuid);
drop function if exists public.player_gdpr_age(text);
drop function if exists public.player_guardian_approval_age(uuid);
drop function if exists public.player_guardian_recipients(uuid, uuid);
drop function if exists public.player_invite_create(uuid, text, text);
drop function if exists public.player_is_guardian(uuid, uuid);
drop function if exists public.player_pair_create(uuid, text);
drop function if exists public.player_pair_locked(text);
drop function if exists public.player_pair_peek(text, text);
drop function if exists public.player_pair_redeem(text, uuid, text);
drop function if exists public.player_portal_on(uuid);
drop function if exists public.player_portal_settings();
drop function if exists public.player_portal_settings_save(jsonb);
drop function if exists public.player_quiet_hours(uuid);
drop function if exists public.player_record_consent(uuid, uuid, uuid);
drop function if exists public.player_retention_months(uuid);
drop function if exists public.player_schedule(date, date);
drop function if exists public.player_setting_bool(uuid, text, boolean);
drop function if exists public.player_setting_text(uuid, text);
drop function if exists public.player_sign_out_sessions(uuid);
drop function if exists public.player_team_roster(uuid);
drop function if exists public.player_token_row(text, text);

-- 4) Tables (player_accounts history stays in audit_logs; consent records in
--    consent_acceptances / parental_consents are legal evidence and are KEPT).
drop table if exists public.player_account_tokens;
drop table if exists public.player_pair_attempts;
drop table if exists public.player_pairing_codes;
drop table if exists public.player_accounts;

-- 5) Feature flag and club settings. The notification_type values added by
--    this migration (player_account_*, player_request_*) cannot be removed by
--    Postgres; they stay unused and harmless.
delete from public.org_feature_grants where feature_key = 'player_portal';
update public.plans set features = features - 'player_portal' where features ? 'player_portal';
delete from public.platform_features where key = 'player_portal';
update public.app_settings
   set settings = settings - array['player_portal_enabled', 'player_guardian_approval_age', 'player_requests_enabled',
                                   'player_messaging_enabled', 'player_replies_in_channels', 'player_quiet_start',
                                   'player_quiet_end', 'player_message_retention_months']
 where settings ?| array['player_portal_enabled', 'player_guardian_approval_age', 'player_requests_enabled',
                         'player_messaging_enabled', 'player_replies_in_channels', 'player_quiet_start',
                         'player_quiet_end', 'player_message_retention_months'];
