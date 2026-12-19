-- ============================================================================
-- Club teams: enrolment without payment (migration 20250420107500)
--
--   A. Team picker, no payment: on the team, registration confirmed, ONE
--      invoice, status "due"; parent sees it; admin/finance list it; coaches
--      get no amounts.
--   B. Signing up twice: still one place, one registration, one invoice.
--   C. Partly paid, overdue, then paid: always enrolled; status follows.
--   D. Club request for a team programme: enrolled on submit (system
--      approval), one invoice; submitting again adds nothing.
--   E. Privacy: a new (unconfirmed) family cannot read team channels or
--      carpool; after Confirm it can. Calendar visible from the start.
--   F. Remove an unpaid new player: off the team, sign-up and unpaid invoice
--      cancelled.
--   G. Children stuck under the old rule: listed with their team; released
--      only by an admin; no new invoice.
--   H. Selection programmes are not club team programmes.
--   X. Another club sees and changes nothing; anonymous nothing.
-- SYNTHETIC DATA ONLY (ids …c9…). Every assertion prints PASS/FAIL.
-- ============================================================================
\set ON_ERROR_STOP on
set client_min_messages = notice;

create schema te;
grant usage on schema te to authenticated, anon, service_role;
create function te.ok(p_cond boolean, p_msg text) returns void language plpgsql as $$
begin
  raise notice '%', case when coalesce(p_cond, false) then 'PASS — ' else 'FAIL — ' end || p_msg;
end $$;
create function te.run_as(p uuid, p_sql text) returns text language plpgsql as $$
declare v_msg text; v_res text;
begin
  begin
    perform set_config('request.jwt.claim.sub', coalesce(p::text, ''), true);
    execute 'set local role authenticated';
    execute p_sql into v_res;
    execute 'reset role';
    perform set_config('request.jwt.claim.sub', '', true);
    return 'OK:' || coalesce(v_res, '<null>');
  exception when others then
    get stacked diagnostics v_msg = message_text;
    execute 'reset role';
    perform set_config('request.jwt.claim.sub', '', true);
    return 'ERR:' || coalesce(v_msg, 'error');
  end;
end $$;
create function te.on_team(p_team uuid, p_athlete uuid) returns boolean language sql stable as $$
  select exists (select 1 from public.team_memberships where team_id = p_team and athlete_id = p_athlete
                    and status <> 'inactive' and left_on is null);
$$;
create function te.invoices(p_athlete uuid) returns int language sql stable as $$
  select count(*)::int from public.invoices where athlete_id = p_athlete and status::text not in ('void', 'cancelled');
$$;
grant execute on all functions in schema te to authenticated, anon, service_role;

-- People ---------------------------------------------------------------------
-- admin …f1 (seed). P1 family F1 (A1 boy 2012, A2 boy 2012). P2 family F2
-- (A3, already confirmed on the team). Coach K1 coaches the team. Finance FI.
-- Org B admin BB.
insert into auth.users (id, email) values
  ('00000000-0000-0000-0000-0000000c9001', 'te-parent1@example.test'), ('00000000-0000-0000-0000-0000000c9002', 'te-parent2@example.test'),
  ('00000000-0000-0000-0000-0000000c9011', 'te-coach1@example.test'), ('00000000-0000-0000-0000-0000000c9021', 'te-finance@example.test'),
  ('b0000000-0000-0000-0000-0000000c90bb', 'te-admin-b@example.test');
update public.profiles set org_id = '00000000-0000-0000-0000-000000000001'
 where id in ('00000000-0000-0000-0000-0000000c9001', '00000000-0000-0000-0000-0000000c9002', '00000000-0000-0000-0000-0000000c9011', '00000000-0000-0000-0000-0000000c9021');
update public.profiles set org_id = '10000000-0000-0000-0000-000000000002' where id = 'b0000000-0000-0000-0000-0000000c90bb';
insert into public.staff_roles (org_id, profile_id, role) values
  ('00000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-0000000c9001', 'parent'), ('00000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-0000000c9002', 'parent'),
  ('00000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-0000000c9011', 'coach'), ('00000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-0000000c9021', 'finance'),
  ('10000000-0000-0000-0000-000000000002', 'b0000000-0000-0000-0000-0000000c90bb', 'admin');
insert into public.coaches (id, org_id, display_name, profile_id) values
  ('00000000-0000-0000-0000-0000000c9012', '00000000-0000-0000-0000-000000000001', 'Synthetic TE Coach', '00000000-0000-0000-0000-0000000c9011');
