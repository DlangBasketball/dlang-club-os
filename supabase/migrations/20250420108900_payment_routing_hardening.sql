-- ============================================================================
-- Payment routing hardening (security review of 20250420108500, 2026-12-22).
--
-- Founder rule: card / TWINT only for the online entity (the Sàrl); the
-- Association's invoices are paid by bank transfer / Swiss QR-bill only.
--
--   S1  Autopay never charges an invoice that is not routed online:
--         * plans_cron_work: the 'charges' list only holds instalments whose
--           invoice is routed to the connected account; bank-only instalments
--           get the normal (QR-bill) reminders before and after the due date,
--           also if an earlier attempt left autopay_status = 'failed';
--         * autopay_begin_charge: refuses (returns null, claims nothing) for a
--           bank-only invoice, whatever the caller passes.
--   S3  invoice_online_account: an invoice without an issuing entity in a
--       single-entity org follows that entity's online flag (an offline
--       single entity means bank / QR-bill only). An org without any entity
--       keeps the account (nothing to route).
--   N5  payments_entity_route_flag: a Stripe payment on the platform account
--       (stripe_account_id null) is flagged too when the invoice is bank-only
--       or routed to the club account.
--   N6  billing_entities_online_guard: serialised per org with a transaction
--       advisory lock, so two concurrent "switch online" requests cannot both
--       pass the "no other online entity" check.
--
-- Additive and idempotent (create or replace only). No table change.
--
-- Definitions replaced here and their rollback bodies:
--   invoice_online_account, payments_entity_route_flag,
--   billing_entities_online_guard        -> 20250420108500 (same repo bodies)
--   plans_cron_work, autopay_begin_charge -> 20250420101000 (l.1498, l.1773);
--     compare pg_get_functiondef on production with the repo body in the dry
--     run before applying (rollback file:
--     docs/audit/2026-12-20/fixes/rollback/20250420108900_rollback.sql).
-- ============================================================================

-- S3. Which connected account may charge this invoice ------------------------
create or replace function public.invoice_online_account(p_invoice uuid, p_org uuid)
returns text language sql stable security definer set search_path = public as $$
  with i as (
    select i.billing_entity_id, i.billing_entity_snapshot as snap
      from public.invoices i where i.id = p_invoice and i.org_id = p_org
  ), o as (
    select nullif(btrim(o.payment_settings->'stripe'->>'account_id'), '') as acct,
           (select count(*) from public.billing_entities e where e.org_id = o.id) as n_entities,
           (select count(*) from public.billing_entities e where e.org_id = o.id and e.accepts_online_payments) as n_online
      from public.organizations o where o.id = p_org
  )
  select case
           when o.acct is null then null
           -- No issuing entity recorded: only an org with no entity at all, or
           -- with exactly one entity that takes online payments.
           when i.billing_entity_id is null then
             case when o.n_entities = 0 then o.acct
                  when o.n_entities = 1 and o.n_online = 1 then o.acct end
           when o.n_online <> 1 then null
           when exists (select 1 from public.billing_entities e
                         where e.id = i.billing_entity_id and e.org_id = p_org and e.accepts_online_payments)
                and coalesce((i.snap->>'accepts_online_payments')::boolean, true)
             then o.acct
         end
    from i cross join o
$$;
revoke all on function public.invoice_online_account(uuid, uuid) from public, anon, authenticated;
grant execute on function public.invoice_online_account(uuid, uuid) to service_role;

-- N6. One online collector per org, serialised per org --------------------------
create or replace function public.billing_entities_online_guard()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if not new.accepts_online_payments then return new; end if;
  if tg_op = 'UPDATE' and old.accepts_online_payments and new.org_id = old.org_id then return new; end if;
  -- Two transactions switching two entities online at the same time would each
  -- see the other's row as still offline. The lock is held until commit, and the
  -- check below reads a fresh snapshot after it (read committed).
  perform pg_advisory_xact_lock(hashtext('billing_entities_online:' || new.org_id::text));
  if exists (select 1 from public.billing_entities e
              where e.org_id = new.org_id and e.id <> new.id and e.accepts_online_payments) then
    if tg_op = 'INSERT' then
      -- The column defaults to true; a second entity starts as bank / QR-bill only.
      new.accepts_online_payments := false;
      return new;
    end if;
    raise exception 'ONLINE_ENTITY_EXISTS: another billing entity of this organisation already takes card and TWINT payments'
      using errcode = 'P0001';
  end if;
  return new;
end $$;

