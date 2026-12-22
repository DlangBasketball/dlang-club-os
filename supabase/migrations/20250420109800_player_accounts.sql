-- ============================================================================
-- 20250420109800_player_accounts.sql — Player portal, part 1: accounts
-- Spec: docs/specs/2026-12-player-portal.md §3.1, §3.2, §3.6, §7.
--
--   1. Feature key `player_portal` (not in any plan by default: enabled per
--      club by a platform grant). With the flag OFF, new player links are
--      created `active` (exactly today's behaviour).
--   2. Settings in app_settings.settings (defaults = founder defaults):
--        player_guardian_approval_age (12; floor US 13 / EU member state,
--        ceiling 18), player_requests_enabled, player_messaging_enabled,
--        player_replies_in_channels, player_quiet_start/end (21:00/07:00),
--        player_message_retention_months (24, min 12).
--   3. player_accounts: one row per linked athlete (pending/active/revoked),
--      kept in step with athletes.player_profile_id by a trigger, so EVERY
--      link path (ta_link_player, admin link, invitation, self-join, pairing)
--      creates it.
--   4. current_player_athlete_id() — the choke point of every player RLS
--      policy and RPC — now requires an ACTIVE account.
--   5. Pairing codes (hashed, single use, 10 min, 5/h per guardian; 5 wrong
--      codes per device per 15 min lock it for 15 min).
--   6. Approve / revoke / token approval / expiry job / devices / settings.
--   7. player_team_roster(): first name + last initial + jersey + position.
--   8. player_schedule(): the player's week (team + club events + bookings).
--   9. Backfill: existing links -> active, method 'legacy'.
--
-- Additive and idempotent. Rollback: docs/audit/2026-12-20/fixes/rollback/
-- 20250420109800_player_accounts_rollback.sql.
-- ============================================================================

-- ---------------------------------------------------------------------------
-- 1) Feature key
-- ---------------------------------------------------------------------------
insert into public.platform_features (key, category, is_core, default_tier, requires, sort_order, label)
values
  ('player_portal', 'family', false, null, '{}'::text[], 455, 'Player portal: schedule, requests, coach messages')
on conflict (key) do nothing;

update public.plans set features = features || jsonb_build_object('player_portal', false)
 where not (features ? 'player_portal');

-- Internal: is the portal on for this org (no caller check; definer callers
-- only)? Two keys: the feature (plan / grant) AND the club's own switch
-- app_settings.settings.player_portal_enabled (default off). The switch makes
-- the release safe for clubs with a complimentary_all grant: nothing changes
-- until an admin turns the player portal on.
create or replace function public.player_portal_on(p_org uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select p_org is not null and coalesce(public._org_feature_enabled(p_org, 'player_portal'), false)
     and coalesce((select lower(s.settings->>'player_portal_enabled') = 'true' from public.app_settings s where s.org_id = p_org), false)
     and not exists (select 1 from public.organizations o where o.id = p_org and o.suspended_at is not null);
$$;

-- ---------------------------------------------------------------------------
-- 2) Settings
-- ---------------------------------------------------------------------------
-- GDPR Art. 8 digital age of consent per member state (ISO 3166-1 alpha-2).
create or replace function public.player_gdpr_age(p_country text)
returns integer language sql immutable set search_path = public as $$
  select case upper(coalesce(p_country, ''))
    when 'AT' then 14 when 'BE' then 13 when 'BG' then 14 when 'HR' then 16 when 'CY' then 14
    when 'CZ' then 15 when 'DK' then 13 when 'EE' then 13 when 'FI' then 13 when 'FR' then 15
    when 'DE' then 16 when 'GR' then 15 when 'HU' then 16 when 'IE' then 16 when 'IT' then 14
    when 'LV' then 13 when 'LT' then 14 when 'LU' then 16 when 'MT' then 13 when 'NL' then 16
    when 'PL' then 16 when 'PT' then 13 when 'RO' then 16 when 'SK' then 16 when 'SI' then 15
    when 'ES' then 14 when 'SE' then 13
    else null end;
$$;

-- Lowest approval age the club may set: US / COPPA 13; EU the member-state
-- age (16 when unknown: most protective); elsewhere 0.
create or replace function public.player_approval_age_floor(p_org uuid)
returns integer language sql stable security definer set search_path = public as $$
  select coalesce((
    select case
      when public.org_requires_vpc(o.id) or coalesce(cs.data_region, '') = 'US' or upper(coalesce(o.country, '')) = 'US' then 13
      when coalesce(cs.data_region, '') = 'EU' or public.player_gdpr_age(o.country) is not null then
        coalesce(public.player_gdpr_age(split_part(coalesce(cs.jurisdiction_subdivision, ''), '-', 1)),
                 public.player_gdpr_age(o.country), 16)
      else 0 end
      from public.organizations o left join public.compliance_settings cs on cs.org_id = o.id
     where o.id = p_org), 0);
$$;

create or replace function public.player_setting_text(p_org uuid, p_key text)
returns text language sql stable security definer set search_path = public as $$
  select s.settings->>p_key from public.app_settings s where s.org_id = p_org;
$$;

create or replace function public.player_setting_bool(p_org uuid, p_key text, p_default boolean)
returns boolean language sql stable security definer set search_path = public as $$
  select coalesce(case lower(public.player_setting_text(p_org, p_key)) when 'true' then true when 'false' then false end, p_default);
$$;

-- Effective approval age: the stored value (default 12) clamped to [floor, 18].
create or replace function public.player_guardian_approval_age(p_org uuid)
returns integer language sql stable security definer set search_path = public as $$
  select least(18, greatest(public.player_approval_age_floor(p_org),
    coalesce(case when public.player_setting_text(p_org, 'player_guardian_approval_age') ~ '^[0-9]{1,2}$'
                  then public.player_setting_text(p_org, 'player_guardian_approval_age')::integer end, 12)));
$$;

create or replace function public.player_quiet_hours(p_org uuid, out quiet_start time, out quiet_end time)
language sql stable security definer set search_path = public as $$
  select coalesce(case when public.player_setting_text(p_org, 'player_quiet_start') ~ '^[0-2][0-9]:[0-5][0-9]$'
                       then public.player_setting_text(p_org, 'player_quiet_start')::time end, '21:00'::time),
         coalesce(case when public.player_setting_text(p_org, 'player_quiet_end') ~ '^[0-2][0-9]:[0-5][0-9]$'
                       then public.player_setting_text(p_org, 'player_quiet_end')::time end, '07:00'::time);
$$;

create or replace function public.player_retention_months(p_org uuid)
returns integer language sql stable security definer set search_path = public as $$
  select greatest(12, coalesce(case when public.player_setting_text(p_org, 'player_message_retention_months') ~ '^[0-9]{1,3}$'
                                    then public.player_setting_text(p_org, 'player_message_retention_months')::integer end, 24));
$$;

-- Age in whole years on a date (null dob -> null).
create or replace function public.player_age_on(p_dob date, p_on date)
returns integer language sql immutable set search_path = public as $$
  select case when p_dob is null then null else extract(year from age(p_on, p_dob))::integer end;
$$;

-- ---------------------------------------------------------------------------
-- 3) Tables
-- ---------------------------------------------------------------------------
create table if not exists public.player_accounts (
  id                    uuid primary key default gen_random_uuid(),
  org_id                uuid not null references public.organizations(id) on delete cascade,
  athlete_id            uuid not null unique references public.athletes(id) on delete cascade,
  profile_id            uuid references public.profiles(id) on delete set null,
  method                text not null default 'email',
  status                text not null default 'pending',
  approval_required     boolean not null default false,
  approved_by           uuid references public.profiles(id) on delete set null,
  approved_at           timestamptz,
  consent_version       integer,
  revoked_by            uuid references public.profiles(id) on delete set null,
  revoked_at            timestamptz,
  revoke_reason         text,
  expires_at            timestamptz,
  -- Legacy (backfilled) accounts under the approval age: guardians confirm
  -- before this date, else the account goes pending (set when the flag is on).
  legacy_confirm_by     timestamptz,
  -- Guardians told about the new login (notify + revoke from 12).
  guardians_notified_at timestamptz,
  -- 18+: the player chose to pay themselves (default: the family pays).
  self_pay              boolean not null default false,
  created_at            timestamptz not null default now(),
  updated_at            timestamptz not null default now(),
  constraint player_accounts_method_chk check (method in ('email', 'device', 'legacy', 'self_join')),
  constraint player_accounts_status_chk check (status in ('pending', 'active', 'revoked')),
  constraint player_accounts_reason_chk check (revoke_reason is null or length(revoke_reason) <= 300)
);
create index if not exists idx_player_accounts_org on public.player_accounts(org_id, status);
create index if not exists idx_player_accounts_profile on public.player_accounts(profile_id) where profile_id is not null;

-- Dedicated notification types (in-app list / filters). Additive enum values;
-- nothing in this migration uses them, so they are safe inside a transaction.
do $$
declare v text;
begin
  foreach v in array array['player_account_approval', 'player_account_notice', 'player_account_revoked',
                           'player_request_received', 'player_request_decided'] loop
    execute format('alter type public.notification_type add value if not exists %L', v);
  end loop;
end $$;

