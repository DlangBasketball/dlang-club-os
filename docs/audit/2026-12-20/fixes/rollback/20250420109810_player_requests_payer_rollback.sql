-- ROLLBACK of supabase/migrations/20250420109810_player_requests_payer.sql (player portal, stream A).
-- Transaction-free on purpose: run statement by statement (psql -f) or wrap it
-- yourself. Order: 109820 rollback, then 109810, then 109800.
-- Restored bodies are the exact definitions before this migration
-- (pg_get_functiondef of a database built from the migrations up to 109799).

-- 1) Invariant triggers (minor never the payer).
drop trigger if exists trg_invoices_no_minor_payer on public.invoices;
drop trigger if exists trg_training_bookings_no_minor_payer on public.training_bookings;

-- 2) Previous guardian_consent_accept / gc_registrations_payer.
--    NOTE: this brings back the old routing where a player's own (relation
--    'self') request is invoiced to the player. Only roll back with the
--    player portal switched off everywhere.

CREATE OR REPLACE FUNCTION public.gc_registrations_payer()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_payer uuid;
begin
  if new.guardian_consent_status = 'accepted' and new.invoice_id is not null and old.invoice_id is null
     and new.registered_by is not null
     and exists (select 1 from public.participant_bookers pb
                  where pb.athlete_id = new.athlete_id and pb.profile_id = new.registered_by and pb.org_id = new.org_id) then
    v_payer := public.gc_booker_payer(new.org_id, new.registered_by);
    update public.invoices
       set payer_id = v_payer, payer_kind = 'other', payer_profile_id = new.registered_by,
           payer_name = left((select full_name from public.profiles where id = new.registered_by), 140)
     where id = new.invoice_id and org_id = new.org_id and payer_profile_id is null;
  end if;
  return null;
end $function$;

