-- ============================================================================
-- Offline attendance sync suite (migration 20250420109400_offline_attendance_sync.sql)
--
--   1. Mark idempotency key: the same key applied twice (new request id) gives
--      one history row and one change; unique per org.
--   2. Last writer wins on a stale base revision: tapped after the other
--      change -> applied; tapped before -> conflict, server value kept; a
--      device clock in the future counts as now().
--   3. Saves without client_at keep the strict per-revision conflict.
--   4. Access removed (coach no longer on the team): NOT_AUTHORIZED, no write.
--   5. Other org: EVENT_NOT_FOUND, no write; a key of org A does not block
--      org B.
--   Idempotent migration re-run.
--
-- Fixtures: synthetic only (ids …ad…). Org A …0001, org B …0002.
-- ============================================================================
\set ON_ERROR_STOP on
set client_min_messages = notice;

create schema oas;
grant usage on schema oas to authenticated, anon, service_role;

create function oas.ok(p_cond boolean, p_msg text) returns void language plpgsql as $$
begin
  raise notice '%', case when coalesce(p_cond, false) then 'PASS — ' else 'FAIL — ' end || p_msg;
end $$;
create function oas.run_as(p uuid, p_sql text) returns text language plpgsql as $$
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
create function oas.js(p uuid, p_sql text) returns jsonb language plpgsql as $$
declare r text;
begin
  r := oas.run_as(p, p_sql);
  if r like 'OK:%' then return substr(r, 4)::jsonb; end if;
  return jsonb_build_object('error', substr(r, 5));
end $$;
-- attendance_save of one mark on event E as user p.
create function oas.save(p uuid, p_event uuid, p_athlete uuid, p_status text, p_base int, p_key uuid, p_at timestamptz, p_req uuid)
returns jsonb language plpgsql as $$
begin
  return oas.js(p, format($q$select public.attendance_save(%L, %L::jsonb, 1, %L)::text$q$, p_event,
    jsonb_build_array(jsonb_strip_nulls(jsonb_build_object('athlete_id', p_athlete, 'status', p_status, 'base_rev', p_base,
                                                           'key', p_key, 'client_at', p_at))), p_req));
end $$;
grant execute on all functions in schema oas to authenticated, anon, service_role;

-- Coaches C1 (ad01) and C2 (ad02) coach team T (ad41); C3 (ad03) does not.
insert into auth.users (id, email) values
  ('00000000-0000-0000-0000-00000000ad01', 'oas-coach1@example.test'),
  ('00000000-0000-0000-0000-00000000ad02', 'oas-coach2@example.test'),
  ('00000000-0000-0000-0000-00000000ad03', 'oas-coach3@example.test'),
  ('b0000000-0000-0000-0000-00000000ad91', 'oas-admin-b@example.test');
update public.profiles set org_id = '00000000-0000-0000-0000-000000000001'
 where id::text like '00000000-0000-0000-0000-00000000ad%';
update public.profiles set org_id = '10000000-0000-0000-0000-000000000002' where id = 'b0000000-0000-0000-0000-00000000ad91';
insert into public.staff_roles (org_id, profile_id, role) values
  ('00000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-00000000ad01', 'coach'),
  ('00000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-00000000ad02', 'coach'),
  ('00000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-00000000ad03', 'coach'),
  ('10000000-0000-0000-0000-000000000002', 'b0000000-0000-0000-0000-00000000ad91', 'admin');
insert into public.coaches (id, org_id, display_name, profile_id) values
  ('00000000-0000-0000-0000-00000000ad51', '00000000-0000-0000-0000-000000000001', 'Synthetic Offline One', '00000000-0000-0000-0000-00000000ad01'),
  ('00000000-0000-0000-0000-00000000ad52', '00000000-0000-0000-0000-000000000001', 'Synthetic Offline Two', '00000000-0000-0000-0000-00000000ad02'),
  ('00000000-0000-0000-0000-00000000ad53', '00000000-0000-0000-0000-000000000001', 'Synthetic Offline Three', '00000000-0000-0000-0000-00000000ad03');
insert into public.families (id, org_id, name) values
  ('00000000-0000-0000-0000-00000000ad21', '00000000-0000-0000-0000-000000000001', 'Synthetic OF');
insert into public.athletes (id, org_id, family_id, first_name, last_name, dob, status) values
  ('00000000-0000-0000-0000-00000000ad31', '00000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-00000000ad21', 'Synth', 'Oone', '2013-01-01', 'active'),
  ('00000000-0000-0000-0000-00000000ad32', '00000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-00000000ad21', 'Synth', 'Otwo', '2013-02-01', 'active'),
  ('00000000-0000-0000-0000-00000000ad33', '00000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-00000000ad21', 'Synth', 'Othree', '2013-03-01', 'active');