-- E-mail link tokens, ONE PER RECIPIENT (sha-256 hex; the raw token is only in
-- that e-mail). 'approve': sign-in required (proves the guardian before a
-- minor's account goes live). 'revoke': works signed out (the safe
-- direction), one use. A token is bound to the login it was issued for.
create table if not exists public.player_account_tokens (
  id                   uuid primary key default gen_random_uuid(),
  org_id               uuid not null references public.organizations(id) on delete cascade,
  athlete_id           uuid not null references public.athletes(id) on delete cascade,
  kind                 text not null,
  token_hash           text not null,
  account_profile_id   uuid,
  recipient_profile_id uuid references public.profiles(id) on delete set null,
  expires_at           timestamptz not null,
  used_at              timestamptz,
  created_at           timestamptz not null default now(),
  updated_at           timestamptz not null default now(),
  constraint player_account_tokens_kind_chk check (kind in ('approve', 'revoke')),
  constraint player_account_tokens_hash_chk check (token_hash ~ '^[0-9a-f]{64}$')
);
create unique index if not exists player_account_tokens_hash_uidx on public.player_account_tokens(token_hash);
create index if not exists idx_player_account_tokens_org on public.player_account_tokens(org_id);
create index if not exists idx_player_account_tokens_athlete on public.player_account_tokens(athlete_id, kind);

create table if not exists public.player_pairing_codes (
  id          uuid primary key default gen_random_uuid(),
  org_id      uuid not null references public.organizations(id) on delete cascade,
  athlete_id  uuid not null references public.athletes(id) on delete cascade,
  created_by  uuid references public.profiles(id) on delete set null,
  code_hash   text not null,
  consent_version integer,
  expires_at  timestamptz not null,
  used_at     timestamptz,
  used_by     uuid references public.profiles(id) on delete set null,
  attempts    integer not null default 0,
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now(),
  constraint player_pairing_codes_hash_chk check (code_hash ~ '^[0-9a-f]{64}$')
);
create unique index if not exists player_pairing_codes_hash_uidx on public.player_pairing_codes(code_hash);
create index if not exists idx_player_pairing_codes_org on public.player_pairing_codes(org_id);
create index if not exists idx_player_pairing_codes_creator on public.player_pairing_codes(created_by, created_at desc);
create index if not exists idx_player_pairing_codes_athlete on public.player_pairing_codes(athlete_id);

-- Wrong-code throttle per device. Not tenant data (the org of a wrong code is
-- unknown): only an HMAC of the device key, no personal data. Service role only.
create table if not exists public.player_pair_attempts (
  id           uuid primary key default gen_random_uuid(),
  device_hash  text not null,
  ok           boolean not null default false,
  created_at   timestamptz not null default now(),
  constraint player_pair_attempts_hash_chk check (device_hash ~ '^[0-9a-f]{64}$')
);
create index if not exists idx_player_pair_attempts_device on public.player_pair_attempts(device_hash, created_at desc);

do $$
declare t text;
begin
  foreach t in array array['player_accounts', 'player_pairing_codes', 'player_account_tokens'] loop
    execute format('drop trigger if exists trg_%1$s_updated on public.%1$I', t);
    execute format('create trigger trg_%1$s_updated before update on public.%1$I for each row execute function public.set_updated_at()', t);
  end loop;
end $$;
drop trigger if exists trg_audit_player_accounts on public.player_accounts;
create trigger trg_audit_player_accounts after insert or update or delete on public.player_accounts
  for each row execute function public.ca_audit_trigger();
drop trigger if exists trg_audit_player_account_tokens on public.player_account_tokens;
create trigger trg_audit_player_account_tokens after insert or update or delete on public.player_account_tokens
  for each row execute function public.ca_audit_trigger('token_hash');
drop trigger if exists trg_audit_player_pairing_codes on public.player_pairing_codes;
create trigger trg_audit_player_pairing_codes after insert or update or delete on public.player_pairing_codes
  for each row execute function public.ca_audit_trigger('code_hash');

alter table public.player_accounts enable row level security;
alter table public.player_accounts force row level security;
alter table public.player_pairing_codes enable row level security;
alter table public.player_pairing_codes force row level security;
alter table public.player_account_tokens enable row level security;
alter table public.player_account_tokens force row level security;
alter table public.player_pair_attempts enable row level security;
alter table public.player_pair_attempts force row level security;

do $$
declare t text;
begin
  foreach t in array array['player_accounts', 'player_pairing_codes', 'player_account_tokens'] loop
    execute format('drop policy if exists platform_tenant_isolation on public.%I', t);
    execute format('create policy platform_tenant_isolation on public.%I as restrictive for all
                      using (org_id = (select public.current_org_id())) with check (org_id = (select public.current_org_id()))', t);
    execute format('drop policy if exists platform_suspension_guard on public.%I', t);
    execute format('create policy platform_suspension_guard on public.%I as restrictive for all
                      using (not coalesce(org_id = any ((select public.suspended_org_ids())::uuid[]), false))
                      with check (not coalesce(org_id = any ((select public.suspended_org_ids())::uuid[]), false))', t);
  end loop;
end $$;

-- player_accounts: the player (own row), guardians of the athlete, admins. Writes: RPCs only.
drop policy if exists player_accounts_select on public.player_accounts;
create policy player_accounts_select on public.player_accounts for select
  using (org_id = public.current_org_id()
         and (profile_id = auth.uid() or public.is_admin() or public.is_guardian_of_athlete(athlete_id)));
drop policy if exists player_accounts_insert on public.player_accounts;
create policy player_accounts_insert on public.player_accounts for insert with check (false);
drop policy if exists player_accounts_update on public.player_accounts;
create policy player_accounts_update on public.player_accounts for update using (false) with check (false);
drop policy if exists player_accounts_delete on public.player_accounts;
create policy player_accounts_delete on public.player_accounts for delete using (false);

-- player_pairing_codes: the creating guardian reads their codes. Writes: RPCs only.
drop policy if exists player_pairing_codes_select on public.player_pairing_codes;
create policy player_pairing_codes_select on public.player_pairing_codes for select
  using (org_id = public.current_org_id() and created_by = auth.uid());
drop policy if exists player_pairing_codes_insert on public.player_pairing_codes;
create policy player_pairing_codes_insert on public.player_pairing_codes for insert with check (false);
drop policy if exists player_pairing_codes_update on public.player_pairing_codes;
create policy player_pairing_codes_update on public.player_pairing_codes for update using (false) with check (false);
drop policy if exists player_pairing_codes_delete on public.player_pairing_codes;
create policy player_pairing_codes_delete on public.player_pairing_codes for delete using (false);

-- player_account_tokens: admins of the club may see that links exist (hashes
-- only, no raw token anywhere). Writes: RPCs only.
drop policy if exists player_account_tokens_select on public.player_account_tokens;
create policy player_account_tokens_select on public.player_account_tokens for select
  using (org_id = public.current_org_id() and public.is_admin());
drop policy if exists player_account_tokens_insert on public.player_account_tokens;
create policy player_account_tokens_insert on public.player_account_tokens for insert with check (false);
drop policy if exists player_account_tokens_update on public.player_account_tokens;
create policy player_account_tokens_update on public.player_account_tokens for update using (false) with check (false);
drop policy if exists player_account_tokens_delete on public.player_account_tokens;
create policy player_account_tokens_delete on public.player_account_tokens for delete using (false);

-- player_pair_attempts: nobody through the API (service role bypasses RLS).
drop policy if exists player_pair_attempts_none on public.player_pair_attempts;
create policy player_pair_attempts_none on public.player_pair_attempts for all using (false) with check (false);

revoke all on public.player_accounts, public.player_pairing_codes, public.player_pair_attempts, public.player_account_tokens from anon;
do $$
begin
  if exists (select 1 from pg_roles where rolname = 'authenticated') then
    revoke insert, update, delete on public.player_accounts, public.player_pairing_codes, public.player_account_tokens from authenticated;
    revoke all on public.player_pair_attempts from authenticated;
    grant select on public.player_accounts, public.player_pairing_codes, public.player_account_tokens to authenticated;
    grant all on public.player_accounts, public.player_pairing_codes, public.player_pair_attempts, public.player_account_tokens to service_role;
  end if;
end $$;

-- ---------------------------------------------------------------------------
-- 4) Link trigger: athletes.player_profile_id -> player_accounts
-- ---------------------------------------------------------------------------
-- Session flags set by the RPCs below:
--   app.player_link_method      'device' | 'email' | 'self_join'
--   app.player_link_approved_by guardian who approved in the same step (pairing)
--   app.player_unlink_reason    why a link was removed
create or replace function public.player_accounts_sync()
returns trigger language plpgsql security definer set search_path = public as $$
declare
  v_method   text := nullif(current_setting('app.player_link_method', true), '');
  v_approver uuid := nullif(current_setting('app.player_link_approved_by', true), '')::uuid;
  v_reason   text := nullif(current_setting('app.player_unlink_reason', true), '');
  v_on       boolean;
  v_age      integer;
  v_need     boolean;
  v_status   text;
  v_cv       integer := nullif(current_setting('app.player_link_consent_version', true), '')::integer;
begin
  if new.player_profile_id is null then
    if tg_op = 'UPDATE' and old.player_profile_id is not null then
      update public.player_accounts
         set status = 'revoked', revoked_at = coalesce(revoked_at, now()), revoked_by = coalesce(revoked_by, auth.uid()),
             revoke_reason = coalesce(v_reason, 'unlinked'), profile_id = null, expires_at = null
       where athlete_id = new.id;
    end if;
    return null;
  end if;
  if tg_op = 'UPDATE' and old.player_profile_id is not distinct from new.player_profile_id then return null; end if;

  v_on := public.player_portal_on(new.org_id);
  v_age := public.player_age_on(new.dob, public.ta_today(new.org_id));
  v_need := v_on and (v_age is null or v_age < public.player_guardian_approval_age(new.org_id));
  -- A guardian who invited this address (player_invite_create, consent given
  -- then) has already approved: accepting the invitation makes it active.
  if v_need and v_approver is null then
    select i.invited_by into v_approver
      from public.invitations i
      join public.profiles pf on pf.id = new.player_profile_id
     where i.org_id = new.org_id and i.athlete_id = new.id and i.role::text = 'player'
       and lower(i.email::text) = lower(pf.email::text) and i.created_at > now() - interval '30 days'
       and i.status::text in ('pending', 'accepted') and public.player_is_guardian(new.id, i.invited_by)
     order by i.created_at desc limit 1;
    if v_approver is not null then
      v_method := coalesce(v_method, 'email');
      v_cv := coalesce(v_cv, (select f.version from public.consent_forms f where f.org_id = new.org_id and f.key = 'player_account'));
    end if;
  end if;
  v_status := case when not v_on or not v_need or v_approver is not null then 'active' else 'pending' end;

  insert into public.player_accounts as pa
    (org_id, athlete_id, profile_id, method, status, approval_required, approved_by, approved_at, consent_version,
     expires_at, revoked_by, revoked_at, revoke_reason, guardians_notified_at, legacy_confirm_by)
  values (new.org_id, new.id, new.player_profile_id, coalesce(v_method, 'email'), v_status, v_need,
          v_approver, case when v_approver is not null then now() end, case when v_approver is not null then v_cv end,
          case when v_status = 'pending' then now() + interval '14 days' end, null, null, null, null, null)
  on conflict (athlete_id) do update
     set org_id = excluded.org_id, profile_id = excluded.profile_id, method = excluded.method, status = excluded.status,
         approval_required = excluded.approval_required, approved_by = excluded.approved_by,
         approved_at = excluded.approved_at, consent_version = excluded.consent_version, expires_at = excluded.expires_at,
         revoked_by = null, revoked_at = null, revoke_reason = null, guardians_notified_at = null,
         legacy_confirm_by = null;
  return null;
end $$;
drop trigger if exists trg_athletes_player_accounts on public.athletes;
create trigger trg_athletes_player_accounts after insert or update of player_profile_id on public.athletes
  for each row execute function public.player_accounts_sync();

-- player_self_join() links first and writes the 'self' booker row right after:
-- mark that account's method.
create or replace function public.player_accounts_self_join_mark()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if new.relation = 'self' then
    update public.player_accounts pa set method = 'self_join'
     where pa.athlete_id = new.athlete_id and pa.profile_id = new.profile_id and pa.method = 'email'
       and pa.created_at > now() - interval '1 minute';
  end if;
  return null;
end $$;
drop trigger if exists trg_participant_bookers_player_self on public.participant_bookers;
create trigger trg_participant_bookers_player_self after insert on public.participant_bookers
  for each row execute function public.player_accounts_self_join_mark();

-- ---------------------------------------------------------------------------
-- 5) The choke point: only ACTIVE accounts are players
-- ---------------------------------------------------------------------------
create or replace function public.current_player_athlete_id()
returns uuid language sql stable security definer set search_path = public as $$
  select a.id from public.athletes a
    join public.player_accounts pa on pa.athlete_id = a.id and pa.profile_id = a.player_profile_id and pa.status = 'active'
   where a.player_profile_id = auth.uid() and a.org_id = public.current_org_id() and a.archived_at is null
   limit 1;
