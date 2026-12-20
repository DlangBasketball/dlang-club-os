-- ============================================================================
-- 20250420108100_messaging_tenant_hardening.sql
--
-- Audit 2026-12-20 fixes (docs/audit/2026-12-20/fixes/ENG-SCALE-OPS-fixes.md).
-- Every replaced function is based on the PRODUCTION definition
-- (pg_get_functiondef, 2026-12-20); the previous definitions are saved in
-- docs/audit/2026-12-20/fixes/rollback/20250420108100_prod_functions.sql.
--
--  ENG-10  "Staff" means a staff role: admin, finance or coach. staff_roles
--          also holds legacy 'parent' rows (a guardian marker kept and restored
--          by the person-delete flow, see 20250420102500) and the app_role enum
--          has 'player'; neither is staff. Fixed:
--            * msg_profile_is_staff()      messaging side ('staff' vs
--              'family'), recipient lists, staff-only message powers
--            * msg_contacts()              staff contacts offered to everyone
--            * club_alert_recipients()     audience 'all' / 'staff'
--            * org_within_limit()          staff seat limit (plan)
--            * capture_usage_snapshot()    billed staff seats
--          Rows are not deleted and no constraint is added: parent rows are a
--          documented, tested mechanism (person_delete restore).
--
--  SCALE-09 One source of truth for new-club configuration:
--            * public.country_default_timezone(country) and
--              public.country_default_languages(country) mirror
--              src/lib/i18n/config.ts (COUNTRY_TIMEZONE,
--              defaultLanguagesForCountry); a unit test keeps them in sync.
--            * provision_tenant() writes the same time zone, default locale
--              and language list to organizations AND app_settings
--              (organizations used to keep its defaults UTC / en).
--            * Plan: entitlements read subscriptions.plan_code. The legacy
--              organizations.plan column now mirrors it (trigger on
--              subscriptions), except the 'founding' marker, which the AI
--              add-on entitlement reads and which is never overwritten. The
--              organizations_plan_check is widened from a fixed list to the
--              plan-code format so any plans.code fits.
--
-- Additive and idempotent. No data is deleted.
-- ============================================================================

-- ---------------------------------------------------------------------------
-- ENG-10: staff = admin / finance / coach
-- ---------------------------------------------------------------------------

create or replace function public.msg_profile_is_staff(p_org uuid, p_profile uuid)
 returns boolean
 language sql
 stable security definer
 set search_path to 'public'
as $function$
  select exists (select 1 from public.staff_roles
                  where org_id = p_org and profile_id = p_profile
                    and role::text in ('admin', 'finance', 'coach'));
$function$;

create or replace function public.msg_contacts()
 returns table(profile_id uuid, display_name text, kind text, family_id uuid, family_name text)
 language plpgsql
 stable security definer
 set search_path to 'public'
as $function$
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
      from (select distinct sr.profile_id as pid from public.staff_roles sr
             where sr.org_id = v_org and sr.role::text in ('admin', 'finance', 'coach')) s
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
end $function$;

create or replace function public.club_alert_recipients(p_alert uuid)
 returns table(profile_id uuid)
 language plpgsql
 stable security definer
 set search_path to 'public'
as $function$
#variable_conflict use_column
declare
  v_a public.club_alerts%rowtype;
begin
  if not public.staff_is_service_caller() then raise exception 'NOT_ALLOWED' using errcode = 'P0001'; end if;
  select * into v_a from public.club_alerts where id = p_alert;
  if not found then return; end if;
  return query
    with staff as (select distinct sr.profile_id from public.staff_roles sr
                    where sr.org_id = v_a.org_id and sr.role::text in ('admin', 'finance', 'coach')),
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
end $function$;

create or replace function public.org_within_limit(p_org uuid, p_resource text, p_adding integer default 1)
 returns boolean
 language plpgsql
 stable security definer
 set search_path to 'public'
as $function$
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
    select count(distinct profile_id) into v_used from public.staff_roles
     where org_id = p_org and role::text in ('admin', 'finance', 'coach');
  end if;

  return v_used + greatest(p_adding, 0) <= v_limit;
end;
$function$;

create or replace function public.capture_usage_snapshot(p_org uuid)
 returns void
 language plpgsql
 security definer
 set search_path to 'public'