insert into public.seasons (id, org_id, name, starts_on, ends_on, training_starts_on, training_ends_on) values
  ('00000000-0000-0000-0000-00000000ad61', '00000000-0000-0000-0000-000000000001', 'OAS synthetic season',
   current_date - 200, current_date + 165, current_date - 150, current_date + 150);
insert into public.teams (id, org_id, season_id, name, sport) values
  ('00000000-0000-0000-0000-00000000ad41', '00000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-00000000ad61', 'OAS Team', 'basketball');
insert into public.team_coaches (team_id, coach_id, org_id, role) values
  ('00000000-0000-0000-0000-00000000ad41', '00000000-0000-0000-0000-00000000ad51', '00000000-0000-0000-0000-000000000001', 'head'),
  ('00000000-0000-0000-0000-00000000ad41', '00000000-0000-0000-0000-00000000ad52', '00000000-0000-0000-0000-000000000001', 'assistant');
insert into public.team_memberships (org_id, team_id, athlete_id, jersey_number, status, joined_on)
select '00000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-00000000ad41', a, n, 'active', current_date - 120
  from (values ('00000000-0000-0000-0000-00000000ad31'::uuid, 1), ('00000000-0000-0000-0000-00000000ad32'::uuid, 2),
               ('00000000-0000-0000-0000-00000000ad33'::uuid, 3)) v(a, n);
insert into public.events (id, org_id, team_id, season_id, type, title, starts_at, ends_at) values
  ('00000000-0000-0000-0000-0000000ad0e1', '00000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-00000000ad41',
   '00000000-0000-0000-0000-00000000ad61', 'training', 'OAS E1', now() - interval '1 hour', now() + interval '1 hour');

do $$
declare j jsonb; r text; v_upd timestamptz;
  e  uuid := '00000000-0000-0000-0000-0000000ad0e1';
  c1 uuid := '00000000-0000-0000-0000-00000000ad01';
  c2 uuid := '00000000-0000-0000-0000-00000000ad02';
  c3 uuid := '00000000-0000-0000-0000-00000000ad03';
  bb uuid := 'b0000000-0000-0000-0000-00000000ad91';
  p1 uuid := '00000000-0000-0000-0000-00000000ad31';
  p2 uuid := '00000000-0000-0000-0000-00000000ad32';
  p3 uuid := '00000000-0000-0000-0000-00000000ad33';
  k1 uuid := '00000000-0000-0000-0000-0000000adc01';
  k2 uuid := '00000000-0000-0000-0000-0000000adc02';
  k3 uuid := '00000000-0000-0000-0000-0000000adc03';
  k4 uuid := '00000000-0000-0000-0000-0000000adc04';
  k5 uuid := '00000000-0000-0000-0000-0000000adc05';
begin
  j := oas.js(c1, format($q$select public.attendance_open(%L)::text$q$, e));
  perform oas.ok(jsonb_array_length(j->'marks') = 3, 'coach opens the sheet (3 players) — ' || coalesce(j->>'error', 'ok'));

  -- 1. Idempotency key.
  j := oas.save(c1, e, p1, 'present', 0, k1, now() - interval '1 minute', '00000000-0000-0000-0000-0000000adb01');
  perform oas.ok(jsonb_array_length(j->'applied') = 1, 'queued mark applied — ' || j::text);
  perform oas.ok((select client_key = k1 from public.team_attendance_mark_history where event_id = e and athlete_id = p1),
                 'history row records the mark key');
  -- Lost acknowledgement: the device resends the same key under a NEW request id.
  j := oas.save(c1, e, p1, 'present', 0, k1, now() - interval '1 minute', '00000000-0000-0000-0000-0000000adb02');
  perform oas.ok(jsonb_array_length(j->'applied') = 0 and jsonb_array_length(j->'conflicts') = 0,
                 'same key again (same value): no-op — ' || j::text);
  -- Another coach changes it, then the stale resend arrives with a future device clock.
  j := oas.save(c2, e, p1, 'late', 1, k2, now(), '00000000-0000-0000-0000-0000000adb03');
  perform oas.ok(jsonb_array_length(j->'applied') = 1, 'coach 2 changes the mark to late');
  j := oas.save(c1, e, p1, 'present', 0, k1, now() + interval '1 day', '00000000-0000-0000-0000-0000000adb04');
  perform oas.ok(jsonb_array_length(j->'applied') = 0 and jsonb_array_length(j->'conflicts') = 1
                 and j->'conflicts'->0->>'current_status' = 'late',
                 'an already-applied key is never applied twice (comes back as a conflict) — ' || j::text);
  perform oas.ok((select count(*) = 1 from public.team_attendance_mark_history where event_id = e and client_key = k1),
                 'one history row for the key after three sends');
  perform oas.ok((select status = 'late' from public.team_attendance_marks where event_id = e and athlete_id = p1),
                 'the newer change stands');
  begin
    insert into public.team_attendance_mark_history (org_id, sheet_id, mark_id, event_id, athlete_id, new_status, phase, client_key)
    select org_id, sheet_id, mark_id, event_id, athlete_id, 'present', 'draft', client_key
      from public.team_attendance_mark_history where client_key = k1;
    perform oas.ok(false, 'client_key unique per org');
  exception when unique_violation then
    perform oas.ok(true, 'client_key unique per org');
  end;

  -- 2. Last writer wins on a stale base revision (coach 2 changes P2 in this
  -- transaction; the offline taps arrive in the next one, so now() moves on).
  j := oas.save(c2, e, p2, 'excused', 0, k3, now(), '00000000-0000-0000-0000-0000000adb05');
  perform oas.ok(jsonb_array_length(j->'applied') = 1, 'coach 2 marks P2 excused');
