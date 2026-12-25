-- Rollback for 20250420108100_messaging_tenant_hardening.sql
-- PRODUCTION definitions captured 2026-12-20 via pg_get_functiondef (read-only).
-- Apply this file to restore the functions as they were before the migration.
-- New objects (country helpers, plan sync trigger, widened plan check) are dropped at the end.

CREATE OR REPLACE FUNCTION public.msg_profile_is_staff(p_org uuid, p_profile uuid)
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select exists (select 1 from public.staff_roles where org_id = p_org and profile_id = p_profile);
$function$
;

CREATE OR REPLACE FUNCTION public.msg_contacts()
 RETURNS TABLE(profile_id uuid, display_name text, kind text, family_id uuid, family_name text)
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
#variable_conflict use_column
declare
  v_me  uuid := auth.uid();
  v_org uuid := public.current_org_id();
begin
  if v_me is null or v_org is null then return; end if;
  return query
    select s.pid,
           coalesce((select co.display_name from public.coaches co where co.profile_id = s.pid and co.org_id = v_org limit 1), pf.full_name),
           case when public.msg_profile_is_office(v_org, s.pid) then 'office' else 'coach' end,
           null::uuid, null::text
      from (select distinct sr.profile_id as pid from public.staff_roles sr where sr.org_id = v_org) s
      join public.profiles pf on pf.id = s.pid and pf.is_active
     where public.msg_can_contact(s.pid);
  if public.msg_profile_is_staff(v_org, v_me) then
    return query
      select fm.profile_id, pf.full_name, 'guardian'::text, f.id, f.name
        from public.families f
        join public.family_members fm on fm.family_id = f.id
        join public.profiles pf on pf.id = fm.profile_id and pf.is_active and pf.org_id = v_org
       where f.org_id = v_org and fm.profile_id <> v_me
         and (public.msg_profile_is_office(v_org, v_me) or public.msg_coach_serves_family(v_me, f.id));
  end if;
end $function$
;

CREATE OR REPLACE FUNCTION public.club_alert_recipients(p_alert uuid)
 RETURNS TABLE(profile_id uuid)
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
#variable_conflict use_column
declare
  v_a public.club_alerts%rowtype;
begin
  if not public.staff_is_service_caller() then raise exception 'NOT_ALLOWED' using errcode = 'P0001'; end if;
  select * into v_a from public.club_alerts where id = p_alert;
  if not found then return; end if;
  return query
    with staff as (select distinct sr.profile_id from public.staff_roles sr where sr.org_id = v_a.org_id),
    guardians as (
      select distinct fm.profile_id from public.family_members fm join public.families f on f.id = fm.family_id
       where f.org_id = v_a.org_id),
    scoped_staff as (
      select distinct co.profile_id from public.coaches co
       where co.org_id = v_a.org_id and co.profile_id is not null and (
         (v_a.team_id is not null and exists (select 1 from public.team_coaches tc where tc.team_id = v_a.team_id and tc.coach_id = co.id))
         or (v_a.program_id is not null and exists (select 1 from public.program_sessions ps where ps.program_id = v_a.program_id and ps.coach_id = co.id))
         or (v_a.camp_edition_id is not null and exists (
               select 1 from public.program_sessions ps join public.camp_editions e on e.program_id = ps.program_id
                where e.id = v_a.camp_edition_id and ps.coach_id = co.id)))),
    scoped_athletes as (
      select s as athlete_id from public.msg_scope_athletes(v_a.org_id, v_a.team_id, v_a.program_id, v_a.camp_edition_id) s),
    scoped_guardians as (
      select distinct fm.profile_id from public.athletes a join public.family_members fm on fm.family_id = a.family_id
       where a.id in (select sa.athlete_id from scoped_athletes sa)),
    -- Per-child linkers (receives_emails) of the children in scope; never for 'all' / 'parents'.
    scoped_linkers as (
      select distinct lr.profile_id
        from public.athlete_linked_recipients(v_a.org_id, array(select sa.athlete_id from scoped_athletes sa)) lr)
    select distinct x.profile_id from (
      select s.profile_id from staff s where v_a.audience in ('all', 'staff')
      union select g.profile_id from guardians g where v_a.audience in ('all', 'parents')
      union select ss.profile_id from scoped_staff ss where v_a.audience in ('team', 'program', 'camp_edition')
      union select sg.profile_id from scoped_guardians sg where v_a.audience in ('team', 'program', 'camp_edition')
      union select sl.profile_id from scoped_linkers sl where v_a.audience in ('team', 'program', 'camp_edition')
    ) x
    join public.profiles p on p.id = x.profile_id and p.org_id = v_a.org_id and p.is_active;
