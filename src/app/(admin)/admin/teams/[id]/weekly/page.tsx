import Link from "next/link";
import { notFound } from "next/navigation";
import { ChevronLeft } from "lucide-react";
import { Card, CardBody, ErrorState, PageHeader } from "@/components/ui";
import { WeeklyScheduleBuilder } from "@/components/schedule/weekly-schedule-builder";
import { getTeam, listVenues } from "@/lib/sportsops/data";
import { teamTrainingEnds } from "@/lib/attendance/data";
import { dayKey } from "@/lib/sportsops/time";
import { requireRole } from "@/lib/auth/get-user";
import { getTranslations } from "@/lib/i18n/server";

export async function generateMetadata() {
  const t = await getTranslations();
  return { title: t("weeklySchedule.pageTitle") };
}

export default async function AdminTeamWeeklyPage({ params }: { params: Promise<{ id: string }> }) {
  await requireRole(["admin"]);
  const { id } = await params;
  const [team, venues, t] = await Promise.all([getTeam(id), listVenues(), getTranslations()]);
  const error = team.error ?? venues.error;
  if (error) return <div className="animate-fade-up"><PageHeader title={t("weeklySchedule.pageTitle")} /><ErrorState message={error} /></div>;
  if (!team.data) notFound();
  const ends = await teamTrainingEnds([{ id: team.data.id, seasonId: team.data.seasonId }]);
  return (
    <div className="animate-fade-up max-w-3xl space-y-4">
      <Link href={`/admin/teams/${id}`} className="inline-flex items-center gap-1 text-xs text-text-muted hover:text-text"><ChevronLeft className="h-3.5 w-3.5" aria-hidden /> {team.data.name}</Link>
      <PageHeader title={t("weeklySchedule.pageTitle")} description={team.data.name} />
      <Card><CardBody>
        <WeeklyScheduleBuilder teamId={team.data.id} teamName={team.data.name} returnTo={`/admin/teams/${id}`}
          defaultFrom={dayKey(new Date())} defaultUntil={ends.get(team.data.id) ?? null}
          venues={venues.data!.filter((v) => v.isActive).map((v) => ({ id: v.id, name: v.name, spaces: v.spaces }))} />
      </CardBody></Card>
    </div>
  );
}
