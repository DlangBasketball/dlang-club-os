import { describe, expect, it } from "vitest";
import { render } from "@/lib/notifications/templates";
import { parseLimit, selfBookingCard, selfBookingGuardians } from "@/components/player-access/rules";
import { bookingMode, requestOutcome } from "@/components/player/view";
import { ptSlotsFromAvailability } from "@/lib/player/pt-slots";
import {
  adminSelfBookingSchema,
  mapGuardianSelfBooking,
  mapPlayerRequests,
  mapRequestOutcome,
  mapSelfBookingStatus,
  mapSettings,
  selfBookingLimitSchema,
} from "@/lib/player/validation";
import { PLAYER_PORTAL_ERROR_CODES, type PlayerPtAvailability } from "@/lib/player/contract";
import en from "@/messages/en.json";

// Synthetic values only.
const CHILD = "Zoélie";
const CLUB = "Test Club";
const ATHLETE = "00000000-0000-0000-0000-00000000a001";
const INVOICE = "00000000-0000-0000-0000-00000000b001";
const G1 = "00000000-0000-0000-0000-00000000c001";
const G2 = "00000000-0000-0000-0000-00000000c002";

describe("booking mode (QA F: adults see Book)", () => {
  const minor = { isAdult: false, requestsAllowed: true };
  const adult = { isAdult: true, requestsAllowed: true };
  it("minor without permission asks a parent", () => expect(bookingMode(minor, false, { allowed: false })).toBe("ask"));
  it("minor with permission books in the app", () => expect(bookingMode(minor, false, { allowed: true })).toBe("self"));
  it("adult without the parent app books in the app (never 'ask my parent')", () => {
    expect(bookingMode(adult, false, null)).toBe("self");
    expect(bookingMode(adult, false, { allowed: true })).toBe("self");
  });
  it("adult with the parent app keeps the adult flow", () => expect(bookingMode(adult, true, { allowed: true })).toBe("book"));
  it("109910: a guardian's off outranks the age on file (DOB edit): ask", () => {
    expect(bookingMode(adult, false, { allowed: false, reason: "guardian_off" })).toBe("ask");
    expect(bookingMode(minor, false, { allowed: false, reason: "guardian_off" })).toBe("ask");
  });
  it("requests off: nothing", () => expect(bookingMode({ isAdult: false, requestsAllowed: false }, false, { allowed: true })).toBe("none"));
});

describe("request outcome message", () => {
  it("booked at once", () => {
    expect(requestOutcome({ selfBooked: true, reason: "default_on" })).toEqual({ booked: true, hint: null });
  });
  it("explains why the parents were asked", () => {
    expect(requestOutcome({ selfBooked: false, reason: "limit" }).hint).toBe("askedLimit");
    expect(requestOutcome({ selfBooked: false, reason: "consents" }).hint).toBe("askedConsents");
    expect(requestOutcome({ selfBooked: false, reason: "guardian_off" }).hint).toBe("askedOff");
    expect(requestOutcome({ selfBooked: false, reason: "no_guardian" }).hint).toBe("askedNoGuardian");
    expect(requestOutcome({ selfBooked: false, reason: "default_off" })).toEqual({ booked: false, hint: null });
    expect(requestOutcome(undefined)).toEqual({ booked: false, hint: null });
  });
  it("every outcome key exists in the catalog", () => {
    const keys = Object.keys(en.playerPortal.selfBooking.outcome);
    for (const k of ["booked", "bookedTraining", "askedLimit", "askedConsents", "askedOff", "askedNoGuardian"]) expect(keys).toContain(k);
  });
});

