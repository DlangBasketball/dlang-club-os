import { describe, expect, it, vi } from "vitest";
import fs from "node:fs";
import path from "node:path";
import type * as React from "react";
import { createElement as h } from "react";
import { renderToStaticMarkup } from "react-dom/server";
import type { LocaleContext } from "@/lib/i18n/config";
import { getMessages, getStandaloneI18n } from "@/lib/i18n/messages";
import { I18nProvider } from "@/lib/i18n/client";
import {
  bookingMode, canCancelRequest, groupByDay, inQuietHours, isPairCodeShape, normalizePairCode,
  playerHiddenHrefs, requestChip, rosterName, slotKey, weekDayKeys, LEGACY_BOOKINGS_HREF, PORTAL_ONLY_HREFS,
} from "@/components/player/view";
import { scheduleToCalendarItems } from "@/components/player/ics";
import { buildIcs } from "@/lib/calendar/ics";
import { NAV } from "@/components/layout/nav-config";
import { appFor, playerThreadPath, recipientAppFor, recipientHome, recipientThreadPath } from "@/lib/messaging/paths";
import type { PlayerCampOffer, PlayerRosterRow, PlayerScheduleItem, PlayerThread, PlayerTrainingSlot } from "@/lib/player/contract";

vi.mock("next/navigation", () => ({ useRouter: () => ({ push: () => {}, refresh: () => {} }) }));

const ROOT = path.resolve(__dirname, "../..");
const ctxFor = (locale: "en" | "fr") => ({
  locale, catalogLocale: locale, dir: "ltr", intlLocale: locale === "fr" ? "fr-CH" : "en-CH", currency: "CHF", timeZone: "Europe/Zurich",
  country: "CH", languages: [locale], orgId: null,
}) as unknown as LocaleContext;
const render = (locale: "en" | "fr", el: (props: never) => React.ReactNode, props: Record<string, unknown>) =>
  renderToStaticMarkup(h(I18nProvider, { ctx: ctxFor(locale), messages: getMessages(locale), children: h(el as never, props as never) }));

const item = (over: Partial<PlayerScheduleItem>): PlayerScheduleItem => ({
  kind: "team_event", eventId: "11111111-1111-4111-8111-111111111111", bookingId: null, type: "practice", title: "U14 practice",
  startsAt: "2027-01-12T17:30:00Z", endsAt: "2027-01-12T19:00:00Z", location: "Hall A", teamId: "t1", teamName: "U14",
  status: "scheduled", rsvp: null, rsvpOpen: true, ...over,
});

