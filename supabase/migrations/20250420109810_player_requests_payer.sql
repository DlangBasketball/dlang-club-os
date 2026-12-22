-- ============================================================================
-- 20250420109810_player_requests_payer.sql — Player portal, part 2:
-- camp / PT requests by players, guardian approve-and-pay, payer fix.
-- Spec: docs/specs/2026-12-player-portal.md §0.2 (P1 bug), §3.3, §7.
--
--   1. PAYER FIX (P1). guardian_consent_accept() invoiced the BOOKER. For a
--      player's own request (relation 'self') the booker is the minor. Now:
--      relation 'self' -> the FAMILY pays (invoice payer_kind 'family', no
--      payer profile; training booking payer_id null = family default),
--      unless the player is 18+ on the activity date AND chose to pay
--      (player_accounts.self_pay; founder default: the family pays).
--      Same rule in gc_registrations_payer() (camp invoices issued later).
--   2. DB invariant: an invoice is never addressed to the player login of a
--      minor, whatever the path (trigger re-routes it to the family, audited);
--      a training booking never carries a minor player's payer record.
--   3. guardian_consent_accept() is split into gc_accept_core() (same body)
--      + the token entry point, and guardian_consent_accept_in_app() /
--      guardian_consent_decline_in_app() for a guardian in the parent app.
--   4. player_request_camp() / player_request_training(): wrappers over the
--      third-party holds (place held 48 h, awaiting the guardian), checking
--      the active account, the flag and player_requests_enabled.
--   5. Player reads (no money): player_camp_offers(), player_training_catalog(),
--      player_requests(), player_request_cancel(). Guardian inbox:
--      guardian_requests().
--
-- Additive and idempotent. Rollback: docs/audit/2026-12-20/fixes/rollback/
-- 20250420109810_player_requests_payer_rollback.sql (restores the previous
-- guardian_consent_accept / gc_registrations_payer bodies).
-- ============================================================================

-- The guardian's optional note to the player when declining (shown to the
-- player; never shown to anyone else).
alter table public.guardian_consent_requests add column if not exists decline_note text;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'guardian_consent_requests_decline_note_chk') then
    alter table public.guardian_consent_requests
      add constraint guardian_consent_requests_decline_note_chk check (decline_note is null or length(decline_note) <= 500);
  end if;
end $$;

-- ---------------------------------------------------------------------------
-- 1) Who pays a self request
-- ---------------------------------------------------------------------------
-- True when the family pays for this athlete's own request on p_on: always
-- for a minor; for an adult until they chose to pay themselves.
create or replace function public.player_family_pays(p_athlete uuid, p_on date)
returns boolean language sql stable security definer set search_path = public as $$
  select coalesce((
    select not (coalesce(pa.self_pay, false) and coalesce(public.player_age_on(a.dob, coalesce(p_on, public.ta_today(a.org_id))) >= 18, false))
      from public.athletes a left join public.player_accounts pa on pa.athlete_id = a.id
     where a.id = p_athlete), true);
$$;

-- Is p_profile the player login of a minor athlete of p_org (today)?
create or replace function public.player_profile_is_minor(p_org uuid, p_profile uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select p_profile is not null and exists (
    select 1 from public.athletes a
     where a.org_id = p_org and a.player_profile_id = p_profile
       and coalesce(public.player_age_on(a.dob, public.ta_today(a.org_id)) < 18, true));
$$;

-- ---------------------------------------------------------------------------
-- 2) Invariants: never invoice a minor
-- ---------------------------------------------------------------------------
create or replace function public.invoices_no_minor_payer()
returns trigger language plpgsql security definer set search_path = public as $$
declare v_prof uuid; f public.families%rowtype;
begin
  v_prof := coalesce(new.payer_profile_id, (select bp.profile_id from public.billing_payers bp where bp.id = new.payer_id));
  if v_prof is null or not public.player_profile_is_minor(new.org_id, v_prof) then return new; end if;
  select * into f from public.families where id = new.family_id;
  new.payer_id := null;
  new.payer_kind := 'family';
  new.payer_profile_id := null;
  new.payer_name := left(coalesce(nullif(btrim(f.contact_name), ''), f.name), 140);
  insert into public.audit_logs (org_id, actor_id, action, target_table, target_id, new_data)
  values (new.org_id, auth.uid(), 'invoice.payer.minor_rerouted', 'invoices', new.id, jsonb_build_object('family_id', new.family_id));
  return new;
