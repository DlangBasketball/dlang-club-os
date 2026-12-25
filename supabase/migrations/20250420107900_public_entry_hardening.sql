-- ============================================================================
-- 20250420107900_public_entry_hardening.sql
--
-- Audit 2026-12-20 fixes (docs/audit/2026-12-20/fixes/SEC-fixes.md):
--
--  SEC-01  register_public / register_camp / register_camp_basket, anonymous
--          (public) path: an existing family matched by contact e-mail is
--          NEVER updated from the payload any more (no phone / address /
--          contact_name overwrite). A family that has a sign-in (a guardian
--          login in family_members, or a primary contact profile) is refused
--          with SIGN_IN_REQUIRED (P0001): the parent signs in and uses the
--          signed-in path. An unclaimed family (no login) is reused as before,
--          contact fields untouched. Concurrent first submissions for the same
--          e-mail are serialised (advisory lock) so they cannot create two
--          families.
--  PAY-03  Public path: the same child (normalised first + last name + DOB,
--          same family) is reused instead of inserting a duplicate athlete; an
--          active registration for the programme / camp week then raises
--          ALREADY_REGISTERED (no new invoice). Registrations were already
--          unique per athlete (registrations_athlete_program_uidx /
--          registrations_athlete_edition_uidx); no athlete unique index is
--          added (see SEC-fixes.md).
--  SEC-01b A reused child's athlete_medical is never overwritten from the
--          anonymous payload; new allergies / conditions / notes / emergency
--          contact go to staff review instead of being dropped: a
--          MEDICAL_UPDATE_SUBMITTED data_review_flags row (no values) + the
--          values in athlete_medical_submissions (admin-only). A child without
--          an athlete_medical row gets one from the payload.
--  SEC-02  register_public: service_role only (revoked from public, anon,
--          authenticated) and it checks is_service_caller(). anon EXECUTE is
--          revoked from billing_entity_set_online_payments (admin-only RPC)
--          and from every SECURITY DEFINER trigger function in public
--          (triggers are never called directly; Postgres does not check
--          EXECUTE when a trigger fires). Full classification:
--          docs/audit/2026-12-20/fixes/SEC-02-anon-functions.md.
--
-- Bodies are the production definitions (pg_get_functiondef, identical to the
-- repo's latest: 20250420105900 / 20250420100100 / 20250420101200) with only
-- the changes above. Additive and idempotent.
-- ============================================================================

-- ---------------------------------------------------------------------------
-- 1) Helpers (internal: service role only)
-- ---------------------------------------------------------------------------
-- The family for an UNAUTHENTICATED public form, by contact e-mail:
--   * any family of the org with that e-mail and a sign-in -> SIGN_IN_REQUIRED
--   * else the oldest unclaimed family with that e-mail (contact fields untouched)
--   * else a new family (p_membership: null = column default, or 'guest').
create or replace function public.pe_public_family(p_org uuid, p_parent jsonb, p_family_name text, p_membership text)
returns uuid
language plpgsql
security definer
set search_path = public
as $$
declare
  v_email  citext := nullif(btrim(coalesce(p_parent->>'email', '')), '');
  v_family uuid;
begin
  if not public.is_service_caller() then
    raise exception 'NOT_AUTHORIZED' using errcode = '42501';
  end if;
  if p_org is null then raise exception 'ORG_NOT_FOUND' using errcode = 'P0002'; end if;
  if v_email is null then raise exception 'EMAIL_REQUIRED' using errcode = 'P0001'; end if;
  if p_membership is not null and p_membership not in ('member', 'guest') then
    raise exception 'INVALID_VALUE' using errcode = 'P0001';
  end if;

  -- One public submission per (org, e-mail) at a time: no twin families.
  perform pg_advisory_xact_lock(hashtextextended('pe_public_family|' || p_org::text || '|' || lower(v_email::text), 0));

  if exists (
    select 1 from public.families f
     where f.org_id = p_org and f.contact_email = v_email
       and (f.primary_contact_id is not null
            or exists (select 1 from public.family_members fm where fm.family_id = f.id))
  ) then
    raise exception 'SIGN_IN_REQUIRED' using errcode = 'P0001';
  end if;

  select f.id into v_family from public.families f
   where f.org_id = p_org and f.contact_email = v_email and f.status = 'active'
   order by f.created_at, f.id
   limit 1;
  if v_family is not null then
    return v_family;   -- reused as-is: an anonymous payload never edits a family
  end if;

  if p_membership is null then
    insert into public.families (org_id, name, address, phone, contact_name, contact_email)
    values (p_org,
            coalesce(nullif(p_family_name, ''), (p_parent->>'name') || ' family'),
            nullif(p_parent->>'address', ''), nullif(p_parent->>'phone', ''),
            nullif(p_parent->>'name', ''), v_email)
    returning id into v_family;
  else
    insert into public.families (org_id, name, address, phone, contact_name, contact_email, membership_status)
    values (p_org,
            coalesce(nullif(p_family_name, ''), (p_parent->>'name') || ' family'),
            nullif(p_parent->>'address', ''), nullif(p_parent->>'phone', ''),
            nullif(p_parent->>'name', ''), v_email, p_membership)
    returning id into v_family;
  end if;
  return v_family;
end;
$$;

-- The existing child of a family with the same normalised first + last name
-- and date of birth (same rule as gc_resolve_children), or null.
create or replace function public.pe_match_athlete(p_org uuid, p_family uuid, p_child jsonb)
returns uuid
language plpgsql
stable
security definer
set search_path = public
as $$
declare
  v_dob date;
  v_id  uuid;
begin
  if not public.is_service_caller() then
    raise exception 'NOT_AUTHORIZED' using errcode = '42501';
  end if;
  begin v_dob := nullif(p_child->>'dob', '')::date; exception when others then return null; end;
  if p_family is null or v_dob is null then return null; end if;
  select a.id into v_id from public.athletes a
   where a.org_id = p_org and a.family_id = p_family
     and a.archived_at is null and a.status not in ('erased')
     and public.bk_norm(a.first_name) = public.bk_norm(p_child->>'first_name')
     and public.bk_norm(a.last_name)  = public.bk_norm(p_child->>'last_name')
     and a.dob = v_dob
   order by a.created_at, a.id
   limit 1;
  return v_id;
end;
$$;

revoke all on function public.pe_public_family(uuid, jsonb, text, text) from public, anon, authenticated;
revoke all on function public.pe_match_athlete(uuid, uuid, jsonb) from public, anon, authenticated;
do $$
begin
  if exists (select 1 from pg_roles where rolname = 'service_role') then
    grant execute on function public.pe_public_family(uuid, jsonb, text, text) to service_role;
    grant execute on function public.pe_match_athlete(uuid, uuid, jsonb) to service_role;
  end if;
end $$;

-- ---------------------------------------------------------------------------
-- 1b) SEC-01b: medical details typed for a REUSED child (anonymous path)
-- ---------------------------------------------------------------------------
-- PAY-03 reuses an existing child (pe_match_athlete). An anonymous payload must
-- not overwrite that child's athlete_medical, but new allergies / conditions /
-- notes / emergency contact must not be dropped silently either (child safety):
--   * no athlete_medical row yet -> it is created from the payload (as for a
--     new child);
--   * submitted non-empty values that differ from the stored ones -> one open
--     data_review_flags row (MEDICAL_UPDATE_SUBMITTED, entity athletes/<id>,
--     details = field NAMES + programme ids only, merged on resubmission) and
--     the submitted VALUES in public.athlete_medical_submissions (admin-only
--     RLS, one row per open flag, deleted when the flag is resolved).
-- data_review_flags is readable by finance (is_finance()), so the values are
-- never put in details; MEDICAL_UPDATE_SUBMITTED flags are additionally
-- hidden from non-admin staff by the policies below and only an admin (or a
-- service / system context) can resolve one.
create table if not exists public.athlete_medical_submissions (
  id                      uuid primary key default gen_random_uuid(),
  org_id                  uuid not null references public.organizations(id) on delete cascade,
  athlete_id              uuid not null references public.athletes(id) on delete cascade,
  flag_id                 uuid not null references public.data_review_flags(id) on delete cascade,
  allergies               text,
  conditions              text,
  notes                   text,
  emergency_contact_name  text,
  emergency_contact_phone text,
  program_ids             uuid[] not null default '{}',
  submission_count        int not null default 1,
  created_at              timestamptz not null default now(),
  updated_at              timestamptz not null default now(),
  constraint athlete_medical_submissions_chk check (
    coalesce(length(allergies), 0) <= 2000 and coalesce(length(conditions), 0) <= 2000
    and coalesce(length(notes), 0) <= 2000 and coalesce(length(emergency_contact_name), 0) <= 200
    and coalesce(length(emergency_contact_phone), 0) <= 60 and submission_count >= 1)
);
create index if not exists idx_athlete_medical_submissions_org on public.athlete_medical_submissions (org_id);
create index if not exists idx_athlete_medical_submissions_athlete on public.athlete_medical_submissions (athlete_id);
create unique index if not exists athlete_medical_submissions_flag_uidx on public.athlete_medical_submissions (flag_id);

