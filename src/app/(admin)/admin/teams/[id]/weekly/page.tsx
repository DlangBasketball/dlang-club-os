import { redirect } from "next/navigation";

/** Old "Weekly schedule" link: the one "Add session" form now covers it. */
export default async function AdminTeamWeeklyPage({ params }: { params: Promise<{ id: string }> }) {
  const { id } = await params;
  redirect(`/admin/schedule/sessions/new?team=${encodeURIComponent(id)}`);
}
