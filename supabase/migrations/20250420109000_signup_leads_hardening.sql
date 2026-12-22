-- ============================================================================
-- Signup gate + platform leads hardening (security review of 20250420108600 /
-- 20250420108700). Additive and idempotent; 108600 and 108700 are unchanged.
--
-- WHAT THIS CHANGES
--   1. platform_lead_submit()
--        * a request without an IP hash goes into ONE shared, small bucket
--          (it used to skip the per-IP check);
--        * count-then-insert is serialised with pg_advisory_xact_lock, so
--          concurrent requests cannot all pass the same count.
--   2. platform_leads retention and erasure
--        * closed_at / anonymised_at columns (closed_at kept by a trigger);
--        * audit trigger -> platform_audit_log (lead id, status, changed column
--          NAMES only; never the personal data itself);
--        * direct UPDATE by clients is revoked: changes go through the checked
--          RPCs below (platform admins only);
--        * platform_lead_set_status(), platform_lead_erase() (delete or
--          anonymise), platform_leads_purge() (12 months after close, 24 months
--          if never closed), called daily by /api/platform/cron/usage.
--   3. platform_set_public_signup(): audited on/off switch for the console.
--      platform_settings.public_signup_enabled is THE gate (provision_tenant
--      enforces it). The env flag PUBLIC_SIGNUP_ENABLED only decides whether
--      the app shows the form.
--   4. set_org_sport_packs() / upgrade_org_sport_pack() refuse suspended orgs
--      (they are SECURITY DEFINER, so the restrictive suspension policy does
--      not apply to them).
-- ============================================================================

-- ---------------------------------------------------------------------------
-- 1. Columns, indexes, triggers
-- ---------------------------------------------------------------------------
alter table public.platform_leads add column if not exists closed_at timestamptz;
alter table public.platform_leads add column if not exists anonymised_at timestamptz;

-- Rows closed before this migration: best estimate of the close date.
update public.platform_leads set closed_at = updated_at where status = 'closed' and closed_at is null;

-- Shared no-IP bucket and the purge scan.
create index if not exists idx_platform_leads_noip on public.platform_leads(created_at desc)
  where ip_hash is null and anonymised_at is null;
create index if not exists idx_platform_leads_status on public.platform_leads(status, closed_at);

-- closed_at follows the status (set when closed, cleared when reopened).
create or replace function public.platform_leads_track_close()
returns trigger language plpgsql set search_path = public as $$
begin
  if new.status = 'closed' and (tg_op = 'INSERT' or old.status is distinct from 'closed') then
    new.closed_at := coalesce(new.closed_at, now());
  elsif new.status <> 'closed' then
    new.closed_at := null;
  end if;
  return new;
end $$;
revoke all on function public.platform_leads_track_close() from public, anon, authenticated;
drop trigger if exists trg_platform_leads_close on public.platform_leads;
create trigger trg_platform_leads_close before insert or update of status on public.platform_leads
  for each row execute function public.platform_leads_track_close();

-- Audit: who did what to which lead. No personal data in the log (column
-- names only, plus the status, which is not personal).
create or replace function public.platform_leads_audit()
returns trigger language plpgsql security definer set search_path = public as $$
declare
  v_changed text[];
begin
  if tg_op = 'UPDATE' then
    select coalesce(array_agg(n.key order by n.key), '{}') into v_changed
      from jsonb_each(to_jsonb(new)) n
     where n.key not in ('updated_at')
       and n.value is distinct from (to_jsonb(old) -> n.key);
    if cardinality(v_changed) = 0 then return new; end if;
  end if;
  insert into public.platform_audit_log (actor_id, action, details)
  values (auth.uid(), 'platform_lead.' || lower(tg_op),
          jsonb_strip_nulls(jsonb_build_object(
            'lead_id', coalesce(new.id, old.id),
            'old_status', case when tg_op <> 'INSERT' then old.status end,
            'new_status', case when tg_op <> 'DELETE' then new.status end,
            'changed', case when tg_op = 'UPDATE' then to_jsonb(v_changed) end,
            'anonymised', case when tg_op = 'UPDATE' and old.anonymised_at is null and new.anonymised_at is not null then true end)));
  return coalesce(new, old);
