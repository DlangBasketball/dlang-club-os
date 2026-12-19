-- ============================================================================
-- Club teams: enrolment no longer waits for payment.
--
-- Before: a family's sign-up to a club team programme became a 'pending'
-- registration with an invoice, and only a fully paid invoice confirmed it
-- (trg_invoices_club_approval_confirm). Only a confirmed registration put the
-- child on the team, the attendance sheet and the coach's view. The team
-- picker (team_join_requests, 107400) waited for a staff approval instead.
--
-- Now, for club TEAM programmes (tp_is_team_program, not selection, not camps):
--   * A family's sign-up enrols the child at once: registration 'confirmed',
--     child on the team, attendance list, team calendar.
--       - club_request_submit for a team programme is approved by the system
--         right away (same code path as a staff approval: one registration,
--         the programme invoice as before, never a charge). A full programme
--         stays a pending request for staff (capacity is unchanged).
--       - register_public / any other insert of a 'pending' team programme
--         registration is stored as 'confirmed'.
--       - team_join_request (team picker) places the child at once and, when
--         the team belongs to a priced programme, adds the registration and
--         the invoice (one per child + programme, never a second one).
--   * Payment is a separate status (te_payment_status): due / partly_paid /
--     paid / overdue. Parents: my_enrolment_payments(). Admin + finance:
--     unpaid_enrolled_players(). Coaches get no amounts.
--   * Nothing removes or pauses a child for late payment (no job did; none
--     is added). Only staff remove players.
--   * A family's sign-up is a "new player": a pending team_join_requests row.
--     Staff (admin, the team's coaches) Confirm, Move or Remove it. Until it is
--     confirmed the family is kept out of the team's message channels and
--     carpool (other families' names and contacts). The calendar is open.
--   * Selection teams (EYBL), camps and personal training are unchanged.
--   * Children already stuck in 'pending' because of payment are NOT moved:
--     enrolment_stuck_list() shows them with their team; an admin releases
--     them with enrolment_release(ids) after the founder's yes.
-- Additive and idempotent.
-- ============================================================================

-- ---------------------------------------------------------------------------
-- 0. Helpers
-- ---------------------------------------------------------------------------
-- A club team programme whose sign-ups enrol at once.
create or replace function public.te_is_club_team_program(p_program uuid)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select p_program is not null
     and public.tp_is_team_program(p_program)
     and exists (select 1 from public.programs p where p.id = p_program
                   -- Season teams only: selection (EYBL) needs a coach's decision;
                   -- camps, clinics and tournaments keep their payment rules.
                   and p.kind::text = 'recurring_team' and not coalesce(p.selection_enabled, false));
$$;
revoke all on function public.te_is_club_team_program(uuid) from public, anon, authenticated;

-- Staff of the club (decisions by staff are not "new player" sign-ups).
create or replace function public.te_actor_is_staff()
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select auth.uid() is not null and (public.is_admin() or public.has_role('coach'));
$$;
revoke all on function public.te_actor_is_staff() from public, anon, authenticated;

-- Payment status of an enrolment invoice. null = nothing to pay.
create or replace function public.te_payment_status(p_invoice uuid)
returns text
language plpgsql
stable
security definer
set search_path = public
as $$
declare i public.invoices; v_open numeric; v_paid numeric;
begin
  if p_invoice is null then return null; end if;
  select * into i from public.invoices where id = p_invoice;
  if not found or i.status::text in ('void', 'cancelled', 'refunded', 'written_off', 'draft') then return null; end if;
  if i.status::text = 'paid' then return 'paid'; end if;
  v_open := coalesce(public.club_request_invoice_open(i.id), 0);
  if v_open <= 0 then return 'paid'; end if;
  if i.status::text = 'overdue' or (i.due_date is not null and i.due_date < public.ca_org_today(i.org_id)) then return 'overdue'; end if;
  select coalesce(sum(p.amount_chf), 0) into v_paid from public.payments p
   where p.invoice_id = i.id and p.status::text = 'succeeded';
  if v_paid > 0 or i.status::text = 'partially_paid' then return 'partly_paid'; end if;
  return 'due';
end $$;
revoke all on function public.te_payment_status(uuid) from public, anon, authenticated;

-- ---------------------------------------------------------------------------
-- 1. New-player rows: one open row per child AND team (a child may join two
--    teams); the old "one open request per child" index goes.
-- ---------------------------------------------------------------------------
drop index if exists public.team_join_requests_one_pending;
create unique index if not exists team_join_requests_one_pending_team
  on public.team_join_requests(athlete_id, team_id) where status = 'pending';
alter table public.team_join_requests add column if not exists registration_id uuid references public.registrations(id) on delete set null;
alter table public.team_join_requests add column if not exists invoice_id uuid references public.invoices(id) on delete set null;
comment on table public.team_join_requests is
  'New players: a family''s team sign-up. The child is on the team at once; staff confirm, move or remove (status pending = not yet confirmed).';

create or replace function public.te_new_player(p_athlete uuid, p_team uuid, p_family uuid, p_registration uuid default null, p_invoice uuid default null)
returns uuid
language plpgsql
security definer
set search_path = public
as $$
declare v_id uuid; v_org uuid;
begin
  select org_id into v_org from public.teams where id = p_team;
  if v_org is null then return null; end if;
  select id into v_id from public.team_join_requests where athlete_id = p_athlete and team_id = p_team and status = 'pending';
  if v_id is not null then
    update public.team_join_requests set registration_id = coalesce(registration_id, p_registration),
           invoice_id = coalesce(invoice_id, p_invoice) where id = v_id;
    return v_id;
  end if;
  insert into public.team_join_requests (org_id, athlete_id, family_id, team_id, requested_by, registration_id, invoice_id)
  values (v_org, p_athlete, p_family, p_team, auth.uid(), p_registration, p_invoice)
  on conflict do nothing
  returning id into v_id;
  return v_id;
end $$;
revoke all on function public.te_new_player(uuid, uuid, uuid, uuid, uuid) from public, anon, authenticated;

-- Not yet confirmed on this team?
create or replace function public.te_unconfirmed(p_athlete uuid, p_team uuid)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select exists (select 1 from public.team_join_requests r
                  where r.athlete_id = p_athlete and r.team_id = p_team and r.status = 'pending');
$$;
revoke all on function public.te_unconfirmed(uuid, uuid) from public, anon, authenticated;

-- ---------------------------------------------------------------------------
-- 2. Registrations of club team programmes are confirmed when stored
--    (runs last among the BEFORE triggers: the guards still see 'pending').
-- ---------------------------------------------------------------------------
create or replace function public.registrations_team_enrol_now()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
begin
  if new.status::text = 'pending' and new.camp_edition_id is null and public.te_is_club_team_program(new.program_id)
     and (tg_op = 'INSERT' or old.status::text is distinct from 'pending') then
    new.status := 'confirmed';
  end if;
  return new;
end $$;
drop trigger if exists trg_registrations_zz_team_enrol_now on public.registrations;
create trigger trg_registrations_zz_team_enrol_now
  before insert or update of status on public.registrations
  for each row execute function public.registrations_team_enrol_now();
revoke all on function public.registrations_team_enrol_now() from public, anon, authenticated;

-- A family's (not staff's) confirmed registration -> "new player" on each of
-- the programme's teams the child is now on. Runs after the placement triggers.
create or replace function public.registrations_new_player()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare m record; v_family uuid;
begin
  if new.status::text <> 'confirmed' or new.camp_edition_id is not null then return null; end if;
  if tg_op = 'UPDATE' and old.status::text = 'confirmed' then return null; end if;
  if coalesce(current_setting('app.te_staff_release', true), '') = 'on' then return null; end if;
  if public.te_actor_is_staff() and coalesce(current_setting('app.te_family_signup', true), '') <> 'on' then return null; end if;
  if not public.te_is_club_team_program(new.program_id) then return null; end if;
  select family_id into v_family from public.athletes where id = new.athlete_id;
  for m in select tm.team_id from public.team_memberships tm
            where tm.athlete_id = new.athlete_id and tm.status <> 'inactive'
              and (tm.left_on is null or tm.left_on >= current_date)
              and public.tp_is_program_team(tm.team_id, new.program_id)
  loop
    perform public.te_new_player(new.athlete_id, m.team_id, v_family, new.id, new.invoice_id);
  end loop;
  return null;
end $$;
drop trigger if exists trg_registrations_zz_new_player on public.registrations;
create trigger trg_registrations_zz_new_player
  after insert or update of status on public.registrations
  for each row execute function public.registrations_new_player();
revoke all on function public.registrations_new_player() from public, anon, authenticated;

-- ---------------------------------------------------------------------------
-- 3. Club requests for a team programme are approved by the system at once.
-- ---------------------------------------------------------------------------
create or replace function public.club_request_can_review(p_org uuid, p_kind text, p_coaches uuid[])
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select auth.uid() is not null and p_org is not null and p_org = public.current_org_id()
     and (public.is_admin()
          or (p_kind = 'program_registration' and public.has_role('coach')
              and public.current_coach_id() is not null and public.current_coach_id() = any(p_coaches))
          -- Set only inside club_request_submit for a club team programme.
          or (p_kind = 'program_registration' and coalesce(current_setting('app.te_auto_approve', true), '') = 'on'));
$$;

create or replace function public.club_request_submit(p_payload jsonb, p_request_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_payload jsonb := coalesce(p_payload, '{}'::jsonb) - 'profile';
  v_profile jsonb := p_payload->'profile';
  v_res     jsonb;
  v_fam     uuid;
  v_ath     uuid;
  v_prop    jsonb;
  v_id      uuid;
  q         public.club_approval_requests;
  v_auto    jsonb;
begin
  if coalesce(v_payload->>'family_id', '') = '' and coalesce(v_payload->>'athlete_id', '') <> '' then
    begin
      select family_id into v_fam from public.athletes
       where id = (v_payload->>'athlete_id')::uuid and org_id = public.current_org_id();
    exception when others then v_fam := null; end;
    if v_fam is not null then v_payload := v_payload || jsonb_build_object('family_id', v_fam); end if;
  end if;
  v_res := public.club_request_submit_base(v_payload, p_request_id);
  v_id := (v_res->>'id')::uuid;
  if coalesce((v_res->>'replayed')::boolean, false) then
    return v_res || jsonb_build_object('proposed_profile', (select proposed_profile from public.club_approval_requests where id = v_id));
  end if;
  if v_profile is not null and jsonb_typeof(v_profile) = 'object' and v_profile <> '{}'::jsonb then
    v_ath := nullif(v_res->>'athlete_id', '')::uuid;
    if v_ath is null then raise exception 'ATHLETE_REQUIRED' using errcode = 'P0001'; end if;
    v_prop := public.club_profile_proposal(v_ath, v_profile);
    if v_prop is not null then
      update public.club_approval_requests set proposed_profile = v_prop where id = v_id;
      insert into public.audit_logs (org_id, actor_id, action, target_table, target_id, new_data)
      values (public.current_org_id(), auth.uid(), 'athlete.profile.proposal.submitted', 'athletes', v_ath,
              v_prop || jsonb_build_object('_meta', jsonb_build_object('club_request_id', v_id, 'via', 'family')));
    end if;
  end if;

  -- Club team programme: enrol now (payment is a separate status).
  select * into q from public.club_approval_requests where id = v_id;
  if found and q.subject_kind = 'program_registration' and q.status = 'pending'
     and public.te_is_club_team_program(q.program_id) then
    perform set_config('app.te_auto_approve', 'on', true);
    perform set_config('app.te_family_signup', 'on', true);
    begin
      -- The wrapper also applies the family's profile proposal (sports fields,
      -- preferred number); a DOB / sex correction still goes to staff review.
      v_auto := public.club_request_decide(q.id, 'approve', null, gen_random_uuid());
    exception when others then
      perform set_config('app.te_auto_approve', 'off', true);
      perform set_config('app.te_family_signup', 'off', true);
      raise;
    end;
    perform set_config('app.te_auto_approve', 'off', true);
    perform set_config('app.te_family_signup', 'off', true);
    v_res := v_res || jsonb_build_object('enrolled', coalesce((v_auto->>'decided')::boolean, false),
                                         'auto', v_auto, 'status', (select status from public.club_approval_requests where id = v_id));
  end if;
  return v_res || jsonb_build_object('proposed_profile', v_prop);
end $$;
revoke all on function public.club_request_submit(jsonb, uuid) from public, anon;
grant execute on function public.club_request_submit(jsonb, uuid) to authenticated;

-- ---------------------------------------------------------------------------
-- 4. Registration + invoice for a team picked in the team picker.
--    One registration per child + programme; one live invoice, never two.
-- ---------------------------------------------------------------------------
create or replace function public.te_ensure_registration(p_athlete uuid, p_program uuid, p_family uuid)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_prog public.programs; v_reg public.registrations; v_reg_id uuid; v_inv uuid; v_price numeric; v_cur text;
  v_num text; v_name text; v_today date;
begin
  select * into v_prog from public.programs where id = p_program;
  if not found or not public.te_is_club_team_program(p_program) or v_prog.status::text = 'archived' then
    return jsonb_build_object('registration_id', null, 'invoice_id', null);
  end if;
  select * into v_reg from public.registrations
   where athlete_id = p_athlete and program_id = p_program and camp_edition_id is null for update;
  -- Live invoice of this child + programme (a reopened sign-up reuses it).
  select i.id into v_inv from public.invoices i
   where i.athlete_id = p_athlete and i.program_id = p_program
     and i.status::text not in ('void', 'cancelled', 'refunded', 'written_off', 'draft')
   order by i.created_at desc limit 1;

  perform set_config('app.club_approval', 'on', true);
  perform set_config('app.camp_pricing', 'on', true);
  perform set_config('app.te_family_signup', 'on', true);
  if v_reg.id is not null and v_reg.status::text <> 'cancelled' then
    v_reg_id := v_reg.id;
    if v_reg.status::text = 'pending' then update public.registrations set status = 'confirmed' where id = v_reg_id; end if;
  elsif v_reg.id is not null then
    update public.registrations set status = 'confirmed', cancelled_at = null, cancelled_by = null, cancellation_reason = null,
           invoice_id = v_inv
     where id = v_reg.id;
    v_reg_id := v_reg.id;
  else
    insert into public.registrations (org_id, athlete_id, program_id, status, registered_by, invoice_id)
    values (v_prog.org_id, p_athlete, p_program, 'confirmed', auth.uid(), v_inv)
    returning id into v_reg_id;
  end if;

  if v_inv is null then
    v_cur := upper(coalesce(v_prog.currency, public.org_currency(v_prog.org_id)));
    v_price := round(coalesce(v_prog.price_chf, 0), public.currency_exponent(v_cur));
    if v_price > 0 then
      v_today := public.ca_org_today(v_prog.org_id);
      select btrim(a.first_name || ' ' || a.last_name) into v_name from public.athletes a where a.id = p_athlete;
      v_num := public.next_invoice_number(v_prog.org_id);
      insert into public.invoices (org_id, number, family_id, athlete_id, program_id, registration_id, description, status,
                                   due_date, currency, total_chf, created_by)
      values (v_prog.org_id, v_num, p_family, p_athlete, p_program, v_reg_id, left(v_prog.name, 500), 'sent',
              v_today + 14, v_cur, v_price, auth.uid())
      returning id into v_inv;
      insert into public.invoice_items (org_id, invoice_id, description, quantity, unit_price_chf, amount_chf)
      values (v_prog.org_id, v_inv, left(v_prog.name || ' — ' || coalesce(v_name, ''), 500), 1, v_price, v_price);
    end if;
  end if;
  if v_inv is not null then update public.registrations set invoice_id = v_inv where id = v_reg_id and invoice_id is distinct from v_inv; end if;
  perform set_config('app.te_family_signup', 'off', true);
  perform set_config('app.camp_pricing', 'off', true);
  perform set_config('app.club_approval', 'off', true);
  return jsonb_build_object('registration_id', v_reg_id, 'invoice_id', v_inv);
end $$;
revoke all on function public.te_ensure_registration(uuid, uuid, uuid) from public, anon, authenticated;

-- ---------------------------------------------------------------------------
-- 5. Team picker: join at once. Signing up twice changes nothing.
-- ---------------------------------------------------------------------------
create or replace function public.team_join_request(p_athlete uuid, p_team uuid)
returns uuid
language plpgsql
security definer
set search_path = public
as $$
declare a public.athletes; v_id uuid; t public.teams; v_out jsonb := '{}'::jsonb;
begin
  select * into a from public.athletes where id = p_athlete for update;
  if not found or a.org_id is distinct from public.current_org_id() or a.archived_at is not null then
    raise exception 'ATHLETE_NOT_FOUND' using errcode = 'P0002';
  end if;
  if not public.is_guardian_of_athlete(a.id) then raise exception 'NOT_AUTHORIZED' using errcode = '42501'; end if;
  if public.org_parent_signups_paused(a.org_id) then raise exception 'SIGNUPS_PAUSED' using errcode = 'P0001'; end if;
  if not public.tjr_team_requestable(p_team, a.org_id) then raise exception 'TEAM_NOT_FOUND' using errcode = 'P0002'; end if;
  select * into t from public.teams where id = p_team;

  if public.tjr_on_team(p_team, a.id) then
    -- Already on the team: same answer, nothing new (no second invoice).
    select id into v_id from public.team_join_requests
     where athlete_id = a.id and team_id = p_team order by created_at desc limit 1;
    return v_id;
  end if;

  perform public.tp_place_internal(p_team, a.id, 'family sign-up');
  if t.program_id is not null then
    v_out := public.te_ensure_registration(a.id, t.program_id, a.family_id);
  end if;
  v_id := public.te_new_player(a.id, p_team, a.family_id,
                               nullif(v_out->>'registration_id', '')::uuid, nullif(v_out->>'invoice_id', '')::uuid);
  return v_id;
end $$;
revoke all on function public.team_join_request(uuid, uuid) from public, anon;
grant execute on function public.team_join_request(uuid, uuid) to authenticated;

-- Families no longer withdraw a child themselves (only staff remove players).
create or replace function public.team_join_cancel(p_request uuid)
returns boolean
language plpgsql
security definer
set search_path = public
as $$
begin
  raise exception 'NOT_AUTHORIZED' using errcode = '42501';
end $$;

-- The family's view: team sign-ups of their children (team name only).
create or replace function public.my_team_requests()
returns table (request_id uuid, athlete_id uuid, team_id uuid, team_name text, status text, decision_note text,
               created_at timestamptz, decided_at timestamptz)
language sql
stable
security definer
set search_path = public
as $$
  select r.id, r.athlete_id, coalesce(r.placed_team_id, r.team_id), t.name::text, r.status, r.decision_note, r.created_at, r.decided_at
    from public.team_join_requests r
    join public.teams t on t.id = coalesce(r.placed_team_id, r.team_id)
   where r.org_id = public.current_org_id() and public.is_guardian_of_athlete(r.athlete_id)
     and (r.status = 'pending' or r.decided_at > now() - interval '30 days')
   order by r.created_at desc;
$$;

-- ---------------------------------------------------------------------------
-- 6. Staff: Confirm | Move | Remove a new player. No money is touched except
--    undoing the sign-up's own unpaid invoice on Remove.
-- ---------------------------------------------------------------------------
create or replace function public.te_leave_team(p_team uuid, p_athlete uuid, p_reason text)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare v_id uuid; v_org uuid;
begin
  select org_id into v_org from public.teams where id = p_team;
  update public.team_memberships set status = 'inactive', left_on = public.ta_today(v_org)
   where team_id = p_team and athlete_id = p_athlete and status <> 'inactive'
  returning id into v_id;
  if v_id is not null then
    perform public.ca_audit(v_org, 'roster.removed', 'team_memberships', v_id,
      jsonb_build_object('team_id', p_team, 'athlete_id', p_athlete, 'reason', left(p_reason, 200)));
  end if;
end $$;
revoke all on function public.te_leave_team(uuid, uuid, text) from public, anon, authenticated;

create or replace function public.team_join_decide(p_request uuid, p_action text, p_team uuid default null, p_note text default null)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  r       public.team_join_requests;
  v_org   uuid := public.current_org_id();
  v_note  text := nullif(left(btrim(coalesce(p_note, '')), 500), '');
  v_action text := case p_action when 'approve' then 'confirm' when 'decline' then 'remove' else p_action end;
  v_paid  numeric;
begin
  select * into r from public.team_join_requests where id = p_request for update;
  if not found or r.org_id is distinct from v_org then raise exception 'REQUEST_NOT_FOUND' using errcode = 'P0002'; end if;
  if not (public.is_admin() or public.coach_coaches_team(r.team_id)) then raise exception 'NOT_AUTHORIZED' using errcode = '42501'; end if;
  if r.status <> 'pending' then raise exception 'ALREADY_DECIDED' using errcode = 'P0001'; end if;

  if v_action = 'confirm' then
    if not public.tjr_on_team(r.team_id, r.athlete_id) then
      perform public.tp_place_internal(r.team_id, r.athlete_id, 'new player confirmed');
    end if;
    update public.team_join_requests
       set status = 'approved', placed_team_id = r.team_id, decided_by = auth.uid(), decided_at = now(), decision_note = v_note
     where id = r.id;
    return jsonb_build_object('state', 'approved', 'athlete_id', r.athlete_id, 'family_id', r.family_id, 'team_id', r.team_id);

  elsif v_action = 'move' then
    if p_team is null or p_team = r.team_id or not public.tjr_team_requestable(p_team, v_org) then
      raise exception 'TEAM_NOT_FOUND' using errcode = 'P0002';
    end if;
    perform public.te_leave_team(r.team_id, r.athlete_id, 'new player moved');
    if not public.tjr_on_team(p_team, r.athlete_id) then
      perform public.tp_place_internal(p_team, r.athlete_id, 'new player moved');
    end if;
    -- A coach who does not coach the new team leaves the confirmation to it.
    if not (public.is_admin() or public.coach_coaches_team(p_team)) then
      if exists (select 1 from public.team_join_requests x where x.athlete_id = r.athlete_id and x.team_id = p_team and x.status = 'pending') then
        update public.team_join_requests set status = 'cancelled', decided_by = auth.uid(), decided_at = now(),
               decision_note = 'merged into the open sign-up of the new team' where id = r.id;
      else
        update public.team_join_requests set team_id = p_team, moved_from_team = r.team_id, decision_note = v_note where id = r.id;
      end if;
      return jsonb_build_object('state', 'forwarded', 'athlete_id', r.athlete_id, 'family_id', r.family_id, 'team_id', p_team);
    end if;
    update public.team_join_requests set status = 'cancelled' where athlete_id = r.athlete_id and team_id = p_team and status = 'pending';
    update public.team_join_requests
       set status = 'approved', placed_team_id = p_team, moved_from_team = r.team_id,
           decided_by = auth.uid(), decided_at = now(), decision_note = v_note
     where id = r.id;
    return jsonb_build_object('state', 'moved', 'athlete_id', r.athlete_id, 'family_id', r.family_id, 'team_id', p_team);

  elsif v_action = 'remove' then
    perform public.te_leave_team(r.team_id, r.athlete_id, 'new player removed');
    -- Undo the sign-up's own registration and its invoice when nothing was paid.
    if r.registration_id is not null and not exists (
         select 1 from public.team_memberships tm join public.registrations g on g.id = r.registration_id
          where tm.athlete_id = r.athlete_id and tm.status <> 'inactive' and public.tp_is_program_team(tm.team_id, g.program_id)) then
      perform set_config('app.club_approval', 'on', true);
      update public.registrations set status = 'cancelled', cancelled_at = now(), cancelled_by = auth.uid(),
             cancellation_reason = 'new player removed by the club'
       where id = r.registration_id and status::text <> 'cancelled';
      perform set_config('app.club_approval', 'off', true);
      if r.invoice_id is not null then
        select coalesce(sum(p.amount_chf), 0) into v_paid from public.payments p
         where p.invoice_id = r.invoice_id and p.status::text = 'succeeded';
        if v_paid = 0 then
          update public.invoices set status = 'cancelled', cancelled_at = now(), cancel_reason = 'new player removed by the club'
           where id = r.invoice_id and status::text in ('sent', 'pending', 'overdue');
        end if;
      end if;
    end if;
    update public.team_join_requests set status = 'declined', decided_by = auth.uid(), decided_at = now(), decision_note = v_note
     where id = r.id;
    return jsonb_build_object('state', 'declined', 'athlete_id', r.athlete_id, 'family_id', r.family_id, 'team_id', r.team_id);
  end if;
  raise exception 'INVALID_ACTION' using errcode = 'P0001';
end $$;
revoke all on function public.team_join_decide(uuid, text, uuid, text) from public, anon;
grant execute on function public.team_join_decide(uuid, text, uuid, text) to authenticated;

-- ---------------------------------------------------------------------------
-- 7. Privacy until confirmed: message channels and carpool need a confirmed
--    child on the team. Calendar, team name and coaches stay visible.
-- ---------------------------------------------------------------------------
create or replace function public.guardian_has_confirmed_athlete_on_team(p_team uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select p_team is not null and exists (
    select 1
      from public.team_memberships tm
      join public.athletes a on a.id = tm.athlete_id
      join public.family_members fm on fm.family_id = a.family_id
     where tm.team_id = p_team and tm.status <> 'inactive' and fm.profile_id = auth.uid()
       and not public.te_unconfirmed(tm.athlete_id, tm.team_id));
$$;
revoke all on function public.guardian_has_confirmed_athlete_on_team(uuid) from public, anon;
grant execute on function public.guardian_has_confirmed_athlete_on_team(uuid) to authenticated, service_role;

create or replace function public.msg_scope_guardian(p_team uuid, p_program uuid, p_edition uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select (p_team is not null and public.guardian_has_confirmed_athlete_on_team(p_team))
      or (p_program is not null and exists (
            select 1 from public.registrations r
              join public.athletes a on a.id = r.athlete_id
              join public.family_members fm on fm.family_id = a.family_id
             where r.program_id = p_program and r.status <> 'cancelled' and fm.profile_id = auth.uid()
               and r.org_id = public.current_org_id()
               and not exists (select 1 from public.team_join_requests q
                                where q.athlete_id = a.id and q.status = 'pending'
                                  and public.tp_is_program_team(q.team_id, p_program))))
      or (p_edition is not null and exists (
            select 1 from public.registrations r
              join public.athletes a on a.id = r.athlete_id
              join public.family_members fm on fm.family_id = a.family_id
             where r.camp_edition_id = p_edition and r.status <> 'cancelled' and fm.profile_id = auth.uid()
               and r.org_id = public.current_org_id()));
$$;

create or replace function public.carpool_guardian_on_roster(p_event uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select exists (
    select 1 from public.events e
     where e.id = p_event and e.org_id = public.current_org_id()
       and (
         (e.team_id is not null and public.guardian_has_confirmed_athlete_on_team(e.team_id))
         or exists (select 1 from public.event_rsvps r
                      join public.athletes a on a.id = r.athlete_id
                      join public.family_members fm on fm.family_id = a.family_id
                     where r.event_id = e.id and fm.profile_id = auth.uid()
                       and (e.team_id is null or not public.te_unconfirmed(a.id, e.team_id)))
       ));
$$;

-- ---------------------------------------------------------------------------
-- 8. Payment status lists
-- ---------------------------------------------------------------------------
-- Parent: what each child's team enrolment still owes.
create or replace function public.my_enrolment_payments()
returns table (athlete_id uuid, program_id uuid, program_name text, invoice_id uuid, invoice_number text,
               payment_status text, amount_open numeric, total numeric, currency text, due_date date)
language sql
stable
security definer
set search_path = public
as $$
  select g.athlete_id, g.program_id, p.name::text, i.id, i.number::text,
         public.te_payment_status(i.id), coalesce(public.club_request_invoice_open(i.id), 0), i.total_chf, i.currency::text, i.due_date
    from public.registrations g
    join public.programs p on p.id = g.program_id
    left join public.invoices i on i.id = g.invoice_id
   where g.org_id = public.current_org_id() and g.camp_edition_id is null
     and g.status::text in ('confirmed', 'pending')
     and public.is_guardian_of_athlete(g.athlete_id)
     and public.te_is_club_team_program(g.program_id)
     and public.te_payment_status(i.id) is not null;
$$;
revoke all on function public.my_enrolment_payments() from public, anon;
grant execute on function public.my_enrolment_payments() to authenticated;

-- Admin + finance: enrolled players who have not paid in full.
create or replace function public.unpaid_enrolled_players()
returns table (athlete_id uuid, first_name text, last_name text, family_id uuid, family_name text,
               program_id uuid, program_name text, teams text, invoice_id uuid, invoice_number text,
               payment_status text, amount_open numeric, total numeric, currency text, due_date date)
language plpgsql
stable
security definer
set search_path = public
as $$
declare v_org uuid := public.current_org_id();
begin
  if v_org is null or not public.is_finance() then raise exception 'NOT_AUTHORIZED' using errcode = '42501'; end if;
  return query
    select a.id, a.first_name::text, a.last_name::text, a.family_id, f.name::text, p.id, p.name::text,
           (select string_agg(t.name::text, ', ' order by t.name) from public.team_memberships tm join public.teams t on t.id = tm.team_id
             where tm.athlete_id = a.id and tm.status <> 'inactive' and public.tp_is_program_team(t.id, p.id)),
           i.id, i.number::text, public.te_payment_status(i.id), coalesce(public.club_request_invoice_open(i.id), 0),
           i.total_chf, i.currency::text, i.due_date
      from public.registrations g
      join public.athletes a on a.id = g.athlete_id
      join public.programs p on p.id = g.program_id
      join public.invoices i on i.id = g.invoice_id
      left join public.families f on f.id = a.family_id
     where g.org_id = v_org and g.camp_edition_id is null and g.status::text = 'confirmed'
       and public.te_is_club_team_program(g.program_id)
       and public.te_payment_status(i.id) in ('due', 'partly_paid', 'overdue')
     order by i.due_date nulls last, a.last_name, a.first_name;
end $$;
revoke all on function public.unpaid_enrolled_players() from public, anon;
grant execute on function public.unpaid_enrolled_players() to authenticated;

-- ---------------------------------------------------------------------------
-- 9. Children stuck because of payment (old rule): list, then release on yes.
-- ---------------------------------------------------------------------------
create or replace function public.enrolment_stuck_list()
returns table (registration_id uuid, athlete_id uuid, first_name text, last_name text, family_name text,
               program_id uuid, program_name text, team_id uuid, team_name text, payment_status text,
               amount_open numeric, currency text, registered_at timestamptz)
language plpgsql
stable
security definer
set search_path = public
as $$
declare v_org uuid := public.current_org_id();
begin
  if v_org is null or not public.is_admin() then raise exception 'NOT_AUTHORIZED' using errcode = '42501'; end if;
  return query
    select g.id, a.id, a.first_name::text, a.last_name::text, f.name::text, p.id, p.name::text,
           public.tp_program_team(p.id, null), t.name::text, public.te_payment_status(g.invoice_id),
           coalesce(public.club_request_invoice_open(g.invoice_id), 0), coalesce(i.currency::text, p.currency::text), g.created_at
      from public.registrations g
      join public.athletes a on a.id = g.athlete_id
      join public.programs p on p.id = g.program_id
      left join public.families f on f.id = a.family_id
      left join public.invoices i on i.id = g.invoice_id
      left join public.teams t on t.id = public.tp_program_team(p.id, null)
     where g.org_id = v_org and g.camp_edition_id is null and g.status::text = 'pending'
       and a.archived_at is null
       and public.te_is_club_team_program(p.id)
     order by p.name, a.last_name, a.first_name;
end $$;
revoke all on function public.enrolment_stuck_list() from public, anon;
grant execute on function public.enrolment_stuck_list() to authenticated;

-- Admin releases chosen stuck registrations: confirmed -> on the team. The
-- invoice stays as it is (no charge, no new invoice).
create or replace function public.enrolment_release(p_registrations uuid[])
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare v_org uuid := public.current_org_id(); v_id uuid; done uuid[] := '{}'; skipped uuid[] := '{}';
begin
  if v_org is null or not public.is_admin() then raise exception 'NOT_AUTHORIZED' using errcode = '42501'; end if;
  if coalesce(array_length(p_registrations, 1), 0) = 0 or array_length(p_registrations, 1) > 500 then
    raise exception 'INVALID_SELECTION' using errcode = 'P0001';
  end if;
  perform set_config('app.club_approval', 'on', true);
  perform set_config('app.te_staff_release', 'on', true);
  foreach v_id in array p_registrations loop
    update public.registrations set status = 'confirmed'
     where id = v_id and org_id = v_org and status::text = 'pending' and camp_edition_id is null
       and public.te_is_club_team_program(program_id);
    if found then done := done || v_id; else skipped := skipped || v_id; end if;
  end loop;
  perform set_config('app.te_staff_release', 'off', true);
  perform set_config('app.club_approval', 'off', true);
  perform public.ca_audit(v_org, 'enrolment.released', 'registrations', null,
                          jsonb_build_object('released', to_jsonb(done), 'skipped', to_jsonb(skipped)));
  return jsonb_build_object('released', to_jsonb(done), 'skipped', to_jsonb(skipped));
end $$;
revoke all on function public.enrolment_release(uuid[]) from public, anon;
grant execute on function public.enrolment_release(uuid[]) to authenticated;

-- ---------------------------------------------------------------------------
-- 10. Admin direct placement also confirms a new player already on the team.
-- ---------------------------------------------------------------------------
create or replace function public.team_place_direct(p_team uuid, p_athletes uuid[])
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare v_org uuid := public.current_org_id(); v_id uuid; placed uuid[] := '{}'; already uuid[] := '{}'; skipped uuid[] := '{}';
begin
  if v_org is null or not public.is_admin() then raise exception 'NOT_AUTHORIZED' using errcode = '42501'; end if;
  if not exists (select 1 from public.teams where id = p_team and org_id = v_org and is_active) then
    raise exception 'TEAM_NOT_FOUND' using errcode = 'P0002';
  end if;
  if public.ta_is_selection_team(p_team) then raise exception 'SELECTION_ROSTER_MANAGED' using errcode = 'P0001'; end if;
  if coalesce(array_length(p_athletes, 1), 0) = 0 or array_length(p_athletes, 1) > 200 then
    raise exception 'INVALID_SELECTION' using errcode = 'P0001';
  end if;
  foreach v_id in array p_athletes loop
    if not exists (select 1 from public.athletes where id = v_id and org_id = v_org and archived_at is null) then
      skipped := skipped || v_id; continue;
    end if;
    if public.tjr_on_team(p_team, v_id) then
      already := already || v_id;
    else
      perform public.tp_place_internal(p_team, v_id, 'placed directly by admin');
      placed := placed || v_id;
    end if;
    update public.team_join_requests set status = 'approved', placed_team_id = p_team, decided_by = auth.uid(), decided_at = now()
     where athlete_id = v_id and team_id = p_team and status = 'pending';
  end loop;
  return jsonb_build_object('placed', to_jsonb(placed), 'already', to_jsonb(already), 'skipped', to_jsonb(skipped));
end $$;
revoke all on function public.team_place_direct(uuid, uuid[]) from public, anon;
grant execute on function public.team_place_direct(uuid, uuid[]) to authenticated;
