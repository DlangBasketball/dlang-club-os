-- ============================================================================
-- 20250420109820_player_messaging.sql — Player portal, part 3: messaging
-- with safeguarding. Spec: docs/specs/2026-12-player-portal.md §3.4, §7.
--
--   * Players get a messaging identity (participant side 'player') only while
--     their account is ACTIVE and the club has the player_portal flag and
--     player_messaging_enabled on; US under-13s never (COPPA).
--   * Who a player may contact: the club office and coaches who coach them
--     (msg_coach_serves_athlete). Never other players or other parents.
--   * A direct thread with a MINOR player always includes every guardian of
--     that athlete with a login (side 'family'), enforced by a deferred
--     constraint trigger (NO_GUARDIAN); guardians of msg_conversations.athlete_id
--     can always read the thread (msg_can_read). No hidden adult <-> minor 1:1.
--   * Channels: players of the scope read; they reply when the channel allows
--     replies and player_replies_in_channels is on.
--   * Block: the player or a guardian blocks a DM (msg_block); staff then
--     cannot post there or open a new DM with that player until an admin
--     (or the blocker) unblocks.
--   * Quiet hours for minors (player_quiet_start/end): push + e-mail of staff
--     messages are deferred (msg_deferred_notifications, sent by the
--     messaging cron); the coach sees a notice (msg_player_quiet_notice).
--   * Retention: msg_purge_minor_threads() (service role, nightly) deletes
--     threads with a minor player participant N months after the last
--     message (setting, default 24, min 12), keeping threads with an open
--     report or a report resolved less than 24 months ago. Audited.
--
-- Additive and idempotent. Rollback: docs/audit/2026-12-20/fixes/rollback/
-- 20250420109820_player_messaging_rollback.sql.
-- ============================================================================

-- ---------------------------------------------------------------------------
-- 1) Columns
-- ---------------------------------------------------------------------------
alter table public.msg_conversations add column if not exists athlete_id uuid references public.athletes(id) on delete set null;
create index if not exists idx_msg_conversations_athlete on public.msg_conversations(athlete_id) where athlete_id is not null;
alter table public.msg_participants add column if not exists blocked_at timestamptz;
alter table public.msg_participants add column if not exists blocked_by uuid references public.profiles(id) on delete set null;

do $$ begin
  if exists (select 1 from pg_constraint where conname = 'msg_participants_side_chk' and conrelid = 'public.msg_participants'::regclass
             and pg_get_constraintdef(oid) not like '%player%') then
    alter table public.msg_participants drop constraint msg_participants_side_chk;
  end if;
  if not exists (select 1 from pg_constraint where conname = 'msg_participants_side_chk' and conrelid = 'public.msg_participants'::regclass) then
    alter table public.msg_participants add constraint msg_participants_side_chk check (side in ('staff', 'family', 'player'));
  end if;
end $$;

-- Same-org guard knows athlete_id.
create or replace function public.msg_same_org_guard()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  v_row jsonb := to_jsonb(new);
  v_org uuid  := (v_row->>'org_id')::uuid;
  v_col text;
  v_id  uuid;
  v_tab text;
  v_ok  boolean;
begin
  foreach v_col in array coalesce(tg_argv, '{}'::text[]) loop
    v_id := nullif(v_row->>v_col, '')::uuid;
    continue when v_id is null;
    v_tab := case v_col
      when 'profile_id'      then 'profiles'
      when 'sender_id'       then 'profiles'
      when 'created_by'      then 'profiles'
      when 'reporter_id'     then 'profiles'
      when 'author_id'       then 'profiles'
      when 'family_id'       then 'families'
      when 'team_id'         then 'teams'
      when 'program_id'      then 'programs'
      when 'camp_edition_id' then 'camp_editions'
      when 'conversation_id' then 'msg_conversations'
      when 'message_id'      then 'msg_messages'
      when 'alert_id'        then 'club_alerts'
      when 'lead_id'         then 'contact_leads'
      when 'athlete_id'      then 'athletes'
    end;
    if v_tab is null then raise exception 'msg_same_org_guard: unknown column %', v_col; end if;
    execute format('select exists (select 1 from public.%I where id = $1 and org_id = $2)', v_tab)
      into v_ok using v_id, v_org;
    if not v_ok and v_tab = 'profiles' then
      v_ok := exists (select 1 from public.org_memberships m
                       where m.profile_id = v_id and m.org_id = v_org and m.status = 'active');
    end if;
    if not v_ok then
      raise exception 'CROSS_ORG_REFERENCE: %', v_col using errcode = 'P0001';
    end if;
  end loop;
  return new;
end;
$$;
drop trigger if exists trg_msg_conversations_org on public.msg_conversations;
create trigger trg_msg_conversations_org before insert or update on public.msg_conversations
  for each row execute function public.msg_same_org_guard('family_id', 'team_id', 'program_id', 'camp_edition_id', 'created_by', 'athlete_id');

-- ---------------------------------------------------------------------------
-- 2) Identity helpers
-- ---------------------------------------------------------------------------
-- The athlete whose ACTIVE player login is p_profile in p_org (null otherwise).
create or replace function public.msg_player_athlete(p_org uuid, p_profile uuid)
returns uuid language sql stable security definer set search_path = public as $$
  select a.id from public.athletes a
    join public.player_accounts pa on pa.athlete_id = a.id and pa.profile_id = a.player_profile_id and pa.status = 'active'
   where a.org_id = p_org and a.player_profile_id = p_profile and a.archived_at is null
   limit 1;
$$;

