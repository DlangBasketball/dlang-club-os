-- ============================================================================
-- Payment fixes (audit 2026-12-20: PAY-10, PAY-15). Additive and idempotent.
--
-- 1. invoice_checkout_sessions (PAY-10): one open Stripe Checkout session per
--    invoice (+ instalment). The server reuses an unexpired open session for
--    the same amount instead of creating a second payable session, and
--    expires the old one when the amount changed. Written ONLY by server code
--    with the service role (org taken from the invoice, never from the
--    client); admins / finance of the same club may read it; nobody else.
--
-- 2. find_invoice_by_reference (PAY-15): also accepts the RF creditor
--    reference derived from the invoice number (public.scor_reference(number)).
--    A Swiss invoice stores a QRR reference, but when its issuing entity only
--    has a normal IBAN the QR-bill carries that RF reference instead
--    (src/lib/swiss-payments.ts scorFallbackReference); bank credits paying
--    with it must still reconcile automatically. Body = PRODUCTION definition
--    (pg_get_functiondef, 2026-12-20) plus the RF clause.
-- ============================================================================

-- 1) Checkout sessions ---------------------------------------------------------
create table if not exists public.invoice_checkout_sessions (
  id                 uuid primary key default gen_random_uuid(),
  org_id             uuid not null references public.organizations(id) on delete cascade,
  invoice_id         uuid not null references public.invoices(id) on delete cascade,
  installment_id     uuid references public.payment_plan_installments(id) on delete cascade,
  stripe_session_id  text not null,
  stripe_account_id  text,
  amount_minor       bigint not null,
  currency           text not null,
  url                text not null,
  status             text not null default 'open',
  expires_at         timestamptz not null,
  created_by         uuid references public.profiles(id) on delete set null,
  created_at         timestamptz not null default now(),
  updated_at         timestamptz not null default now(),
  constraint invoice_checkout_sessions_amount_chk check (amount_minor > 0),
  constraint invoice_checkout_sessions_currency_chk check (currency ~ '^[A-Z]{3}$'),
  constraint invoice_checkout_sessions_status_chk check (status in ('open', 'complete', 'expired'))
);
create unique index if not exists invoice_checkout_sessions_session_uidx on public.invoice_checkout_sessions(stripe_session_id);
create index if not exists idx_invoice_checkout_sessions_org on public.invoice_checkout_sessions(org_id);
create index if not exists idx_invoice_checkout_sessions_open on public.invoice_checkout_sessions(invoice_id, status);

-- The row's org must be the invoice's org (defence in depth for service-role writers).
create or replace function public.invoice_checkout_sessions_guard()
returns trigger language plpgsql security definer set search_path = public as $$
declare v_org uuid;
begin
  select org_id into v_org from public.invoices where id = new.invoice_id;
  if v_org is null or v_org <> new.org_id then
    raise exception 'CROSS_ORG_REFERENCE' using errcode = 'P0001';
  end if;
  if new.installment_id is not null and not exists (
       select 1 from public.payment_plan_installments i where i.id = new.installment_id and i.invoice_id = new.invoice_id) then
    raise exception 'CROSS_ORG_REFERENCE' using errcode = 'P0001';
  end if;
  new.updated_at := now();
  return new;
end $$;
revoke all on function public.invoice_checkout_sessions_guard() from public, anon, authenticated;

drop trigger if exists trg_invoice_checkout_sessions_guard on public.invoice_checkout_sessions;
create trigger trg_invoice_checkout_sessions_guard before insert or update on public.invoice_checkout_sessions
  for each row execute function public.invoice_checkout_sessions_guard();

alter table public.invoice_checkout_sessions enable row level security;
revoke all on public.invoice_checkout_sessions from anon;
grant select on public.invoice_checkout_sessions to authenticated;
grant all on public.invoice_checkout_sessions to service_role;

drop policy if exists invoice_checkout_sessions_select on public.invoice_checkout_sessions;
create policy invoice_checkout_sessions_select on public.invoice_checkout_sessions
  for select to authenticated
  using (org_id = public.current_org_id() and (public.is_admin() or public.is_finance()));
-- No client writes: rows are created / updated by the server (service role) only.
drop policy if exists invoice_checkout_sessions_insert on public.invoice_checkout_sessions;
create policy invoice_checkout_sessions_insert on public.invoice_checkout_sessions
  for insert to authenticated with check (false);
drop policy if exists invoice_checkout_sessions_update on public.invoice_checkout_sessions;
create policy invoice_checkout_sessions_update on public.invoice_checkout_sessions
  for update to authenticated using (false) with check (false);
drop policy if exists invoice_checkout_sessions_delete on public.invoice_checkout_sessions;
create policy invoice_checkout_sessions_delete on public.invoice_checkout_sessions
  for delete to authenticated using (false);

-- 2) Reference lookup accepting the RF fallback reference --------------------
create or replace function public.find_invoice_by_reference(p_org uuid, p_reference text)
returns uuid
language sql
stable security definer
set search_path to 'public'
as $function$
  select id from public.invoices
   where org_id = p_org
     and coalesce(p_reference, '') ~ '[0-9A-Za-z]'
     and (
       replace(payment_reference, ' ', '') = regexp_replace(coalesce(p_reference, ''), '\D', '', 'g')
       or upper(regexp_replace(payment_reference, '[^0-9A-Za-z]', '', 'g'))
          = upper(regexp_replace(coalesce(p_reference, ''), '[^0-9A-Za-z]', '', 'g'))
       -- PAY-15: RF reference derived from the invoice number (QR-bill on a normal IBAN).
       or (upper(regexp_replace(coalesce(p_reference, ''), '[^0-9A-Za-z]', '', 'g')) ~ '^RF[0-9]{2}'
           and upper(regexp_replace(coalesce(p_reference, ''), '[^0-9A-Za-z]', '', 'g')) = public.scor_reference(number))
     )
   order by (replace(payment_reference, ' ', '') = regexp_replace(coalesce(p_reference, ''), '\D', '', 'g')
             or upper(regexp_replace(payment_reference, '[^0-9A-Za-z]', '', 'g'))
                = upper(regexp_replace(coalesce(p_reference, ''), '[^0-9A-Za-z]', '', 'g'))) desc
   limit 1;
$function$;
