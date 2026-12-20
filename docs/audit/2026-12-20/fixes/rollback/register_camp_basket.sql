-- Rollback: production definition of public.register_camp_basket(jsonb) captured 2026-12-20 via pg_get_functiondef (code only).
-- Restores the pre-20250420107900 body. Grants are restored in rollback/grants.sql.
CREATE OR REPLACE FUNCTION public.register_camp_basket(p_payload jsonb)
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
    select id into v_family from public.families where org_id = v_org and contact_email = v_email limit 1;
    if v_family is null then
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
    -- one athlete per child of the basket (only children that have a line)
    for c in select * from jsonb_array_elements(v_children) loop
      continue when not exists (select 1 from jsonb_array_elements(v_lines) x where x->>'child_ref' = c->>'ref');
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
$function$

;
