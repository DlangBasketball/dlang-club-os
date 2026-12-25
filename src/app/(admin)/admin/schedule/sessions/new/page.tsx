import Link from "next/link";
import { ChevronLeft } from "lucide-react";
import { Card, CardBody, EmptyState, ErrorState, PageHeader } from "@/components/ui";
import { AddSessionForm } from "@/components/schedule/add-session-form";
import { listTeams, listVenues } from "@/lib/sportsops/data";
import { teamTrainingEnds } from "@/lib/attendance/data";
import { dayKey } from "@/lib/sportsops/time";
import { requireRole } from "@/lib/auth/get-user";
import { getTranslations } from "@/lib/i18n/server";

export async function generateMetadata() {
  const t = await getTranslations();
  return { title: t("weeklySchedule.pageTitle") };
}

/** Admin "Add session": any active team; ?team= preselects one (from the team page). */
export default async function AdminAddSessionPage({ searchParams }: { searchParams: Promise<{ team?: string }> }) {
  await requireRole(["admin"]);
  const sp = await searchParams;
  const [teams, venues, t] = await Promise.all([listTeams(), listVenues(), getTranslations()]);
  const error = teams.error ?? venues.error;
  if (error) return <div className="animate-fade-up"><PageHeader title={t("weeklySchedule.pageTitle")} /><ErrorState message={error} /></div>;
  const active = teams.data!.filter((x) => x.isActive);
  if (!active.length) return <div className="animate-fade-up"><PageHeader title={t("weeklySchedule.pageTitle")} /><EmptyState title={t("weeklySchedule.noTeam")} /></div>;
  const ends = await teamTrainingEnds(active.map((x) => ({ id: x.id, seasonId: x.seasonId })));
  const initial = active.find((x) => x.id === sp.team) ?? active[0];
  const back = sp.team && initial.id === sp.team ? `/admin/teams/${initial.id}` : "/admin/schedule";
  return (
    <div className="animate-fade-up max-w-3xl space-y-4">
      <Link href={back} className="inline-flex items-center gap-1 text-xs text-text-muted hover:text-text"><ChevronLeft className="h-3.5 w-3.5" aria-hidden /> {t("common.back")}</Link>
      <PageHeader title={t("weeklySchedule.pageTitle")} />
      <Card><CardBody>
        <AddSessionForm initialTeamId={initial.id} returnTo={back} defaultFrom={dayKey(new Date())}
          teams={active.map((x) => ({ id: x.id, name: x.name, defaultUntil: ends.get(x.id) ?? null }))}
          venues={venues.data!.filter((v) => v.isActive).map((v) => ({ id: v.id, name: v.name, spaces: v.spaces }))} />
      </CardBody></Card>
    </div>
  );
}
