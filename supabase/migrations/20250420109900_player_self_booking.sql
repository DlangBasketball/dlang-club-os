-- ============================================================================
-- 20250420109900_player_self_booking.sql — Player portal: one decision per
-- request, private 1-on-1 training, self-booking and self-pay (camps and
-- training, same rules).
-- Spec: docs/specs/2026-12-player-portal.md; founder decisions 2026-12-22.
-- Note: docs/audit/2026-12-20/fixes/WAVE2-player-selfpay.md
--
--   1. SPLIT APPROVALS (QA finding A). A player's requests are no longer merged
--      into one guardian consent request: every camp / PT request of a player
--      (relation 'self') gets its own request, so a guardian approves, pays or
--      declines each one, and the player withdraws each one. The "one pending
--      request per (athlete, booker)" unique index now applies to third-party
--      bookers only; gc_open_request() uses the request the player wrapper
--      opened (transaction-local app.gc_request_id).
--   2. 1-ON-1 TRAINING (QA finding B). player_training_availability(): the
--      coach's declared availability for one bookable individual service
--      (times only: templates, windows, blackouts without reasons, busy
--      counts, venue hours). The request still goes through
--      player_request_training -> third_party_training_request, whose
--      bk_family_evaluate / bk_evaluate re-check availability and capacity.
--   3. SELF-BOOKING (founder: "players 13 or older book and pay"; camps
--      follow exactly the same rules as training).
--      * Club settings player_self_booking_enabled (default on) and
--        player_selfpay_min_age (default 13, clamped to the legal floor
--        player_approval_age_floor: US 13, EU member-state age; max 18).
--        NOTE: the older setting / function player_self_booking_min_age
--        (captured from production in 108400) is the minimum age for a
--        player's SELF SIGN-UP (player_self_join, default 12). It is left
--        untouched; this feature uses its own key. The settings API exposes
--        it as `self_booking_min_age`.
--      * player_self_booking_permissions: one row per child, guardian control
--        (on / off / monthly limit). Default: on at or above the club's
--        minimum age, off below it. Any guardian switches it on (not below the
--        legal floor) or off. "Most protective wins": once a guardian switched
--        it off, only THAT guardian (in the parent app, or an admin with the
--        assisted form naming that guardian) switches it back on. A monthly
--        limit set by one guardian can be lowered by anyone, raised or removed
--        only by the guardian who set it. Writes only through the RPCs
--        (guard trigger + flag), audit-logged, RLS on every verb.
--      * When it applies (permission on, every required consent form already
--        on file for the child, within the monthly limit), the player's
--        request skips the guardian: the items are accepted exactly as
--        gc_accept_core() accepts a 'self' request (camp: capacity, age band,
--        day-pick checked by the hold; age-approval band -> club approval;
--        invoice to the FAMILY, never the minor; training: stays 'requested'
--        for the coach, payer = family). A missing guardian-only consent
--        (health / medical, liability, ...) keeps the place held and sends
--        the request to the guardians: the child never signs a consent.
--      * The player may pay ONLY invoices that come from their own self-booked
--        requests (player_invoice_payable): checked server-side; the receipt
--        goes to the family billing e-mail. Nothing is charged automatically:
--        no payment plan of such an invoice may autopay (trigger).
--      * 18+ players book as adults (always self-booking; payer rule of 109810:
--        the family unless they chose to pay themselves).
--
-- Additive and idempotent. Nothing in 109840-109890 is redefined.
-- Redefines (copies of the latest bodies + the changes above):
--   gc_open_request (106300), player_request_prepare, player_request_camp,
--   player_request_training, player_training_catalog, player_requests,
--   guardian_requests (109810), player_portal_settings,
--   player_portal_settings_save (109800).
-- Rollback: docs/audit/2026-12-20/fixes/rollback/20250420109900_player_self_booking_rollback.sql
-- ============================================================================

-- ---------------------------------------------------------------------------
-- 0) Enum value + columns
-- ---------------------------------------------------------------------------
-- Not used by any statement of this migration (safe inside a transaction).
alter type public.notification_type add value if not exists 'player_self_booked';

-- When a player's own request was accepted by the self-booking rule (no guardian).
alter table public.guardian_consent_requests add column if not exists self_booked_at timestamptz;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'guardian_consent_requests_self_booked_chk') then
    alter table public.guardian_consent_requests add constraint guardian_consent_requests_self_booked_chk
      check (self_booked_at is null or (relation = 'self' and status <> 'pending'));
  end if;
end $$;
create index if not exists idx_guardian_consent_requests_self_booked
  on public.guardian_consent_requests(athlete_id, self_booked_at) where self_booked_at is not null;

-- ---------------------------------------------------------------------------
-- 1) Split approvals: one pending request per item for a player's own requests
-- ---------------------------------------------------------------------------
drop index if exists public.guardian_consent_requests_pending_uidx;
create unique index if not exists guardian_consent_requests_pending_tp_uidx
  on public.guardian_consent_requests(athlete_id, booker_profile_id) where status = 'pending' and relation <> 'self';

-- gc_open_request (20250420106300) + the request a player wrapper opened.
create or replace function public.gc_open_request(p_org uuid, p_booker uuid, p_athlete uuid)
returns uuid language plpgsql security definer set search_path = public as $$
declare v_id uuid; r public.guardian_consent_requests%rowtype; l public.athlete_guardian_links%rowtype; c record; v_pin text;
begin
  perform public.gc_expire_due(null);
  -- 109900: a player's own request (player_request_camp / _training) pins the
  -- request it just opened, so items are never merged into another one.
  v_pin := nullif(current_setting('app.gc_request_id', true), '');
  if v_pin is not null then
    select id into v_id from public.guardian_consent_requests
     where id = v_pin::uuid and org_id = p_org and booker_profile_id = p_booker and athlete_id = p_athlete
       and status = 'pending' and relation = 'self'
     for update;
    if v_id is null then raise exception 'CONSENT_NOT_PENDING' using errcode = 'P0001'; end if;
    return v_id;
  end if;
  select id into v_id from public.guardian_consent_requests
   where org_id = p_org and booker_profile_id = p_booker and athlete_id = p_athlete and status = 'pending'
   order by created_at desc limit 1
   for update;
  if v_id is not null then return v_id; end if;
  select * into l from public.athlete_guardian_links
   where org_id = p_org and athlete_id = p_athlete and profile_id = p_booker and status = 'active' and can_register;
  if l.id is not null then
    select * into c from public.athlete_family_consent_contact(p_athlete);
    if c.email is null then raise exception 'NO_GUARDIAN_CONTACT' using errcode = 'P0001'; end if;
    insert into public.guardian_consent_requests
      (org_id, athlete_id, booker_profile_id, guardian_name, guardian_email, relation, existing_child)
    values (p_org, p_athlete, p_booker, coalesce(c.name, 'Guardian'), c.email, public.athlete_link_gc_relation(l.relation), true)
    returning id into v_id;
    return v_id;
  end if;
  select * into r from public.guardian_consent_requests
   where org_id = p_org and booker_profile_id = p_booker and athlete_id = p_athlete
   order by created_at desc limit 1;
  if r.id is null then raise exception 'NOT_A_THIRD_PARTY' using errcode = 'P0002'; end if;
  insert into public.guardian_consent_requests
    (org_id, athlete_id, booker_profile_id, guardian_name, guardian_email, guardian_phone, relation, existing_child)
  values (p_org, p_athlete, p_booker, r.guardian_name, r.guardian_email, r.guardian_phone, r.relation, r.existing_child)
  returning id into v_id;
  return v_id;
end $$;

-- The 'self' booker row only (catalog reads need it; no request is opened).
create or replace function public.player_request_booker(p_org uuid, p_me uuid, a public.athletes)
returns void language plpgsql security definer set search_path = public as $$
begin
  insert into public.participant_bookers (org_id, athlete_id, profile_id, scope, relation, display_name, display_dob)
  values (p_org, a.id, p_me, 'status_only', 'self', left(a.first_name || ' ' || a.last_name, 170), a.dob)
  on conflict (athlete_id, profile_id) do update set relation = 'self';
end $$;

-- 109810 body, except: ALWAYS a new request (one decision per item).
create or replace function public.player_request_prepare(p_org uuid, p_me uuid, a public.athletes)
returns uuid language plpgsql security definer set search_path = public as $$
declare v_req uuid; v_name text; v_email citext; f public.families%rowtype;
begin
  perform public.player_request_booker(p_org, p_me, a);
  perform public.gc_expire_due(null);
  select * into f from public.families where id = a.family_id;
  select pf.full_name, pf.email into v_name, v_email
    from public.family_members fm join public.profiles pf on pf.id = fm.profile_id
   where fm.family_id = a.family_id and pf.is_active and pf.email !~* '\.invalid$'
   order by fm.is_primary desc, fm.created_at limit 1;
  v_email := coalesce(v_email, f.contact_email);
  v_name := coalesce(nullif(btrim(v_name), ''), nullif(btrim(f.contact_name), ''), f.name);
  if v_email is null or v_email !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' then raise exception 'NO_GUARDIAN' using errcode = 'P0001'; end if;
  insert into public.guardian_consent_requests
    (org_id, athlete_id, booker_profile_id, guardian_name, guardian_email, relation, existing_child)
  values (p_org, a.id, p_me, left(v_name, 140), v_email, 'self', true)
  returning id into v_req;
  return v_req;
