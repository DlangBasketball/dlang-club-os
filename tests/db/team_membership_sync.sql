-- ============================================================================
-- Team placement keeps the club membership in step (20250420107800) and
-- players read their own practice replies (20250420107700).
--
--   M. Placed on a team with a season fee -> season membership + one invoice
--      to the family ('sent', never charged), split over the months left.
--   D. Second team in the same season -> nothing new (no double billing).
--   N. Team without a fee -> no membership.
--   B. Fee already invoiced through the team's programme -> membership, no invoice.
--   S. Sponsored player -> the membership invoice is credited (sponsorship).
--   O. Season already over -> nothing created, placement still works.
--   R. Admin preview / apply for existing rosters; others refused; isolation.
--   P. Player reads own reply, not a teammate's.
-- SYNTHETIC DATA ONLY (ids …d7…). Every assertion prints PASS/FAIL.
-- ============================================================================
\set ON_ERROR_STOP on
set client_min_messages = notice;

create schema ms;
grant usage on schema ms to authenticated, anon, service_role;
create function ms.ok(p_cond boolean, p_msg text) returns void language plpgsql as $$
begin
  raise notice '%', case when coalesce(p_cond, false) then 'PASS — ' else 'FAIL — ' end || p_msg;
end $$;
create function ms.run_as(p uuid, p_sql text) returns text language plpgsql as $$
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
create function ms.n_members(p_ath uuid) returns int language sql as $$
  select count(*)::int from public.memberships where athlete_id = p_ath and kind = 'season_fee' and status <> 'cancelled';
$$;
create function ms.n_invoices(p_ath uuid) returns int language sql as $$
  select count(*)::int from public.invoices where athlete_id = p_ath and activity = 'club_membership';
$$;
grant execute on all functions in schema ms to authenticated, anon, service_role;

-- Org A (seed, admin …f1). Season S runs from 4 months ago to 8 months ahead; O ended last year.
insert into public.seasons (id, org_id, name, starts_on, ends_on, is_current) values
  ('00000000-0000-0000-0000-0000000d7501', '00000000-0000-0000-0000-000000000001', 'MS season',
   (date_trunc('month', current_date) - interval '4 months')::date, (date_trunc('month', current_date) + interval '8 months' - interval '1 day')::date, false),
  ('00000000-0000-0000-0000-0000000d7502', '00000000-0000-0000-0000-000000000001', 'MS old season',
   (date_trunc('month', current_date) - interval '24 months')::date, (date_trunc('month', current_date) - interval '12 months' - interval '1 day')::date, false);
insert into public.programs (id, org_id, slug, name, kind, price_chf, is_public, is_active, status)
values ('00000000-0000-0000-0000-0000000d7b01', '00000000-0000-0000-0000-000000000001', 'ms-team-prog', 'MS team programme', 'recurring_team', 900, false, true, 'published');
insert into public.teams (id, org_id, name, sport, season_id, season_fee, program_id) values
  ('00000000-0000-0000-0000-0000000d7d01', '00000000-0000-0000-0000-000000000001', 'MS U18', 'basketball', '00000000-0000-0000-0000-0000000d7501', 1500, null),
  ('00000000-0000-0000-0000-0000000d7d02', '00000000-0000-0000-0000-000000000001', 'MS U16', 'basketball', '00000000-0000-0000-0000-0000000d7501', 800, null),
  ('00000000-0000-0000-0000-0000000d7d03', '00000000-0000-0000-0000-000000000001', 'MS U12', 'basketball', '00000000-0000-0000-0000-0000000d7501', null, null),
  ('00000000-0000-0000-0000-0000000d7d04', '00000000-0000-0000-0000-000000000001', 'MS U14', 'basketball', '00000000-0000-0000-0000-0000000d7501', 1500, '00000000-0000-0000-0000-0000000d7b01'),
  ('00000000-0000-0000-0000-0000000d7d05', '00000000-0000-0000-0000-000000000001', 'MS Old', 'basketball', '00000000-0000-0000-0000-0000000d7502', 500, null);

