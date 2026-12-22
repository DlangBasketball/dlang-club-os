-- ============================================================================
-- Signup gate + platform leads (roadmap N13; founder decision 2026-12-22:
-- close public club signup on production until we are ready to sell)
--
-- WHAT THIS ADDS
--   * platform_settings          global key/value settings for the SaaS operator.
--                                public_signup_enabled = false by default.
--   * public_signup_enabled()    boolean, callable by anyone (no data exposed)
--   * provision_tenant()         refuses with SIGNUP_CLOSED while the setting is
--                                off, except for platform admins
--   * platform_leads             "Book a demo" requests from /signup while closed.
--                                Not tenant data (no org yet): readable and
--                                editable by platform admins only.
--   * platform_lead_submit()     service-role only insert with rate limits
--                                (per hashed IP and a global hourly cap)
--
-- The app also needs PUBLIC_SIGNUP_ENABLED=true in its environment before it
-- shows the signup form (both switches must be on). Opening signup:
--   update public.platform_settings set value = 'true'::jsonb where key = 'public_signup_enabled';
-- Additive and idempotent.
-- ============================================================================

-- ---------------------------------------------------------------------------
-- 1. Platform settings
-- ---------------------------------------------------------------------------
create table if not exists public.platform_settings (
  key         text primary key check (key ~ '^[a-z][a-z0-9_]{1,63}$'),
  value       jsonb not null,
  description text,
  updated_by  uuid references public.profiles(id) on delete set null,
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now()
);
drop trigger if exists trg_platform_settings_updated on public.platform_settings;
create trigger trg_platform_settings_updated before update on public.platform_settings
  for each row execute function public.set_updated_at();

insert into public.platform_settings (key, value, description)
values ('public_signup_enabled', 'false'::jsonb,
        'Self-serve club signup (/signup + provision_tenant). Off until the SaaS is ready to sell (gate 4.2).')
on conflict (key) do nothing;

-- Every change is recorded in the operator audit log.
create or replace function public.platform_settings_audit()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  insert into public.platform_audit_log (actor_id, action, details)
  values (auth.uid(), 'platform_setting.' || lower(tg_op),
          jsonb_build_object('key', coalesce(new.key, old.key),
                             'old', case when tg_op <> 'INSERT' then old.value end,
                             'new', case when tg_op <> 'DELETE' then new.value end));
  return coalesce(new, old);
end $$;
revoke all on function public.platform_settings_audit() from public, anon, authenticated;
drop trigger if exists trg_platform_settings_audit on public.platform_settings;
create trigger trg_platform_settings_audit after insert or update or delete on public.platform_settings
  for each row execute function public.platform_settings_audit();

alter table public.platform_settings enable row level security;
alter table public.platform_settings force row level security;
drop policy if exists platform_settings_select on public.platform_settings;
create policy platform_settings_select on public.platform_settings for select to authenticated
  using (public.is_platform_admin());
drop policy if exists platform_settings_update on public.platform_settings;
create policy platform_settings_update on public.platform_settings for update to authenticated
  using (public.is_platform_admin()) with check (public.is_platform_admin());
revoke all on public.platform_settings from public, anon, authenticated;
grant select, update on public.platform_settings to authenticated;
grant all on public.platform_settings to service_role;

create or replace function public.public_signup_enabled()
returns boolean language sql stable security definer set search_path = public as $$
  select coalesce((select value = 'true'::jsonb from public.platform_settings where key = 'public_signup_enabled'), false);
$$;
revoke all on function public.public_signup_enabled() from public;
grant execute on function public.public_signup_enabled() to anon, authenticated, service_role;