insert into public.families (id, org_id, name) values
  ('00000000-0000-0000-0000-0000000c90f1', '00000000-0000-0000-0000-000000000001', 'Synthetic TE Family 1'),
  ('00000000-0000-0000-0000-0000000c90f2', '00000000-0000-0000-0000-000000000001', 'Synthetic TE Family 2');
insert into public.family_members (family_id, profile_id, relation, is_primary) values
  ('00000000-0000-0000-0000-0000000c90f1', '00000000-0000-0000-0000-0000000c9001', 'guardian', true),
  ('00000000-0000-0000-0000-0000000c90f2', '00000000-0000-0000-0000-0000000c9002', 'guardian', true);
insert into public.athletes (id, org_id, family_id, first_name, last_name, dob, gender, status) values
  ('00000000-0000-0000-0000-0000000c90a1', '00000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-0000000c90f1', 'Synth', 'Teone',   '2012-05-01', 'Male', 'active'),
  ('00000000-0000-0000-0000-0000000c90a2', '00000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-0000000c90f1', 'Synth', 'Tetwo',   '2012-06-01', 'Male', 'active'),
  ('00000000-0000-0000-0000-0000000c90a3', '00000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-0000000c90f2', 'Synth', 'Tethree', '2012-03-01', 'Male', 'active'),
  ('00000000-0000-0000-0000-0000000c90a4', '00000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-0000000c90f1', 'Synth', 'Tefour',  '2012-07-01', 'Male', 'active'),
  ('00000000-0000-0000-0000-0000000c90a5', '00000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-0000000c90f1', 'Synth', 'Tefive',  '2012-08-01', 'Male', 'active');

-- A priced club team programme (CHF 300) with its team, and a selection programme.
insert into public.programs (id, org_id, slug, name, kind, price_chf, is_public, is_active, status)
values ('00000000-0000-0000-0000-0000000c90b1', '00000000-0000-0000-0000-000000000001', 'te-u14', 'TE U14 season', 'recurring_team', 300, true, true, 'published');
insert into public.programs (id, org_id, slug, name, kind, price_chf, is_public, is_active, status, selection_enabled)
values ('00000000-0000-0000-0000-0000000c90b2', '00000000-0000-0000-0000-000000000001', 'te-sel', 'TE Selection', 'selection', 500, false, true, 'published', true);
insert into public.teams (id, org_id, name, sport, age_group, gender, program_id) values
  ('00000000-0000-0000-0000-0000000c90e1', '00000000-0000-0000-0000-000000000001', 'TE U14 Boys', 'basketball', 'U14', 'Boys', '00000000-0000-0000-0000-0000000c90b1');
insert into public.team_coaches (team_id, coach_id, org_id, role) values
  ('00000000-0000-0000-0000-0000000c90e1', '00000000-0000-0000-0000-0000000c9012', '00000000-0000-0000-0000-000000000001', 'head');
insert into public.events (id, org_id, team_id, type, starts_at, ends_at) values
  ('00000000-0000-0000-0000-0000000c90c1', '00000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-0000000c90e1', 'training', now() + interval '2 days', now() + interval '2 days 90 minutes');
-- Family 2's child is an established, confirmed player; the team has a channel.
insert into public.team_memberships (org_id, team_id, athlete_id, status)
values ('00000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-0000000c90e1', '00000000-0000-0000-0000-0000000c90a3', 'active');
insert into public.msg_conversations (id, org_id, kind, subject, team_id)
values ('00000000-0000-0000-0000-0000000c90d1', '00000000-0000-0000-0000-000000000001', 'channel', 'TE U14 team', '00000000-0000-0000-0000-0000000c90e1');

