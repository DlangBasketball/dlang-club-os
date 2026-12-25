-- ============================================================================
-- Club "Contact us" leads: shared no-IP bucket + advisory lock (security
-- review SF-1). Additive and idempotent; 20250420100700 is unchanged.
--
-- contact_lead_submit() skipped the per-IP limits when the server passed no IP
-- hash (no trusted IP header, or CONTACT_FORM_SECRET missing), so only the
-- per-club hourly cap (100) applied. Same fix as platform_lead_submit()
-- (20250420109000):
--   * a request without an IP hash (null or blank) goes into ONE shared,
--     small bucket per club (3 per 10 minutes, 10 per day);
--   * count-then-insert is serialised per club with pg_advisory_xact_lock,
--     so concurrent requests cannot all pass the same count.
-- Signature, grants (service role only) and every other check are unchanged.
-- ============================================================================

-- The shared no-IP bucket scan.
create index if not exists idx_contact_leads_noip on public.contact_leads(org_id, created_at desc)
  where ip_hash is null;

-- Same keys as before plus the no-IP bucket (keep in sync with LEAD_LIMITS in
-- src/lib/messaging/rate-limit.ts).
create or replace function public.contact_lead_limits()
returns jsonb language sql immutable as $$
  select jsonb_build_object('per_ip_10min', 3, 'per_ip_day', 10, 'per_org_hour', 100,
                            'no_ip_10min', 3, 'no_ip_day', 10);
$$;

create or replace function public.contact_lead_submit(
  p_org uuid, p_name text, p_email text, p_phone text, p_message text, p_interest text,
  p_consent boolean, p_source text default null, p_locale text default null, p_ip_hash text default null,
  p_program uuid default null)
returns uuid language plpgsql volatile security definer set search_path = public as $$
declare
  v_id     uuid;
  v_limits jsonb := public.contact_lead_limits();
  v_hash   text := nullif(btrim(coalesce(p_ip_hash, '')), '');
begin
  if not public.staff_is_service_caller() then raise exception 'NOT_ALLOWED' using errcode = 'P0001'; end if;
  if not exists (select 1 from public.organizations where id = p_org) then raise exception 'ORG_NOT_FOUND' using errcode = 'P0001'; end if;
  if not coalesce(p_consent, false) then raise exception 'CONSENT_REQUIRED' using errcode = 'P0001'; end if;

  -- One submission per club at a time: the counts below and the insert are
  -- atomic with respect to every other submission for the same club.
  perform pg_advisory_xact_lock(hashtext('contact_lead_submit:' || p_org::text));

  if v_hash is not null then
    if (select count(*) from public.contact_leads where org_id = p_org and ip_hash = v_hash and created_at > now() - interval '10 minutes')
         >= (v_limits->>'per_ip_10min')::int
       or (select count(*) from public.contact_leads where org_id = p_org and ip_hash = v_hash and created_at > now() - interval '1 day')
         >= (v_limits->>'per_ip_day')::int then
      raise exception 'RATE_LIMITED' using errcode = 'P0001';
    end if;
  else
    -- No IP (header missing, or no hashing secret): one shared, small bucket per club.
    if (select count(*) from public.contact_leads where org_id = p_org and ip_hash is null and created_at > now() - interval '10 minutes')
         >= (v_limits->>'no_ip_10min')::int
       or (select count(*) from public.contact_leads where org_id = p_org and ip_hash is null and created_at > now() - interval '1 day')
         >= (v_limits->>'no_ip_day')::int then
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
            coalesce(p_interest, 'other'), p_program, left(p_source, 200), left(p_locale, 10), true, v_hash)
    returning id into v_id;
  return v_id;
end $$;

revoke all on function public.contact_lead_submit(uuid, text, text, text, text, text, boolean, text, text, text, uuid) from public, anon, authenticated;
grant execute on function public.contact_lead_submit(uuid, text, text, text, text, text, boolean, text, text, text, uuid) to service_role;