-- Parent P (family F) with kids K1..K5; K4 fully sponsored; K1 has a player login PL.
insert into auth.users (id, email) values
  ('00000000-0000-0000-0000-0000000d7001', 'ms-parent@example.test'), ('00000000-0000-0000-0000-0000000d7002', 'ms-player@example.test'),
  ('b0000000-0000-0000-0000-0000000d70bb', 'ms-admin-b@example.test');
update public.profiles set org_id = '00000000-0000-0000-0000-000000000001' where id in ('00000000-0000-0000-0000-0000000d7001', '00000000-0000-0000-0000-0000000d7002');
update public.profiles set org_id = '10000000-0000-0000-0000-000000000002' where id = 'b0000000-0000-0000-0000-0000000d70bb';
insert into public.staff_roles (org_id, profile_id, role) values
  ('00000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-0000000d7001', 'parent'),
  ('10000000-0000-0000-0000-000000000002', 'b0000000-0000-0000-0000-0000000d70bb', 'admin');
insert into public.families (id, org_id, name) values ('00000000-0000-0000-0000-0000000d70f1', '00000000-0000-0000-0000-000000000001', 'Synthetic MS Family');
insert into public.family_members (family_id, profile_id, relation, is_primary) values ('00000000-0000-0000-0000-0000000d70f1', '00000000-0000-0000-0000-0000000d7001', 'guardian', true);
insert into public.athletes (id, org_id, family_id, first_name, last_name, dob, status) values
  ('00000000-0000-0000-0000-0000000d70a1', '00000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-0000000d70f1', 'Synth', 'Msone', '2009-05-01', 'active'),
  ('00000000-0000-0000-0000-0000000d70a2', '00000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-0000000d70f1', 'Synth', 'Mstwo', '2014-05-01', 'active'),
  ('00000000-0000-0000-0000-0000000d70a3', '00000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-0000000d70f1', 'Synth', 'Msthree', '2012-05-01', 'active'),
  ('00000000-0000-0000-0000-0000000d70a4', '00000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-0000000d70f1', 'Synth', 'Msfour', '2009-06-01', 'active'),
  ('00000000-0000-0000-0000-0000000d70a5', '00000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-0000000d70f1', 'Synth', 'Msfive', '2010-06-01', 'active');
update public.athletes set player_profile_id = '00000000-0000-0000-0000-0000000d7002' where id = '00000000-0000-0000-0000-0000000d70a1';
update public.athletes set sponsorship_kind = 'full', sponsorship_percent = 100, sponsorship_scope = array['all'], sponsor_name = 'Synthetic Sponsor'
 where id = '00000000-0000-0000-0000-0000000d70a4';
-- K3 already has an invoice through the MS U14 programme.
insert into public.invoices (id, org_id, number, family_id, athlete_id, description, total_chf, status, due_date, program_id)
values ('00000000-0000-0000-0000-0000000d7f01', '00000000-0000-0000-0000-000000000001', 'MS-PROG-1', '00000000-0000-0000-0000-0000000d70f1',
        '00000000-0000-0000-0000-0000000d70a3', 'Synthetic programme fee', 900, 'sent', current_date + 14, '00000000-0000-0000-0000-0000000d7b01');

-- M. K1 placed on U18 (fee 1500).
insert into public.team_memberships (org_id, team_id, athlete_id, status) values
  ('00000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-0000000d7d01', '00000000-0000-0000-0000-0000000d70a1', 'active');
select ms.ok(ms.n_members('00000000-0000-0000-0000-0000000d70a1') = 1, 'M: placement creates the season club membership');
select ms.ok((select agreed_fee = 1500 and status = 'active' and season_id = '00000000-0000-0000-0000-0000000d7501' and family_id = '00000000-0000-0000-0000-0000000d70f1'
              from public.memberships where athlete_id = '00000000-0000-0000-0000-0000000d70a1'), 'M: membership carries the team fee, season and family');
select ms.ok((select count(*) = 1 and bool_and(status = 'sent') and sum(total_chf) = 1500 from public.invoices
              where athlete_id = '00000000-0000-0000-0000-0000000d70a1' and activity = 'club_membership'), 'M: one invoice of 1500, sent (not charged)');
