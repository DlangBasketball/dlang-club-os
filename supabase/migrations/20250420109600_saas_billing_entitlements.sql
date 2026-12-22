-- ============================================================================
-- Club OS — SaaS billing end to end (roadmap N22; register SCALE-10, SCALE-12)
--
-- EXPAND STEP ONLY. public.subscriptions is the single source of plan and
-- billing status. organizations.plan stays readable (it is mirrored from
-- subscriptions by trg_subscriptions_sync_org_plan, 20250420108100) and is
-- dropped in a later CONTRACT migration once no reader is left (see
-- docs/audit/2026-12-20/fixes/WAVE2-saas.md).
--
-- WHAT THIS ADDS
--   * subscriptions.billing_source  'stripe' | 'manual' | 'internal'
--       stripe   : the platform's Stripe Billing (Checkout, portal, webhook)
--       manual   : billed outside Stripe (annual invoice / QR-bill); platform
--                  admins set the status
--       internal : never billed and never gated (customer zero)
--   * subscriptions.past_due_since  start of the dunning clock, kept by a
--       trigger (set when the status turns past_due/unpaid, cleared when it
--       is active or trialing again)
--   * platform_settings: billing_enforcement_enabled (default false),
--       dunning_grace_days (14), dunning_suspend_days (60)
--   * org_entitlements(org)  THE gate: plan, status, trial days left and the
--       access level 'full' | 'grace' | 'read_only' | 'suspended'.
--       Callers: members of that org, the service role, platform admins.
--       Anyone else gets no row (cross-tenant denial).
--   * a write guard (trigger) on invoices, registrations and events: refuses
--       new rows while the org is read-only or billing-suspended. It is
--       inert while billing_enforcement_enabled is false.
--   * platform_tenant_overview(): billing_source, access level, past-due date;
--       MRR excludes internal and demo orgs (organizations.is_demo is added by
--       another wave-2 migration: read through to_jsonb so this works with or
--       without that column).
--   * platform_set_billing_source(): platform admins, audit-logged.
--   * customer zero (organization id 00000000-…-0001): its subscription row
--       becomes internal, as DATA guarded by the org id (same pattern as
--       20250420102100); no code path names a club.
--
-- NEVER deletes tenant data: read-only and suspended only stop new invoices,
-- events and registrations. Parents and coaches keep read access throughout
-- (RLS is unchanged; organizations.suspended_at is NOT set by dunning).
-- Additive and idempotent.
-- ============================================================================

-- ---------------------------------------------------------------------------
-- 1. Columns
-- ---------------------------------------------------------------------------
alter table public.subscriptions add column if not exists billing_source text not null default 'stripe';
alter table public.subscriptions add column if not exists past_due_since timestamptz;

do $$
begin
  if not exists (select 1 from pg_constraint where conname = 'subscriptions_billing_source_check') then
    alter table public.subscriptions add constraint subscriptions_billing_source_check
      check (billing_source in ('stripe', 'manual', 'internal'));
  end if;
end $$;

comment on column public.subscriptions.billing_source is
  'stripe = platform Stripe Billing; manual = billed outside Stripe (annual invoice / QR-bill); internal = never billed, never gated (customer zero).';
comment on column public.subscriptions.past_due_since is
  'Start of the dunning clock (trigger-maintained). Grace, read-only and suspension are counted from here.';

-- Dunning clock: set when the status enters past_due / unpaid, cleared once
-- the subscription is paid (active) or trialing again. Canceled keeps it.
create or replace function public.subscriptions_track_past_due()
returns trigger language plpgsql set search_path = public as $$
begin
  if new.status in ('past_due', 'unpaid') then
    -- Moving past_due -> unpaid keeps the clock; an explicit value is kept.
    new.past_due_since := coalesce(new.past_due_since, now());
  elsif new.status in ('active', 'trialing') then
    new.past_due_since := null;
  end if;
  return new;
end $$;
revoke all on function public.subscriptions_track_past_due() from public;

drop trigger if exists trg_subscriptions_track_past_due on public.subscriptions;
create trigger trg_subscriptions_track_past_due
  before insert or update of status, past_due_since on public.subscriptions
  for each row execute function public.subscriptions_track_past_due();

-- Backfill: rows already past due start their clock at the period end (the
-- renewal that failed), else now.
update public.subscriptions
   set past_due_since = coalesce(least(current_period_end, now()), now())
 where status in ('past_due', 'unpaid') and past_due_since is null;