end $$;

-- ---------------------------------------------------------------------------
-- 2) Settings
-- ---------------------------------------------------------------------------
create or replace function public.player_self_booking_enabled(p_org uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select public.player_setting_bool(p_org, 'player_self_booking_enabled', true);
$$;

-- Default 13, never below the legal floor (US 13 / EU member-state age), max 18.
-- (Not player_self_booking_min_age: that one is the self sign-up age, 108400.)
create or replace function public.player_selfpay_min_age(p_org uuid)
returns integer language sql stable security definer set search_path = public as $$
  select least(18, greatest(public.player_approval_age_floor(p_org),
    coalesce(case when public.player_setting_text(p_org, 'player_selfpay_min_age') ~ '^[0-9]{1,2}$'
                  then public.player_setting_text(p_org, 'player_selfpay_min_age')::integer end, 13)));
$$;

-- 109800 body + the self-booking keys.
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
    'retention_months', public.player_retention_months(v_org),
    'self_booking_enabled', public.player_self_booking_enabled(v_org),
    'self_booking_min_age', public.player_selfpay_min_age(v_org));
end $$;

-- 109800 body + optional self_booking_enabled / self_booking_min_age
-- (absent keys keep the stored value; an older client keeps working).
create or replace function public.player_portal_settings_save(p jsonb)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_org uuid := public.current_org_id(); v_age integer; v_floor integer; v_ret integer; v_qs text; v_qe text;
        v_sb_age integer; v_extra jsonb := '{}'::jsonb;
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
  if p ? 'self_booking_min_age' and p->>'self_booking_min_age' is not null then
    if (p->>'self_booking_min_age') !~ '^[0-9]{1,2}$' then raise exception 'INVALID_INPUT' using errcode = 'P0001'; end if;
    v_sb_age := (p->>'self_booking_min_age')::integer;
    if v_sb_age < v_floor then raise exception 'SELF_BOOKING_AGE_BELOW_FLOOR' using errcode = 'P0001', detail = v_floor::text; end if;
    if v_sb_age > 18 then raise exception 'APPROVAL_AGE_ABOVE_CEILING' using errcode = 'P0001'; end if;
    v_extra := v_extra || jsonb_build_object('player_selfpay_min_age', v_sb_age::text);
  end if;
  if p ? 'self_booking_enabled' and jsonb_typeof(p->'self_booking_enabled') = 'boolean' then
    v_extra := v_extra || jsonb_build_object('player_self_booking_enabled',
                                             case when (p->>'self_booking_enabled')::boolean then 'true' else 'false' end);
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
           'player_message_retention_months', v_ret::text) || v_extra
   where org_id = v_org;
  perform public.ca_audit(v_org, 'player.settings.save', 'app_settings', v_org, p);
  return public.player_portal_settings();
end $$;

-- ---------------------------------------------------------------------------
-- 3) Per-child permission (guardian control)
-- ---------------------------------------------------------------------------
-- Profile references are plain uuids (no FK): an "on delete set null" would
-- be an UPDATE that the guard refuses, and the protective "off_by" must
-- survive the removal of that guardian (same rule as 109870 revoked_by).
create table if not exists public.player_self_booking_permissions (
  id              uuid primary key default gen_random_uuid(),
  org_id          uuid not null references public.organizations(id) on delete cascade,
  athlete_id      uuid not null unique references public.athletes(id) on delete cascade,
  -- null = follow the club default (on at / above the minimum age).
  allowed         boolean,
  -- The guardian who switched it OFF (protective; kept while off).
  off_by          uuid,
  off_at          timestamptz,
  -- Last change: the guardian (in the app, or named in the assisted form).
  set_by          uuid,
  set_at          timestamptz,
  set_via         text,
  -- Assisted form only: the admin who recorded it, how and when the guardian confirmed.
  recorded_by     uuid,
  channel         text,
  confirmed_on    date,
  -- Optional monthly spending limit (club currency).
  monthly_limit   numeric(12,2),
  limit_currency  text,
  limit_set_by    uuid,
  limit_set_at    timestamptz,
  created_at      timestamptz not null default now(),
  updated_at      timestamptz not null default now(),
  constraint player_self_booking_via_chk check (set_via is null or set_via in ('guardian', 'admin_assisted')),
  constraint player_self_booking_channel_chk check (channel is null or channel in ('in_person', 'phone', 'email', 'paper_form')),
  constraint player_self_booking_limit_chk check (monthly_limit is null or (monthly_limit >= 0 and monthly_limit <= 100000)),
  constraint player_self_booking_currency_chk check (limit_currency is null or limit_currency ~ '^[A-Z]{3}$'),
  constraint player_self_booking_off_chk check (off_by is null or allowed is false)
);
create index if not exists idx_player_self_booking_org on public.player_self_booking_permissions(org_id);

drop trigger if exists trg_player_self_booking_updated on public.player_self_booking_permissions;
create trigger trg_player_self_booking_updated before update on public.player_self_booking_permissions
  for each row execute function public.set_updated_at();
drop trigger if exists trg_audit_player_self_booking on public.player_self_booking_permissions;
create trigger trg_audit_player_self_booking after insert or update or delete on public.player_self_booking_permissions
  for each row execute function public.ca_audit_trigger();

-- Writes only through the sanctioned RPCs (transaction flag for that athlete),
-- whatever the role (service role included). Delete only in the cascade of
-- the athlete / club deletion.
create or replace function public.player_self_booking_guard()
returns trigger language plpgsql set search_path = public as $$
begin
  if tg_op = 'DELETE' then
    if not exists (select 1 from public.athletes where id = old.athlete_id) then return old; end if;
    raise exception 'IMMUTABLE' using errcode = '42501';
  end if;
  if coalesce(current_setting('app.player_selfbook_ok', true), '') is distinct from new.athlete_id::text then
    raise exception 'SELF_BOOKING_LOCKED' using errcode = '42501';
  end if;
  if tg_op = 'UPDATE' and (new.org_id is distinct from old.org_id or new.athlete_id is distinct from old.athlete_id) then
    raise exception 'IMMUTABLE' using errcode = '42501';
  end if;
  if not exists (select 1 from public.athletes a where a.id = new.athlete_id and a.org_id = new.org_id) then
    raise exception 'NOT_FOUND' using errcode = 'P0002';
  end if;
  return new;
end $$;
drop trigger if exists trg_player_self_booking_guard on public.player_self_booking_permissions;
create trigger trg_player_self_booking_guard before insert or update or delete on public.player_self_booking_permissions
  for each row execute function public.player_self_booking_guard();

alter table public.player_self_booking_permissions enable row level security;
alter table public.player_self_booking_permissions force row level security;
drop policy if exists platform_tenant_isolation on public.player_self_booking_permissions;
create policy platform_tenant_isolation on public.player_self_booking_permissions as restrictive for all
  using (org_id = (select public.current_org_id())) with check (org_id = (select public.current_org_id()));
drop policy if exists platform_suspension_guard on public.player_self_booking_permissions;
create policy platform_suspension_guard on public.player_self_booking_permissions as restrictive for all
  using (not coalesce(org_id = any ((select public.suspended_org_ids())::uuid[]), false))
  with check (not coalesce(org_id = any ((select public.suspended_org_ids())::uuid[]), false));
-- Read: admins of the club and the child's guardians. Writes: the RPCs only.
drop policy if exists player_self_booking_select on public.player_self_booking_permissions;
create policy player_self_booking_select on public.player_self_booking_permissions for select
  using (org_id = public.current_org_id() and (public.is_admin() or public.is_guardian_of_athlete(athlete_id)));
drop policy if exists player_self_booking_insert on public.player_self_booking_permissions;
create policy player_self_booking_insert on public.player_self_booking_permissions for insert with check (false);
drop policy if exists player_self_booking_update on public.player_self_booking_permissions;
create policy player_self_booking_update on public.player_self_booking_permissions for update using (false) with check (false);
drop policy if exists player_self_booking_delete on public.player_self_booking_permissions;
create policy player_self_booking_delete on public.player_self_booking_permissions for delete using (false);

revoke all on public.player_self_booking_permissions from anon;
do $$
begin
  if exists (select 1 from pg_roles where rolname = 'authenticated') then
    revoke insert, update, delete, truncate on public.player_self_booking_permissions from authenticated;
    grant select on public.player_self_booking_permissions to authenticated;
  end if;
  if exists (select 1 from pg_roles where rolname = 'service_role') then
    grant select, insert, update, delete on public.player_self_booking_permissions to service_role;
    revoke truncate on public.player_self_booking_permissions from service_role;
  end if;
end $$;

