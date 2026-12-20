-- Rollback of supabase/migrations/20250420108200_payments_auth_wave2.sql
-- (audit 2026-12-20, wave 2). Run as one transaction, only after approval.
-- Restores the PRODUCTION definition of apply_stripe_payment captured on
-- 2026-12-20 (pg_get_functiondef, md5 454a806c59fc1e6b9a0cb325035a8690).
begin;

drop trigger if exists trg_consent_forms_media_optional on public.consent_forms;
drop function if exists public.consent_forms_media_optional();
-- The data step (media forms set to optional) is NOT reverted: production had
-- 0 such rows on 2026-12-20, and photo consent must stay optional anyway.

drop index if exists public.payments_stripe_charge_uidx;

CREATE OR REPLACE FUNCTION public.apply_stripe_payment(p_invoice uuid, p_amount numeric, p_payment_intent text, p_charge text DEFAULT NULL::text, p_method text DEFAULT 'card'::text, p_currency text DEFAULT NULL::text, p_account text DEFAULT NULL::text, p_fee numeric DEFAULT NULL::numeric, p_method_detail text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_org     uuid;
  v_status  public.invoice_status;
  v_cur     text;
  v_acct    text;
  v_method  text := coalesce(nullif(p_method, ''), 'card');
  v_pay     uuid;
begin
  if not public.is_service_caller() then
    raise exception 'FORBIDDEN' using errcode = '42501';
  end if;
  if p_payment_intent is null or p_amount is null or p_amount <= 0 then
    raise exception 'INVALID_PAYMENT' using errcode = 'P0001';
  end if;

  -- Idempotency: ignore a payment_intent we've already applied.
  if exists (select 1 from public.payments where stripe_payment_intent_id = p_payment_intent and amount_chf > 0) then
    select status into v_status from public.invoices where id = p_invoice;
    return jsonb_build_object('invoice_id', p_invoice, 'status', v_status, 'duplicate', true);
  end if;

  select i.org_id, i.status, i.currency, o.payment_settings->'stripe'->>'account_id'
    into v_org, v_status, v_cur, v_acct
    from public.invoices i join public.organizations o on o.id = i.org_id
   where i.id = p_invoice;
  if not found then raise exception 'INVOICE_NOT_FOUND' using errcode = 'P0002'; end if;

  -- A connected-account payment must belong to the invoice's club.
  if p_account is not null and v_acct is distinct from p_account then
    raise exception 'ACCOUNT_MISMATCH' using errcode = 'P0001';
  end if;
  if p_currency is not null and upper(p_currency) <> v_cur then
    raise exception 'CURRENCY_MISMATCH' using errcode = 'P0001';
  end if;
  if not public.is_known_payment_method(v_method) or v_method in ('manual', 'bank_transfer', 'qr_bill') then
    v_method := 'card';
  end if;

  insert into public.payments (org_id, invoice_id, amount_chf, currency, method, status,
                               stripe_payment_intent_id, stripe_charge_id, stripe_account_id,
                               application_fee_amount, method_detail, recorded_by, paid_at)
  values (v_org, p_invoice, p_amount, v_cur, v_method::public.payment_method, 'succeeded',
          p_payment_intent, p_charge, p_account, p_fee, p_method_detail, null, now())
  returning id into v_pay;

  update public.invoices set stripe_payment_intent_id = p_payment_intent where id = p_invoice;

  insert into public.audit_logs (org_id, actor_id, action, target_table, target_id, new_data)
  values (v_org, null, 'STRIPE_PAYMENT', 'payments', v_pay,
          jsonb_build_object('invoice_id', p_invoice, 'payment_id', v_pay, 'amount', p_amount, 'currency', v_cur,
                             'method', v_method, 'payment_intent', p_payment_intent, 'account', p_account));

  perform public.recompute_invoice(p_invoice);

  select status into v_status from public.invoices where id = p_invoice;
  return jsonb_build_object('payment_id', v_pay, 'invoice_id', p_invoice, 'status', v_status, 'duplicate', false);
end;
$function$;

revoke all on function public.apply_stripe_payment(uuid, numeric, text, text, text, text, text, numeric, text) from public, anon, authenticated;
grant execute on function public.apply_stripe_payment(uuid, numeric, text, text, text, text, text, numeric, text) to service_role;

commit;