-- ===========================================================================
-- A. Team picker without paying
-- ===========================================================================
do $$
declare r text;
begin
  r := te.run_as('00000000-0000-0000-0000-0000000c9001', $q$select public.team_join_request('00000000-0000-0000-0000-0000000c90a1', '00000000-0000-0000-0000-0000000c90e1')::text$q$);
  perform te.ok(r like 'OK:%' and r <> 'OK:<null>', 'parent signs up without paying (' || left(r, 40) || ')');
  perform te.ok(te.on_team('00000000-0000-0000-0000-0000000c90e1', '00000000-0000-0000-0000-0000000c90a1'), 'child on the team at once');
  perform te.ok((select status::text = 'confirmed' from public.registrations where athlete_id = '00000000-0000-0000-0000-0000000c90a1' and program_id = '00000000-0000-0000-0000-0000000c90b1'),
                'registration confirmed (enrolled in the club) without payment');
  perform te.ok(te.invoices('00000000-0000-0000-0000-0000000c90a1') = 1, 'one invoice created');
  perform te.ok((select status::text = 'sent' and total_chf = 300 from public.invoices where athlete_id = '00000000-0000-0000-0000-0000000c90a1'), 'invoice sent, CHF 300, nothing charged');
  perform te.ok(not exists (select 1 from public.payments p join public.invoices i on i.id = p.invoice_id where i.athlete_id = '00000000-0000-0000-0000-0000000c90a1'), 'no payment taken automatically');
  r := te.run_as('00000000-0000-0000-0000-0000000c9001', $q$select payment_status || ':' || amount_open::text from public.my_enrolment_payments() where athlete_id = '00000000-0000-0000-0000-0000000c90a1'$q$);
  perform te.ok(r = 'OK:due:300.00', 'parent sees "payment due" and the amount (' || r || ')');
  r := te.run_as('00000000-0000-0000-0000-0000000000f1', $q$select string_agg(last_name || ':' || payment_status || ':' || coalesce(teams, '-'), ',') from public.unpaid_enrolled_players() where last_name like 'Te%'$q$);
  perform te.ok(r = 'OK:Teone:due:TE U14 Boys', 'admin list of unpaid enrolled players (' || r || ')');
  r := te.run_as('00000000-0000-0000-0000-0000000c9021', $q$select count(*)::text from public.unpaid_enrolled_players() where last_name like 'Te%'$q$);
  perform te.ok(r = 'OK:1', 'finance sees the list too');
  r := te.run_as('00000000-0000-0000-0000-0000000c9011', $q$select count(*)::text from public.unpaid_enrolled_players()$q$);
  perform te.ok(r like 'ERR:%NOT_AUTHORIZED%', 'coaches get no amounts');
  r := te.run_as('00000000-0000-0000-0000-0000000c9002', $q$select count(*)::text from public.my_enrolment_payments() where athlete_id = '00000000-0000-0000-0000-0000000c90a1'$q$);
  perform te.ok(r = 'OK:0', 'another parent sees nothing of my child''s payments');
  r := te.run_as('00000000-0000-0000-0000-0000000c9011', $q$select string_agg(last_name, ',') from public.team_join_queue()$q$);
  perform te.ok(r = 'OK:Teone', 'coach gets the "new player" notice (' || r || ')');
  r := te.run_as('00000000-0000-0000-0000-0000000c9001', $q$select count(*)::text from public.events where id = '00000000-0000-0000-0000-0000000c90c1'$q$);
  perform te.ok(r = 'OK:1', 'family sees the team calendar at once');
end $$;

-- ===========================================================================
-- B. Signing up twice
-- ===========================================================================
do $$
declare r text;
begin
  r := te.run_as('00000000-0000-0000-0000-0000000c9001', $q$select public.team_join_request('00000000-0000-0000-0000-0000000c90a1', '00000000-0000-0000-0000-0000000c90e1')::text$q$);
  perform te.ok(r like 'OK:%', 'second sign-up accepted quietly');
  perform te.ok(te.invoices('00000000-0000-0000-0000-0000000c90a1') = 1, 'still one invoice');
  perform te.ok((select count(*) = 1 from public.registrations where athlete_id = '00000000-0000-0000-0000-0000000c90a1'), 'still one registration');
  perform te.ok((select count(*) = 1 from public.team_memberships where athlete_id = '00000000-0000-0000-0000-0000000c90a1'), 'still one team place');
  perform te.ok((select count(*) = 1 from public.team_join_requests where athlete_id = '00000000-0000-0000-0000-0000000c90a1'), 'still one new-player notice');
end $$;

