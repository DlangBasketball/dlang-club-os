-- ============================================================================
-- PRODUCTION DATA FIX — payments (audit 2026-12-20: PAY-15, PAY-16, PAY-27)
--
-- STATUS: PREPARED, NOT EXECUTED. Requires separate founder approval
-- (CLAUDE.md §11: production database changes are approved by a human).
-- Run in the Supabase SQL editor of the production project, section by
-- section: run each PREVIEW, check it matches the expected values written
-- next to it, then run the UPDATE inside the transaction and COMMIT.
--
-- Scope: configuration values only (club-level payment settings, billing
-- entity QR-IBAN field, autopay switch). No personal data is read or written.
-- Org: DLang, organizations.id = 00000000-0000-0000-0000-000000000001.
--
-- Values observed read-only on 2026-12-20 (pq.sh, config only):
--   app_settings.settings.payments: creditor_name 'DLang Basketball (Demo)',
--     creditor_street 'Avenue de l''Exemple', creditor_building '1',
--     qr_iban 'CH4431999123000889012' (SIX documentation sample),
--     twint_number '+41 00 000 00 00', iban ''.
--   billing_entities (2 rows): iban = qr_iban, both NORMAL IBANs (IID 80808,
--     not 30000-31999), so the QR-IBAN field is wrong.
--   payment_plan_settings.autopay_enabled = true.
--
-- The code shipped with these fixes already hides all of the above from payers
-- (sanitizePaymentSettings) and never charges automatically while
-- AUTOPAY_ENABLED is not "true"; this script cleans the stored data so admin
-- screens, exports and any future reader see the truth as well.
-- ============================================================================

-- ---------------------------------------------------------------------------
-- 1) Club-level demo payment settings (PAY-16)
-- ---------------------------------------------------------------------------
-- PREVIEW (expected: the demo values listed above)
select org_id,
       settings->'payments'->>'creditor_name'     as creditor_name,
       settings->'payments'->>'creditor_street'   as creditor_street,
       settings->'payments'->>'creditor_building' as creditor_building,
       settings->'payments'->>'qr_iban'           as qr_iban,
       settings->'payments'->>'twint_number'      as twint_number,
       settings->'payments'->>'iban'              as iban
  from public.app_settings
 where org_id = '00000000-0000-0000-0000-000000000001';

begin;
update public.app_settings
   set settings = jsonb_set(settings, '{payments}',
         coalesce(settings->'payments', '{}'::jsonb)
         || jsonb_build_object(
              'creditor_name',     '',   -- payer pages fall back to the organisation name
              'creditor_street',   '',
              'creditor_building', '',
              'qr_iban',           '',
              'twint_number',      ''))
 where org_id = '00000000-0000-0000-0000-000000000001'
   -- Guard: only while the stored values are still the known demo values.
   and settings->'payments'->>'qr_iban'       = 'CH4431999123000889012'
   and settings->'payments'->>'twint_number'  = '+41 00 000 00 00'
   and settings->'payments'->>'creditor_name' like '%(Demo)%';
-- Expected: UPDATE 1
select settings->'payments' as payments_after from public.app_settings where org_id = '00000000-0000-0000-0000-000000000001';
commit;   -- or: rollback;

-- ROLLBACK of section 1 (restores the demo values exactly as observed):
-- update public.app_settings
--    set settings = jsonb_set(settings, '{payments}', settings->'payments' || jsonb_build_object(
--          'creditor_name', 'DLang Basketball (Demo)', 'creditor_street', 'Avenue de l''Exemple',
--          'creditor_building', '1', 'qr_iban', 'CH4431999123000889012', 'twint_number', '+41 00 000 00 00'))
--  where org_id = '00000000-0000-0000-0000-000000000001';

-- ---------------------------------------------------------------------------
-- 2) Billing entities: normal IBAN stored as QR-IBAN (PAY-15)
-- ---------------------------------------------------------------------------
-- PREVIEW (expected: 2 rows, same_as_iban = true, iid not in 30000-31999)
select id, name,
       replace(qr_iban, ' ', '') = replace(iban, ' ', '') as same_as_iban,
       substr(replace(qr_iban, ' ', ''), 5, 5)            as qr_iid
  from public.billing_entities
 where org_id = '00000000-0000-0000-0000-000000000001'
   and qr_iban is not null;

begin;
update public.billing_entities
   set qr_iban = null
 where org_id = '00000000-0000-0000-0000-000000000001'
   and qr_iban is not null
   and replace(qr_iban, ' ', '') = replace(iban, ' ', '')
   and substr(replace(qr_iban, ' ', ''), 5, 5) ~ '^[0-9]{5}$'
   and substr(replace(qr_iban, ' ', ''), 5, 5)::int not between 30000 and 31999;
-- Expected: UPDATE 2
select id, name, qr_iban is null as qr_iban_cleared, iban is not null as iban_kept
  from public.billing_entities where org_id = '00000000-0000-0000-0000-000000000001';
commit;   -- or: rollback;

-- ROLLBACK of section 2 (the QR-IBAN field held the same value as the IBAN):
-- update public.billing_entities set qr_iban = iban
--  where org_id = '00000000-0000-0000-0000-000000000001'
--    and id in ('dc2dcdf1-2524-46c6-928e-fdd915781b38', '22b2ced9-611c-4989-a5b4-b5ff7e1000c0');
--
-- Note: issued invoices keep their billing_entity_snapshot (locked by design);
-- the application treats a normal IBAN in a snapshot's qr_iban as the normal
-- IBAN, so existing invoices get a valid QR-bill (RF reference) without any
-- change to invoices.

-- ---------------------------------------------------------------------------
-- 3) Autopay off (PAY-27: "never charge anyone automatically")
-- ---------------------------------------------------------------------------
-- PREVIEW (expected: autopay_enabled = true; active mandates = 0 on 2026-12-20)
select org_id, autopay_enabled,
       (select count(*) from public.autopay_mandates m
         where m.org_id = s.org_id and m.status = 'active' and m.enabled) as active_mandates
  from public.payment_plan_settings s
 where org_id = '00000000-0000-0000-0000-000000000001';

begin;
update public.payment_plan_settings
   set autopay_enabled = false
 where org_id = '00000000-0000-0000-0000-000000000001'
   and autopay_enabled = true;
-- Expected: UPDATE 1
select org_id, autopay_enabled from public.payment_plan_settings where org_id = '00000000-0000-0000-0000-000000000001';
commit;   -- or: rollback;

-- ROLLBACK of section 3:
-- update public.payment_plan_settings set autopay_enabled = true
--  where org_id = '00000000-0000-0000-0000-000000000001';

-- ---------------------------------------------------------------------------
-- 4) Environment (not SQL; Vercel project settings, founder approval)
-- ---------------------------------------------------------------------------
--   STRIPE_CONNECT_REQUIRED = true   (or unset: the code now defaults to required)
--   AUTOPAY_ENABLED         = false  (or unset)