-- ---------------------------------------------------------------------------
-- 4) Effective permission, spend, consents on file
-- ---------------------------------------------------------------------------
-- Self-booked amount of the athlete in the current club month, in p_currency
-- (items not cancelled).
create or replace function public.player_self_booking_spent(p_athlete uuid, p_currency text)
returns numeric language plpgsql stable security definer set search_path = public as $$
declare v_org uuid; v_tz text; v_from timestamptz;
begin
  select org_id into v_org from public.athletes where id = p_athlete;
  if v_org is null then return 0; end if;
  v_tz := public.ta_tz(v_org);
  v_from := date_trunc('month', now() at time zone v_tz) at time zone v_tz;
  return coalesce((
    select sum(x.amt) from (
      select coalesce(g.price_amount, 0) as amt, upper(coalesce(g.price_currency, public.org_currency(c.org_id))) as cur
        from public.guardian_consent_requests c
        join public.registrations g on g.id = any(c.registration_ids) and g.org_id = c.org_id
       where c.athlete_id = p_athlete and c.self_booked_at >= v_from and g.status::text <> 'cancelled'
      union all
      select coalesce(b.price_chf, 0), upper(coalesce(b.currency, public.org_currency(c.org_id)))
        from public.guardian_consent_requests c
        join public.training_bookings b on b.id = any(c.booking_ids) and b.org_id = c.org_id
       where c.athlete_id = p_athlete and c.self_booked_at >= v_from and b.status::text <> 'cancelled') x
     where x.cur = upper(coalesce(p_currency, ''))), 0);
end $$;