-- ---------------------------------------------------------------------------
-- 2. Platform leads ("Book a demo")
-- ---------------------------------------------------------------------------
create table if not exists public.platform_leads (
  id               uuid primary key default gen_random_uuid(),
  name             text not null,
  email            text not null,
  phone            text,
  organization     text not null,
  role_title       text,
  sport            text,
  country          text,
  athletes_band    text,
  message          text,
  locale           text,
  source           text,
  consent_contact  boolean not null,
  consent_at       timestamptz not null default now(),
  ip_hash          text,
  status           text not null default 'new',
  handled_by       uuid references public.profiles(id) on delete set null,
  created_at       timestamptz not null default now(),
  updated_at       timestamptz not null default now(),
  constraint platform_leads_name_chk check (length(btrim(name)) between 1 and 120),
  constraint platform_leads_email_chk check (length(email) <= 254 and email ~* '^[^@\s]+@[^@\s]+\.[^@\s]+$'),
  constraint platform_leads_phone_chk check (phone is null or length(phone) <= 40),
  constraint platform_leads_org_chk check (length(btrim(organization)) between 1 and 160),
  constraint platform_leads_role_chk check (role_title is null or length(role_title) <= 80),
  constraint platform_leads_sport_chk check (sport is null or sport ~ '^[a-z][a-z0-9_]{1,31}$'),
  constraint platform_leads_country_chk check (country is null or country ~ '^[A-Z]{2}$'),
  constraint platform_leads_band_chk check (athletes_band is null or athletes_band in ('lt75', '75_180', '180_400', 'gt400')),
  constraint platform_leads_message_chk check (message is null or length(message) <= 3000),
  constraint platform_leads_locale_chk check (locale is null or length(locale) <= 10),
  constraint platform_leads_source_chk check (source is null or length(source) <= 200),
  constraint platform_leads_consent_chk check (consent_contact),
  constraint platform_leads_status_chk check (status in ('new', 'contacted', 'qualified', 'closed'))
);
create index if not exists idx_platform_leads_created on public.platform_leads(created_at desc);
create index if not exists idx_platform_leads_ip on public.platform_leads(ip_hash, created_at desc) where ip_hash is not null;
drop trigger if exists trg_platform_leads_updated on public.platform_leads;
create trigger trg_platform_leads_updated before update on public.platform_leads
  for each row execute function public.set_updated_at();

alter table public.platform_leads enable row level security;
alter table public.platform_leads force row level security;
drop policy if exists platform_leads_select on public.platform_leads;
create policy platform_leads_select on public.platform_leads for select to authenticated
  using (public.is_platform_admin());
drop policy if exists platform_leads_update on public.platform_leads;
create policy platform_leads_update on public.platform_leads for update to authenticated
  using (public.is_platform_admin()) with check (public.is_platform_admin());
revoke all on public.platform_leads from public, anon, authenticated;
grant select, update on public.platform_leads to authenticated;
grant all on public.platform_leads to service_role;

-- Rate limits (mirrored in src/lib/platform/demo-request.ts).
create or replace function public.platform_lead_limits()
returns jsonb language sql immutable as $$
  select jsonb_build_object('per_ip_10min', 3, 'per_ip_day', 10, 'per_hour', 200);
$$;

-- SERVER ONLY (service role). The server action checks the honeypot and passes
-- an HMAC of the client IP (the IP itself is never stored).
create or replace function public.platform_lead_submit(
  p_name text, p_email text, p_organization text, p_consent boolean,
  p_phone text default null, p_role text default null, p_sport text default null, p_country text default null,
  p_athletes_band text default null, p_message text default null, p_locale text default null,
  p_source text default null, p_ip_hash text default null)
returns uuid language plpgsql volatile security definer set search_path = public as $$
declare
  v_id     uuid;
  v_limits jsonb := public.platform_lead_limits();
