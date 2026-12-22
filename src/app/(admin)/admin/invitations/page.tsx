import { Mail } from "lucide-react";
import { createClient } from "@/lib/supabase/server";
import { PageHeader, DataTable, EmptyState, Badge, type Column } from "@/components/ui";
import { getFormatter, getTranslations } from "@/lib/i18n/server";
import type { Translator } from "@/lib/i18n/translator";
import type { Formatter } from "@/lib/format";
import { listUnlinkedCoaches } from "@/lib/data/coaches";
import { inviteActions, inviteDisplayStatus, inviteTone, type InviteDisplayStatus } from "@/lib/auth/invite-status";
import { InviteForm } from "./invite-form";
import { InviteRowActions } from "./invite-row-actions";
import { TestInviteButton } from "./test-invite-button";

type Invite = {
  id: string;
  email: string;
  role: string;
  status: string;
  created_at: string;
  expires_at: string;
  last_sent_at: string | null;
  opened_at: string | null;
  send_status: string | null;
  send_count: number;
  is_test: boolean;
  renewal_requested_at: string | null;
  display: InviteDisplayStatus;
};

const columnsFor = (f: Formatter, t: Translator): Column<Invite>[] => [
  {
    key: "email",
    header: t("common.email"),
    render: (r) => (
      <span className="flex flex-wrap items-center gap-1.5">
        <span className="font-medium text-ink">{r.email}</span>
        {r.is_test && <Badge tone="info">{t("adminInvitations.testBadge")}</Badge>}
      </span>
    ),
  },
  { key: "role", header: t("adminInvitations.colRole"), render: (r) => (r.is_test ? "—" : t.dynamic(`roles.${r.role}`, undefined, r.role)) },
  {
    key: "created_at",
    header: t("adminInvitations.colSent"),
    render: (r) => (
      <span>
        {f.date(r.last_sent_at ?? r.created_at)}
        {r.send_count > 1 && <span className="block text-xs text-ink-3">{t("adminInvitations.sendCount", { count: r.send_count })}</span>}
      </span>
    ),
  },
  { key: "expires_at", header: t("adminInvitations.colExpires"), render: (r) => f.date(r.expires_at) },
  {
    key: "status",
    header: t("common.status"),
    render: (r) => (
      <span className="flex flex-col items-start gap-1">
        <Badge tone={inviteTone(r.display)}>{t.dynamic(`adminInvitations.state.${r.display}`, undefined, r.display)}</Badge>
        {r.display === "opened" && r.opened_at && <span className="text-xs text-ink-3">{t("adminInvitations.openedOn", { date: f.date(r.opened_at) })}</span>}
        {r.renewal_requested_at && r.status !== "accepted" && <span className="text-xs text-warning">{t("adminInvitations.renewalRequested")}</span>}
      </span>
    ),
  },
  {
    key: "actions",
    header: t("common.actions"),
    render: (r) => {
      const a = inviteActions(r.display);
      return a.resend || a.revoke ? <InviteRowActions id={r.id} canResend={a.resend} canRevoke={a.revoke} /> : null;
    },
  },
];

export default async function InvitationsPage({ searchParams }: { searchParams: Promise<{ role?: string; coachId?: string }> }) {
  const sp = await searchParams;
  const t = await getTranslations();
  const columns = columnsFor(await getFormatter(), t);
  const supabase = await createClient();
  // RLS returns only this org's invitations, and only to admins.
  const { data } = await supabase
    .from("invitations")
    .select("id, email, role, status, created_at, expires_at, last_sent_at, opened_at, send_status, send_count, is_test, renewal_requested_at")
    .order("created_at", { ascending: false })
    .limit(300);
  const now = new Date();
  const rows = ((data ?? []) as Omit<Invite, "display">[]).map((r) => ({ ...r, display: inviteDisplayStatus(r, now) }));

  // Families to attach a parent invite to (RLS-scoped).
  const { data: families } = await supabase
    .from("families")
    .select("id, name")
    .order("name");

  // Coaches without a login: an invite for the coach role links the coach row
  // to the account when the invite is accepted.
  const coaches = await listUnlinkedCoaches();
  const defaultRole = sp.role === "coach" ? "coach" : undefined;
  const defaultCoachId = defaultRole && coaches.some((c) => c.id === sp.coachId) ? sp.coachId : undefined;

  return (
    <div className="animate-fade-up">
      <PageHeader
        title={t("adminInvitations.title")}
        description={t("adminInvitations.description")}
        actions={<TestInviteButton />}
      />
      <div className="mb-6">
        <InviteForm
          families={(families ?? []) as { id: string; name: string }[]}
          coaches={coaches}
          defaultRole={defaultRole}
          defaultCoachId={defaultCoachId}
        />
      </div>
      <DataTable
        columns={columns}
        rows={rows}
        getRowKey={(r) => r.id}
        empty={<EmptyState icon={<Mail className="h-5 w-5" />} title={t("adminInvitations.empty")} description={t("adminInvitations.emptyHint")} />}
      />
    </div>
  );
}