describe("parent switch card", () => {
  const base = { adult: false, allowed: true, canTurnOn: false, canTurnOff: true, lockedByOther: false, clubEnabled: true, reason: "default_on" };
  it("hidden for adults", () => expect(selfBookingCard({ ...base, adult: true }).show).toBe(false));
  it("default on at the club age", () => expect(selfBookingCard(base)).toEqual({ show: true, checked: true, disabled: false, note: "defaultOn" }));
  it("locked when another guardian switched it off (most protective wins)", () => {
    expect(selfBookingCard({ ...base, allowed: false, canTurnOff: false, lockedByOther: true, reason: "guardian_off" }))
      .toEqual({ show: true, checked: false, disabled: true, note: "lockedByOther" });
  });
  it("the guardian who switched it off can switch it on", () => {
    expect(selfBookingCard({ ...base, allowed: false, canTurnOn: true, canTurnOff: false, reason: "guardian_off" }))
      .toEqual({ show: true, checked: false, disabled: false, note: "offByMe" });
  });
  it("109920: an off carried from a linked record of another family: the child's guardian can lift it", () => {
    expect(selfBookingCard({ ...base, allowed: false, canTurnOn: true, canTurnOff: false, reason: "guardian_off", offLinked: true }))
      .toEqual({ show: true, checked: false, disabled: false, note: "linked" });
  });
  it("109910: no established guardian yet: disabled, explained", () => {
    expect(selfBookingCard({ ...base, allowed: false, canTurnOn: true, reason: "no_guardian" }))
      .toEqual({ show: true, checked: false, disabled: true, note: "noGuardian" });
  });
  it("below the legal floor / club off: disabled", () => {
    expect(selfBookingCard({ ...base, allowed: false, reason: "below_floor" }).disabled).toBe(true);
    expect(selfBookingCard({ ...base, clubEnabled: false }).note).toBe("clubOff");
  });
  it("every note has a catalog entry", () => {
    for (const k of ["adult", "clubOff", "belowFloor", "noGuardian", "linked", "lockedByOther", "offByMe", "defaultOn", "defaultOff", "on"]) {
      expect(Object.keys(en.playerAccess.selfBooking.note)).toContain(k);
    }
  });
});

describe("monthly limit input", () => {
  it("parses amounts and empty", () => {
    expect(parseLimit("")).toEqual({ ok: true, value: null });
    expect(parseLimit(" 150 ")).toEqual({ ok: true, value: 150 });
    expect(parseLimit("150,50")).toEqual({ ok: true, value: 150.5 });
  });
  it("refuses junk, negatives and more than two decimals", () => {
    for (const s of ["-5", "abc", "1.234", "1e3", "1000001"]) expect(parseLimit(s).ok).toBe(false);
  });
  it("server schema: 0..100000, 2 decimals, null removes", () => {
    expect(selfBookingLimitSchema.safeParse({ athleteId: ATHLETE, limit: null }).success).toBe(true);
    expect(selfBookingLimitSchema.safeParse({ athleteId: ATHLETE, limit: 99.99 }).success).toBe(true);
    expect(selfBookingLimitSchema.safeParse({ athleteId: ATHLETE, limit: -1 }).success).toBe(false);
    expect(selfBookingLimitSchema.safeParse({ athleteId: ATHLETE, limit: 100001 }).success).toBe(false);
  });
});

describe("assisted form (admin)", () => {
  const guardians = [
    { profileId: G1, name: "Guardian One", tooNew: false, isStaff: false, canConfirm: true, isRevoker: false },
    { profileId: G2, name: "Guardian Two", tooNew: false, isStaff: false, canConfirm: true, isRevoker: false },
    { profileId: "x", name: "Staff", tooNew: false, isStaff: true, canConfirm: false, isRevoker: false },
    { profileId: "y", name: "New", tooNew: true, isStaff: false, canConfirm: false, isRevoker: false },
  ];
  it("switching back on: only the guardian who switched it off", () => {
    const sel = selfBookingGuardians(guardians, true, G2).filter((g) => g.selectable).map((g) => g.profileId);
    expect(sel).toEqual([G2]);
  });
  it("switching off: any guardian, never staff or a guardian joined < 24 h", () => {
    const sel = selfBookingGuardians(guardians, false, null).filter((g) => g.selectable).map((g) => g.profileId);
    expect(sel).toEqual([G1, G2]);
  });
  it("requires the confirmation tick and a date", () => {
    const ok = { athleteId: ATHLETE, guardianProfileId: G1, allowed: true, channel: "phone", confirmedOn: "2026-12-20", confirmed: true };
    expect(adminSelfBookingSchema.safeParse(ok).success).toBe(true);
    expect(adminSelfBookingSchema.safeParse({ ...ok, confirmed: false }).success).toBe(false);
    expect(adminSelfBookingSchema.safeParse({ ...ok, confirmedOn: "20.12.2026" }).success).toBe(false);
  });
});

