-- Rollback: production definition of public.register_camp(jsonb) captured 2026-12-20 via pg_get_functiondef (code only).
-- Restores the pre-20250420107900 body. Grants are restored in rollback/grants.sql.
CREATE OR REPLACE FUNCTION public.register_camp(p_payload jsonb)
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
    select id into v_family from public.families where org_id = v_org and contact_email = v_email limit 1;
    if v_family is null then
      -- A family first seen on a public camp page is a guest (non-member).
      insert into public.families (org_id, name, address, phone, contact_name, contact_email, membership_status)
      values (v_org,
              coalesce(nullif(p_payload->>'family_name', ''), (p_payload->'parent'->>'name') || ' family'),
              nullif(p_payload->'parent'->>'address', ''), nullif(p_payload->'parent'->>'phone', ''),
              nullif(p_payload->'parent'->>'name', ''), v_email, 'guest')
      returning id into v_family;
    else
      update public.families set
        phone        = coalesce(nullif(p_payload->'parent'->>'phone', ''), phone),
        address      = coalesce(nullif(p_payload->'parent'->>'address', ''), address),
        contact_name = coalesce(nullif(p_payload->'parent'->>'name', ''), contact_name)
      where id = v_family;
    end if;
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
$function$

;
