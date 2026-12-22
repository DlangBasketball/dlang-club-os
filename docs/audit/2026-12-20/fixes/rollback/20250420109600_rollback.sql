-- Rollback for 20250420109600_saas_billing_entitlements.sql (roadmap N22)
-- Restores the previous definitions and removes the new objects. The two
-- additive columns (subscriptions.billing_source, past_due_since) are kept on
-- purpose: dropping a column is destructive, and nothing reads them once the
-- code is rolled back. Drop them in a later, reviewed migration if wanted.
-- Run as the database owner. Idempotent.

begin;

-- Write guard
do $$
declare t text;
begin
  foreach t in array array['invoices', 'registrations', 'events'] loop
    if to_regclass('public.' || t) is not null then
      execute format('drop trigger if exists trg_billing_write_guard on public.%I', t);
    end if;
  end loop;
end $$;
drop function if exists public.billing_write_guard();

-- Dunning clock trigger
drop trigger if exists trg_subscriptions_track_past_due on public.subscriptions;
drop function if exists public.subscriptions_track_past_due();

-- Gate functions
drop function if exists public.org_entitlements(uuid);
drop function if exists public.org_billing_can_write(uuid);
drop function if exists public.org_billing_access(uuid, timestamptz);
drop function if exists public.platform_set_billing_source(uuid, text);
drop function if exists public.billing_enforcement_enabled();
drop function if exists public.platform_setting_int(text, integer);

-- Settings rows (the audit trigger records the deletion)
delete from public.platform_settings
 where key in ('billing_enforcement_enabled', 'dunning_grace_days', 'dunning_suspend_days');

-- Previous definitions (20250420091700_platform_saas.sql)
create or replace function public.org_subscription_is_live(p_org uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select exists (
    select 1
    from public.subscriptions s
    join public.organizations o on o.id = s.org_id
    where s.org_id = p_org
      and o.suspended_at is null
      and (
        s.status in ('active', 'past_due')
        or (s.status = 'trialing' and (s.trial_ends_at is null or s.trial_ends_at > now()))
      )
  );
$$;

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
  mrr                 numeric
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
      when s.status in ('active', 'past_due') and o.suspended_at is null then
        round(coalesce(s.custom_amount, pp.amount, 0) / case s.billing_interval when 'year' then 12 else 1 end, 2)
      else 0
    end
  from public.organizations o
  left join public.subscriptions s on s.org_id = o.id
  left join public.plans p on p.code = s.plan_code
  left join public.plan_prices pp
    on pp.plan_code = s.plan_code and pp.currency = s.currency and pp.billing_interval = s.billing_interval
  order by o.created_at desc;
end;
$$;
revoke all on function public.platform_tenant_overview() from public;
grant execute on function public.platform_tenant_overview() to authenticated;

commit;