describe("player portal view helpers", () => {
  it("builds 7 club-local days and groups events by club day (late UTC event lands on the next Zurich day)", () => {
    const days = weekDayKeys(new Date("2027-01-11T23:30:00Z"), "Europe/Zurich");
    expect(days).toEqual(["2027-01-12", "2027-01-13", "2027-01-14", "2027-01-15", "2027-01-16", "2027-01-17", "2027-01-18"]);
    const late = item({ eventId: "b", startsAt: "2027-01-12T23:30:00Z" }); // 00:30 on the 13th in Zurich
    const g = groupByDay([late, item({})], days, "Europe/Zurich");
    expect(g.get("2027-01-12")?.map((e) => e.eventId)).toEqual(["11111111-1111-4111-8111-111111111111"]);
    expect(g.get("2027-01-13")?.map((e) => e.eventId)).toEqual(["b"]);
    expect(g.get("2027-01-18")).toEqual([]);
  });

  it("maps every request status to a translated chip in all 5 catalogs; only awaiting_guardian can be withdrawn", () => {
    const statuses = ["awaiting_guardian", "awaiting_payment", "awaiting_club", "confirmed", "declined", "expired", "cancelled"] as const;
    for (const loc of ["en", "fr", "de", "it", "es"] as const) {
      const { t } = getStandaloneI18n({ locale: loc });
      for (const s of statuses) expect(t.has(requestChip(s).key), `${loc}:${s}`).toBe(true);
    }
    expect(requestChip("confirmed").tone).toBe("success");
    expect(statuses.filter(canCancelRequest)).toEqual(["awaiting_guardian"]);
  });

  it("roster names are first name + last initial only", () => {
    expect(rosterName("Léa", "m")).toBe("Léa M.");
    expect(rosterName(" Noah ", "")).toBe("Noah");
  });

  it("quiet hours wrap midnight in club time", () => {
    expect(inQuietHours(new Date("2027-01-12T21:30:00Z"), "Europe/Zurich", "21:00", "07:00")).toBe(true); // 22:30
    expect(inQuietHours(new Date("2027-01-12T05:30:00Z"), "Europe/Zurich", "21:00", "07:00")).toBe(true); // 06:30
    expect(inQuietHours(new Date("2027-01-12T11:00:00Z"), "Europe/Zurich", "21:00", "07:00")).toBe(false);
    expect(inQuietHours(new Date(), "Europe/Zurich", "bad", "07:00")).toBe(false);
  });

  it("booking mode: 18+ books, minors ask, requests off = nothing", () => {
    expect(bookingMode({ isAdult: true, requestsAllowed: false }, true)).toBe("book");
    // 18+ player login without the parent app: books in the player app (QA F, 109900), never "ask my parent".
    expect(bookingMode({ isAdult: true, requestsAllowed: true }, false)).toBe("self");
    expect(bookingMode({ isAdult: true, requestsAllowed: false }, false)).toBe("none");
    expect(bookingMode({ isAdult: false, requestsAllowed: true }, true)).toBe("ask");
    expect(bookingMode({ isAdult: false, requestsAllowed: false }, false)).toBe("none");
  });

  it("pairing code input is normalised to 8 upper-case characters", () => {
    expect(normalizePairCode("ab3d-ef7h x")).toBe("AB3DEF7H");
    expect(isPairCodeShape("AB3DEF7H")).toBe(true);
    expect(isPairCodeShape("AB3")).toBe(false);
  });

  it("slot keys are stable for sessions and free-time starts", () => {
    const s = { sessionId: null, serviceId: "s", coachId: "c", startsAt: "2027-01-12T10:00:00Z" };
    expect(slotKey(s)).toBe("s:c:2027-01-12T10:00:00Z");
    expect(slotKey({ ...s, sessionId: "x" })).toBe("x");
  });
});

describe("player nav", () => {
  const visible = (hidden: string[]) => NAV.player.filter((i) => !hidden.includes(i.href)).map((i) => i.href);

  it("flag off: exactly the classic four tabs, in the same order", () => {
    expect(visible(playerHiddenHrefs(false, null))).toEqual(["/player/home", "/player/attendance", "/player/bookings", "/player/notifications"]);
  });

  it("flag on: Home, Schedule, Book, Messages first (More holds the rest); Bookings lives inside Book", () => {
    const v = visible(playerHiddenHrefs(true, { messagingAllowed: true }));
    expect(v.slice(0, 4)).toEqual(["/player/home", "/player/schedule", "/player/book", "/player/messages"]);
    expect(v).not.toContain(LEGACY_BOOKINGS_HREF);
    for (const href of PORTAL_ONLY_HREFS) expect(v).toContain(href);
  });

  it("messaging off (club switch or US under-13): no Messages tab", () => {
    expect(visible(playerHiddenHrefs(true, { messagingAllowed: false }))).not.toContain("/player/messages");
  });
});

describe("messaging paths", () => {
  it("a player-only login reads messages in the player portal when it is on; everyone else as before", () => {
    expect(recipientAppFor(["player"], true)).toBe("player");
    expect(recipientAppFor(["player"], false)).toBe("parent");
    expect(recipientAppFor(["coach", "player"], true)).toBe("coach");
    expect(recipientAppFor(["parent"], true)).toBe("parent");
    expect(appFor(["player"])).toBe("parent");
    expect(recipientThreadPath("player", "abc")).toBe(playerThreadPath("abc"));
    expect(recipientThreadPath("coach", "abc")).toBe("/coach/messages/abc");
    expect(recipientHome("player")).toBe("/player/home");
  });
});

describe("player schedule .ics", () => {
  it("exports title, time, place and the cancelled flag only", () => {
    const ics = buildIcs(scheduleToCalendarItems([item({}), item({ eventId: "c", status: "cancelled", title: "" })], () => "Practice"), {
      calendarName: "My schedule", domain: "example.test", now: new Date("2027-01-01T00:00:00Z"),
    });
    expect(ics).toContain("SUMMARY:U14 practice");
    expect(ics).toContain("LOCATION:Hall A");
    expect(ics).toContain("STATUS:CANCELLED");
    expect(ics).toContain("SUMMARY:U14"); // falls back to the team name
    expect(ics).not.toMatch(/ATTENDEE|ORGANIZER|mailto/i);
  });
});