end $$;
drop trigger if exists trg_invoices_no_minor_payer on public.invoices;
create trigger trg_invoices_no_minor_payer before insert or update of payer_id, payer_profile_id on public.invoices
  for each row execute function public.invoices_no_minor_payer();

create or replace function public.training_bookings_no_minor_payer()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if new.payer_id is not null and public.player_profile_is_minor(
       new.org_id, (select bp.profile_id from public.billing_payers bp where bp.id = new.payer_id)) then
    new.payer_id := null;  -- null = the athlete's family (bk_payer_snapshot)
  end if;
  return new;
end $$;
drop trigger if exists trg_training_bookings_no_minor_payer on public.training_bookings;
create trigger trg_training_bookings_no_minor_payer before insert or update of payer_id on public.training_bookings
  for each row execute function public.training_bookings_no_minor_payer();

-- Camp invoices issued later (camp age approval) of a third-party booking:
-- the booker pays, except a player's own request (family pays, see above).
create or replace function public.gc_registrations_payer()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare v_payer uuid; v_rel text; v_start date;
begin
  if new.guardian_consent_status = 'accepted' and new.invoice_id is not null and old.invoice_id is null
     and new.registered_by is not null then
    select pb.relation into v_rel from public.participant_bookers pb
     where pb.athlete_id = new.athlete_id and pb.profile_id = new.registered_by and pb.org_id = new.org_id;
    if not found then return null; end if;
    select starts_on into v_start from public.camp_editions where id = new.camp_edition_id;
    if v_rel = 'self' and public.player_family_pays(new.athlete_id, v_start) then return null; end if;
    v_payer := public.gc_booker_payer(new.org_id, new.registered_by);
    update public.invoices
       set payer_id = v_payer, payer_kind = 'other', payer_profile_id = new.registered_by,
           payer_name = left((select full_name from public.profiles where id = new.registered_by), 140)
     where id = new.invoice_id and org_id = new.org_id and payer_profile_id is null;
  end if;
  return null;
end $$;

-- ---------------------------------------------------------------------------
-- 3) Accept: core + entry points
-- ---------------------------------------------------------------------------
-- The body of guardian_consent_accept() (20250420105900), with the payer
-- routing for relation 'self'. Caller checks are done by the entry points
-- EXCEPT the guardian / e-mail verification, which stays here.
create or replace function public.gc_accept_core(p_request uuid, p_payload jsonb, p_me uuid)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_me    uuid := p_me;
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
  v_self  boolean;
  v_fam   public.families%rowtype;
  b       record;
