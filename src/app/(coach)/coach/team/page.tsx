import Link from "next/link";
import { CalendarPlus, CalendarRange, Eye, Shield } from "lucide-react";
import { getTranslations } from "@/lib/i18n/server";
import { PageHeader, Button, Card, CardHeader, CardTitle, CardBody, Badge, EmptyState, ErrorState } from "@/components/ui";
import { RosterManager } from "@/components/teams/roster-manager";
import { EventList } from "@/components/schedule/event-views";
import { getMyCoachTeams, getOtherClubTeams, listUpcomingEvents, rsvpCounts, type ClubTeamLite } from "@/lib/sportsops/data";
import type { Translator } from "@/lib/i18n";
import { getTenant } from "@/lib/tenant/server";
import { NeedsTeamPanel } from "@/components/teams/needs-team-panel";
import { InviteLinkCard } from "@/components/teams/invite-link-card";
import { teamInviteUrl } from "@/lib/teams/invite-link";
import { getPlacementQueue } from "@/lib/data/team-placement";

export async function generateMetadata() {
  const t = await getTranslations();
  return { title: t("nav.myTeam") };
}

export default async function CoachTeamPage({ searchParams }: { searchParams: Promise<{ team?: string }> }) {
  const tenant = await getTenant();
  const tr = await getTranslations();
  const sp = await searchParams;
  const teams = await getMyCoachTeams();
  if (teams.error !== null) return <div className="animate-fade-up"><PageHeader title={tr("nav.myTeam")} /><ErrorState message={teams.error} /></div>;
  const others = await getOtherClubTeams(teams.data.map((t) => t.id));
  const otherTeams = others.data?.teams ?? [];
  const viewing = otherTeams.find((t) => t.id === sp.team) ?? (!teams.data.length ? otherTeams[0] : undefined);
  if (viewing) return <OtherTeamView tr={tr} team={viewing} mine={teams.data.map((t) => ({ id: t.id, name: t.name }))} others={otherTeams} />;
  if (!teams.data.length) {
    return (
      <div className="animate-fade-up">
        <PageHeader title={tr("nav.myTeam")} />
        <EmptyState icon={<Shield className="h-5 w-5" />} title={tr("coachTeam.noTeamTitle")} description={tr("coachTeam.noTeamHint")} />
      </div>
    );
  }
  const team = teams.data.find((t) => t.id === sp.team) ?? teams.data[0];
  const [upcoming, placement] = await Promise.all([
    listUpcomingEvents({ teamIds: [team.id], limit: 12 }),
    getPlacementQueue({ teamIds: teams.data.map((x) => x.id) }),
  ]);
  const counts = await rsvpCounts((upcoming.data ?? []).map((e) => e.id));
  const active = team.roster.filter((r) => r.status !== "inactive");

  return (
    <div className="animate-fade-up space-y-6">
      <PageHeader title={team.name} description={[team.sport, team.ageGroup, team.level, team.seasonName].filter(Boolean).join(" · ") || undefined}
        actions={<div className="flex flex-wrap gap-2">
          <Link href={`/coach/team/weekly?team=${team.id}`}><Button size="sm" variant="secondary"><CalendarRange className="h-4 w-4" aria-hidden /> {tr("weeklySchedule.button")}</Button></Link>
          <Link href={`/coach/team/events/new?team=${team.id}`}><Button size="sm"><CalendarPlus className="h-4 w-4" /> {tr("media.team.addEvent")}</Button></Link>
        </div>} />

      <NeedsTeamPanel items={placement.items} teams={placement.teams} canLink={placement.canLink} compact />

      <TeamChips tr={tr} activeId={team.id} mine={teams.data.map((t) => ({ id: t.id, name: t.name }))} others={otherTeams} />

      <Card>
        <CardHeader><CardTitle>{tr("coachTeam.upcoming")}</CardTitle><span className="text-xs text-ink-3">{tr("coachTeam.tapHint")}</span></CardHeader>
        <CardBody>
          {upcoming.error !== null ? <ErrorState compact message={upcoming.error} /> :
            <EventList events={upcoming.data} href={(id) => `/coach/team/events/${id}`} rsvp={counts}
              empty={<p className="text-sm text-ink-3">{tr("coachTeam.nothingYet")}</p>} />}
        </CardBody>
      </Card>

      <InviteLinkCard url={await teamInviteUrl(team.id, tenant.slug ?? null)} teamName={team.name} />

      <section>
        <h2 className="mb-3 text-lg font-semibold">{tr("attendance.roster")} <span className="text-sm font-normal text-ink-3">({active.length})</span></h2>
        {/* Coaches maintain jersey/position/status; adding athletes is an admin task (athlete records are org-wide). */}
        <RosterManager teamId={team.id} roster={team.roster} athletes={[]} canAdd={false} />
      </section>
    </div>
  );
}

type TeamRef = { id: string; name: string };

/** My teams first, then (when the club allows it) every other club team, read-only. */
function TeamChips({ tr, activeId, mine, others }: { tr: Translator; activeId: string; mine: TeamRef[]; others: ClubTeamLite[] }) {
  if (mine.length + others.length < 2) return null;
  return (
    <div className="space-y-2">
      {mine.length > 0 && (
        <div className="flex flex-wrap gap-2">
          {mine.map((t) => (
            <Link key={t.id} href={`/coach/team?team=${t.id}`}><Badge tone={t.id === activeId ? "maroon" : "neutral"}>{t.name}</Badge></Link>
          ))}
        </div>
      )}
      {others.length > 0 && (
        <div className="flex flex-wrap items-center gap-2">
          <span className="text-xs uppercase tracking-wide text-ink-3">{tr("coachTeam.otherTeams")}</span>
          {others.map((t) => (
            <Link key={t.id} href={`/coach/team?team=${t.id}`}><Badge tone={t.id === activeId ? "maroon" : "neutral"}>{t.name}</Badge></Link>
          ))}
        </div>
      )}
    </div>
  );
}

/** Another club team's schedule: view only. Coaches can open an event and offer to stand in. */
async function OtherTeamView({ tr, team, mine, others }: { tr: Translator; team: ClubTeamLite; mine: TeamRef[]; others: ClubTeamLite[] }) {
  const upcoming = await listUpcomingEvents({ teamIds: [team.id], limit: 12 });
  const desc = [team.ageGroup, team.level, team.headCoach ? tr("coachTeam.headCoach", { name: team.headCoach }) : null].filter(Boolean).join(" · ");
  return (
    <div className="animate-fade-up space-y-6">
      <PageHeader title={team.name} description={desc || undefined}
        actions={<Badge tone="neutral"><Eye className="h-3.5 w-3.5" aria-hidden /> {tr("coachTeam.viewOnly")}</Badge>} />
      <TeamChips tr={tr} activeId={team.id} mine={mine} others={others} />
      <Card>
        <CardHeader><CardTitle>{tr("coachTeam.upcoming")}</CardTitle><span className="text-xs text-ink-3">{tr("coachTeam.coverHint")}</span></CardHeader>
        <CardBody>
          {upcoming.error !== null ? <ErrorState compact message={upcoming.error} /> :
            <EventList events={upcoming.data} href={(id) => `/coach/team/events/${id}`}
              empty={<p className="text-sm text-ink-3">{tr("coachTeam.nothingYet")}</p>} />}
        </CardBody>
      </Card>
    </div>
  );
}
