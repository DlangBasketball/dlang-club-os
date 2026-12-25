import { readFileSync } from "node:fs";
import path from "node:path";
import { beforeEach, describe, expect, it, vi } from "vitest";

// Payment reminders at 7 and 14 days (roadmap N08). The database run is
// authoritative (tests/db/payment_reminders_n08.sql); here: the TypeScript
// mirror of the schedule, the reminder e-mail per issuing entity (QR-bill for
// the association, card / TWINT for the Sàrl) and "never a charge".
// Synthetic data only.

const state = vi.hoisted(() => ({
  online: false,
  snapshot: null as unknown,
  sent: [] as { to: string; subject: string; html: string; orgId: string | null }[],
  logs: [] as Record<string, unknown>[],
}));

vi.mock("@/lib/supabase/admin", () => ({
  createAdminClient: () => ({
    from: (table: string) => {
      const chain: Record<string, unknown> = {};
      Object.assign(chain, {
        select: () => chain, eq: () => chain, update: (v: Record<string, unknown>) => { state.logs.push({ table, update: v }); return chain; },
        insert: (v: Record<string, unknown>) => { state.logs.push({ table, insert: v }); return chain; },
        single: async () => ({ data: { id: "log-1" }, error: null }),
        maybeSingle: async () => ({ data: { billing_entity_snapshot: state.snapshot, payment_reference: "210000000003139471430009017" }, error: null }),
        then: (res: (v: unknown) => unknown) => res({ data: null, error: null }),
      });
      return chain;
    },
  }),
}));
vi.mock("@/lib/plans/notify", () => ({
  recipients: async () => [{ profileId: "p-1", email: "guardian@example.com", locale: "en" }],
}));
vi.mock("@/lib/email/org-context", () => ({
  getOrgEmailContext: async () => ({
    clubName: "Synthetic Club", senderName: "Synthetic Club",
    brand: { clubName: "Synthetic Club", primaryColor: null, background: null, logoUrl: null, currency: "CHF", locale: "en-CH", language: "en" },
    f: { timeZone: "Europe/Zurich" }, baseUrl: "https://club.example.test", link: (p: string) => `https://club.example.test${p}`,
  }),
}));
vi.mock("@/lib/data/payment-settings", () => ({
  getPaymentSettings: async () => ({
    creditorName: "Synthetic Club", creditorStreet: "Rue Test", creditorBuilding: "1", creditorZip: "1000", creditorCity: "Lausanne",
    creditorCountry: "CH", iban: "", qrIban: "", twintNumber: "", referenceType: "QRR", referencePrefix: "",
  }),
}));
vi.mock("@/lib/payments/invoice-settings", () => ({
  getInvoicePaymentProfile: async () => ({ offlineOnly: !state.online, stripeReady: state.online }),
}));
vi.mock("@/lib/email/resend", async (orig) => ({
  ...(await orig<typeof import("@/lib/email/resend")>()),
  sendEmail: async (a: { to: string; subject: string; html: string; orgId: string | null }) => { state.sent.push(a); return { ok: true, id: "re_1" }; },
}));

const { DEFAULT_DUNNING, nextDunningLevel, dunningLevelFor, dunningGapDays } = await import("@/lib/accounting/dunning");
const { sendDunningNotice } = await import("@/lib/accounting/notify");

const founder = { ...DEFAULT_DUNNING, enabled: true, level1Days: 7, level2Days: 14, level2Fee: 0, level3Days: 50, level3Fee: 0, collectionDays: 80 };
const notice = { notice_id: "n-1", invoice_id: "inv-1", number: "SYN-2027-0001", family_id: "f-1", level: 1, fee: 0, balance: 290, currency: "CHF", due_date: "2027-01-05" };

beforeEach(() => {
  state.sent = [];
  state.logs = [];
});

