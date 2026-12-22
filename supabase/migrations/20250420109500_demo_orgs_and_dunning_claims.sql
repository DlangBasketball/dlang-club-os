-- ============================================================================
-- Demo sandbox clubs (roadmap N21) + payment reminder hardening (N08).
-- Additive and idempotent.
--
-- 1. organizations.is_demo (default false). Only the platform operator sets
--    it: the service role (platform console, seed script) or a platform admin.
--    A club admin cannot set or clear it (trigger, errcode 42501).
-- 2. public.is_demo_org(org): helper for SQL guards; demo orgs get no dunning
--    (dunning_run returns enabled=false) and no usage snapshots.
-- 3. Reserved id range for demo seed data: every row the demo seed creates
--    starts with 0de3 (scripts/demo/seed-demo-clubs.sql). A demo ORG id is
--    exactly 0de3?000-0000-4000-a000-000000000000 (? = club slot 1..9).
--    public.is_reserved_demo_org_id(id) checks that pattern.
-- 4. public.demo_logins: which auth users are the demo admin / coach /
--    parent of which demo org (platform table: platform admins read, service
--    role writes). The nightly reset re-links them.
-- 5. public.platform_demo_wipe(org): deletes every row of ONE org, only when
--    the org is is_demo = true AND its id is in the reserved range AND none of
--    its profiles is a platform admin. Service role / platform admin only.
--    Keeps the organizations row, demo_logins, tenant_domains and
--    platform_audit_log. Called by public.demo_reset_org() (defined by the
--    demo seed script, staging / demo projects only) inside one transaction.
-- 6. dunning_run v2 (N08):
--    - demo orgs: nothing;
--    - an invoice with a card / TWINT / SEPA payment in progress (open
--      Checkout session, completed session waiting for a delayed method,
--      pending payment row) is skipped;
--    - unsent notices are CLAIMED by the run that returns them
--      (dunning_notices.send_claimed_at, FOR UPDATE SKIP LOCKED), so two
--      concurrent runs never e-mail the same notice twice;
--    - dunning_mark_sent releases the claim after a failed e-mail;
--    - a dry run (p_dry_run, read-only) previews even while reminders are off;
--    - BUG FIX: levels 2 and 3 are spaced like their thresholds
--      (level2_days - level1_days, level3_days - level2_days), counted from
--      the previous notice's run date (dunning_notices.notice_date). Before,
--      "one step per run" meant a second run on the same day (cron retry +
--      finance "run now") sent reminder 2 right after reminder 1 for any
--      invoice already past the level-2 threshold.
-- 7. capture_all_usage_snapshots skips demo orgs (platform usage metrics).
-- 8. email_status gains 'suppressed' (e-mails not sent for a demo org).
-- ============================================================================

-- 1) Flag ---------------------------------------------------------------------
alter table public.organizations add column if not exists is_demo boolean not null default false;
create index if not exists idx_organizations_demo on public.organizations(id) where is_demo;
comment on column public.organizations.is_demo is
  'Demo sandbox club (N21): no real e-mail/push/SMS, Stripe test mode only, no dunning, excluded from platform metrics and billing, reset nightly when its id is in the reserved demo range. Platform operator only.';

create or replace function public.organizations_is_demo_guard()
returns trigger
language plpgsql
set search_path = public
as $$
begin
  if (tg_op = 'INSERT' and coalesce(new.is_demo, false))
     or (tg_op = 'UPDATE' and new.is_demo is distinct from old.is_demo) then
    if not (public.is_service_caller() or public.is_platform_admin()) then
      raise exception 'IS_DEMO_PLATFORM_ONLY: only the platform operator can change is_demo' using errcode = '42501';
    end if;
  end if;
  return new;
end;
$$;
revoke all on function public.organizations_is_demo_guard() from public, anon, authenticated;
drop trigger if exists trg_organizations_is_demo_guard on public.organizations;
create trigger trg_organizations_is_demo_guard before insert or update on public.organizations
  for each row execute function public.organizations_is_demo_guard();

-- 2) Helpers ------------------------------------------------------------------
create or replace function public.is_demo_org(p_org uuid)
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select coalesce((select o.is_demo from public.organizations o where o.id = p_org), false);
$$;
revoke all on function public.is_demo_org(uuid) from public, anon;
grant execute on function public.is_demo_org(uuid) to authenticated, service_role;

