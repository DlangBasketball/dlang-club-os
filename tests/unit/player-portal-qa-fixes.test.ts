/**
 * Player portal QA fixes (docs/audit/2026-12-20/fixes/WAVE2-player-qa.md):
 * day-pick camps, the guardian's decline note on the player screen, request
 * rows keyed per item, pairing code pasted with its dash, device labels.
 */
import { describe, expect, it, vi } from "vitest";
import type * as React from "react";
import { createElement as h } from "react";
import { renderToStaticMarkup } from "react-dom/server";
import type { LocaleContext } from "@/lib/i18n/config";
import { getMessages } from "@/lib/i18n/messages";
import { I18nProvider } from "@/lib/i18n/client";
import { campWeekdays, needsDayPick } from "@/components/player/view";
import { deviceLabel } from "@/components/player-access/rules";
import type { PlayerCampOffer, PlayerRequest } from "@/lib/player/contract";

vi.mock("next/navigation", () => ({ useRouter: () => ({ push: () => {}, refresh: () => {} }) }));

const ctxFor = (locale: "en" | "fr") => ({
  locale, catalogLocale: locale, dir: "ltr", intlLocale: locale === "fr" ? "fr-CH" : "en-CH", currency: "CHF", timeZone: "Europe/Zurich",
  country: "CH", languages: [locale], orgId: null,
}) as unknown as LocaleContext;
const render = (locale: "en" | "fr", el: (props: never) => React.ReactNode, props: Record<string, unknown>) =>
  renderToStaticMarkup(h(I18nProvider, { ctx: ctxFor(locale), messages: getMessages(locale), children: h(el as never, props as never) }));

describe("camp day pick", () => {
  it("weekdays of a camp edition (Mon-Fri, like the database)", () => {
    expect(campWeekdays("2027-01-18", "2027-01-22")).toEqual(["2027-01-18", "2027-01-19", "2027-01-20", "2027-01-21", "2027-01-22"]);
    expect(campWeekdays("2027-01-16", "2027-01-19")).toEqual(["2027-01-18", "2027-01-19"]); // Sat + Sun skipped
    expect(campWeekdays("bad", "2027-01-19")).toEqual([]);
  });
  it("a day-pick option has fewer days than the camp", () => {
    expect(needsDayPick(2, 5)).toBe(true);
    expect(needsDayPick(5, 5)).toBe(false);
    expect(needsDayPick(0, 5)).toBe(false);
    expect(needsDayPick(null, 5)).toBe(false);
  });

  const camp: PlayerCampOffer = {
    programId: "p1", editionId: "e1", programName: "Easter camp", editionName: "Week 1", startsOn: "2027-04-05", endsOn: "2027-04-09",
    ageGroupId: "g1", ageGroupLabel: null, options: [{ id: "o2", label: "Pick 2 days", daysCount: 2 }, { id: "o1", label: "Full week", daysCount: 5 }],
    availability: "ok", alreadyRequested: false,
  };
  it("camp card shows the day picker for a day-pick option and blocks Ask until days are picked (EN + FR)", async () => {
    const { CampCard } = await import("@/components/player/camp-card");
    const en = render("en", CampCard, { camp, mode: "ask", bookHref: "/x", onRequest: async () => ({ ok: true, data: null }) });
    expect(en).toContain('data-testid="camp-days"');
    expect((en.match(/type="checkbox"/g) ?? []).length).toBe(5);
    expect(en).toContain("Pick 2 days (0/2)");
    expect(en).toMatch(/<button[^>]*disabled=""[^>]*>.*Ask my parent/);
    expect(en).toContain('aria-label="Monday, 5 April"');
    expect(en).not.toMatch(/CHF|EUR/);
    const fr = render("fr", CampCard, { camp, mode: "ask", bookHref: "/x", onRequest: async () => ({ ok: true, data: null }) });
    expect(fr).toContain("Choisis 2 jours (0/2)");
    expect(fr).toContain('aria-label="lundi 5 avril"');
    // Whole-camp option first: no picker, Ask enabled.
    const whole = render("en", CampCard, { camp: { ...camp, options: [...camp.options].reverse() }, mode: "ask", bookHref: "/x", onRequest: async () => ({ ok: true, data: null }) });
    expect(whole).not.toContain('data-testid="camp-days"');
    expect(whole).not.toMatch(/<button[^>]*disabled=""[^>]*>.*Ask my parent/);
  });
});