$$;

-- The caller's own account, whatever its status (drives the waiting screen).
create or replace function public.player_account_state()
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare
  v_org uuid := public.current_org_id();
  a public.athletes%rowtype;
  pa public.player_accounts%rowtype;
  v_age integer;
  v_on boolean;
begin
  if auth.uid() is null or v_org is null then return jsonb_build_object('linked', false, 'feature_enabled', false); end if;
  v_on := public.player_portal_on(v_org);
  select * into a from public.athletes x
   where x.player_profile_id = auth.uid() and x.org_id = v_org and x.archived_at is null limit 1;
  if not found then return jsonb_build_object('linked', false, 'feature_enabled', v_on); end if;
  select * into pa from public.player_accounts where athlete_id = a.id;
  v_age := public.player_age_on(a.dob, public.ta_today(v_org));
  return jsonb_build_object(
    'linked', true, 'feature_enabled', v_on, 'athlete_id', a.id, 'first_name', a.first_name,
    'status', coalesce(pa.status, 'pending'), 'method', coalesce(pa.method, 'legacy'),
    'approval_required', coalesce(pa.approval_required, false), 'expires_at', pa.expires_at, 'revoked_at', pa.revoked_at,
    'is_adult', coalesce(v_age >= 18, false),
    'messaging_allowed', v_on and public.player_setting_bool(v_org, 'player_messaging_enabled', true)
                         and not (public.org_requires_vpc(v_org) and coalesce(v_age < 13, true)),
    'requests_allowed', v_on and public.player_setting_bool(v_org, 'player_requests_enabled', true),
    'replies_in_channels', public.player_setting_bool(v_org, 'player_replies_in_channels', true),
    'quiet_start', to_char((select q.quiet_start from public.player_quiet_hours(v_org) q), 'HH24:MI'),
    'quiet_end', to_char((select q.quiet_end from public.player_quiet_hours(v_org) q), 'HH24:MI'),
    'timezone', public.ta_tz(v_org));
end $$;

-- Session role: a login linked to an athlete of the caller's club, whatever
-- the account status (pending / revoked keep the player app, which shows the
-- waiting screen). Data access still goes through current_player_athlete_id()
-- (active only) and is_player() (unchanged).
create or replace function public.has_player_login()
returns boolean language sql stable security definer set search_path = public as $$
  select auth.uid() is not null and exists (
    select 1 from public.athletes a
     where a.player_profile_id = auth.uid() and a.org_id = public.current_org_id() and a.archived_at is null);
$$;

-- ---------------------------------------------------------------------------
-- 6) Consent form 'player_account' (versioned per org). Created lazily and
-- INACTIVE so it never joins the booking / registration consent lists.
-- ---------------------------------------------------------------------------
create or replace function public.player_account_consent_form(p_org uuid)
returns public.consent_forms language plpgsql security definer set search_path = public as $$
declare f public.consent_forms%rowtype;
begin
  select * into f from public.consent_forms where org_id = p_org and key = 'player_account'
   order by version desc, (locale = 'en') desc limit 1;
  if not found then
    insert into public.consent_forms (org_id, key, title, body, version, locale, is_required, is_active)
    values (p_org, 'player_account', 'Player account', null, 1, 'en', false, false)
    on conflict (org_id, key, version, locale) do nothing;
    select * into f from public.consent_forms where org_id = p_org and key = 'player_account'
     order by version desc limit 1;
  end if;
  return f;
end $$;

-- Record the guardian's approval: consent_acceptances (+ COPPA parental_consents).
create or replace function public.player_record_consent(p_org uuid, p_athlete uuid, p_guardian uuid)
returns integer language plpgsql security definer set search_path = public as $$
declare f public.consent_forms%rowtype; a public.athletes%rowtype; v_name text; v_email citext;
begin
  f := public.player_account_consent_form(p_org);
  insert into public.consent_acceptances (org_id, athlete_id, consent_form_id, accepted_version, status, accepted_by)
  values (p_org, p_athlete, f.id, f.version, 'accepted', p_guardian);
  select * into a from public.athletes where id = p_athlete;
  if public.org_requires_vpc(p_org) and coalesce(public.player_age_on(a.dob, public.ta_today(p_org)) < 13, true) then
    select full_name, email into v_name, v_email from public.profiles where id = p_guardian;
    insert into public.parental_consents (org_id, athlete_id, guardian_profile_id, guardian_name, guardian_email, method, status,
                                          verified_at, verified_by, evidence_reference)
    values (p_org, p_athlete, p_guardian, left(coalesce(nullif(btrim(v_name), ''), 'Guardian'), 140), v_email, 'email_plus',
            'verified', now(), p_guardian, 'player_account:' || p_athlete::text);
  end if;
  return f.version;
end $$;