-- Effective state for one athlete (internal; callers check who asks).
--   allowed: the child's request skips the guardian now (before the limit /
--   consent checks). reason: adult | club_off | below_floor | guardian_on |
--   guardian_off | default_on | default_off.
create or replace function public.player_self_booking_state(p_athlete uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare a public.athletes%rowtype; p public.player_self_booking_permissions%rowtype;
        v_age int; v_min int; v_floor int; v_allowed boolean; v_reason text; v_default boolean; v_cur text;
begin
  select * into a from public.athletes where id = p_athlete;
  if not found then return null; end if;
  v_age := public.player_age_on(a.dob, public.ta_today(a.org_id));
  v_min := public.player_selfpay_min_age(a.org_id);
  v_floor := public.player_approval_age_floor(a.org_id);
  v_cur := upper(public.org_currency(a.org_id));
  select * into p from public.player_self_booking_permissions where athlete_id = p_athlete;
  v_default := coalesce(v_age >= v_min, false);
  if coalesce(v_age >= 18, false) then
    v_allowed := true; v_reason := 'adult';
  elsif not public.player_self_booking_enabled(a.org_id) then
    v_allowed := false; v_reason := 'club_off';
  elsif v_age is null or v_age < v_floor then
    v_allowed := false; v_reason := 'below_floor';
  elsif p.allowed is not null then
    v_allowed := p.allowed; v_reason := case when p.allowed then 'guardian_on' else 'guardian_off' end;
  else
    v_allowed := v_default; v_reason := case when v_default then 'default_on' else 'default_off' end;
  end if;
  return jsonb_build_object(
    'athlete_id', a.id, 'allowed', v_allowed, 'reason', v_reason, 'adult', coalesce(v_age >= 18, false),
    'age', v_age, 'min_age', v_min, 'legal_floor', v_floor, 'club_enabled', public.player_self_booking_enabled(a.org_id),
    'default_allowed', v_default, 'explicit', p.allowed is not null, 'off_by', p.off_by, 'off_at', p.off_at,
    'set_by', p.set_by, 'set_at', p.set_at, 'set_via', p.set_via,
    'monthly_limit', p.monthly_limit, 'limit_currency', coalesce(p.limit_currency, v_cur), 'limit_set_by', p.limit_set_by,
    'currency', v_cur, 'spent_this_month', public.player_self_booking_spent(a.id, coalesce(p.limit_currency, v_cur)));
end $$;

-- Every REQUIRED consent form of the request is on file for the athlete
-- (latest acceptance of that form version is 'accepted'). The player never
-- accepts a consent for a guardian: missing ones send the request to them.
create or replace function public.player_consents_on_file(p_athlete uuid, p_forms jsonb)
returns boolean language sql stable security definer set search_path = public as $$
  select not exists (
    select 1 from jsonb_array_elements(coalesce(p_forms, '[]'::jsonb)) f
     where coalesce((f->>'required')::boolean, false)
       and not coalesce((
         select ca.status::text = 'accepted'
           from public.consent_acceptances ca
          where ca.athlete_id = p_athlete and ca.consent_form_id = (f->>'id')::uuid
          order by ca.accepted_at desc, ca.created_at desc limit 1), false));
$$;

-- ---------------------------------------------------------------------------
-- 5) Guardian control (parent app) + admin-assisted form
-- ---------------------------------------------------------------------------
create or replace function public.guardian_self_booking_view(p_athlete uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare v_me uuid := auth.uid(); v_org uuid := public.current_org_id(); a public.athletes%rowtype; st jsonb;
        v_staff boolean;
begin
  if v_me is null or v_org is null then raise exception 'NOT_AUTHENTICATED' using errcode = '42501'; end if;
  select * into a from public.athletes where id = p_athlete and org_id = v_org;
  if not found then raise exception 'NOT_FOUND' using errcode = 'P0002'; end if;
  v_staff := public.player_admin_can_manage(p_athlete);
  if not public.player_is_guardian(p_athlete, v_me) and not v_staff then raise exception 'NOT_FOUND' using errcode = 'P0002'; end if;
  st := public.player_self_booking_state(p_athlete);
  return jsonb_build_object(
    'athlete_id', a.id, 'first_name', a.first_name,
    'allowed', st->'allowed', 'reason', st->'reason', 'adult', st->'adult', 'min_age', st->'min_age',
    'legal_floor', st->'legal_floor', 'club_enabled', st->'club_enabled', 'default_allowed', st->'default_allowed',
    'explicit', st->'explicit', 'set_at', st->'set_at', 'set_via', st->'set_via',
    'off_by_me', (st->>'off_by') is not null and (st->>'off_by')::uuid = v_me,
    'locked_by_other', (st->>'off_by') is not null and (st->>'off_by')::uuid <> v_me,
    'off_by_name', case when v_staff and (st->>'off_by') is not null
                        then (select full_name from public.profiles where id = (st->>'off_by')::uuid) end,
    'off_by_id', case when v_staff then st->'off_by' end,
    'can_turn_on', not (st->>'allowed')::boolean and not (st->>'adult')::boolean and (st->>'club_enabled')::boolean
                   and (st->>'reason') <> 'below_floor'
                   and ((st->>'off_by') is null or (st->>'off_by')::uuid = v_me),
    'can_turn_off', (st->>'allowed')::boolean and not (st->>'adult')::boolean,
    'monthly_limit', st->'monthly_limit', 'currency', st->'limit_currency',
    'limit_locked_by_other', (st->>'limit_set_by') is not null and (st->>'limit_set_by')::uuid <> v_me,
    'spent_this_month', st->'spent_this_month');
end $$;

create or replace function public.guardian_self_booking_set(p_athlete uuid, p_allowed boolean)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_me uuid := auth.uid(); v_org uuid := public.current_org_id(); a public.athletes%rowtype;
        p public.player_self_booking_permissions%rowtype; st jsonb; v_off uuid;
begin
  if v_me is null or v_org is null then raise exception 'NOT_AUTHENTICATED' using errcode = '42501'; end if;
  select * into a from public.athletes where id = p_athlete and org_id = v_org for update;
  if not found then raise exception 'NOT_FOUND' using errcode = 'P0002'; end if;
  if not public.player_is_guardian(p_athlete, v_me) then raise exception 'NOT_GUARDIAN' using errcode = '42501'; end if;
  if not public.player_portal_on(v_org) then raise exception 'FEATURE_OFF' using errcode = 'P0001'; end if;
  if p_allowed is null then raise exception 'INVALID_INPUT' using errcode = 'P0001'; end if;
  st := public.player_self_booking_state(p_athlete);
  if (st->>'adult')::boolean then raise exception 'NOT_APPLICABLE' using errcode = 'P0001'; end if;
  select * into p from public.player_self_booking_permissions where athlete_id = p_athlete for update;
  if p_allowed then
    if not (st->>'club_enabled')::boolean then raise exception 'SELF_BOOKING_OFF' using errcode = 'P0001'; end if;
    if (st->>'reason') = 'below_floor' then raise exception 'BELOW_LEGAL_AGE' using errcode = 'P0001'; end if;
    -- Most protective wins: only the guardian who switched it off.
    if p.off_by is not null and p.off_by <> v_me then raise exception 'SELF_BOOKING_OFF_BY_OTHER' using errcode = 'P0001'; end if;
    v_off := null;
  else
    -- Already off by someone: that guardian keeps the lock.
    v_off := case when p.allowed is false and p.off_by is not null then p.off_by else v_me end;
  end if;
  if p.id is not null and p.allowed is not distinct from p_allowed and p.off_by is not distinct from v_off then
    return public.guardian_self_booking_view(p_athlete);
  end if;
  perform set_config('app.player_selfbook_ok', p_athlete::text, true);
  insert into public.player_self_booking_permissions
    (org_id, athlete_id, allowed, off_by, off_at, set_by, set_at, set_via, recorded_by, channel, confirmed_on)
  values (v_org, p_athlete, p_allowed, v_off, case when p_allowed then null else now() end, v_me, now(), 'guardian', null, null, null)
  on conflict (athlete_id) do update
     set allowed = excluded.allowed, off_by = excluded.off_by,
         off_at = case when excluded.allowed then null
                       when public.player_self_booking_permissions.allowed is false then coalesce(public.player_self_booking_permissions.off_at, now())
                       else now() end,
         set_by = excluded.set_by, set_at = excluded.set_at, set_via = excluded.set_via,
         recorded_by = null, channel = null, confirmed_on = null;
  perform set_config('app.player_selfbook_ok', '', true);
  perform public.ca_audit(v_org, case when p_allowed then 'player.self_booking.on' else 'player.self_booking.off' end,
                          'player_self_booking_permissions', p_athlete,
                          jsonb_build_object('guardian_profile_id', v_me, 'via', 'guardian', 'previous', st->'reason'));
  return public.guardian_self_booking_view(p_athlete);
exception when others then
  perform set_config('app.player_selfbook_ok', '', true);
  raise;
end $$;

-- Monthly limit (null = none). Anyone lowers / sets one; raising or removing
-- another guardian's limit is refused.
create or replace function public.guardian_self_booking_limit(p_athlete uuid, p_limit numeric)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_me uuid := auth.uid(); v_org uuid := public.current_org_id(); a public.athletes%rowtype;
        p public.player_self_booking_permissions%rowtype; v_cur text; v_limit numeric;
begin
  if v_me is null or v_org is null then raise exception 'NOT_AUTHENTICATED' using errcode = '42501'; end if;
  select * into a from public.athletes where id = p_athlete and org_id = v_org for update;
  if not found then raise exception 'NOT_FOUND' using errcode = 'P0002'; end if;
  if not public.player_is_guardian(p_athlete, v_me) then raise exception 'NOT_GUARDIAN' using errcode = '42501'; end if;
  if not public.player_portal_on(v_org) then raise exception 'FEATURE_OFF' using errcode = 'P0001'; end if;
  if coalesce(public.player_age_on(a.dob, public.ta_today(v_org)) >= 18, false) then
    raise exception 'NOT_APPLICABLE' using errcode = 'P0001';
  end if;
  v_cur := upper(public.org_currency(v_org));
  if p_limit is not null and (p_limit < 0 or p_limit > 100000) then raise exception 'INVALID_INPUT' using errcode = 'P0001'; end if;
  v_limit := case when p_limit is null then null else round(p_limit, public.currency_exponent(v_cur)) end;
  select * into p from public.player_self_booking_permissions where athlete_id = p_athlete for update;
  if p.monthly_limit is not null and p.limit_set_by is not null and p.limit_set_by <> v_me
     and (v_limit is null or v_limit > p.monthly_limit) then
    raise exception 'LIMIT_SET_BY_OTHER' using errcode = 'P0001';
  end if;
  if p.id is not null and p.monthly_limit is not distinct from v_limit then
    return public.guardian_self_booking_view(p_athlete);
  end if;
  perform set_config('app.player_selfbook_ok', p_athlete::text, true);
  insert into public.player_self_booking_permissions (org_id, athlete_id, monthly_limit, limit_currency, limit_set_by, limit_set_at)
  values (v_org, p_athlete, v_limit, case when v_limit is not null then v_cur end, case when v_limit is not null then v_me end,
          case when v_limit is not null then now() end)
  on conflict (athlete_id) do update
     set monthly_limit = excluded.monthly_limit, limit_currency = excluded.limit_currency,
         limit_set_by = excluded.limit_set_by, limit_set_at = excluded.limit_set_at;
  perform set_config('app.player_selfbook_ok', '', true);
  perform public.ca_audit(v_org, 'player.self_booking.limit', 'player_self_booking_permissions', p_athlete,
                          jsonb_build_object('guardian_profile_id', v_me, 'limit', v_limit, 'currency', v_cur,
                                             'previous', p.monthly_limit));
  return public.guardian_self_booking_view(p_athlete);
exception when others then
  perform set_config('app.player_selfbook_ok', '', true);
  raise;
end $$;

-- Admin-assisted (a guardian asked the office). Same rules as the guardian,
-- for the NAMED guardian: switching it back on after a guardian's "off" needs
-- that guardian. Named guardian: established (24 h), not club staff.
create or replace function public.player_self_booking_admin_set(
  p_athlete uuid, p_guardian uuid, p_allowed boolean, p_channel text, p_confirmed_on date, p_confirmed boolean)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_me uuid := auth.uid(); v_org uuid := public.current_org_id(); a public.athletes%rowtype;
        p public.player_self_booking_permissions%rowtype; st jsonb; v_today date; v_off uuid;
begin
  if v_me is null or v_org is null then raise exception 'NOT_AUTHENTICATED' using errcode = '42501'; end if;
  if not public.player_admin_can_manage(p_athlete) then raise exception 'NOT_AUTHORIZED' using errcode = '42501'; end if;
  if not public.player_portal_on(v_org) then raise exception 'FEATURE_OFF' using errcode = 'P0001'; end if;
  if p_confirmed is not true then raise exception 'CONSENT_REQUIRED' using errcode = 'P0001'; end if;
  v_today := public.ta_today(v_org);
  if p_allowed is null or p_guardian is null or p_channel is null or p_channel not in ('in_person', 'phone', 'email', 'paper_form')
     or p_confirmed_on is null or p_confirmed_on < v_today - 365 then
    raise exception 'INVALID_INPUT' using errcode = 'P0001';
  end if;
  if p_confirmed_on > v_today then raise exception 'DATE_IN_FUTURE' using errcode = 'P0001'; end if;
  select * into a from public.athletes where id = p_athlete and org_id = v_org for update;
  st := public.player_self_booking_state(p_athlete);
  if (st->>'adult')::boolean then raise exception 'NOT_APPLICABLE' using errcode = 'P0001'; end if;
  if not public.player_is_guardian(p_athlete, p_guardian) then raise exception 'GUARDIAN_MISMATCH' using errcode = 'P0001'; end if;
  if public.player_is_club_staff(v_org, p_guardian) then raise exception 'GUARDIAN_IS_STAFF' using errcode = 'P0001'; end if;
  if not exists (select 1 from public.family_members fm
                  where fm.family_id = a.family_id and fm.profile_id = p_guardian
                    and fm.created_at <= now() - interval '24 hours') then
    raise exception 'GUARDIAN_TOO_NEW' using errcode = 'P0001';
  end if;
  select * into p from public.player_self_booking_permissions where athlete_id = p_athlete for update;
  if p_allowed then
    if not (st->>'club_enabled')::boolean then raise exception 'SELF_BOOKING_OFF' using errcode = 'P0001'; end if;
    if (st->>'reason') = 'below_floor' then raise exception 'BELOW_LEGAL_AGE' using errcode = 'P0001'; end if;
    if p.off_by is not null and p.off_by <> p_guardian then raise exception 'SELF_BOOKING_OFF_BY_OTHER' using errcode = 'P0001'; end if;
    v_off := null;
  else
    v_off := case when p.allowed is false and p.off_by is not null then p.off_by else p_guardian end;
  end if;
  perform set_config('app.player_selfbook_ok', p_athlete::text, true);
  insert into public.player_self_booking_permissions
    (org_id, athlete_id, allowed, off_by, off_at, set_by, set_at, set_via, recorded_by, channel, confirmed_on)
  values (v_org, p_athlete, p_allowed, v_off, case when p_allowed then null else now() end, p_guardian, now(), 'admin_assisted',
          v_me, p_channel, p_confirmed_on)
  on conflict (athlete_id) do update
     set allowed = excluded.allowed, off_by = excluded.off_by,
         off_at = case when excluded.allowed then null
                       when public.player_self_booking_permissions.allowed is false then coalesce(public.player_self_booking_permissions.off_at, now())
                       else now() end,
         set_by = excluded.set_by, set_at = excluded.set_at, set_via = excluded.set_via,
         recorded_by = excluded.recorded_by, channel = excluded.channel, confirmed_on = excluded.confirmed_on;
  perform set_config('app.player_selfbook_ok', '', true);
  perform public.ca_audit(v_org, case when p_allowed then 'player.self_booking.on' else 'player.self_booking.off' end,
                          'player_self_booking_permissions', p_athlete,
                          jsonb_build_object('guardian_profile_id', p_guardian, 'via', 'admin_assisted', 'recorded_by', v_me,
                                             'channel', p_channel, 'confirmed_on', p_confirmed_on, 'previous', st->'reason'));
  return public.guardian_self_booking_view(p_athlete);
exception when others then
  perform set_config('app.player_selfbook_ok', '', true);
  raise;
end $$;

-- ---------------------------------------------------------------------------
-- 6) Self-booking at request time (camps and training, same rules)
-- ---------------------------------------------------------------------------
-- Called by the player wrappers right after the hold (same transaction).
-- Accepts the request exactly as gc_accept_core() accepts a 'self' request
-- (109810), without a guardian: no consent is recorded (the forms are
-- already on file), the family pays (never the minor). Otherwise leaves the
-- request pending (place held) for the guardians and returns the reason.
create or replace function public.player_self_book_try(p_request uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  r      public.guardian_consent_requests%rowtype;
  a      public.athletes%rowtype;
  st     jsonb;
  g      public.registrations%rowtype;
  v_prog public.programs%rowtype;
  v_ed   public.camp_editions%rowtype;
  v_fam  public.families%rowtype;
  b      record;
  v_amount numeric := 0;
  v_curs text[];
  v_limit numeric;
  v_band text; v_age int; v_inv uuid; v_invnum text; v_desc text;
  v_invoices jsonb := '[]'::jsonb;
  v_payer uuid; v_bname text;
begin
  select * into r from public.guardian_consent_requests
   where id = p_request and booker_profile_id = auth.uid() and relation = 'self' and status = 'pending'
     and org_id = public.current_org_id()
   for update;
  if not found then return jsonb_build_object('self_booked', false, 'reason', 'not_pending'); end if;
  -- Serialise the spend check of one child.
  select * into a from public.athletes where id = r.athlete_id and org_id = r.org_id for update;
  st := public.player_self_booking_state(a.id);
  if not coalesce((st->>'allowed')::boolean, false) then
    return jsonb_build_object('self_booked', false, 'reason', st->>'reason');
  end if;
  if not public.player_consents_on_file(a.id, r.consent_forms) then
    return jsonb_build_object('self_booked', false, 'reason', 'consents');
  end if;
  select coalesce(sum(x.amt), 0), array_agg(distinct x.cur) into v_amount, v_curs from (
    select coalesce(g2.price_amount, 0) as amt, upper(coalesce(g2.price_currency, public.org_currency(r.org_id))) as cur
      from public.registrations g2 where g2.id = any(r.registration_ids) and g2.org_id = r.org_id
    union all
    select coalesce(b2.price_chf, 0), upper(coalesce(b2.currency, public.org_currency(r.org_id)))
      from public.training_bookings b2 where b2.id = any(r.booking_ids) and b2.org_id = r.org_id) x;
  v_limit := nullif(st->>'monthly_limit', '')::numeric;
  if v_limit is not null and not (st->>'adult')::boolean then
    if v_amount > 0 and (coalesce(array_length(v_curs, 1), 0) <> 1 or v_curs[1] <> upper(st->>'limit_currency')
                         or (st->>'spent_this_month')::numeric + v_amount > v_limit) then
      return jsonb_build_object('self_booked', false, 'reason', 'limit');
    end if;
  end if;

  select * into v_fam from public.families where id = a.family_id;
  perform set_config('app.gc_internal', 'on', true);
  perform set_config('app.camp_pricing', 'on', true);
  perform set_config('app.camp_approval', 'on', true);
  for g in select * from public.registrations
            where id = any(r.registration_ids) and org_id = r.org_id and guardian_consent_status = 'awaiting'
              and status = 'pending' for update loop
    select * into v_prog from public.programs where id = g.program_id;
    select * into v_ed from public.camp_editions where id = g.camp_edition_id;
    v_age := public.camp_age_on_start(a.dob, v_ed.starts_on);
    v_band := public.camp_age_band(v_age, v_prog.min_age, v_prog.max_age, v_prog.approval_age_min, v_prog.approval_age_max);
    if v_band = 'approval' then
      update public.registrations
         set status = 'pending_approval', approval_status = 'pending', approval_request_id = gen_random_uuid(),
             approval_requested_at = now(), approval_age = v_age, guardian_consent_status = 'accepted'
       where id = g.id;
    elsif v_band in ('too_young', 'too_old') then
      update public.registrations
         set status = 'cancelled', cancelled_at = now(), cancellation_reason = 'AGE_OUT_OF_RANGE', guardian_consent_status = 'accepted'
       where id = g.id;
    elsif coalesce(g.price_amount, 0) > 0 and g.invoice_id is null then
      v_invnum := public.next_invoice_number(r.org_id);
      if public.player_family_pays(a.id, v_ed.starts_on) then
        insert into public.invoices (org_id, number, family_id, athlete_id, program_id, registration_id, description, status,
                                     due_date, currency, total_chf, payer_id, payer_kind, payer_profile_id, payer_name)
        values (r.org_id, v_invnum, a.family_id, a.id, g.program_id, g.id, left(v_prog.name, 500), 'sent',
                public.ca_org_today(r.org_id) + 14, g.price_currency, g.price_amount, null, 'family', null,
                left(coalesce(nullif(btrim(v_fam.contact_name), ''), v_fam.name), 140))
        returning id into v_inv;
      else
        -- 18+ who chose to pay themselves (109810 rule).
        v_payer := public.gc_booker_payer(r.org_id, r.booker_profile_id);
        select full_name into v_bname from public.profiles where id = r.booker_profile_id;
        insert into public.invoices (org_id, number, family_id, athlete_id, program_id, registration_id, description, status,
                                     due_date, currency, total_chf, payer_id, payer_kind, payer_profile_id, payer_name)
        values (r.org_id, v_invnum, a.family_id, a.id, g.program_id, g.id, left(v_prog.name, 500), 'sent',
                public.ca_org_today(r.org_id) + 14, g.price_currency, g.price_amount, v_payer, 'other', r.booker_profile_id,
                left(v_bname, 140))
        returning id into v_inv;
      end if;
      v_desc := v_prog.name || coalesce(' — ' || (g.price_snapshot->>'option_label'), '') || ' — ' || a.first_name || ' ' || a.last_name;
      insert into public.invoice_items (org_id, invoice_id, description, quantity, unit_price_chf, amount_chf)
      values (r.org_id, v_inv, left(v_desc, 500), 1, g.price_list_amount, g.price_list_amount);
      update public.registrations set invoice_id = v_inv, guardian_consent_status = 'accepted' where id = g.id;
      v_invoices := v_invoices || to_jsonb(v_inv);
    else
      update public.registrations set status = 'confirmed', guardian_consent_status = 'accepted' where id = g.id;
    end if;
  end loop;
  perform set_config('app.camp_approval', 'off', true);
  perform set_config('app.camp_pricing', 'off', true);
  perform set_config('app.bk_internal', 'on', true);
  for b in select id, slot_start from public.training_bookings
            where id = any(r.booking_ids) and org_id = r.org_id and guardian_consent_status = 'awaiting' loop
    if public.player_family_pays(a.id, (b.slot_start at time zone public.ta_tz(r.org_id))::date) then
      update public.training_bookings set guardian_consent_status = 'accepted', payer_id = null where id = b.id;
    else
      update public.training_bookings set guardian_consent_status = 'accepted' where id = b.id;
    end if;
    perform public.bk_enqueue_notifications(b.id, 'requested');
  end loop;
  perform set_config('app.bk_internal', '', true);
  perform set_config('app.gc_internal', '', true);

  update public.guardian_consent_requests
     set status = 'accepted', accepted_at = now(), accepted_keys = '{}', self_booked_at = now()
   where id = r.id;
  perform public.ca_audit(r.org_id, 'player.self_booking.booked', 'guardian_consent_requests', r.id,
                          jsonb_build_object('athlete_id', a.id, 'reason', st->>'reason', 'amount', v_amount,
                                             'currency', case when coalesce(array_length(v_curs, 1), 0) = 1 then v_curs[1] end,
                                             'invoice_ids', v_invoices));
  return jsonb_build_object('self_booked', true, 'reason', st->>'reason', 'invoice_ids', v_invoices);
exception when others then
  perform set_config('app.camp_approval', 'off', true);
  perform set_config('app.camp_pricing', 'off', true);
  perform set_config('app.bk_internal', '', true);
  perform set_config('app.gc_internal', '', true);
  raise;
end $$;

-- Outcome of an already-made request (idempotent replay of a wrapper).
create or replace function public.player_self_book_outcome(p_request uuid)
returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object('self_booked', c.self_booked_at is not null,
                            'reason', case when c.self_booked_at is not null then 'replayed' else 'guardian' end)
    from public.guardian_consent_requests c
   where c.id = p_request and c.booker_profile_id = auth.uid() and c.org_id = public.current_org_id();
$$;

-- ---------------------------------------------------------------------------
-- 7) Player request wrappers (109810 bodies + split + self-booking)
-- ---------------------------------------------------------------------------
create or replace function public.player_request_camp(p_payload jsonb, p_request_id uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  a public.athletes%rowtype; v_org uuid := public.current_org_id(); v_me uuid := auth.uid();
  v_ed public.camp_editions%rowtype; v_grp uuid; v_opt public.camp_price_options%rowtype; v_days jsonb; v_res jsonb; v_age int;
  v_replay boolean; v_req uuid; v_sb jsonb;
begin
  a := public.player_request_guard();
  if p_request_id is null then raise exception 'INVALID_INPUT' using errcode = 'P0001'; end if;
  select * into v_ed from public.camp_editions
   where id = nullif(p_payload->>'edition_id', '')::uuid and org_id = v_org
     and program_id = nullif(p_payload->>'program_id', '')::uuid;
  if not found then raise exception 'NOT_FOUND' using errcode = 'P0002'; end if;
  v_age := public.camp_age_on_start(a.dob, v_ed.starts_on);
  v_grp := nullif(p_payload->>'age_group_id', '')::uuid;
  if v_grp is null then
    select g.id into v_grp from public.camp_age_groups g
     where g.program_id = v_ed.program_id and g.org_id = v_org and g.is_active
       and (g.min_age is null or v_age >= g.min_age) and (g.max_age is null or v_age <= g.max_age)
     order by g.sort limit 1;
  end if;
  select * into v_opt from public.camp_price_options o
   where o.program_id = v_ed.program_id and o.org_id = v_org and o.is_active and (o.edition_id is null or o.edition_id = v_ed.id)
     and (nullif(p_payload->>'price_option_id', '') is null or o.id = (p_payload->>'price_option_id')::uuid)
   order by o.days_count desc, o.sort limit 1;
  if not found then raise exception 'NOT_FOUND' using errcode = 'P0002'; end if;
  v_days := p_payload->'days';
  if v_days is null or jsonb_typeof(v_days) <> 'array' or jsonb_array_length(v_days) = 0 then
    select coalesce(jsonb_agg(d order by d), '[]'::jsonb) into v_days from (
      select to_char(d, 'YYYY-MM-DD') as d from generate_series(v_ed.starts_on, v_ed.ends_on, interval '1 day') d
       where extract(isodow from d) < 6) x;
    if v_opt.days_count is not null and v_opt.days_count < jsonb_array_length(v_days) then
      raise exception 'DAYS_REQUIRED' using errcode = 'P0001';
    end if;
  end if;
  v_replay := public.bk_replay(p_request_id, 'tp_camp_hold') is not null;
  if not v_replay then
    -- 109900: a new request of its own (one decision per item).
    v_req := public.player_request_prepare(v_org, v_me, a);
    perform set_config('app.gc_request_id', v_req::text, true);
  end if;
  v_res := public.third_party_camp_hold(jsonb_build_object(
             'program_id', v_ed.program_id, 'edition_id', v_ed.id, 'athlete_id', a.id, 'age_group_id', v_grp,
             'price_option_id', v_opt.id, 'days', v_days, 'token_hash', p_payload->>'token_hash'), p_request_id);
  perform set_config('app.gc_request_id', '', true);
  perform public.player_drop_self_payer(v_org, v_me);
  v_sb := case when v_replay then public.player_self_book_outcome((v_res->>'consent_request_id')::uuid)
               else public.player_self_book_try((v_res->>'consent_request_id')::uuid) end;
  -- Whitelisted (no price).
  return jsonb_build_object('consent_request_id', v_res->>'consent_request_id', 'item_id', v_res->>'registration_id',
                            'expires_at', case when coalesce((v_sb->>'self_booked')::boolean, false) then null else v_res->>'expires_at' end,
                            'replayed', coalesce((v_res->>'replayed')::boolean, false),
                            'age_band', v_res->>'age_band',
                            'self_booked', coalesce((v_sb->>'self_booked')::boolean, false), 'reason', v_sb->>'reason');
exception when others then
  perform set_config('app.gc_request_id', '', true);
  raise;
end $$;

create or replace function public.player_request_training(p_payload jsonb, p_request_id uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
declare a public.athletes%rowtype; v_org uuid := public.current_org_id(); v_me uuid := auth.uid(); v_res jsonb;
        v_replay boolean; v_req uuid; v_sb jsonb;
begin
  a := public.player_request_guard();
  if p_request_id is null then raise exception 'INVALID_INPUT' using errcode = 'P0001'; end if;
  v_replay := public.bk_replay(p_request_id, 'tp_training_request') is not null;
  if not v_replay then
    v_req := public.player_request_prepare(v_org, v_me, a);
    perform set_config('app.gc_request_id', v_req::text, true);
  end if;
  v_res := public.third_party_training_request(jsonb_build_object(
             'athlete_id', a.id, 'service_id', p_payload->>'service_id', 'coach_id', p_payload->>'coach_id',
             'session_id', p_payload->>'session_id', 'starts_at', p_payload->>'starts_at',
             'notes', left(p_payload->>'notes', 1000), 'token_hash', p_payload->>'token_hash'), p_request_id);
  perform set_config('app.gc_request_id', '', true);
  -- The family is the default payer (never the player's own payer record).
  perform set_config('app.bk_internal', 'on', true);
  update public.training_bookings set payer_id = null
   where id = (v_res->>'booking_id')::uuid and org_id = v_org and payer_id is not null;
  perform set_config('app.bk_internal', '', true);
  perform public.player_drop_self_payer(v_org, v_me);
  v_sb := case when v_replay then public.player_self_book_outcome((v_res->>'consent_request_id')::uuid)
               else public.player_self_book_try((v_res->>'consent_request_id')::uuid) end;
  return jsonb_build_object('consent_request_id', v_res->>'consent_request_id', 'item_id', v_res->>'booking_id',
                            'expires_at', case when coalesce((v_sb->>'self_booked')::boolean, false) then null else v_res->>'expires_at' end,
                            'replayed', coalesce((v_res->>'replayed')::boolean, false),
                            'starts_at', v_res->'starts_at', 'ends_at', v_res->'ends_at',
                            'self_booked', coalesce((v_sb->>'self_booked')::boolean, false), 'reason', v_sb->>'reason');
exception when others then
  perform set_config('app.gc_request_id', '', true);
  perform set_config('app.bk_internal', '', true);
  raise;
end $$;

-- 109810 body; the catalog no longer opens an (empty) consent request.
create or replace function public.player_training_catalog()
returns jsonb language plpgsql volatile security definer set search_path = public as $$
declare v_ath uuid := public.current_player_athlete_id(); v jsonb;
begin
  if v_ath is null then raise exception 'NOT_ACTIVE' using errcode = '42501'; end if;
  perform public.player_request_guard();
  perform public.player_request_booker(public.current_org_id(), auth.uid(), (select a from public.athletes a where a.id = v_ath));
  v := public.third_party_training_catalog(v_ath);
  return jsonb_build_object(
    'timezone', v->>'timezone', 'enabled', coalesce((v->>'enabled')::boolean, false),
    'services', coalesce((select jsonb_agg(jsonb_build_object('id', s->>'id', 'name', s->>'name', 'kind', s->>'kind',
                                                              'duration_min', (s->>'duration_min')::int, 'coaches', s->'coaches',
                                                              'individual', coalesce((select ts.session_type = 'individual'
                                                                                        from public.training_services ts
                                                                                       where ts.id = (s->>'id')::uuid), false)))
                            from jsonb_array_elements(coalesce(v->'services', '[]'::jsonb)) s), '[]'::jsonb),
    'slots', coalesce((select jsonb_agg(jsonb_build_object(
                          'service_id', s->>'id', 'service_name', s->>'name', 'kind', s->>'kind',
                          'coach_id', x->>'coach_id', 'coach_name', x->>'coach_name', 'session_id', x->>'session_id',
                          'starts_at', x->>'starts_at', 'ends_at', x->>'ends_at', 'places_left', (x->>'places_left')::int,
                          'location', s->>'venue_name') order by x->>'starts_at')
                         from jsonb_array_elements(coalesce(v->'services', '[]'::jsonb)) s,
                              jsonb_array_elements(coalesce(s->'sessions', '[]'::jsonb)) x), '[]'::jsonb));
end $$;

-- ---------------------------------------------------------------------------
-- 8) Private 1-on-1: the coach's declared availability (times only)
-- ---------------------------------------------------------------------------
create or replace function public.player_training_availability(p_service uuid, p_from date default null, p_days integer default 14)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare
  v_ath uuid := public.current_player_athlete_id(); v_org uuid := public.current_org_id();
  s public.training_services%rowtype; v_set jsonb; v_from timestamptz; v_to timestamptz; v_days int; v_coaches uuid[];
  v_from_date date;
begin
  if v_ath is null then raise exception 'NOT_ACTIVE' using errcode = '42501'; end if;
  perform public.player_request_guard();
  if not coalesce((public.bk_settings(v_org)->>'bookings_enabled')::boolean, false) then
    raise exception 'BOOKINGS_DISABLED' using errcode = 'P0001';
  end if;
  select * into s from public.training_services
   where id = p_service and org_id = v_org and is_active and bookable_by_families and session_type = 'individual';
  if not found then raise exception 'NOT_FOUND' using errcode = 'P0002'; end if;
  select coalesce(settings->'booking', '{}'::jsonb) into v_set from public.app_settings where org_id = v_org;
  v_set := coalesce(v_set, '{}'::jsonb);
  v_days := least(greatest(coalesce(p_days, 14), 1), least(62, coalesce((v_set->>'horizon_days')::int, 28)));
  v_from_date := greatest(coalesce(p_from, public.ta_today(v_org)), public.ta_today(v_org));
  v_from := greatest(now(), (v_from_date::timestamp) at time zone public.ta_tz(v_org));
  v_to := ((v_from_date + v_days)::timestamp) at time zone public.ta_tz(v_org);
  select coalesce(array_agg(c.id), '{}') into v_coaches from public.coaches c
   where c.org_id = v_org and c.is_active and public.bk_coach_eligible(s.id, c.id);
  return jsonb_build_object(
    'timezone', public.ta_tz(v_org),
    'availability_mode', public.bk_settings(v_org)->>'availability_mode',
    'from_date', v_from_date, 'days', v_days,
    'settings', jsonb_build_object('slot_step_min', coalesce((v_set->>'slot_step_min')::int, 30),
                                   'lead_hours', coalesce((v_set->>'lead_hours')::int, 0)),
    'service', jsonb_build_object('id', s.id, 'name', s.name, 'duration_min', s.duration_min,
                                  'max_participants', s.max_participants, 'min_participants', s.min_participants,
                                  'venue_id', s.venue_id),
    'coaches', coalesce((select jsonb_agg(jsonb_build_object('id', c.id, 'name', c.display_name) order by c.display_name)
                           from public.coaches c where c.id = any(v_coaches)), '[]'::jsonb),
    'templates', coalesce((select jsonb_agg(jsonb_build_object('coach_id', t.coach_id, 'venue_id', t.venue_id, 'service_id', t.service_id,
        'weekday', t.weekday, 'start_time', to_char(t.start_time, 'HH24:MI'), 'end_time', to_char(t.end_time, 'HH24:MI'),
        'capacity', t.capacity, 'valid_from', t.valid_from, 'valid_until', t.valid_until))
      from public.coach_availability_templates t
      where t.org_id = v_org and t.is_active and t.coach_id = any(v_coaches) and (t.service_id is null or t.service_id = s.id)), '[]'::jsonb),
    'windows', coalesce((select jsonb_agg(jsonb_build_object('coach_id', w.coach_id, 'venue_id', w.venue_id, 'service_id', w.service_id,
        'starts_at', w.starts_at, 'ends_at', w.ends_at, 'capacity', coalesce(w.capacity, 1)))
      from public.coach_availability w
      where w.org_id = v_org and w.coach_id = any(v_coaches) and (w.service_id is null or w.service_id = s.id)
        and w.ends_at > v_from and w.starts_at < v_to and not w.is_booked), '[]'::jsonb),
    'blackouts', coalesce((select jsonb_agg(jsonb_build_object('coach_id', b.coach_id, 'venue_id', b.venue_id,
        'starts_at', b.starts_at, 'ends_at', b.ends_at))
      from public.training_blackouts b
      where b.org_id = v_org and (b.coach_id is null or b.coach_id = any(v_coaches))
        and b.ends_at > v_from and b.starts_at < v_to), '[]'::jsonb),
    -- Busy: counts only (no athlete); requested bookings hold the coach too.
    'busy', coalesce((select jsonb_agg(jsonb_build_object('coach_id', x.coach_id, 'service_id', x.service_id,
        'start', x.slot_start, 'end', x.slot_end, 'booked', x.n))
      from (select bk.coach_id, bk.service_id, bk.slot_start,
                   coalesce(bk.slot_end, bk.slot_start + interval '1 hour') as slot_end, count(*)::integer as n
              from public.training_bookings bk
             where bk.org_id = v_org and bk.coach_id = any(v_coaches) and bk.status::text in ('booked', 'completed', 'requested')
               and bk.slot_start < v_to and coalesce(bk.slot_end, bk.slot_start + interval '1 hour') > v_from
             group by 1, 2, 3, 4) x), '[]'::jsonb),
    'venue_hours', coalesce((select jsonb_object_agg(v.id, v.opening_hours)
      from public.venues v
      where v.org_id = v_org and (v.id = s.venue_id or v.id in (
              select t.venue_id from public.coach_availability_templates t
               where t.org_id = v_org and t.coach_id = any(v_coaches) and t.venue_id is not null))), '{}'::jsonb));
end $$;

-- ---------------------------------------------------------------------------
-- 9) Player reads: own requests (+ own pay link), self-booking status
-- ---------------------------------------------------------------------------
create or replace function public.player_invoice_open(p_status text)
returns boolean language sql immutable set search_path = public as $$
  select coalesce(p_status, '') not in ('draft', 'paid', 'void', 'cancelled', 'refunded', 'written_off', 'partially_refunded');
$$;

-- The invoice comes ONLY from self-booked requests of p_profile (the player
-- login) for their own athlete: every registration / booking it carries is
-- an item of such a request, and it carries at least one.
create or replace function public.player_invoice_is_own(p_invoice uuid, p_profile uuid, p_athlete uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select p_invoice is not null and p_profile is not null and p_athlete is not null
    and exists (select 1 from public.invoices i where i.id = p_invoice and i.athlete_id = p_athlete)
    and (exists (select 1 from public.registrations g where g.invoice_id = p_invoice)
         or exists (select 1 from public.training_bookings b where b.invoice_id = p_invoice))
    and not exists (
      select 1 from public.registrations g
       where g.invoice_id = p_invoice
         and not exists (select 1 from public.guardian_consent_requests c
                          where g.id = any(c.registration_ids) and c.org_id = g.org_id and c.relation = 'self'
                            and c.booker_profile_id = p_profile and c.athlete_id = p_athlete and c.self_booked_at is not null))
    and not exists (
      select 1 from public.training_bookings b
       where b.invoice_id = p_invoice
         and not exists (select 1 from public.guardian_consent_requests c
                          where b.id = any(c.booking_ids) and c.org_id = b.org_id and c.relation = 'self'
                            and c.booker_profile_id = p_profile and c.athlete_id = p_athlete and c.self_booked_at is not null));
$$;

-- Player checkout guard: what the server needs to open the existing Stripe
-- checkout for this invoice, or an error. Never another family invoice.
create or replace function public.player_invoice_payable(p_invoice uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare v_ath uuid := public.current_player_athlete_id(); v_org uuid := public.current_org_id(); i public.invoices%rowtype;
        v_total numeric; v_paid numeric; v_bal numeric;
begin
  if v_ath is null then raise exception 'NOT_ACTIVE' using errcode = '42501'; end if;
  if not public.player_portal_on(v_org) then raise exception 'FEATURE_OFF' using errcode = 'P0001'; end if;
  select * into i from public.invoices where id = p_invoice and org_id = v_org;
  if not found or not public.player_invoice_is_own(i.id, auth.uid(), v_ath) then
    raise exception 'NOT_FOUND' using errcode = 'P0002';
  end if;
  if i.status::text = 'paid' then raise exception 'ALREADY_PAID' using errcode = 'P0001'; end if;
  if not public.player_invoice_open(i.status::text) then raise exception 'NOT_PAYABLE' using errcode = 'P0001'; end if;
  v_total := coalesce(i.total_chf, 0) + coalesce(i.adjustments_total, 0);
  v_paid := coalesce(public.invoice_net_paid(i.id), 0);
  v_bal := round(v_total - v_paid, 3);
  if v_bal <= 0 then raise exception 'NOTHING_DUE' using errcode = 'P0001'; end if;
  return jsonb_build_object('id', i.id, 'org_id', i.org_id, 'number', i.number, 'currency', upper(coalesce(i.currency, public.org_currency(v_org))),
                            'total', v_total, 'paid', v_paid, 'balance', v_bal,
                            -- Receipt to the family (never the player's login).
                            'receipt_email', coalesce(nullif(btrim(i.payer_email::text), ''), public.player_family_billing_email(i.family_id)));
end $$;

-- Own pay entry of a request item (self-booked only): open invoice + balance.
create or replace function public.player_pay_entry(p_invoice uuid, p_athlete uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare i public.invoices%rowtype; v_bal numeric;
begin
  if p_invoice is null then return null; end if;
  select * into i from public.invoices where id = p_invoice;
  if not found or not public.player_invoice_open(i.status::text)
     or not public.player_invoice_is_own(i.id, auth.uid(), p_athlete) then return null; end if;
  v_bal := round(coalesce(i.total_chf, 0) + coalesce(i.adjustments_total, 0) - coalesce(public.invoice_net_paid(i.id), 0), 3);
  if v_bal <= 0 then return null; end if;
  return jsonb_build_object('invoice_id', i.id, 'amount', v_bal, 'currency', upper(coalesce(i.currency, public.org_currency(i.org_id))));
end $$;

-- 109810 body + self_booked / pay (self-booked items only: the player's own
-- spend; nothing else carries an amount).
create or replace function public.player_requests()
returns jsonb language plpgsql volatile security definer set search_path = public as $$
declare v_ath uuid := public.current_player_athlete_id(); v_org uuid := public.current_org_id(); q record;
begin
  if v_ath is null then raise exception 'NOT_ACTIVE' using errcode = '42501'; end if;
  for q in select id from public.guardian_consent_requests
            where booker_profile_id = auth.uid() and org_id = v_org and status = 'pending' loop
    perform public.gc_expire_due(q.id);
  end loop;
  return coalesce((
    select jsonb_agg(x order by x->>'created_at' desc) from (
      select jsonb_build_object(
               'consent_request_id', c.id, 'kind', 'camp', 'item_id', g.id,
               'title', p.name || coalesce(' — ' || e.name, ''), 'starts_at', e.starts_on, 'ends_at', e.ends_on,
               'status', case
                 when c.status = 'pending' then 'awaiting_guardian'
                 when c.status = 'declined' then 'declined' when c.status = 'expired' then 'expired'
                 when c.status = 'revoked' or g.status::text = 'cancelled' then 'cancelled'
                 when g.status::text = 'confirmed' then 'confirmed'
                 when g.status::text = 'pending_approval' then 'awaiting_club'
                 when g.invoice_id is not null then 'awaiting_payment'
                 else 'awaiting_club' end,
               'expires_at', case when c.status = 'pending' then c.expires_at end, 'created_at', g.created_at,
               'note', case when c.status = 'declined' then c.decline_note end,
               'self_booked', c.self_booked_at is not null,
               'pay', case when c.self_booked_at is not null and g.status::text <> 'cancelled'
                           then public.player_pay_entry(g.invoice_id, v_ath) end) x
        from public.guardian_consent_requests c
        join public.registrations g on g.id = any(c.registration_ids) and g.org_id = c.org_id
        join public.programs p on p.id = g.program_id
        left join public.camp_editions e on e.id = g.camp_edition_id
       where c.booker_profile_id = auth.uid() and c.org_id = v_org and c.athlete_id = v_ath and c.relation = 'self'
      union all
      select jsonb_build_object(
               'consent_request_id', c.id, 'kind', 'training', 'item_id', b.id,
               'title', s.name, 'starts_at', b.slot_start, 'ends_at', b.slot_end,
               'status', case
                 when c.status = 'pending' then 'awaiting_guardian'
                 when c.status = 'declined' then 'declined' when c.status = 'expired' then 'expired'
                 when c.status = 'revoked' or b.status::text = 'cancelled' then 'cancelled'
                 when b.status::text in ('booked', 'completed') and c.self_booked_at is not null
                      and public.player_pay_entry(b.invoice_id, v_ath) is not null then 'awaiting_payment'
                 when b.status::text in ('booked', 'completed') then 'confirmed'
                 else 'awaiting_club' end,
               'expires_at', case when c.status = 'pending' then c.expires_at end, 'created_at', b.created_at,
               'note', case when c.status = 'declined' then c.decline_note end,
               'self_booked', c.self_booked_at is not null,
               'pay', case when c.self_booked_at is not null and b.status::text <> 'cancelled'
                           then public.player_pay_entry(b.invoice_id, v_ath) end)
        from public.guardian_consent_requests c
        join public.training_bookings b on b.id = any(c.booking_ids) and b.org_id = c.org_id
        join public.training_services s on s.id = b.service_id
       where c.booker_profile_id = auth.uid() and c.org_id = v_org and c.athlete_id = v_ath and c.relation = 'self'
    ) t), '[]'::jsonb);
end $$;

-- The player: may my requests skip my parent right now? (booleans only; the
-- limit amount stays with the guardians).
create or replace function public.player_self_booking_status()
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare v_ath uuid := public.current_player_athlete_id(); st jsonb; v_left boolean;
begin
  if v_ath is null then raise exception 'NOT_ACTIVE' using errcode = '42501'; end if;
  st := public.player_self_booking_state(v_ath);
  v_left := (st->>'monthly_limit') is null or (st->>'adult')::boolean
            or (st->>'spent_this_month')::numeric < (st->>'monthly_limit')::numeric;
  return jsonb_build_object('allowed', st->'allowed', 'adult', st->'adult', 'reason', st->'reason',
                            'has_limit', (st->>'monthly_limit') is not null and not (st->>'adult')::boolean,
                            'limit_left', v_left);
end $$;

-- Guardian inbox (109810 body + self_booked_at): each request is one item.
create or replace function public.guardian_requests()
returns jsonb language plpgsql volatile security definer set search_path = public as $$
declare v_org uuid := public.current_org_id(); q record;
begin
  if auth.uid() is null or v_org is null then raise exception 'NOT_AUTHENTICATED' using errcode = '42501'; end if;
  for q in select c.id from public.guardian_consent_requests c
            where c.org_id = v_org and c.status = 'pending' and public.is_guardian_of_athlete(c.athlete_id) loop
    perform public.gc_expire_due(q.id);
  end loop;
  return coalesce((
    select jsonb_agg(jsonb_build_object(
             'consent_request_id', c.id, 'athlete_id', c.athlete_id, 'athlete_first_name', a.first_name,
             'status', c.status, 'created_at', c.created_at, 'expires_at', c.expires_at,
             'self_booked_at', c.self_booked_at,
             'items', public.gc_items(c) , 'prices', coalesce((
                select jsonb_agg(jsonb_build_object('id', g.id, 'amount', g.price_amount, 'currency', g.price_currency,
                                                    'invoice_id', g.invoice_id))
                  from public.registrations g where g.id = any(c.registration_ids)), '[]'::jsonb)
                || coalesce((
                select jsonb_agg(jsonb_build_object('id', b.id, 'amount', b.price_chf,
                                                    'currency', coalesce(b.currency, public.org_currency(c.org_id)),
                                                    'invoice_id', b.invoice_id))
                  from public.training_bookings b where b.id = any(c.booking_ids)), '[]'::jsonb),
             'consent_forms', c.consent_forms)
           order by (c.status = 'pending') desc, c.created_at desc)
      from public.guardian_consent_requests c
      join public.athletes a on a.id = c.athlete_id
     where c.org_id = v_org and c.existing_child and public.is_guardian_of_athlete(c.athlete_id)
       and (c.status = 'pending' or c.updated_at > now() - interval '30 days')
       and (cardinality(c.registration_ids) > 0 or cardinality(c.booking_ids) > 0)), '[]'::jsonb);
end $$;

-- Facts of a self-booked request for the guardians' copy (service role).
create or replace function public.player_self_booked_notice(p_org uuid, p_request uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare c public.guardian_consent_requests%rowtype;
begin
  if not public.is_service_caller() then raise exception 'NOT_AUTHORIZED' using errcode = '42501'; end if;
  select * into c from public.guardian_consent_requests where id = p_request and org_id = p_org and self_booked_at is not null;
  if not found then return null; end if;
  return jsonb_build_object(
    'athlete_id', c.athlete_id,
    'first_name', (select first_name from public.athletes where id = c.athlete_id),
    'items', coalesce((
      select jsonb_agg(x) from (
        select jsonb_build_object('kind', 'camp', 'amount', g.price_amount, 'currency', upper(g.price_currency),
                                  'invoice_id', g.invoice_id,
                                  'paid', coalesce((select i.status::text = 'paid' from public.invoices i where i.id = g.invoice_id), false)) x
          from public.registrations g where g.id = any(c.registration_ids) and g.org_id = c.org_id
        union all
        select jsonb_build_object('kind', 'training', 'amount', b.price_chf,
                                  'currency', upper(coalesce(b.currency, public.org_currency(c.org_id))),
                                  'invoice_id', b.invoice_id,
                                  'paid', coalesce((select i.status::text = 'paid' from public.invoices i where i.id = b.invoice_id), false))
          from public.training_bookings b where b.id = any(c.booking_ids) and b.org_id = c.org_id) t), '[]'::jsonb));
end $$;

-- ---------------------------------------------------------------------------
-- 10) Never charge automatically: no autopay plan for a self-booked invoice
-- ---------------------------------------------------------------------------
create or replace function public.payment_plans_no_player_autopay()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if new.autopay and new.invoice_id is not null and exists (
       select 1 from public.guardian_consent_requests c
        where c.org_id = new.org_id and c.self_booked_at is not null and (
              exists (select 1 from public.registrations g where g.invoice_id = new.invoice_id and g.id = any(c.registration_ids))
           or exists (select 1 from public.training_bookings b where b.invoice_id = new.invoice_id and b.id = any(c.booking_ids)))) then
    new.autopay := false;
  end if;
  return new;
end $$;
drop trigger if exists trg_payment_plans_no_player_autopay on public.payment_plans;
create trigger trg_payment_plans_no_player_autopay before insert or update of autopay, invoice_id on public.payment_plans
  for each row execute function public.payment_plans_no_player_autopay();

-- ---------------------------------------------------------------------------
-- 11) Grants
-- ---------------------------------------------------------------------------
do $$
declare f text;
begin
  foreach f in array array[
    'public.player_request_booker(uuid, uuid, public.athletes)',
    'public.player_request_prepare(uuid, uuid, public.athletes)',
    'public.gc_open_request(uuid, uuid, uuid)',
    'public.player_self_booking_enabled(uuid)', 'public.player_selfpay_min_age(uuid)',
    'public.player_self_booking_spent(uuid, text)', 'public.player_self_booking_state(uuid)',
    'public.player_consents_on_file(uuid, jsonb)', 'public.player_self_booking_guard()',
    'public.player_self_book_try(uuid)', 'public.player_self_book_outcome(uuid)',
    'public.player_invoice_open(text)', 'public.player_invoice_is_own(uuid, uuid, uuid)',
    'public.player_pay_entry(uuid, uuid)', 'public.player_self_booked_notice(uuid, uuid)',
    'public.payment_plans_no_player_autopay()'] loop
    execute format('revoke all on function %s from public, anon, authenticated', f);
    if exists (select 1 from pg_roles where rolname = 'service_role') then
      execute format('grant execute on function %s to service_role', f);
    end if;
  end loop;
  foreach f in array array[
    'public.player_portal_settings()', 'public.player_portal_settings_save(jsonb)',
    'public.guardian_self_booking_view(uuid)', 'public.guardian_self_booking_set(uuid, boolean)',
    'public.guardian_self_booking_limit(uuid, numeric)',
    'public.player_self_booking_admin_set(uuid, uuid, boolean, text, date, boolean)',
    'public.player_request_camp(jsonb, uuid)', 'public.player_request_training(jsonb, uuid)',
    'public.player_training_catalog()', 'public.player_training_availability(uuid, date, integer)',
    'public.player_requests()', 'public.player_self_booking_status()', 'public.player_invoice_payable(uuid)',
    'public.guardian_requests()'] loop
    execute format('revoke all on function %s from public, anon', f);
    if exists (select 1 from pg_roles where rolname = 'authenticated') then
      execute format('grant execute on function %s to authenticated', f);
    end if;
    if exists (select 1 from pg_roles where rolname = 'service_role') then
      execute format('grant execute on function %s to service_role', f);
    end if;
  end loop;
end $$;