begin
  if not public.staff_is_service_caller() then raise exception 'NOT_ALLOWED' using errcode = 'P0001'; end if;
  if not coalesce(p_consent, false) then raise exception 'CONSENT_REQUIRED' using errcode = 'P0001'; end if;
  if p_ip_hash is not null then
    if (select count(*) from public.platform_leads where ip_hash = p_ip_hash and created_at > now() - interval '10 minutes')
         >= (v_limits->>'per_ip_10min')::int
       or (select count(*) from public.platform_leads where ip_hash = p_ip_hash and created_at > now() - interval '1 day')
         >= (v_limits->>'per_ip_day')::int then
      raise exception 'RATE_LIMITED' using errcode = 'P0001';
    end if;
  end if;
  if (select count(*) from public.platform_leads where created_at > now() - interval '1 hour') >= (v_limits->>'per_hour')::int then
    raise exception 'RATE_LIMITED' using errcode = 'P0001';
  end if;
  insert into public.platform_leads (name, email, phone, organization, role_title, sport, country, athletes_band,
                                     message, locale, source, consent_contact, ip_hash)
  values (btrim(p_name), lower(btrim(p_email)), nullif(btrim(coalesce(p_phone, '')), ''), btrim(p_organization),
          nullif(btrim(coalesce(p_role, '')), ''), nullif(lower(btrim(coalesce(p_sport, ''))), ''),
          nullif(upper(btrim(coalesce(p_country, ''))), ''), nullif(btrim(coalesce(p_athletes_band, '')), ''),
          nullif(btrim(coalesce(p_message, '')), ''), left(p_locale, 10), left(p_source, 200), true, p_ip_hash)
  returning id into v_id;
  return v_id;
end $$;
revoke all on function public.platform_lead_submit(text, text, text, boolean, text, text, text, text, text, text, text, text, text) from public, anon, authenticated;
grant execute on function public.platform_lead_submit(text, text, text, boolean, text, text, text, text, text, text, text, text, text) to service_role;

-- ---------------------------------------------------------------------------
-- 3. provision_tenant: same as 20250420108600 plus the gate.
-- ---------------------------------------------------------------------------
create or replace function public.provision_tenant(p_name text, p_slug text, p_sport text, p_country text, p_currency text, p_locale text default 'en'::text, p_full_name text default null::text, p_plan text default 'club'::text, p_sport_packs text[] default null::text[])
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
  v_packs    text[];
  v_pack     text;
begin
  -- --- Caller ---------------------------------------------------------------
  if v_uid is null then
    raise exception 'AUTH_REQUIRED' using errcode = '28000';
  end if;
  -- Signup gate (20250420108700): closed unless the platform opened it.
  -- Platform admins can always provision.
  if not public.public_signup_enabled() and not public.is_platform_admin() then
    raise exception 'SIGNUP_CLOSED' using errcode = 'P0001';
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

  -- Sport packs: the chosen ones, else the pack matching the sport (if any).
  -- The first pack is the primary one (terminology).
  select coalesce(array_agg(x.c order by x.n), '{}') into v_packs
    from (select distinct on (lower(btrim(c))) lower(btrim(c)) as c, n
            from unnest(coalesce(p_sport_packs, '{}'::text[])) with ordinality u(c, n)
           where btrim(coalesce(c, '')) <> ''
           order by lower(btrim(c)), n) x;
  if cardinality(v_packs) = 0 and public.sport_pack_code_for_sport(v_sport) is not null then
    v_packs := array[public.sport_pack_code_for_sport(v_sport)];
  end if;
  if cardinality(v_packs) > 10 then
    raise exception 'INVALID_SPORT_PACK';
  end if;
  foreach v_pack in array v_packs loop
    if public.sport_pack_latest_version(v_pack) is null then
      raise exception 'INVALID_SPORT_PACK';
    end if;
  end loop;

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

  insert into public.org_sport_packs (org_id, pack_code, pack_version, is_primary, created_by)
  select v_org, u.c, public.sport_pack_latest_version(u.c), u.n = 1, v_uid
    from unnest(v_packs) with ordinality u(c, n);

  insert into public.platform_audit_log (actor_id, action, org_id, details)
  values (v_uid, 'tenant.provisioned', v_org,
          jsonb_build_object('slug', v_slug, 'sport', v_sport, 'country', v_country,
                             'currency', v_currency, 'plan', v_plan.code, 'sport_packs', to_jsonb(v_packs),
                             'locale', v_locale, 'timezone', v_tz));

  return jsonb_build_object(
    'org_id', v_org,
    'slug', v_slug,
    'plan', v_plan.code,
    'sport_packs', to_jsonb(v_packs),
    'trial_ends_at', v_trial
  );
end;
$function$;

revoke all on function public.provision_tenant(text, text, text, text, text, text, text, text, text[]) from public, anon;
grant execute on function public.provision_tenant(text, text, text, text, text, text, text, text, text[]) to authenticated, service_role;