describe("schedule at 7 and 14 days (mirror of public.dunning_run)", () => {
  it("reminder 1 on day 7, reminder 2 on day 14, nothing in between or after", () => {
    expect(nextDunningLevel(founder, 6, 0)).toBeNull();
    expect(nextDunningLevel(founder, 7, 0)).toBe(1);
    expect(nextDunningLevel(founder, 7, 1, 0)).toBeNull();
    expect(nextDunningLevel(founder, 13, 1, 6)).toBeNull();
    expect(nextDunningLevel(founder, 14, 1, 7)).toBe(2);
    expect(nextDunningLevel(founder, 14, 2, 0)).toBeNull();
    expect(nextDunningLevel(founder, 20, 2, 6)).toBeNull();
  });

  it("an invoice already 14 days late: the friendly reminder first, the second one a week later (never the same day)", () => {
    expect(nextDunningLevel(founder, 14, 0)).toBe(1);
    expect(nextDunningLevel(founder, 14, 1, 0)).toBeNull();
    expect(nextDunningLevel(founder, 20, 1, 6)).toBeNull();
    expect(nextDunningLevel(founder, 21, 1, 7)).toBe(2);
    expect(dunningGapDays(founder, 2)).toBe(7);
  });

  it("paid, credited, payment in progress, demo club or reminders off: none", () => {
    const inv = { status: "sent", total: 290, adjustments: 0, paid: 0 };
    expect(dunningLevelFor(founder, inv, 7, 0)).toBe(1);
    expect(dunningLevelFor(founder, { ...inv, status: "paid" }, 7, 0)).toBeNull();
    expect(dunningLevelFor(founder, { ...inv, status: "cancelled" }, 7, 0)).toBeNull();
    expect(dunningLevelFor(founder, { ...inv, adjustments: -290 }, 7, 0)).toBeNull();
    expect(dunningLevelFor(founder, { ...inv, paid: 290 }, 7, 0)).toBeNull();
    expect(dunningLevelFor(founder, { ...inv, paymentInProgress: true }, 7, 0)).toBeNull();
    expect(dunningLevelFor(founder, { ...inv, isDemo: true }, 7, 0)).toBeNull();
    expect(dunningLevelFor({ ...founder, enabled: false }, inv, 7, 0)).toBeNull();
  });
});

describe("the reminder e-mail says how to pay for the issuing entity", () => {
  it("association invoice: bank transfer / QR-bill with the association's own IBAN", async () => {
    state.online = false;
    state.snapshot = { name: "Synthetic Association", street: "Rue A", building_number: "1", postal_code: "1000", city: "Lausanne", country: "CH", iban: "CH9300762011623852957" };
    expect(await sendDunningNotice("org-1", notice)).toBe(true);
    expect(state.sent).toHaveLength(1);
    const html = state.sent[0].html;
    expect(html).toContain("Synthetic Association");
    expect(html).toContain("CH93 0076 2011 6238 5295 7");
    expect(html).not.toContain("By card or TWINT");
    expect(state.sent[0].orgId).toBe("org-1");
  });

  it("Sàrl invoice: card / TWINT with the button", async () => {
    state.online = true;
    state.snapshot = { name: "Synthetic Academy Sàrl", country: "CH", accepts_online_payments: true };
    expect(await sendDunningNotice("org-1", notice)).toBe(true);
    const html = state.sent[0].html;
    expect(html).toContain("By card or TWINT");
    expect(html).toContain("https://club.example.test/parent/invoices/inv-1");
    expect(html).not.toContain("IBAN");
  });
});

describe("never an automatic charge", () => {
  it("the reminder run and its e-mails do not import Stripe or the autopay charge", () => {
    for (const f of ["src/lib/accounting/cron.ts", "src/lib/accounting/notify.ts", "src/lib/accounting/dunning.ts", "src/lib/accounting/reminder-payment.ts"]) {
      const src = readFileSync(path.resolve(__dirname, "../..", f), "utf8");
      expect(src, f).not.toMatch(/from "stripe"|@\/lib\/stripe|chargeOffSession|autopay"|paymentIntents/);
    }
  });
});