-- ---------------------------------------------------------------------------
-- 2. Settings (operator switches; audit-logged by trg_platform_settings_audit)
-- ---------------------------------------------------------------------------
insert into public.platform_settings (key, value, description) values
  ('billing_enforcement_enabled', 'false'::jsonb,
   'SaaS billing enforcement: trial end, past-due grace, read-only and suspension. Off until the platform Stripe account is live (roadmap N22). The app also needs PLATFORM_BILLING_ENABLED=true.'),
  ('dunning_grace_days', '14'::jsonb,
   'Days a past-due club keeps full access (with a banner) before it becomes read-only.'),
  ('dunning_suspend_days', '60'::jsonb,
   'Days after the first failed payment before a past-due club is billing-suspended (data kept, admin area locked to billing and export).')
on conflict (key) do nothing;

create or replace function public.platform_setting_int(p_key text, p_default integer)
returns integer language sql stable security definer set search_path = public as $$
  select coalesce((select case when jsonb_typeof(value) = 'number' then (value #>> '{}')::integer end
                     from public.platform_settings where key = p_key), p_default);
$$;
revoke all on function public.platform_setting_int(text, integer) from public, anon, authenticated;

create or replace function public.billing_enforcement_enabled()
returns boolean language sql stable security definer set search_path = public as $$
  select coalesce((select value = 'true'::jsonb from public.platform_settings where key = 'billing_enforcement_enabled'), false);
$$;
revoke all on function public.billing_enforcement_enabled() from public, anon, authenticated;
do $$
begin
  if exists (select 1 from pg_roles where rolname = 'service_role') then
    grant execute on function public.billing_enforcement_enabled() to service_role;
  end if;
end $$;

-- ---------------------------------------------------------------------------
-- 3. Access computation (internal; no caller check — never granted to clients)
-- ---------------------------------------------------------------------------
-- Mirrored by resolveOrgAccess() in src/lib/platform/access.ts (pure, tested).
create or replace function public.org_billing_access(p_org uuid, p_now timestamptz default now())
returns table (
  org_id           uuid,
  plan_code        text,
  status           text,
  billing_source   text,
  trial_ends_at    timestamptz,
  trial_days_left  integer,
  past_due_since   timestamptz,
  grace_ends_at    timestamptz,
  suspends_at      timestamptz,
  enforced         boolean,
  access           text,
  reason           text
)
language plpgsql stable security definer set search_path = public as $$
declare
  v_org      public.organizations%rowtype;
  v_sub      public.subscriptions%rowtype;
  v_has_sub  boolean;
  v_enforced boolean := public.billing_enforcement_enabled();
  v_grace    integer := public.platform_setting_int('dunning_grace_days', 14);
  v_suspend  integer := public.platform_setting_int('dunning_suspend_days', 60);
  v_since    timestamptz;
  v_access   text;
  v_reason   text;
begin
  select * into v_org from public.organizations o where o.id = p_org;
  if not found then return; end if;
  select * into v_sub from public.subscriptions s where s.org_id = p_org;
  v_has_sub := found;

  if v_has_sub and v_sub.status in ('past_due', 'unpaid') then
    v_since := coalesce(v_sub.past_due_since, least(v_sub.current_period_end, p_now), v_sub.updated_at, p_now);
  end if;

  if v_org.suspended_at is not null then
    v_access := 'suspended'; v_reason := 'platform_suspended';          -- operator suspension (RLS hides data)
  elsif not v_has_sub then
    v_access := 'full'; v_reason := 'no_subscription';                  -- operator-created org, not billed
  elsif v_sub.billing_source = 'internal' then
    v_access := 'full'; v_reason := 'internal';
  elsif v_sub.status = 'active' then
    v_access := 'full'; v_reason := 'active';
  elsif v_sub.status in ('trialing', 'incomplete') then
    if v_sub.trial_ends_at is null or v_sub.trial_ends_at > p_now then
      v_access := 'full'; v_reason := 'trial';
    else
      v_access := 'read_only'; v_reason := 'trial_ended';
    end if;
  elsif v_sub.status in ('past_due', 'unpaid') then
    if p_now < v_since + make_interval(days => v_grace) then
      v_access := 'grace'; v_reason := 'past_due';
    elsif p_now < v_since + make_interval(days => v_suspend) then
      v_access := 'read_only'; v_reason := 'past_due';
    else
      v_access := 'suspended'; v_reason := 'past_due';
    end if;
  else  -- canceled, incomplete_expired, paused
    v_access := 'read_only'; v_reason := v_sub.status;
  end if;

  -- Enforcement off: everyone keeps today's behaviour (operator suspension aside).
  if not v_enforced and v_reason <> 'platform_suspended' then
    v_access := 'full';
  end if;

  return query select
    p_org,
    case when v_has_sub then v_sub.plan_code end,
    case when v_has_sub then v_sub.status end,
    case when v_has_sub then v_sub.billing_source end,
    case when v_has_sub and v_sub.status = 'trialing' then v_sub.trial_ends_at end,
    case when v_has_sub and v_sub.status = 'trialing' and v_sub.trial_ends_at is not null
         then greatest(0, ceil(extract(epoch from (v_sub.trial_ends_at - p_now)) / 86400.0))::integer end,
    v_since,
    v_since + make_interval(days => v_grace),
    v_since + make_interval(days => v_suspend),
    v_enforced,
    v_access,
    v_reason;
end;
$$;
revoke all on function public.org_billing_access(uuid, timestamptz) from public, anon, authenticated;
do $$
begin
  if exists (select 1 from pg_roles where rolname = 'service_role') then
    grant execute on function public.org_billing_access(uuid, timestamptz) to service_role;
  end if;
end $$;

-- ---------------------------------------------------------------------------
-- 4. org_entitlements(org): THE gate every check uses
-- ---------------------------------------------------------------------------
create or replace function public.org_entitlements(p_org uuid)
returns table (
  org_id           uuid,
  plan_code        text,
  status           text,
  billing_source   text,
  trial_ends_at    timestamptz,
  trial_days_left  integer,
  past_due_since   timestamptz,
  grace_ends_at    timestamptz,
  suspends_at      timestamptz,
  enforced         boolean,
  access           text,
  reason           text,
  can_write        boolean,
  live             boolean
)
language sql stable security definer set search_path = public as $$
  select a.org_id, a.plan_code, a.status, a.billing_source, a.trial_ends_at, a.trial_days_left,
         a.past_due_since, a.grace_ends_at, a.suspends_at, a.enforced, a.access, a.reason,
         a.access in ('full', 'grace') as can_write,
         public.org_subscription_is_live(a.org_id) as live
    from public.org_billing_access(p_org) a
   where p_org is not null
     and (p_org = public.current_org_id() or public.is_service_caller() or public.is_platform_admin());
$$;
revoke all on function public.org_entitlements(uuid) from public, anon;
do $$
begin
  if exists (select 1 from pg_roles where rolname = 'authenticated') then
    grant execute on function public.org_entitlements(uuid) to authenticated, service_role;
  end if;
end $$;
comment on function public.org_entitlements(uuid) is
  'Plan, billing status, trial days left and access level (full / grace / read_only / suspended) for an org. Own org, service role or platform admin only; anyone else gets no row.';

-- Internal: may this org create invoices, events or registrations now?
create or replace function public.org_billing_can_write(p_org uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select coalesce((select a.access in ('full', 'grace') from public.org_billing_access(p_org) a), true);
$$;
revoke all on function public.org_billing_can_write(uuid) from public, anon, authenticated;

-- Internal accounts are live whatever their status (customer zero is never gated).
create or replace function public.org_subscription_is_live(p_org uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select exists (
    select 1
    from public.subscriptions s
    join public.organizations o on o.id = s.org_id
    where s.org_id = p_org
      and o.suspended_at is null
      and (
        s.billing_source = 'internal'
        or s.status in ('active', 'past_due')
        or (s.status = 'trialing' and (s.trial_ends_at is null or s.trial_ends_at > now()))
      )
  );
$$;

-- ---------------------------------------------------------------------------
-- 5. Write guard: no new invoices, events or registrations while read-only
-- ---------------------------------------------------------------------------
-- Fires for every role (service role included, so crons and public RPCs are
-- covered too). Inert while billing_enforcement_enabled is false. Never
-- touches existing rows: updates (payments, cancellations, credit notes on
-- existing invoices) keep working.
create or replace function public.billing_write_guard()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if new.org_id is not null
     and public.billing_enforcement_enabled()
     and not public.org_billing_can_write(new.org_id) then
    raise exception 'ORG_READ_ONLY' using errcode = 'P0001',
      hint = 'The club subscription is read-only (trial ended or payment overdue). Data stays viewable and exportable.';
  end if;
  return new;
end $$;
revoke all on function public.billing_write_guard() from public, anon, authenticated;

do $$
declare
  t text;
begin
  foreach t in array array['invoices', 'registrations', 'events'] loop
    if to_regclass('public.' || t) is not null then
      execute format('drop trigger if exists trg_billing_write_guard on public.%I', t);
      execute format(
        'create trigger trg_billing_write_guard before insert on public.%I
           for each row execute function public.billing_write_guard()', t);
    end if;
  end loop;
end $$;

-- ---------------------------------------------------------------------------
-- 6. Platform admin RPC: billing source
-- ---------------------------------------------------------------------------
create or replace function public.platform_set_billing_source(p_org uuid, p_source text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_old text;
begin
  if not public.is_platform_admin() then
    raise exception 'FORBIDDEN';
  end if;
  if p_source not in ('stripe', 'manual', 'internal') then
    raise exception 'INVALID_SOURCE';
  end if;
  select billing_source into v_old from public.subscriptions where org_id = p_org for update;
  if not found then raise exception 'NOT_FOUND'; end if;
  update public.subscriptions set billing_source = p_source where org_id = p_org;
  insert into public.platform_audit_log (actor_id, action, org_id, details)
  values (auth.uid(), 'subscription.billing_source', p_org, jsonb_build_object('old', v_old, 'new', p_source));
  return jsonb_build_object('org_id', p_org, 'billing_source', p_source);
end $$;
revoke all on function public.platform_set_billing_source(uuid, text) from public, anon;
do $$
begin
  if exists (select 1 from pg_roles where rolname = 'authenticated') then
    grant execute on function public.platform_set_billing_source(uuid, text) to authenticated;
  end if;
end $$;

-- ---------------------------------------------------------------------------
-- 7. Customer zero: a permanent internal row (DATA, guarded by org id)
-- ---------------------------------------------------------------------------
-- Production and staging already hold a subscription row for customer zero
-- (audit 2026-12-20: plan_code 'academy'); it becomes internal. Without a row
-- the org is not gated either (org_billing_access: reason 'no_subscription'),
-- so test fixtures without one keep their behaviour.
update public.subscriptions
   set billing_source = 'internal',
       notes = coalesce(notes, 'Customer zero: internal, never billed')
 where org_id = '00000000-0000-0000-0000-000000000001'
   and billing_source <> 'internal';

-- ---------------------------------------------------------------------------
-- 8. Platform console overview: billing source, access, MRR without demo/internal
-- ---------------------------------------------------------------------------
drop function if exists public.platform_tenant_overview();
create function public.platform_tenant_overview()
returns table (
  org_id              uuid,
  name                text,
  slug                text,
  sport               text,
  country             text,
  currency            text,
  created_at          timestamptz,
  suspended_at        timestamptz,
  plan_code           text,
  plan_name           text,
  status              text,
  billing_interval    text,
  trial_ends_at       timestamptz,
  current_period_end  timestamptz,
  stripe_customer_id  text,
  athletes            bigint,
  staff               bigint,
  max_athletes        integer,
  max_staff           integer,
  mrr                 numeric,
  billing_source      text,
  past_due_since      timestamptz,
  access              text,
  is_demo             boolean
)
language plpgsql stable security definer set search_path = public as $$
begin
  if not public.is_platform_admin() then
    raise exception 'FORBIDDEN';
  end if;
  return query
  select
    o.id, o.name, o.slug, o.sport, o.country, o.currency, o.created_at, o.suspended_at,
    s.plan_code, p.name, s.status, s.billing_interval, s.trial_ends_at, s.current_period_end,
    s.stripe_customer_id,
    (select count(*) from public.athletes a where a.org_id = o.id and a.status <> 'archived'),
    (select count(distinct sr.profile_id) from public.staff_roles sr where sr.org_id = o.id),
    coalesce((s.limit_overrides->>'athletes')::integer, p.max_athletes),
    coalesce((s.limit_overrides->>'staff')::integer, p.max_staff),
    case
      when s.status in ('active', 'past_due') and o.suspended_at is null
           and s.billing_source <> 'internal'
           and not coalesce((to_jsonb(o)->>'is_demo')::boolean, false) then
        round(coalesce(s.custom_amount, pp.amount, 0) / case s.billing_interval when 'year' then 12 else 1 end, 2)
      else 0
    end,
    s.billing_source,
    s.past_due_since,
    (select a.access from public.org_billing_access(o.id) a),
    coalesce((to_jsonb(o)->>'is_demo')::boolean, false)
  from public.organizations o
  left join public.subscriptions s on s.org_id = o.id
  left join public.plans p on p.code = s.plan_code
  left join public.plan_prices pp
    on pp.plan_code = s.plan_code and pp.currency = s.currency and pp.billing_interval = s.billing_interval
  order by o.created_at desc;
end;
$$;
revoke all on function public.platform_tenant_overview() from public, anon;
do $$
begin
  if exists (select 1 from pg_roles where rolname = 'authenticated') then
    grant execute on function public.platform_tenant_overview() to authenticated;
  end if;
end $$;