-- Is p_profile a guardian (family member) of the athlete? Org-agnostic: the family is the athlete's.
create or replace function public.player_is_guardian(p_athlete uuid, p_profile uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select p_profile is not null and exists (
    select 1 from public.athletes a join public.family_members fm on fm.family_id = a.family_id
     where a.id = p_athlete and fm.profile_id = p_profile);
$$;

-- ---------------------------------------------------------------------------
-- 7) Pairing
-- ---------------------------------------------------------------------------
-- Guardian: create a one-use code (hash from the server). Approval is given
-- in the same step (the guardian is the actor), so the consent is recorded now.
create or replace function public.player_pair_create(p_athlete uuid, p_code_hash text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_me uuid := auth.uid();
  v_org uuid := public.current_org_id();
  a public.athletes%rowtype;
  pa public.player_accounts%rowtype;
  v_id uuid;
  v_exp timestamptz := now() + interval '10 minutes';
  v_cv integer;
begin
  if v_me is null or v_org is null then raise exception 'NOT_AUTHENTICATED' using errcode = '42501'; end if;
  if not public.player_portal_on(v_org) then raise exception 'FEATURE_OFF' using errcode = 'P0001'; end if;
  if p_code_hash is null or p_code_hash !~ '^[0-9a-f]{64}$' then raise exception 'INVALID_INPUT' using errcode = 'P0001'; end if;
  if not coalesce(public.player_app_can_pair(p_athlete), false) then raise exception 'NOT_AUTHORIZED' using errcode = '42501'; end if;
  select * into a from public.athletes where id = p_athlete and org_id = v_org;
  select * into pa from public.player_accounts where athlete_id = p_athlete;
  if found then
    if pa.status = 'revoked' and pa.revoked_by is not null and pa.revoked_by <> v_me
       and coalesce(pa.revoke_reason, '') not in ('unlinked', 'expired') and not public.is_admin() then
      raise exception 'REVOKED_BY_OTHER' using errcode = 'P0001';
    end if;
    if pa.status <> 'revoked' and pa.method not in ('device') and a.player_profile_id is not null then
      raise exception 'ALREADY_LINKED' using errcode = 'P0001';
    end if;
  end if;
  if (select count(*) from public.player_pairing_codes
       where created_by = v_me and created_at > now() - interval '1 hour') >= 5 then
    raise exception 'RATE_LIMITED' using errcode = 'P0001';
  end if;
  -- Older open codes of this athlete are void.
  update public.player_pairing_codes set expires_at = least(expires_at, now())
   where athlete_id = p_athlete and used_at is null and expires_at > now();
  v_cv := (public.player_account_consent_form(v_org)).version;
  insert into public.player_pairing_codes (org_id, athlete_id, created_by, code_hash, consent_version, expires_at)
  values (v_org, p_athlete, v_me, p_code_hash, v_cv, v_exp) returning id into v_id;
  perform public.ca_audit(v_org, 'player.pair.create', 'player_pairing_codes', v_id, jsonb_build_object('athlete_id', p_athlete));
  return jsonb_build_object('id', v_id, 'expires_at', v_exp, 'consent_version', v_cv);
end $$;

-- Device throttle: 5 wrong codes per device per 15 minutes.
create or replace function public.player_pair_locked(p_device_hash text)
returns boolean language sql stable security definer set search_path = public as $$
  select (select count(*) from public.player_pair_attempts
           where device_hash = p_device_hash and not ok and created_at > now() - interval '15 minutes') >= 5;
$$;

-- Service role, step 1: check a code (counts a wrong one). Returns the org,
-- athlete and the managed login to reuse (re-pairing a device), if any, or
-- {error: CODE_LOCKED | CODE_INVALID | CODE_EXPIRED | FEATURE_OFF | NOT_FOUND}.
create or replace function public.player_pair_peek(p_code_hash text, p_device_hash text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare c public.player_pairing_codes%rowtype; pa public.player_accounts%rowtype; a public.athletes%rowtype;
begin
  if not public.is_service_caller() then raise exception 'NOT_AUTHORIZED' using errcode = '42501'; end if;
  if p_device_hash is null or p_device_hash !~ '^[0-9a-f]{64}$' then raise exception 'INVALID_INPUT' using errcode = 'P0001'; end if;
  -- Refusals are RETURNED (not raised) so the wrong attempt stays recorded.
  if public.player_pair_locked(p_device_hash) then return jsonb_build_object('error', 'CODE_LOCKED'); end if;
  select * into c from public.player_pairing_codes where code_hash = p_code_hash;
  if not found then
    insert into public.player_pair_attempts (device_hash, ok) values (p_device_hash, false);
    return jsonb_build_object('error', 'CODE_INVALID');
  end if;
  if c.used_at is not null or c.expires_at <= now() then
    insert into public.player_pair_attempts (device_hash, ok) values (p_device_hash, false);
    return jsonb_build_object('error', 'CODE_EXPIRED');
  end if;
  if not public.player_portal_on(c.org_id) then return jsonb_build_object('error', 'FEATURE_OFF'); end if;
  select * into a from public.athletes where id = c.athlete_id and org_id = c.org_id and archived_at is null;
  if not found then return jsonb_build_object('error', 'NOT_FOUND'); end if;
  select * into pa from public.player_accounts where athlete_id = c.athlete_id;
  return jsonb_build_object('org_id', c.org_id, 'athlete_id', c.athlete_id, 'first_name', a.first_name,
                            'last_initial', left(a.last_name, 1),
                            'reuse_profile_id', case when pa.method = 'device' and a.player_profile_id is not null
                                                     then a.player_profile_id end);
end $$;

-- Service role, step 2: consume the code and link the managed login
-- (created by the server action with the admin client, no real e-mail).
create or replace function public.player_pair_redeem(p_code_hash text, p_profile uuid, p_device_hash text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare c public.player_pairing_codes%rowtype; a public.athletes%rowtype; v_prev uuid;
begin
  if not public.is_service_caller() then raise exception 'NOT_AUTHORIZED' using errcode = '42501'; end if;
  if p_profile is null then raise exception 'INVALID_INPUT' using errcode = 'P0001'; end if;
  select * into c from public.player_pairing_codes where code_hash = p_code_hash for update;
  if not found then raise exception 'CODE_INVALID' using errcode = 'P0001'; end if;
  if c.used_at is not null or c.expires_at <= now() then raise exception 'CODE_EXPIRED' using errcode = 'P0001'; end if;
  if not public.player_portal_on(c.org_id) then raise exception 'FEATURE_OFF' using errcode = 'P0001'; end if;
  select * into a from public.athletes where id = c.athlete_id and org_id = c.org_id and archived_at is null for update;
  if not found then raise exception 'NOT_FOUND' using errcode = 'P0002'; end if;
  -- The login must be a fresh managed one or the athlete's current one: never a guardian / staff login.
  if public.player_is_guardian(a.id, p_profile)
     or exists (select 1 from public.staff_roles where profile_id = p_profile and org_id = c.org_id and role::text in ('admin', 'finance', 'coach')) then
    raise exception 'PLAYER_IS_GUARDIAN' using errcode = 'P0001';
  end if;
  if exists (select 1 from public.athletes x where x.player_profile_id = p_profile and x.id <> a.id) then
    raise exception 'ALREADY_LINKED' using errcode = 'P0001';
  end if;
  v_prev := a.player_profile_id;
  update public.profiles set org_id = c.org_id where id = p_profile and org_id is null;
  if v_prev is not null and v_prev <> p_profile then
    perform set_config('app.player_unlink_reason', 'repaired', true);
    update public.athletes set player_profile_id = null, player_linked_at = null where id = a.id;
    perform set_config('app.player_unlink_reason', '', true);
  end if;
  perform set_config('app.player_link_method', 'device', true);
  perform set_config('app.player_link_approved_by', c.created_by::text, true);
  perform set_config('app.player_link_consent_version', coalesce(c.consent_version, 1)::text, true);
  if v_prev is distinct from p_profile then
    if not public.ta_link_player(a.id, p_profile, c.org_id) then raise exception 'ALREADY_LINKED' using errcode = 'P0001'; end if;
  else
    -- Same managed login on a new device: (re)activate with the pairing guardian's approval.
    update public.player_accounts
       set status = 'active', method = 'device', approved_by = c.created_by, approved_at = now(),
           consent_version = c.consent_version, revoked_by = null, revoked_at = null, revoke_reason = null, expires_at = null
     where athlete_id = a.id;
  end if;
  perform set_config('app.player_link_method', '', true);
  perform set_config('app.player_link_approved_by', '', true);
  perform set_config('app.player_link_consent_version', '', true);
  update public.player_accounts set guardians_notified_at = now() where athlete_id = a.id;
  -- Consent recorded with the pairing guardian as the actor.
  insert into public.consent_acceptances (org_id, athlete_id, consent_form_id, accepted_version, status, accepted_by)
  select c.org_id, a.id, f.id, f.version, 'accepted', c.created_by
    from public.consent_forms f where f.org_id = c.org_id and f.key = 'player_account' and f.version = coalesce(c.consent_version, 1)
   order by (f.locale = 'en') desc limit 1;
  update public.player_pairing_codes set used_at = now(), used_by = p_profile where id = c.id;
  insert into public.player_pair_attempts (device_hash, ok) values (coalesce(p_device_hash, repeat('0', 64)), true);
  insert into public.audit_logs (org_id, actor_id, action, target_table, target_id, new_data)
  values (c.org_id, c.created_by, 'player.pair.redeem', 'player_accounts', a.id, jsonb_build_object('profile_id', p_profile));
  return jsonb_build_object('ok', true, 'org_id', c.org_id, 'athlete_id', a.id, 'profile_id', p_profile);
end $$;

-- ---------------------------------------------------------------------------
-- 8) Approve / revoke
-- ---------------------------------------------------------------------------
create or replace function public.player_account_approve_core(p_athlete uuid, p_me uuid, p_admin boolean)
returns jsonb language plpgsql security definer set search_path = public as $$
declare pa public.player_accounts%rowtype; a public.athletes%rowtype; v_cv integer;
begin
  select * into pa from public.player_accounts where athlete_id = p_athlete for update;
  if not found or pa.profile_id is null then raise exception 'NOT_FOUND' using errcode = 'P0002'; end if;
  select * into a from public.athletes where id = p_athlete;
  if pa.status = 'revoked' and pa.revoked_by is not null and pa.revoked_by <> p_me and not p_admin then
    raise exception 'REVOKED_BY_OTHER' using errcode = 'P0001';
  end if;
  if pa.status = 'active' and pa.approved_at is not null then
    return jsonb_build_object('status', 'active', 'replayed', true, 'athlete_id', p_athlete);
  end if;
  -- A non-member guardian whose confirmed e-mail is the family contact joins the family.
  if not p_admin and not public.player_is_guardian(p_athlete, p_me) then
    insert into public.family_members (family_id, profile_id, relation, is_primary)
    values (a.family_id, p_me, 'guardian', false) on conflict (family_id, profile_id) do nothing;
  end if;
  v_cv := public.player_record_consent(pa.org_id, p_athlete, p_me);
  update public.player_accounts
     set status = 'active', approved_by = p_me, approved_at = now(), consent_version = v_cv,
         revoked_by = null, revoked_at = null, revoke_reason = null, expires_at = null, legacy_confirm_by = null
   where athlete_id = p_athlete;
  insert into public.audit_logs (org_id, actor_id, action, target_table, target_id, new_data)
  values (pa.org_id, p_me, 'player.account.approve', 'player_accounts', p_athlete, jsonb_build_object('consent_version', v_cv));
  return jsonb_build_object('status', 'active', 'replayed', false, 'athlete_id', p_athlete, 'consent_version', v_cv);
end $$;

-- Guardian of the athlete (same club) or admin.
create or replace function public.player_account_approve(p_athlete uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_org uuid := public.current_org_id();
begin
  if auth.uid() is null or v_org is null then raise exception 'NOT_AUTHENTICATED' using errcode = '42501'; end if;
  if not exists (select 1 from public.athletes where id = p_athlete and org_id = v_org) then
    raise exception 'NOT_FOUND' using errcode = 'P0002';
  end if;
  if not (public.is_guardian_of_athlete(p_athlete) or public.is_admin()) then raise exception 'NOT_GUARDIAN' using errcode = '42501'; end if;
  return public.player_account_approve_core(p_athlete, auth.uid(), public.is_admin() and not public.is_guardian_of_athlete(p_athlete));
end $$;

-- Internal: revoke (any status but revoked), end the device sessions, cancel
-- the player's pending requests. p_by: the guardian / admin, or the e-mail
-- link's recipient (null for the family contact address).
create or replace function public.player_account_revoke_core(p_athlete uuid, p_org uuid, p_by uuid, p_reason text)
returns jsonb language plpgsql security definer set search_path = public, auth as $$
declare pa public.player_accounts%rowtype; q record;
begin
  select * into pa from public.player_accounts where athlete_id = p_athlete and org_id = p_org for update;
  if not found then raise exception 'NOT_FOUND' using errcode = 'P0002'; end if;
  if pa.status = 'revoked' then return jsonb_build_object('status', 'revoked', 'replayed', true, 'profile_id', pa.profile_id); end if;
  update public.player_accounts
     set status = 'revoked', revoked_by = p_by, revoked_at = now(),
         revoke_reason = nullif(left(btrim(coalesce(p_reason, '')), 300), ''), expires_at = null
   where id = pa.id;
  update public.player_account_tokens set used_at = coalesce(used_at, now())
   where athlete_id = p_athlete and kind = 'approve' and used_at is null;
  if pa.profile_id is not null then
    if to_regclass('auth.sessions') is not null then
      execute 'delete from auth.sessions where user_id = $1' using pa.profile_id;
    end if;
    for q in select id from public.guardian_consent_requests
              where org_id = p_org and athlete_id = p_athlete and booker_profile_id = pa.profile_id and status = 'pending' for update loop
      perform public.gc_cancel_items(q.id, 'revoked', 'player account revoked');
      update public.guardian_consent_requests set status = 'revoked', revoked_at = now(), outcome_notified_at = now() where id = q.id;
    end loop;
  end if;
  insert into public.audit_logs (org_id, actor_id, action, target_table, target_id, new_data)
  values (p_org, p_by, 'player.account.revoke', 'player_accounts', p_athlete,
          jsonb_build_object('via', coalesce(nullif(current_setting('app.player_revoke_via', true), ''), 'app')));
  return jsonb_build_object('status', 'revoked', 'replayed', false, 'profile_id', pa.profile_id);
end $$;

-- Any guardian or an admin; effective at once (the choke point + sessions).
create or replace function public.player_account_revoke(p_athlete uuid, p_reason text default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_org uuid := public.current_org_id();
begin
  if auth.uid() is null or v_org is null then raise exception 'NOT_AUTHENTICATED' using errcode = '42501'; end if;
  if not exists (select 1 from public.player_accounts where athlete_id = p_athlete and org_id = v_org) then
    raise exception 'NOT_FOUND' using errcode = 'P0002';
  end if;
  if not (public.is_guardian_of_athlete(p_athlete) or public.is_admin()) then raise exception 'NOT_GUARDIAN' using errcode = '42501'; end if;
  return public.player_account_revoke_core(p_athlete, v_org, auth.uid(), p_reason);
end $$;

-- Service role: one e-mail link token per recipient (hash only). 'approve'
-- only for a pending account; it lapses with the account (14 days).
-- 'revoke' for a pending or active account, 14 days.
create or replace function public.player_account_issue_token(p_athlete uuid, p_org uuid, p_kind text, p_token_hash text, p_recipient uuid default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare pa public.player_accounts%rowtype; v_exp timestamptz;
begin
  if not public.is_service_caller() then raise exception 'NOT_AUTHORIZED' using errcode = '42501'; end if;
  if p_kind not in ('approve', 'revoke') or p_token_hash is null or p_token_hash !~ '^[0-9a-f]{64}$' then
    raise exception 'INVALID_INPUT' using errcode = 'P0001';
  end if;
  select * into pa from public.player_accounts where athlete_id = p_athlete and org_id = p_org;
  if not found or pa.profile_id is null then raise exception 'NOT_FOUND' using errcode = 'P0002'; end if;
  if (p_kind = 'approve' and pa.status <> 'pending') or (p_kind = 'revoke' and pa.status = 'revoked') then
    raise exception 'NOT_FOUND' using errcode = 'P0002';
  end if;
  -- The recipient (when a login) is a guardian of this athlete, same club.
  if p_recipient is not null and not public.player_is_guardian(p_athlete, p_recipient) then
    raise exception 'NOT_GUARDIAN' using errcode = '42501';
  end if;
  v_exp := case when p_kind = 'approve' then coalesce(pa.expires_at, now() + interval '14 days') else now() + interval '14 days' end;
  insert into public.player_account_tokens (org_id, athlete_id, kind, token_hash, account_profile_id, recipient_profile_id, expires_at)
  values (p_org, p_athlete, p_kind, p_token_hash, pa.profile_id, p_recipient, v_exp);
  return jsonb_build_object('athlete_id', p_athlete, 'kind', p_kind, 'expires_at', v_exp);
end $$;

-- Internal: a live token of this kind (unused, unexpired, same login).
create or replace function public.player_token_row(p_token_hash text, p_kind text)
returns public.player_account_tokens language plpgsql stable security definer set search_path = public as $$
declare t public.player_account_tokens%rowtype;
begin
  if p_token_hash is null or p_token_hash !~ '^[0-9a-f]{64}$' then raise exception 'NOT_FOUND' using errcode = 'P0002'; end if;
  select * into t from public.player_account_tokens where token_hash = p_token_hash and kind = p_kind;
  if not found then raise exception 'NOT_FOUND' using errcode = 'P0002'; end if;
  if t.used_at is not null or t.expires_at <= now()
     or not exists (select 1 from public.player_accounts pa where pa.athlete_id = t.athlete_id
                     and pa.profile_id is not distinct from t.account_profile_id) then
    raise exception 'EXPIRED' using errcode = 'P0001';
  end if;
  return t;
end $$;

-- Signed-in: the approval page. Unknown token / no right -> NOT_FOUND / NOT_GUARDIAN, no data.
create or replace function public.player_account_view(p_token_hash text)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare t public.player_account_tokens%rowtype; pa public.player_accounts%rowtype; a public.athletes%rowtype;
        f public.consent_forms%rowtype; v_live boolean := true;
begin
  if auth.uid() is null then raise exception 'NOT_AUTHENTICATED' using errcode = '42501'; end if;
  if p_token_hash is null or p_token_hash !~ '^[0-9a-f]{64}$' then raise exception 'NOT_FOUND' using errcode = 'P0002'; end if;
  select * into t from public.player_account_tokens where token_hash = p_token_hash and kind = 'approve';
  if not found then raise exception 'NOT_FOUND' using errcode = 'P0002'; end if;
  select * into pa from public.player_accounts where athlete_id = t.athlete_id;
  select * into a from public.athletes where id = t.athlete_id;
  if not (public.player_is_guardian(a.id, auth.uid())
          or exists (select 1 from public.families fa where fa.id = a.family_id and fa.contact_email is not null
                        and fa.contact_email = public.gc_auth_email())) then
    raise exception 'NOT_GUARDIAN' using errcode = '42501';
  end if;
  v_live := t.used_at is null and t.expires_at > now() and pa.profile_id is not distinct from t.account_profile_id;
  select * into f from public.consent_forms where org_id = t.org_id and key = 'player_account' order by version desc limit 1;
  return jsonb_build_object(
    'athlete_id', a.id, 'first_name', a.first_name, 'status', pa.status, 'method', pa.method,
    'club_name', (select name from public.organizations where id = t.org_id),
    'expires_at', t.expires_at, 'can_approve', v_live and pa.status = 'pending',
    'consent_form', case when f.id is null then null else jsonb_build_object('id', f.id, 'key', f.key, 'title', f.title, 'body', f.body, 'version', f.version) end);
end $$;

-- Signed-in guardian (or the confirmed family contact address) only: approval
-- proves who the guardian is before a minor's account goes live.
create or replace function public.player_account_approve_token(p_token_hash text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare t public.player_account_tokens%rowtype; pa public.player_accounts%rowtype; a public.athletes%rowtype; v_res jsonb;
begin
  if auth.uid() is null then raise exception 'NOT_AUTHENTICATED' using errcode = '42501'; end if;
  t := public.player_token_row(p_token_hash, 'approve');
  select * into pa from public.player_accounts where athlete_id = t.athlete_id for update;
  select * into a from public.athletes where id = t.athlete_id;
  if not (public.player_is_guardian(a.id, auth.uid())
          or exists (select 1 from public.families fa where fa.id = a.family_id and fa.contact_email is not null
                        and fa.contact_email = public.gc_auth_email())) then
    raise exception 'NOT_GUARDIAN' using errcode = '42501';
  end if;
  if pa.status <> 'pending' then raise exception 'EXPIRED' using errcode = 'P0001'; end if;
  v_res := public.player_account_approve_core(a.id, auth.uid(), false);
  update public.player_account_tokens set used_at = now() where id = t.id;
  return v_res || jsonb_build_object('org_id', pa.org_id);
end $$;

-- Signed out (anon allowed): what the revoke link would switch off. Only the
-- club name, the child's first name, the status and what the account allows.
create or replace function public.player_account_revoke_view(p_token_hash text)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare t public.player_account_tokens%rowtype; pa public.player_accounts%rowtype; a public.athletes%rowtype; v_age int;
begin
  select * into t from public.player_account_tokens where p_token_hash ~ '^[0-9a-f]{64}$' and token_hash = p_token_hash and kind = 'revoke';
  if not found then raise exception 'NOT_FOUND' using errcode = 'P0002'; end if;
  select * into pa from public.player_accounts where athlete_id = t.athlete_id;
  select * into a from public.athletes where id = t.athlete_id;
  v_age := public.player_age_on(a.dob, public.ta_today(t.org_id));
  return jsonb_build_object(
    'club_name', (select name from public.organizations where id = t.org_id),
    'first_name', a.first_name,
    'status', case when pa.profile_id is distinct from t.account_profile_id then 'revoked' else pa.status end,
    'can_revoke', t.used_at is null and t.expires_at > now() and pa.profile_id is not distinct from t.account_profile_id and pa.status <> 'revoked',
    'expires_at', t.expires_at,
    'allows', jsonb_build_object(
      'schedule', true,
      'requests', public.player_setting_bool(t.org_id, 'player_requests_enabled', true),
      'messaging', public.player_setting_bool(t.org_id, 'player_messaging_enabled', true)
                   and not (public.org_requires_vpc(t.org_id) and coalesce(v_age < 13, true))));
end $$;

-- Signed out (anon allowed): one use, 14 days, bound to the login it was sent for.
create or replace function public.player_account_revoke_token(p_token_hash text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare t public.player_account_tokens%rowtype; v jsonb;
begin
  t := public.player_token_row(p_token_hash, 'revoke');
  update public.player_account_tokens set used_at = now() where id = t.id;
  perform set_config('app.player_revoke_via', 'email_link', true);
  v := public.player_account_revoke_core(t.athlete_id, t.org_id, t.recipient_profile_id, 'email_link');
  perform set_config('app.player_revoke_via', '', true);
  return v || jsonb_build_object('org_id', t.org_id, 'athlete_id', t.athlete_id, 'revoked_by', t.recipient_profile_id);
end $$;

-- Scheduled job (service role):
--   * pending past expires_at -> unlinked + revoked ('expired'); returns the
--     logins to delete when they are managed (device) accounts;
--   * legacy accounts under the approval age in clubs with the flag on: a
--     30-day confirmation window starts (returned to notify), then pending.
create or replace function public.player_account_expire()
returns jsonb language plpgsql security definer set search_path = public as $$
declare r record; v_expired jsonb := '[]'::jsonb; v_window jsonb := '[]'::jsonb; v_pending int := 0;
begin
  if not public.is_service_caller() then raise exception 'NOT_AUTHORIZED' using errcode = '42501'; end if;
  for r in select pa.*, a.org_id as a_org from public.player_accounts pa join public.athletes a on a.id = pa.athlete_id
            where pa.status = 'pending' and pa.expires_at is not null and pa.expires_at <= now()
            for update of pa skip locked loop
    perform set_config('app.player_unlink_reason', 'expired', true);
    update public.athletes set player_profile_id = null, player_linked_at = null where id = r.athlete_id;
    perform set_config('app.player_unlink_reason', '', true);
    insert into public.audit_logs (org_id, actor_id, action, target_table, target_id, new_data)
    values (r.org_id, null, 'player.account.expired', 'player_accounts', r.athlete_id, null);
    v_expired := v_expired || jsonb_build_object('org_id', r.org_id, 'athlete_id', r.athlete_id, 'profile_id', r.profile_id,
                                                 'managed', r.method = 'device');
  end loop;
  for r in select pa.id, pa.org_id, pa.athlete_id, pa.legacy_confirm_by from public.player_accounts pa
             join public.athletes a on a.id = pa.athlete_id
            where pa.method = 'legacy' and pa.status = 'active' and pa.approved_at is null
              and public.player_portal_on(pa.org_id)
              and coalesce(public.player_age_on(a.dob, public.ta_today(pa.org_id)) < public.player_guardian_approval_age(pa.org_id), true)
            for update of pa skip locked loop
    if r.legacy_confirm_by is null then
      update public.player_accounts set legacy_confirm_by = now() + interval '30 days', approval_required = true where id = r.id;
      v_window := v_window || jsonb_build_object('org_id', r.org_id, 'athlete_id', r.athlete_id);
    elsif r.legacy_confirm_by <= now() then
      update public.player_accounts set status = 'pending', expires_at = now() + interval '14 days' where id = r.id;
      v_pending := v_pending + 1;
    end if;
  end loop;
  return jsonb_build_object('expired', v_expired, 'legacy_window_started', v_window, 'legacy_to_pending', v_pending);
end $$;

-- Service role: accounts whose guardians have not been told yet (notify + revoke
-- for active, approval request for pending); marks them as notified.
create or replace function public.player_accounts_to_notify(p_limit integer default 100)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v jsonb;
begin
  if not public.is_service_caller() then raise exception 'NOT_AUTHORIZED' using errcode = '42501'; end if;
  with picked as (
    select pa.id from public.player_accounts pa
     where pa.guardians_notified_at is null and pa.status in ('pending', 'active') and pa.method <> 'legacy'
       and public.player_portal_on(pa.org_id)
     order by pa.created_at limit greatest(1, least(coalesce(p_limit, 100), 500))
     for update skip locked),
  upd as (update public.player_accounts pa set guardians_notified_at = now() from picked where pa.id = picked.id returning pa.*)
  select coalesce(jsonb_agg(jsonb_build_object('org_id', u.org_id, 'athlete_id', u.athlete_id, 'status', u.status)), '[]'::jsonb)
    into v from upd u;
  return v;
end $$;

-- Service role: guardians of an athlete to notify (profile id, e-mail, locale) + the family contact e-mail.
create or replace function public.player_guardian_recipients(p_org uuid, p_athlete uuid)
returns table (profile_id uuid, email text, locale text, first_name text)
language plpgsql stable security definer set search_path = public as $$
#variable_conflict use_column
begin
  if not public.is_service_caller() then raise exception 'NOT_AUTHORIZED' using errcode = '42501'; end if;
  return query
    select fm.profile_id, pf.email::text, pf.locale, a.first_name
      from public.athletes a
      join public.family_members fm on fm.family_id = a.family_id
      join public.profiles pf on pf.id = fm.profile_id and pf.is_active
     where a.id = p_athlete and a.org_id = p_org and coalesce(fm.receives_emails, true)
    union
    select null::uuid, f.contact_email::text, null::text, a.first_name
      from public.athletes a join public.families f on f.id = a.family_id
     where a.id = p_athlete and a.org_id = p_org and f.contact_email is not null
       and not exists (select 1 from public.family_members fm join public.profiles pf on pf.id = fm.profile_id
                        where fm.family_id = f.id and pf.email = f.contact_email);
end $$;

-- Guardian: one row per child of the caller in the current club.
create or replace function public.guardian_player_accounts()
returns jsonb language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(jsonb_build_object(
           'athlete_id', a.id, 'first_name', a.first_name,
           'age', public.player_age_on(a.dob, public.ta_today(a.org_id)),
           'status', coalesce(case when a.player_profile_id is null and coalesce(pa.status, '') <> 'revoked' then 'none' end, pa.status, 'none'),
           'method', pa.method, 'approval_required', coalesce(pa.approval_required, false),
           'approved_at', pa.approved_at, 'revoked_at', pa.revoked_at, 'expires_at', pa.expires_at,
           'can_reapprove', pa.status is distinct from 'revoked' or pa.revoked_by = auth.uid() or public.is_admin()
                            or coalesce(pa.revoke_reason, '') in ('unlinked', 'expired'))
           order by a.first_name), '[]'::jsonb)
    from public.athletes a
    join public.family_members fm on fm.family_id = a.family_id and fm.profile_id = auth.uid()
    left join public.player_accounts pa on pa.athlete_id = a.id
   where a.org_id = public.current_org_id() and a.archived_at is null and a.status not in ('archived', 'erased');
$$;

-- ---------------------------------------------------------------------------
-- 9) Devices (auth sessions of the child's login) and sign-out
-- ---------------------------------------------------------------------------
create or replace function public.player_devices(p_athlete uuid)
returns jsonb language plpgsql stable security definer set search_path = public, auth as $$
declare v_profile uuid; v jsonb;
begin
  if not (public.is_guardian_of_athlete(p_athlete) or (public.is_admin() and exists (
            select 1 from public.athletes where id = p_athlete and org_id = public.current_org_id()))) then
    raise exception 'NOT_GUARDIAN' using errcode = '42501';
  end if;
  select player_profile_id into v_profile from public.athletes where id = p_athlete;
  if v_profile is null then return '[]'::jsonb; end if;
  execute 'select coalesce(jsonb_agg(jsonb_build_object(''id'', s.id, ''created_at'', s.created_at,
                    ''last_seen_at'', coalesce(s.refreshed_at, s.updated_at), ''user_agent'', left(s.user_agent, 200))
                    order by s.created_at desc), ''[]''::jsonb)
             from auth.sessions s where s.user_id = $1'
    into v using v_profile;
  return v;
end $$;

-- Guardian / admin: sign out every session of the child's login. Used by
-- revoke and "Sign out this phone". Access tokens already issued stop
-- reading data at once because the account is checked on every query.
create or replace function public.player_sign_out_sessions(p_athlete uuid)
returns integer language plpgsql security definer set search_path = public, auth as $$
declare v_profile uuid; v_org uuid; n integer := 0;
begin
  select player_profile_id, org_id into v_profile, v_org from public.athletes where id = p_athlete;
  if not (public.is_service_caller()
          or public.is_guardian_of_athlete(p_athlete)
          or (public.is_admin() and v_org = public.current_org_id())) then
    raise exception 'NOT_GUARDIAN' using errcode = '42501';
  end if;
  if v_profile is null then
    select profile_id into v_profile from public.player_accounts where athlete_id = p_athlete;
  end if;
  if v_profile is null then return 0; end if;
  execute 'delete from auth.sessions where user_id = $1' using v_profile;
  get diagnostics n = row_count;
  insert into public.audit_logs (org_id, actor_id, action, target_table, target_id, new_data)
  values (v_org, auth.uid(), 'player.sessions.sign_out', 'player_accounts', p_athlete, jsonb_build_object('sessions', n));
  return n;
end $$;

-- ---------------------------------------------------------------------------
-- 10) Guardian e-mail invite for the child's own address
-- ---------------------------------------------------------------------------
create or replace function public.player_invite_create(p_athlete uuid, p_email text, p_token_hash text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_me uuid := auth.uid(); v_org uuid := public.current_org_id(); a public.athletes%rowtype; pa public.player_accounts%rowtype;
        v_email citext := lower(btrim(coalesce(p_email, ''))); v_id uuid; v_exp timestamptz;
begin
  if v_me is null or v_org is null then raise exception 'NOT_AUTHENTICATED' using errcode = '42501'; end if;
  if not public.player_portal_on(v_org) then raise exception 'FEATURE_OFF' using errcode = 'P0001'; end if;
  if not coalesce(public.player_app_can_pair(p_athlete), false) then raise exception 'NOT_AUTHORIZED' using errcode = '42501'; end if;
  if v_email = '' or length(v_email) > 254 or v_email !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' or v_email like '%.invalid' then
    raise exception 'INVALID_INPUT' using errcode = 'P0001';
  end if;
  if p_token_hash is null or p_token_hash !~ '^[0-9a-f]{64}$' then raise exception 'INVALID_INPUT' using errcode = 'P0001'; end if;
  select * into a from public.athletes where id = p_athlete and org_id = v_org;
  select * into pa from public.player_accounts where athlete_id = p_athlete;
  if found and pa.status = 'revoked' and pa.revoked_by is not null and pa.revoked_by <> v_me
     and coalesce(pa.revoke_reason, '') not in ('unlinked', 'expired') then
    raise exception 'REVOKED_BY_OTHER' using errcode = 'P0001';
  end if;
  if a.player_profile_id is not null and coalesce(pa.status, 'active') <> 'revoked' then raise exception 'ALREADY_LINKED' using errcode = 'P0001'; end if;
  -- The child's address is never a guardian's or staff member's login.
  if exists (select 1 from public.family_members fm join public.profiles pf on pf.id = fm.profile_id
              where fm.family_id = a.family_id and pf.email = v_email)
     or exists (select 1 from public.staff_roles sr join public.profiles pf on pf.id = sr.profile_id
                 where sr.org_id = v_org and pf.email = v_email and sr.role::text in ('admin', 'finance', 'coach')) then
    raise exception 'PLAYER_IS_GUARDIAN' using errcode = 'P0001';
  end if;
  if (select count(*) from public.invitations where invited_by = v_me and role::text = 'player'
        and created_at > now() - interval '1 hour') >= 5 then
    raise exception 'RATE_LIMITED' using errcode = 'P0001';
  end if;
  update public.invitations set status = 'revoked'
   where org_id = v_org and email = v_email and status = 'pending';
  insert into public.invitations (org_id, email, role, athlete_id, invited_by, token_hash, send_count, last_sent_at)
  values (v_org, v_email, 'player', p_athlete, v_me, p_token_hash, 1, now())
  returning id, expires_at into v_id, v_exp;
  -- Inviting is the guardian's approval: the consent is recorded now (form
  -- version, who, when) and the account is active when the child accepts.
  perform public.player_record_consent(v_org, p_athlete, v_me);
  perform public.ca_audit(v_org, 'player.invite', 'invitations', v_id, jsonb_build_object('athlete_id', p_athlete));
  return jsonb_build_object('invitation_id', v_id, 'expires_at', v_exp);
end $$;

-- ---------------------------------------------------------------------------
-- 11) Settings (admin)
-- ---------------------------------------------------------------------------
create or replace function public.player_portal_settings()
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare v_org uuid := public.current_org_id(); q record;
begin
  if v_org is null or not public.is_admin() then raise exception 'NOT_AUTHORIZED' using errcode = '42501'; end if;
  select * into q from public.player_quiet_hours(v_org);
  return jsonb_build_object(
    'feature_enabled', coalesce(public._org_feature_enabled(v_org, 'player_portal'), false),
    'portal_enabled', public.player_setting_bool(v_org, 'player_portal_enabled', false),
    'approval_age', public.player_guardian_approval_age(v_org),
    'approval_age_floor', public.player_approval_age_floor(v_org),
    'requests_enabled', public.player_setting_bool(v_org, 'player_requests_enabled', true),
    'messaging_enabled', public.player_setting_bool(v_org, 'player_messaging_enabled', true),
    'replies_in_channels', public.player_setting_bool(v_org, 'player_replies_in_channels', true),
    'quiet_start', to_char(q.quiet_start, 'HH24:MI'), 'quiet_end', to_char(q.quiet_end, 'HH24:MI'),
    'retention_months', public.player_retention_months(v_org));
end $$;

create or replace function public.player_portal_settings_save(p jsonb)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_org uuid := public.current_org_id(); v_age integer; v_floor integer; v_ret integer; v_qs text; v_qe text;
begin
  if v_org is null or not public.is_admin() then raise exception 'NOT_AUTHORIZED' using errcode = '42501'; end if;
  v_age := (p->>'approval_age')::integer;
  v_floor := public.player_approval_age_floor(v_org);
  if v_age is null or v_age < v_floor then raise exception 'APPROVAL_AGE_BELOW_FLOOR' using errcode = 'P0001', detail = v_floor::text; end if;
  if v_age > 18 then raise exception 'APPROVAL_AGE_ABOVE_CEILING' using errcode = 'P0001'; end if;
  v_ret := (p->>'retention_months')::integer;
  if v_ret is null or v_ret < 12 or v_ret > 120 then raise exception 'RETENTION_TOO_SHORT' using errcode = 'P0001'; end if;
  v_qs := p->>'quiet_start'; v_qe := p->>'quiet_end';
  if coalesce(v_qs, '') !~ '^([01][0-9]|2[0-3]):[0-5][0-9]$' or coalesce(v_qe, '') !~ '^([01][0-9]|2[0-3]):[0-5][0-9]$' then
    raise exception 'INVALID_QUIET_HOURS' using errcode = 'P0001';
  end if;
  insert into public.app_settings (org_id) values (v_org) on conflict (org_id) do nothing;
  update public.app_settings
     set settings = coalesce(settings, '{}'::jsonb) || jsonb_build_object(
           'player_portal_enabled', case when (p->>'portal_enabled')::boolean then 'true' else 'false' end,
           'player_guardian_approval_age', v_age::text,
           'player_requests_enabled', case when (p->>'requests_enabled')::boolean then 'true' else 'false' end,
           'player_messaging_enabled', case when (p->>'messaging_enabled')::boolean then 'true' else 'false' end,
           'player_replies_in_channels', case when (p->>'replies_in_channels')::boolean then 'true' else 'false' end,
           'player_quiet_start', v_qs, 'player_quiet_end', v_qe,
           'player_message_retention_months', v_ret::text)
   where org_id = v_org;
  perform public.ca_audit(v_org, 'player.settings.save', 'app_settings', v_org, p);
  return public.player_portal_settings();
end $$;

-- ---------------------------------------------------------------------------
-- 12) Roster (data minimisation) and schedule
-- ---------------------------------------------------------------------------
create or replace function public.player_team_roster(p_team uuid)
returns table (athlete_id uuid, first_name text, last_initial text, jersey_number smallint, player_position text,
               photo_path text, is_me boolean)