as $function$
begin
  if not (public.is_service_caller() or public.is_platform_admin()) then
    raise exception 'FORBIDDEN';
  end if;
  insert into public.usage_snapshots
    (org_id, captured_on, athletes, staff, families, programs, registrations_30d, invoices_30d, invoiced_30d)
  select
    p_org, current_date,
    (select count(*) from public.athletes a where a.org_id = p_org and a.status <> 'archived'),
    (select count(distinct sr.profile_id) from public.staff_roles sr
      where sr.org_id = p_org and sr.role::text in ('admin', 'finance', 'coach')),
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
$function$;

-- ---------------------------------------------------------------------------
-- SCALE-09: country defaults (mirror of src/lib/i18n/config.ts)
-- Keep the VALUES lists one entry per line: tests/unit/tenant-config-sync.test.ts
-- parses them and compares with COUNTRY_TIMEZONE / defaultLanguagesForCountry.
-- ---------------------------------------------------------------------------

create or replace function public.country_default_timezone(p_country text)
 returns text
 language sql
 immutable
 set search_path to 'public'
as $function$
  select coalesce((select v.tz from (values
    ('CH', 'Europe/Zurich'),
    ('LI', 'Europe/Vaduz'),
    ('DE', 'Europe/Berlin'),
    ('AT', 'Europe/Vienna'),
    ('FR', 'Europe/Paris'),
    ('BE', 'Europe/Brussels'),
    ('LU', 'Europe/Luxembourg'),
    ('NL', 'Europe/Amsterdam'),
    ('IT', 'Europe/Rome'),
    ('ES', 'Europe/Madrid'),
    ('PT', 'Europe/Lisbon'),
    ('IE', 'Europe/Dublin'),
    ('GB', 'Europe/London'),
    ('DK', 'Europe/Copenhagen'),
    ('SE', 'Europe/Stockholm'),
    ('NO', 'Europe/Oslo'),
    ('FI', 'Europe/Helsinki'),
    ('PL', 'Europe/Warsaw'),
    ('US', 'America/New_York'),
    ('CA', 'America/Toronto'),
    ('MX', 'America/Mexico_City'),
    ('BR', 'America/Sao_Paulo'),
    ('AU', 'Australia/Sydney'),
    ('AE', 'Asia/Dubai')
  ) as v(cc, tz) where v.cc = upper(btrim(coalesce(p_country, '')))), 'Europe/Zurich');
$function$;

create or replace function public.country_default_languages(p_country text)
 returns text[]
 language sql
 immutable
 set search_path to 'public'
as $function$
  select coalesce((select v.langs from (values
    ('CH', array['de', 'fr', 'it', 'en']),
    ('LI', array['de', 'en']),
    ('DE', array['de', 'en']),
    ('AT', array['de', 'en']),
    ('FR', array['fr', 'en']),
    ('LU', array['fr', 'en']),
    ('BE', array['fr', 'en']),
    ('IT', array['it', 'en']),
    ('ES', array['es', 'en'])
  ) as v(cc, langs) where v.cc = upper(btrim(coalesce(p_country, '')))), array['en']);
$function$;

revoke all on function public.country_default_timezone(text) from public, anon;
revoke all on function public.country_default_languages(text) from public, anon;
grant execute on function public.country_default_timezone(text) to authenticated, service_role;
grant execute on function public.country_default_languages(text) to authenticated, service_role;

-- ---------------------------------------------------------------------------
-- SCALE-09: organizations.plan mirrors subscriptions.plan_code
-- ---------------------------------------------------------------------------

alter table public.organizations drop constraint if exists organizations_plan_check;
alter table public.organizations add constraint organizations_plan_check
  check (plan ~ '^[a-z][a-z0-9_]{1,31}$');

create or replace function public.subscriptions_sync_org_plan()
 returns trigger
 language plpgsql
 security definer
 set search_path to 'public'
as $function$
begin
  -- 'founding' is a platform marker (AI add-on grandfathering), not a plan.
  update public.organizations o
     set plan = new.plan_code
   where o.id = new.org_id
     and o.plan is distinct from new.plan_code
     and o.plan <> 'founding';
  return new;
end;
$function$;

revoke all on function public.subscriptions_sync_org_plan() from public, anon, authenticated;

drop trigger if exists trg_subscriptions_sync_org_plan on public.subscriptions;
create trigger trg_subscriptions_sync_org_plan
  after insert or update of plan_code on public.subscriptions
  for each row execute function public.subscriptions_sync_org_plan();

