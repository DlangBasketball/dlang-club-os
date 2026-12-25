-- ============================================================================
-- Cancellation terms per programme, shown before booking and kept on the booking.
--
-- Why: the registration form asks parents to accept the "Terms & cancellation
-- policy", but no policy text was shown (T-104, audit WEB). Terms differ per
-- camp, so they live on the programme, one text per language.
--
--   * programs.cancellation_terms          {"en": "...", "fr": "..."}; null = none
--   * programs.cancellation_terms_version  goes up by one when the text changes
--   * registrations.cancellation_terms_at_booking
--       {"version": n, "terms": {...}, "recorded_at": "..."}: a copy written by
--       the database on insert, for every booking path (guest, basket, parent,
--       player, staff). It never changes afterwards.
--
-- Additive and idempotent. No existing row gets a text from this file.
-- No new table and no new policy: both columns follow the row's own RLS.
-- ============================================================================

create or replace function public.valid_cancellation_terms(p_terms jsonb)
returns boolean language sql immutable parallel safe set search_path = '' as $$
  select case
    when p_terms is null then true
    when jsonb_typeof(p_terms) <> 'object' or p_terms = '{}'::jsonb then false
    else not exists (
      select 1 from jsonb_each(p_terms) e
       where e.key !~ '^[a-z]{2}(-[A-Z]{2})?$'
          or jsonb_typeof(e.value) <> 'string'
          or length(btrim(e.value #>> '{}')) not between 1 and 4000)
  end
$$;

alter table public.programs
  add column if not exists cancellation_terms         jsonb,
  add column if not exists cancellation_terms_version integer not null default 1;
do $$ begin
  alter table public.programs add constraint programs_cancellation_terms_chk
    check (public.valid_cancellation_terms(cancellation_terms));
exception when duplicate_object then null; end $$;

alter table public.registrations
  add column if not exists cancellation_terms_at_booking jsonb;

comment on column public.programs.cancellation_terms is 'Cancellation terms by language, shown before booking';
comment on column public.registrations.cancellation_terms_at_booking is 'Copy of the programme''s cancellation terms when the booking was made; written by trigger, never changed';

create or replace function public.programs_bump_terms_version()
returns trigger language plpgsql set search_path = '' as $$
begin
  if new.cancellation_terms is distinct from old.cancellation_terms then
    new.cancellation_terms_version := old.cancellation_terms_version + 1;
  else
    new.cancellation_terms_version := old.cancellation_terms_version;
  end if;
  return new;
end $$;
drop trigger if exists trg_programs_terms_version on public.programs;
create trigger trg_programs_terms_version before update on public.programs
  for each row execute function public.programs_bump_terms_version();

-- The caller can never supply or change the copy: it always comes from the
-- programme of the same organisation.
create or replace function public.registrations_keep_terms()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if tg_op = 'UPDATE' then
    new.cancellation_terms_at_booking := old.cancellation_terms_at_booking;
    return new;
  end if;
  new.cancellation_terms_at_booking := null;
  select jsonb_build_object('version', p.cancellation_terms_version, 'terms', p.cancellation_terms, 'recorded_at', now())
    into new.cancellation_terms_at_booking
    from public.programs p
   where p.id = new.program_id and p.org_id = new.org_id and p.cancellation_terms is not null;
  return new;
end $$;
revoke all on function public.registrations_keep_terms() from public, anon, authenticated;
revoke all on function public.programs_bump_terms_version() from public, anon, authenticated;
drop trigger if exists trg_registrations_keep_terms on public.registrations;
create trigger trg_registrations_keep_terms before insert or update on public.registrations
  for each row execute function public.registrations_keep_terms();