begin
  if v_me is null then raise exception 'NOT_AUTHENTICATED' using errcode = '42501'; end if;
  select * into r from public.guardian_consent_requests where id = p_request for update;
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

  select program_id into v_first_program from public.registrations where id = any(r.registration_ids) order by created_at limit 1;
  for f in select * from jsonb_array_elements(r.consent_forms) loop
    if (f->>'key') = any(v_keys) then
      insert into public.consent_acceptances (org_id, athlete_id, consent_form_id, accepted_version, status, program_id, accepted_by)
      values (r.org_id, a.id, (f->>'id')::uuid, (f->>'version')::int, 'accepted', v_first_program, v_me);
    end if;
  end loop;
  if public.org_requires_vpc(r.org_id) and a.dob > (current_date - interval '13 years') then
    insert into public.parental_consents (org_id, athlete_id, guardian_profile_id, guardian_name, guardian_email, method, status,
                                          verified_at, verified_by, evidence_reference)
    values (r.org_id, a.id, v_me, r.guardian_name, coalesce(public.gc_auth_email(), r.guardian_email), 'email_plus', 'verified',
            now(), v_me, 'guardian_consent_request:' || r.id::text);
  end if;

  -- Payer: the booker, except a player's own request (relation 'self'):
  -- the family pays (never the minor).
  v_self := r.relation = 'self';
  select * into v_fam from public.families where id = a.family_id;
  if not v_self then
    v_payer := public.gc_booker_payer(r.org_id, r.booker_profile_id);
    select full_name into v_bname from public.profiles where id = r.booker_profile_id;
  end if;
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
      update public.registrations
         set status = 'pending_approval', approval_status = 'pending', approval_request_id = gen_random_uuid(),
             approval_requested_at = now(), approval_age = v_age, guardian_consent_status = 'accepted'
       where id = g.id;
    elsif v_band in ('too_young', 'too_old') then
      update public.registrations
         set status = 'cancelled', cancelled_at = now(), cancellation_reason = 'AGE_OUT_OF_RANGE', guardian_consent_status = 'accepted'
       where id = g.id;
    elsif coalesce(g.price_amount, 0) > 0 then
      v_invnum := public.next_invoice_number(r.org_id);
      if v_self and public.player_family_pays(a.id, v_ed.starts_on) then
        insert into public.invoices (org_id, number, family_id, athlete_id, program_id, registration_id, description, status,
                                     due_date, currency, total_chf, payer_id, payer_kind, payer_profile_id, payer_name)
        values (r.org_id, v_invnum, a.family_id, a.id, g.program_id, g.id, left(v_prog.name, 500), 'sent',
                public.ca_org_today(r.org_id) + 14, g.price_currency, g.price_amount, null, 'family', null,
                left(coalesce(nullif(btrim(v_fam.contact_name), ''), v_fam.name), 140))
        returning id into v_inv;
      else
        if v_payer is null then
          v_payer := public.gc_booker_payer(r.org_id, r.booker_profile_id);
          select full_name into v_bname from public.profiles where id = r.booker_profile_id;
        end if;
        insert into public.invoices (org_id, number, family_id, athlete_id, program_id, registration_id, description, status,
                                     due_date, currency, total_chf, payer_id, payer_kind, payer_profile_id, payer_name)
        values (r.org_id, v_invnum, a.family_id, a.id, g.program_id, g.id, left(v_prog.name, 500), 'sent',
                public.ca_org_today(r.org_id) + 14, g.price_currency, g.price_amount, v_payer, 'other', r.booker_profile_id,
                left(v_bname, 140))
        returning id into v_inv;
      end if;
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
  for b in select id, slot_start from public.training_bookings
            where id = any(r.booking_ids) and org_id = r.org_id and guardian_consent_status = 'awaiting' loop
    if v_self and public.player_family_pays(a.id, (b.slot_start at time zone public.ta_tz(r.org_id))::date) then
      update public.training_bookings set guardian_consent_status = 'accepted', payer_id = null where id = b.id;
    else
      update public.training_bookings set guardian_consent_status = 'accepted' where id = b.id;
    end if;
    perform public.bk_enqueue_notifications(b.id, 'requested');
  end loop;
  perform set_config('app.bk_internal', '', true);
  perform set_config('app.gc_internal', '', true);

  update public.guardian_consent_requests
     set status = 'accepted', accepted_by = v_me, accepted_at = now(), accepted_keys = v_keys
   where id = r.id;
  perform public.ca_audit(r.org_id, 'guardian_consent.accepted', 'guardian_consent_requests', r.id,
                          jsonb_build_object('athlete_id', a.id, 'keys', to_jsonb(v_keys), 'existing_child', r.existing_child,
                                             'family_pays', v_self));
  select * into r from public.guardian_consent_requests where id = r.id;
  return jsonb_build_object('ok', true, 'replayed', false, 'status', 'accepted', 'org_id', r.org_id, 'request_id', r.id,
                            'club_slug', (select slug from public.organizations where id = r.org_id),
                            'is_current_org', (select org_id from public.profiles where id = v_me) = r.org_id,
                            'items', public.gc_items(r));
end $$;

-- Token entry point (e-mailed link): unchanged contract.
create or replace function public.guardian_consent_accept(p_token_hash text, p_payload jsonb default '{}'::jsonb)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare v_id uuid;
begin
  if auth.uid() is null then raise exception 'NOT_AUTHENTICATED' using errcode = '42501'; end if;
  if p_token_hash is null or p_token_hash !~ '^[0-9a-f]{64}$' then raise exception 'NOT_FOUND' using errcode = 'P0002'; end if;
  select id into v_id from public.guardian_consent_requests where token_hash = p_token_hash;
  if v_id is null then raise exception 'NOT_FOUND' using errcode = 'P0002'; end if;
  return public.gc_accept_core(v_id, p_payload, auth.uid());
end $$;

-- In-app accept: a guardian of the child, in the current club, for a request
-- that goes to the child's existing guardians (a player's own request, or a
-- third party booking a known child). Returns the invoices to pay.
create or replace function public.guardian_consent_accept_in_app(p_request uuid, p_payload jsonb default '{}'::jsonb)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare r public.guardian_consent_requests%rowtype; v jsonb;
begin
  if auth.uid() is null then raise exception 'NOT_AUTHENTICATED' using errcode = '42501'; end if;
  select * into r from public.guardian_consent_requests where id = p_request and org_id = public.current_org_id();
  if not found or not r.existing_child then raise exception 'NOT_FOUND' using errcode = 'P0002'; end if;
  if not public.is_guardian_of_athlete(r.athlete_id) then raise exception 'NOT_GUARDIAN' using errcode = '42501'; end if;
  v := public.gc_accept_core(r.id, p_payload, auth.uid());
  return v || jsonb_build_object('invoice_ids', coalesce((
    select jsonb_agg(g.invoice_id) from public.registrations g
     where g.id = any(r.registration_ids) and g.invoice_id is not null), '[]'::jsonb));
