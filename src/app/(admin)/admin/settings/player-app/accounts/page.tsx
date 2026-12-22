import Link from "next/link";
import { Badge, Button, Card, CardBody, EmptyState, ErrorState, Input, Select } from "@/components/ui";
import { playerPortalOn } from "@/components/player-access/load";
import { getSessionUser } from "@/lib/auth/get-user";
import { getI18n } from "@/lib/i18n/server";
import { ADMIN_LIST_STATUSES } from "@/lib/player/admin";
import { listAdminPlayerAccounts } from "@/lib/player/admin-data";

export async function generateMetadata() {
  const { t } = await getI18n();
  return { title: t("playerAccess.admin.list.title") };
}

/**
 * Admin > Settings > Player app > Player logins to follow up (founder request
 * 2026-12-22): players whose login waits for a guardian (default), is in its
 * confirmation window, or is turned off, so the office can follow up with
 * families who are stuck. Names, family, age and dates only. Filter by status
 * and name / family (GET form, shareable URL). The RPC re-checks admin + club.
 */
export default async function PlayerAccountsFollowUpPage({ searchParams }: { searchParams: Promise<{ status?: string; q?: string }> }) {
  const { t, f } = await getI18n();
  const me = await getSessionUser();
  if (!me?.orgId || !me.roles.includes("admin")) return <ErrorState title={t("playerPortal.errors.NOT_AUTHORIZED")} />;
  const sp = await searchParams;
  const on = await playerPortalOn();
  const res = await listAdminPlayerAccounts({ status: sp.status, q: sp.q });
  const statusLabel = (s: (typeof ADMIN_LIST_STATUSES)[number]) => ({
    pending: t("playerAccess.admin.list.statuses.pending"),
    unconfirmed: t("playerAccess.admin.list.statuses.unconfirmed"),
    revoked: t("playerAccess.admin.list.statuses.revoked"),
    active: t("playerAccess.admin.list.statuses.active"),
    all: t("playerAccess.admin.list.statuses.all"),
  })[s];
  const rowStatus = (r: { status: "pending" | "active" | "revoked"; unconfirmed: boolean }) =>
    r.unconfirmed ? { label: statusLabel("unconfirmed"), tone: "warning" as const }
      : r.status === "pending" ? { label: statusLabel("pending"), tone: "warning" as const }
      : r.status === "revoked" ? { label: statusLabel("revoked"), tone: "danger" as const }
      : { label: statusLabel("active"), tone: "success" as const };

  return (
    <div className="space-y-4" data-testid="player-accounts-followup">
      <div className="max-w-3xl">
        <Link href="/admin/settings/player-app" className="text-xs text-brand-primary hover:underline">{t("playerAccess.settings.title")}</Link>
        <h2 className="mt-1 font-display text-xl font-semibold text-text">{t("playerAccess.admin.list.title")}</h2>
        <p className="mt-1 text-sm text-text-muted">{t("playerAccess.admin.list.intro")}</p>
        {!on && <p role="status" className="mt-3 rounded-md border border-info/30 bg-info-soft p-3 text-sm text-text">{t("playerAccess.admin.featureOff")}</p>}
      </div>
      <form method="get" className="flex flex-wrap items-end gap-3" data-testid="player-accounts-filter">
        <label className="text-xs text-text-muted">{t("playerAccess.admin.list.status")}
          <Select name="status" defaultValue={res.status} className="mt-1 h-10 w-52" data-testid="player-accounts-status">
            {ADMIN_LIST_STATUSES.map((s) => <option key={s} value={s}>{statusLabel(s)}</option>)}
          </Select>
        </label>
        <label className="text-xs text-text-muted">{t("playerAccess.admin.list.search")}
          <Input name="q" defaultValue={res.q} maxLength={80} className="mt-1 h-10 w-56" data-testid="player-accounts-q" />
        </label>
        <Button type="submit" size="sm" variant="secondary" data-testid="player-accounts-apply">{t("playerAccess.admin.list.apply")}</Button>
      </form>
      {res.error ? (
        <ErrorState title={t("playerAccess.admin.list.error")} />
      ) : res.rows.length === 0 ? (
        <EmptyState title={t("playerAccess.admin.list.empty")} />
      ) : (
        <Card>
          <CardBody className="p-0">
            <ul className="divide-y divide-border-soft" data-testid="player-accounts-rows">
              {res.rows.map((r) => {
                const st = rowStatus(r);
                const ends = r.status === "pending" ? r.expiresAt : r.unconfirmed ? r.confirmBy : null;
                return (
                  <li key={r.athleteId} className="grid grid-cols-1 gap-1 px-4 py-3 sm:grid-cols-[1.6fr_1.2fr_0.5fr_1fr_1fr_0.8fr_auto] sm:items-center sm:gap-3">
                    <Link href={`/admin/athletes/${r.athleteId}`} className="truncate text-sm font-medium text-text hover:text-brand-primary">
                      {r.firstName} {r.lastName}
                    </Link>
                    <span className="truncate text-sm text-text-secondary">
                      <span className="sm:hidden">{t("playerAccess.admin.list.family")}: </span>
                      {r.familyId ? <Link href={`/admin/families/${r.familyId}`} className="hover:text-brand-primary">{r.familyName ?? "—"}</Link> : "—"}
                    </span>
                    <span className="text-sm text-text-secondary"><span className="sm:hidden">{t("playerAccess.admin.list.age")}: </span>{r.age ?? "—"}</span>
                    <span><Badge tone={st.tone}>{st.label}</Badge></span>
                    <span className="text-xs text-text-muted">
                      {t("playerAccess.admin.list.since")} {r.createdAt ? f.date(r.createdAt) : "—"}
                      {ends ? <> · {t("playerAccess.admin.list.ends")} {f.date(ends)}</> : null}
                    </span>
                    <span className="text-xs text-text-muted">
                      {t("playerAccess.admin.list.guardians")}: {r.guardiansWithLogin > 0 ? f.number(r.guardiansWithLogin) : t("playerAccess.admin.list.none")}
                    </span>
                    <Link href={`/admin/athletes/${r.athleteId}`} className="text-xs text-brand-primary hover:underline">{t("playerAccess.admin.list.open")}</Link>
                  </li>
                );
              })}
            </ul>
          </CardBody>
        </Card>
      )}
    </div>
  );
}
