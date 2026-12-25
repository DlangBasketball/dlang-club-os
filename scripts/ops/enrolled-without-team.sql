-- Read-only report: children marked enrolled / confirmed in a team programme
-- who are on none of the programme's teams. Changes nothing, deletes nothing.
-- Run in the Supabase SQL editor of the project to check (needs migration
-- 20250420107300_team_placement.sql). Place them from Admin > Approvals >
-- "Needs a team", or from the team page > "Add players to this team".
--
-- Shows first names and birth year only.
select o.name                          as club,
       q.program_name                  as programme,
       q.first_name,
       q.birth_year,
       q.source,
       q.status,
       q.division_name,
       (select t.name from public.teams t where t.id = q.suggested_team_id) as suggested_team,
       q.since
  from public.organizations o
  cross join lateral (
    select p.id as program_id, p.name as program_name, a.first_name, extract(year from a.dob)::int as birth_year,
           'selection'::text as source, pa.status::text as status, d.name as division_name, d.team_id as suggested_team_id,
           pa.updated_at as since
      from public.program_applications pa
      join public.programs p on p.id = pa.program_id
      join public.athletes a on a.id = pa.athlete_id
      left join public.program_divisions d on d.id = pa.division_id
     where pa.org_id = o.id and pa.status = 'enrolled' and a.archived_at is null
       and not public.tp_on_program_team(pa.program_id, pa.athlete_id)
    union all
    select p.id, p.name, a.first_name, extract(year from a.dob)::int, 'registration', r.status::text, null, null, r.updated_at
      from public.registrations r
      join public.programs p on p.id = r.program_id
      join public.athletes a on a.id = r.athlete_id
     where r.org_id = o.id and r.status = 'confirmed' and a.archived_at is null
       and public.tp_is_team_program(r.program_id)
       and not public.tp_on_program_team(r.program_id, r.athlete_id)
  ) q
 order by o.name, q.program_name, q.first_name;