describe("player components (server render, EN + FR)", () => {
  const camp: PlayerCampOffer = {
    programId: "p1", editionId: "e1", programName: "Easter camp", editionName: "Week 1", startsOn: "2027-04-05", endsOn: "2027-04-09",
    ageGroupId: null, ageGroupLabel: "U12-U14", options: [{ id: "o1", label: "Full day", daysCount: 5 }, { id: "o2", label: "Half day", daysCount: 5 }], availability: "ok", alreadyRequested: false,
  };

  it("camp card: a minor sees 'Ask my parent', never a price", async () => {
    const { CampCard } = await import("@/components/player/camp-card");
    const en = render("en", CampCard, { camp, mode: "ask", bookHref: "/x", onRequest: async () => ({ ok: true, data: null }) });
    expect(en).toContain("Ask my parent");
    expect(en).not.toMatch(/CHF|EUR|\bprice\b/i);
    const fr = render("fr", CampCard, { camp, mode: "ask", bookHref: "/x", onRequest: async () => ({ ok: true, data: null }) });
    expect(fr).toContain("Demander à mon parent");
    const adult = render("en", CampCard, { camp, mode: "book", bookHref: "/parent/camps/p1", onRequest: async () => ({ ok: true, data: null }) });
    expect(adult).toContain('href="/parent/camps/p1"');
    const asked = render("en", CampCard, { camp: { ...camp, alreadyRequested: true }, mode: "ask", bookHref: "/x", onRequest: async () => ({ ok: true, data: null }) });
    expect(asked).toContain("Requested");
    expect(asked).not.toContain("Ask my parent");
  });

  it("PT slot: Request for a minor, with an accessible label", async () => {
    const { PtSlotRow } = await import("@/components/player/pt-slot-row");
    const slot: PlayerTrainingSlot = {
      serviceId: "s1", serviceName: "Shooting", kind: "pt", coachId: "c1", coachName: "Coach D", sessionId: null,
      startsAt: "2027-01-14T15:00:00Z", endsAt: "2027-01-14T16:00:00Z", placesLeft: 1, location: null,
    };
    const html = render("en", PtSlotRow, { slot, mode: "ask", bookHref: "/x", onRequest: async () => ({ ok: true, data: null }), timeZone: "Europe/Zurich" });
    expect(html).toContain(">Request<");
    expect(html).toContain("Request training with Coach D at 16:00");
  });

  it("thread: composer, report and block on a DM; channel has no block", async () => {
    const { PlayerThreadView } = await import("@/components/player/player-thread");
    const thread: PlayerThread = {
      conversationId: "c1", kind: "direct", title: "Coach D", lastMessageAt: "2027-01-12T10:00:00Z", unread: 0, guardiansCopied: true, blocked: false, canPost: true,
      people: [{ name: "Coach D", side: "staff" }],
      messages: [{ id: "m1", senderName: "Coach D", side: "staff", mine: false, body: "See you at practice", createdAt: "2027-01-12T10:00:00Z", hidden: false }],
    };
    const ok = async () => ({ ok: true as const, data: null });
    const dm = render("en", PlayerThreadView, { thread, onSend: ok, onBlock: ok, onReport: ok });
    expect(dm).toContain('data-testid="composer"');
    expect(dm).toContain("Report the message from Coach D");
    expect(dm).toContain('data-testid="block-toggle"');
    const ch = render("fr", PlayerThreadView, { thread: { ...thread, kind: "channel", canPost: false }, onSend: ok, onBlock: ok, onReport: ok });
    expect(ch).not.toContain('data-testid="block-toggle"');
    expect(ch).toContain("Les réponses sont désactivées");
  });

  it("contact picker lists only the given coaches + office, names only", async () => {
    const { ContactPicker } = await import("@/components/player/contact-picker");
    const html = render("en", ContactPicker, {
      contacts: [{ profileId: "p1", name: "Coach D", kind: "coach" }, { profileId: null, name: null, kind: "office" }],
      minor: true, onStart: async () => ({ ok: true, data: { conversationId: "x" } }),
    });
    expect(html).toContain("Coach D");
    expect(html).toContain("Club office");
    expect(html).toContain("Your parents are added to this conversation");
    expect(html).not.toMatch(/@|mailto|tel:/);
  });

  it("teammates: first name + initial, number, position; nothing else", async () => {
    const { TeammatesList } = await import("@/components/player/teammates-list");
    const rows: PlayerRosterRow[] = [
      { athleteId: "a1", firstName: "Léa", lastInitial: "M", jerseyNumber: 9, position: "Guard", photoPath: null, isMe: true },
      { athleteId: "a2", firstName: "Noah", lastInitial: "B", jerseyNumber: 4, position: null, photoPath: null, isMe: false },
    ];
    const { t } = getStandaloneI18n({ locale: "en" });
    const html = renderToStaticMarkup(h(TeammatesList, { rows, t }));
    expect(html).toContain("Léa M.");
    expect(html).toContain("Noah B.");
    expect(html.indexOf("Noah B.")).toBeLessThan(html.indexOf("Léa M.")); // sorted by number
    expect(html).toContain("Guard");
  });

  it("pair form pre-fills a QR code from the URL", async () => {
    const { PairForm } = await import("@/components/player/pair-form");
    const html = render("fr", PairForm, { initialCode: "ab3d-ef7h", onRedeem: async () => ({ ok: true, data: { athleteId: "a", redirectTo: "/player/home" } }) });
    expect(html).toContain('value="AB3DEF7H"');
    expect(html).toContain("one-time-code");
  });
});