alter table public.athlete_medical_submissions enable row level security;
alter table public.athlete_medical_submissions force row level security;
-- Admin of the club only (never finance / coach / parent); rows are written by
-- pe_medical_update (SECURITY DEFINER) and removed when the flag is resolved.
drop policy if exists athlete_medical_submissions_select on public.athlete_medical_submissions;
create policy athlete_medical_submissions_select on public.athlete_medical_submissions for select
  using (org_id = public.current_org_id() and public.is_admin());
drop policy if exists athlete_medical_submissions_insert on public.athlete_medical_submissions;
create policy athlete_medical_submissions_insert on public.athlete_medical_submissions for insert with check (false);
drop policy if exists athlete_medical_submissions_update on public.athlete_medical_submissions;
create policy athlete_medical_submissions_update on public.athlete_medical_submissions for update using (false) with check (false);
drop policy if exists athlete_medical_submissions_delete on public.athlete_medical_submissions;
create policy athlete_medical_submissions_delete on public.athlete_medical_submissions for delete using (false);
revoke all on public.athlete_medical_submissions from public, anon;
do $$
begin
  if exists (select 1 from pg_roles where rolname = 'authenticated') then
    revoke all on public.athlete_medical_submissions from authenticated;
    grant select on public.athlete_medical_submissions to authenticated;
  end if;
  if exists (select 1 from pg_roles where rolname = 'service_role') then
    grant select, insert, update, delete on public.athlete_medical_submissions to service_role;
  end if;
  execute 'drop trigger if exists trg_athlete_medical_submissions_updated on public.athlete_medical_submissions';
  execute 'create trigger trg_athlete_medical_submissions_updated before update on public.athlete_medical_submissions for each row execute function public.set_updated_at()';
  execute 'drop trigger if exists trg_audit_athlete_medical_submissions on public.athlete_medical_submissions';
  execute 'create trigger trg_audit_athlete_medical_submissions after insert or update or delete on public.athlete_medical_submissions for each row execute function public.audit_trigger()';
end $$;

-- Audit rows of the new table carry no medical values (same list as athlete_medical).
create or replace function public.audit_sensitive_columns(p_table text)
returns text[]
language sql
immutable
set search_path = public
as $$
  select case p_table
    when 'athlete_medical'  then array['allergies','conditions','medications','insurance',
                                       'emergency_contact_name','emergency_contact_phone','notes']
    when 'athlete_medical_submissions' then array['allergies','conditions','notes',
                                       'emergency_contact_name','emergency_contact_phone']
    when 'registrations'    then array['notes','cancellation_reason']
    when 'billing_entities' then array['iban','qr_iban']
    when 'invoices'         then array['billing_entity_snapshot']
    else array[]::text[]
  end;
$$;

-- MEDICAL_UPDATE_SUBMITTED flags: admin only (finance keeps every other flag).
drop policy if exists data_review_flags_select on public.data_review_flags;
create policy data_review_flags_select on public.data_review_flags for select
  using (org_id = public.current_org_id() and public.is_finance()
         and (reason_code <> 'MEDICAL_UPDATE_SUBMITTED' or public.is_admin()));
drop policy if exists data_review_flags_update on public.data_review_flags;
create policy data_review_flags_update on public.data_review_flags for update
  using (org_id = public.current_org_id() and public.is_finance()
         and (reason_code <> 'MEDICAL_UPDATE_SUBMITTED' or public.is_admin()))
  with check (org_id = public.current_org_id() and public.is_finance()
              and (reason_code <> 'MEDICAL_UPDATE_SUBMITTED' or public.is_admin()));

-- Resolving a MEDICAL_UPDATE_SUBMITTED flag: a signed-in caller must be an
-- admin (data_review_flag_resolve is SECURITY DEFINER and open to finance);
-- the submitted values are deleted with the resolution (data minimisation).
create or replace function public.data_review_flags_medical_guard()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
begin
  if new.reason_code = 'MEDICAL_UPDATE_SUBMITTED' or old.reason_code = 'MEDICAL_UPDATE_SUBMITTED' then
    if auth.uid() is not null and not public.is_admin() then
      raise exception 'NOT_AUTHORIZED' using errcode = '42501';
    end if;
    if old.resolved_at is null and new.resolved_at is not null then
      delete from public.athlete_medical_submissions where flag_id = new.id;
    end if;
  end if;
  return new;
end;
$$;
revoke all on function public.data_review_flags_medical_guard() from public, anon, authenticated;
drop trigger if exists trg_data_review_flags_medical_guard on public.data_review_flags;
create trigger trg_data_review_flags_medical_guard before update on public.data_review_flags
  for each row execute function public.data_review_flags_medical_guard();

-- Called by the anonymous paths for a REUSED child (p_athlete from
-- pe_match_athlete). Never updates athlete_medical when a row exists.
create or replace function public.pe_medical_update(p_org uuid, p_athlete uuid, p_child jsonb, p_parent jsonb, p_programs uuid[])
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  v_al   text := left(nullif(btrim(coalesce(p_child->>'allergies', '')), ''), 2000);
  v_co   text := left(nullif(btrim(coalesce(p_child->>'conditions', '')), ''), 2000);
  v_no   text := left(nullif(btrim(coalesce(p_child->>'medical_notes', '')), ''), 2000);
  v_en   text := left(nullif(btrim(coalesce(p_parent->>'emergency_name', '')), ''), 200);
  v_ep   text := left(nullif(btrim(coalesce(p_parent->>'emergency_phone', '')), ''), 60);
  v_old  public.athlete_medical%rowtype;
  v_diff text[] := '{}';
  v_progs uuid[] := coalesce((select array_agg(distinct x) from unnest(p_programs) x where x is not null), '{}');
  v_flag uuid;
begin
  if not public.is_service_caller() then
    raise exception 'NOT_AUTHORIZED' using errcode = '42501';
  end if;
  if p_athlete is null then return; end if;
  if not exists (select 1 from public.athletes where id = p_athlete and org_id = p_org) then
    raise exception 'ATHLETE_NOT_FOUND' using errcode = 'P0002';
  end if;

  select * into v_old from public.athlete_medical where athlete_id = p_athlete;
  if not found then
    insert into public.athlete_medical (org_id, athlete_id, allergies, conditions, notes,
                                        emergency_contact_name, emergency_contact_phone)
    values (p_org, p_athlete, v_al, v_co, v_no, v_en, v_ep)
    on conflict (athlete_id) do nothing;
    return;
  end if;

  if v_al is not null and v_al is distinct from btrim(coalesce(v_old.allergies, '')) then v_diff := v_diff || 'allergies'::text; else v_al := null; end if;
  if v_co is not null and v_co is distinct from btrim(coalesce(v_old.conditions, '')) then v_diff := v_diff || 'conditions'::text; else v_co := null; end if;
  if v_no is not null and v_no is distinct from btrim(coalesce(v_old.notes, '')) then v_diff := v_diff || 'medical_notes'::text; else v_no := null; end if;
  if v_en is not null and v_en is distinct from btrim(coalesce(v_old.emergency_contact_name, '')) then v_diff := v_diff || 'emergency_contact_name'::text; else v_en := null; end if;
  if v_ep is not null and v_ep is distinct from btrim(coalesce(v_old.emergency_contact_phone, '')) then v_diff := v_diff || 'emergency_contact_phone'::text; else v_ep := null; end if;
  if cardinality(v_diff) = 0 then return; end if;

  -- One open flag per athlete (data_review_flags_open_uidx): merge on resubmission.
  insert into public.data_review_flags as d (org_id, entity_table, entity_id, reason_code, details)
  values (p_org, 'athletes', p_athlete, 'MEDICAL_UPDATE_SUBMITTED',
          jsonb_build_object('fields', to_jsonb(v_diff), 'program_ids', to_jsonb(v_progs),
                             'submissions', 1, 'source', 'public_form'))
  on conflict (org_id, entity_table, coalesce(entity_id, '00000000-0000-0000-0000-000000000000'::uuid), reason_code)
     where resolved_at is null
  do update set
    details = jsonb_build_object(
      'fields', coalesce((select jsonb_agg(distinct x order by x) from jsonb_array_elements_text(
                   coalesce(d.details->'fields', '[]'::jsonb) || (excluded.details->'fields')) x), '[]'::jsonb),
      'program_ids', coalesce((select jsonb_agg(distinct x order by x) from jsonb_array_elements_text(
                   coalesce(d.details->'program_ids', '[]'::jsonb) || (excluded.details->'program_ids')) x), '[]'::jsonb),
      'submissions', coalesce((d.details->>'submissions')::int, 1) + 1,
      'source', 'public_form'),
    updated_at = now()
  returning d.id into v_flag;

  -- The values (latest submission wins per field), admin-only.
  insert into public.athlete_medical_submissions as s (org_id, athlete_id, flag_id, allergies, conditions, notes,
                                                       emergency_contact_name, emergency_contact_phone, program_ids)
  values (p_org, p_athlete, v_flag, v_al, v_co, v_no, v_en, v_ep, v_progs)
  on conflict (flag_id) do update set
    allergies               = coalesce(excluded.allergies, s.allergies),
    conditions              = coalesce(excluded.conditions, s.conditions),
    notes                   = coalesce(excluded.notes, s.notes),
    emergency_contact_name  = coalesce(excluded.emergency_contact_name, s.emergency_contact_name),
    emergency_contact_phone = coalesce(excluded.emergency_contact_phone, s.emergency_contact_phone),
    program_ids             = (select coalesce(array_agg(distinct x), '{}') from unnest(s.program_ids || excluded.program_ids) x),
    submission_count        = s.submission_count + 1;