select ms.ok((select installment_count between 1 and 8 from public.memberships where athlete_id = '00000000-0000-0000-0000-0000000d70a1'),
             'M: instalments cover only the months left in the season');
select ms.ok(not exists (select 1 from public.payments p join public.invoices i on i.id = p.invoice_id where i.athlete_id = '00000000-0000-0000-0000-0000000d70a1'),
             'M: no payment is taken');
select ms.ok(exists (select 1 from public.audit_logs where action = 'MEMBERSHIP_ISSUED' and new_data->>'source' = 'team_placement'
                     and new_data->>'athlete_id' = '00000000-0000-0000-0000-0000000d70a1'), 'M: issue is audited with its source');

-- D. K1 also placed on U16 in the same season; status flip on U18 too.
insert into public.team_memberships (org_id, team_id, athlete_id, status) values
  ('00000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-0000000d7d02', '00000000-0000-0000-0000-0000000d70a1', 'active');
update public.team_memberships set status = 'inactive' where team_id = '00000000-0000-0000-0000-0000000d7d01' and athlete_id = '00000000-0000-0000-0000-0000000d70a1';
update public.team_memberships set status = 'active' where team_id = '00000000-0000-0000-0000-0000000d7d01' and athlete_id = '00000000-0000-0000-0000-0000000d70a1';
select ms.ok(ms.n_members('00000000-0000-0000-0000-0000000d70a1') = 1 and ms.n_invoices('00000000-0000-0000-0000-0000000d70a1') = 1,
             'D: second team / re-activation in the same season bills nothing new');

-- N. K2 on U12 (no fee).
insert into public.team_memberships (org_id, team_id, athlete_id, status) values
  ('00000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-0000000d7d03', '00000000-0000-0000-0000-0000000d70a2', 'active');
select ms.ok(ms.n_members('00000000-0000-0000-0000-0000000d70a2') = 0, 'N: team without a fee creates no membership');
select ms.ok(exists (select 1 from public.team_memberships where athlete_id = '00000000-0000-0000-0000-0000000d70a2'), 'N: player is on the team');

-- B. K3 on U14 (fee already invoiced through the programme).
insert into public.team_memberships (org_id, team_id, athlete_id, status) values
  ('00000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-0000000d7d04', '00000000-0000-0000-0000-0000000d70a3', 'active');
select ms.ok(ms.n_members('00000000-0000-0000-0000-0000000d70a3') = 1, 'B: membership recorded');
select ms.ok(ms.n_invoices('00000000-0000-0000-0000-0000000d70a3') = 0
             and (select agreed_fee = 0 from public.memberships where athlete_id = '00000000-0000-0000-0000-0000000d70a3'),
             'B: no second invoice when the programme already billed the fee');

-- S. K4 (fully sponsored) on U18.
insert into public.team_memberships (org_id, team_id, athlete_id, status) values
  ('00000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-0000000d7d01', '00000000-0000-0000-0000-0000000d70a4', 'active');
select ms.ok(ms.n_invoices('00000000-0000-0000-0000-0000000d70a4') = 1, 'S: sponsored player gets the membership invoice');
select ms.ok(exists (select 1 from public.athlete_sponsorship_entries e join public.invoices i on i.id = e.invoice_id
                      where i.athlete_id = '00000000-0000-0000-0000-0000000d70a4' and i.activity = 'club_membership' and e.voided_at is null and e.amount = 1500),
             'S: sponsorship covers the full membership fee (recorded for finance)');

-- O. K5 on a team of a finished season.
insert into public.team_memberships (org_id, team_id, athlete_id, status) values
  ('00000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-0000000d7d05', '00000000-0000-0000-0000-0000000d70a5', 'active');
select ms.ok(ms.n_members('00000000-0000-0000-0000-0000000d70a5') = 0
             and exists (select 1 from public.team_memberships where athlete_id = '00000000-0000-0000-0000-0000000d70a5'),
             'O: finished season: placement works, nothing billed');

