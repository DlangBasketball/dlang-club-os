import Link from "next/link";
import { redirect } from "next/navigation";
import { Wallet } from "lucide-react";
import { Badge, Card, CardBody, CardHeader, CardTitle, EmptyState, PageHeader } from "@/components/ui";
import { getSessionUser } from "@/lib/auth/get-user";
import { getI18n } from "@/lib/i18n/server";
import { getStuckEnrolments, getUnpaidEnrolledPlayers } from "@/lib/data/enrolment-payments";
import { PaymentStatusBadge } from "@/components/teams/payment-status-badge";
import { StuckEnrolmentsPanel } from "@/components/teams/stuck-enrolments-panel";

export async function generateMetadata() {
  const { t } = await getI18n();
  return { title: t("enrolmentPayments.unpaid.title") };
}

/**
 * Enrolled but not paid (admin + finance). Club-team players are on their
 * team whatever the payment state; a late payment never removes anyone. Admins
 * also see children still waiting under the old "pay first" rule and can put
 * them on the team they chose.
 */
export default async function UnpaidEnrolledPage() {
  const [me, { t, f }] = await Promise.all([getSessionUser(), getI18n()]);
  if (!me?.orgId || !(me.roles.includes("admin") || me.roles.includes("finance"))) redirect("/admin/dashboard");
  const isAdmin = me.roles.includes("admin");
  const [rows, stuck] = await Promise.all([getUnpaidEnrolledPlayers(), isAdmin ? getStuckEnrolments() : Promise.resolve([])]);

  return (
    <div className="animate-fade-up max-w-4xl space-y-5">
      <PageHeader title={t("enrolmentPayments.unpaid.title")} description={t("enrolmentPayments.unpaid.description")}
        actions={<Badge tone={rows.length ? "warning" : "neutral"}>{t("enrolmentPayments.unpaid.count", { count: rows.length })}</Badge>} />

      {isAdmin && stuck.length > 0 && <StuckEnrolmentsPanel items={stuck} />}

      <Card>
        <CardHeader><CardTitle>{t("enrolmentPayments.unpaid.listTitle")}</CardTitle></CardHeader>
        <CardBody>
          {rows.length === 0 ? (
            <EmptyState icon={<Wallet className="h-5 w-5" />} title={t("enrolmentPayments.unpaid.empty")} />
          ) : (
            <ul className="divide-y divide-border">
              {rows.map((r) => (
                <li key={`${r.athleteId}-${r.invoiceId ?? r.programName}`} className="flex flex-col gap-1 py-3 sm:flex-row sm:items-center sm:justify-between">
                  <div className="min-w-0">
                    <p className="font-medium text-text">{r.name}{r.familyName ? <span className="ms-1 text-xs text-text-muted">· {r.familyName}</span> : null}</p>
                    <p className="text-xs text-text-muted">
                      {r.programName}{r.teams ? <> · {r.teams}</> : null}
                      {r.dueDate ? <> · {t("enrolmentPayments.due", { date: f.date(r.dueDate) })}</> : null}
                    </p>
                  </div>
                  <div className="flex flex-wrap items-center gap-2 text-sm">
                    <PaymentStatusBadge status={r.status} t={t} />
                    <span className="font-medium text-text">{f.money(r.amountOpen, r.currency ?? undefined)}</span>
                    {r.invoiceId && (
                      <Link href={`/admin/invoices/${r.invoiceId}`} className="text-xs text-brand-primary hover:underline">
                        {r.invoiceNumber ?? t("enrolmentPayments.unpaid.invoice")}
                      </Link>
                    )}
                  </div>
                </li>
              ))}
            </ul>
          )}
        </CardBody>
      </Card>
    </div>
  );
}