describe("mappers", () => {
  it("player status never carries an amount", () => {
    const s = mapSelfBookingStatus({ allowed: true, adult: false, reason: "default_on", has_limit: true, limit_left: false, monthly_limit: 500 });
    expect(s).toEqual({ allowed: true, adult: false, reason: "default_on", hasLimit: true, limitLeft: false });
  });
  it("pay entry only for a positive balance with invoice and currency", () => {
    const rows = mapPlayerRequests([
      { consent_request_id: "r1", kind: "camp", item_id: "i1", title: "Camp", status: "awaiting_payment", created_at: "2026-12-22", self_booked: true,
        pay: { invoice_id: INVOICE, amount: 250, currency: "CHF" } },
      { consent_request_id: "r2", kind: "camp", item_id: "i2", title: "Camp", status: "awaiting_payment", created_at: "2026-12-22", pay: { invoice_id: INVOICE, amount: 0, currency: "CHF" } },
      { consent_request_id: "r3", kind: "training", item_id: "i3", title: "PT", status: "awaiting_club", created_at: "2026-12-22" },
    ]);
    expect(rows[0].pay).toEqual({ invoiceId: INVOICE, amount: 250, currency: "CHF" });
    expect(rows[0].selfBooked).toBe(true);
    expect(rows[1].pay).toBeNull();
    expect(rows[2].pay).toBeNull();
  });
  it("request outcome and guardian view", () => {
    expect(mapRequestOutcome({ consent_request_id: "c", item_id: "i", self_booked: true, reason: "guardian_on" }))
      .toEqual({ consentRequestId: "c", itemId: "i", selfBooked: true, reason: "guardian_on" });
    expect(mapRequestOutcome({ consent_request_id: "c", item_id: "i", reason: "replayed" }).reason).toBeNull();
    const v = mapGuardianSelfBooking({ athlete_id: ATHLETE, allowed: false, reason: "guardian_off", locked_by_other: true, monthly_limit: "120.50", currency: "EUR", min_age: 13 });
    expect(v.lockedByOther).toBe(true);
    expect(v.monthlyLimit).toBe(120.5);
    expect(v.currency).toBe("EUR");
  });
  it("settings: self-booking defaults on, age 13 for an older server", () => {
    const s = mapSettings({ approval_age: 12 });
    expect(s.selfBookingEnabled).toBe(true);
    expect(s.selfBookingMinAge).toBe(13);
    expect(mapSettings({ self_booking_enabled: false, self_booking_min_age: 15 })).toMatchObject({ selfBookingEnabled: false, selfBookingMinAge: 15 });
  });
  it("every new error code is translated", () => {
    for (const c of ["SELF_BOOKING_OFF", "SELF_BOOKING_OFF_BY_OTHER", "BELOW_LEGAL_AGE", "LIMIT_SET_BY_OTHER", "NOT_APPLICABLE", "SELF_BOOKING_AGE_BELOW_FLOOR",
      "ALREADY_PAID", "NOT_PAYABLE", "NOTHING_DUE", "SELF_BOOKING_LOCKED", "BOOKINGS_DISABLED", "PAYMENT_UNAVAILABLE"] as const) {
      expect(PLAYER_PORTAL_ERROR_CODES).toContain(c);
      expect(Object.keys(en.playerPortal.errors)).toContain(c);
    }
  });
});

describe("private 1-on-1 slots", () => {
  const day = "2030-03-04"; // a Monday
  const av: PlayerPtAvailability = {
    timezone: "UTC", availabilityMode: "declared", fromDate: day, days: 1, slotStepMin: 60, leadHours: 0,
    service: { id: "svc", name: "Private", durationMin: 60, venueId: null, maxParticipants: 1 },
    coaches: [{ id: "c1", name: "Coach One" }],
    templates: [],
    windows: [{ coachId: "c1", startsAt: `${day}T08:00:00Z`, endsAt: `${day}T11:00:00Z`, capacity: 1, venueId: null, serviceId: null }],
    blackouts: [],
    busy: [{ coachId: "c1", serviceId: "svc", start: `${day}T09:00:00Z`, end: `${day}T10:00:00Z`, booked: 1 }],
    venueHours: {},
  };
  it("offers the free hours of the coach's window, not the busy one", () => {
    const s = ptSlotsFromAvailability(av, new Date("2030-03-01T00:00:00Z"));
    expect(s.map((x) => x.startsAt)).toEqual(["2030-03-04T08:00:00.000Z", "2030-03-04T10:00:00.000Z"]);
    expect(s[0]).toMatchObject({ serviceId: "svc", coachId: "c1", coachName: "Coach One", sessionId: null, kind: "private" });
  });
  it("nothing in the past and nothing without a coach", () => {
    expect(ptSlotsFromAvailability(av, new Date("2030-03-05T00:00:00Z"))).toEqual([]);
    expect(ptSlotsFromAvailability({ ...av, coaches: [] }, new Date("2030-03-01T00:00:00Z"))).toEqual([]);
  });
});