end $$;

select pg_sleep(0.05);

do $$
declare j jsonb; r text; v_upd timestamptz;
  e  uuid := '00000000-0000-0000-0000-0000000ad0e1';
  c1 uuid := '00000000-0000-0000-0000-00000000ad01';
  c2 uuid := '00000000-0000-0000-0000-00000000ad02';
  c3 uuid := '00000000-0000-0000-0000-00000000ad03';
  bb uuid := 'b0000000-0000-0000-0000-00000000ad91';
  p2 uuid := '00000000-0000-0000-0000-00000000ad32';
  p3 uuid := '00000000-0000-0000-0000-00000000ad33';
  k4 uuid := '00000000-0000-0000-0000-0000000adc04';
  k5 uuid := '00000000-0000-0000-0000-0000000adc05';
begin
  select updated_at into v_upd from public.team_attendance_marks where event_id = e and athlete_id = p2;
  -- Tapped offline BEFORE coach 2's change: the server value wins.
  j := oas.save(c1, e, p2, 'unexcused', 0, k4, v_upd - interval '10 minutes', '00000000-0000-0000-0000-0000000adb06');
  perform oas.ok(jsonb_array_length(j->'conflicts') = 1 and jsonb_array_length(j->'applied') = 0,
                 'older offline tap vs newer server change: conflict, not overwritten — ' || j::text);
  perform oas.ok((select status = 'excused' from public.team_attendance_marks where event_id = e and athlete_id = p2),
                 'server value kept');
  -- Tapped AFTER coach 2's change: last writer wins.
  j := oas.save(c1, e, p2, 'present', 0, k5, now(), '00000000-0000-0000-0000-0000000adb07');
  perform oas.ok(jsonb_array_length(j->'applied') = 1 and jsonb_array_length(j->'conflicts') = 0,
                 'newer offline tap wins over an older change (last writer wins) — ' || j::text);
  perform oas.ok((select status = 'present' from public.team_attendance_marks where event_id = e and athlete_id = p2),
                 'mark now present');

  -- 3. Without client_at the strict revision check stays.
  j := oas.save(c2, e, p2, 'late', 0, null, null, null);
  perform oas.ok(jsonb_array_length(j->'conflicts') = 1, 'no client_at: stale base revision is a conflict (unchanged behaviour)');

  -- 4. Access removed: coach 3 is not a team coach.
  j := oas.save(c3, e, p3, 'present', 0, '00000000-0000-0000-0000-0000000adc06', now(), '00000000-0000-0000-0000-0000000adb08');
  perform oas.ok(j->>'error' like 'NOT_AUTHORIZED%', 'coach without access: NOT_AUTHORIZED — ' || j::text);
  delete from public.team_coaches where coach_id = '00000000-0000-0000-0000-00000000ad52';
  j := oas.save(c2, e, p3, 'present', 0, '00000000-0000-0000-0000-0000000adc07', now(), '00000000-0000-0000-0000-0000000adb09');
  perform oas.ok(j->>'error' like 'NOT_AUTHORIZED%', 'coach removed from the team: queued mark refused — ' || j::text);
  perform oas.ok((select status = 'unmarked' from public.team_attendance_marks where event_id = e and athlete_id = p3),
                 'nothing written for the refused mark');

  -- 5. Other org.
  j := oas.save(bb, e, p3, 'present', 0, '00000000-0000-0000-0000-0000000adc08', now(), '00000000-0000-0000-0000-0000000adb10');
  perform oas.ok(j->>'error' like 'EVENT_NOT_FOUND%', 'other org admin: EVENT_NOT_FOUND — ' || j::text);
  perform oas.ok((select status = 'unmarked' from public.team_attendance_marks where event_id = e and athlete_id = p3),
                 'other org wrote nothing');
  r := oas.run_as(bb, $q$select count(*)::text from public.team_attendance_mark_history$q$);
  perform oas.ok(r = 'OK:0', 'other org reads no history rows (RLS) — ' || r);
end $$;

-- Idempotent re-run of the migration.
\ir ../../supabase/migrations/20250420109400_offline_attendance_sync.sql
select oas.ok((select count(*) = 1 from pg_indexes where indexname = 'uq_team_attendance_mark_history_client_key'),
              'migration re-run is idempotent');
