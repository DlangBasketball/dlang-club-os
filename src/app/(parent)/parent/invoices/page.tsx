import Link from "next/link";
import { Receipt } from "lucide-react";
import { PageHeader, Badge, statusTone, EmptyState, ErrorState } from "@/components/ui";
import { SectionCard } from "@/components/athletic/section-card";
import { listInvoices } from "@/lib/data/invoices";
import { getI18n } from "@/lib/i18n/server";
import { getInvoiceCategories } from "@/lib/data/player-billing";
import { CategoryPill } from "@/components/player-billing/category-pill";

/**
 * Parent invoices. RLS returns only what this guardian may see: their
 * family's invoices without an individual payer, and the share invoices
 * where they are the payer (another payer's share never appears here).
 * Each row shows its number and revenue category.
 */
export default async function ParentInvoicesPage() {
  const [{ data, error }, { t, f }] = await Promise.all([listInvoices("all"), getI18n()]); // RLS scopes to the parent's family
  if (error) return (<div className="animate-fade-up"><PageHeader title={t("invoices.title")} /><ErrorState title={t("invoices.loadError")} message={error} /></div>);
  const rows = data!;
  const categories = await getInvoiceCategories(rows.map((r) => r.id));
  const pill = (id: string) => {
    const c = categories.get(id);
    return c ? <CategoryPill category={c.category} label={c.label} /> : null;
  };
  const open = rows.filter((r) => r.balance > 0 && r.status !== "cancelled");
  const settled = rows.filter((r) => r.balance <= 0 || r.status === "cancelled");

  return (
    <div className="animate-fade-up space-y-6">
      <PageHeader title={t("invoices.title")} description={t("invoices.description")} />

      {rows.length === 0 ? (
        <EmptyState icon={<Receipt className="h-5 w-5" />} title={t("invoices.empty")} description={t("invoices.emptyHint")} />
      ) : (
        <>
          {open.length > 0 && (
            <SectionCard title={t("invoices.open")} icon={<Receipt />}>
              <ul className="divide-y divide-border-soft">
                {open.map((r) => (
                  <li key={r.id}>
                    <Link href={`/parent/invoices/${r.id}`} className="flex items-center justify-between gap-3 py-3.5 transition-colors first:pt-1 hover:text-text">
                      <div className="min-w-0">
                        <div className="flex flex-wrap items-center gap-2"><span className="tnum font-bold text-text">{r.number}</span>{pill(r.id)}</div>
                        <div className="text-sm text-text-muted">{t("invoices.due", { date: f.date(r.dueDate) })}</div>
                      </div>
                      <div className="flex shrink-0 flex-col items-end gap-1">
                        <span className="athletic-num text-2xl text-text">{f.money(r.balance, r.currency)}</span>
                        <Badge tone={statusTone(r.status)}>{t.dynamic(`status.${r.status}`, undefined, r.status.replace("_", " "))}</Badge>
                      </div>
                    </Link>
                  </li>
                ))}
              </ul>
            </SectionCard>
          )}
          {settled.length > 0 && (
            <SectionCard title={t("invoices.settled")}>
              <ul className="divide-y divide-border-soft">
                {settled.map((r) => (
                  <li key={r.id}>
                    <Link href={`/parent/invoices/${r.id}`} className="flex items-center justify-between gap-3 py-3 opacity-85 transition-opacity first:pt-1 hover:opacity-100">
                      <span className="flex min-w-0 flex-wrap items-center gap-2"><span className="tnum text-sm text-text-secondary">{r.number}</span>{pill(r.id)}</span>
                      <div className="flex shrink-0 items-center gap-3">
                        <span className="tnum text-sm text-text-muted">{f.money(r.total, r.currency)}</span>
                        <Badge tone={statusTone(r.status)}>{t.dynamic(`status.${r.status}`, undefined, r.status.replace("_", " "))}</Badge>
                      </div>
                    </Link>
                  </li>
                ))}
              </ul>
            </SectionCard>
          )}
        </>
      )}
    </div>
  );
}
