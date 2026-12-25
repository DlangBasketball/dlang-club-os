-- Club teams <-> club membership.
-- A team can carry a season fee (teams.season_fee). Placing a player on such
-- a team creates the player's season club membership (memberships.kind =
-- 'season_fee') for the team's season, with one invoice to the family split
-- into the months left in the season (club instalment settings). Invoices are
-- only issued ('sent'); nothing is ever charged automatically.
-- Guards: one season membership per player and season (already a member ->
-- nothing new); a fee already invoiced through the team's programme -> the
-- membership is recorded without a second invoice; a failure never blocks the
-- placement (logged as membership.sync_failed in audit_logs).
-- Admins can preview and run the same sync for existing rosters.

alter table public.teams add column if not exists season_fee numeric(12,2);
do $$
begin
  if not exists (select 1 from pg_constraint where conname = 'teams_season_fee_chk') then
    alter table public.teams add constraint teams_season_fee_chk check (season_fee is null or (season_fee >= 0 and season_fee <= 1000000));
  end if;
end $$;
comment on column public.teams.season_fee is 'Season club membership fee for players of this team (null: no automatic membership).';

create or replace function public.sponsorship_invoice_scope(p_invoice uuid)
returns text
language plpgsql
stable
security definer
set search_path = public
as $$
declare v public.invoices;
begin
  select * into v from public.invoices where id = p_invoice;
  if not found then return null; end if;
  if to_regclass('public.shop_orders') is not null
     and exists (select 1 from public.shop_orders where invoice_id = p_invoice) then return 'shop'; end if;
  if (to_regclass('public.training_package_purchases') is not null
      and exists (select 1 from public.training_package_purchases where invoice_id = p_invoice))
     or exists (select 1 from public.training_bookings where invoice_id = p_invoice) then return 'training'; end if;
  if exists (select 1 from public.registrations where invoice_id = p_invoice and camp_edition_id is not null) then return 'camp'; end if;
  if exists (select 1 from public.program_applications where invoice_id = p_invoice) then return 'program'; end if;
  if exists (select 1 from public.payment_plan_installments i join public.payment_plans p on p.id = i.plan_id
              where i.invoice_id = p_invoice and p.kind = 'recurring') then return 'recurring'; end if;
  if exists (select 1 from public.memberships where invoice_id = p_invoice) then return 'membership'; end if;
  -- Season club membership invoices (team placement or admin issue): membership scope.
  if v.membership_id is not null and v.activity = 'club_membership' then return 'membership'; end if;
  if v.program_id is not null then
    return case when (select kind::text from public.programs where id = v.program_id) = 'camp' then 'camp' else 'season' end;
  end if;
  return null;
end $$;