-- May this athlete's player use messaging (flag, club switch, not US under 13)?
create or replace function public.msg_player_allowed(p_athlete uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select coalesce((
    select public.player_portal_on(a.org_id)
       and public.player_setting_bool(a.org_id, 'player_messaging_enabled', true)
       and not (public.org_requires_vpc(a.org_id) and coalesce(public.player_age_on(a.dob, public.ta_today(a.org_id)) < 13, true))
      from public.athletes a where a.id = p_athlete), false);
$$;

create or replace function public.msg_athlete_is_minor(p_athlete uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select coalesce((select coalesce(public.player_age_on(a.dob, public.ta_today(a.org_id)) < 18, true)
                     from public.athletes a where a.id = p_athlete), true);
$$;

-- Does the coach with login p_profile coach this athlete (programme session, team, booking)?
create or replace function public.msg_coach_serves_athlete(p_profile uuid, p_athlete uuid)
returns boolean language sql stable security definer set search_path = public as $$
  with c as (
    select co.id from public.coaches co join public.athletes a on a.org_id = co.org_id
     where co.profile_id = p_profile and a.id = p_athlete
  )
  select exists (
    select 1 from public.registrations r join public.program_sessions ps on ps.program_id = r.program_id
     where r.athlete_id = p_athlete and r.status <> 'cancelled' and ps.coach_id in (select id from c))
  or exists (
    select 1 from public.team_memberships tm join public.team_coaches tc on tc.team_id = tm.team_id
     where tm.athlete_id = p_athlete and tm.status <> 'inactive' and tc.coach_id in (select id from c))
  or exists (
    select 1 from public.training_bookings b
     where b.athlete_id = p_athlete and b.coach_id in (select id from c) and b.status::text <> 'cancelled');
$$;

-- Caller (an active player) is in the channel scope?
create or replace function public.msg_scope_player(p_team uuid, p_program uuid, p_edition uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select public.current_player_athlete_id() is not null
     and public.msg_player_allowed(public.current_player_athlete_id())
     and ((p_team is not null and exists (
             select 1 from public.ta_roster_on(p_team, public.ta_today(public.current_org_id())) r
              where r.athlete_id = public.current_player_athlete_id()))
       or (p_program is not null and exists (
             select 1 from public.registrations r
              where r.program_id = p_program and r.athlete_id = public.current_player_athlete_id()
                and r.status <> 'cancelled' and coalesce(r.guardian_consent_status, 'accepted') = 'accepted'))
       or (p_edition is not null and exists (
             select 1 from public.registrations r
              where r.camp_edition_id = p_edition and r.athlete_id = public.current_player_athlete_id()
                and r.status <> 'cancelled' and coalesce(r.guardian_consent_status, 'accepted') = 'accepted')));
$$;

-- Is the DM between staff and this athlete's player blocked?
create or replace function public.msg_conv_blocked(p_conv uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.msg_participants p where p.conversation_id = p_conv and p.blocked_at is not null);
$$;

-- A blocked DM with this athlete exists that this staff profile is in.
create or replace function public.msg_staff_blocked_for(p_profile uuid, p_athlete uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select exists (
    select 1 from public.msg_conversations c
     where c.athlete_id = p_athlete and c.kind = 'direct' and public.msg_conv_blocked(c.id)
       and exists (select 1 from public.msg_participants p where p.conversation_id = c.id and p.profile_id = p_profile));
$$;

-- ---------------------------------------------------------------------------
-- 3) Participant guard: side 'player' = an active player login; block
-- columns only through msg_block()
-- ---------------------------------------------------------------------------
create or replace function public.msg_participants_guard()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if tg_op = 'UPDATE' and (new.conversation_id <> old.conversation_id or new.profile_id <> old.profile_id
                           or new.side <> old.side or new.org_id <> old.org_id) then
    raise exception 'IMMUTABLE_PARTICIPANT' using errcode = 'P0001';
  end if;
  if tg_op = 'UPDATE' and (new.blocked_at is distinct from old.blocked_at or new.blocked_by is distinct from old.blocked_by)
     and coalesce(current_setting('app.msg_block', true), '') <> 'on' then
    raise exception 'NOT_ALLOWED' using errcode = 'P0001';
  end if;
  if tg_op = 'INSERT' and (new.blocked_at is not null or new.blocked_by is not null) then
    raise exception 'NOT_ALLOWED' using errcode = 'P0001';
  end if;
  if new.side = 'staff' and not public.msg_profile_is_staff(new.org_id, new.profile_id) then
    raise exception 'NOT_A_STAFF_MEMBER' using errcode = 'P0001';
  end if;
  if new.side = 'family' and not public.msg_profile_is_guardian(new.org_id, new.profile_id) then
    raise exception 'NOT_A_GUARDIAN' using errcode = 'P0001';
  end if;
  if new.side = 'player' and public.msg_player_athlete(new.org_id, new.profile_id) is null then
    raise exception 'NOT_A_PLAYER' using errcode = 'P0001';
  end if;
  return new;
end $$;

-- Safeguarding invariant (checked at commit): a direct thread with a minor
-- player participant names that athlete and has at least one guardian of the
-- athlete as a participant; a player is never in a thread about another
-- athlete; at most one player per thread.
create or replace function public.msg_minor_guardian_guard()
returns trigger language plpgsql security definer set search_path = public as $$
declare v_conv uuid := coalesce(new.conversation_id, old.conversation_id); c public.msg_conversations%rowtype; p record; n int;
begin
  select * into c from public.msg_conversations where id = v_conv;
  if not found then return null; end if;
  select count(*) into n from public.msg_participants where conversation_id = v_conv and side = 'player';
  if n = 0 then return null; end if;
  if n > 1 or c.kind <> 'direct' then raise exception 'NOT_ALLOWED' using errcode = 'P0001'; end if;
  for p in select mp.profile_id from public.msg_participants mp where mp.conversation_id = v_conv and mp.side = 'player' loop
    if c.athlete_id is null or not exists (select 1 from public.athletes a where a.id = c.athlete_id and a.player_profile_id = p.profile_id) then
      raise exception 'NOT_ALLOWED' using errcode = 'P0001';
    end if;
    if public.msg_athlete_is_minor(c.athlete_id) and not exists (
         select 1 from public.msg_participants g join public.athletes a on a.id = c.athlete_id
           join public.family_members fm on fm.family_id = a.family_id and fm.profile_id = g.profile_id
          where g.conversation_id = v_conv and g.side = 'family') then
      raise exception 'NO_GUARDIAN' using errcode = 'P0001';
    end if;
  end loop;
  return null;
end $$;
drop trigger if exists trg_msg_minor_guardian_guard on public.msg_participants;
create constraint trigger trg_msg_minor_guardian_guard after insert or delete on public.msg_participants
  deferrable initially deferred for each row execute function public.msg_minor_guardian_guard();

-- ---------------------------------------------------------------------------
-- 4) Access functions (extend; behaviour for staff and guardians unchanged)
-- ---------------------------------------------------------------------------
create or replace function public.msg_is_member(p_conv uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select exists (
    select 1 from public.msg_conversations c
     where c.id = p_conv and c.org_id = public.current_org_id()
       and (
         (c.kind = 'direct' and (
            exists (select 1 from public.msg_participants p where p.conversation_id = c.id and p.profile_id = auth.uid()
                      and (p.side <> 'player'
                           or (c.athlete_id = public.current_player_athlete_id() and public.msg_player_allowed(c.athlete_id))))
            or (c.office and public.is_finance())))
         or (c.kind = 'channel' and (public.is_admin()
               or public.msg_scope_staff(c.team_id, c.program_id, c.camp_edition_id)
               or public.msg_scope_guardian(c.team_id, c.program_id, c.camp_edition_id)
               or public.msg_scope_player(c.team_id, c.program_id, c.camp_edition_id)))
       ));
$$;

-- Readers: members, admins, and every guardian of the thread's athlete.
create or replace function public.msg_can_read(p_conv uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.msg_conversations c where c.id = p_conv and c.org_id = public.current_org_id()
                  and (public.is_admin() or (c.athlete_id is not null and public.is_guardian_of_athlete(c.athlete_id))))
      or public.msg_is_member(p_conv);
$$;

create or replace function public.msg_can_post(p_conv uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select exists (
    select 1 from public.msg_conversations c
     where c.id = p_conv and c.org_id = public.current_org_id() and c.status = 'open'
       and public.msg_can_read(c.id)
       and (
         (c.kind = 'direct' and not (public.msg_conv_blocked(c.id) and public.msg_profile_is_staff(c.org_id, auth.uid())
                                     and not public.is_admin()))
         or public.is_admin()
         or public.msg_scope_staff(c.team_id, c.program_id, c.camp_edition_id)
         or (c.allow_replies and public.msg_setting(c.org_id, 'parent_replies_in_channels')
             and public.msg_scope_guardian(c.team_id, c.program_id, c.camp_edition_id))
         or (c.allow_replies and public.player_setting_bool(c.org_id, 'player_replies_in_channels', true)
             and public.msg_scope_player(c.team_id, c.program_id, c.camp_edition_id))
       ));
$$;

-- Contact matrix + players:
--   player -> the office; coaches who coach them. Nobody else.
--   office -> players of the club; coach -> players they coach (not blocked).
--   guardians -> never a player through this path.
create or replace function public.msg_can_contact(p_target uuid)
returns boolean language plpgsql stable security definer set search_path = public as $$
declare
  v_me  uuid := auth.uid();
  v_org uuid := public.current_org_id();
  v_my_ath uuid;
  v_t_ath uuid;
begin
  if v_me is null or v_org is null or p_target is null or p_target = v_me then return false; end if;
  if not exists (select 1 from public.profiles where id = p_target and org_id = v_org and is_active)
     and not exists (select 1 from public.org_memberships m where m.profile_id = p_target and m.org_id = v_org and m.status = 'active') then
    return false;
  end if;
  v_my_ath := public.current_player_athlete_id();
  -- The caller is a player (and neither staff nor a guardian in this club).
  if v_my_ath is not null and not public.msg_profile_is_staff(v_org, v_me) and not public.msg_profile_is_guardian(v_org, v_me) then
    if not public.msg_player_allowed(v_my_ath) then return false; end if;
    if public.msg_profile_is_office(v_org, p_target) then return true; end if;
    return public.msg_profile_is_staff(v_org, p_target) and public.msg_coach_serves_athlete(p_target, v_my_ath)
       and not public.msg_staff_blocked_for(p_target, v_my_ath);
  end if;
  v_t_ath := public.msg_player_athlete(v_org, p_target);
  if v_t_ath is not null and not public.msg_profile_is_staff(v_org, p_target) and not public.msg_profile_is_guardian(v_org, p_target) then
    if not public.msg_player_allowed(v_t_ath) then return false; end if;
    if not public.msg_profile_is_staff(v_org, v_me) then return false; end if;
    if public.msg_staff_blocked_for(v_me, v_t_ath) then return false; end if;
    return public.msg_profile_is_office(v_org, v_me) or public.msg_coach_serves_athlete(v_me, v_t_ath);
  end if;
  -- Staff and guardians: the matrix of 20250420100700.
  if not exists (select 1 from public.profiles where id = p_target and org_id = v_org and is_active) then return false; end if;
  if not (public.msg_profile_is_staff(v_org, p_target) or public.msg_profile_is_guardian(v_org, p_target)) then return false; end if;
  if public.msg_profile_is_office(v_org, v_me) then return true; end if;
  if public.msg_profile_is_staff(v_org, v_me) then
    if public.msg_profile_is_staff(v_org, p_target) then return true; end if;
    return exists (
      select 1 from public.family_members fm join public.families f on f.id = fm.family_id
       where fm.profile_id = p_target and f.org_id = v_org and public.msg_coach_serves_family(v_me, f.id));
  end if;
  if public.msg_profile_is_guardian(v_org, v_me) then
    if public.msg_profile_is_office(v_org, p_target) then return true; end if;
    if public.msg_profile_is_staff(v_org, p_target) then
      return exists (
        select 1 from public.family_members fm join public.families f on f.id = fm.family_id
         where fm.profile_id = v_me and f.org_id = v_org and public.msg_coach_serves_family(p_target, f.id));
    end if;
  end if;
  return false;
end $$;

-- ---------------------------------------------------------------------------
-- 5) Starting a direct thread: player paths + the existing one
-- ---------------------------------------------------------------------------
-- Internal: open (or continue) the DM between a staff profile (null = office)
-- and an athlete's player login; minors get every guardian with a login.
create or replace function public.msg_player_thread(p_org uuid, p_athlete uuid, p_staff uuid, p_creator uuid, p_body text)
returns uuid language plpgsql security definer set search_path = public as $$
declare a public.athletes%rowtype; v_conv uuid; v_minor boolean; v_n int;
begin
  select * into a from public.athletes where id = p_athlete and org_id = p_org;
  v_minor := public.msg_athlete_is_minor(p_athlete);
  if v_minor then
    select count(*) into v_n from public.family_members fm join public.profiles pf on pf.id = fm.profile_id
     where fm.family_id = a.family_id and pf.is_active;
    if v_n = 0 then raise exception 'NO_GUARDIAN' using errcode = 'P0001'; end if;
  end if;
  select c.id into v_conv from public.msg_conversations c
   where c.org_id = p_org and c.kind = 'direct' and c.status = 'open' and c.subject is null and c.athlete_id = p_athlete
     and c.office = (p_staff is null)
     and exists (select 1 from public.msg_participants p where p.conversation_id = c.id and p.profile_id = a.player_profile_id)
     and (p_staff is null or exists (select 1 from public.msg_participants p where p.conversation_id = c.id and p.profile_id = p_staff))
   order by c.last_message_at desc limit 1;
  if v_conv is null then
    insert into public.msg_conversations (org_id, kind, subject, family_id, office, sensitive, created_by, athlete_id)
    values (p_org, 'direct', null, a.family_id, p_staff is null, true, p_creator, p_athlete)
    returning id into v_conv;
    insert into public.msg_participants (org_id, conversation_id, profile_id, side)
    values (p_org, v_conv, a.player_profile_id, 'player');
    if p_staff is not null then
      insert into public.msg_participants (org_id, conversation_id, profile_id, side) values (p_org, v_conv, p_staff, 'staff');
    end if;
  end if;
  -- Every guardian with a login (also those who joined the family later).
  if v_minor then
    insert into public.msg_participants (org_id, conversation_id, profile_id, side)
    select p_org, v_conv, fm.profile_id, 'family'
      from public.family_members fm join public.profiles pf on pf.id = fm.profile_id and pf.is_active
     where fm.family_id = a.family_id
    on conflict (conversation_id, profile_id) do nothing;
  end if;
  insert into public.msg_messages (org_id, conversation_id, sender_id, body) values (p_org, v_conv, p_creator, p_body);
  return v_conv;
end $$;

-- The previous msg_start_direct body (staff <-> family, family -> office), unchanged.
create or replace function public.msg_start_direct_base(
  p_target uuid, p_body text, p_subject text default null, p_family uuid default null, p_sensitive boolean default true)
returns uuid language plpgsql volatile security definer set search_path = public as $$
declare
  v_me        uuid := auth.uid();
  v_org       uuid := public.current_org_id();
  v_me_staff  boolean;
  v_me_guard  boolean;
  v_t_staff   boolean;
  v_family    uuid;
  v_conv      uuid;
  v_subject   text := nullif(btrim(coalesce(p_subject, '')), '');
  v_body      text := btrim(coalesce(p_body, ''));
begin
  if v_me is null or v_org is null then raise exception 'NOT_AUTHENTICATED' using errcode = 'P0001'; end if;
  if length(v_body) < 1 or length(v_body) > 5000 then raise exception 'INVALID_BODY' using errcode = 'P0001'; end if;
  if v_subject is not null and length(v_subject) > 160 then raise exception 'INVALID_SUBJECT' using errcode = 'P0001'; end if;
  v_me_staff := public.msg_profile_is_staff(v_org, v_me);
  v_me_guard := public.msg_profile_is_guardian(v_org, v_me);

  if p_target is null then
    if v_me_staff or not v_me_guard then raise exception 'NOT_ALLOWED' using errcode = 'P0001'; end if;
    if not public.msg_setting(v_org, 'parents_can_start') then raise exception 'PARENT_START_DISABLED' using errcode = 'P0001'; end if;
    select f.id into v_family from public.family_members fm join public.families f on f.id = fm.family_id
     where fm.profile_id = v_me and f.org_id = v_org and (p_family is null or f.id = p_family)
     order by fm.is_primary desc, f.created_at limit 1;
    if v_family is null then raise exception 'FAMILY_NOT_FOUND' using errcode = 'P0001'; end if;
  else
    if not public.msg_can_contact(p_target) then raise exception 'NOT_ALLOWED' using errcode = 'P0001'; end if;
    v_t_staff := public.msg_profile_is_staff(v_org, p_target);
    if v_me_staff and v_t_staff then
      v_family := null;
    elsif v_me_staff then
      select f.id into v_family from public.family_members fm join public.families f on f.id = fm.family_id
       where fm.profile_id = p_target and f.org_id = v_org and (p_family is null or f.id = p_family)
         and (public.msg_profile_is_office(v_org, v_me) or public.msg_coach_serves_family(v_me, f.id))
       order by fm.is_primary desc, f.created_at limit 1;
      if v_family is null then raise exception 'FAMILY_NOT_FOUND' using errcode = 'P0001'; end if;
    else
      if not public.msg_setting(v_org, 'parents_can_start') then raise exception 'PARENT_START_DISABLED' using errcode = 'P0001'; end if;
      select f.id into v_family from public.family_members fm join public.families f on f.id = fm.family_id
       where fm.profile_id = v_me and f.org_id = v_org and (p_family is null or f.id = p_family)
         and (public.msg_profile_is_office(v_org, p_target) or public.msg_coach_serves_family(p_target, f.id))
       order by fm.is_primary desc, f.created_at limit 1;
      if v_family is null then raise exception 'FAMILY_NOT_FOUND' using errcode = 'P0001'; end if;
    end if;
  end if;

  if v_subject is null then
    select c.id into v_conv from public.msg_conversations c
     where c.org_id = v_org and c.kind = 'direct' and c.status = 'open' and c.subject is null
       and c.family_id is not distinct from v_family
       and c.office = (p_target is null)
       and c.athlete_id is null
       and exists (select 1 from public.msg_participants p where p.conversation_id = c.id and p.profile_id = v_me)
       and (p_target is null or exists (select 1 from public.msg_participants p where p.conversation_id = c.id and p.profile_id = p_target))
       and (select count(*) from public.msg_participants p where p.conversation_id = c.id) = case when p_target is null then 1 else 2 end
     order by c.last_message_at desc limit 1;
  end if;

  if v_conv is null then
    insert into public.msg_conversations (org_id, kind, subject, family_id, office, sensitive, created_by)
      values (v_org, 'direct', v_subject, v_family, p_target is null, coalesce(p_sensitive, true), v_me)
      returning id into v_conv;
    insert into public.msg_participants (org_id, conversation_id, profile_id, side)
      values (v_org, v_conv, v_me, case when v_me_staff then 'staff' else 'family' end);
    if p_target is not null then
      insert into public.msg_participants (org_id, conversation_id, profile_id, side)
        values (v_org, v_conv, p_target, case when v_t_staff then 'staff' else 'family' end);
    end if;
  end if;

  insert into public.msg_messages (org_id, conversation_id, sender_id, body) values (v_org, v_conv, v_me, v_body);
  return v_conv;
end $$;

create or replace function public.msg_start_direct(
  p_target uuid, p_body text, p_subject text default null, p_family uuid default null, p_sensitive boolean default true)
returns uuid language plpgsql volatile security definer set search_path = public as $$
declare
  v_me   uuid := auth.uid();
  v_org  uuid := public.current_org_id();
  v_body text := btrim(coalesce(p_body, ''));
  v_my_ath uuid;
  v_t_ath uuid;
begin
  if v_me is null or v_org is null then raise exception 'NOT_AUTHENTICATED' using errcode = 'P0001'; end if;
  v_my_ath := public.current_player_athlete_id();
  -- A player writes (to the office or one of their coaches).
  if v_my_ath is not null and not public.msg_profile_is_staff(v_org, v_me) and not public.msg_profile_is_guardian(v_org, v_me) then
    if length(v_body) < 1 or length(v_body) > 5000 then raise exception 'INVALID_BODY' using errcode = 'P0001'; end if;
    if not public.msg_player_allowed(v_my_ath) then raise exception 'MESSAGING_OFF' using errcode = 'P0001'; end if;
    if p_target is not null and public.msg_staff_blocked_for(p_target, v_my_ath) then raise exception 'BLOCKED' using errcode = 'P0001'; end if;
    if p_target is not null and not public.msg_can_contact(p_target) then raise exception 'NOT_ALLOWED' using errcode = 'P0001'; end if;
    return public.msg_player_thread(v_org, v_my_ath, p_target, v_me, v_body);
  end if;
  -- Staff write to a player.
  if p_target is not null then
    v_t_ath := public.msg_player_athlete(v_org, p_target);
    if v_t_ath is not null and not public.msg_profile_is_staff(v_org, p_target) and not public.msg_profile_is_guardian(v_org, p_target) then
      if length(v_body) < 1 or length(v_body) > 5000 then raise exception 'INVALID_BODY' using errcode = 'P0001'; end if;
      if public.msg_staff_blocked_for(v_me, v_t_ath) then raise exception 'BLOCKED' using errcode = 'P0001'; end if;
      if not public.msg_can_contact(p_target) then raise exception 'NOT_ALLOWED' using errcode = 'P0001'; end if;
      return public.msg_player_thread(v_org, v_t_ath, v_me, v_me, v_body);
    end if;
    -- Pending / revoked / not allowed player logins are nobody to message.
    if exists (select 1 from public.athletes a where a.org_id = v_org and a.player_profile_id = p_target)
       and not public.msg_profile_is_staff(v_org, p_target) and not public.msg_profile_is_guardian(v_org, p_target) then
      raise exception 'NOT_ALLOWED' using errcode = 'P0001';
    end if;
  end if;
  return public.msg_start_direct_base(p_target, p_body, p_subject, p_family, p_sensitive);
end $$;

-- ---------------------------------------------------------------------------
-- 6) Block / quiet hours / contacts / audience
-- ---------------------------------------------------------------------------
-- The player or a guardian of the thread's athlete blocks (or unblocks) a
-- direct thread; an admin may unblock. Only DMs about an athlete.
create or replace function public.msg_block(p_conv uuid, p_blocked boolean)
returns jsonb language plpgsql volatile security definer set search_path = public as $$
declare c public.msg_conversations%rowtype; v_me uuid := auth.uid(); v_prev uuid; v_player uuid;
begin
  select * into c from public.msg_conversations where id = p_conv and org_id = public.current_org_id();
  if not found or not public.msg_can_read(c.id) then raise exception 'NOT_FOUND' using errcode = 'P0002'; end if;
  if c.kind <> 'direct' or c.athlete_id is null then raise exception 'NOT_ALLOWED' using errcode = 'P0001'; end if;
  if not (c.athlete_id = public.current_player_athlete_id() or public.is_guardian_of_athlete(c.athlete_id)
          or (public.is_admin() and not coalesce(p_blocked, true))) then
    raise exception 'NOT_ALLOWED' using errcode = 'P0001';
  end if;
  select profile_id, blocked_by into v_player, v_prev from public.msg_participants where conversation_id = c.id and side = 'player' limit 1;
  if v_player is null then raise exception 'NOT_ALLOWED' using errcode = 'P0001'; end if;
  perform set_config('app.msg_block', 'on', true);
  update public.msg_participants
     set blocked_at = case when p_blocked then coalesce(blocked_at, now()) end,
         blocked_by = case when p_blocked then coalesce(blocked_by, v_me) end
   where conversation_id = c.id and profile_id = v_player;
  perform set_config('app.msg_block', '', true);
  perform public.ca_audit(c.org_id, case when p_blocked then 'message.thread.block' else 'message.thread.unblock' end,
                          'msg_conversations', c.id, jsonb_build_object('athlete_id', c.athlete_id));
  return jsonb_build_object('blocked', coalesce(p_blocked, false));
end $$;

-- Would a staff message in this thread reach a minor during quiet hours?
create or replace function public.msg_player_quiet_notice(p_conv uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare c public.msg_conversations%rowtype; q record; v_tz text; v_now time; v_in boolean; v_at timestamptz;
begin
  select * into c from public.msg_conversations where id = p_conv and org_id = public.current_org_id();
  if not found or not public.msg_can_read(c.id) then raise exception 'NOT_FOUND' using errcode = 'P0002'; end if;
  if c.athlete_id is null or not public.msg_athlete_is_minor(c.athlete_id)
     or not exists (select 1 from public.msg_participants where conversation_id = c.id and side = 'player') then
    return jsonb_build_object('deferred', false, 'deliver_at', null);
  end if;
  select * into q from public.player_quiet_hours(c.org_id);
  v_tz := public.ta_tz(c.org_id);
  v_now := (now() at time zone v_tz)::time;
  v_in := case when q.quiet_start <= q.quiet_end then v_now >= q.quiet_start and v_now < q.quiet_end
               else v_now >= q.quiet_start or v_now < q.quiet_end end;
  if not v_in then return jsonb_build_object('deferred', false, 'deliver_at', null); end if;
  v_at := (((now() at time zone v_tz)::date + case when v_now >= q.quiet_end then 1 else 0 end) + q.quiet_end) at time zone v_tz;
  return jsonb_build_object('deferred', true, 'deliver_at', v_at);
end $$;

-- Staff: players they may start a DM with (names only).
create or replace function public.msg_player_contacts()
returns table (profile_id uuid, display_name text, athlete_id uuid)
language plpgsql stable security definer set search_path = public as $$
#variable_conflict use_column
declare v_me uuid := auth.uid(); v_org uuid := public.current_org_id();
begin
  if v_me is null or v_org is null or not public.msg_profile_is_staff(v_org, v_me) then return; end if;
  return query
    select a.player_profile_id, a.first_name || ' ' || left(a.last_name, 1) || '.', a.id
      from public.athletes a
      join public.player_accounts pa on pa.athlete_id = a.id and pa.profile_id = a.player_profile_id and pa.status = 'active'
     where a.org_id = v_org and a.archived_at is null and public.msg_player_allowed(a.id)
       and (public.msg_profile_is_office(v_org, v_me) or public.msg_coach_serves_athlete(v_me, a.id))
       and not public.msg_staff_blocked_for(v_me, a.id)
     order by a.first_name;
end $$;

-- Audience (service role): + guardians of the thread's athlete; + active
-- players of a channel scope (side 'player').
create or replace function public.msg_conversation_audience(p_conv uuid)
returns table (profile_id uuid, side text)
language plpgsql stable security definer set search_path = public as $$
#variable_conflict use_column
declare
  v_c public.msg_conversations%rowtype;
begin
  if not public.staff_is_service_caller() then raise exception 'NOT_ALLOWED' using errcode = 'P0001'; end if;
  select * into v_c from public.msg_conversations where id = p_conv;
  if not found then return; end if;
  if v_c.kind = 'direct' then
    return query
      select p.profile_id, p.side from public.msg_participants p
       where p.conversation_id = p_conv
         and (p.side <> 'player' or (v_c.athlete_id is not null and public.msg_player_athlete(v_c.org_id, p.profile_id) = v_c.athlete_id
                                      and public.msg_player_allowed(v_c.athlete_id)))
      union
      select sr.profile_id, 'staff' from public.staff_roles sr
       where v_c.office and sr.org_id = v_c.org_id and sr.role in ('admin', 'finance')
         and not exists (select 1 from public.msg_participants p where p.conversation_id = p_conv and p.side = 'staff');
  else
    return query
      select distinct co.profile_id, 'staff'::text from public.coaches co
       where co.org_id = v_c.org_id and co.profile_id is not null and (
         (v_c.team_id is not null and exists (select 1 from public.team_coaches tc where tc.team_id = v_c.team_id and tc.coach_id = co.id))
         or (v_c.program_id is not null and exists (select 1 from public.program_sessions ps where ps.program_id = v_c.program_id and ps.coach_id = co.id))
         or (v_c.camp_edition_id is not null and exists (
               select 1 from public.program_sessions ps join public.camp_editions e on e.program_id = ps.program_id
                where e.id = v_c.camp_edition_id and ps.coach_id = co.id)))
      union
      select distinct fm.profile_id, 'family'::text from public.athletes a
        join public.family_members fm on fm.family_id = a.family_id
       where a.org_id = v_c.org_id and (
         (v_c.team_id is not null and exists (select 1 from public.team_memberships tm where tm.team_id = v_c.team_id and tm.athlete_id = a.id and tm.status <> 'inactive'))
         or (v_c.program_id is not null and exists (select 1 from public.registrations r where r.program_id = v_c.program_id and r.athlete_id = a.id and r.status <> 'cancelled'))
         or (v_c.camp_edition_id is not null and exists (select 1 from public.registrations r where r.camp_edition_id = v_c.camp_edition_id and r.athlete_id = a.id and r.status <> 'cancelled')))
      union
      select distinct a.player_profile_id, 'player'::text from public.athletes a
        join public.player_accounts pa on pa.athlete_id = a.id and pa.profile_id = a.player_profile_id and pa.status = 'active'
       where a.org_id = v_c.org_id and a.archived_at is null and public.msg_player_allowed(a.id) and (
         (v_c.team_id is not null and exists (select 1 from public.team_memberships tm where tm.team_id = v_c.team_id and tm.athlete_id = a.id and tm.status <> 'inactive'))
         or (v_c.program_id is not null and exists (select 1 from public.registrations r where r.program_id = v_c.program_id and r.athlete_id = a.id and r.status <> 'cancelled'))
         or (v_c.camp_edition_id is not null and exists (select 1 from public.registrations r where r.camp_edition_id = v_c.camp_edition_id and r.athlete_id = a.id and r.status <> 'cancelled')));
  end if;
end $$;

-- Service role: which audience members are minor players in quiet hours now
-- (their push + e-mail are deferred until deliver_at).
create or replace function public.msg_quiet_recipients(p_conv uuid, p_sender uuid)
returns table (profile_id uuid, deliver_at timestamptz)
language plpgsql stable security definer set search_path = public as $$
#variable_conflict use_column
declare c public.msg_conversations%rowtype; q record; v_tz text; v_now time; v_in boolean; v_at timestamptz;
begin
  if not public.staff_is_service_caller() then raise exception 'NOT_ALLOWED' using errcode = 'P0001'; end if;
  select * into c from public.msg_conversations where id = p_conv;
  if not found or p_sender is null or not public.msg_profile_is_staff(c.org_id, p_sender) then return; end if;
  select * into q from public.player_quiet_hours(c.org_id);
  v_tz := public.ta_tz(c.org_id);
  v_now := (now() at time zone v_tz)::time;
  v_in := case when q.quiet_start <= q.quiet_end then v_now >= q.quiet_start and v_now < q.quiet_end
               else v_now >= q.quiet_start or v_now < q.quiet_end end;
  if not v_in then return; end if;
  v_at := (((now() at time zone v_tz)::date + case when v_now >= q.quiet_end then 1 else 0 end) + q.quiet_end) at time zone v_tz;
  return query
    select a.player_profile_id, v_at from public.athletes a
     where a.org_id = c.org_id and a.player_profile_id is not null and public.msg_athlete_is_minor(a.id)
       and a.player_profile_id in (select x.profile_id from public.msg_conversation_audience(p_conv) x where x.side = 'player');
end $$;

-- Deferred push / e-mail for minors (quiet hours). Service role only.
create table if not exists public.msg_deferred_notifications (
  id               uuid primary key default gen_random_uuid(),
  org_id           uuid not null references public.organizations(id) on delete cascade,
  conversation_id  uuid not null references public.msg_conversations(id) on delete cascade,
  profile_id       uuid not null references public.profiles(id) on delete cascade,
  deliver_after    timestamptz not null,
  delivered_at     timestamptz,
  created_at       timestamptz not null default now(),
  updated_at       timestamptz not null default now(),
  unique (conversation_id, profile_id, deliver_after)
);
create index if not exists idx_msg_deferred_org on public.msg_deferred_notifications(org_id);
create index if not exists idx_msg_deferred_due on public.msg_deferred_notifications(deliver_after) where delivered_at is null;
drop trigger if exists trg_msg_deferred_updated on public.msg_deferred_notifications;
create trigger trg_msg_deferred_updated before update on public.msg_deferred_notifications
  for each row execute function public.set_updated_at();
drop trigger if exists trg_msg_deferred_org on public.msg_deferred_notifications;
create trigger trg_msg_deferred_org before insert or update on public.msg_deferred_notifications
  for each row execute function public.msg_same_org_guard('conversation_id', 'profile_id');
alter table public.msg_deferred_notifications enable row level security;
alter table public.msg_deferred_notifications force row level security;
drop policy if exists platform_tenant_isolation on public.msg_deferred_notifications;
create policy platform_tenant_isolation on public.msg_deferred_notifications as restrictive for all
  using (org_id = (select public.current_org_id())) with check (org_id = (select public.current_org_id()));
drop policy if exists platform_suspension_guard on public.msg_deferred_notifications;
create policy platform_suspension_guard on public.msg_deferred_notifications as restrictive for all
  using (not coalesce(org_id = any ((select public.suspended_org_ids())::uuid[]), false))
  with check (not coalesce(org_id = any ((select public.suspended_org_ids())::uuid[]), false));
drop policy if exists msg_deferred_select on public.msg_deferred_notifications;
create policy msg_deferred_select on public.msg_deferred_notifications for select
  using (org_id = public.current_org_id() and public.is_admin());
drop policy if exists msg_deferred_insert on public.msg_deferred_notifications;
create policy msg_deferred_insert on public.msg_deferred_notifications for insert with check (false);
drop policy if exists msg_deferred_update on public.msg_deferred_notifications;
create policy msg_deferred_update on public.msg_deferred_notifications for update using (false) with check (false);
drop policy if exists msg_deferred_delete on public.msg_deferred_notifications;
create policy msg_deferred_delete on public.msg_deferred_notifications for delete using (false);
revoke all on public.msg_deferred_notifications from anon;
do $$ begin
  if exists (select 1 from pg_roles where rolname = 'authenticated') then
    revoke insert, update, delete on public.msg_deferred_notifications from authenticated;
    grant select on public.msg_deferred_notifications to authenticated;
    grant all on public.msg_deferred_notifications to service_role;
  end if;
end $$;

-- ---------------------------------------------------------------------------
-- 7) Retention purge (service role, nightly)
-- ---------------------------------------------------------------------------
create or replace function public.msg_purge_minor_threads(p_limit integer default 200)
returns jsonb language plpgsql volatile security definer set search_path = public as $$
declare r record; v_paths jsonb := '[]'::jsonb; n int := 0;
begin
  if not public.is_service_caller() then raise exception 'NOT_AUTHORIZED' using errcode = '42501'; end if;
  for r in
    select c.id, c.org_id from public.msg_conversations c
     where c.athlete_id is not null
       and exists (select 1 from public.msg_participants p where p.conversation_id = c.id and p.side = 'player')
       and exists (select 1 from public.athletes a where a.id = c.athlete_id
                    and coalesce(public.player_age_on(a.dob, (c.last_message_at at time zone public.ta_tz(c.org_id))::date) < 18, true))
       and c.last_message_at < now() - make_interval(months => public.player_retention_months(c.org_id))
       and not exists (select 1 from public.msg_reports rp where rp.conversation_id = c.id
                        and (rp.status = 'open' or coalesce(rp.resolved_at, rp.updated_at) > now() - interval '24 months'))
     order by c.last_message_at
     limit greatest(1, least(coalesce(p_limit, 200), 1000))
     for update of c skip locked
  loop
    v_paths := v_paths || coalesce((select jsonb_agg(x.storage_path) from public.msg_attachments x where x.conversation_id = r.id), '[]'::jsonb);
    delete from public.msg_conversations where id = r.id;
    insert into public.audit_logs (org_id, actor_id, action, target_table, target_id, new_data)
    values (r.org_id, null, 'message.thread.purged', 'msg_conversations', r.id, jsonb_build_object('reason', 'minor_retention'));
    n := n + 1;
  end loop;
  return jsonb_build_object('purged', n, 'attachment_paths', v_paths);
end $$;

-- ---------------------------------------------------------------------------
-- 8) Grants
-- ---------------------------------------------------------------------------
do $$
declare f text;
begin
  foreach f in array array[
    'public.msg_player_athlete(uuid, uuid)', 'public.msg_player_allowed(uuid)', 'public.msg_athlete_is_minor(uuid)',
    'public.msg_coach_serves_athlete(uuid, uuid)', 'public.msg_conv_blocked(uuid)', 'public.msg_staff_blocked_for(uuid, uuid)',
    'public.msg_minor_guardian_guard()', 'public.msg_player_thread(uuid, uuid, uuid, uuid, text)',
    'public.msg_start_direct_base(uuid, text, text, uuid, boolean)',
    'public.msg_quiet_recipients(uuid, uuid)', 'public.msg_purge_minor_threads(integer)'] loop
    execute format('revoke all on function %s from public, anon, authenticated', f);
    if exists (select 1 from pg_roles where rolname = 'service_role') then
      execute format('grant execute on function %s to service_role', f);
    end if;
  end loop;
  foreach f in array array[
    'public.msg_scope_player(uuid, uuid, uuid)', 'public.msg_block(uuid, boolean)',
    'public.msg_player_quiet_notice(uuid)', 'public.msg_player_contacts()'] loop
    execute format('revoke all on function %s from public, anon', f);
    if exists (select 1 from pg_roles where rolname = 'authenticated') then
      execute format('grant execute on function %s to authenticated', f);
    end if;
    if exists (select 1 from pg_roles where rolname = 'service_role') then
      execute format('grant execute on function %s to service_role', f);
    end if;
  end loop;
end $$;