language sql stable security definer set search_path = public as $$
  select a.id, a.first_name, left(a.last_name, 1), r.jersey_number, r.player_position,
         case when a.id = public.current_player_athlete_id()
                or exists (select 1 from public.consent_acceptances ca join public.consent_forms f on f.id = ca.consent_form_id
                            where ca.athlete_id = a.id and f.key = 'media' and ca.status = 'accepted')
              then a.photo_path end,
         a.id = public.current_player_athlete_id()
    from public.teams t
    join public.ta_roster_on(t.id, public.ta_today(t.org_id)) r on true
    join public.athletes a on a.id = r.athlete_id
   where t.id = p_team and t.org_id = public.current_org_id()
     and public.current_player_athlete_id() is not null
     and exists (select 1 from public.ta_roster_on(t.id, public.ta_today(t.org_id)) me
                  where me.athlete_id = public.current_player_athlete_id())
   order by r.jersey_number nulls last, a.first_name;
$$;

-- The player's week: events they see (player_sees_event) + own booked
-- sessions without an event, with their own RSVP. No money, no notes.
create or replace function public.player_schedule(p_from date, p_to date)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare v_ath uuid := public.current_player_athlete_id(); v_org uuid := public.current_org_id(); v_tz text; v jsonb;
begin
  if v_ath is null then raise exception 'NOT_ACTIVE' using errcode = '42501'; end if;
  if p_from is null or p_to is null or p_to < p_from or p_to - p_from > 31 then raise exception 'INVALID_INPUT' using errcode = 'P0001'; end if;
  v_tz := public.ta_tz(v_org);
  select coalesce(jsonb_agg(x order by x->>'starts_at'), '[]'::jsonb) into v from (
    select jsonb_build_object(
             'kind', case when e.team_id is null and e.training_session_id is not null then 'booked_session'
                          when e.team_id is null then 'club_event' else 'team_event' end,
             'event_id', e.id, 'booking_id', null, 'type', e.type::text, 'title', e.title,
             'starts_at', e.starts_at, 'ends_at', e.ends_at, 'location', coalesce(vn.name, e.location_text),
             'team_id', e.team_id, 'team_name', t.name,
             'status', case when e.status::text = 'cancelled' then 'cancelled' else 'scheduled' end,
             'rsvp', (select r.status from public.event_rsvps r where r.event_id = e.id and r.athlete_id = v_ath),
             'rsvp_open', e.training_session_id is null and e.status::text <> 'cancelled' and e.starts_at > now()) as x
      from public.events e left join public.teams t on t.id = e.team_id
      left join public.venues vn on vn.id = e.venue_id
     where e.org_id = v_org
       and (e.starts_at at time zone v_tz)::date between p_from and p_to
       and public.player_sees_event(e.id)
    union all
    select jsonb_build_object(
             'kind', 'booked_session', 'event_id', null, 'booking_id', b.id, 'type', coalesce(s.kind::text, 'training'),
             'title', s.name, 'starts_at', b.slot_start, 'ends_at', b.slot_end, 'location', null,
             'team_id', null, 'team_name', null,
             'status', case when b.status::text = 'cancelled' then 'cancelled' else 'scheduled' end,
             'rsvp', null, 'rsvp_open', false)
      from public.training_bookings b left join public.training_services s on s.id = b.service_id
     where b.org_id = v_org and b.athlete_id = v_ath and b.status::text in ('booked', 'completed')
       and (b.slot_start at time zone v_tz)::date between p_from and p_to
       and not exists (select 1 from public.events e2 where e2.training_session_id = b.session_id and b.session_id is not null
                         and public.player_sees_event(e2.id))
  ) q;
  return jsonb_build_object('from', p_from, 'to', p_to, 'timezone', v_tz, 'items', v);