-- What placing this player on this team means for their club membership.
create or replace function public.membership_team_check(p_team uuid, p_athlete uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = public
as $$
declare
  t public.teams;
  a public.athletes;
  v_mid uuid;
  v_fee numeric;
  v_base jsonb;
begin
  select * into t from public.teams where id = p_team;
  if t.id is null then return jsonb_build_object('action', 'not_found'); end if;
  select * into a from public.athletes where id = p_athlete and org_id = t.org_id;
  if a.id is null then return jsonb_build_object('action', 'not_found'); end if;
  v_base := jsonb_build_object('team_id', t.id, 'athlete_id', a.id, 'season_id', t.season_id, 'fee', t.season_fee);
  if t.season_id is null then return v_base || jsonb_build_object('action', 'no_season'); end if;
  if t.season_fee is null then return v_base || jsonb_build_object('action', 'no_fee_set'); end if;
  if a.family_id is null then return v_base || jsonb_build_object('action', 'no_family'); end if;
  select m.id into v_mid from public.memberships m
   where m.athlete_id = a.id and m.season_id = t.season_id and m.kind = 'season_fee' and m.status <> 'cancelled'
   limit 1;
  if v_mid is not null then return v_base || jsonb_build_object('action', 'already_member', 'membership_id', v_mid); end if;
  v_fee := t.season_fee;
  if t.program_id is not null and exists (
       select 1 from public.invoices i
        where i.athlete_id = a.id and i.program_id = t.program_id and i.org_id = t.org_id and i.status::text <> 'cancelled') then
    return v_base || jsonb_build_object('action', 'create', 'fee', 0, 'note', 'billed_by_programme');
  end if;
  return v_base || jsonb_build_object('action', 'create', 'fee', v_fee);
end;
$$;

-- Create the season membership (+ invoice) for a placement. Internal only.
create or replace function public.membership_auto_issue_internal(p_team uuid, p_athlete uuid)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  t        public.teams;
  se       public.seasons;
  s        public.app_settings;
  c        jsonb;
  v_org    uuid;
  v_today  date;
  v_first  date;
  v_end    date;
  v_count  int;
  v_fee    numeric;
  v_plan   jsonb;
  v_mid    uuid;
  p        jsonb;
  v_inv    public.invoices;
  v_payer  uuid;
  v_dates  date[];
  v_amounts numeric[];
  v_label  text;
  k        int := 0;
begin
  select * into t from public.teams where id = p_team;
  if t.id is null then return jsonb_build_object('action', 'not_found'); end if;
  v_org := t.org_id;
  perform pg_advisory_xact_lock(hashtextextended(p_athlete::text || ':' || coalesce(t.season_id::text, '-'), 0));
  c := public.membership_team_check(p_team, p_athlete);
  if c->>'action' <> 'create' then return c; end if;

  select * into se from public.seasons where id = t.season_id and org_id = v_org;
  select * into s from public.app_settings where org_id = v_org;
  v_today := public.ca_org_today(v_org);
  v_first := date_trunc('month', greatest(v_today, se.starts_on))::date;
  v_end := date_trunc('month', se.ends_on)::date;
  if v_first > v_end then return c || jsonb_build_object('action', 'season_over'); end if;
  v_count := least(coalesce(s.club_installment_count, 11),
                   ((extract(year from v_end) - extract(year from v_first)) * 12 + extract(month from v_end) - extract(month from v_first))::int + 1);
  v_count := greatest(v_count, 1);
  v_fee := (c->>'fee')::numeric;

  v_plan := public.membership_plan_internal(jsonb_build_object(
    'athlete_id', p_athlete, 'season_id', t.season_id, 'agreed_fee', v_fee, 'currency', public.org_currency(v_org),
    'installment_count', v_count, 'first_due_month', v_first,
    'payers', case when v_fee > 0
                   then jsonb_build_array(jsonb_build_object('kind', 'family', 'share_kind', 'percent', 'share_value', 100))
                   else '[]'::jsonb end), v_org);
  v_label := left(t.name || ' · ' || se.name, 500);

  insert into public.memberships (org_id, membership_type_id, family_id, athlete_id, valid_from, valid_until, status, price_amount,
                                  currency, created_by, season_id, kind, agreed_fee, installment_count, first_due_month, due_day,
                                  sponsored, sponsored_notes, request_id, source)
  values (v_org, null, (v_plan->>'family_id')::uuid, p_athlete,
          se.starts_on, se.ends_on, 'active', v_fee, v_plan->>'currency', auth.uid(), se.id, 'season_fee', v_fee,
          (v_plan->>'installment_count')::smallint, (v_plan->>'first_due_month')::date, (v_plan->>'due_day')::smallint,
          false, null, null, 'issue')
  returning id into v_mid;

  for p in select * from jsonb_array_elements(v_plan->'payers') loop
    k := k + 1;
    insert into public.membership_payers (org_id, membership_id, sort, payer_kind, payer_profile_id, family_id, payer_name, payer_email,
                                          share_kind, share_value, amount, currency, created_by)
    values (v_org, v_mid, k, p->>'kind', null, nullif(p->>'family_id', '')::uuid, p->>'name', p->>'email',
            p->>'share_kind', (p->>'share_value')::numeric, (p->>'amount')::numeric, v_plan->>'currency', auth.uid())
    returning id into v_payer;
    select array_agg((x->>'due_on')::date order by (x->>'seq')::int), array_agg((x->>'amount')::numeric order by (x->>'seq')::int)
      into v_dates, v_amounts from jsonb_array_elements(p->'schedule') x;
    insert into public.invoices (org_id, number, family_id, athlete_id, description, status, due_date, currency, total_chf, created_by,
                                 activity, activity_source, membership_id, charge_kind, payer_profile_id, payer_kind, payer_name)
    values (v_org, public.next_invoice_number(v_org), (p->>'family_id')::uuid, p_athlete, v_label, 'sent',
            v_dates[1], v_plan->>'currency', (p->>'amount')::numeric, auth.uid(),
            'club_membership', 'set', v_mid, 'season_fee', null, p->>'kind', left(p->>'name', 140))
    returning * into v_inv;
    insert into public.invoice_items (org_id, invoice_id, description, quantity, unit_price_chf, amount_chf)
    values (v_org, v_inv.id, v_label, 1, (p->>'amount')::numeric, (p->>'amount')::numeric);
    update public.membership_payers set invoice_id = v_inv.id where id = v_payer;
    if cardinality(v_dates) >= 2 then
      perform public.plan_create_internal(v_inv, v_dates, v_amounts, 0, 'season', 'club_season');
    end if;
  end loop;

  perform public.money_audit(v_org, 'MEMBERSHIP_ISSUED', 'memberships', v_mid, null,
    jsonb_build_object('athlete_id', p_athlete, 'season_id', se.id, 'agreed_fee', v_fee, 'source', 'team_placement',
                       'team_id', t.id, 'note', c->>'note', 'installment_count', v_count));
  return c || jsonb_build_object('action', 'created', 'membership_id', v_mid);
end;
$$;

-- Placement trigger: any way a player lands on a team (family picker, coach,
-- admin, bulk placement, selection) keeps the club membership in step.
create or replace function public.team_memberships_sync_membership()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare r jsonb;
begin
  if new.status = 'inactive' then return new; end if;
  if tg_op = 'UPDATE' and old.status <> 'inactive' then return new; end if;
  begin
    r := public.membership_auto_issue_internal(new.team_id, new.athlete_id);
  exception when others then
    insert into public.audit_logs (org_id, actor_id, action, target_table, target_id, new_data)
    values (new.org_id, auth.uid(), 'membership.sync_failed', 'team_memberships', new.id,
            jsonb_build_object('team_id', new.team_id, 'athlete_id', new.athlete_id, 'error', left(sqlerrm, 300)));
  end;
  return new;
end;
$$;

drop trigger if exists trg_team_memberships_membership on public.team_memberships;
create trigger trg_team_memberships_membership
  after insert or update of status on public.team_memberships
  for each row execute function public.team_memberships_sync_membership();

-- Admin: preview (p_apply = false) or run the sync for current rosters.
create or replace function public.membership_sync_rosters(p_season uuid default null, p_apply boolean default false)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_org   uuid := public.current_org_id();
  r       record;
  res     jsonb;
  v_items jsonb := '[]'::jsonb;
  v_seen  text[] := '{}';
  v_key   text;
  v_made  int := 0;
begin
  if v_org is null or not public.is_admin() then raise exception 'NOT_AUTHORIZED' using errcode = 'P0001'; end if;
  for r in
    select tm.team_id, tm.athlete_id, t.name as team_name, t.season_id, a.first_name, a.last_name
      from public.team_memberships tm
      join public.teams t on t.id = tm.team_id and t.org_id = v_org and t.is_active
      join public.athletes a on a.id = tm.athlete_id and a.org_id = v_org
     where tm.status <> 'inactive' and (p_season is null or t.season_id = p_season)
     order by t.name, a.last_name, a.first_name
  loop
    if p_apply then
      begin
        res := public.membership_auto_issue_internal(r.team_id, r.athlete_id);
      exception when others then
        res := jsonb_build_object('action', 'failed', 'error', left(sqlerrm, 200));
      end;
      if res->>'action' = 'created' then v_made := v_made + 1; end if;
    else
      res := public.membership_team_check(r.team_id, r.athlete_id);
      v_key := r.athlete_id::text || ':' || coalesce(r.season_id::text, '-');
      if res->>'action' = 'create' and v_key = any(v_seen) then
        res := res || jsonb_build_object('action', 'already_member');
      end if;
      if res->>'action' = 'create' then v_seen := v_seen || v_key; end if;
    end if;
    v_items := v_items || jsonb_build_array(res || jsonb_build_object(
      'team_id', r.team_id, 'team_name', r.team_name, 'athlete_id', r.athlete_id,
      'athlete_name', btrim(coalesce(r.first_name, '') || ' ' || coalesce(r.last_name, ''))));
  end loop;
  return jsonb_build_object('applied', p_apply, 'created', v_made, 'items', v_items);
end;
$$;

revoke all on function public.membership_team_check(uuid, uuid) from public, anon, authenticated;
revoke all on function public.membership_auto_issue_internal(uuid, uuid) from public, anon, authenticated;
revoke all on function public.team_memberships_sync_membership() from public, anon, authenticated;
revoke all on function public.membership_sync_rosters(uuid, boolean) from public, anon;
grant execute on function public.membership_sync_rosters(uuid, boolean) to authenticated;