end $$;
revoke all on function public.platform_leads_audit() from public, anon, authenticated;
drop trigger if exists trg_platform_leads_audit on public.platform_leads;
create trigger trg_platform_leads_audit after insert or update or delete on public.platform_leads
  for each row execute function public.platform_leads_audit();

-- Clients read only (platform admins, RLS). Every change goes through an RPC.
drop policy if exists platform_leads_update on public.platform_leads;
revoke update, insert, delete on public.platform_leads from authenticated, anon;

-- ---------------------------------------------------------------------------
-- 2. Submit: shared no-IP bucket + advisory lock
-- ---------------------------------------------------------------------------
create or replace function public.platform_lead_limits()
returns jsonb language sql immutable as $$
  select jsonb_build_object('per_ip_10min', 3, 'per_ip_day', 10, 'per_hour', 200,
                            'no_ip_10min', 2, 'no_ip_day', 5);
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
  v_hash   text := nullif(btrim(coalesce(p_ip_hash, '')), '');
begin
  if not public.staff_is_service_caller() then raise exception 'NOT_ALLOWED' using errcode = 'P0001'; end if;
  if not coalesce(p_consent, false) then raise exception 'CONSENT_REQUIRED' using errcode = 'P0001'; end if;

  -- One submission at a time: the counts below and the insert are atomic with
  -- respect to every other submission (low volume, so a single key is fine).
  perform pg_advisory_xact_lock(hashtext('platform_lead_submit'));

  if v_hash is not null then
    if (select count(*) from public.platform_leads where ip_hash = v_hash and created_at > now() - interval '10 minutes')
         >= (v_limits->>'per_ip_10min')::int
       or (select count(*) from public.platform_leads where ip_hash = v_hash and created_at > now() - interval '1 day')
         >= (v_limits->>'per_ip_day')::int then
      raise exception 'RATE_LIMITED' using errcode = 'P0001';
    end if;
  else
    -- No IP (header missing, or no hashing secret): one shared, small bucket.
    if (select count(*) from public.platform_leads
         where ip_hash is null and anonymised_at is null and created_at > now() - interval '10 minutes')
         >= (v_limits->>'no_ip_10min')::int
       or (select count(*) from public.platform_leads
         where ip_hash is null and anonymised_at is null and created_at > now() - interval '1 day')
         >= (v_limits->>'no_ip_day')::int then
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
          nullif(btrim(coalesce(p_message, '')), ''), left(p_locale, 10), left(p_source, 200), true, v_hash)
  returning id into v_id;
  return v_id;
end $$;
revoke all on function public.platform_lead_submit(text, text, text, boolean, text, text, text, text, text, text, text, text, text) from public, anon, authenticated;
grant execute on function public.platform_lead_submit(text, text, text, boolean, text, text, text, text, text, text, text, text, text) to service_role;

-- ---------------------------------------------------------------------------
-- 3. Inbox RPCs (platform admins only)
-- ---------------------------------------------------------------------------
create or replace function public.platform_lead_set_status(p_lead uuid, p_status text)
returns jsonb language plpgsql volatile security definer set search_path = public as $$
declare
  v_status text := lower(btrim(coalesce(p_status, '')));
begin
  if auth.uid() is null or not public.is_platform_admin() then
    raise exception 'FORBIDDEN' using errcode = 'P0001';
  end if;
  if v_status not in ('new', 'contacted', 'qualified', 'closed') then
    raise exception 'INVALID_STATUS' using errcode = 'P0001';
  end if;
  update public.platform_leads set status = v_status, handled_by = auth.uid() where id = p_lead;
  if not found then raise exception 'NOT_FOUND' using errcode = 'P0001'; end if;
  return jsonb_build_object('id', p_lead, 'status', v_status);
end $$;