-- ===========================================================================
-- C. Partly paid, overdue, paid: enrolled throughout
-- ===========================================================================
do $$
declare r text; v_inv uuid;
begin
  select id into v_inv from public.invoices where athlete_id = '00000000-0000-0000-0000-0000000c90a1';
  insert into public.payments (org_id, invoice_id, amount_chf, currency, method, status)
  values ('00000000-0000-0000-0000-000000000001', v_inv, 100, 'CHF', 'bank_transfer', 'succeeded');
  update public.invoices set status = 'partially_paid' where id = v_inv and status::text <> 'partially_paid';
  r := te.run_as('00000000-0000-0000-0000-0000000c9001', $q$select payment_status || ':' || amount_open::text from public.my_enrolment_payments() where athlete_id = '00000000-0000-0000-0000-0000000c90a1'$q$);
  perform te.ok(r = 'OK:partly_paid:200.00', 'pay in part: "partly paid", 200 open (' || r || ')');
  perform te.ok(te.on_team('00000000-0000-0000-0000-0000000c90e1', '00000000-0000-0000-0000-0000000c90a1'), 'still on the team');

  update public.invoices set due_date = current_date - 10, status = 'overdue' where id = v_inv;
  r := te.run_as('00000000-0000-0000-0000-0000000c9001', $q$select payment_status from public.my_enrolment_payments() where athlete_id = '00000000-0000-0000-0000-0000000c90a1'$q$);
  perform te.ok(r = 'OK:overdue', 'late: "overdue" (' || r || ')');
  perform te.ok(te.on_team('00000000-0000-0000-0000-0000000c90e1', '00000000-0000-0000-0000-0000000c90a1')
                and (select status::text = 'confirmed' from public.registrations where athlete_id = '00000000-0000-0000-0000-0000000c90a1'),
                'overdue never removes the child');

  insert into public.payments (org_id, invoice_id, amount_chf, currency, method, status)
  values ('00000000-0000-0000-0000-000000000001', v_inv, 200, 'CHF', 'bank_transfer', 'succeeded');
  update public.invoices set status = 'paid', paid_at = now() where id = v_inv and status::text <> 'paid';
  r := te.run_as('00000000-0000-0000-0000-0000000c9001', $q$select payment_status from public.my_enrolment_payments() where athlete_id = '00000000-0000-0000-0000-0000000c90a1'$q$);
  perform te.ok(r = 'OK:paid', 'pay later in full: "paid" (' || r || ')');
  r := te.run_as('00000000-0000-0000-0000-0000000000f1', $q$select count(*)::text from public.unpaid_enrolled_players() where last_name = 'Teone'$q$);
  perform te.ok(r = 'OK:0', 'paid child leaves the unpaid list');
  perform te.ok((select count(*) = 1 from public.registrations where athlete_id = '00000000-0000-0000-0000-0000000c90a1' and status::text = 'confirmed')
                and te.invoices('00000000-0000-0000-0000-0000000c90a1') = 1, 'enrolled once, one invoice, after paying');
end $$;

-- ===========================================================================
-- D. Club request for a team programme: enrolled on submit
-- ===========================================================================
do $$
declare r text;
begin
  r := te.run_as('00000000-0000-0000-0000-0000000c9001', $q$select public.club_request_submit(jsonb_build_object('kind', 'program_registration',
         'family_id', '00000000-0000-0000-0000-0000000c90f1', 'athlete_id', '00000000-0000-0000-0000-0000000c90a2',
         'program_id', '00000000-0000-0000-0000-0000000c90b1'), '00000000-0000-0000-0000-0000000c9101')->>'enrolled'$q$);
  perform te.ok(r = 'OK:true', 'club request for a team: enrolled on submit (' || r || ')');
  perform te.ok(te.on_team('00000000-0000-0000-0000-0000000c90e1', '00000000-0000-0000-0000-0000000c90a2'), 'on the team');
  perform te.ok((select status::text = 'confirmed' from public.registrations where athlete_id = '00000000-0000-0000-0000-0000000c90a2'), 'registration confirmed, not waiting for payment');
  perform te.ok(te.invoices('00000000-0000-0000-0000-0000000c90a2') = 1, 'one invoice, as before');
  perform te.ok(exists (select 1 from public.team_join_requests where athlete_id = '00000000-0000-0000-0000-0000000c90a2' and status = 'pending'), 'new-player notice for staff');
  r := te.run_as('00000000-0000-0000-0000-0000000c9001', $q$select public.club_request_submit(jsonb_build_object('kind', 'program_registration',
         'family_id', '00000000-0000-0000-0000-0000000c90f1', 'athlete_id', '00000000-0000-0000-0000-0000000c90a2',
         'program_id', '00000000-0000-0000-0000-0000000c90b1'), '00000000-0000-0000-0000-0000000c9102')::text$q$);
  perform te.ok(te.invoices('00000000-0000-0000-0000-0000000c90a2') = 1
                and (select count(*) = 1 from public.registrations where athlete_id = '00000000-0000-0000-0000-0000000c90a2'),
                'submitting again: still one registration and one invoice (' || left(r, 50) || ')');
  r := te.run_as('00000000-0000-0000-0000-0000000c9001', $q$select public.team_join_request('00000000-0000-0000-0000-0000000c90a2', '00000000-0000-0000-0000-0000000c90e1')::text$q$);
  perform te.ok(te.invoices('00000000-0000-0000-0000-0000000c90a2') = 1, 'and then the team picker: still one invoice');
  -- The details the family entered with the sign-up are kept on enrolment.
  r := te.run_as('00000000-0000-0000-0000-0000000c9001', $q$select public.club_request_submit(jsonb_build_object('kind', 'program_registration',
         'family_id', '00000000-0000-0000-0000-0000000c90f1', 'athlete_id', '00000000-0000-0000-0000-0000000c90a5',
         'program_id', '00000000-0000-0000-0000-0000000c90b1', 'profile', jsonb_build_object('height_cm', 151, 'position_pref', 'guard')),
         '00000000-0000-0000-0000-0000000c9103')->>'enrolled'$q$);
  perform te.ok(r = 'OK:true' and (select height_cm = 151 and position_pref = 'guard' from public.athletes where id = '00000000-0000-0000-0000-0000000c90a5'),
                'enrolled with profile: height and position saved on the child (' || r || ')');