create or replace function public.is_reserved_demo_org_id(p_id uuid)
returns boolean
language sql
immutable
set search_path = public
as $$
  select coalesce(p_id::text ~ '^0de3[1-9]000-0000-4000-a000-000000000000$', false);
$$;
grant execute on function public.is_reserved_demo_org_id(uuid) to authenticated, service_role;

-- 4) Demo logins (platform table) ---------------------------------------------
create table if not exists public.demo_logins (
  user_id    uuid primary key references auth.users(id) on delete cascade,
  org_id     uuid not null references public.organizations(id) on delete cascade,
  role       text not null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint demo_logins_role_chk check (role in ('admin', 'coach', 'parent'))
);
create index if not exists idx_demo_logins_org on public.demo_logins(org_id);
create unique index if not exists uq_demo_logins_org_role on public.demo_logins(org_id, role);

create or replace function public.demo_logins_guard()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
begin
  if not exists (select 1 from public.organizations o where o.id = new.org_id and o.is_demo
                   and public.is_reserved_demo_org_id(o.id)) then
    raise exception 'NOT_A_DEMO_ORG' using errcode = 'P0001';
  end if;
  new.updated_at := now();
  return new;
end;
$$;
revoke all on function public.demo_logins_guard() from public, anon, authenticated;
drop trigger if exists trg_demo_logins_guard on public.demo_logins;
create trigger trg_demo_logins_guard before insert or update on public.demo_logins
  for each row execute function public.demo_logins_guard();

alter table public.demo_logins enable row level security;
revoke all on public.demo_logins from anon, authenticated;
grant select on public.demo_logins to authenticated;
grant all on public.demo_logins to service_role;
drop policy if exists demo_logins_select on public.demo_logins;
create policy demo_logins_select on public.demo_logins for select to authenticated
  using ((select public.is_platform_admin()));
drop policy if exists demo_logins_insert on public.demo_logins;
create policy demo_logins_insert on public.demo_logins for insert to authenticated with check (false);
drop policy if exists demo_logins_update on public.demo_logins;
create policy demo_logins_update on public.demo_logins for update to authenticated using (false) with check (false);
drop policy if exists demo_logins_delete on public.demo_logins;
create policy demo_logins_delete on public.demo_logins for delete to authenticated using (false);

-- 5) Wipe one demo org ----------------------------------------------------------
create or replace function public.platform_demo_wipe(p_org uuid)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  t      text;
  n      bigint;
  total  bigint := 0;
  counts jsonb := '{}'::jsonb;
begin
  if not (public.is_service_caller() or public.is_platform_admin()) then
    raise exception 'NOT_AUTHORIZED' using errcode = 'P0001';
  end if;
  -- Lock the org row: two resets of the same org never interleave.
  perform 1 from public.organizations o
    where o.id = p_org and o.is_demo and public.is_reserved_demo_org_id(o.id)
    for update;
  if not found then
    raise exception 'NOT_A_DEMO_ORG: % is not a demo org in the reserved range', p_org using errcode = 'P0001';
  end if;
  if exists (select 1 from public.profiles p join public.platform_admins pa on pa.profile_id = p.id
              where p.org_id = p_org) then
    raise exception 'DEMO_ORG_HAS_PLATFORM_ADMIN' using errcode = 'P0001';
  end if;

  -- Guard / append-only / audit triggers and FK cascades are switched off for
  -- this transaction only; every table is deleted explicitly by org_id below,
  -- so nothing outside p_org is touched and nothing of p_org is left behind.
  perform set_config('session_replication_role', 'replica', true);

  delete from public.family_members fm
   where fm.family_id in (select f.id from public.families f where f.org_id = p_org);
  get diagnostics n = row_count;
  if n > 0 then counts := counts || jsonb_build_object('family_members', n); total := total + n; end if;

  for t in
    select c.table_name
      from information_schema.columns c
      join information_schema.tables tb on tb.table_schema = c.table_schema and tb.table_name = c.table_name
     where c.table_schema = 'public' and c.column_name = 'org_id' and tb.table_type = 'BASE TABLE'
       and c.table_name not in ('organizations', 'demo_logins', 'tenant_domains')
       and c.table_name not like 'platform\_%'
     order by c.table_name
  loop
    execute format('delete from public.%I where org_id = $1', t) using p_org;
    get diagnostics n = row_count;
    if n > 0 then counts := counts || jsonb_build_object(t, n); total := total + n; end if;
  end loop;

  perform set_config('session_replication_role', 'origin', true);
  return jsonb_build_object('org_id', p_org, 'deleted', total, 'tables', counts);