-- Erasure on request (nFADP / GDPR): delete the row, or anonymise it (keeps
-- the club name, sport, country, size band, status and dates for statistics).
create or replace function public.platform_lead_erase(p_lead uuid, p_mode text default 'delete')
returns jsonb language plpgsql volatile security definer set search_path = public as $$
declare
  v_mode text := lower(btrim(coalesce(p_mode, '')));
begin
  if auth.uid() is null or not public.is_platform_admin() then
    raise exception 'FORBIDDEN' using errcode = 'P0001';
  end if;
  if v_mode = 'delete' then
    delete from public.platform_leads where id = p_lead;
    if not found then raise exception 'NOT_FOUND' using errcode = 'P0001'; end if;
  elsif v_mode = 'anonymise' then
    update public.platform_leads
       set name = 'Erased', email = 'erased@invalid.invalid', phone = null, role_title = null, message = null,
           ip_hash = null, source = null, locale = null, handled_by = auth.uid(),
           anonymised_at = coalesce(anonymised_at, now())
     where id = p_lead;
    if not found then raise exception 'NOT_FOUND' using errcode = 'P0001'; end if;
  else
    raise exception 'INVALID_MODE' using errcode = 'P0001';
  end if;
  return jsonb_build_object('id', p_lead, 'mode', v_mode);
end $$;

-- Retention: closed leads 12 months after closing, never-closed leads 24 months
-- after they arrived. Service role (daily cron) or a platform admin.
create or replace function public.platform_leads_purge()
returns integer language plpgsql volatile security definer set search_path = public as $$
declare
  v_count integer;
begin
  if not (public.staff_is_service_caller() or (auth.uid() is not null and public.is_platform_admin())) then
    raise exception 'FORBIDDEN' using errcode = 'P0001';
  end if;
  delete from public.platform_leads
   where (status = 'closed' and coalesce(closed_at, updated_at) < now() - interval '12 months')
      or (status <> 'closed' and created_at < now() - interval '24 months');
  get diagnostics v_count = row_count;
  if v_count > 0 then
    insert into public.platform_audit_log (actor_id, action, details)
    values (auth.uid(), 'platform_lead.purge', jsonb_build_object('deleted', v_count));
  end if;
  return v_count;
end $$;

-- Signup switch for the console. The platform_settings audit trigger
-- (20250420108700) records the change with the actor.
create or replace function public.platform_set_public_signup(p_enabled boolean)
returns boolean language plpgsql volatile security definer set search_path = public as $$
begin
  if auth.uid() is null or not public.is_platform_admin() then
    raise exception 'FORBIDDEN' using errcode = 'P0001';
  end if;
  if p_enabled is null then raise exception 'INVALID_VALUE' using errcode = 'P0001'; end if;
  insert into public.platform_settings (key, value, updated_by)
  values ('public_signup_enabled', to_jsonb(p_enabled), auth.uid())
  on conflict (key) do update set value = excluded.value, updated_by = excluded.updated_by
    where public.platform_settings.value is distinct from excluded.value;
  return public.public_signup_enabled();
end $$;

revoke all on function public.platform_lead_set_status(uuid, text) from public, anon;
revoke all on function public.platform_lead_erase(uuid, text) from public, anon;
revoke all on function public.platform_leads_purge() from public, anon;
revoke all on function public.platform_set_public_signup(boolean) from public, anon;
grant execute on function public.platform_lead_set_status(uuid, text) to authenticated;
grant execute on function public.platform_lead_erase(uuid, text) to authenticated;
grant execute on function public.platform_leads_purge() to authenticated, service_role;
grant execute on function public.platform_set_public_signup(boolean) to authenticated;

-- ---------------------------------------------------------------------------
-- 4. Sport packs: suspended clubs cannot change their selection
--    (same bodies as 20250420108600 plus the suspension check)
-- ---------------------------------------------------------------------------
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
  if v_org = any (public.suspended_org_ids()) then
    raise exception 'ORG_SUSPENDED' using errcode = 'P0001';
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
  if v_org = any (public.suspended_org_ids()) then
    raise exception 'ORG_SUSPENDED' using errcode = 'P0001';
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
