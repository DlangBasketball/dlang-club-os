-- ROLLBACK of supabase/migrations/20250420109820_player_messaging.sql (player portal, stream A).
-- Transaction-free on purpose: run statement by statement (psql -f) or wrap it
-- yourself. Order: 109820 rollback, then 109810, then 109800.
-- Restored bodies are the exact definitions before this migration
-- (pg_get_functiondef of a database built from the migrations up to 109799).

-- 1) Player participants and the safeguarding trigger go first.
drop trigger if exists trg_msg_minor_guardian_guard on public.msg_participants;
delete from public.msg_participants where side = 'player';

-- 2) Previous access / start functions and guards.

CREATE OR REPLACE FUNCTION public.msg_can_contact(p_target uuid)
 RETURNS boolean
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_me  uuid := auth.uid();
  v_org uuid := public.current_org_id();
begin
  if v_me is null or v_org is null or p_target is null or p_target = v_me then return false; end if;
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
end $function$;

CREATE OR REPLACE FUNCTION public.msg_can_post(p_conv uuid)
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select exists (
    select 1 from public.msg_conversations c
     where c.id = p_conv and c.org_id = public.current_org_id() and c.status = 'open'
       and public.msg_can_read(c.id)
       and (
         c.kind = 'direct'
         or public.is_admin()
         or public.msg_scope_staff(c.team_id, c.program_id, c.camp_edition_id)
         or (c.allow_replies and public.msg_setting(c.org_id, 'parent_replies_in_channels')
             and public.msg_scope_guardian(c.team_id, c.program_id, c.camp_edition_id))
       ));
$function$;

CREATE OR REPLACE FUNCTION public.msg_can_read(p_conv uuid)
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select exists (select 1 from public.msg_conversations c where c.id = p_conv and c.org_id = public.current_org_id() and public.is_admin())
      or public.msg_is_member(p_conv);
$function$;

CREATE OR REPLACE FUNCTION public.msg_conversation_audience(p_conv uuid)
 RETURNS TABLE(profile_id uuid, side text)
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
#variable_conflict use_column
declare
  v_c public.msg_conversations%rowtype;
begin
  if not public.staff_is_service_caller() then raise exception 'NOT_ALLOWED' using errcode = 'P0001'; end if;
  select * into v_c from public.msg_conversations where id = p_conv;
  if not found then return; end if;
  if v_c.kind = 'direct' then
    return query
      select p.profile_id, p.side from public.msg_participants p where p.conversation_id = p_conv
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
         or (v_c.camp_edition_id is not null and exists (select 1 from public.registrations r where r.camp_edition_id = v_c.camp_edition_id and r.athlete_id = a.id and r.status <> 'cancelled')));
  end if;
end $function$;

CREATE OR REPLACE FUNCTION public.msg_is_member(p_conv uuid)
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select exists (
    select 1 from public.msg_conversations c
     where c.id = p_conv and c.org_id = public.current_org_id()
       and (
         (c.kind = 'direct' and (
            exists (select 1 from public.msg_participants p where p.conversation_id = c.id and p.profile_id = auth.uid())
            or (c.office and public.is_finance())))
         or (c.kind = 'channel' and (public.is_admin()
               or public.msg_scope_staff(c.team_id, c.program_id, c.camp_edition_id)
               or public.msg_scope_guardian(c.team_id, c.program_id, c.camp_edition_id)))
       ));
$function$;

CREATE OR REPLACE FUNCTION public.msg_participants_guard()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  if tg_op = 'UPDATE' and (new.conversation_id <> old.conversation_id or new.profile_id <> old.profile_id
                           or new.side <> old.side or new.org_id <> old.org_id) then
    raise exception 'IMMUTABLE_PARTICIPANT' using errcode = 'P0001';
  end if;
  if new.side = 'staff' and not public.msg_profile_is_staff(new.org_id, new.profile_id) then
    raise exception 'NOT_A_STAFF_MEMBER' using errcode = 'P0001';
  end if;
  if new.side = 'family' and not public.msg_profile_is_guardian(new.org_id, new.profile_id) then
    raise exception 'NOT_A_GUARDIAN' using errcode = 'P0001';
  end if;
  return new;
end $function$;

CREATE OR REPLACE FUNCTION public.msg_same_org_guard()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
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
$function$;

CREATE OR REPLACE FUNCTION public.msg_start_direct(p_target uuid, p_body text, p_subject text DEFAULT NULL::text, p_family uuid DEFAULT NULL::uuid, p_sensitive boolean DEFAULT true)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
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
    -- family -> club office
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
      -- staff -> guardian: the family the thread is about (one the coach serves)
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

  -- Continue the open thread between the same people about the same family.
  if v_subject is null then
    select c.id into v_conv from public.msg_conversations c
     where c.org_id = v_org and c.kind = 'direct' and c.status = 'open' and c.subject is null
       and c.family_id is not distinct from v_family
       and c.office = (p_target is null)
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
end $function$;

drop trigger if exists trg_msg_conversations_org on public.msg_conversations;
CREATE TRIGGER trg_msg_conversations_org BEFORE INSERT OR UPDATE ON public.msg_conversations FOR EACH ROW EXECUTE FUNCTION msg_same_org_guard('family_id', 'team_id', 'program_id', 'camp_edition_id', 'created_by');

-- 3) New objects.
drop table if exists public.msg_deferred_notifications;
drop function if exists public.msg_athlete_is_minor(uuid);
drop function if exists public.msg_block(uuid, boolean);
drop function if exists public.msg_coach_serves_athlete(uuid, uuid);
drop function if exists public.msg_conv_blocked(uuid);
drop function if exists public.msg_minor_guardian_guard();
drop function if exists public.msg_player_allowed(uuid);
drop function if exists public.msg_player_athlete(uuid, uuid);
drop function if exists public.msg_player_contacts();
drop function if exists public.msg_player_quiet_notice(uuid);
drop function if exists public.msg_player_thread(uuid, uuid, uuid, uuid, text);
drop function if exists public.msg_purge_minor_threads(integer);
drop function if exists public.msg_quiet_recipients(uuid, uuid);
drop function if exists public.msg_scope_player(uuid, uuid, uuid);
drop function if exists public.msg_staff_blocked_for(uuid, uuid);
drop function if exists public.msg_start_direct_base(uuid, text, text, uuid, boolean);

-- 4) Columns and the side check (contract step: player-portal data only).
drop index if exists public.idx_msg_conversations_athlete;
alter table public.msg_conversations drop column if exists athlete_id;
alter table public.msg_participants drop column if exists blocked_at;
alter table public.msg_participants drop column if exists blocked_by;
alter table public.msg_participants drop constraint if exists msg_participants_side_chk;
alter table public.msg_participants add constraint msg_participants_side_chk check (side in ('staff', 'family'));