end $function$
;

CREATE OR REPLACE FUNCTION public.org_within_limit(p_org uuid, p_resource text, p_adding integer DEFAULT 1)
 RETURNS boolean
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_limit integer;
  v_used  integer;
begin
  if p_resource not in ('athletes', 'staff') then
    raise exception 'INVALID_RESOURCE';
  end if;

  select coalesce((s.limit_overrides->>p_resource)::integer,
                  case p_resource when 'athletes' then p.max_athletes else p.max_staff end)
    into v_limit
  from public.subscriptions s
  join public.plans p on p.code = s.plan_code
  where s.org_id = p_org;

  if not found then return false; end if;      -- no subscription -> nothing allowed
  if v_limit is null then return true; end if;  -- unlimited

  if p_resource = 'athletes' then
    select count(*) into v_used from public.athletes where org_id = p_org and status <> 'archived';
  else
    select count(distinct profile_id) into v_used from public.staff_roles where org_id = p_org;
  end if;

  return v_used + greatest(p_adding, 0) <= v_limit;
end;
$function$
;

CREATE OR REPLACE FUNCTION public.capture_usage_snapshot(p_org uuid)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  if not (public.is_service_caller() or public.is_platform_admin()) then
    raise exception 'FORBIDDEN';
  end if;
  insert into public.usage_snapshots
    (org_id, captured_on, athletes, staff, families, programs, registrations_30d, invoices_30d, invoiced_30d)
  select
    p_org, current_date,
    (select count(*) from public.athletes a where a.org_id = p_org and a.status <> 'archived'),
    (select count(distinct sr.profile_id) from public.staff_roles sr where sr.org_id = p_org),
    (select count(*) from public.families f where f.org_id = p_org),
    (select count(*) from public.programs pr where pr.org_id = p_org),
    (select count(*) from public.registrations r where r.org_id = p_org and r.created_at > now() - interval '30 days'),
    (select count(*) from public.invoices i where i.org_id = p_org and i.created_at > now() - interval '30 days'),
    (select coalesce(sum(i.total_chf), 0) from public.invoices i where i.org_id = p_org and i.created_at > now() - interval '30 days')
  on conflict (org_id, captured_on) do update set
    athletes = excluded.athletes, staff = excluded.staff, families = excluded.families,
    programs = excluded.programs, registrations_30d = excluded.registrations_30d,
    invoices_30d = excluded.invoices_30d, invoiced_30d = excluded.invoiced_30d,
    created_at = now();
end;
$function$
;