describe("player request list", () => {
  const base = { kind: "camp" as const, title: "Easter camp", startsAt: "2027-04-05", endsAt: "2027-04-09", expiresAt: null, createdAt: "2026-12-22T10:00:00Z" };
  it("shows the guardian's decline note to the player, never on other statuses", async () => {
    const { RequestList } = await import("@/components/player/request-list");
    const requests: PlayerRequest[] = [
      { ...base, consentRequestId: "c1", itemId: "r1", status: "declined", note: "Not this week, exams" },
      { ...base, consentRequestId: "c2", itemId: "r2", status: "confirmed", note: "ignored" },
    ];
    const en = render("en", RequestList, { requests, onCancel: async () => ({ ok: true, data: null }) });
    expect(en).toContain('data-testid="decline-note"');
    expect(en).toContain("Note from your parent: Not this week, exams");
    expect(en).not.toContain("ignored");
    const fr = render("fr", RequestList, { requests, onCancel: async () => ({ ok: true, data: null }) });
    expect(fr).toContain("Mot de ton parent : Not this week, exams");
  });
  it("renders one row per item when the database groups two items under one guardian request", async () => {
    const { RequestList } = await import("@/components/player/request-list");
    const spy = vi.spyOn(console, "error").mockImplementation(() => {});
    const html = render("en", RequestList, {
      requests: [
        { ...base, consentRequestId: "c1", itemId: "r1", status: "awaiting_guardian" },
        { ...base, kind: "training", title: "PT", consentRequestId: "c1", itemId: "b1", status: "awaiting_guardian" },
      ],
      onCancel: async () => ({ ok: true, data: null }),
    });
    expect((html.match(/<li /g) ?? []).length).toBe(2);
    expect(spy.mock.calls.some((c) => String(c[0]).includes("same key"))).toBe(false);
    spy.mockRestore();
  });
});

describe("pairing code input", () => {
  it("accepts the code as the parent app shows it (with the dash)", async () => {
    const { PairForm } = await import("@/components/player/pair-form");
    const html = render("en", PairForm, { initialCode: "", onRedeem: async () => ({ ok: true, data: { athleteId: "a", redirectTo: "/player/home" } }) });
    expect(html).toContain('maxLength="9"');
  });
});

describe("device label", () => {
  it("names phones and browsers, hides server agents", () => {
    expect(deviceLabel("Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1")).toBe("iPhone · Safari");
    expect(deviceLabel("Mozilla/5.0 (Linux; Android 14; Pixel 8) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0 Mobile Safari/537.36")).toBe("Android · Chrome");
    expect(deviceLabel("Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0 Safari/537.36 Edg/120.0")).toBe("Windows · Edge");
    expect(deviceLabel("node")).toBeNull();
    expect(deviceLabel("undici")).toBeNull();
    expect(deviceLabel(null)).toBeNull();
  });
});

describe("approved request keeps its pay link", () => {
  const item = { kind: "camp" as const, itemId: "r1", title: "Camp", startsAt: null, endsAt: null, amount: 110, currency: "CHF", status: "confirmed" };
  it("requestPayPath: one invoice -> its page, several -> the list, pending/none -> null", async () => {
    const { requestPayPath } = await import("@/components/player-access/rules");
    expect(requestPayPath({ status: "accepted", items: [{ ...item, invoiceId: "i1" }] })).toBe("/parent/invoices/i1");
    expect(requestPayPath({ status: "accepted", items: [{ ...item, invoiceId: "i1" }, { ...item, itemId: "b1", invoiceId: "i2" }] })).toBe("/parent/invoices");
    expect(requestPayPath({ status: "accepted", items: [{ ...item, invoiceId: null }] })).toBeNull();
    expect(requestPayPath({ status: "pending", items: [{ ...item, invoiceId: "i1" }] })).toBeNull();
  });
  it("an accepted request card (after the refresh) still shows Pay the invoice", async () => {
    const { RequestCard } = await import("@/components/player-access/request-card");
    const r = { id: "c1", child: "Tom", status: "accepted", heldUntil: null, items: [{ kind: "camp", title: "Camp", when: null, price: "CHF 110.00" }], total: null, forms: [], payPath: "/parent/invoices/i1" };
    const html = render("en", RequestCard, { r });
    expect(html).toContain('data-testid="pay-invoice"');
    expect(html).toContain('href="/parent/invoices/i1"');
  });
});

describe("approve link after use", () => {
  it("page source shows the approved confirmation, not the 'not a guardian' message, for an active account", async () => {
    const fs = await import("node:fs");
    const src = fs.readFileSync("src/app/consent/player/[token]/page.tsx", "utf8");
    expect(src).toMatch(/!v\.canApprove && v\.status === "active"[\s\S]*consentPage\.done\.active/);
    expect(src).toMatch(/!v\.canApprove && v\.status === "pending"[\s\S]*consentPage\.done\.expired/);
  });
});