end;
$$;

revoke all on function public.pe_medical_update(uuid, uuid, jsonb, jsonb, uuid[]) from public, anon, authenticated;
do $$
begin
  if exists (select 1 from pg_roles where rolname = 'service_role') then
    grant execute on function public.pe_medical_update(uuid, uuid, jsonb, jsonb, uuid[]) to service_role;
  end if;
end $$;

-- ---------------------------------------------------------------------------
-- 2) register_public (production body + SEC-01 / PAY-03 / service-only)
-- ---------------------------------------------------------------------------
create or replace function public.register_public(p_payload jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_program  public.programs%rowtype;
  v_org      uuid;
  v_pct      numeric;
  v_price    numeric;
  v_email    citext;
  v_family   uuid;
  v_invoice  uuid;
  v_invnum   text;
  v_total    numeric := 0;
  v_child    jsonb;
  v_athlete  uuid;
  v_reg      uuid;
  v_idx      int := 0;
  v_disc     numeric;
  v_consent  text;
  v_form     record;
  v_ip       inet;
  v_reg_ids  uuid[] := '{}';
  v_ath_ids  uuid[] := '{}';
  v_children jsonb := coalesce(p_payload->'children', '[]'::jsonb);
  v_due      date := (now() + interval '14 days')::date;
  v_vpc      boolean;
  v_account  uuid;
  v_resolved jsonb;
  v_name     text;
begin
  -- SEC-02: server-side only (the public form goes through the service role).
  if not public.is_service_caller() then
    raise exception 'NOT_AUTHORIZED' using errcode = '42501';
  end if;

  -- Resolve + guard the program
  select * into v_program from public.programs where id = (p_payload->>'program_id')::uuid;
  if not found then raise exception 'PROGRAM_NOT_FOUND' using errcode = 'P0002'; end if;
  if not (v_program.is_public and v_program.is_active) then
    raise exception 'PROGRAM_NOT_OPEN' using errcode = 'P0001';
  end if;
  if coalesce(v_program.requires_club_approval, false) then
    raise exception 'CLUB_APPROVAL_REQUIRED' using errcode = 'P0001';
  end if;
  v_org   := v_program.org_id;
  v_price := v_program.price_chf;

  if jsonb_array_length(v_children) < 1 then
    raise exception 'NO_CHILDREN' using errcode = 'P0001';
  end if;

  -- COPPA gate: until the verifiable-parental-consent flow exists, a club
  -- that must obtain VPC does not take under-13s through online registration.
  v_vpc := public.org_requires_vpc(v_org);
  if v_vpc and exists (
    select 1 from jsonb_array_elements(v_children) c
     where nullif(c->>'dob', '')::date > (current_date - interval '13 years')
  ) then
    raise exception 'VPC_REQUIRED' using errcode = 'P0001';
  end if;

  v_email := nullif(p_payload->'parent'->>'email', '');
  if v_email is null then raise exception 'EMAIL_REQUIRED' using errcode = 'P0001'; end if;

  begin v_ip := nullif(p_payload->>'ip', '')::inet; exception when others then v_ip := null; end;
  if public.is_service_caller() then
    begin v_account := nullif(p_payload->>'account_profile_id', '')::uuid; exception when others then v_account := null; end;
  end if;

  -- Sibling-discount percentage (org setting; default 10%)
  select coalesce((settings->>'sibling_discount_pct')::numeric, 10)
    into v_pct from public.app_settings where org_id = v_org;
  v_pct := coalesce(v_pct, 10);

  if v_account is not null then
    -- Signed-in: their own family and children (no duplicates).
    v_resolved := public.gc_resolve_children(v_account, v_org, p_payload->'parent', v_children);
    v_family := (v_resolved->>'family_id')::uuid;
  else
    -- SEC-01: anonymous path. A family with a sign-in is never touched from an
    -- unauthenticated payload (SIGN_IN_REQUIRED); an unclaimed family is
    -- reused WITHOUT changing its contact fields; otherwise a new family.
    v_family := public.pe_public_family(v_org, p_payload->'parent', p_payload->>'family_name', null);
  end if;

  -- Invoice header (total filled after line items)
  v_invnum := public.next_invoice_number(v_org);
  insert into public.invoices (org_id, number, family_id, program_id, description, status, due_date)
  values (v_org, v_invnum, v_family, v_program.id, 'Registration — ' || v_program.name, 'sent', v_due)
  returning id into v_invoice;

  -- One athlete + medical + registration + fee line per child
  for v_child in select * from jsonb_array_elements(v_children)
  loop
    if v_account is not null then
      v_athlete := (v_resolved->'athlete_ids'->>v_idx)::uuid;
      if exists (select 1 from public.registrations where athlete_id = v_athlete and program_id = v_program.id
                  and camp_edition_id is null and status::text <> 'cancelled') then
        raise exception 'ALREADY_REGISTERED' using errcode = 'P0001';
      end if;
    else
      -- PAY-03: the same child (normalised name + DOB) of this family is reused.
      v_athlete := public.pe_match_athlete(v_org, v_family, v_child);
      if v_athlete is not null then
        if exists (select 1 from public.registrations where athlete_id = v_athlete and program_id = v_program.id
                    and camp_edition_id is null and status::text <> 'cancelled') then
          raise exception 'ALREADY_REGISTERED' using errcode = 'P0001';
        end if;
        -- SEC-01b: never overwrite; new medical details -> staff review (admin only).
        perform public.pe_medical_update(v_org, v_athlete, v_child, p_payload->'parent', array[v_program.id]);
      else
      insert into public.athletes (org_id, family_id, first_name, last_name, dob, gender, status)
      values (v_org, v_family, v_child->>'first_name', v_child->>'last_name',
              (v_child->>'dob')::date, nullif(v_child->>'gender', ''), 'active')
      returning id into v_athlete;

      insert into public.athlete_medical (org_id, athlete_id, allergies, conditions, notes,
                                          emergency_contact_name, emergency_contact_phone)
      values (v_org, v_athlete, nullif(v_child->>'allergies', ''), nullif(v_child->>'conditions', ''),
              nullif(v_child->>'medical_notes', ''),
              nullif(p_payload->'parent'->>'emergency_name', ''),
              nullif(p_payload->'parent'->>'emergency_phone', ''))
      on conflict (athlete_id) do nothing;
      end if;
    end if;

    begin
      insert into public.registrations (org_id, athlete_id, program_id, status, notes, registered_by)
      values (v_org, v_athlete, v_program.id, 'pending', null, v_account) -- medical notes live only in athlete_medical
      returning id into v_reg;
    exception when unique_violation then
      raise exception 'ALREADY_REGISTERED' using errcode = 'P0001';
    end;

    select btrim(first_name || ' ' || last_name) into v_name from public.athletes where id = v_athlete;
    insert into public.invoice_items (org_id, invoice_id, description, quantity, unit_price_chf, amount_chf)
    values (v_org, v_invoice, v_program.name || ' — ' || v_name, 1, v_price, v_price);
    v_total := v_total + v_price;

    if v_idx >= 1 and v_pct > 0 then
      v_disc := round(v_price * v_pct / 100.0, 2);
      insert into public.invoice_items (org_id, invoice_id, description, quantity, unit_price_chf, amount_chf)
      values (v_org, v_invoice, 'Sibling discount (' || v_pct || '%) — ' || (v_child->>'first_name'),
              1, -v_disc, -v_disc);
      v_total := v_total - v_disc;
    end if;

    v_reg_ids := v_reg_ids || v_reg;
    v_ath_ids := v_ath_ids || v_athlete;
    v_idx := v_idx + 1;
  end loop;

  update public.invoices set total_chf = v_total where id = v_invoice;

  -- Consent acceptances: each accepted key × each athlete (immutable audit row)
  if jsonb_typeof(p_payload->'consents') = 'array' then
    for v_consent in select jsonb_array_elements_text(p_payload->'consents')
    loop
      select id, version into v_form
        from public.consent_forms
        where org_id = v_org and key = v_consent and is_active
        order by version desc limit 1;
      if found then
        for v_athlete in select unnest(v_ath_ids)
        loop
          insert into public.consent_acceptances
            (org_id, athlete_id, consent_form_id, accepted_version, status, program_id, ip_address, accepted_by)
          values (v_org, v_athlete, v_form.id, v_form.version, 'accepted', v_program.id, v_ip, v_account);
        end loop;
      end if;
    end loop;
  end if;

  -- Pending parent invitation so they can later claim the account & become guardian
  if v_account is null and not exists (
    select 1 from public.invitations
    where org_id = v_org and email = v_email and status = 'pending'
  ) then
    insert into public.invitations (org_id, email, role, family_id, status, expires_at)
    values (v_org, v_email, 'parent', v_family, 'pending', now() + interval '30 days');
  end if;

  return jsonb_build_object(
    'family_id', v_family,
    'invoice_id', v_invoice,
    'invoice_number', v_invnum,
    'total_chf', v_total,
    'child_count', jsonb_array_length(v_children),
    'registration_ids', to_jsonb(v_reg_ids),
    'athlete_ids', to_jsonb(v_ath_ids)
  );
end;
$function$;

revoke all on function public.register_public(jsonb) from public, anon, authenticated;
do $$
begin
  if exists (select 1 from pg_roles where rolname = 'service_role') then
    grant execute on function public.register_public(jsonb) to service_role;
  end if;
end $$;

-- ---------------------------------------------------------------------------
-- 3) register_camp (production body + SEC-01 / PAY-03); grants unchanged
--    (service_role only since 20250420100100)
-- ---------------------------------------------------------------------------
create or replace function public.register_camp(p_payload jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_program   public.programs%rowtype;
  v_edition   public.camp_editions%rowtype;
  v_org       uuid;
  v_mode      text := coalesce(p_payload->>'mode', 'public');
  v_children  jsonb := coalesce(p_payload->'children', '[]'::jsonb);
  v_child     jsonb;
  v_disc      jsonb;
  v_opt       public.camp_price_options%rowtype;
  v_grp       public.camp_age_groups%rowtype;
  d           public.discounts%rowtype;
  v_currency  text;
  v_exp       int;
  v_email     citext;
  v_family    uuid;
  v_athlete   uuid;
  v_dob       date;
  v_age       int;
  v_reg       uuid;
  v_invoice   uuid;
  v_invnum    text;
  v_item      uuid;
  v_total     numeric := 0;
  v_list      numeric;
  v_damount   numeric;
  v_dsum      numeric;
  v_nominal   numeric;
  v_days      date[];
  v_taken     int;
  v_used      int;
  v_lines     jsonb;
  v_name      text;
  v_desc      text;
  v_reg_ids   uuid[] := '{}';
  v_ath_ids   uuid[] := '{}';
  v_consent   text;
  v_form      record;
  v_ip        inet;
  v_vpc       boolean;
  v_due       date := (now() + interval '14 days')::date;
  v_by        uuid := nullif(p_payload->>'registered_by', '')::uuid;
begin
  if not public.is_service_caller() then
    raise exception 'NOT_AUTHORIZED' using errcode = '42501';
  end if;

  select * into v_program from public.programs where id = nullif(p_payload->>'program_id', '')::uuid;
  if not found or v_program.kind <> 'camp' then raise exception 'PROGRAM_NOT_FOUND' using errcode = 'P0002'; end if;
  if v_program.status <> 'published' or (v_mode = 'public' and not v_program.is_public) then
    raise exception 'PROGRAM_NOT_OPEN' using errcode = 'P0001';
  end if;
  v_org := v_program.org_id;

  -- Lock the edition: capacity checks are serialised per edition.
  select * into v_edition from public.camp_editions
   where id = nullif(p_payload->>'edition_id', '')::uuid and program_id = v_program.id and org_id = v_org
   for update;
  if not found then raise exception 'EDITION_NOT_FOUND' using errcode = 'P0002'; end if;
  if v_edition.status <> 'published' then raise exception 'EDITION_NOT_OPEN' using errcode = 'P0001'; end if;
  if (v_edition.registration_opens_at is not null and now() < v_edition.registration_opens_at)
     or (v_edition.registration_closes_at is not null and now() >= v_edition.registration_closes_at)
     or (v_edition.registration_closes_at is null and current_date > v_edition.starts_on) then
    raise exception 'REGISTRATION_CLOSED' using errcode = 'P0001';
  end if;

  if jsonb_typeof(v_children) <> 'array' or jsonb_array_length(v_children) < 1 then
    raise exception 'NO_CHILDREN' using errcode = 'P0001';
  end if;
  if jsonb_array_length(v_children) > 10 then raise exception 'TOO_MANY_CHILDREN' using errcode = 'P0001'; end if;

  if v_edition.capacity is not null then
    select count(*) into v_taken from public.registrations
     where camp_edition_id = v_edition.id and status in ('pending', 'confirmed');
    if v_taken + jsonb_array_length(v_children) > v_edition.capacity then
      raise exception 'EDITION_FULL' using errcode = 'P0001';
    end if;
  end if;

  v_currency := upper(coalesce(v_program.currency, public.org_currency(v_org)));
  v_exp := public.currency_exponent(v_currency);
  begin v_ip := nullif(p_payload->>'ip', '')::inet; exception when others then v_ip := null; end;

  -- ---- family -----------------------------------------------------------
  if v_mode = 'parent' then
    select id into v_family from public.families
     where id = nullif(p_payload->>'family_id', '')::uuid and org_id = v_org;
    if v_family is null then raise exception 'FAMILY_NOT_FOUND' using errcode = 'P0002'; end if;
  elsif v_mode = 'public' then
    v_vpc := public.org_requires_vpc(v_org);
    if v_vpc and exists (
      select 1 from jsonb_array_elements(v_children) c
       where nullif(c->>'dob', '')::date > (current_date - interval '13 years')) then
      raise exception 'VPC_REQUIRED' using errcode = 'P0001';
    end if;
    v_email := nullif(p_payload->'parent'->>'email', '');
    if v_email is null then raise exception 'EMAIL_REQUIRED' using errcode = 'P0001'; end if;
    -- SEC-01: a family with a sign-in -> SIGN_IN_REQUIRED; an unclaimed family is
    -- reused without touching its contact fields; a new one is a guest (non-member).
    v_family := public.pe_public_family(v_org, p_payload->'parent', p_payload->>'family_name', 'guest');
  else
    raise exception 'INVALID_MODE' using errcode = 'P0001';
  end if;

  -- ---- invoice header (lines + total below) -------------------------------
  v_invnum := public.next_invoice_number(v_org);
  insert into public.invoices (org_id, number, family_id, program_id, description, status, due_date, currency)
  values (v_org, v_invnum, v_family, v_program.id, v_program.name, 'sent', v_due, v_currency)
  returning id into v_invoice;

  perform set_config('app.camp_pricing', 'on', true);

  for v_child in select * from jsonb_array_elements(v_children)
  loop
    -- athlete
    if v_mode = 'parent' then
      select id, dob into v_athlete, v_dob from public.athletes
       where id = nullif(v_child->>'athlete_id', '')::uuid and org_id = v_org and family_id = v_family;
      if v_athlete is null then raise exception 'ATHLETE_NOT_FOUND' using errcode = 'P0002'; end if;
    else
      v_dob := nullif(v_child->>'dob', '')::date;
      if v_dob is null or v_dob >= current_date then raise exception 'INVALID_DOB' using errcode = 'P0001'; end if;
      -- PAY-03: the same child of this family is reused (ALREADY_REGISTERED below).
      v_athlete := public.pe_match_athlete(v_org, v_family, v_child);
      if v_athlete is null then
      insert into public.athletes (org_id, family_id, first_name, last_name, dob, gender, status)
      values (v_org, v_family, btrim(v_child->>'first_name'), btrim(v_child->>'last_name'), v_dob,
              nullif(v_child->>'gender', ''), 'active')
      returning id into v_athlete;
      insert into public.athlete_medical (org_id, athlete_id, allergies, conditions, notes,
                                          emergency_contact_name, emergency_contact_phone)
      values (v_org, v_athlete, nullif(v_child->>'allergies', ''), nullif(v_child->>'conditions', ''),
              nullif(v_child->>'medical_notes', ''),
              nullif(p_payload->'parent'->>'emergency_name', ''), nullif(p_payload->'parent'->>'emergency_phone', ''))
      on conflict (athlete_id) do nothing;
      else
        -- SEC-01b: never overwrite; new medical details -> staff review (admin only).
        perform public.pe_medical_update(v_org, v_athlete, v_child, p_payload->'parent', array[v_program.id]);
      end if;
    end if;
    select btrim(first_name || ' ' || last_name) into v_name from public.athletes where id = v_athlete;

    if exists (select 1 from public.registrations
                where athlete_id = v_athlete and camp_edition_id = v_edition.id and status <> 'cancelled') then
      raise exception 'ALREADY_REGISTERED' using errcode = 'P0001';
    end if;

    -- age group: belongs to the camp, child's age on the first day fits
    select * into v_grp from public.camp_age_groups
     where id = nullif(v_child->>'age_group_id', '')::uuid and program_id = v_program.id and org_id = v_org and is_active;
    if not found then raise exception 'AGE_GROUP_NOT_FOUND' using errcode = 'P0002'; end if;
    if v_dob is not null then
      v_age := extract(year from age(v_edition.starts_on, v_dob))::int;
      if (v_grp.min_age is not null and v_age < v_grp.min_age) or (v_grp.max_age is not null and v_age > v_grp.max_age) then
        raise exception 'AGE_OUT_OF_RANGE' using errcode = 'P0001';
      end if;
    end if;

    -- price option: active, this camp, for every edition or this one
    select * into v_opt from public.camp_price_options
     where id = nullif(v_child->>'price_option_id', '')::uuid and program_id = v_program.id and org_id = v_org
       and is_active and (edition_id is null or edition_id = v_edition.id);
    if not found then raise exception 'PRICE_OPTION_NOT_FOUND' using errcode = 'P0002'; end if;
    if upper(coalesce(v_opt.currency, v_currency)) <> v_currency then
      raise exception 'CURRENCY_MISMATCH' using errcode = 'P0001';
    end if;
    -- price integrity: the quote's list amount is the option's current price
    v_list := round(v_opt.price, v_exp);
    if round(coalesce((v_child->>'list_amount')::numeric, -1), v_exp) <> v_list then
      raise exception 'PRICE_CHANGED' using errcode = 'P0001';
    end if;

    -- days: N distinct dates inside the edition
    select coalesce(array_agg(distinct x::date order by x::date), '{}') into v_days
      from jsonb_array_elements_text(coalesce(v_child->'days', '[]'::jsonb)) x;
    if coalesce(array_length(v_days, 1), 0) <> v_opt.days_count
       or jsonb_array_length(coalesce(v_child->'days', '[]'::jsonb)) <> v_opt.days_count
       or exists (select 1 from unnest(v_days) x where x < v_edition.starts_on or x > v_edition.ends_on) then
      raise exception 'INVALID_DAYS' using errcode = 'P0001';
    end if;

    -- discounts: org, active, scope, validity, nominal bound, promo limits
    v_dsum := 0;
    v_lines := '[]'::jsonb;
    for v_disc in select * from jsonb_array_elements(coalesce(v_child->'discounts', '[]'::jsonb))
    loop
      select * into d from public.discounts
       where id = nullif(v_disc->>'discount_id', '')::uuid and org_id = v_org
       for update;
      if not found or not d.is_active then raise exception 'DISCOUNT_NOT_AVAILABLE' using errcode = 'P0001'; end if;
      if d.rule = 'manual' then raise exception 'DISCOUNT_NOT_AVAILABLE' using errcode = 'P0001'; end if;
      if not (d.scope in ('all', 'camps') or (d.scope = 'program' and d.scope_program_id = v_program.id)) then
        raise exception 'DISCOUNT_NOT_AVAILABLE' using errcode = 'P0001';
      end if;
      if (d.valid_from is not null and now() < d.valid_from) or (d.valid_until is not null and now() > d.valid_until) then
        raise exception 'DISCOUNT_EXPIRED' using errcode = 'P0001';
      end if;
      if d.rule = 'early_bird' and d.early_bird_days_before is not null
         and current_date > v_edition.starts_on - d.early_bird_days_before then
        raise exception 'DISCOUNT_EXPIRED' using errcode = 'P0001';
      end if;
      if d.kind = 'fixed_amount' and d.currency <> v_currency then
        raise exception 'CURRENCY_MISMATCH' using errcode = 'P0001';
      end if;
      if d.rule = 'promo_code' then
        if upper(coalesce(v_disc->>'code', '')) <> d.code then raise exception 'PROMO_INVALID' using errcode = 'P0001'; end if;
        if d.max_redemptions is not null then
          select count(*) into v_used from public.applied_discounts where discount_id = d.id and voided_at is null;
          if v_used >= d.max_redemptions then raise exception 'PROMO_LIMIT_REACHED' using errcode = 'P0001'; end if;
        end if;
        if d.max_redemptions_per_family is not null then
          select count(*) into v_used from public.applied_discounts
           where discount_id = d.id and family_id = v_family and voided_at is null;
          if v_used >= d.max_redemptions_per_family then raise exception 'PROMO_FAMILY_LIMIT' using errcode = 'P0001'; end if;
        end if;
      end if;

      v_nominal := case when d.kind = 'percent' then round(v_list * d.value / 100, v_exp) else least(d.value, v_list) end;
      v_damount := round(coalesce((v_disc->>'amount')::numeric, 0), v_exp);
      if v_damount <= 0 or v_damount > v_nominal then raise exception 'DISCOUNT_AMOUNT_INVALID' using errcode = 'P0001'; end if;
      v_dsum := v_dsum + v_damount;
      if v_dsum > v_list then raise exception 'DISCOUNT_AMOUNT_INVALID' using errcode = 'P0001'; end if;
      v_lines := v_lines || jsonb_build_object('discount_id', d.id, 'name', d.name, 'rule', d.rule, 'code', d.code,
                                               'kind', d.kind, 'value', d.value, 'amount', v_damount);
    end loop;

    insert into public.registrations
      (org_id, athlete_id, program_id, status, registered_by, camp_edition_id, camp_price_option_id, camp_age_group_id,
       camp_days, camp_includes_lunch, invoice_id, price_list_amount, price_discount_amount, price_amount, price_currency,
       price_snapshot)
    values
      (v_org, v_athlete, v_program.id, 'pending', v_by, v_edition.id, v_opt.id, v_grp.id,
       v_days, v_opt.includes_lunch, v_invoice, v_list, v_dsum, v_list - v_dsum, v_currency,
       jsonb_build_object(
         'program', v_program.name, 'edition_id', v_edition.id, 'edition_name', v_edition.name,
         'starts_on', v_edition.starts_on, 'ends_on', v_edition.ends_on,
         'option_id', v_opt.id, 'option_label', v_opt.label, 'days_count', v_opt.days_count,
         'includes_lunch', v_opt.includes_lunch, 'age_group', v_grp.label, 'days', to_jsonb(v_days),
         'currency', v_currency, 'list_amount', v_list, 'discount_amount', v_dsum, 'amount', v_list - v_dsum,
         'discounts', v_lines, 'priced_at', now()))
    returning id into v_reg;

    v_desc := v_program.name || ' — ' || v_opt.label || ' — ' || v_name;
    insert into public.invoice_items (org_id, invoice_id, description, quantity, unit_price_chf, amount_chf)
    values (v_org, v_invoice, left(v_desc, 500), 1, v_list, v_list);
    v_total := v_total + v_list;

    for v_disc in select * from jsonb_array_elements(v_lines)
    loop
      v_damount := (v_disc->>'amount')::numeric;
      insert into public.invoice_items (org_id, invoice_id, description, quantity, unit_price_chf, amount_chf)
      values (v_org, v_invoice, left((v_disc->>'name') || ' — ' || v_name, 500), 1, -v_damount, -v_damount)
      returning id into v_item;
      insert into public.applied_discounts
        (org_id, discount_id, registration_id, invoice_id, invoice_item_id, source, source_id, family_id, athlete_id,
         rule, name, code, kind, value, amount, currency, created_by)
      values
        (v_org, (v_disc->>'discount_id')::uuid, v_reg, v_invoice, v_item, 'registration', v_reg, v_family, v_athlete,
         v_disc->>'rule', v_disc->>'name', nullif(v_disc->>'code', ''), v_disc->>'kind', (v_disc->>'value')::numeric,
         v_damount, v_currency, v_by);
      v_total := v_total - v_damount;
    end loop;

    v_reg_ids := v_reg_ids || v_reg;
    v_ath_ids := v_ath_ids || v_athlete;
  end loop;

  perform set_config('app.camp_pricing', 'off', true);

  update public.invoices set total_chf = v_total, registration_id = case when array_length(v_reg_ids, 1) = 1 then v_reg_ids[1] end
   where id = v_invoice;

  -- consent acceptances (latest active version per key) × each athlete
  if jsonb_typeof(p_payload->'consents') = 'array' then
    for v_consent in select jsonb_array_elements_text(p_payload->'consents')
    loop
      select id, version into v_form from public.consent_forms
       where org_id = v_org and key = v_consent and is_active order by version desc limit 1;
      if found then
        for v_athlete in select unnest(v_ath_ids)
        loop
          insert into public.consent_acceptances
            (org_id, athlete_id, consent_form_id, accepted_version, status, program_id, ip_address, accepted_by)
          values (v_org, v_athlete, v_form.id, v_form.version, 'accepted', v_program.id, v_ip, v_by);
        end loop;
      end if;
    end loop;
  end if;

  if v_mode = 'public' and not exists (
    select 1 from public.invitations where org_id = v_org and email = v_email and status = 'pending') then
    insert into public.invitations (org_id, email, role, family_id, status, expires_at)
    values (v_org, v_email, 'parent', v_family, 'pending', now() + interval '30 days');
  end if;

  return jsonb_build_object(
    'family_id', v_family, 'invoice_id', v_invoice, 'invoice_number', v_invnum,
    'total', (select total_chf from public.invoices where id = v_invoice), 'currency', v_currency,
    'registration_ids', to_jsonb(v_reg_ids), 'athlete_ids', to_jsonb(v_ath_ids));
end;
$function$;

-- ---------------------------------------------------------------------------
-- 4) register_camp_basket (production body + SEC-01 / PAY-03); grants unchanged
--    (service_role only since 20250420101200)
-- ---------------------------------------------------------------------------
create or replace function public.register_camp_basket(p_payload jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_org       uuid := nullif(p_payload->>'org_id', '')::uuid;
  v_mode      text := coalesce(p_payload->>'mode', 'public');
  v_lines     jsonb := coalesce(p_payload->'lines', '[]'::jsonb);
  v_children  jsonb := coalesce(p_payload->'children', '[]'::jsonb);
  v_errors    jsonb := '[]'::jsonb;
  v_by        uuid := nullif(p_payload->>'registered_by', '')::uuid;
  v_currency  text;
  v_exp       int;
  v_family    uuid;
  v_email     citext;
  v_ip        inet;
  v_vpc       boolean;
  v_due       date := (now() + interval '14 days')::date;
  l           jsonb;
  c           jsonb;
  v_disc      jsonb;
  v_key       text;
  v_ref       text;
  v_code      text;
  v_prog      public.programs%rowtype;
  v_ed        public.camp_editions%rowtype;
  v_opt       public.camp_price_options%rowtype;
  v_grp       public.camp_age_groups%rowtype;
  d           public.discounts%rowtype;
  v_athletes  jsonb := '{}'::jsonb;   -- child ref -> athlete id (parent/admin: verified; public: created)
  v_dobs      jsonb := '{}'::jsonb;   -- child ref -> dob
  v_seen      jsonb := '{}'::jsonb;   -- "<ref>|<edition>" -> true
  v_keys      jsonb := '{}'::jsonb;
  v_promo     jsonb := '{}'::jsonb;   -- discount id -> uses inside this basket
  v_athlete   uuid;
  v_dob       date;
  v_age       int;
  v_list      numeric;
  v_nominal   numeric;
  v_damount   numeric;
  v_dsum      numeric;
  v_days      date[];
  v_used      int;
  v_pos       int;
  v_cap       record;
  v_invoice   uuid;
  v_invnum    text;
  v_item      uuid;
  v_reg       uuid;
  v_total     numeric := 0;
  v_name      text;
  v_desc      text;
  v_dlines    jsonb;
  v_out       jsonb := '[]'::jsonb;
  v_progs     uuid[];
  v_consent   text;
  v_form      record;
  v_pair      record;
  v_ath_ids   uuid[] := '{}';
  n           int;
begin
  if not public.is_service_caller() then
    raise exception 'NOT_AUTHORIZED' using errcode = '42501';
  end if;
  if v_org is null or not exists (select 1 from public.organizations where id = v_org) then
    raise exception 'ORG_NOT_FOUND' using errcode = 'P0002';
  end if;
  if v_mode not in ('public', 'parent', 'admin') then raise exception 'INVALID_MODE' using errcode = 'P0001'; end if;
  if jsonb_typeof(v_lines) <> 'array' or jsonb_array_length(v_lines) < 1 then raise exception 'NO_LINES' using errcode = 'P0001'; end if;
  if jsonb_array_length(v_lines) > 40 then raise exception 'TOO_MANY_LINES' using errcode = 'P0001'; end if;
  if jsonb_typeof(v_children) <> 'array' or jsonb_array_length(v_children) < 1 then raise exception 'NO_CHILDREN' using errcode = 'P0001'; end if;
  if jsonb_array_length(v_children) > 10 then raise exception 'TOO_MANY_CHILDREN' using errcode = 'P0001'; end if;
  begin v_ip := nullif(p_payload->>'ip', '')::inet; exception when others then v_ip := null; end;

  -- ---- family + children (verified, nothing written yet) -------------------
  if v_mode in ('parent', 'admin') then
    select id into v_family from public.families where id = nullif(p_payload->>'family_id', '')::uuid and org_id = v_org;
    if v_family is null then raise exception 'FAMILY_NOT_FOUND' using errcode = 'P0002'; end if;
    for c in select * from jsonb_array_elements(v_children) loop
      v_ref := nullif(c->>'ref', '');
      select id, dob into v_athlete, v_dob from public.athletes
       where id = nullif(c->>'athlete_id', '')::uuid and org_id = v_org and family_id = v_family;
      if v_ref is null or v_athlete is null then raise exception 'ATHLETE_NOT_FOUND' using errcode = 'P0002'; end if;
      v_athletes := v_athletes || jsonb_build_object(v_ref, v_athlete);
      v_dobs := v_dobs || jsonb_build_object(v_ref, v_dob);
    end loop;
  else
    v_email := nullif(btrim(p_payload->'parent'->>'email'), '');
    if v_email is null then raise exception 'EMAIL_REQUIRED' using errcode = 'P0001'; end if;
    v_vpc := public.org_requires_vpc(v_org);
    for c in select * from jsonb_array_elements(v_children) loop
      v_ref := nullif(c->>'ref', '');
      begin v_dob := nullif(c->>'dob', '')::date; exception when others then v_dob := null; end;
      if v_ref is null or v_dob is null or v_dob >= current_date
         or length(btrim(coalesce(c->>'first_name', ''))) < 1 or length(btrim(coalesce(c->>'last_name', ''))) < 1 then
        raise exception 'INVALID_CHILD' using errcode = 'P0001';
      end if;
      if v_vpc and v_dob > (current_date - interval '13 years') then raise exception 'VPC_REQUIRED' using errcode = 'P0001'; end if;
      v_dobs := v_dobs || jsonb_build_object(v_ref, v_dob);
    end loop;
    -- SEC-01: a family with a sign-in -> SIGN_IN_REQUIRED; an unclaimed family is
    -- reused without touching its contact fields; a new one is a guest. (Any
    -- later error rolls this back with the rest of the basket.)
    v_family := public.pe_public_family(v_org, p_payload->'parent', p_payload->>'family_name', 'guest');
    -- PAY-03: a child already in this family is reused, so the line checks below
    -- (ALREADY_REGISTERED, multi-week position) see its registrations.
    for c in select * from jsonb_array_elements(v_children) loop
      v_athlete := public.pe_match_athlete(v_org, v_family, c);
      if v_athlete is not null then
        v_athletes := v_athletes || jsonb_build_object(c->>'ref', v_athlete);
      end if;
    end loop;
  end if;

  -- ---- lock every edition of the basket (capacity), in a stable order ------
  perform 1 from public.camp_editions
   where org_id = v_org
     and id in (select nullif(x->>'edition_id', '')::uuid from jsonb_array_elements(v_lines) x)
   order by id
   for update;

  -- ---- validate every line ---------------------------------------------------
  for l in select * from jsonb_array_elements(v_lines) loop
    v_key := nullif(l->>'key', '');
    v_ref := nullif(l->>'child_ref', '');
    v_code := null;
    if v_key is null or length(v_key) > 40 or v_keys ? v_key then
      raise exception 'INVALID_LINE_KEY' using errcode = 'P0001';
    end if;
    v_keys := v_keys || jsonb_build_object(v_key, true);

    <<check>>
    begin
      select * into v_prog from public.programs where id = nullif(l->>'program_id', '')::uuid and org_id = v_org;
      if not found or v_prog.kind <> 'camp' then v_code := 'PROGRAM_NOT_FOUND'; exit check; end if;
      if v_prog.status <> 'published' or (v_mode = 'public' and not v_prog.is_public) then v_code := 'PROGRAM_NOT_OPEN'; exit check; end if;
      if v_currency is null then
        v_currency := upper(coalesce(v_prog.currency, public.org_currency(v_org)));
        v_exp := public.currency_exponent(v_currency);
      elsif upper(coalesce(v_prog.currency, public.org_currency(v_org))) <> v_currency then
        v_code := 'CURRENCY_MISMATCH'; exit check;
      end if;

      select * into v_ed from public.camp_editions
       where id = nullif(l->>'edition_id', '')::uuid and program_id = v_prog.id and org_id = v_org;
      if not found then v_code := 'EDITION_NOT_FOUND'; exit check; end if;
      if v_ed.status <> 'published' then v_code := 'EDITION_NOT_OPEN'; exit check; end if;
      if v_mode <> 'admin' and (
           (v_ed.registration_opens_at is not null and now() < v_ed.registration_opens_at)
           or (v_ed.registration_closes_at is not null and now() >= v_ed.registration_closes_at)
           or (v_ed.registration_closes_at is null and current_date > v_ed.starts_on)) then
        v_code := 'REGISTRATION_CLOSED'; exit check;
      end if;

      if v_ref is null or not (v_dobs ? v_ref) then v_code := 'CHILD_NOT_FOUND'; exit check; end if;
      if v_seen ? (v_ref || '|' || v_ed.id) then v_code := 'DUPLICATE_LINE'; exit check; end if;
      v_seen := v_seen || jsonb_build_object(v_ref || '|' || v_ed.id, true);
      v_athlete := nullif(v_athletes->>v_ref, '')::uuid;
      v_dob := nullif(v_dobs->>v_ref, '')::date;
      if v_athlete is not null and exists (
           select 1 from public.registrations where athlete_id = v_athlete and camp_edition_id = v_ed.id and status <> 'cancelled') then
        v_code := 'ALREADY_REGISTERED'; exit check;
      end if;

      select * into v_grp from public.camp_age_groups
       where id = nullif(l->>'age_group_id', '')::uuid and program_id = v_prog.id and org_id = v_org and is_active;
      if not found then v_code := 'AGE_GROUP_NOT_FOUND'; exit check; end if;
      if v_dob is not null then
        v_age := extract(year from age(v_ed.starts_on, v_dob))::int;
        if (v_grp.min_age is not null and v_age < v_grp.min_age) or (v_grp.max_age is not null and v_age > v_grp.max_age) then
          v_code := 'AGE_OUT_OF_RANGE'; exit check;
        end if;
      end if;

      select * into v_opt from public.camp_price_options
       where id = nullif(l->>'price_option_id', '')::uuid and program_id = v_prog.id and org_id = v_org
         and is_active and (edition_id is null or edition_id = v_ed.id);
      if not found then v_code := 'PRICE_OPTION_NOT_FOUND'; exit check; end if;
      if upper(coalesce(v_opt.currency, v_currency)) <> v_currency then v_code := 'CURRENCY_MISMATCH'; exit check; end if;
      v_list := round(v_opt.price, v_exp);
      if round(coalesce((l->>'list_amount')::numeric, -1), v_exp) <> v_list then v_code := 'PRICE_CHANGED'; exit check; end if;

      select coalesce(array_agg(distinct x::date order by x::date), '{}') into v_days
        from jsonb_array_elements_text(coalesce(l->'days', '[]'::jsonb)) x;
      if coalesce(array_length(v_days, 1), 0) <> v_opt.days_count
         or jsonb_array_length(coalesce(l->'days', '[]'::jsonb)) <> v_opt.days_count
         or exists (select 1 from unnest(v_days) x where x < v_ed.starts_on or x > v_ed.ends_on) then
        v_code := 'INVALID_DAYS'; exit check;
      end if;

      -- week position of this line for its child (multi-week rule)
      select count(*) into v_pos
        from jsonb_array_elements(v_lines) x
        join public.camp_editions e2 on e2.id = nullif(x->>'edition_id', '')::uuid and e2.org_id = v_org
       where x->>'child_ref' = v_ref
         and public.camp_season_year_of(e2.starts_on) is not null
         and extract(year from e2.starts_on) = extract(year from v_ed.starts_on)
         and (e2.starts_on < v_ed.starts_on
              or (e2.starts_on = v_ed.starts_on and (x->>'key') collate "C" < v_key collate "C"));
      if v_athlete is not null then
        select v_pos + count(*) into v_pos
          from public.registrations r join public.camp_editions e3 on e3.id = r.camp_edition_id
         where r.athlete_id = v_athlete and r.org_id = v_org and r.status in ('pending', 'confirmed', 'completed')
           and extract(year from e3.starts_on) = extract(year from v_ed.starts_on);
      end if;
      v_pos := v_pos + 1;

      v_dsum := 0;
      for v_disc in select * from jsonb_array_elements(coalesce(l->'discounts', '[]'::jsonb)) loop
        select * into d from public.discounts where id = nullif(v_disc->>'discount_id', '')::uuid and org_id = v_org for update;
        if not found or not d.is_active or d.rule = 'manual' then v_code := 'DISCOUNT_NOT_AVAILABLE'; exit check; end if;
        if not (d.scope in ('all', 'camps') or (d.scope = 'program' and d.scope_program_id = v_prog.id)) then
          v_code := 'DISCOUNT_NOT_AVAILABLE'; exit check;
        end if;
        if (d.valid_from is not null and now() < d.valid_from) or (d.valid_until is not null and now() > d.valid_until) then
          v_code := 'DISCOUNT_EXPIRED'; exit check;
        end if;
        if d.rule = 'early_bird' and d.early_bird_days_before is not null
           and current_date > v_ed.starts_on - d.early_bird_days_before then
          v_code := 'DISCOUNT_EXPIRED'; exit check;
        end if;
        if d.rule = 'multi_week' and v_pos < coalesce(d.multi_week_min_position, 2) then
          v_code := 'DISCOUNT_NOT_AVAILABLE'; exit check;
        end if;
        if d.kind = 'fixed_amount' and d.currency <> v_currency then v_code := 'CURRENCY_MISMATCH'; exit check; end if;
        if d.rule = 'promo_code' then
          if upper(coalesce(v_disc->>'code', '')) <> d.code then v_code := 'PROMO_INVALID'; exit check; end if;
          if d.max_redemptions is not null then
            select count(*) into v_used from public.applied_discounts where discount_id = d.id and voided_at is null;
            if v_used + coalesce((v_promo->>(d.id::text))::int, 0) >= d.max_redemptions then v_code := 'PROMO_LIMIT_REACHED'; exit check; end if;
          end if;
          if d.max_redemptions_per_family is not null and v_family is not null then
            select count(*) into v_used from public.applied_discounts
             where discount_id = d.id and family_id = v_family and voided_at is null;
            if v_used + coalesce((v_promo->>(d.id::text))::int, 0) >= d.max_redemptions_per_family then v_code := 'PROMO_FAMILY_LIMIT'; exit check; end if;
          end if;
          v_promo := v_promo || jsonb_build_object(d.id::text, coalesce((v_promo->>(d.id::text))::int, 0) + 1);
        end if;
        v_nominal := case when d.kind = 'percent' then round(v_list * d.value / 100, v_exp) else least(d.value, v_list) end;
        v_damount := round(coalesce((v_disc->>'amount')::numeric, 0), v_exp);
        if v_damount <= 0 or v_damount > v_nominal then v_code := 'DISCOUNT_AMOUNT_INVALID'; exit check; end if;
        v_dsum := v_dsum + v_damount;
        if v_dsum > v_list then v_code := 'DISCOUNT_AMOUNT_INVALID'; exit check; end if;
      end loop;
    end;

    if v_code is not null then
      v_errors := v_errors || jsonb_build_object('key', v_key, 'code', v_code);
    end if;
  end loop;

  -- ---- capacity: every line of a full edition is reported --------------------
  for v_cap in
    select e.id, e.capacity,
           (select count(*) from public.registrations r where r.camp_edition_id = e.id and r.status in ('pending', 'confirmed')) as taken,
           (select count(*) from jsonb_array_elements(v_lines) x where nullif(x->>'edition_id', '')::uuid = e.id) as wanted
      from public.camp_editions e
     where e.org_id = v_org and e.capacity is not null
       and e.id in (select nullif(x->>'edition_id', '')::uuid from jsonb_array_elements(v_lines) x)
  loop
    if v_cap.taken + v_cap.wanted > v_cap.capacity then
      for l in select * from jsonb_array_elements(v_lines) x where nullif(x->>'edition_id', '')::uuid = v_cap.id loop
        if not exists (select 1 from jsonb_array_elements(v_errors) z where z->>'key' = l->>'key') then
          v_errors := v_errors || jsonb_build_object('key', l->>'key', 'code', 'EDITION_FULL');
        end if;
      end loop;
    end if;
  end loop;

  if jsonb_array_length(v_errors) > 0 then
    raise exception 'BASKET_INVALID' using errcode = 'P0001', detail = v_errors::text;
  end if;

  -- ---- writes ------------------------------------------------------------------
  if v_mode = 'public' then
    -- family resolved above (pe_public_family); one athlete per NEW child of the
    -- basket (only children that have a line; reused children keep their record)
    for c in select * from jsonb_array_elements(v_children) loop
      continue when not exists (select 1 from jsonb_array_elements(v_lines) x where x->>'child_ref' = c->>'ref');
      if v_athletes ? (c->>'ref') then
        -- SEC-01b: reused child -> never overwrite; new medical details -> staff review (admin only).
        perform public.pe_medical_update(v_org, (v_athletes->>(c->>'ref'))::uuid, c, p_payload->'parent',
          array(select nullif(x->>'program_id', '')::uuid from jsonb_array_elements(v_lines) x where x->>'child_ref' = c->>'ref'));
        continue;
      end if;
      insert into public.athletes (org_id, family_id, first_name, last_name, dob, gender, status)
      values (v_org, v_family, btrim(c->>'first_name'), btrim(c->>'last_name'), (c->>'dob')::date,
              nullif(c->>'gender', ''), 'active')
      returning id into v_athlete;
      insert into public.athlete_medical (org_id, athlete_id, allergies, conditions, notes,
                                          emergency_contact_name, emergency_contact_phone)
      values (v_org, v_athlete, nullif(c->>'allergies', ''), nullif(c->>'conditions', ''), nullif(c->>'medical_notes', ''),
              nullif(p_payload->'parent'->>'emergency_name', ''), nullif(p_payload->'parent'->>'emergency_phone', ''))
      on conflict (athlete_id) do nothing;
      v_athletes := v_athletes || jsonb_build_object(c->>'ref', v_athlete);
    end loop;
  end if;

  select array_agg(distinct nullif(x->>'program_id', '')::uuid) into v_progs from jsonb_array_elements(v_lines) x;
  v_invnum := public.next_invoice_number(v_org);
  insert into public.invoices (org_id, number, family_id, program_id, description, status, due_date, currency)
  values (v_org, v_invnum, v_family, case when array_length(v_progs, 1) = 1 then v_progs[1] end,
          left((select string_agg(name, ' · ' order by name) from public.programs where id = any(v_progs)), 500),
          'sent', v_due, v_currency)
  returning id into v_invoice;

  perform set_config('app.camp_pricing', 'on', true);

  for l in
    select x.value from jsonb_array_elements(v_lines) with ordinality as x(value, i)
    order by x.i
  loop
    v_ref := l->>'child_ref';
    v_athlete := (v_athletes->>v_ref)::uuid;
    select * into v_prog from public.programs where id = (l->>'program_id')::uuid;
    select * into v_ed from public.camp_editions where id = (l->>'edition_id')::uuid;
    select * into v_opt from public.camp_price_options where id = (l->>'price_option_id')::uuid;
    select * into v_grp from public.camp_age_groups where id = (l->>'age_group_id')::uuid;
    select btrim(first_name || ' ' || last_name) into v_name from public.athletes where id = v_athlete;
    select coalesce(array_agg(distinct x::date order by x::date), '{}') into v_days
      from jsonb_array_elements_text(coalesce(l->'days', '[]'::jsonb)) x;
    v_list := round(v_opt.price, v_exp);

    v_dsum := 0;
    v_dlines := '[]'::jsonb;
    for v_disc in select * from jsonb_array_elements(coalesce(l->'discounts', '[]'::jsonb)) loop
      select * into d from public.discounts where id = (v_disc->>'discount_id')::uuid;
      v_damount := round((v_disc->>'amount')::numeric, v_exp);
      v_dsum := v_dsum + v_damount;
      v_dlines := v_dlines || jsonb_build_object('discount_id', d.id, 'name', d.name, 'rule', d.rule, 'code', d.code,
                                                 'kind', d.kind, 'value', d.value, 'amount', v_damount);
    end loop;

    insert into public.registrations
      (org_id, athlete_id, program_id, status, registered_by, camp_edition_id, camp_price_option_id, camp_age_group_id,
       camp_days, camp_includes_lunch, invoice_id, price_list_amount, price_discount_amount, price_amount, price_currency,
       price_snapshot)
    values
      (v_org, v_athlete, v_prog.id, 'pending', v_by, v_ed.id, v_opt.id, v_grp.id,
       v_days, v_opt.includes_lunch, v_invoice, v_list, v_dsum, v_list - v_dsum, v_currency,
       jsonb_build_object(
         'program', v_prog.name, 'edition_id', v_ed.id, 'edition_name', v_ed.name,
         'starts_on', v_ed.starts_on, 'ends_on', v_ed.ends_on,
         'option_id', v_opt.id, 'option_label', v_opt.label, 'days_count', v_opt.days_count,
         'includes_lunch', v_opt.includes_lunch, 'age_group', v_grp.label, 'days', to_jsonb(v_days),
         'currency', v_currency, 'list_amount', v_list, 'discount_amount', v_dsum, 'amount', v_list - v_dsum,
         'discounts', v_dlines, 'basket', true, 'line_key', l->>'key', 'priced_at', now()))
    returning id into v_reg;

    v_desc := v_prog.name || ' — ' || coalesce(nullif(v_ed.name, ''), v_ed.starts_on::text || ' – ' || v_ed.ends_on::text)
              || ' — ' || v_opt.label || ' — ' || coalesce(v_name, '');
    insert into public.invoice_items (org_id, invoice_id, description, quantity, unit_price_chf, amount_chf)
    values (v_org, v_invoice, left(v_desc, 500), 1, v_list, v_list);
    v_total := v_total + v_list;

    for v_disc in select * from jsonb_array_elements(v_dlines) loop
      v_damount := (v_disc->>'amount')::numeric;
      insert into public.invoice_items (org_id, invoice_id, description, quantity, unit_price_chf, amount_chf)
      values (v_org, v_invoice, left((v_disc->>'name') || ' — ' || coalesce(v_name, ''), 500), 1, -v_damount, -v_damount)
      returning id into v_item;
      insert into public.applied_discounts
        (org_id, discount_id, registration_id, invoice_id, invoice_item_id, source, source_id, family_id, athlete_id,
         rule, name, code, kind, value, amount, currency, created_by)
      values
        (v_org, (v_disc->>'discount_id')::uuid, v_reg, v_invoice, v_item, 'registration', v_reg, v_family, v_athlete,
         v_disc->>'rule', v_disc->>'name', nullif(v_disc->>'code', ''), v_disc->>'kind', (v_disc->>'value')::numeric,
         v_damount, v_currency, v_by);
      v_total := v_total - v_damount;
    end loop;

    v_out := v_out || jsonb_build_object('key', l->>'key', 'registration_id', v_reg, 'athlete_id', v_athlete,
                                         'program_id', v_prog.id, 'edition_id', v_ed.id, 'amount', v_list - v_dsum);
    if not (v_athlete = any(v_ath_ids)) then v_ath_ids := v_ath_ids || v_athlete; end if;
  end loop;

  perform set_config('app.camp_pricing', 'off', true);

  select count(*) into n from jsonb_array_elements(v_out);
  update public.invoices set total_chf = v_total,
         registration_id = case when n = 1 then (v_out->0->>'registration_id')::uuid end
   where id = v_invoice;

  -- consents: latest active version per key, per child and camp booked
  if jsonb_typeof(p_payload->'consents') = 'array' then
    for v_consent in select jsonb_array_elements_text(p_payload->'consents') loop
      select id, version into v_form from public.consent_forms
       where org_id = v_org and key = v_consent and is_active order by version desc limit 1;
      if found then
        for v_pair in select distinct (o->>'athlete_id')::uuid as athlete_id, (o->>'program_id')::uuid as program_id
                        from jsonb_array_elements(v_out) o loop
          insert into public.consent_acceptances
            (org_id, athlete_id, consent_form_id, accepted_version, status, program_id, ip_address, accepted_by)
          values (v_org, v_pair.athlete_id, v_form.id, v_form.version, 'accepted', v_pair.program_id, v_ip, v_by);
        end loop;
      end if;
    end loop;
  end if;

  if v_mode = 'public' and not exists (
    select 1 from public.invitations where org_id = v_org and email = v_email and status = 'pending') then
    insert into public.invitations (org_id, email, role, family_id, status, expires_at)
    values (v_org, v_email, 'parent', v_family, 'pending', now() + interval '30 days');
  end if;

  insert into public.audit_logs (org_id, actor_id, action, target_table, target_id, new_data)
  values (v_org, v_by, 'camp.basket_checkout', 'invoices', v_invoice,
          jsonb_build_object('mode', v_mode, 'lines', n, 'total', v_total, 'currency', v_currency, 'family_id', v_family));

  return jsonb_build_object(
    'family_id', v_family, 'invoice_id', v_invoice, 'invoice_number', v_invnum,
    'total', (select total_chf from public.invoices where id = v_invoice), 'currency', v_currency,
    'lines', v_out, 'athletes', v_athletes, 'athlete_ids', to_jsonb(v_ath_ids));
end;
$function$;

-- create or replace keeps existing ACLs; re-assert the service-only grants.
revoke all on function public.register_camp(jsonb) from public, anon, authenticated;
revoke all on function public.register_camp_basket(jsonb) from public, anon, authenticated;
do $$
begin
  if exists (select 1 from pg_roles where rolname = 'service_role') then
    grant execute on function public.register_camp(jsonb) to service_role;
    grant execute on function public.register_camp_basket(jsonb) to service_role;
  end if;
end $$;

-- ---------------------------------------------------------------------------
-- 5) SEC-02: anon EXECUTE removed where it is certainly never needed
-- ---------------------------------------------------------------------------
-- Admin-only RPC (present in production, created outside this repo): it
-- refuses callers without an admin session anyway.
do $$
begin
  if to_regprocedure('public.billing_entity_set_online_payments(uuid,boolean)') is not null then
    revoke execute on function public.billing_entity_set_online_payments(uuid, boolean) from public, anon;
  end if;
end $$;

-- SECURITY DEFINER trigger functions: never callable as RPCs ("trigger
-- functions can only be called as triggers") and EXECUTE is not checked when
-- a trigger fires, so anon / PUBLIC EXECUTE is pure exposure. Owners, the
-- service role and explicit grants to authenticated are left as they are.
do $$
declare r record;
begin
  for r in
    select p.oid::regprocedure as sig
      from pg_proc p join pg_namespace n on n.oid = p.pronamespace
     where n.nspname = 'public' and p.prosecdef and p.prorettype = 'trigger'::regtype
  loop
    execute format('revoke execute on function %s from public, anon', r.sig);
  end loop;
end $$;
