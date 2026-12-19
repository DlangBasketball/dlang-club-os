# Team placement and weekly schedule

## Sign-up -> team (migration 20250420107300_team_placement.sql)

A player joins a team automatically when the team is clear:

| Programme | When | Team |
|---|---|---|
| Selection (EYBL-style) | enrolment (first payment, plan, sponsorship, "enrol now") | the age group's team; else the programme's single linked team (`teams.program_id`) |
| Team programme (`recurring_team`, or any programme with a linked team) | registration becomes `confirmed` (paid, free, staff-confirmed; insert or update) | the programme's single linked team |

When the team is not clear (no team, or several), the player appears in **Needs a team**:
admin Teams, admin Approvals, the selection roster, coach Team and coach Approvals.
Staff choose the team and tap **Place**. An admin can also tick "put future sign-ups on this team",
which links the team to the programme so later sign-ups land there by themselves.

Who may place: admins (any team of the club); coaches only on their programme's own teams
(the team's coach or a coach of the programme). Pending (unpaid) sign-ups can be placed early;
selection players must be enrolled. The plain roster add still refuses selection teams;
placement goes through `team_place_player`, which checks the enrolment.

## Weekly schedule

Team page -> **Weekly schedule** (admin and coach): one line per practice day (day, start, end, place),
from a start date until the season's training end. Each line becomes a weekly series, so it skips club breaks,
stays inside the season, and can be changed "this and following" later. Venue clashes are shown per line
with "Create anyway" for shared venues; same-court clashes are always refused.

Also:
- Coaches can edit their team's events (time, place, details): event -> **Edit event**.
- Coaches no longer see "Club-wide" when creating events (it always failed for them).
- Training plan links on the admin event page and the coach training page.
- Training plan -> **Use this plan for later trainings too**: copies to the rest of the weekly series or the
  team's trainings in the next 8 weeks; existing plans are kept unless "replace" is ticked; attachments are not copied.
