-- Player portal QA fixes (docs/audit/2026-12-20/fixes/WAVE2-player-qa.md).
-- Additive and idempotent: create or replace only. No table, policy or grant change.
--
-- 1) player_accounts.method flipped to 'self_join' when a player linked by an
--    invitation (method 'email') made their FIRST camp / PT request within a
--    minute of the link: player_request_prepare() writes the same 'self'
--    booker row as player_self_join(), and the marker trigger matched on
--    "created in the last minute". Guardians then saw "Signed up themselves"
--    instead of "Own e-mail". player_self_join() links and writes the booker
--    row in ONE transaction, so the marker now requires the account row to be
--    created in the current transaction (created_at = now(), transaction time).

create or replace function public.player_accounts_self_join_mark()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if new.relation = 'self' then
    update public.player_accounts pa set method = 'self_join'
     where pa.athlete_id = new.athlete_id and pa.profile_id = new.profile_id and pa.method = 'email'
       and pa.created_at = now();
  end if;
  return null;
end $$;