-- Backfill: organizations whose legacy plan disagrees with their subscription.
update public.organizations o
   set plan = s.plan_code
  from public.subscriptions s
 where s.org_id = o.id
   and o.plan is distinct from s.plan_code
   and o.plan <> 'founding';

-- ---------------------------------------------------------------------------
-- SCALE-09: provision_tenant writes one consistent configuration
-- ---------------------------------------------------------------------------

create or replace function public.provision_tenant(p_name text, p_slug text, p_sport text, p_country text, p_currency text, p_locale text default 'en'::text, p_full_name text default null::text, p_plan text default 'club'::text)
 returns jsonb
 language plpgsql
 security definer
 set search_path to 'public'
as $function$
declare
  v_uid      uuid := auth.uid();
  v_name     text := btrim(coalesce(p_name, ''));
  v_slug     text := lower(btrim(coalesce(p_slug, '')));
  v_sport    text := lower(btrim(coalesce(p_sport, '')));
  v_country  text := upper(btrim(coalesce(p_country, '')));
  v_currency text := upper(btrim(coalesce(p_currency, '')));
  v_locale   text := lower(btrim(coalesce(p_locale, '')));
  v_full     text := nullif(btrim(coalesce(p_full_name, '')), '');
  v_tz       text;
  v_langs    text[];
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
  -- No language given: the country's first language.
  v_langs := public.country_default_languages(v_country);
  if v_locale = '' then v_locale := v_langs[1]; end if;
  if v_locale !~ '^[a-z]{2}(-[a-z]{2})?$' then
    raise exception 'INVALID_LOCALE';
  end if;
  v_locale := coalesce(public.canonical_language_tag(v_locale), v_locale);
  -- The chosen language first, then the country's languages.
  v_langs := array[v_locale] || array(select u.l from unnest(v_langs) with ordinality u(l, n) where u.l <> v_locale order by u.n);
  v_tz := public.country_default_timezone(v_country);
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
  -- Same time zone, language and plan in organizations, app_settings and
  -- subscriptions (SCALE-09).
  insert into public.organizations (name, slug, country, currency, sport, timezone, default_locale, supported_locales, plan)
  values (v_name, v_slug, v_country, v_currency, v_sport, v_tz, v_locale, v_langs, v_plan.code)
  returning id into v_org;

  insert into public.app_settings (org_id, currency, default_locale, enabled_locales, timezone)
  values (v_org, v_currency, v_locale, v_langs, v_tz)
  on conflict (org_id) do update
     set currency = excluded.currency, default_locale = excluded.default_locale,
         enabled_locales = excluded.enabled_locales, timezone = excluded.timezone;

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
                             'currency', v_currency, 'plan', v_plan.code,
                             'locale', v_locale, 'timezone', v_tz));

  return jsonb_build_object(
    'org_id', v_org,
    'slug', v_slug,
    'plan', v_plan.code,
    'trial_ends_at', v_trial
  );
end;
$function$;

-- ---------------------------------------------------------------------------
-- PERF-13: taken places per programme / camp week in one grouped query
-- (src/lib/club-admin/data.ts used one count query per list). Service role
-- only; always scoped to p_org.
-- ---------------------------------------------------------------------------

create or replace function public.ca_capacity_taken(p_org uuid, p_programs uuid[], p_editions uuid[])
 returns table(kind text, target_id uuid, taken bigint)
 language sql
 stable security definer
 set search_path to 'public'
as $function$
  select 'program'::text, r.program_id, count(*)
    from public.registrations r
   where public.staff_is_service_caller()
     and r.org_id = p_org
     and r.program_id = any(coalesce(p_programs, '{}'::uuid[]))
     and r.camp_edition_id is null
     and r.status::text in ('pending', 'confirmed')
   group by r.program_id
  union all
  select 'camp_edition'::text, r.camp_edition_id, count(*)
    from public.registrations r
   where public.staff_is_service_caller()
     and r.org_id = p_org
     and r.camp_edition_id = any(coalesce(p_editions, '{}'::uuid[]))
     and r.status::text in ('pending', 'confirmed')
   group by r.camp_edition_id;
$function$;

revoke all on function public.ca_capacity_taken(uuid, uuid[], uuid[]) from public, anon, authenticated;
grant execute on function public.ca_capacity_taken(uuid, uuid[], uuid[]) to service_role;
