-- ============================================================================
-- Entity payment routing (PAY-17/18 interim, founder decision 2026-12-22),
-- finance report per legal entity (PAY-19).
--
-- Rule: an organisation has ONE Stripe connected account
-- (organizations.payment_settings.stripe.account_id). Card / TWINT (Stripe) is
-- offered for an invoice only when its issuing billing entity accepts online
-- payments (billing_entities.accepts_online_payments, a production column
-- captured in 20250420108400). Every other invoice is paid by bank transfer /
-- Swiss QR-bill to that entity's own IBAN. At most one entity of an org may
-- accept online payments, because the single Stripe account belongs to one
-- legal person; two entities on one account would commingle their money.
--
-- Contents (all additive and idempotent):
--   1. billing_entities_online_guard: a new entity never silently becomes a
--      second online collector; switching a second one on is refused.
--   2. billing_entity_snapshot_of(): the snapshot also records
--      accepts_online_payments at issue (base: the production definition).
--   3. invoice_online_account(p_invoice, p_org): the connected account that may
--      charge the invoice, or null (service role only).
--   4. invoice_checkout_sessions: a session row must name that account.
--   5. payments: a Stripe payment on an invoice that is not routed to that
--      account raises a data-review flag (never blocks booking the money).
--   6. finance_entity_report(p_from, p_to): totals per entity and currency
--      (admin / finance of the caller's org).
--
-- Production definitions replaced here, captured 2026-12-22 (pg_get_functiondef):
--   billing_entity_snapshot_of(uuid): identical to 20250420103500 l.371
--   (md5 2a9690c6f543ba89d4a540c07b8020ad). Rollback = that body.
-- ============================================================================

-- 1. One online collector per org -------------------------------------------
create or replace function public.billing_entities_online_guard()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if not new.accepts_online_payments then return new; end if;
  if tg_op = 'UPDATE' and old.accepts_online_payments and new.org_id = old.org_id then return new; end if;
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

drop trigger if exists trg_billing_entities_online_guard on public.billing_entities;
create trigger trg_billing_entities_online_guard
  before insert or update of accepts_online_payments, org_id on public.billing_entities
  for each row execute function public.billing_entities_online_guard();

-- 2. Snapshot carries the online flag ------------------------------------------
create or replace function public.billing_entity_snapshot_of(p_entity uuid)
returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
           'id', e.id, 'name', e.name, 'legal_name', e.legal_name, 'street', e.street,
           'building_number', e.building_number, 'address_extra', e.address_extra, 'postal_code', e.postal_code,
           'city', e.city, 'country', e.country, 'vat_number', e.vat_number,
           'iban', nullif(replace(coalesce(e.iban, ''), ' ', ''), ''),
           'qr_iban', nullif(replace(coalesce(e.qr_iban, ''), ' ', ''), ''),
           'email', e.email, 'phone', e.phone,
           'accepts_online_payments', e.accepts_online_payments,
           'captured_at', now())
    from public.billing_entities e where e.id = p_entity
$$;

-- 3. Which connected account may charge this invoice --------------------------
-- Card / TWINT only when ALL hold:
--   * the org has a connected account;
--   * the invoice has an issuing entity that accepts online payments now, and
--     did at issue (snapshot flag absent on older snapshots = not recorded);
--   * no other entity of the org also accepts online payments (ambiguous
--     owner of the single account -> nobody is charged online);
--   * an invoice without an entity: only in an org with at most one entity.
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
           when i.billing_entity_id is null then case when o.n_entities <= 1 then o.acct end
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

-- 4. Checkout sessions only on the routed account ----------------------------
create or replace function public.invoice_checkout_sessions_route_guard()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if new.stripe_account_id is null
     or new.stripe_account_id is distinct from public.invoice_online_account(new.invoice_id, new.org_id) then
    raise exception 'ENTITY_OFFLINE_ONLY: this invoice is paid by bank transfer / QR-bill only' using errcode = 'P0001';
  end if;
  return new;
end $$;

-- Name sorts after trg_invoice_checkout_sessions_guard, so the org guard runs first.
drop trigger if exists trg_invoice_checkout_sessions_route on public.invoice_checkout_sessions;
create trigger trg_invoice_checkout_sessions_route
  before insert on public.invoice_checkout_sessions
  for each row execute function public.invoice_checkout_sessions_route_guard();

