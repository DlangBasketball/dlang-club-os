-- Rollback of 20250420108600_sport_packs.sql.
-- Transaction-free: run it inside one transaction, e.g. `psql -1 -f` (alone or
-- combined with the other rollback files of the release, newest first).
-- Run 20250420109000_rollback.sql and 20250420108700_rollback.sql FIRST.
--
-- Restores:
--   * provision_tenant: the 9-argument signature is dropped and the 8-argument
--     function of 20250420108100 (the production body before this release) is
--     recreated verbatim, with its grants (authenticated, service_role) and the
--     20250420091700 comment;
--   * growth_install_default_tags(): the production body captured in
--     20250420108400 (hard-coded basketball tags), grants as in 108400.
-- Drops the sport-pack RPCs, org_sport_packs and the catalogue tables.
--
-- DATA: org_sport_packs (which packs each club chose) is dropped; terminology
-- falls back to each club's own words (DLang: basketball words, unchanged).
-- The catalogue is reference data only (re-seeded by re-applying 108600).
-- Audit rows of org_sport_packs stay in audit_logs.

drop function if exists public.provision_tenant(text, text, text, text, text, text, text, text, text[]);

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
revoke all on function public.provision_tenant(text, text, text, text, text, text, text, text) from public, anon;
grant execute on function public.provision_tenant(text, text, text, text, text, text, text, text) to authenticated, service_role;
comment on function public.provision_tenant(text, text, text, text, text, text, text, text) is
  'Self-signup: creates an organization, makes the caller its admin, starts a trial. Validates every input.';

CREATE OR REPLACE FUNCTION public.growth_install_default_tags()
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_org uuid := public.current_org_id(); v_n integer;
begin
  if v_org is null or not public.is_admin() then raise exception 'NOT_AUTHORIZED'; end if;
  insert into public.skill_tags (org_id, code, category, sort_order)
  select v_org, t.code, t.category, t.ord
    from (values
      ('dribbling', 'offense', 1), ('finishing', 'offense', 2), ('shooting', 'offense', 3), ('passing', 'offense', 4),
      ('on_ball_defense', 'defense', 5), ('help_defense', 'defense', 6), ('rebounding', 'defense', 7), ('transition_defense', 'defense', 8),
      ('effort', 'iq_mindset', 9), ('communication', 'iq_mindset', 10), ('spacing', 'iq_mindset', 11), ('composure', 'iq_mindset', 12)
    ) as t(code, category, ord)
  on conflict (org_id, code) where code is not null do nothing;
  get diagnostics v_n = row_count;
  return v_n;
end $function$;
revoke execute on function public.growth_install_default_tags() from public, anon;
grant execute on function public.growth_install_default_tags() to authenticated;
grant execute on function public.growth_install_default_tags() to service_role;

drop function if exists public.get_public_sport_pack(uuid);
drop function if exists public.set_org_sport_packs(text[], text);
drop function if exists public.upgrade_org_sport_pack(text);

drop table if exists public.org_sport_packs;
drop function if exists public.org_sport_packs_active_guard();
drop table if exists public.sport_pack_terms;
drop table if exists public.sport_pack_levels;
drop table if exists public.sport_pack_events;
drop table if exists public.sport_pack_season_phases;
drop table if exists public.sport_pack_rubric_skills;
drop table if exists public.sport_pack_session_types;
drop table if exists public.sport_pack_stats;
drop table if exists public.sport_pack_positions;
drop table if exists public.sport_packs;

drop function if exists public.sport_pack_latest_version(text);
drop function if exists public.sport_pack_code_for_sport(text);
