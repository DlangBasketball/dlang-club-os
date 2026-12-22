import { redirect } from "next/navigation";
import { Badge, ErrorState, PageHeader } from "@/components/ui";
import { ExportLink, FinanceNav, RangeForm } from "@/components/finance/finance-nav";
import { FinTable } from "@/components/finance/fin-table";
import { getSessionUser } from "@/lib/auth/get-user";
import { getI18n } from "@/lib/i18n/server";
import { todayKey } from "@/lib/finance/data";
import { qs, rangeFrom } from "@/lib/finance/params";
import { entityTotals } from "@/lib/finance/entity-report";
import { loadEntityReport } from "@/lib/finance/entity-report-data";

export async function generateMetadata() {
  const { t } = await getI18n();
  return { title: t("finance.entities.title") };
}

/** Finance per legal entity (PAY-19): invoiced, collected and open per issuing entity and currency. Admin / finance only. */
export default async function FinanceEntitiesPage({ searchParams }: { searchParams: Promise<{ from?: string; to?: string }> }) {
  const [me, { t, f }, sp] = await Promise.all([getSessionUser(), getI18n(), searchParams]);
  if (!me?.orgId || !(me.roles.includes("admin") || me.roles.includes("finance"))) redirect("/admin/dashboard");
  const range = rangeFrom(sp, todayKey());
  const res = await loadEntityReport(range);
  const header = <PageHeader title={t("finance.entities.title")} description={t("finance.entities.description")} />;
  if (res.error !== null) return <div className="animate-fade-up space-y-6">{header}<FinanceNav t={t} active="entities" /><ErrorState message={t(`finance.entities.errors.${res.error}`)} /></div>;
  const rows = res.data;
  const totals = entityTotals(rows);
  const unassigned = t("finance.reports.unassigned");

  return (
    <div className="animate-fade-up space-y-6">
      {header}
      <FinanceNav t={t} active="entities" />
      <RangeForm t={t} action="/admin/finance/entities" from={range.from} to={range.to} />
      <FinTable
        title={t("finance.entities.tableTitle")} subtitle={t("finance.entities.tableSubtitle")} caption={t("finance.entities.title")}
        actions={<ExportLink href={`/admin/finance/export${qs({ kind: "entities", from: range.from, to: range.to })}`} label={t("finance.exportCsv")} />}
        rows={rows} rowKey={(r) => `${r.entityId ?? "none"}-${r.currency}`} empty={t("finance.entities.empty")}
        cols={[
          { key: "entity", header: t("finance.entities.entity"), cell: (r) => (
            <span className="flex flex-wrap items-center gap-2">
              <span className={r.entityName ? "text-ink" : "text-ink-3"}>{r.entityName || unassigned}</span>
              <Badge tone={r.acceptsOnline ? "info" : "neutral"}>{t(r.acceptsOnline ? "finance.entities.online" : "finance.entities.bankOnly")}</Badge>
            </span>
          ) },
          { key: "cur", header: t("finance.filters.currency"), cell: (r) => r.currency },
          { key: "n", header: t("finance.entities.invoices"), align: "right", cell: (r) => f.number(r.invoiceCount) },
          { key: "inv", header: t("finance.entities.invoiced"), align: "right", cell: (r) => f.money(r.invoiced, r.currency) },
          { key: "adj", header: t("finance.entities.adjusted"), align: "right", cell: (r) => f.money(r.adjusted, r.currency) },
          { key: "col", header: t("finance.entities.collected"), align: "right", cell: (r) => f.money(r.collected, r.currency) },
          { key: "ref", header: t("finance.entities.refunded"), align: "right", cell: (r) => f.money(r.refunded, r.currency) },
          { key: "open", header: t("finance.entities.open"), align: "right", cell: (r) => f.money(r.open, r.currency) },
        ]}
      />
      {totals.length > 0 && (
        <FinTable
          title={t("finance.entities.totalsTitle")} caption={t("finance.entities.totalsTitle")}
          rows={totals} rowKey={(r) => r.currency} empty=""
          cols={[
            { key: "cur", header: t("finance.filters.currency"), cell: (r) => r.currency },
            { key: "n", header: t("finance.entities.invoices"), align: "right", cell: (r) => f.number(r.invoiceCount) },
            { key: "inv", header: t("finance.entities.invoiced"), align: "right", cell: (r) => f.money(r.invoiced, r.currency) },
            { key: "col", header: t("finance.entities.collected"), align: "right", cell: (r) => f.money(r.collected, r.currency) },
            { key: "open", header: t("finance.entities.open"), align: "right", cell: (r) => f.money(r.open, r.currency) },
          ]}
        />
      )}
      <p className="text-xs text-ink-3">{t("finance.entities.footnote")}</p>
    </div>
  );
}