-- R. Admin sync for existing rosters: K2's team gets a fee afterwards.
update public.teams set season_fee = 500 where id = '00000000-0000-0000-0000-0000000d7d03';
select ms.ok(ms.run_as('00000000-0000-0000-0000-0000000000f1',
  $q$select (select count(*) from jsonb_array_elements(r->'items') x where x->>'action' = 'create' and x->>'athlete_id' = '00000000-0000-0000-0000-0000000d70a2')::text
       from (select public.membership_sync_rosters('00000000-0000-0000-0000-0000000d7501', false) r) s$q$) = 'OK:1',
  'R: preview lists the player still to be linked');
select ms.ok(ms.n_members('00000000-0000-0000-0000-0000000d70a2') = 0, 'R: preview changes nothing');
select ms.ok(ms.run_as('00000000-0000-0000-0000-0000000000f1',
  $q$select (public.membership_sync_rosters('00000000-0000-0000-0000-0000000d7501', true)->>'created')$q$) = 'OK:1', 'R: apply links exactly one player');
select ms.ok(ms.n_members('00000000-0000-0000-0000-0000000d70a2') = 1 and ms.n_invoices('00000000-0000-0000-0000-0000000d70a2') = 1, 'R: K2 now member with one invoice');
select ms.ok(ms.run_as('00000000-0000-0000-0000-0000000000f1',
  $q$select (public.membership_sync_rosters('00000000-0000-0000-0000-0000000d7501', true)->>'created')$q$) = 'OK:0', 'R: running again creates nothing');
select ms.ok(ms.run_as('00000000-0000-0000-0000-0000000d7001', $q$select public.membership_sync_rosters(null, false)::text$q$) like 'ERR:%NOT_AUTHORIZED%',
             'R: a parent cannot run the sync');
select ms.ok(ms.run_as('b0000000-0000-0000-0000-0000000d70bb',
  $q$select jsonb_array_length(public.membership_sync_rosters(null, false)->'items')::text$q$) = 'OK:0', 'R: another club''s admin sees none of these players');
select ms.ok(not has_function_privilege('anon', 'public.membership_sync_rosters(uuid,boolean)', 'execute'), 'R: anonymous cannot call the sync');
select ms.ok(not has_function_privilege('authenticated', 'public.membership_auto_issue_internal(uuid,uuid)', 'execute'), 'R: internal issue not callable from the app');

-- P. Player replies.
insert into public.events (id, org_id, team_id, type, title, starts_at, ends_at) values
  ('00000000-0000-0000-0000-0000000d7e01', '00000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-0000000d7d01', 'training', null, now() + interval '1 day', now() + interval '1 day 90 minutes');
select ms.ok(ms.run_as('00000000-0000-0000-0000-0000000d7002',
  $q$select public.set_event_rsvp('00000000-0000-0000-0000-0000000d7e01', '00000000-0000-0000-0000-0000000d70a1', 'going')->>'status'$q$) = 'OK:going', 'P: player says going');
select ms.ok(ms.run_as('00000000-0000-0000-0000-0000000d7001',
  $q$select public.set_event_rsvp('00000000-0000-0000-0000-0000000d7e01', '00000000-0000-0000-0000-0000000d70a4', 'not_going')->>'status'$q$) = 'OK:not_going', 'P: parent answers for another child');
select ms.ok(ms.run_as('00000000-0000-0000-0000-0000000d7002',
  $q$select string_agg(status::text, ',') from public.event_rsvps where event_id = '00000000-0000-0000-0000-0000000d7e01'$q$) = 'OK:going',
  'P: player reads only their own reply');
select ms.ok(ms.run_as('00000000-0000-0000-0000-0000000d7002',
  $q$select public.set_event_rsvp('00000000-0000-0000-0000-0000000d7e01', '00000000-0000-0000-0000-0000000d70a4', 'going')::text$q$) like 'ERR:%',
  'P: player cannot answer for a teammate');
select ms.ok(ms.run_as('b0000000-0000-0000-0000-0000000d70bb',
  $q$select count(*)::text from public.event_rsvps where event_id = '00000000-0000-0000-0000-0000000d7e01'$q$) = 'OK:0', 'P: another club sees no replies');