CREATE OR REPLACE FUNCTION public.provision_tenant(p_name text, p_slug text, p_sport text, p_country text, p_currency text, p_locale text DEFAULT 'en'::text, p_full_name text DEFAULT NULL::text, p_plan text DEFAULT 'club'::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_uid      uuid := auth.uid();
  v_name     text := btrim(coalesce(p_name, ''));
  v_slug     text := lower(btrim(coalesce(p_slug, '')));
  v_sport    text := lower(btrim(coalesce(p_sport, '')));
  v_country  text := upper(btrim(coalesce(p_country, '')));
  v_currency text := upper(btrim(coalesce(p_currency, '')));
  v_locale   text := lower(btrim(coalesce(p_locale, 'en')));
  v_full     text := nullif(btrim(coalesce(p_full_name, '')), '');
  v_plan     public.plans%rowtype;
  v_org      uuid;
  v_trial    timestamptz;
begin
  -- --- Caller ---------------------------------------------------------------
  if v_uid is null then
    raise exception 'AUTH_REQUIRED' using errcode = '28000';
  end if;
  if not exists (select 1 from public.profiles where id = v_uid) then
    raise exception 'PROFILE_MISSING';
  end if;
  -- A person who already belongs to a club (any staff role, guardian link or
  -- coach record) cannot spin up a tenant with the same login. This also caps
  -- self-signup at one tenant per account.
  if exists (select 1 from public.staff_roles where profile_id = v_uid)
     or exists (select 1 from public.family_members where profile_id = v_uid)
     or exists (select 1 from public.coaches where profile_id = v_uid) then
    raise exception 'ALREADY_MEMBER';
  end if;

  -- --- Input validation ---------------------------------------------------
  if char_length(v_name) < 2 or char_length(v_name) > 120 then
    raise exception 'INVALID_NAME';
  end if;
  if v_name ~ '[<>{}\\]' then
    raise exception 'INVALID_NAME';
  end if;
  if v_slug !~ '^[a-z0-9](?:[a-z0-9-]{1,46}[a-z0-9])$' or v_slug ~ '--' then
    raise exception 'INVALID_SLUG';
  end if;
  if public.is_reserved_slug(v_slug) then
    raise exception 'SLUG_RESERVED';
  end if;
  if v_sport !~ '^[a-z][a-z0-9_]{1,31}$' then
    raise exception 'INVALID_SPORT';
  end if;
  if v_country !~ '^[A-Z]{2}$' then
    raise exception 'INVALID_COUNTRY';
  end if;
  if v_currency not in ('CHF', 'EUR', 'USD') then
    raise exception 'INVALID_CURRENCY';
  end if;
  if v_locale !~ '^[a-z]{2}(-[a-z]{2})?$' then
    raise exception 'INVALID_LOCALE';
  end if;
  if v_full is not null and char_length(v_full) > 120 then
    raise exception 'INVALID_FULL_NAME';
  end if;

  select * into v_plan from public.plans
   where code = coalesce(nullif(btrim(p_plan), ''), 'club')
     and is_active and is_public and not is_custom;
  if not found then
    raise exception 'INVALID_PLAN';
  end if;

  -- Serialise concurrent signups racing for the same slug.
  perform pg_advisory_xact_lock(hashtext('provision_tenant:' || v_slug));
  if exists (select 1 from public.organizations where lower(slug) = v_slug) then
    raise exception 'SLUG_TAKEN';
  end if;

  -- --- Create the tenant --------------------------------------------------
  insert into public.organizations (name, slug, country, currency, sport)
  values (v_name, v_slug, v_country, v_currency, v_sport)
  returning id into v_org;

  insert into public.app_settings (org_id, currency, default_locale)
  values (v_org, v_currency, v_locale)
  on conflict (org_id) do nothing;

  -- Re-home the signing-up profile into the new org and make it the admin.
  update public.profiles
     set org_id = v_org,
         full_name = coalesce(v_full, full_name),
         locale = v_locale,
         onboarding_completed_at = coalesce(onboarding_completed_at, now())
   where id = v_uid;

  insert into public.staff_roles (org_id, profile_id, role)
  values (v_org, v_uid, 'admin')
  on conflict (org_id, profile_id, role) do nothing;

  v_trial := now() + make_interval(days => v_plan.trial_days);
  insert into public.subscriptions (org_id, plan_code, status, currency, billing_interval, trial_ends_at)
  values (v_org, v_plan.code, 'trialing', v_currency, 'month', v_trial);

  insert into public.platform_audit_log (actor_id, action, org_id, details)
  values (v_uid, 'tenant.provisioned', v_org,
          jsonb_build_object('slug', v_slug, 'sport', v_sport, 'country', v_country,
                             'currency', v_currency, 'plan', v_plan.code));

  return jsonb_build_object(
    'org_id', v_org,
    'slug', v_slug,
    'plan', v_plan.code,
    'trial_ends_at', v_trial
  );
end;
$function$
;

-- New objects added by 20250420108100 (drop after restoring the functions above).
-- The widened organizations_plan_check is restored only if every row fits the old list.
drop trigger if exists trg_subscriptions_sync_org_plan on public.subscriptions;
drop function if exists public.subscriptions_sync_org_plan();
drop function if exists public.ca_capacity_taken(uuid, uuid[], uuid[]);
drop function if exists public.country_default_timezone(text);
drop function if exists public.country_default_languages(text);
do $$
begin
  if not exists (select 1 from public.organizations where plan not in ('free', 'starter', 'pro', 'enterprise', 'founding')) then
    alter table public.organizations drop constraint if exists organizations_plan_check;
    alter table public.organizations add constraint organizations_plan_check
      check (plan in ('free', 'starter', 'pro', 'enterprise', 'founding'));
  end if;
end $$;