describe("self-booking copy to the guardians", () => {
  const vars = {
    parent_name: "Guardian", athlete_name: CHILD, club_name: CLUB, request_kind: "camp" as const, program_name: "Winter Camp",
    amount_due: 250, currency: "EUR", pay_state: "open" as const, payment_link: `/parent/invoices/${INVOICE}`,
    portal_path: `/parent/children/${ATHLETE}/player`, has_account: true,
  };
  it.each(["en", "fr", "de", "it", "es"])("%s: subject has the club only; body names the first name, the amount in the record currency", (language) => {
    const r = render("player_self_booked", vars, { language, baseUrl: "https://club.example", currency: "CHF" });
    expect(r.subject).toContain(CLUB);
    expect(r.subject).not.toContain(CHILD);
    expect(r.body).toContain(CHILD);
    expect(r.html).toMatch(/EUR|€/);
    expect(r.html).not.toMatch(/CHF/);
    for (const f of [r.subject, r.title, r.body, r.html]) expect(f).not.toMatch(/\bundefined\b|\bnull\b|\bNaN\b|playerAccess\./);
  });
  it("links: pay link in the e-mail, the switch in the app", () => {
    const r = render("player_self_booked", vars, { language: "en", baseUrl: "https://club.example" });
    expect(r.html).toContain(`https://club.example/parent/invoices/${INVOICE}`);
    expect(r.link).toBe(`/parent/children/${ATHLETE}/player`);
    expect(r.html).toMatch(/switch off/i);
    expect(r.html).toMatch(/Nothing is charged automatically/);
  });
  it("already paid / invoiced later / free", () => {
    expect(render("player_self_booked", { ...vars, pay_state: "paid" }, { language: "en" }).body).toMatch(/already paid/);
    expect(render("player_self_booked", { ...vars, request_kind: "training", pay_state: "later" }, { language: "en" }).html).toMatch(/coach confirms/);
    expect(render("player_self_booked", { ...vars, pay_state: "free", amount_due: undefined }, { language: "en" }).body).toMatch(/nothing to pay/);
  });
});

describe("guardian copy outbox (109910)", () => {
  it("complete only when every recipient got it", async () => {
    const { copyComplete } = await import("@/lib/player/notice");
    const recips = [{ profileId: G1, email: "a@example.test" }, { profileId: G2, email: null }];
    const ok = { notificationId: "n", emailLogId: "e", emailOk: true };
    expect(copyComplete(recips, [ok, { ...ok, emailOk: false }])).toBe(true);
    expect(copyComplete(recips, [{ ...ok, emailOk: false }, ok])).toBe(false);
    expect(copyComplete(recips, [ok, { notificationId: null, emailLogId: null, emailOk: false }])).toBe(false);
    expect(copyComplete(recips, [ok])).toBe(false);
  });
  it("parses claimed rows, drops rows without a lease", async () => {
    const { parseClaimedCopies } = await import("@/lib/player/notice");
    expect(parseClaimedCopies([{ id: "i", org_id: "o", request_id: "r", claimed_at: "2026-12-22T10:00:00Z" }, { id: "x", org_id: "o", request_id: "r" }]))
      .toEqual([{ id: "i", orgId: "o", requestId: "r", claimedAt: "2026-12-22T10:00:00Z" }]);
    expect(parseClaimedCopies(null)).toEqual([]);
  });
  it("109920: admin 'paused (linked record)' texts exist", () => {
    expect(en.playerAccess.selfBooking.admin.statePausedLinked).toMatch(/linked record/);
    expect(en.playerAccess.selfBooking.admin.offLinked).toMatch(/\{child\}/);
  });
  it("the parent child-page intro no longer says the app has no money", () => {
    expect(en.playerAccess.child.intro).not.toMatch(/No money/i);
    expect(en.playerAccess.child.intro).toMatch(/pay/);
  });
});
