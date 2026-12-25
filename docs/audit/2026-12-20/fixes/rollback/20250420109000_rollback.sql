-- Rollback of 20250420109000_signup_leads_hardening.sql.
-- Transaction-free: run it inside one transaction, e.g. `psql -1 -f` (alone or
-- combined with the other rollback files of the release, newest first).
-- Restores the 20250420108700 state of platform_leads and the 108700 / 108600
-- function bodies (verbatim):
--   * platform_lead_limits(), platform_lead_submit()  -> 108700 bodies
--   * set_org_sport_packs(), upgrade_org_sport_pack()  -> 108600 bodies
--   * platform_leads_update policy and UPDATE for authenticated -> back
--   * drops the inbox RPCs (platform_lead_set_status, platform_lead_erase,
--     platform_leads_purge, platform_set_public_signup), the close-tracking and
--     audit triggers, the two indexes and the closed_at / anonymised_at columns.
-- Data: leads already erased or anonymised stay erased (only the anonymised_at
-- marker and closed_at go). platform_audit_log rows stay. The signup switch
-- value in platform_settings is NOT changed.
-- App: the release code calls the inbox RPCs and /api/platform/cron/usage
-- calls platform_leads_purge(); revert the code together with this file.

drop trigger if exists trg_platform_leads_audit on public.platform_leads;
drop trigger if exists trg_platform_leads_close on public.platform_leads;
drop function if exists public.platform_leads_audit();
drop function if exists public.platform_leads_track_close();
drop function if exists public.platform_lead_set_status(uuid, text);
drop function if exists public.platform_lead_erase(uuid, text);
drop function if exists public.platform_leads_purge();
drop function if exists public.platform_set_public_signup(boolean);

drop index if exists public.idx_platform_leads_noip;
drop index if exists public.idx_platform_leads_status;
alter table public.platform_leads drop column if exists anonymised_at;
alter table public.platform_leads drop column if exists closed_at;

-- 108700 client access: platform admins may update leads directly.
drop policy if exists platform_leads_update on public.platform_leads;
create policy platform_leads_update on public.platform_leads for update to authenticated
  using (public.is_platform_admin()) with check (public.is_platform_admin());
grant update on public.platform_leads to authenticated;

create or replace function public.platform_lead_limits()
returns jsonb language sql immutable as $$
  select jsonb_build_object('per_ip_10min', 3, 'per_ip_day', 10, 'per_hour', 200);
$$;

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

create or replace function public.set_org_sport_packs(p_codes text[], p_primary text default null)
returns jsonb language plpgsql volatile security definer set search_path = public as $$
declare
  v_org     uuid := public.current_org_id();
  v_codes   text[];
  v_primary text;
  v_code    text;
  v_ver     integer;
begin
  if auth.uid() is null or v_org is null or not public.is_admin() then
    raise exception 'NOT_AUTHORIZED' using errcode = 'P0001';
  end if;
  select coalesce(array_agg(distinct lower(btrim(c))), '{}') into v_codes
    from unnest(coalesce(p_codes, '{}'::text[])) c where btrim(coalesce(c, '')) <> '';
  if cardinality(v_codes) < 1 or cardinality(v_codes) > 10 then
    raise exception 'INVALID_SPORT_PACKS' using errcode = 'P0001';
  end if;
  v_primary := lower(btrim(coalesce(p_primary, '')));
  if v_primary = '' then
    v_primary := lower(btrim(p_codes[1]));
  end if;
  if not v_primary = any (v_codes) then
    raise exception 'INVALID_PRIMARY_PACK' using errcode = 'P0001';
  end if;

  -- Serialise concurrent saves for the same org.
  perform pg_advisory_xact_lock(hashtext('set_org_sport_packs:' || v_org::text));

  foreach v_code in array v_codes loop
    if not exists (select 1 from public.org_sport_packs where org_id = v_org and pack_code = v_code) then
      v_ver := public.sport_pack_latest_version(v_code);
      if v_ver is null then
        raise exception 'UNKNOWN_SPORT_PACK' using errcode = 'P0001';
      end if;
    end if;
  end loop;

  delete from public.org_sport_packs where org_id = v_org and not (pack_code = any (v_codes));
  update public.org_sport_packs set is_primary = false where org_id = v_org and is_primary and pack_code <> v_primary;
  foreach v_code in array v_codes loop
    insert into public.org_sport_packs (org_id, pack_code, pack_version, is_primary, created_by)
    values (v_org, v_code, public.sport_pack_latest_version(v_code), v_code = v_primary, auth.uid())
    on conflict (org_id, pack_code) do update set is_primary = excluded.is_primary
      where public.org_sport_packs.is_primary is distinct from excluded.is_primary;
  end loop;

  return jsonb_build_object('org_id', v_org, 'packs', to_jsonb(v_codes), 'primary', v_primary);
end $$;

create or replace function public.upgrade_org_sport_pack(p_code text)
returns integer language plpgsql volatile security definer set search_path = public as $$
declare
  v_org uuid := public.current_org_id();
  v_ver integer;
begin
  if auth.uid() is null or v_org is null or not public.is_admin() then
    raise exception 'NOT_AUTHORIZED' using errcode = 'P0001';
  end if;
  v_ver := public.sport_pack_latest_version(lower(btrim(coalesce(p_code, ''))));
  if v_ver is null then
    raise exception 'UNKNOWN_SPORT_PACK' using errcode = 'P0001';
  end if;
  update public.org_sport_packs set pack_version = v_ver
   where org_id = v_org and pack_code = lower(btrim(p_code)) and pack_version < v_ver;
  return v_ver;
end $$;

revoke all on function public.set_org_sport_packs(text[], text) from public, anon;
revoke all on function public.upgrade_org_sport_pack(text) from public, anon;
grant execute on function public.set_org_sport_packs(text[], text) to authenticated, service_role;
grant execute on function public.upgrade_org_sport_pack(text) to authenticated, service_role;
