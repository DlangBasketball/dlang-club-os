-- Rollback of 20250420109100_contact_lead_no_ip_bucket.sql.
-- Transaction-free: run it inside one transaction, e.g. `psql -1 -f` (alone or
-- combined with the other rollback files of the release, newest first).
-- Restores contact_lead_limits() and contact_lead_submit() to their
-- 20250420100700 bodies (verbatim) and drops the no-IP index. Grants are
-- re-stated (unchanged: submit is service-role only). No data change.
-- Effect: a club contact request without an IP hash is again limited only by
-- the per-club hourly cap. Revert the app code of the release with it (the
-- code alone still checks the shared bucket, so a schema-only rollback is safe).

drop index if exists public.idx_contact_leads_noip;

create or replace function public.contact_lead_limits()
returns jsonb language sql immutable as $$
  select jsonb_build_object('per_ip_10min', 3, 'per_ip_day', 10, 'per_org_hour', 100);
$$;

create or replace function public.contact_lead_submit(
  p_org uuid, p_name text, p_email text, p_phone text, p_message text, p_interest text,
  p_consent boolean, p_source text default null, p_locale text default null, p_ip_hash text default null,
  p_program uuid default null)
returns uuid language plpgsql volatile security definer set search_path = public as $$
declare
  v_id     uuid;
  v_limits jsonb := public.contact_lead_limits();
begin
  if not public.staff_is_service_caller() then raise exception 'NOT_ALLOWED' using errcode = 'P0001'; end if;
  if not exists (select 1 from public.organizations where id = p_org) then raise exception 'ORG_NOT_FOUND' using errcode = 'P0001'; end if;
  if not coalesce(p_consent, false) then raise exception 'CONSENT_REQUIRED' using errcode = 'P0001'; end if;
  if p_ip_hash is not null then
    if (select count(*) from public.contact_leads where org_id = p_org and ip_hash = p_ip_hash and created_at > now() - interval '10 minutes')
         >= (v_limits->>'per_ip_10min')::int
       or (select count(*) from public.contact_leads where org_id = p_org and ip_hash = p_ip_hash and created_at > now() - interval '1 day')
         >= (v_limits->>'per_ip_day')::int then
      raise exception 'RATE_LIMITED' using errcode = 'P0001';
    end if;
  end if;
  if (select count(*) from public.contact_leads where org_id = p_org and created_at > now() - interval '1 hour')
       >= (v_limits->>'per_org_hour')::int then
    raise exception 'RATE_LIMITED' using errcode = 'P0001';
  end if;
  if p_program is not null and not exists (select 1 from public.programs where id = p_program and org_id = p_org) then
    p_program := null;
  end if;
  insert into public.contact_leads (org_id, name, email, phone, message, interest, program_id, source_page, locale, consent_contact, ip_hash)
    values (p_org, btrim(p_name), lower(btrim(p_email)), nullif(btrim(coalesce(p_phone, '')), ''), btrim(p_message),
            coalesce(p_interest, 'other'), p_program, left(p_source, 200), left(p_locale, 10), true, p_ip_hash)
    returning id into v_id;
  return v_id;
end $$;

revoke all on function public.contact_lead_submit(uuid, text, text, text, text, text, boolean, text, text, text, uuid) from public, anon, authenticated;
grant execute on function public.contact_lead_submit(uuid, text, text, text, text, text, boolean, text, text, text, uuid) to service_role;
