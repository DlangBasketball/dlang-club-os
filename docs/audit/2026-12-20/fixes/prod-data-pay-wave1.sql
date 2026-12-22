-- Production data settings for PAY wave 1 (entity routing, reminders).
-- PREPARED, NOT EXECUTED. Needs founder approval. Run each section on its own,
-- read-only PREVIEW first, then the single-transaction change.
-- No personal data is read or written.

-- ===========================================================================
-- 0. PREVIEW (read-only): the routing facts this release relies on.
-- ===========================================================================
select e.name, e.is_default, e.accepts_online_payments,
       (select string_agg(r.activity, ',' order by r.activity) from public.billing_entity_routes r where r.billing_entity_id = e.id) as routes,
       substr(replace(e.iban, ' ', ''), 5, 5) as iban_iid, e.qr_iban is not null as has_qr_iban
  from public.billing_entities e join public.organizations o on o.id = e.org_id
 where o.slug = 'dlang' order by e.is_default desc;
-- Expected on 2026-12-22: association default, accepts_online_payments = false, no routes;
-- Sàrl accepts_online_payments = true, routes camp,selection,shop,training. => NO CHANGE NEEDED.

-- After the migration: every open invoice and where it may be paid (counts only).
select e.name, public.invoice_online_account(i.id, i.org_id) is not null as card_twint, count(*)
  from public.invoices i left join public.billing_entities e on e.id = i.billing_entity_id
 where i.org_id = (select id from public.organizations where slug = 'dlang')
   and i.status::text not in ('draft', 'paid', 'cancelled', 'void', 'written_off')
 group by 1, 2 order by 1;

-- ===========================================================================
-- 1. Reminders 7 / 14 days (ENG-15). Today no dunning_settings row exists for
--    dlang, so no reminder is ever sent. This enables:
--      reminder 1 at due + 7 days, reminder 2 at due + 14 days,
--      final notice at due + 30 days, collection flag at due + 60 days, no fees.
--    Effect on 2026-12-22: 0 open invoices on prod, so nothing is sent at once.
--    Respect the dead fortnight (~21 Dec - 4 Jan): enable on 5 Jan 2027.
-- ===========================================================================
-- PREVIEW
select count(*) as open_overdue
  from public.invoices i
 where i.org_id = (select id from public.organizations where slug = 'dlang')
   and i.status::text not in ('draft', 'paid', 'cancelled', 'void', 'written_off', 'refunded')
   and i.due_date < (now() at time zone 'Europe/Zurich')::date;
-- CHANGE
begin;
insert into public.dunning_settings (org_id, enabled, level1_days, level2_days, level2_fee, level3_days, level3_fee, collection_days, min_balance)
select o.id, true, 7, 14, 0, 30, 0, 60, 0 from public.organizations o where o.slug = 'dlang'
on conflict (org_id) do update set enabled = true, level1_days = 7, level2_days = 14, level2_fee = 0,
  level3_days = 30, level3_fee = 0, collection_days = 60, min_balance = 0, updated_at = now();
select enabled, level1_days, level2_days, level3_days, collection_days from public.dunning_settings
 where org_id = (select id from public.organizations where slug = 'dlang');
commit;
-- ROLLBACK (the row did not exist before):
-- delete from public.dunning_settings where org_id = (select id from public.organizations where slug = 'dlang');
