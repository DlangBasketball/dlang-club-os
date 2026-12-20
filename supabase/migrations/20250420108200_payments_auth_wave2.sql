-- ============================================================================
-- Audit 2026-12-20, wave 2 (payments + consent). Additive and idempotent.
--
-- OPS-21  Stripe payment recording is idempotent per PaymentIntent AND per
--         charge, also under concurrent delivery of checkout.session.completed
--         and payment_intent.succeeded (two different event ids, same PI):
--           * unique partial index on payments(stripe_charge_id) for positive
--             rows (payments_stripe_pi_uidx already exists for the PI);
--           * apply_stripe_payment takes a transaction advisory lock per PI,
--             also treats a known charge as a duplicate, and inserts with
--             ON CONFLICT DO NOTHING (a race returns duplicate=true instead of
--             a unique_violation that made Stripe retry).
--         Base: the PRODUCTION definition of apply_stripe_payment
--         (pg_get_functiondef, 2026-12-20, md5 454a806c59fc1e6b9a0cb325035a8690,
--         identical to local). Only the idempotency block and the INSERT change.
--
-- OPS-27  Media / photo consent is separate and optional (nFADP / GDPR,
--         CLAUDE.md section 8): such a form can never be marked required
--         (INSERT: stored as optional, since the column default is true;
--         UPDATE to required / re-key of a required form: MEDIA_CONSENT_OPTIONAL).
--         Existing rows marked required are switched to optional (production
--         on 2026-12-20: 0 rows; local seed: 1 row).
--         The key pattern mirrors src/lib/consents/media.ts.
--
-- Rollback: see docs/audit/2026-12-20/fixes/WAVE2-fixes.md.
-- ============================================================================

-- ---------------------------------------------------------------------------
-- OPS-21: one positive payment row per Stripe charge
-- ---------------------------------------------------------------------------
do $$
begin
  if exists (
    select 1 from public.payments
     where stripe_charge_id is not null and amount_chf > 0
     group by stripe_charge_id having count(*) > 1
  ) then
    raise notice 'payments_stripe_charge_uidx not created: duplicate positive rows per charge exist (clean them up first)';
  else
    create unique index if not exists payments_stripe_charge_uidx
      on public.payments (stripe_charge_id)
      where stripe_charge_id is not null and amount_chf > 0;
  end if;
end $$;

create or replace function public.apply_stripe_payment(p_invoice uuid, p_amount numeric, p_payment_intent text, p_charge text DEFAULT NULL::text, p_method text DEFAULT 'card'::text, p_currency text DEFAULT NULL::text, p_account text DEFAULT NULL::text, p_fee numeric DEFAULT NULL::numeric, p_method_detail text DEFAULT NULL::text)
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

  -- OPS-21: serialise concurrent deliveries of the same PaymentIntent
  -- (checkout.session.completed and payment_intent.succeeded arrive ~0.5 s apart).
  perform pg_advisory_xact_lock(hashtextextended('apply_stripe_payment:' || p_payment_intent, 0));

  -- Idempotency: ignore a payment_intent (or charge) we've already applied.
  if exists (select 1 from public.payments
              where amount_chf > 0
                and (stripe_payment_intent_id = p_payment_intent
                     or (p_charge is not null and stripe_charge_id = p_charge))) then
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

  -- OPS-21: the unique indexes on the PI and the charge are the final guard.
  insert into public.payments (org_id, invoice_id, amount_chf, currency, method, status,
                               stripe_payment_intent_id, stripe_charge_id, stripe_account_id,
                               application_fee_amount, method_detail, recorded_by, paid_at)
  values (v_org, p_invoice, p_amount, v_cur, v_method::public.payment_method, 'succeeded',
          p_payment_intent, p_charge, p_account, p_fee, p_method_detail, null, now())
  on conflict do nothing
  returning id into v_pay;

  if v_pay is null then
    select status into v_status from public.invoices where id = p_invoice;
    return jsonb_build_object('invoice_id', p_invoice, 'status', v_status, 'duplicate', true);
  end if;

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

-- Same grants as before: service role only (is_service_caller() also checks).
revoke all on function public.apply_stripe_payment(uuid, numeric, text, text, text, text, text, numeric, text) from public, anon, authenticated;
grant execute on function public.apply_stripe_payment(uuid, numeric, text, text, text, text, text, numeric, text) to service_role;

-- ---------------------------------------------------------------------------
-- OPS-27: media / photo consent can never be required
-- ---------------------------------------------------------------------------
update public.consent_forms
   set is_required = false
 where is_required
   and key ~* '^(media|photo|photos|image|images|picture|pictures)([_-]?(consent|release|rights))?$';

create or replace function public.consent_forms_media_optional()
returns trigger
language plpgsql
set search_path = public
as $$
begin
  if new.is_required and new.key ~* '^(media|photo|photos|image|images|picture|pictures)([_-]?(consent|release|rights))?$' then
    if tg_op = 'INSERT' then
      -- The column default is is_required = true: a new media form is stored as optional.
      new.is_required := false;
    else
      raise exception 'MEDIA_CONSENT_OPTIONAL' using errcode = 'P0001',
        hint = 'Photo / media consent is separate and optional; it cannot be required.';
    end if;
  end if;
  return new;
end $$;
revoke all on function public.consent_forms_media_optional() from public, anon, authenticated;

drop trigger if exists trg_consent_forms_media_optional on public.consent_forms;
create trigger trg_consent_forms_media_optional
  before insert or update of is_required, key on public.consent_forms
  for each row execute function public.consent_forms_media_optional();