end $$;

-- ---------------------------------------------------------------------------
-- 13) Backfill: every existing link becomes an active 'legacy' account.
-- ---------------------------------------------------------------------------
insert into public.player_accounts (org_id, athlete_id, profile_id, method, status, approval_required, guardians_notified_at)
select a.org_id, a.id, a.player_profile_id, 'legacy', 'active', false, null
  from public.athletes a
 where a.player_profile_id is not null
on conflict (athlete_id) do nothing;

-- ---------------------------------------------------------------------------
-- 14) Grants
-- ---------------------------------------------------------------------------
do $$
declare f text; r text;
begin
  -- Internal helpers: definer callers only.
  foreach f in array array[
    'public.player_portal_on(uuid)', 'public.player_approval_age_floor(uuid)', 'public.player_setting_text(uuid, text)',
    'public.player_setting_bool(uuid, text, boolean)', 'public.player_guardian_approval_age(uuid)',
    'public.player_quiet_hours(uuid)', 'public.player_retention_months(uuid)',
    'public.player_accounts_sync()', 'public.player_accounts_self_join_mark()',
    'public.player_account_consent_form(uuid)', 'public.player_record_consent(uuid, uuid, uuid)',
    'public.player_is_guardian(uuid, uuid)', 'public.player_pair_locked(text)',
    'public.player_account_approve_core(uuid, uuid, boolean)', 'public.player_account_revoke_core(uuid, uuid, uuid, text)',
    'public.player_token_row(text, text)'] loop
    execute format('revoke all on function %s from public, anon, authenticated', f);
    if exists (select 1 from pg_roles where rolname = 'service_role') then
      execute format('grant execute on function %s to service_role', f);
    end if;
  end loop;
  -- Service-role entry points (they re-check is_service_caller()).
  foreach f in array array[
    'public.player_pair_peek(text, text)', 'public.player_pair_redeem(text, uuid, text)',
    'public.player_account_issue_token(uuid, uuid, text, text, uuid)', 'public.player_account_expire()',
    'public.player_accounts_to_notify(integer)', 'public.player_guardian_recipients(uuid, uuid)'] loop
    execute format('revoke all on function %s from public, anon, authenticated', f);
    if exists (select 1 from pg_roles where rolname = 'service_role') then
      execute format('grant execute on function %s to service_role', f);
    end if;
  end loop;
  -- Signed-in entry points (caller checked inside).
  foreach f in array array[
    'public.player_account_state()', 'public.has_player_login()', 'public.player_pair_create(uuid, text)',
    'public.player_account_approve(uuid)', 'public.player_account_revoke(uuid, text)',
    'public.player_account_view(text)', 'public.player_account_approve_token(text)',
    'public.guardian_player_accounts()', 'public.player_devices(uuid)', 'public.player_sign_out_sessions(uuid)',
    'public.player_invite_create(uuid, text, text)', 'public.player_portal_settings()',
    'public.player_portal_settings_save(jsonb)', 'public.player_team_roster(uuid)', 'public.player_schedule(date, date)',
    'public.player_age_on(date, date)', 'public.player_gdpr_age(text)'] loop
    execute format('revoke all on function %s from public, anon', f);
    if exists (select 1 from pg_roles where rolname = 'authenticated') then
      execute format('grant execute on function %s to authenticated', f);
    end if;
    if exists (select 1 from pg_roles where rolname = 'service_role') then
      execute format('grant execute on function %s to service_role', f);
    end if;
  end loop;
  -- Signed OUT allowed: the e-mailed revoke link (the safe direction; one use).
  foreach f in array array['public.player_account_revoke_view(text)', 'public.player_account_revoke_token(text)'] loop
    execute format('revoke all on function %s from public', f);
    foreach r in array array['anon', 'authenticated', 'service_role'] loop
      if exists (select 1 from pg_roles where rolname = r) then execute format('grant execute on function %s to %I', f, r); end if;
    end loop;
  end loop;
end $$;