-- 5. Flag a Stripe payment that arrived on an invoice not routed online -------
create or replace function public.payments_entity_route_flag()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if new.stripe_account_id is null or coalesce(new.amount_chf, 0) <= 0 or new.invoice_id is null then return new; end if;
  begin
    if new.stripe_account_id is distinct from public.invoice_online_account(new.invoice_id, new.org_id) then
      insert into public.data_review_flags (org_id, entity_table, entity_id, reason_code, details)
      values (new.org_id, 'invoices', new.invoice_id, 'PAYMENT_ENTITY_MISMATCH',
              jsonb_build_object('payment_id', new.id, 'method', new.method::text))
      on conflict do nothing;
    end if;
  exception when others then
    -- A flag must never stop money from being booked.
    raise warning 'payments_entity_route_flag: %', sqlerrm;
  end;
  return new;
end $$;

drop trigger if exists trg_payments_entity_route_flag on public.payments;
create trigger trg_payments_entity_route_flag
  after insert on public.payments
  for each row execute function public.payments_entity_route_flag();

-- 6. Finance report per legal entity (PAY-19) ----------------------------------
-- Period = [p_from, p_to] as calendar days in the org's time zone.
--   invoiced  : totals of invoices issued in the period (not draft / cancelled / void)
--   adjusted  : signed credit / debit notes on those invoices
--   collected : succeeded payments dated in the period (any invoice)
--   refunded  : refund rows dated in the period (positive number)
--   open      : what is still due today on the invoices issued in the period
create or replace function public.finance_entity_report(p_from date, p_to date)
returns table (
  billing_entity_id uuid, entity_name text, accepts_online_payments boolean, currency text,
  invoice_count bigint, invoiced numeric, adjusted numeric, collected numeric, refunded numeric, open numeric
) language plpgsql stable security definer set search_path = public as $$
declare
  v_org uuid := public.current_org_id();
  v_tz text;
begin
  if v_org is null or not public.is_finance() then raise exception 'NOT_AUTHORIZED' using errcode = 'P0001'; end if;
  if p_from is null or p_to is null or p_to < p_from or p_to - p_from > 3660 then
    raise exception 'INVALID_RANGE' using errcode = 'P0001';
  end if;
  select coalesce(nullif(o.timezone, ''), 'Europe/Zurich') into v_tz from public.organizations o where o.id = v_org;
  return query
  with inv as (
    select i.id, i.billing_entity_id as ent, coalesce(i.currency, 'CHF') as cur,
           coalesce(i.total_chf, 0) as total, coalesce(i.adjustments_total, 0) as adj, i.status::text as status,
           (coalesce(i.issued_at, i.created_at) at time zone v_tz)::date as day
      from public.invoices i
     where i.org_id = v_org and i.status::text not in ('draft', 'cancelled', 'void')
  ), issued as (
    select inv.*, public.invoice_net_paid(inv.id) as net_paid from inv where inv.day between p_from and p_to
  ), pay as (
    select inv.ent, coalesce(p.currency, inv.cur) as cur,
           sum(case when p.status::text = 'succeeded' and p.amount_chf > 0 then p.amount_chf else 0 end) as collected,
           sum(case when p.status::text in ('refunded', 'partially_refunded') and p.amount_chf < 0 then -p.amount_chf else 0 end) as refunded
      from public.payments p join inv on inv.id = p.invoice_id
     where p.org_id = v_org and p.voided_at is null
       and (coalesce(p.paid_at, p.created_at) at time zone v_tz)::date between p_from and p_to
     group by 1, 2
  ), iss as (
    select ent, cur, count(*) as n, sum(total) as invoiced, sum(adj) as adjusted,
           sum(case when status in ('paid', 'written_off') then 0 else greatest(total + adj - net_paid, 0) end) as open
      from issued group by 1, 2
  ), keys as (
    select ent, cur from iss union select ent, cur from pay
  )
  select k.ent, coalesce(e.name, '')::text, coalesce(e.accepts_online_payments, false), k.cur,
         coalesce(iss.n, 0), coalesce(iss.invoiced, 0), coalesce(iss.adjusted, 0),
         coalesce(pay.collected, 0), coalesce(pay.refunded, 0), coalesce(iss.open, 0)
    from keys k
    left join iss on iss.ent is not distinct from k.ent and iss.cur = k.cur
    left join pay on pay.ent is not distinct from k.ent and pay.cur = k.cur
    left join public.billing_entities e on e.id = k.ent and e.org_id = v_org
   order by e.is_default desc nulls last, e.name nulls last, k.cur;
end $$;
revoke all on function public.finance_entity_report(date, date) from public, anon;
grant execute on function public.finance_entity_report(date, date) to authenticated, service_role;

-- Trigger functions are never called directly by clients.
revoke all on function public.billing_entities_online_guard() from public, anon, authenticated;
revoke all on function public.invoice_checkout_sessions_route_guard() from public, anon, authenticated;
revoke all on function public.payments_entity_route_flag() from public, anon, authenticated;