-- N5. Flag a Stripe payment that did not arrive on the routed account ----------
create or replace function public.payments_entity_route_flag()
returns trigger language plpgsql security definer set search_path = public as $$
declare
  v_route text;
  v_stripe boolean := new.stripe_account_id is not null
                      or new.stripe_payment_intent_id is not null
                      or new.stripe_charge_id is not null;
begin
  if not v_stripe or coalesce(new.amount_chf, 0) <= 0 or new.invoice_id is null then return new; end if;
  begin
    v_route := public.invoice_online_account(new.invoice_id, new.org_id);
    -- Flag: any Stripe money on a bank-only invoice (club or platform account),
    -- or money on an account other than the routed one (incl. the platform).
    if v_route is null or new.stripe_account_id is distinct from v_route then
      insert into public.data_review_flags (org_id, entity_table, entity_id, reason_code, details)
      values (new.org_id, 'invoices', new.invoice_id, 'PAYMENT_ENTITY_MISMATCH',
              jsonb_build_object('payment_id', new.id, 'method', new.method::text,
                                 'platform_account', new.stripe_account_id is null,
                                 'bank_only_invoice', v_route is null))
      on conflict do nothing;
    end if;
  exception when others then
    -- A flag must never stop money from being booked.
    raise warning 'payments_entity_route_flag: %', sqlerrm;
  end;
  return new;
end $$;

-- S1a. Cron work list: autopay only for invoices routed online ------------------
create or replace function public.plans_cron_work(p_org uuid, p_today date default current_date)
returns jsonb
language plpgsql
stable
security definer
set search_path = public
as $$
declare
  s        public.payment_plan_settings;
  v_rows   jsonb;
begin
  if not public.is_service_caller() then raise exception 'NOT_AUTHORIZED' using errcode = 'P0001'; end if;
  s := public.plan_settings(p_org);

  with base as (
    select i.id as installment_id, i.plan_id, i.invoice_id, p.family_id, i.seq, p.kind, p.installment_count,
           i.due_date, i.currency, public.installment_outstanding(i.id) as outstanding,
           i.reminded_before_at, i.overdue_reminded_at, i.autopay_status, i.autopay_next_on, i.autopay_attempts,
           p.autopay as plan_autopay, inv.number as invoice_number, inv.reminders_paused, inv.locale,
           m.id as mandate_id, m.enabled as mandate_enabled,
           public.invoice_online_account(i.invoice_id, p_org) is not null as online
      from public.payment_plan_installments i
      join public.payment_plans p on p.id = i.plan_id
      join public.invoices inv on inv.id = i.invoice_id
      left join public.autopay_mandates m on m.family_id = p.family_id and m.status = 'active' and m.org_id = p_org
     where i.org_id = p_org and p.status = 'active'
       and i.status in ('scheduled','invoiced')
       and inv.status::text not in ('paid','cancelled','void','written_off','refunded','draft')
  )
  select jsonb_build_object(
    'remind_before', coalesce((select jsonb_agg(to_jsonb(b) - 'online' order by b.due_date) from base b
       where b.outstanding > 0 and b.reminded_before_at is null and not b.reminders_paused
         and b.due_date > p_today and b.due_date <= p_today + s.remind_before_days
         and not (b.online and b.mandate_id is not null and b.mandate_enabled and b.plan_autopay and s.autopay_enabled)), '[]'::jsonb),
    'overdue', coalesce((select jsonb_agg(to_jsonb(b) - 'online' order by b.due_date) from base b
       where b.outstanding > 0 and not b.reminders_paused and b.due_date < p_today
         and (not b.online or b.autopay_status is null or b.autopay_status in ('fallback','requires_action','succeeded'))
         and (b.overdue_reminded_at is null or b.overdue_reminded_at < (p_today - s.overdue_repeat_days)::timestamptz)), '[]'::jsonb),
    'charges', coalesce((select jsonb_agg(to_jsonb(b) - 'online' order by b.due_date) from base b
       where s.autopay_enabled and b.online and b.outstanding > 0 and b.mandate_id is not null and b.mandate_enabled and b.plan_autopay
         and b.due_date <= p_today
         and (b.autopay_status is null or b.autopay_status = 'failed')
         and (b.autopay_next_on is null or b.autopay_next_on <= p_today)), '[]'::jsonb),
    'expiring', coalesce((select jsonb_agg(jsonb_build_object('mandate_id', m.id, 'family_id', m.family_id,
                                                          'exp_month', m.card_exp_month, 'exp_year', m.card_exp_year))
       from public.autopay_mandates m
      where m.org_id = p_org and m.status = 'active' and m.expiry_notified_at is null
        and m.card_exp_year is not null and m.card_exp_month is not null
        and make_date(m.card_exp_year, m.card_exp_month, 1) <= (date_trunc('month', p_today) + interval '1 month')::date), '[]'::jsonb),
    'settings', jsonb_build_object('autopay_enabled', s.autopay_enabled, 'retry_days', to_jsonb(s.retry_days),
                                   'remind_before_days', s.remind_before_days))
  into v_rows;
  return v_rows;
