-- Rollback of 20250420109700_invite_claim_auth_email.sql.
--
-- !! ROLLING THIS BACK REOPENS B1 on a database without 20250420109300 !!
-- !! (the hotfix-alone case): any signed-in user can again write an      !!
-- !! invited address into profiles.email and claim that invitation      !!
-- !! (admin / coach / guardian, any club). Only roll back if the hotfix   !!
-- !! itself breaks sign-in, and re-apply a fixed version the same day.    !!
--
-- Transaction-free: run it inside one transaction, e.g. `psql -1 -f` (alone or
-- combined with the other rollback files of the release, newest first).
--
-- What it does:
--   * drops the profiles.email guard (trigger, function, helper);
--   * hotfix-alone case (invitations has no token_hash column): restores
--     consume_invitation() (20250420104000 body) and claim_my_invitations()
--     (20250420101400 body) verbatim, i.e. matching on profiles.email again,
--     and drops auth_confirmed_email();
--   * wave 2 case (20250420109300 applied): the function bodies are left as
--     they are. 20250420109300 defines the same confirmed-e-mail bodies for
--     consume_invitation(), claim_my_invitations(), staff_invite_accept(),
--     staff_invite_view() and msg_profile_is_office(), so they are already
--     "the previous bodies"; roll back 109300 (WAVE2-auth.md) to go further.
--   * billing_events.claimed_at is kept (nullable; the wave 2 billing webhook
--     reads it). Drop it only together with the wave 2 app rollback:
--       alter table public.billing_events drop column if exists claimed_at;
-- No data change.

drop trigger if exists trg_profiles_email_guard on public.profiles;
drop function if exists public.profiles_email_guard();
drop function if exists public.is_my_confirmed_email(citext);

do $rb$
begin
  if exists (select 1 from information_schema.columns
              where table_schema = 'public' and table_name = 'invitations' and column_name = 'token_hash') then
    raise notice '20250420109300 present: invitation bodies left as defined there (confirmed e-mail).';
    return;
  end if;

  execute $fn$
create or replace function public.consume_invitation(p_inv uuid, p_profile uuid)
returns boolean language plpgsql volatile security definer set search_path = public as $body$
declare
  v_inv   public.invitations%rowtype;
  v_email citext;
begin
  select * into v_inv from public.invitations where id = p_inv for update;
  if not found or v_inv.status <> 'pending' or v_inv.expires_at <= now() then return false; end if;
  select email into v_email from public.profiles where id = p_profile;
  if v_email is null or v_email <> v_inv.email then return false; end if;

  perform public.ensure_org_membership(p_profile, v_inv.org_id, v_inv.role);
  -- 'parent' and 'player' are not staff roles (derived from family_members /
  -- athletes.player_profile_id).
  if v_inv.role::text not in ('parent', 'player') then
    insert into public.staff_roles (org_id, profile_id, role) values (v_inv.org_id, p_profile, v_inv.role)
    on conflict (org_id, profile_id, role) do nothing;
  end if;
  if v_inv.role::text = 'player' then
    perform public.ta_link_player(v_inv.athlete_id, p_profile, v_inv.org_id);
  end if;
  if v_inv.family_id is not null
     and exists (select 1 from public.families where id = v_inv.family_id and org_id = v_inv.org_id) then
    insert into public.family_members (family_id, profile_id, relation, is_primary)
    values (v_inv.family_id, p_profile, coalesce(v_inv.relation, 'guardian'),
            not exists (select 1 from public.family_members where family_id = v_inv.family_id))
    on conflict (family_id, profile_id) do nothing;
  end if;
  if v_inv.coach_id is not null then
    update public.coaches set profile_id = p_profile where id = v_inv.coach_id and org_id = v_inv.org_id;
  end if;
  update public.profiles set org_id = v_inv.org_id where id = p_profile and org_id is null;
  update public.invitations set status = 'accepted', accepted_at = now(), accepted_by = p_profile where id = p_inv;
  return true;
end $body$;
$fn$;
  execute 'revoke all on function public.consume_invitation(uuid, uuid) from public, anon, authenticated';
  execute 'grant execute on function public.consume_invitation(uuid, uuid) to service_role';

  execute $fn$
create or replace function public.claim_my_invitations()
returns integer language plpgsql volatile security definer set search_path = public as $body$
declare
  v_me uuid := auth.uid();
  v_n  integer := 0;
  r    record;
begin
  if v_me is null then return 0; end if;
  for r in select i.id from public.invitations i
            where i.email = (select email from public.profiles where id = v_me)
              and i.status = 'pending' and i.expires_at > now()
            order by i.created_at loop
    if public.consume_invitation(r.id, v_me) then v_n := v_n + 1; end if;
  end loop;
  return v_n;
end $body$;
$fn$;
  execute 'revoke all on function public.claim_my_invitations() from public, anon';
  execute 'grant execute on function public.claim_my_invitations() to authenticated, service_role';

  execute 'drop function if exists public.auth_confirmed_email(uuid)';
end $rb$;
