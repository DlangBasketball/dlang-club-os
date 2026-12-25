/**
 * "Send demo access" in the leads inbox (N21): drafts the e-mail text the
 * operator copies into their own mail client. Nothing is sent by the
 * platform. Pure (the server action loads the lead, the demo club and its
 * login e-mail). The password is never part of the draft: the operator adds
 * it from the console output of scripts/demo/create-demo-logins.mjs.
 */

/** Demo club slug (scripts/demo/seed-demo-clubs.sql) that fits a lead's sport. */
export function demoSlugForSport(sport: string | null | undefined): string {
  const s = (sport ?? "").toLowerCase();
  if (/foot|soccer|fussball|fußball|calcio/.test(s)) return "demo-fussball";
  if (/volley|hand|pallavolo/.test(s)) return "demo-volley";
  if (/tennis|swim|natation|schwimm|nuoto|athlet|martial|judo|karate|dance|gym|padel|squash|badminton|golf/.test(s)) return "demo-tennis";
  return "demo-basket";
}

/** Languages a draft can be written in (the message catalogs). */
export const DRAFT_LOCALES = ["fr", "de", "it", "en", "es"] as const;
export type DraftLocale = (typeof DRAFT_LOCALES)[number];

/** Default draft language from the lead's country. */
export function draftLocaleFor(country: string | null | undefined): DraftLocale {
  const c = (country ?? "").trim().toUpperCase();
  if (["FR", "BE", "LU", "MC"].includes(c)) return "fr";
  if (["DE", "AT", "LI"].includes(c)) return "de";
  if (c === "IT" || c === "SM") return "it";
  if (c === "ES") return "es";
  if (c === "CH") return "fr";
  return "en";
}

type T = (key: string, params?: Record<string, string | number>) => string;

export function buildDemoAccessDraft(input: {
  t: T;
  platform: string;
  name: string;
  clubName: string;
  url: string;
  loginEmail: string | null;
}): { subject: string; body: string } {
  const { t } = input;
  const subject = t("platformLeads.demoAccess.subject", { platform: input.platform, club: input.clubName });
  const lines = [
    t("platformLeads.demoAccess.greeting", { name: input.name }),
    "",
    t("platformLeads.demoAccess.intro", { club: input.clubName, platform: input.platform }),
    "",
    t("platformLeads.demoAccess.link", { url: input.url }),
    input.loginEmail ? t("platformLeads.demoAccess.login", { email: input.loginEmail }) : t("platformLeads.demoAccess.loginMissing"),
    t("platformLeads.demoAccess.password"),
    "",
    t("platformLeads.demoAccess.reset"),
    "",
    t("platformLeads.demoAccess.signoff"),
  ];
  return { subject, body: lines.join("\n") };
}
