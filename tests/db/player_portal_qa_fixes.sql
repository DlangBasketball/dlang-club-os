-- ============================================================================
-- Player portal QA fixes (migration 20250420109830). SYNTHETIC DATA ONLY.
-- 1. An e-mail-invited player's first request (a later transaction) keeps
--    method 'email'; the self-join path still marks 'self_join' (asserted in
--    tests/db/player_portal.sql). Cross-org: the marker never touches another
--    org's account.
-- Every assertion prints PASS/FAIL.
-- ============================================================================
\set ON_ERROR_STOP on
set client_min_messages = notice;

create schema ppq;
create function ppq.ok(p_cond boolean, p_msg text) returns void language plpgsql as $$
begin
  raise notice '%', case when coalesce(p_cond, false) then 'PASS — ' else 'FAIL — ' end || p_msg;
end $$;

insert into auth.users (id, email, email_confirmed_at, raw_user_meta_data) values
  ('00000000-0000-0000-0000-00000000ab11', 'ppq-player@example.test', now(), '{"full_name":"Synthetic Invited Player"}'),
  ('10000000-0000-0000-0000-00000000ab12', 'ppq-player-b@example.test', now(), '{"full_name":"Synthetic Player Org B"}');
update public.profiles set org_id = '00000000-0000-0000-0000-000000000001' where id = '00000000-0000-0000-0000-00000000ab11';
update public.profiles set org_id = '10000000-0000-0000-0000-000000000002' where id = '10000000-0000-0000-0000-00000000ab12';

-- Transaction 1: the invitation links the player (method email).
insert into public.families (id, org_id, name) values
  ('00000000-0000-0000-0000-00000000abf1', '00000000-0000-0000-0000-000000000001', 'Synthetic QA family'),
  ('10000000-0000-0000-0000-00000000abf2', '10000000-0000-0000-0000-000000000002', 'Synthetic QA family B');
insert into public.athletes (id, org_id, family_id, first_name, last_name, dob) values
  ('00000000-0000-0000-0000-00000000ab51', '00000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-00000000abf1', 'Synth', 'Invited', current_date - interval '14 years'),
  ('10000000-0000-0000-0000-00000000ab52', '10000000-0000-0000-0000-000000000002', '10000000-0000-0000-0000-00000000abf2', 'Synth', 'OrgB', current_date - interval '14 years');
update public.athletes set player_profile_id = '00000000-0000-0000-0000-00000000ab11' where id = '00000000-0000-0000-0000-00000000ab51';
update public.athletes set player_profile_id = '10000000-0000-0000-0000-00000000ab12' where id = '10000000-0000-0000-0000-00000000ab52';

-- Transaction 2: the player's first request writes the 'self' booker row (as player_request_prepare does).
insert into public.participant_bookers (org_id, athlete_id, profile_id, scope, relation, display_name, display_dob)
values ('00000000-0000-0000-0000-000000000001', '00000000-0000-0000-0000-00000000ab51', '00000000-0000-0000-0000-00000000ab11',
        'status_only', 'self', 'Synth Invited', current_date - interval '14 years');

do $$
begin
  perform ppq.ok((select method from public.player_accounts where athlete_id = '00000000-0000-0000-0000-00000000ab51') = 'email',
                 'invited player: a later self booker row (first request) keeps method email');
  perform ppq.ok((select method from public.player_accounts where athlete_id = '10000000-0000-0000-0000-00000000ab52') = 'email',
                 'cross-org: the org-B account is untouched');
end $$;

-- Same transaction (the self-join shape): link + self booker row -> self_join.
begin;
update public.athletes set player_profile_id = null where id = '10000000-0000-0000-0000-00000000ab52';
delete from public.player_accounts where athlete_id = '10000000-0000-0000-0000-00000000ab52';
update public.athletes set player_profile_id = '10000000-0000-0000-0000-00000000ab12' where id = '10000000-0000-0000-0000-00000000ab52';
insert into public.participant_bookers (org_id, athlete_id, profile_id, scope, relation, display_name, display_dob)
values ('10000000-0000-0000-0000-000000000002', '10000000-0000-0000-0000-00000000ab52', '10000000-0000-0000-0000-00000000ab12',
        'status_only', 'self', 'Synth OrgB', current_date - interval '14 years');
commit;
do $$
begin
  perform ppq.ok((select method from public.player_accounts where athlete_id = '10000000-0000-0000-0000-00000000ab52') = 'self_join',
                 'link + self booker row in one transaction (self-join) -> method self_join');
  perform ppq.ok((select method from public.player_accounts where athlete_id = '00000000-0000-0000-0000-00000000ab51') = 'email',
                 'cross-org: the org-A account is untouched by org B''s self-join');
end $$;