end $$;

create or replace function public.guardian_consent_decline_in_app(p_request uuid, p_note text default null)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare r public.guardian_consent_requests%rowtype;
begin
  if auth.uid() is null then raise exception 'NOT_AUTHENTICATED' using errcode = '42501'; end if;
  select * into r from public.guardian_consent_requests where id = p_request and org_id = public.current_org_id() for update;
  if not found or not r.existing_child then raise exception 'NOT_FOUND' using errcode = 'P0002'; end if;
  if not public.is_guardian_of_athlete(r.athlete_id) then raise exception 'NOT_GUARDIAN' using errcode = '42501'; end if;
  perform public.gc_expire_due(r.id);
  select * into r from public.guardian_consent_requests where id = r.id;
  if r.status = 'declined' then return jsonb_build_object('ok', true, 'replayed', true, 'status', 'declined'); end if;
  if r.status = 'expired' then raise exception 'EXPIRED' using errcode = 'P0001'; end if;
  if r.status <> 'pending' then raise exception 'CONSENT_NOT_PENDING' using errcode = 'P0001'; end if;
  perform public.gc_cancel_items(r.id, 'declined', 'guardian declined');
  update public.guardian_consent_requests
     set status = 'declined', declined_at = now(), decline_note = nullif(left(btrim(coalesce(p_note, '')), 500), '')
   where id = r.id;
  perform public.ca_audit(r.org_id, 'guardian_consent.declined', 'guardian_consent_requests', r.id,
                          jsonb_build_object('in_app', true, 'note', p_note is not null and btrim(p_note) <> ''));
  return jsonb_build_object('ok', true, 'replayed', false, 'status', 'declined', 'request_id', r.id);
end $$;

-- ---------------------------------------------------------------------------
-- 4) Player requests (wrappers over the third-party holds)
-- ---------------------------------------------------------------------------
-- Internal: the active player of the caller, with the request switches.
create or replace function public.player_request_guard()
returns public.athletes language plpgsql security definer set search_path = public as $$
declare v_ath uuid := public.current_player_athlete_id(); a public.athletes%rowtype; v_org uuid := public.current_org_id();
begin
  if v_ath is null then raise exception 'NOT_ACTIVE' using errcode = '42501'; end if;
  if not public.player_portal_on(v_org) then raise exception 'FEATURE_OFF' using errcode = 'P0001'; end if;
  if not public.player_setting_bool(v_org, 'player_requests_enabled', true) then raise exception 'REQUESTS_OFF' using errcode = 'P0001'; end if;
  select * into a from public.athletes where id = v_ath;
  return a;
end $$;

-- Internal: the 'self' booker row and an open request addressed to the
-- child's guardians (existing_child: only family members may accept).
create or replace function public.player_request_prepare(p_org uuid, p_me uuid, a public.athletes)
returns uuid language plpgsql security definer set search_path = public as $$
declare v_req uuid; v_name text; v_email citext; f public.families%rowtype;
begin
  insert into public.participant_bookers (org_id, athlete_id, profile_id, scope, relation, display_name, display_dob)
  values (p_org, a.id, p_me, 'status_only', 'self', left(a.first_name || ' ' || a.last_name, 170), a.dob)
  on conflict (athlete_id, profile_id) do update set relation = 'self';
  perform public.gc_expire_due(null);
  select id into v_req from public.guardian_consent_requests
   where org_id = p_org and athlete_id = a.id and booker_profile_id = p_me and status = 'pending';
  if v_req is not null then return v_req; end if;
  select * into f from public.families where id = a.family_id;
  select pf.full_name, pf.email into v_name, v_email
    from public.family_members fm join public.profiles pf on pf.id = fm.profile_id
   where fm.family_id = a.family_id and pf.is_active and pf.email !~* '\.invalid$'
   order by fm.is_primary desc, fm.created_at limit 1;
  v_email := coalesce(v_email, f.contact_email);
  v_name := coalesce(nullif(btrim(v_name), ''), nullif(btrim(f.contact_name), ''), f.name);
  if v_email is null or v_email !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' then raise exception 'NO_GUARDIAN' using errcode = 'P0001'; end if;
  insert into public.guardian_consent_requests
    (org_id, athlete_id, booker_profile_id, guardian_name, guardian_email, relation, existing_child)
  values (p_org, a.id, p_me, left(v_name, 140), v_email, 'self', true)
  returning id into v_req;
  return v_req;