end;
$$;

-- S1b. Claim a charge only for an invoice routed online -------------------------
create or replace function public.autopay_begin_charge(p_installment uuid, p_today date default current_date)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  i        public.payment_plan_installments;
  p        public.payment_plans;
  m        public.autopay_mandates;
  inv      public.invoices;
  s        public.payment_plan_settings;
  v_amt    numeric;
  v_att    int;
  v_key    text;
  v_id     uuid;
begin
  if not public.is_service_caller() then raise exception 'NOT_AUTHORIZED' using errcode = 'P0001'; end if;
  select * into i from public.payment_plan_installments where id = p_installment for update skip locked;
  if not found then return null; end if;
  select * into p from public.payment_plans where id = i.plan_id;
  s := public.plan_settings(i.org_id);
  if not s.autopay_enabled or p.status <> 'active' or not p.autopay or i.status not in ('scheduled','invoiced')
     or i.due_date > p_today
     or coalesce(i.autopay_status, '') in ('processing','requires_action','fallback','succeeded')
     or (i.autopay_next_on is not null and i.autopay_next_on > p_today) then
    return null;
  end if;
  select * into m from public.autopay_mandates
   where family_id = p.family_id and org_id = i.org_id and status = 'active' and enabled;
  if not found or m.stripe_customer_id is null or m.stripe_payment_method_id is null then return null; end if;
  select * into inv from public.invoices where id = i.invoice_id;
  if inv.status::text in ('paid','cancelled','void','written_off','refunded','draft') then return null; end if;
  -- Entity routing: a bank / QR-bill-only invoice is never charged to a card.
  if public.invoice_online_account(i.invoice_id, i.org_id) is null then return null; end if;

  v_amt := least(public.installment_outstanding(i.id),
                 public.invoice_amount_due(i.invoice_id) - public.invoice_net_paid(i.invoice_id));
  if v_amt is null or v_amt <= 0 then return null; end if;

  v_att := i.autopay_attempts + 1;
  if v_att - i.autopay_round_start > 1 + cardinality(s.retry_days) then return null; end if;
  v_key := 'autopay:' || i.id || ':' || v_att;
  insert into public.autopay_charges (org_id, family_id, mandate_id, installment_id, invoice_id, amount, currency, attempt, idempotency_key)
  values (i.org_id, p.family_id, m.id, i.id, i.invoice_id, v_amt, i.currency, v_att, v_key)
  on conflict (idempotency_key) do nothing
  returning id into v_id;
  if v_id is null then return null; end if;

  update public.payment_plan_installments
     set autopay_status = 'processing', autopay_attempts = v_att,
         autopay_first_on = coalesce(autopay_first_on, p_today), autopay_next_on = null
   where id = i.id;

  return jsonb_build_object(
    'charge_id', v_id, 'attempt', v_att, 'idempotency_key', v_key, 'amount', v_amt, 'currency', i.currency,
    'org_id', i.org_id, 'family_id', p.family_id, 'installment_id', i.id, 'invoice_id', i.invoice_id,
    'invoice_number', inv.number, 'seq', i.seq, 'plan_kind', p.kind, 'installment_count', p.installment_count,
    'mandate_id', m.id, 'customer_id', m.stripe_customer_id, 'payment_method_id', m.stripe_payment_method_id);
end;
$$;

-- Service-only RPCs stay closed to clients; trigger functions are never called directly.
revoke all on function public.plans_cron_work(uuid, date) from public, anon, authenticated;
revoke all on function public.autopay_begin_charge(uuid, date) from public, anon, authenticated;
do $$ begin
  if exists (select 1 from pg_roles where rolname = 'service_role') then
    grant execute on function public.plans_cron_work(uuid, date) to service_role;
    grant execute on function public.autopay_begin_charge(uuid, date) to service_role;
  end if;
end $$;
revoke all on function public.billing_entities_online_guard() from public, anon, authenticated;
revoke all on function public.payments_entity_route_flag() from public, anon, authenticated;