end;
$$;
revoke all on function public.platform_demo_wipe(uuid) from public, anon, authenticated;
grant execute on function public.platform_demo_wipe(uuid) to service_role;

-- 6) Dunning v2 ----------------------------------------------------------------
alter table public.dunning_notices add column if not exists send_claimed_at timestamptz;
-- The run date (club time) a notice was created for: spacing between levels.
alter table public.dunning_notices add column if not exists notice_date date;

create or replace function public.dunning_run(p_org uuid, p_today date default current_date, p_dry_run boolean default false)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  s          public.dunning_settings;
  v          public.invoices;
  c          public.dunning_cases;
  v_balance  numeric;
  v_ref_due  date;
  v_plan     record;
  v_level    int;
  v_fee      numeric;
  v_adj      uuid;
  v_notice   uuid;
  v_case     uuid;
  n_created  int := 0;
  n_coll     int := 0;
  n_resolved int := 0;
  n_autopay  int := 0;
  n_card     int := 0;
  n_spaced   int := 0;
  v_preview  jsonb := '[]'::jsonb;
  v_out      jsonb;
begin
  if not (public.is_service_caller() or public.is_finance_of(p_org)) then
    raise exception 'NOT_AUTHORIZED' using errcode = 'P0001';
  end if;
  -- Demo sandbox clubs never get reminders (no notices, no fees, no e-mail).
  if public.is_demo_org(p_org) then
    return jsonb_build_object('enabled', false, 'demo', true, 'created', 0, 'collection', 0, 'resolved', 0, 'notices', '[]'::jsonb);
  end if;
  select * into s from public.dunning_settings where org_id = p_org;
  -- A dry run (read-only preview) also works while the switch is off, so
  -- finance can see what switching on would send.
  if not found or (not s.enabled and not p_dry_run) then
    return jsonb_build_object('enabled', false, 'created', 0, 'collection', 0, 'resolved', 0, 'notices', '[]'::jsonb);
  end if;

  -- Settled cases are resolved.
  if not p_dry_run then
    for c in select * from public.dunning_cases where org_id = p_org and status in ('active', 'collection') loop
      select * into v from public.invoices where id = c.invoice_id;
      if v.status::text in ('paid', 'cancelled', 'void', 'written_off', 'refunded')
         or public.invoice_amount_due(v.id) - public.invoice_net_paid(v.id) <= 0 then
        update public.dunning_cases set status = 'resolved', resolved_at = now(), resolved_reason = 'settled' where id = c.id;
        n_resolved := n_resolved + 1;
      end if;
    end loop;
  end if;

  for v in
    select i.* from public.invoices i
     where i.org_id = p_org and i.status::text in ('sent', 'partially_paid', 'overdue')
       and not coalesce(i.reminders_paused, false)
       and not exists (select 1 from public.dunning_family_pauses fp
                        where fp.family_id = i.family_id and fp.org_id = p_org
                          and (fp.paused_until is null or fp.paused_until >= p_today))
       and not exists (select 1 from public.dunning_cases dc where dc.invoice_id = i.id and dc.status in ('resolved', 'collection'))
     order by i.due_date nulls last, i.id
     for update of i skip locked
  loop
    v_balance := public.invoice_amount_due(v.id) - public.invoice_net_paid(v.id);
    continue when v_balance <= greatest(s.min_balance, 0);

    -- A card / TWINT / SEPA payment in progress: the family is paying right
    -- now (open Checkout session), a delayed method completed and waits for
    -- the bank (completed session, last 7 days), or a payment row is pending.
    if exists (select 1 from public.invoice_checkout_sessions cs
                where cs.invoice_id = v.id and cs.org_id = p_org
                  and ((cs.status = 'open' and cs.expires_at > now())
                       or (cs.status = 'complete' and cs.updated_at > now() - interval '7 days')))
       or exists (select 1 from public.payments pm
                   where pm.invoice_id = v.id and pm.org_id = p_org and pm.status = 'pending') then
      n_card := n_card + 1;
      continue;
    end if;

    -- Instalment plan: only overdue instalments are dunned; a paused plan or
    -- an instalment that autopay still handles is skipped.
    select p.id, p.status, p.autopay into v_plan from public.payment_plans p
     where p.invoice_id = v.id and p.kind = 'installments' and p.status in ('active', 'paused')
     limit 1;
    if v_plan.id is not null then
      continue when v_plan.status = 'paused';
      select min(i.due_date), coalesce(sum(i.amount - i.amount_paid), 0) into v_ref_due, v_balance
        from public.payment_plan_installments i
       where i.plan_id = v_plan.id and i.status = 'scheduled' and i.amount_paid < i.amount and i.due_date < p_today;
      continue when v_ref_due is null or v_balance <= greatest(s.min_balance, 0);
      if exists (select 1 from public.payment_plan_installments i
                  where i.plan_id = v_plan.id and i.status = 'scheduled' and i.due_date < p_today
                    and (i.autopay_status = 'processing'
                         or (i.autopay_next_on is not null and i.autopay_status = 'failed')
                         or (v_plan.autopay and i.autopay_status is null and exists (
                               select 1 from public.autopay_mandates m
                                where m.family_id = v.family_id and m.status = 'active' and m.enabled)))) then
        n_autopay := n_autopay + 1;
        continue;
      end if;
    else
      v_ref_due := v.due_date;
      continue when v_ref_due is null or v_ref_due >= p_today;
      -- Recurring period invoices that autopay is still charging / retrying.
      if exists (select 1 from public.payment_plan_installments i
                  where i.invoice_id = v.id and i.status not in ('paid', 'cancelled', 'skipped')
                    and (i.autopay_status = 'processing' or (i.autopay_next_on is not null and i.autopay_status = 'failed'))) then
        n_autopay := n_autopay + 1;
        continue;
      end if;
    end if;

    select * into c from public.dunning_cases where invoice_id = v.id;
    v_level := public.dunning_next_level(s, p_today - v_ref_due, coalesce(c.level, 0));
    continue when v_level is null;

    -- N08: reminders are spaced like the thresholds (7 / 14 days: one week
    -- apart). A second run on the same day, or the day after a late first
    -- reminder, never sends the next level straight away.
    if v_level in (2, 3) and exists (
         select 1 from public.dunning_notices dn
          where dn.invoice_id = v.id
            and coalesce(dn.notice_date, (dn.created_at at time zone 'Europe/Zurich')::date)
                > p_today - case v_level when 2 then s.level2_days - s.level1_days else s.level3_days - s.level2_days end) then
      n_spaced := n_spaced + 1;
      continue;
    end if;

    if p_dry_run then
      v_preview := v_preview || jsonb_build_object('invoice_id', v.id, 'number', v.number, 'family_id', v.family_id,
        'level', v_level, 'balance', v_balance, 'currency', v.currency, 'ref_due_date', v_ref_due,
        'fee', case v_level when 2 then s.level2_fee when 3 then s.level3_fee else 0 end);
      continue;
    end if;

    if c.id is null then
      insert into public.dunning_cases (org_id, invoice_id, family_id, level, status)
      values (p_org, v.id, v.family_id, 0, 'active')
      on conflict (invoice_id) do nothing;
      select * into c from public.dunning_cases where invoice_id = v.id;
    end if;
    v_case := c.id;

    if v_level = 4 then
      update public.dunning_cases set level = 4, status = 'collection', collection_at = now() where id = v_case;
      n_coll := n_coll + 1;
      perform public.money_audit(p_org, 'DUNNING_COLLECTION', 'invoices', v.id, null,
        jsonb_build_object('balance', v_balance, 'currency', v.currency));
      continue;
    end if;

    v_notice := null;
    insert into public.dunning_notices (org_id, case_id, invoice_id, family_id, level, balance, currency, ref_due_date, notice_date)
    values (p_org, v_case, v.id, v.family_id, v_level, v_balance, v.currency, v_ref_due, p_today)
    on conflict (invoice_id, level) do nothing
    returning id into v_notice;
    continue when v_notice is null;

    v_fee := round(case v_level when 2 then s.level2_fee when 3 then s.level3_fee else 0 end,
                   public.currency_exponent(v.currency));
    v_adj := null;
    if v_fee > 0 then
      v_adj := public.money_add_adjustment(v, 'debit_note', v_fee, 'dunning_fee:' || v_level, null);
      perform public.recompute_invoice(v.id);
    end if;
    update public.dunning_notices set fee_amount = v_fee, adjustment_id = v_adj, balance = v_balance + v_fee where id = v_notice;
    update public.dunning_cases set level = v_level, last_notice_at = now() where id = v_case;
    perform public.money_audit(p_org, 'DUNNING_NOTICE', 'invoices', v.id, null,
      jsonb_build_object('level', v_level, 'fee', v_fee, 'balance', v_balance + v_fee, 'currency', v.currency));
    n_created := n_created + 1;
  end loop;

  if p_dry_run then
    return jsonb_build_object('enabled', true, 'dry_run', true, 'preview', v_preview, 'skipped_autopay', n_autopay,
                              'skipped_card_in_progress', n_card, 'skipped_spacing', n_spaced);
  end if;

  -- Claim the unsent notices for THIS run (N08): a concurrent run (cron and
  -- "run now" at the same time) skips rows another run holds or claimed in
  -- the last 30 minutes, so a notice is e-mailed once. dunning_mark_sent
  -- releases the claim when the e-mail failed (retried on the next run).
  with claimed as (
    update public.dunning_notices n
       set send_claimed_at = now()
     where n.id in (select x.id from public.dunning_notices x
                     where x.org_id = p_org and x.sent_at is null and x.send_attempts < 3 and x.level between 1 and 3
                       and (x.send_claimed_at is null or x.send_claimed_at < now() - interval '30 minutes')
                     order by x.created_at
                     for update skip locked)
    returning n.*
  )
  select coalesce(jsonb_agg(jsonb_build_object(
           'notice_id', n.id, 'invoice_id', n.invoice_id, 'number', i.number, 'family_id', n.family_id,
           'level', n.level, 'fee', n.fee_amount, 'balance', n.balance, 'currency', n.currency,
           'due_date', n.ref_due_date) order by n.created_at), '[]'::jsonb)
    into v_out
    from claimed n join public.invoices i on i.id = n.invoice_id;

  return jsonb_build_object('enabled', true, 'created', n_created, 'collection', n_coll, 'resolved', n_resolved,
                            'skipped_autopay', n_autopay, 'skipped_card_in_progress', n_card,
                            'skipped_spacing', n_spaced, 'notices', v_out);