end $$;

-- ===========================================================================
-- E. Privacy until confirmed
-- ===========================================================================
do $$
declare r text; v_req uuid;
begin
  r := te.run_as('00000000-0000-0000-0000-0000000c9002', $q$select count(*)::text from public.msg_conversations where id = '00000000-0000-0000-0000-0000000c90d1'$q$);
  perform te.ok(r = 'OK:1', 'established family reads the team channel');
  r := te.run_as('00000000-0000-0000-0000-0000000c9001', $q$select count(*)::text from public.msg_conversations where id = '00000000-0000-0000-0000-0000000c90d1'$q$);
  perform te.ok(r = 'OK:0', 'new family: no team channel before confirmation');
  r := te.run_as('00000000-0000-0000-0000-0000000c9001', $q$select public.carpool_can_view('00000000-0000-0000-0000-0000000c90c1')::text$q$);
  perform te.ok(r = 'OK:false', 'new family: no carpool (other families) before confirmation');
  r := te.run_as('00000000-0000-0000-0000-0000000c9001', $q$select count(*)::text from public.athletes where id = '00000000-0000-0000-0000-0000000c90a3'$q$);
  perform te.ok(r = 'OK:0', 'new family cannot read another family''s child');
  r := te.run_as('00000000-0000-0000-0000-0000000c9001', $q$select count(*)::text from public.team_memberships where athlete_id = '00000000-0000-0000-0000-0000000c90a3'$q$);
  perform te.ok(r = 'OK:0', 'new family cannot read the roster');

  for v_req in select id from public.team_join_requests where athlete_id in ('00000000-0000-0000-0000-0000000c90a1', '00000000-0000-0000-0000-0000000c90a2') and status = 'pending' loop
    r := te.run_as('00000000-0000-0000-0000-0000000c9011', format($q$select public.team_join_decide('%s', 'confirm')->>'state'$q$, v_req));
  end loop;
  perform te.ok(r = 'OK:approved', 'coach confirms in one tap');
  r := te.run_as('00000000-0000-0000-0000-0000000c9001', $q$select count(*)::text from public.msg_conversations where id = '00000000-0000-0000-0000-0000000c90d1'$q$);
  perform te.ok(r = 'OK:1', 'after confirmation the family reads the team channel');
  r := te.run_as('00000000-0000-0000-0000-0000000c9001', $q$select public.carpool_can_view('00000000-0000-0000-0000-0000000c90c1')::text$q$);
  perform te.ok(r = 'OK:true', 'after confirmation carpool opens');
end $$;

-- ===========================================================================
-- F. Remove an unpaid new player
-- ===========================================================================
do $$
declare r text; v_req uuid; v_inv uuid;
begin
  r := te.run_as('00000000-0000-0000-0000-0000000c9001', $q$select public.team_join_request('00000000-0000-0000-0000-0000000c90a4', '00000000-0000-0000-0000-0000000c90e1')::text$q$);
  select id, invoice_id into v_req, v_inv from public.team_join_requests where athlete_id = '00000000-0000-0000-0000-0000000c90a4' and status = 'pending';
  perform te.ok(v_inv is not null, 'sign-up made its invoice');
  r := te.run_as('00000000-0000-0000-0000-0000000c9011', format($q$select public.team_join_decide('%s', 'remove')->>'state'$q$, v_req));
  perform te.ok(r = 'OK:declined' and not te.on_team('00000000-0000-0000-0000-0000000c90e1', '00000000-0000-0000-0000-0000000c90a4'), 'removed from the team');
  perform te.ok((select status::text = 'cancelled' from public.registrations where athlete_id = '00000000-0000-0000-0000-0000000c90a4')
                and (select status::text = 'cancelled' from public.invoices where id = v_inv), 'its sign-up and unpaid invoice are cancelled');