describe("player portal guard rails (static)", () => {
  const files = (dir: string): string[] =>
    fs.readdirSync(dir, { withFileTypes: true }).flatMap((d) => (d.isDirectory() ? files(path.join(dir, d.name)) : [path.join(dir, d.name)]));
  const portalFiles = [
    ...files(path.join(ROOT, "src/components/player")),
    ...["schedule", "book", "messages", "team", "account"].flatMap((d) => files(path.join(ROOT, "src/app/(player)/player/(app)", d))),
    ...files(path.join(ROOT, "src/app/(player)/player/pair")),
    ...files(path.join(ROOT, "src/app/(player)/player/pending")),
  ];

  // The one exception (founder decision 2026-12-22): "Pay now" for the
  // player's OWN self-booked item shows its open balance (pay-own.tsx only).
  const MONEY_OK = new Set([path.join(ROOT, "src/components/player/pay-own.tsx")]);
  it("no money, contact or medical fields in the portal UI", () => {
    for (const f of portalFiles.filter((x) => !MONEY_OK.has(x))) {
      const src = fs.readFileSync(f, "utf8");
      expect(src, f).not.toMatch(/\.money\(|\.amount\b|\bamount\s*[:=]|\.currency\b|\.email\b|\bemail\s*[:=?]|\.phone\b|\bphone\s*[:=?]|\bmedical_|\ballerg/i);
    }
  });

  it("pay-own shows money but no contact or medical field", () => {
    for (const f of MONEY_OK) expect(fs.readFileSync(f, "utf8"), f).not.toMatch(/\.email\b|\bemail\s*[:=?]|\.phone\b|\bphone\s*[:=?]|\bmedical_|\ballerg/i);
  });

  it("no hex colours in the portal UI", () => {
    for (const f of portalFiles) expect(fs.readFileSync(f, "utf8"), f).not.toMatch(/#[0-9a-fA-F]{3,8}\b(?![-\w])/);
  });

  it("every playerPortal key used by the UI exists in all 5 catalogs", () => {
    const used = new Set<string>();
    for (const f of portalFiles.concat([path.join(ROOT, "src/app/(player)/player/(app)/home/page.tsx")])) {
      for (const m of fs.readFileSync(f, "utf8").matchAll(/["'`](playerPortal\.[A-Za-z0-9_.]+[A-Za-z0-9_])["'`]/g)) used.add(m[1]);
    }
    expect(used.size).toBeGreaterThan(100);
    for (const loc of ["en", "fr", "de", "it", "es"] as const) {
      const { t } = getStandaloneI18n({ locale: loc });
      for (const k of used) expect(t.has(k), `${loc}:${k}`).toBe(true);
    }
  });
});
