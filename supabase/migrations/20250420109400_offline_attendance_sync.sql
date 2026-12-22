-- ============================================================================
-- Offline attendance sync (roadmap N20)
--
-- The coach app queues marks on the device (IndexedDB) while offline and
-- sends them later. Each mark carries:
--   key        client-generated idempotency key (uuid, one per tap)
--   client_at  when the coach tapped (device clock)
--
-- 1. team_attendance_mark_history.client_key records the key of the change
--    it wrote; unique per org. attendance_save never applies a key twice,
--    even when it arrives under a new request id.
-- 2. Last writer wins on a stale base revision: the queued mark is applied
--    when it was tapped after the other change (least(client_at, now()) >
--    marks.updated_at), else it comes back as a conflict (server value kept).
--    Saves without client_at keep the strict per-revision merge.
-- 3. Unchanged: tenant + access check first (ta_event_for_write: org of the
--    session user, coach_can_run / team coach), request-id replay, sheet lock.
--
-- Additive and idempotent. Rollback: re-apply attendance_save from
-- 20250420104000_team_attendance.sql; the column and index can stay.
-- ============================================================================

alter table public.team_attendance_mark_history add column if not exists client_key uuid;
create unique index if not exists uq_team_attendance_mark_history_client_key
  on public.team_attendance_mark_history (org_id, client_key) where client_key is not null;
comment on column public.team_attendance_mark_history.client_key is
  'Idempotency key of the device mark that wrote this change (offline queue, N20).';

create or replace function public.attendance_save(p_event uuid, p_marks jsonb, p_expected_version integer,
                                                  p_request_id uuid default null, p_ack_reported boolean default false)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  v_ev       public.events%rowtype;
  s          public.team_attendance_sheets%rowtype;
  m          public.team_attendance_marks%rowtype;
  v_prev     jsonb;
  v_x        jsonb;
  v_ath      uuid;
  v_status   text;
  v_base     integer;
  v_note     text;
  v_has_note boolean;
  v_rep      uuid;
  v_applied  jsonb := '[]'::jsonb;
  v_conf     jsonb := '[]'::jsonb;
  v_warn     jsonb := '[]'::jsonb;
  v_version  integer;
  v_key      uuid;
  v_at       timestamptz;
  v_hid      uuid;
begin
  v_ev := public.ta_event_for_write(p_event);
  v_prev := public.ta_replay(p_request_id, 'save');
  if v_prev is not null then return v_prev; end if;
  s := public.ta_lock_sheet(p_event);
  v_prev := public.ta_replay(p_request_id, 'save'); -- a concurrent retry finished while we waited
  if v_prev is not null then return v_prev; end if;
  if v_ev.status = 'cancelled' then raise exception 'EVENT_CANCELLED' using errcode = 'P0001'; end if;
  if s.status = 'final' then raise exception 'SHEET_FINAL' using errcode = 'P0001'; end if;
  if jsonb_typeof(coalesce(p_marks, 'null'::jsonb)) <> 'array' or jsonb_array_length(p_marks) > 200 then
    raise exception 'INVALID_MARKS' using errcode = 'P0001';
  end if;

  for v_x in select * from jsonb_array_elements(p_marks) loop
    begin
      v_ath := (v_x->>'athlete_id')::uuid;
      v_base := nullif(v_x->>'base_rev', '')::integer;
      v_key := nullif(v_x->>'key', '')::uuid;
      v_at := nullif(v_x->>'client_at', '')::timestamptz;
    exception when others then
      raise exception 'INVALID_MARKS' using errcode = 'P0001';
    end;
    v_status := v_x->>'status';
    if not public.ta_valid_status(v_status, true) then raise exception 'INVALID_STATUS' using errcode = 'P0001'; end if;
    v_has_note := v_x ? 'note';
    v_note := nullif(btrim(coalesce(v_x->>'note', '')), '');
    if length(coalesce(v_note, '')) > 500 then raise exception 'NOTE_TOO_LONG' using errcode = 'P0001'; end if;

    select * into m from public.team_attendance_marks where sheet_id = s.id and athlete_id = v_ath for update;
    if not found then raise exception 'NOT_ON_SHEET' using errcode = 'P0001'; end if;

    if m.status = v_status and (not v_has_note or m.note is not distinct from v_note) then continue; end if;
    -- Offline queue: a mark key already applied once is never applied again
    -- (lost acknowledgement, resend under another request id). The current
    -- value stands and comes back as a conflict.
    -- Last writer wins: a stale base revision only conflicts when the other
    -- change is newer than the tap on the device (client_at, never later
    -- than now()). Without client_at the strict revision check is unchanged.
    if (v_key is not null and exists (select 1 from public.team_attendance_mark_history h
                                       where h.mark_id = m.id and h.client_key = v_key))
       or (v_base is not null and m.rev > v_base and m.updated_by is distinct from auth.uid()
           and (v_at is null or least(v_at, now()) <= m.updated_at)) then
      v_conf := v_conf || jsonb_build_object('athlete_id', v_ath, 'your_status', v_status, 'current_status', m.status,
                                             'current_rev', m.rev, 'updated_by', m.updated_by,
                                             'updated_by_name', (select full_name from public.profiles where id = m.updated_by),
                                             'updated_at', m.updated_at);
      continue;
    end if;

    v_rep := case when v_status = 'unexcused' then public.ta_active_report(p_event, v_ath) end;
    update public.team_attendance_marks
       set status = v_status,
           note = case when v_has_note then v_note else note end,
           rev = rev + 1, updated_by = auth.uid(), marked_at = now(),
           reported_absence_ack = (v_rep is not null and p_ack_reported)
     where id = m.id;
    if m.status <> v_status then
      v_hid := public.ta_write_history(m, m.status, v_status, case when s.status = 'reopened' then 'reopened' else 'draft' end,
                                       null, p_request_id);
      if v_key is not null then
        update public.team_attendance_mark_history set client_key = v_key where id = v_hid;
      end if;
    end if;
    v_applied := v_applied || jsonb_build_object('athlete_id', v_ath, 'status', v_status, 'rev', m.rev + 1);
    if v_rep is not null then
      v_warn := v_warn || jsonb_build_object('code', 'REPORTED_ABSENCE', 'athlete_id', v_ath, 'report_id', v_rep,
                                             'acknowledged', p_ack_reported);
    end if;
  end loop;

  v_version := s.version;
  if jsonb_array_length(v_applied) > 0 then
    update public.team_attendance_sheets
       set version = version + 1, submitted_by = coalesce(submitted_by, auth.uid()), submitted_at = coalesce(submitted_at, now())
     where id = s.id returning version into v_version;
  end if;
  return public.ta_remember(p_request_id, 'save', s.id, jsonb_build_object(
    'ok', true, 'version', v_version, 'version_conflict', p_expected_version is distinct from s.version,
    'applied', v_applied, 'conflicts', v_conf, 'warnings', v_warn));
end;
$$;

revoke all on function public.attendance_save(uuid, jsonb, integer, uuid, boolean) from public, anon;
grant execute on function public.attendance_save(uuid, jsonb, integer, uuid, boolean) to authenticated, service_role;