end;
$$;

create or replace function public.dunning_mark_sent(p_notice uuid, p_org uuid, p_ok boolean)
returns void
language plpgsql
security definer
set search_path = public
as $$
begin
  if not (public.is_service_caller() or public.is_finance_of(p_org)) then
    raise exception 'NOT_AUTHORIZED' using errcode = 'P0001';
  end if;
  update public.dunning_notices
     set sent_at = case when p_ok then coalesce(sent_at, now()) else sent_at end,
         send_claimed_at = case when p_ok then send_claimed_at else null end,
         send_attempts = send_attempts + 1
   where id = p_notice and org_id = p_org;
end;
$$;

-- 7) Platform usage metrics skip demo orgs --------------------------------------
create or replace function public.capture_all_usage_snapshots()
returns integer
language plpgsql
security definer
set search_path = public
as $$
declare
  r record;
  n integer := 0;
begin
  if not (public.is_service_caller() or public.is_platform_admin()) then
    raise exception 'FORBIDDEN';
  end if;
  for r in select id from public.organizations where not is_demo loop
    perform public.capture_usage_snapshot(r.id);
    n := n + 1;
  end loop;
  return n;
end;
$$;

-- 8) E-mail log status for suppressed (demo) e-mails ---------------------------
alter type public.email_status add value if not exists 'suppressed';
