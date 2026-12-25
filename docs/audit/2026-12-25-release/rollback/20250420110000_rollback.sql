-- ROLLBACK of 20250420110000_camp_cancellation_terms.sql.
-- Prefer rolling back the app only: the columns do no harm. Dropping them loses
-- the terms recorded on bookings, so export registrations.cancellation_terms_at_booking first.
begin;
set local lock_timeout = '5s';
drop trigger if exists trg_registrations_keep_terms on public.registrations;
drop trigger if exists trg_programs_terms_version on public.programs;
drop function if exists public.registrations_keep_terms();
drop function if exists public.programs_bump_terms_version();
alter table public.registrations drop column if exists cancellation_terms_at_booking;
alter table public.programs drop constraint if exists programs_cancellation_terms_chk;
alter table public.programs drop column if exists cancellation_terms, drop column if exists cancellation_terms_version;
drop function if exists public.valid_cancellation_terms(jsonb);
commit;
