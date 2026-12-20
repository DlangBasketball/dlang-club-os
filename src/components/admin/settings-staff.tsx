"use client";
import * as React from "react";
import Link from "next/link";
import { useRouter } from "next/navigation";
import { X, UserPlus, Mail } from "lucide-react";
import { Card, CardHeader, CardTitle, CardBody, Button, Badge } from "@/components/ui";
import { assignRole, removeRole } from "@/lib/actions/staff";
import type { StaffMember, PendingInvite } from "@/lib/data/staff";
import { useT } from "@/lib/i18n/client";

const ROLES = ["admin", "finance", "coach"];
const ROLE_TONE: Record<string, "maroon" | "warning" | "neutral"> = { admin: "maroon", finance: "warning", coach: "neutral" };

export function StaffTable({ staff, invites, selfId }: { staff: StaffMember[]; invites: PendingInvite[]; selfId: string }) {
  const router = useRouter();
  const t = useT();
  const role = (r: string) => t.dynamic(`roles.${r}`, undefined, r);
  const [busy, setBusy] = React.useState<string | null>(null);
  async function add(pid: string, role: string) { if (!role) return; setBusy(pid); await assignRole(pid, role); setBusy(null); router.refresh(); }
  async function rm(pid: string, role: string) { setBusy(pid + role); await removeRole(pid, role); setBusy(null); router.refresh(); }

  return (
    <div className="space-y-6">
      <Card>
        <CardHeader><div className="flex items-center justify-between"><CardTitle>{t("settingsStaff.title")}</CardTitle><Link href="/admin/invitations"><Button size="sm" variant="secondary"><UserPlus className="h-4 w-4" /> {t("settingsStaff.invite")}</Button></Link></div></CardHeader>
        <CardBody className="p-0">
          <ul>
            {staff.map((m) => (
              <li key={m.profileId} className="flex items-center justify-between gap-3 border-b border-line-soft px-5 py-3 last:border-0">
                <div className="min-w-0"><div className="truncate text-sm text-ink">{m.name}{m.profileId === selfId && <span className="ml-2 text-xs text-ink-4">{t("settingsStaff.you")}</span>}</div><div className="truncate text-xs text-ink-3">{m.email}</div></div>
                <div className="flex shrink-0 flex-wrap items-center gap-1.5">
                  {m.roles.map((r) => (
                    <span key={r} className="inline-flex items-center gap-1">
                      <Badge tone={ROLE_TONE[r] ?? "neutral"}>{role(r)}</Badge>
                      {!(m.profileId === selfId && r === "admin") && <button onClick={() => rm(m.profileId, r)} disabled={busy !== null} aria-label={t("settingsStaff.removeRole", { role: role(r) })} className="text-ink-4 hover:text-danger"><X className="h-3 w-3" /></button>}
                    </span>
                  ))}
                  <select aria-label={t("settingsStaff.addRole", { name: m.name })} onChange={(e) => { add(m.profileId, e.target.value); e.target.value = ""; }} disabled={busy !== null} className="ml-1 rounded border border-line bg-surface-input px-2 py-1 text-xs text-ink-3" defaultValue="">
                    <option value="">{t("settingsStaff.addRoleOption")}</option>
                    {ROLES.filter((r) => !m.roles.includes(r)).map((r) => <option key={r} value={r}>{role(r)}</option>)}
                  </select>
                </div>
              </li>
            ))}
          </ul>
        </CardBody>
      </Card>

      {invites.length > 0 && (
        <Card>
          <CardHeader><CardTitle className="flex items-center gap-2"><Mail className="h-4 w-4" /> {t("settingsStaff.pending")}</CardTitle></CardHeader>
          <CardBody className="p-0"><ul>{invites.map((i) => (
            <li key={i.id} className="flex items-center justify-between border-b border-line-soft px-5 py-3 last:border-0"><span className="text-sm text-ink">{i.email}</span><div className="flex items-center gap-2"><Badge tone="neutral">{role(i.role)}</Badge><Badge tone="warning">{t.dynamic(`status.${i.status}`, undefined, i.status)}</Badge></div></li>
          ))}</ul></CardBody>
        </Card>
      )}
    </div>
  );
}

// Cell values: "✓" full access, "—" none, otherwise a settingsStaff.access.* key.
type Access = "✓" | "—" | "viewOwn" | "view" | "assigned" | "own" | "ownSessions" | "receive";
const CAPS: { area: "settings" | "invoices" | "families" | "attendance" | "bookings" | "documents" | "notifications"; admin: Access; finance: Access; coach: Access; parent: Access }[] = [
  { area: "settings", admin: "✓", finance: "—", coach: "—", parent: "—" },
  { area: "invoices", admin: "✓", finance: "✓", coach: "—", parent: "viewOwn" },
  { area: "families", admin: "✓", finance: "view", coach: "assigned", parent: "own" },
  { area: "attendance", admin: "✓", finance: "—", coach: "ownSessions", parent: "viewOwn" },
  { area: "bookings", admin: "✓", finance: "view", coach: "own", parent: "own" },
  { area: "documents", admin: "✓", finance: "view", coach: "assigned", parent: "own" },
  { area: "notifications", admin: "✓", finance: "✓", coach: "—", parent: "receive" },
];
export function RolesMatrix() {
  const t = useT();
  const cell = (a: Access) => (a === "✓" || a === "—" ? a : t(`settingsStaff.access.${a}`));
  return (
    <Card>
      <CardHeader><CardTitle>{t("settingsStaff.matrixTitle")}</CardTitle></CardHeader>
      <CardBody className="overflow-x-auto p-0">
        <table className="w-full text-sm">
          <thead><tr className="border-b border-line text-left text-xs uppercase tracking-wide text-ink-3"><th className="px-5 py-2">{t("settingsStaff.area")}</th><th className="px-3 py-2">{t("roles.admin")}</th><th className="px-3 py-2">{t("roles.finance")}</th><th className="px-3 py-2">{t("roles.coach")}</th><th className="px-3 py-2">{t("roles.parent")}</th></tr></thead>
          <tbody>{CAPS.map((c) => (
            <tr key={c.area} className="border-b border-line-soft last:border-0"><td className="px-5 py-2 text-ink">{t(`settingsStaff.areas.${c.area}`)}</td><td className="px-3 py-2 text-ink-2">{cell(c.admin)}</td><td className="px-3 py-2 text-ink-2">{cell(c.finance)}</td><td className="px-3 py-2 text-ink-2">{cell(c.coach)}</td><td className="px-3 py-2 text-ink-2">{cell(c.parent)}</td></tr>
          ))}</tbody>
        </table>
      </CardBody>
    </Card>
  );
}
