import "server-only";
import { env } from "@/lib/env";
import { PLATFORM_NAME } from "@/lib/brand";
import { sendEmail } from "@/lib/email/resend";
import { getStandaloneI18n } from "@/lib/i18n/messages";
import { logError } from "@/lib/log";
import { messagingEmailHtml } from "@/lib/messaging/email";

export type LeadSummary = {
  organization: string;
  sport: string | null;
  country: string | null;
  athletesBand: string | null;
};

/**
 * Tells the platform owner (env PLATFORM_SALES_EMAIL) that a "Book a demo"
 * request arrived. Skips quietly when the address is unset. The email holds
 * only the club name, sport, country and size band, plus a link to the inbox:
 * the contact person's name, email, phone and message stay in the console.
 * Nothing about the lead is logged.
 */
export async function notifySalesOfLead(lead: LeadSummary): Promise<void> {
  const to = env.platformSalesEmail();
  if (!to) return;
  try {
    const { t } = getStandaloneI18n({});
    const dash = t("platformLeads.email.none");
    const site = (process.env.NEXT_PUBLIC_SITE_URL ?? "").replace(/\/+$/, "");
    const lines = [
      t("platformLeads.email.intro"),
      t("platformLeads.email.club", { club: lead.organization }),
      t("platformLeads.email.sport", { sport: lead.sport ?? dash }),
      t("platformLeads.email.country", { country: lead.country ?? dash }),
      t("platformLeads.email.size", { size: lead.athletesBand ? t.dynamic(`signupGate.demo.bands.${lead.athletesBand}`, {}, lead.athletesBand) : dash }),
    ];
    const res = await sendEmail({ orgId: null,
      to,
      subject: t("platformLeads.email.subject", { platform: PLATFORM_NAME }),
      html: messagingEmailHtml({
        brand: { clubName: PLATFORM_NAME },
        heading: t("platformLeads.email.heading"),
        lines,
        cta: site ? { label: t("platformLeads.email.cta"), href: `${site}/platform/leads` } : null,
        footer: t("platformLeads.email.footer"),
      }),
      tags: [{ name: "category", value: "platform_lead" }],
    });
    if (!res.ok && res.error !== "email-not-configured") logError("platform.lead_notify", res.error ?? "send-failed");
  } catch (e) {
    logError("platform.lead_notify", e instanceof Error ? e.name : "error");
  }
}