CREATE OR REPLACE FUNCTION public.guardian_consent_accept(p_token_hash text, p_payload jsonb DEFAULT '{}'::jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_me    uuid := auth.uid();
  r       public.guardian_consent_requests%rowtype;
  a       public.athletes%rowtype;
  v_keys  text[];
  v_gfam  uuid;
  v_hold  uuid;
  f       jsonb;
  g       public.registrations%rowtype;
  v_prog  public.programs%rowtype;
  v_ed    public.camp_editions%rowtype;
  v_band  text;
  v_age   int;
  v_inv   uuid;
  v_invnum text;
  v_desc  text;
  v_payer uuid;
  v_bname text;
  v_first_program uuid;
  b       record;
begin
  if v_me is null then raise exception 'NOT_AUTHENTICATED' using errcode = '42501'; end if;
  if p_token_hash is null or p_token_hash !~ '^[0-9a-f]{64}$' then raise exception 'NOT_FOUND' using errcode = 'P0002'; end if;
  select * into r from public.guardian_consent_requests where token_hash = p_token_hash for update;
  if not found then raise exception 'NOT_FOUND' using errcode = 'P0002'; end if;
  perform public.gc_expire_due(r.id);
  select * into r from public.guardian_consent_requests where id = r.id;

  if r.status = 'accepted' and r.accepted_by = v_me then
    return jsonb_build_object('ok', true, 'replayed', true, 'status', 'accepted', 'org_id', r.org_id, 'request_id', r.id,
                              'club_slug', (select slug from public.organizations where id = r.org_id),
                              'is_current_org', (select org_id from public.profiles where id = v_me) = r.org_id,
                              'items', public.gc_items(r));
  end if;
  if r.status = 'expired' then raise exception 'EXPIRED' using errcode = 'P0001'; end if;
  if r.status <> 'pending' then raise exception 'CONSENT_NOT_PENDING' using errcode = 'P0001'; end if;
  if v_me = r.booker_profile_id then raise exception 'BOOKER_CANNOT_CONSENT' using errcode = '42501'; end if;

  select * into a from public.athletes where id = r.athlete_id and org_id = r.org_id;
  if not found then raise exception 'NOT_FOUND' using errcode = 'P0002'; end if;
  if r.existing_child then
    if not exists (select 1 from public.family_members fm where fm.family_id = a.family_id and fm.profile_id = v_me) then
      raise exception 'NOT_GUARDIAN' using errcode = '42501';
    end if;
  elsif public.gc_auth_email() is distinct from r.guardian_email then
    raise exception 'EMAIL_MISMATCH' using errcode = '42501';
  end if;

  select coalesce(array_agg(distinct k), '{}') into v_keys
    from jsonb_array_elements_text(coalesce(p_payload->'accepted_keys', '[]'::jsonb)) k;
  if exists (select 1 from jsonb_array_elements(r.consent_forms) f2
              where (f2->>'required')::boolean and not ((f2->>'key') = any(v_keys))) then
    raise exception 'CONSENT_REQUIRED' using errcode = 'P0001';
  end if;

  -- The guardian becomes the child's guardian (never the booker).
  if not r.existing_child then
    v_hold := a.family_id;
    select fm.family_id into v_gfam
      from public.family_members fm join public.families fa on fa.id = fm.family_id
     where fm.profile_id = v_me and fa.org_id = r.org_id and fa.id <> v_hold and coalesce(fa.status, 'active') = 'active'
     order by fm.is_primary desc, fm.created_at limit 1;
    if v_gfam is not null then
      -- Already a family in this club: the child joins it (no second family).
      update public.athletes set family_id = v_gfam where id = a.id;
      if not exists (select 1 from public.athletes where family_id = v_hold)
         and not exists (select 1 from public.family_members where family_id = v_hold)
         and not exists (select 1 from public.invoices where family_id = v_hold) then
        delete from public.families where id = v_hold;
      end if;
    else
      insert into public.family_members (family_id, profile_id, relation, is_primary, can_pay, can_see_medical, receives_emails)
      values (v_hold, v_me, 'guardian', true, true, true, true)
      on conflict (family_id, profile_id) do update set is_primary = true, receives_emails = true;
      update public.families set primary_contact_id = coalesce(primary_contact_id, v_me) where id = v_hold;
    end if;
    update public.profiles set org_id = r.org_id where id = v_me and org_id is null;
    select * into a from public.athletes where id = a.id;
  end if;

  -- Consent forms accepted for this child.
  select program_id into v_first_program from public.registrations where id = any(r.registration_ids) order by created_at limit 1;
  for f in select * from jsonb_array_elements(r.consent_forms) loop
    if (f->>'key') = any(v_keys) then
      insert into public.consent_acceptances (org_id, athlete_id, consent_form_id, accepted_version, status, program_id, accepted_by)
      values (r.org_id, a.id, (f->>'id')::uuid, (f->>'version')::int, 'accepted', v_first_program, v_me);
    end if;
  end loop;
  -- COPPA (US clubs, under 13): verifiable parental consent, e-mail plus method.
  if public.org_requires_vpc(r.org_id) and a.dob > (current_date - interval '13 years') then
    insert into public.parental_consents (org_id, athlete_id, guardian_profile_id, guardian_name, guardian_email, method, status,
                                          verified_at, verified_by, evidence_reference)
    values (r.org_id, a.id, v_me, r.guardian_name, coalesce(public.gc_auth_email(), r.guardian_email), 'email_plus', 'verified',
            now(), v_me, 'guardian_consent_request:' || r.id::text);
  end if;

  -- The held bookings proceed under the existing rules.
  v_payer := public.gc_booker_payer(r.org_id, r.booker_profile_id);
  select full_name into v_bname from public.profiles where id = r.booker_profile_id;
  perform set_config('app.gc_internal', 'on', true);
  perform set_config('app.camp_pricing', 'on', true);
  perform set_config('app.camp_approval', 'on', true);
  for g in select * from public.registrations
            where id = any(r.registration_ids) and org_id = r.org_id and guardian_consent_status = 'awaiting'
              and status = 'pending' for update loop
    select * into v_prog from public.programs where id = g.program_id;
    select * into v_ed from public.camp_editions where id = g.camp_edition_id;
    v_age := public.camp_age_on_start(a.dob, v_ed.starts_on);
    v_band := public.camp_age_band(v_age, v_prog.min_age, v_prog.max_age, v_prog.approval_age_min, v_prog.approval_age_max);
    if v_band = 'approval' then
      -- Camp age approval (existing workflow; admins decide).
      update public.registrations
         set status = 'pending_approval', approval_status = 'pending', approval_request_id = gen_random_uuid(),
             approval_requested_at = now(), approval_age = v_age, guardian_consent_status = 'accepted'
       where id = g.id;
    elsif v_band in ('too_young', 'too_old') then
      update public.registrations
         set status = 'cancelled', cancelled_at = now(), cancellation_reason = 'AGE_OUT_OF_RANGE', guardian_consent_status = 'accepted'
       where id = g.id;
    elsif coalesce(g.price_amount, 0) > 0 then
      -- Existing reservation rule: 'pending' with an issued camp invoice,
      -- addressed to the booker (payer), until paid in full.
      v_invnum := public.next_invoice_number(r.org_id);
      insert into public.invoices (org_id, number, family_id, athlete_id, program_id, registration_id, description, status,
                                   due_date, currency, total_chf, payer_id, payer_kind, payer_profile_id, payer_name)
      values (r.org_id, v_invnum, a.family_id, a.id, g.program_id, g.id, left(v_prog.name, 500), 'sent',
              public.ca_org_today(r.org_id) + 14, g.price_currency, g.price_amount, v_payer, 'other', r.booker_profile_id,
              left(v_bname, 140))
      returning id into v_inv;
      v_desc := v_prog.name || coalesce(' — ' || (g.price_snapshot->>'option_label'), '') || ' — ' || a.first_name || ' ' || a.last_name;
      insert into public.invoice_items (org_id, invoice_id, description, quantity, unit_price_chf, amount_chf)
      values (r.org_id, v_inv, left(v_desc, 500), 1, g.price_list_amount, g.price_list_amount);
      update public.registrations set invoice_id = v_inv, guardian_consent_status = 'accepted' where id = g.id;
    else
      update public.registrations set status = 'confirmed', guardian_consent_status = 'accepted' where id = g.id;
    end if;
  end loop;
  perform set_config('app.camp_approval', 'off', true);
  perform set_config('app.camp_pricing', 'off', true);
  perform set_config('app.bk_internal', 'on', true);
  for b in select id from public.training_bookings
            where id = any(r.booking_ids) and org_id = r.org_id and guardian_consent_status = 'awaiting' loop
    update public.training_bookings set guardian_consent_status = 'accepted' where id = b.id;
    perform public.bk_enqueue_notifications(b.id, 'requested');
  end loop;
  perform set_config('app.bk_internal', '', true);
  perform set_config('app.gc_internal', '', true);

  update public.guardian_consent_requests
     set status = 'accepted', accepted_by = v_me, accepted_at = now(), accepted_keys = v_keys
   where id = r.id;
  perform public.ca_audit(r.org_id, 'guardian_consent.accepted', 'guardian_consent_requests', r.id,
                          jsonb_build_object('athlete_id', a.id, 'keys', to_jsonb(v_keys), 'existing_child', r.existing_child));
  select * into r from public.guardian_consent_requests where id = r.id;
  return jsonb_build_object('ok', true, 'replayed', false, 'status', 'accepted', 'org_id', r.org_id, 'request_id', r.id,
                            'club_slug', (select slug from public.organizations where id = r.org_id),
                            'is_current_org', (select org_id from public.profiles where id = v_me) = r.org_id,
                            'items', public.gc_items(r));
end $function$;

-- 3) New functions.
drop function if exists public.gc_accept_core(uuid, jsonb, uuid);
drop function if exists public.guardian_consent_accept_in_app(uuid, jsonb);
drop function if exists public.guardian_consent_decline_in_app(uuid, text);
drop function if exists public.guardian_requests();
drop function if exists public.invoices_no_minor_payer();
drop function if exists public.player_camp_offers();
drop function if exists public.player_drop_self_payer(uuid, uuid);
drop function if exists public.player_family_pays(uuid, date);
drop function if exists public.player_profile_is_minor(uuid, uuid);
drop function if exists public.player_request_camp(jsonb, uuid);
drop function if exists public.player_request_cancel(uuid);
drop function if exists public.player_request_guard();
drop function if exists public.player_request_prepare(uuid, uuid, athletes);
drop function if exists public.player_request_training(jsonb, uuid);
drop function if exists public.player_requests();
drop function if exists public.player_training_catalog();
drop function if exists public.training_bookings_no_minor_payer();

-- 4) Decline note column (player-portal data only).
alter table public.guardian_consent_requests drop constraint if exists guardian_consent_requests_decline_note_chk;
alter table public.guardian_consent_requests drop column if exists decline_note;
