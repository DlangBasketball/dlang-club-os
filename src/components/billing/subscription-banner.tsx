import Link from "next/link";
import { AlertTriangle, Clock, Lock } from "lucide-react";
import { getFormatter, getTranslations } from "@/lib/i18n/server";
import { bannerFor, type OrgBillingState } from "@/lib/platform/access";
import { getTenant } from "@/lib/tenant/server";
import { localizeTerminology, termOr } from "@/lib/tenant/terms";
import { cn } from "@/lib/utils";

/**
 * Subscription banner of the admin shell (roadmap N22): trial days left,
 * payment overdue (full access until the grace end), read-only, suspended.
 * Server component; renders nothing while SaaS billing is off.
 */
export async function SubscriptionBanner({ state, isAdmin }: { state: OrgBillingState; isAdmin: boolean }) {
  const kind = bannerFor(state);
  if (!kind) return null;
  const [t, f] = await Promise.all([getTranslations(state.orgId), getFormatter(state.orgId)]);

  const tone =
    kind === "trial" ? "border-info/30 bg-info-soft" : kind === "past_due" ? "border-warning/30 bg-warning-soft" : "border-danger/40 bg-danger-soft";
  const Icon = kind === "trial" ? Clock : kind === "past_due" ? AlertTriangle : Lock;

  const body =
    kind === "trial"
      ? state.trialDaysLeft !== null
        ? t("saasBilling.banner.trial", { count: state.trialDaysLeft })
        : t("saasBilling.banner.trialNoDate")
      : kind === "past_due"
        ? t("saasBilling.banner.pastDue", { date: state.graceEndsAt ? f.date(state.graceEndsAt) : "" })
        : kind === "read_only"
          ? state.reason === "past_due" && state.suspendsAt
            ? t("saasBilling.banner.readOnlyPastDue", { date: f.date(state.suspendsAt) })
            : t("saasBilling.banner.readOnly")
          : t("saasBilling.banner.suspended");

  return (
    <div
      role={kind === "trial" ? "status" : "alert"}
      data-testid="subscription-banner"
      data-kind={kind}
      className={cn("mb-4 flex flex-wrap items-start gap-3 rounded-md border p-3 text-sm text-text", tone)}
    >
      <Icon className="mt-0.5 h-4 w-4 shrink-0" aria-hidden />
      <p className="min-w-0 flex-1">{body}</p>
      {isAdmin && (
        <Link
          href={"/signup/plan" as never}
          className="shrink-0 font-medium underline underline-offset-2 hover:no-underline focus-visible:outline-none focus-visible:shadow-focus"
        >
          {kind === "trial" ? t("saasBilling.banner.choosePlan") : t("saasBilling.banner.manageBilling")}
        </Link>
      )}
    </div>
  );
}

/**
 * Full-page notice of the admin area while billing-suspended: the club's data
 * is kept; admins can pay (billing page) and export. Parents and coaches are
 * not affected (their areas keep read access).
 */
export async function SubscriptionSuspended({ state, isAdmin }: { state: OrgBillingState; isAdmin: boolean }) {
  const [t, tenant] = await Promise.all([getTranslations(state.orgId), getTenant()]);
  const terms = localizeTerminology(tenant.terminology, t);
  const exports = [
    { type: "invoices", what: t("nav.invoices") },
    { type: "families", what: termOr(terms, "family", t("nav.families"), { plural: true }) },
    { type: "athletes", what: termOr(terms, "athlete", t("nav.athletes"), { plural: true }) },
  ];
  return (
    <section data-testid="subscription-suspended" className="mx-auto max-w-xl space-y-4 rounded-lg border border-border bg-surface p-6 text-sm">
      <div className="flex items-center gap-2">
        <Lock className="h-5 w-5 text-danger" aria-hidden />
        <h1 className="font-display text-xl font-semibold">{t("saasBilling.suspended.title")}</h1>
      </div>
      <p className="text-text-secondary">{t("saasBilling.suspended.body")}</p>
      <div className="flex flex-wrap gap-3">
        {isAdmin && (
          <Link href={"/signup/plan" as never} className="rounded-md border border-brand-primary bg-brand-primary px-4 py-2 font-medium text-on-brand hover:bg-brand-primary-dark">
            {t("saasBilling.banner.manageBilling")}
          </Link>
        )}
        {exports.map((e) => (
          <a key={e.type} href={`/admin/export?type=${e.type}`} className="rounded-md border border-border px-4 py-2 hover:bg-surface-elevated">
            {t("saasBilling.suspended.export", { what: e.what })}
          </a>
        ))}
      </div>
    </section>
  );
}

/** Coach area: one line while the club cannot create new records (read-only or suspended). */
export async function StaffReadOnlyNotice({ state }: { state: OrgBillingState }) {
  if (!state.enforced || state.canWrite || state.reason === "platform_suspended") return null;
  const t = await getTranslations(state.orgId);
  return (
    <div role="status" data-testid="subscription-readonly-staff" className="mb-4 flex items-start gap-3 rounded-md border border-warning/30 bg-warning-soft p-3 text-sm text-text">
      <Lock className="mt-0.5 h-4 w-4 shrink-0" aria-hidden />
      <p className="min-w-0 flex-1">{t("saasBilling.banner.staffReadOnly")}</p>
    </div>
  );
}
