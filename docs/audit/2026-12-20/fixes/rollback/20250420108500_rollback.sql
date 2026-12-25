-- Rollback of 20250420108500_entity_payment_routing.sql (production).
-- Transaction-free: run it inside one transaction (`psql -1 -f`, alone or
-- combined with the other rollback files of the release, newest first).
-- Restores billing_entity_snapshot_of() to the live production definition
-- captured 2026-12-22 (md5 of pg_get_functiondef: 2a9690c6f543ba89d4a540c07b8020ad)
-- and removes everything the migration added.
-- Data: nothing to restore. Snapshots taken in between keep an extra
-- "accepts_online_payments" key, which older code ignores. PAYMENT_ENTITY_MISMATCH
-- review flags stay (they are information only); resolve or delete them by hand.
drop trigger if exists trg_billing_entities_online_guard on public.billing_entities;
drop trigger if exists trg_invoice_checkout_sessions_route on public.invoice_checkout_sessions;
drop trigger if exists trg_payments_entity_route_flag on public.payments;
drop function if exists public.billing_entities_online_guard();
drop function if exists public.invoice_checkout_sessions_route_guard();
drop function if exists public.payments_entity_route_flag();
drop function if exists public.invoice_online_account(uuid, uuid);
drop function if exists public.finance_entity_report(date, date);

CREATE OR REPLACE FUNCTION public.billing_entity_snapshot_of(p_entity uuid)
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select jsonb_build_object(
           'id', e.id, 'name', e.name, 'legal_name', e.legal_name, 'street', e.street,
           'building_number', e.building_number, 'address_extra', e.address_extra, 'postal_code', e.postal_code,
           'city', e.city, 'country', e.country, 'vat_number', e.vat_number,
           'iban', nullif(replace(coalesce(e.iban, ''), ' ', ''), ''),
           'qr_iban', nullif(replace(coalesce(e.qr_iban, ''), ' ', ''), ''),
           'email', e.email, 'phone', e.phone, 'captured_at', now())
    from public.billing_entities e where e.id = p_entity
$function$;

-- NOTE: the code of this release calls public.invoice_online_account(). After
-- this rollback, revert the code too; otherwise the lookup fails closed and NO
-- invoice can be paid by card / TWINT (bank / QR-bill keeps working).