end $$;

-- ===========================================================================
-- G. Children stuck under the old rule (pending until paid)
-- ===========================================================================
alter table public.registrations disable trigger trg_registrations_zz_team_enrol_now;
insert into public.registrations (id, org_id, athlete_id, program_id, status)
values ('00000000-0000-0000-0000-0000000c9099', '00000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-0000000c90a3', '00000000-0000-0000-0000-0000000c90b1', 'pending');
alter table public.registrations enable trigger trg_registrations_zz_team_enrol_now;
delete from public.team_memberships where athlete_id = '00000000-0000-0000-0000-0000000c90a3';
do $$
declare r text; inv_before int := (select count(*) from public.invoices);
begin
  r := te.run_as('00000000-0000-0000-0000-0000000000f1', $q$select string_agg(last_name || ':' || coalesce(team_name, '-'), ',') from public.enrolment_stuck_list() where last_name like 'Te%'$q$);
  perform te.ok(r = 'OK:Tethree:TE U14 Boys', 'stuck child listed with the team they chose (' || r || ')');
  perform te.ok(not te.on_team('00000000-0000-0000-0000-0000000c90e1', '00000000-0000-0000-0000-0000000c90a3'), 'listing places nobody');
  r := te.run_as('00000000-0000-0000-0000-0000000c9011', $q$select count(*)::text from public.enrolment_stuck_list()$q$);
  perform te.ok(r like 'ERR:%NOT_AUTHORIZED%', 'coaches cannot list');
  r := te.run_as('00000000-0000-0000-0000-0000000c9011', $q$select public.enrolment_release(array['00000000-0000-0000-0000-0000000c9099'::uuid])::text$q$);
  perform te.ok(r like 'ERR:%NOT_AUTHORIZED%', 'coaches cannot release');
  r := te.run_as('00000000-0000-0000-0000-0000000000f1', $q$select public.enrolment_release(array['00000000-0000-0000-0000-0000000c9099'::uuid])::text$q$);
  perform te.ok(r like 'OK:%' and te.on_team('00000000-0000-0000-0000-0000000c90e1', '00000000-0000-0000-0000-0000000c90a3'), 'admin release: on the team (' || left(r, 60) || ')');
  perform te.ok((select count(*) from public.invoices) = inv_before, 'release creates no invoice');
  perform te.ok(not exists (select 1 from public.team_join_requests where athlete_id = '00000000-0000-0000-0000-0000000c90a3' and status = 'pending'), 'released by staff: no new-player notice');
end $$;

-- ===========================================================================
-- H. Selection is not a club team programme
-- ===========================================================================
do $$
begin
  perform te.ok(not public.te_is_club_team_program('00000000-0000-0000-0000-0000000c90b2'), 'selection programme keeps its coach decision');
  perform te.ok(public.te_is_club_team_program('00000000-0000-0000-0000-0000000c90b1'), 'club team programme enrols at once');
end $$;

-- ===========================================================================
-- X. Isolation
-- ===========================================================================
do $$
declare r text; bb uuid := 'b0000000-0000-0000-0000-0000000c90bb';
begin
  r := te.run_as(bb, $q$select count(*)::text from public.unpaid_enrolled_players() where last_name like 'Te%'$q$);
  perform te.ok(r = 'OK:0', 'other club: no unpaid list of ours');
  r := te.run_as(bb, $q$select count(*)::text from public.enrolment_stuck_list() where last_name like 'Te%'$q$);
  perform te.ok(r = 'OK:0', 'other club: no stuck list of ours');
  r := te.run_as(bb, $q$select public.enrolment_release(array['00000000-0000-0000-0000-0000000c9099'::uuid])->>'released'$q$);
  perform te.ok(r = 'OK:[]', 'other club cannot release ours');
  r := te.run_as(bb, $q$select count(*)::text from public.my_enrolment_payments()$q$);
  perform te.ok(r = 'OK:0', 'other club: no payments of ours');
  r := te.run_as(null, $q$select count(*)::text from public.unpaid_enrolled_players()$q$);
  perform te.ok(r like 'ERR:%', 'anonymous: refused');
end $$;