end $$;

-- Remove the booker payer record a hold may have created for the player login.
create or replace function public.player_drop_self_payer(p_org uuid, p_me uuid)
returns void language plpgsql security definer set search_path = public as $$
begin
  delete from public.billing_payers bp
   where bp.org_id = p_org and bp.profile_id = p_me and bp.kind = 'other'
     and not exists (select 1 from public.invoices i where i.payer_id = bp.id)
     and not exists (select 1 from public.training_bookings b where b.payer_id = bp.id);
exception when others then null;
end $$;

-- payload: program_id, edition_id, age_group_id?, price_option_id?, days?, token_hash
create or replace function public.player_request_camp(p_payload jsonb, p_request_id uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  a public.athletes%rowtype; v_org uuid := public.current_org_id(); v_me uuid := auth.uid();
  v_ed public.camp_editions%rowtype; v_grp uuid; v_opt public.camp_price_options%rowtype; v_days jsonb; v_res jsonb; v_age int;
begin
  a := public.player_request_guard();
  if p_request_id is null then raise exception 'INVALID_INPUT' using errcode = 'P0001'; end if;
  select * into v_ed from public.camp_editions
   where id = nullif(p_payload->>'edition_id', '')::uuid and org_id = v_org
     and program_id = nullif(p_payload->>'program_id', '')::uuid;
  if not found then raise exception 'NOT_FOUND' using errcode = 'P0002'; end if;
  v_age := public.camp_age_on_start(a.dob, v_ed.starts_on);
  -- Age group: the one given, else the one matching the player's age.
  v_grp := nullif(p_payload->>'age_group_id', '')::uuid;
  if v_grp is null then
    select g.id into v_grp from public.camp_age_groups g
     where g.program_id = v_ed.program_id and g.org_id = v_org and g.is_active
       and (g.min_age is null or v_age >= g.min_age) and (g.max_age is null or v_age <= g.max_age)
     order by g.sort limit 1;
  end if;
  select * into v_opt from public.camp_price_options o
   where o.program_id = v_ed.program_id and o.org_id = v_org and o.is_active and (o.edition_id is null or o.edition_id = v_ed.id)
     and (nullif(p_payload->>'price_option_id', '') is null or o.id = (p_payload->>'price_option_id')::uuid)
   order by o.days_count desc, o.sort limit 1;   -- no option chosen: the whole camp
  if not found then raise exception 'NOT_FOUND' using errcode = 'P0002'; end if;
  v_days := p_payload->'days';
  if v_days is null or jsonb_typeof(v_days) <> 'array' or jsonb_array_length(v_days) = 0 then
    -- No days picked: the whole camp (every weekday). A day-pick option
    -- (fewer days than the camp) needs the player's choice: DAYS_REQUIRED.
    select coalesce(jsonb_agg(d order by d), '[]'::jsonb) into v_days from (
      select to_char(d, 'YYYY-MM-DD') as d from generate_series(v_ed.starts_on, v_ed.ends_on, interval '1 day') d
       where extract(isodow from d) < 6) x;
    if v_opt.days_count is not null and v_opt.days_count < jsonb_array_length(v_days) then
      raise exception 'DAYS_REQUIRED' using errcode = 'P0001';
    end if;
  end if;
  perform public.player_request_prepare(v_org, v_me, a);
  v_res := public.third_party_camp_hold(jsonb_build_object(
             'program_id', v_ed.program_id, 'edition_id', v_ed.id, 'athlete_id', a.id, 'age_group_id', v_grp,
             'price_option_id', v_opt.id, 'days', v_days, 'token_hash', p_payload->>'token_hash'), p_request_id);
  perform public.player_drop_self_payer(v_org, v_me);
  -- Whitelisted (no price).
  return jsonb_build_object('consent_request_id', v_res->>'consent_request_id', 'item_id', v_res->>'registration_id',
                            'expires_at', v_res->>'expires_at', 'replayed', coalesce((v_res->>'replayed')::boolean, false),
                            'age_band', v_res->>'age_band');
end $$;

-- payload: service_id, coach_id?, session_id?, starts_at?, notes?, token_hash
create or replace function public.player_request_training(p_payload jsonb, p_request_id uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
declare a public.athletes%rowtype; v_org uuid := public.current_org_id(); v_me uuid := auth.uid(); v_res jsonb;
begin
  a := public.player_request_guard();
  if p_request_id is null then raise exception 'INVALID_INPUT' using errcode = 'P0001'; end if;
  perform public.player_request_prepare(v_org, v_me, a);
  v_res := public.third_party_training_request(jsonb_build_object(
             'athlete_id', a.id, 'service_id', p_payload->>'service_id', 'coach_id', p_payload->>'coach_id',
             'session_id', p_payload->>'session_id', 'starts_at', p_payload->>'starts_at',
             'notes', left(p_payload->>'notes', 1000), 'token_hash', p_payload->>'token_hash'), p_request_id);
  -- The family is the default payer (never the player's own payer record).
  perform set_config('app.bk_internal', 'on', true);
  update public.training_bookings set payer_id = null
   where id = (v_res->>'booking_id')::uuid and org_id = v_org and payer_id is not null;
  perform set_config('app.bk_internal', '', true);
  perform public.player_drop_self_payer(v_org, v_me);
  return jsonb_build_object('consent_request_id', v_res->>'consent_request_id', 'item_id', v_res->>'booking_id',
                            'expires_at', v_res->>'expires_at', 'replayed', coalesce((v_res->>'replayed')::boolean, false),
                            'starts_at', v_res->'starts_at', 'ends_at', v_res->'ends_at');
end $$;

-- The player withdraws a pending request (frees the place).
create or replace function public.player_request_cancel(p_request uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
begin
  perform public.player_request_guard();
  if not exists (select 1 from public.guardian_consent_requests where id = p_request and booker_profile_id = auth.uid()
                  and relation = 'self' and org_id = public.current_org_id()) then
    raise exception 'NOT_FOUND' using errcode = 'P0002';
  end if;
  return public.guardian_consent_revoke(p_request);
end $$;

-- ---------------------------------------------------------------------------
-- 5) Reads
-- ---------------------------------------------------------------------------
-- Player: own requests, status only (never an amount).
create or replace function public.player_requests()
returns jsonb language plpgsql volatile security definer set search_path = public as $$
declare v_ath uuid := public.current_player_athlete_id(); v_org uuid := public.current_org_id(); q record;
begin
  if v_ath is null then raise exception 'NOT_ACTIVE' using errcode = '42501'; end if;
  for q in select id from public.guardian_consent_requests
            where booker_profile_id = auth.uid() and org_id = v_org and status = 'pending' loop
    perform public.gc_expire_due(q.id);
  end loop;
  return coalesce((
    select jsonb_agg(x order by x->>'created_at' desc) from (
      select jsonb_build_object(
               'consent_request_id', c.id, 'kind', 'camp', 'item_id', g.id,
               'title', p.name || coalesce(' — ' || e.name, ''), 'starts_at', e.starts_on, 'ends_at', e.ends_on,
               'status', case
                 when c.status = 'pending' then 'awaiting_guardian'
                 when c.status = 'declined' then 'declined' when c.status = 'expired' then 'expired'
                 when c.status = 'revoked' or g.status::text = 'cancelled' then 'cancelled'
                 when g.status::text = 'confirmed' then 'confirmed'
                 when g.status::text = 'pending_approval' then 'awaiting_club'
                 when g.invoice_id is not null then 'awaiting_payment'
                 else 'awaiting_club' end,
               'expires_at', case when c.status = 'pending' then c.expires_at end, 'created_at', g.created_at,
               'note', case when c.status = 'declined' then c.decline_note end) x
        from public.guardian_consent_requests c
        join public.registrations g on g.id = any(c.registration_ids) and g.org_id = c.org_id
        join public.programs p on p.id = g.program_id
        left join public.camp_editions e on e.id = g.camp_edition_id
       where c.booker_profile_id = auth.uid() and c.org_id = v_org and c.athlete_id = v_ath and c.relation = 'self'
      union all
      select jsonb_build_object(
               'consent_request_id', c.id, 'kind', 'training', 'item_id', b.id,
               'title', s.name, 'starts_at', b.slot_start, 'ends_at', b.slot_end,
               'status', case
                 when c.status = 'pending' then 'awaiting_guardian'
                 when c.status = 'declined' then 'declined' when c.status = 'expired' then 'expired'
                 when c.status = 'revoked' or b.status::text = 'cancelled' then 'cancelled'
                 when b.status::text in ('booked', 'completed') then 'confirmed'
                 else 'awaiting_club' end,
               'expires_at', case when c.status = 'pending' then c.expires_at end, 'created_at', b.created_at,
               'note', case when c.status = 'declined' then c.decline_note end)
        from public.guardian_consent_requests c
        join public.training_bookings b on b.id = any(c.booking_ids) and b.org_id = c.org_id
        join public.training_services s on s.id = b.service_id
       where c.booker_profile_id = auth.uid() and c.org_id = v_org and c.athlete_id = v_ath and c.relation = 'self'
    ) t), '[]'::jsonb);
end $$;

-- Player: open camp editions for the player's age (labels, no prices).
create or replace function public.player_camp_offers()
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare v_ath uuid := public.current_player_athlete_id(); v_org uuid := public.current_org_id(); a public.athletes%rowtype;
begin
  if v_ath is null then raise exception 'NOT_ACTIVE' using errcode = '42501'; end if;
  select * into a from public.athletes where id = v_ath;
  return coalesce((
    select jsonb_agg(o order by o->>'starts_on') from (
      select jsonb_build_object(
               'program_id', p.id, 'edition_id', e.id, 'program_name', p.name, 'edition_name', e.name,
               'starts_on', e.starts_on, 'ends_on', e.ends_on,
               'age_group_id', g.id, 'age_group_label', g.label,
               'options', coalesce((select jsonb_agg(jsonb_build_object('id', po.id, 'label', po.label, 'days_count', po.days_count)
                                                     order by po.sort)
                                      from public.camp_price_options po
                                     where po.program_id = p.id and po.is_active and (po.edition_id is null or po.edition_id = e.id)), '[]'::jsonb),
               'availability', case
                 when e.capacity is not null and (select count(*) from public.registrations r
                                                   where r.camp_edition_id = e.id and r.status in ('pending', 'confirmed')) >= e.capacity then 'full'
                 when public.camp_age_band(public.camp_age_on_start(a.dob, e.starts_on), p.min_age, p.max_age,
                                           p.approval_age_min, p.approval_age_max) = 'approval' then 'approval'
                 else 'ok' end,
               'already_requested', exists (select 1 from public.registrations r
                                             where r.camp_edition_id = e.id and r.athlete_id = a.id and r.status::text <> 'cancelled')) o
        from public.programs p
        join public.camp_editions e on e.program_id = p.id and e.org_id = p.org_id
        left join lateral (
          select g.id, g.label from public.camp_age_groups g
           where g.program_id = p.id and g.is_active
             and (g.min_age is null or public.camp_age_on_start(a.dob, e.starts_on) >= g.min_age)
             and (g.max_age is null or public.camp_age_on_start(a.dob, e.starts_on) <= g.max_age)
           order by g.sort limit 1) g on true
       where p.org_id = v_org and p.kind = 'camp' and p.status = 'published' and e.status = 'published'
         and e.starts_on >= public.ta_today(v_org)
         and (p.registration_opens_at is null or now() >= p.registration_opens_at)
         and (p.registration_closes_at is null or now() < p.registration_closes_at)
         and (e.registration_opens_at is null or now() >= e.registration_opens_at)
         and (e.registration_closes_at is null or now() < e.registration_closes_at)
         and public.camp_age_band(public.camp_age_on_start(a.dob, e.starts_on), p.min_age, p.max_age,
                                  p.approval_age_min, p.approval_age_max) in ('standard', 'approval')
       limit 50) x), '[]'::jsonb);
end $$;

-- Player: bookable services, coaches and open sessions (no prices).
create or replace function public.player_training_catalog()
returns jsonb language plpgsql volatile security definer set search_path = public as $$
declare v_ath uuid := public.current_player_athlete_id(); v jsonb;
begin
  if v_ath is null then raise exception 'NOT_ACTIVE' using errcode = '42501'; end if;
  perform public.player_request_guard();
  perform public.player_request_prepare(public.current_org_id(), auth.uid(), (select a from public.athletes a where a.id = v_ath));
  v := public.third_party_training_catalog(v_ath);
  return jsonb_build_object(
    'timezone', v->>'timezone', 'enabled', coalesce((v->>'enabled')::boolean, false),
    'services', coalesce((select jsonb_agg(jsonb_build_object('id', s->>'id', 'name', s->>'name', 'kind', s->>'kind',
                                                              'duration_min', (s->>'duration_min')::int, 'coaches', s->'coaches'))
                            from jsonb_array_elements(coalesce(v->'services', '[]'::jsonb)) s), '[]'::jsonb),
    'slots', coalesce((select jsonb_agg(jsonb_build_object(
                          'service_id', s->>'id', 'service_name', s->>'name', 'kind', s->>'kind',
                          'coach_id', x->>'coach_id', 'coach_name', x->>'coach_name', 'session_id', x->>'session_id',
                          'starts_at', x->>'starts_at', 'ends_at', x->>'ends_at', 'places_left', (x->>'places_left')::int,
                          'location', s->>'venue_name') order by x->>'starts_at')
                         from jsonb_array_elements(coalesce(v->'services', '[]'::jsonb)) s,
                              jsonb_array_elements(coalesce(s->'sessions', '[]'::jsonb)) x), '[]'::jsonb));
end $$;

-- Guardian: requests of the caller's children (pending + last 30 days), with prices.
create or replace function public.guardian_requests()
returns jsonb language plpgsql volatile security definer set search_path = public as $$
declare v_org uuid := public.current_org_id(); q record;
begin
  if auth.uid() is null or v_org is null then raise exception 'NOT_AUTHENTICATED' using errcode = '42501'; end if;
  for q in select c.id from public.guardian_consent_requests c
            where c.org_id = v_org and c.status = 'pending' and public.is_guardian_of_athlete(c.athlete_id) loop
    perform public.gc_expire_due(q.id);
  end loop;
  return coalesce((
    select jsonb_agg(jsonb_build_object(
             'consent_request_id', c.id, 'athlete_id', c.athlete_id, 'athlete_first_name', a.first_name,
             'status', c.status, 'created_at', c.created_at, 'expires_at', c.expires_at,
             'items', public.gc_items(c) , 'prices', coalesce((
                select jsonb_agg(jsonb_build_object('id', g.id, 'amount', g.price_amount, 'currency', g.price_currency,
                                                    'invoice_id', g.invoice_id))
                  from public.registrations g where g.id = any(c.registration_ids)), '[]'::jsonb)
                || coalesce((
                select jsonb_agg(jsonb_build_object('id', b.id, 'amount', b.price_chf, 'currency', public.org_currency(c.org_id),
                                                    'invoice_id', b.invoice_id))
                  from public.training_bookings b where b.id = any(c.booking_ids)), '[]'::jsonb),
             'consent_forms', c.consent_forms)
           order by (c.status = 'pending') desc, c.created_at desc)
      from public.guardian_consent_requests c
      join public.athletes a on a.id = c.athlete_id
     where c.org_id = v_org and c.existing_child and public.is_guardian_of_athlete(c.athlete_id)
       and (c.status = 'pending' or c.updated_at > now() - interval '30 days')
       and (cardinality(c.registration_ids) > 0 or cardinality(c.booking_ids) > 0)), '[]'::jsonb);
end $$;

-- ---------------------------------------------------------------------------
-- 6) Grants
-- ---------------------------------------------------------------------------
do $$
declare f text;
begin
  foreach f in array array[
    'public.player_family_pays(uuid, date)', 'public.player_profile_is_minor(uuid, uuid)',
    'public.invoices_no_minor_payer()', 'public.training_bookings_no_minor_payer()',
    'public.gc_accept_core(uuid, jsonb, uuid)', 'public.player_request_guard()',
    'public.player_request_prepare(uuid, uuid, public.athletes)', 'public.player_drop_self_payer(uuid, uuid)'] loop
    execute format('revoke all on function %s from public, anon, authenticated', f);
    if exists (select 1 from pg_roles where rolname = 'service_role') then
      execute format('grant execute on function %s to service_role', f);
    end if;
  end loop;
  foreach f in array array[
    'public.guardian_consent_accept_in_app(uuid, jsonb)', 'public.guardian_consent_decline_in_app(uuid, text)',
    'public.player_request_camp(jsonb, uuid)', 'public.player_request_training(jsonb, uuid)',
    'public.player_request_cancel(uuid)', 'public.player_requests()', 'public.player_camp_offers()',
    'public.player_training_catalog()', 'public.guardian_requests()'] loop
    execute format('revoke all on function %s from public, anon', f);
    if exists (select 1 from pg_roles where rolname = 'authenticated') then
      execute format('grant execute on function %s to authenticated', f);
    end if;
    if exists (select 1 from pg_roles where rolname = 'service_role') then
      execute format('grant execute on function %s to service_role', f);
    end if;
  end loop;
end $$;
