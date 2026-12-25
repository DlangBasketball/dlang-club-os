import { Badge, PageHeader } from "@/components/ui";
import { getPlatformLeads, getPublicSignupSetting } from "@/lib/platform/leads";
import { signupEnvEnabled } from "@/lib/platform/signup-gate";
import { fmtDateTime } from "../../_components/ui";
import { DemoAccessDraft, LeadEraseButtons, LeadStatusSelect, SignupSwitch, type DemoAccessLabels } from "./lead-controls";
import { getTranslations } from "@/lib/i18n/server";
import { draftLocaleFor } from "@/lib/platform/demo-access";

export const dynamic = "force-dynamic";

/**
 * "Book a demo" leads inbox and the public signup switch. Platform admins
 * only: the (platform) layout calls requirePlatformAdmin(), the data helpers
 * call it again, RLS limits platform_leads to platform admins, and every
 * change goes through a checked, audited RPC (migration 20250420109000).
 */
export default async function LeadsPage() {
  const [leads, signupOpen, t] = await Promise.all([getPlatformLeads(), getPublicSignupSetting(), getTranslations()]);
  const demoLabels: DemoAccessLabels = {
    open: t("platformLeads.demoAccess.ui.open"),
    language: t("platformLeads.demoAccess.ui.language"),
    draft: t("platformLeads.demoAccess.ui.draft"),
    copy: t("platformLeads.demoAccess.ui.copy"),
    copied: t("platformLeads.demoAccess.ui.copied"),
    note: t("platformLeads.demoAccess.ui.note"),
    subject: t("platformLeads.demoAccess.ui.subject"),
  };
  const envOpen = signupEnvEnabled();
  const open = leads.filter((l) => l.status !== "closed").length;

  return (
    <div className="space-y-6">
      <PageHeader title="Leads" description={`${leads.length} demo requests, ${open} not closed.`} />

      <section className="rounded-lg border border-line bg-surface p-5">
        <div className="flex flex-wrap items-start justify-between gap-4">
          <div className="space-y-1">
            <h2 className="text-sm font-semibold text-ink">
              Public club signup: {signupOpen ? <Badge tone="warning">open</Badge> : <Badge tone="neutral">closed</Badge>}
            </h2>
            <p className="max-w-2xl text-xs text-ink-3">
              This database setting is the gate: provision_tenant refuses new clubs while it is closed. The env flag
              PUBLIC_SIGNUP_ENABLED (this deployment: {envOpen ? "true" : "false"}) only decides whether /signup shows the
              signup form; it opens nothing by itself. Every change is recorded in the platform audit log.
            </p>
          </div>
          <SignupSwitch enabled={signupOpen} />
        </div>
      </section>

      <div className="overflow-x-auto rounded-lg border border-line">
        <table className="w-full min-w-[860px] text-sm">
          <thead className="bg-surface-elevated text-left text-xs uppercase tracking-wide text-ink-3">
            <tr>
              <th className="px-4 py-3">Date</th>
              <th className="px-4 py-3">Club</th>
              <th className="px-4 py-3">Sport</th>
              <th className="px-4 py-3">Contact</th>
              <th className="px-4 py-3">Status</th>
              <th className="px-4 py-3">Erase</th>
            </tr>
          </thead>
          <tbody>
            {leads.length === 0 && (
              <tr>
                <td colSpan={6} className="px-4 py-8 text-center text-ink-3">
                  No demo requests yet.
                </td>
              </tr>
            )}
            {leads.map((l) => (
              <tr key={l.id} className="border-t border-line-soft align-top">
                <td className="whitespace-nowrap px-4 py-3 text-ink-2">{fmtDateTime(l.created_at)}</td>
                <td className="px-4 py-3">
                  <div className="text-ink">{l.organization}</div>
                  <div className="text-xs text-ink-3">
                    {[l.country, l.athletes_band ? `${l.athletes_band.replace("_", "–")} athletes` : null].filter(Boolean).join(" · ")}
                  </div>
                </td>
                <td className="px-4 py-3 text-ink-2">{l.sport ?? "—"}</td>
                <td className="px-4 py-3">
                  {l.anonymised_at ? (
                    <span className="text-xs text-ink-3">Anonymised {fmtDateTime(l.anonymised_at)}</span>
                  ) : (
                    <div className="space-y-0.5">
                      <div className="text-ink">
                        {l.name}
                        {l.role_title ? <span className="text-ink-3"> · {l.role_title}</span> : null}
                      </div>
                      <a href={`mailto:${l.email}`} className="block text-xs text-ink-2 underline-offset-2 hover:underline">
                        {l.email}
                      </a>
                      {l.phone && <div className="text-xs text-ink-2">{l.phone}</div>}
                      {l.message && (
                        <details className="text-xs text-ink-2">
                          <summary className="cursor-pointer text-ink-3">Message</summary>
                          <p className="mt-1 max-w-md whitespace-pre-wrap">{l.message}</p>
                        </details>
                      )}
                    </div>
                  )}
                </td>
                <td className="px-4 py-3">
                  <LeadStatusSelect leadId={l.id} status={l.status} />
                  {l.closed_at && <div className="mt-1 text-[11px] text-ink-3">closed {fmtDateTime(l.closed_at)}</div>}
                  {!l.anonymised_at && (
                    <div className="mt-2">
                      <DemoAccessDraft leadId={l.id} defaultLocale={draftLocaleFor(l.country)} labels={demoLabels} />
                    </div>
                  )}
                </td>
                <td className="px-4 py-3">
                  <LeadEraseButtons leadId={l.id} anonymised={Boolean(l.anonymised_at)} />
                </td>
              </tr>
            ))}
          </tbody>
        </table>
      </div>
      <p className="text-xs text-ink-3">
        Retention: leads are deleted automatically 12 months after they are closed, or 24 months after they arrived if
        never closed (daily job).
      </p>
    </div>
  );
}
