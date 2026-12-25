import { describe, expect, it } from "vitest";
import {
  applyBillingEntity, buildSpcPayload, groupBy4, isPlaceholderIban, isPlaceholderText, isPlaceholderTwint,
  isUsableIban, isValidIbanChecksum, isValidScor, paymentDataIssues, resolveInvoicePaymentSettings, resolveQrBillAccount,
  sanitizePaymentSettings, scorFallbackReference, scorReference, type PaymentSettings,
} from "@/lib/swiss-payments";
import { paymentAccountError } from "@/lib/payments/account-validation";
import { connectRequired, platformFallbackAllowed } from "@/lib/payments/connect-policy";
import {
  REUSE_MARGIN_MS, blocksNewCheckout, checkoutExpiresAt, checkoutIdempotencyKey, payerTag, planCheckout, type StoredSession,
} from "@/lib/payments/checkout-reuse";
import { overpaidAmount } from "@/lib/payments/overpayment-math";
import { matchCredit } from "@/lib/accounting/matching";

// Synthetic data only. CH9300762011623852957 = synthetic valid normal IBAN (IID 00762).
const NORMAL = "CH9300762011623852957";
const SIX_SAMPLE_QR = "CH4431999123000889012";
const SIX_QRR = "210000000003139471430009017";

const club: PaymentSettings = {
  creditorName: "Synthetic Club (Demo)", creditorStreet: "Avenue de l'Exemple", creditorBuilding: "1", creditorZip: "1000",
  creditorCity: "Lausanne", creditorCountry: "CH", iban: "", qrIban: SIX_SAMPLE_QR, twintNumber: "+41 00 000 00 00",
  referenceType: "QRR", referencePrefix: "21",
};

describe("PAY-16 placeholder / sample payment data", () => {
  it("flags the SIX sample IBANs and all-zero accounts, not real-looking ones", () => {
    expect(isPlaceholderIban(SIX_SAMPLE_QR)).toBe(true);
    expect(isPlaceholderIban("CH44 3199 9123 0008 8901 2")).toBe(true);
    expect(isPlaceholderIban("CH5800791123000889012")).toBe(true);
    expect(isPlaceholderIban("CH3908704016075473007")).toBe(true);
    expect(isPlaceholderIban(NORMAL)).toBe(false);
    expect(isPlaceholderIban("")).toBe(false);
    expect(isUsableIban(SIX_SAMPLE_QR)).toBe(false);
    expect(isUsableIban(NORMAL)).toBe(true);
    expect(isUsableIban("CH9300762011623852958")).toBe(false); // wrong check digits
    expect(isValidIbanChecksum("DE89 3704 0044 0532 0130 00")).toBe(true);
  });

  it("flags placeholder TWINT numbers", () => {
    expect(isPlaceholderTwint("+41 00 000 00 00")).toBe(true);
    expect(isPlaceholderTwint("0041 000 000 000")).toBe(true);
    expect(isPlaceholderTwint("079 000 00 00")).toBe(true);
    expect(isPlaceholderTwint("+41 11 111 11 11")).toBe(true);
    expect(isPlaceholderTwint("123")).toBe(true);
    expect(isPlaceholderTwint("+41 79 482 61 37")).toBe(false);
    expect(isPlaceholderTwint("")).toBe(false);
  });

  it("flags demo / example creditor names and streets in the launch languages", () => {
    for (const v of ["DLang Basketball (Demo)", "Demo Club", "Avenue de l'Exemple", "Musterverein", "Sample FC", "Club esempio"]) {
      expect(isPlaceholderText(v), v).toBe(v === "Musterverein" ? false : true);
    }
    expect(isPlaceholderText("Muster Verein")).toBe(true);
    expect(isPlaceholderText("DLang Sports Basketball Club")).toBe(false);
    expect(isPlaceholderText("Démolition SA")).toBe(false);
  });

  it("sanitises payer-facing settings: no sample IBAN, no fake TWINT, club name instead of Demo", () => {
    const s = sanitizePaymentSettings(club, "Synthetic Club");
    expect(s.qrIban).toBe("");
    expect(s.iban).toBe("");
    expect(s.twintNumber).toBe("");
    expect(s.creditorName).toBe("Synthetic Club");
    expect(s.creditorStreet).toBe("");
    expect(s.creditorZip).toBe("1000");
  });

  it("moves a normal IBAN stored as QR-IBAN to the IBAN field (PAY-15 prod shape)", () => {
    const s = sanitizePaymentSettings({ ...club, iban: NORMAL, qrIban: NORMAL });
    expect(s.iban).toBe(NORMAL);
    expect(s.qrIban).toBe("");
    const only = sanitizePaymentSettings({ ...club, iban: "", qrIban: NORMAL });
    expect(only.iban).toBe(NORMAL);
    expect(only.qrIban).toBe("");
  });

  it("the invoice page uses the issuing entity exactly like the PDF, then drops placeholders", () => {
    const orgLevel = sanitizePaymentSettings(club, "Synthetic Club");
    const s = resolveInvoicePaymentSettings(orgLevel, {
      name: "Synthetic Academy", legal_name: "Synthetic Academy SARL", street: "Chemin C", building_number: "3",
      postal_code: "1004", city: "Lausanne", country: "CH", iban: NORMAL, qr_iban: NORMAL,
    });
    expect(s.creditorName).toBe("Synthetic Academy SARL");
    expect(s.iban).toBe(NORMAL);
    expect(s.qrIban).toBe("");
    expect(s.twintNumber).toBe("");
    // Same creditor + account as the PDF path (applyBillingEntity), placeholders aside.
    const pdf = applyBillingEntity(orgLevel, { legal_name: "Synthetic Academy SARL", iban: NORMAL, qr_iban: NORMAL, postal_code: "1004", city: "Lausanne" });
    expect(pdf.creditorName).toBe(s.creditorName);
    // Without a snapshot only real club data remains.
    const none = resolveInvoicePaymentSettings(orgLevel, null);
    expect([none.iban, none.qrIban, none.twintNumber]).toEqual(["", "", ""]);
  });

  it("save-time validator rejects samples, bad checksums and a normal IBAN as QR-IBAN", () => {
    expect(paymentAccountError({ qrIban: SIX_SAMPLE_QR })).toBe("PLACEHOLDER_PAYMENT_DATA");
    expect(paymentAccountError({ twintNumber: "+41 00 000 00 00" })).toBe("PLACEHOLDER_PAYMENT_DATA");
    expect(paymentAccountError({ creditorName: "Club (Demo)" })).toBe("PLACEHOLDER_PAYMENT_DATA");
    expect(paymentAccountError({ iban: "CH9300762011623852958" })).toBe("INVALID_IBAN");
    expect(paymentAccountError({ iban: NORMAL, qrIban: NORMAL })).toBe("QR_IBAN_NOT_QR");
    expect(paymentAccountError({ iban: NORMAL, qrIban: "", twintNumber: "", creditorName: "Synthetic Club" })).toBeNull();
    expect(paymentAccountError({})).toBeNull();
    expect(paymentDataIssues({ iban: NORMAL, qrIban: NORMAL })).toEqual(["qrIbanNotQr"]);
  });
});

describe("PAY-15 reference selection for the QR-bill", () => {
  it("QRR invoice + entity with only a normal IBAN -> normal IBAN + RF reference from the invoice number", () => {
    const a = resolveQrBillAccount({ iban: NORMAL, qrIban: "" }, SIX_QRR, { invoiceNumber: "DL-2026-0231" });
    expect(a).toEqual({ iban: NORMAL, referenceType: "SCOR", reference: scorReference("DL20260231") });
    expect(isValidScor(a!.reference)).toBe(true);
    expect(scorFallbackReference("DL-2026-0231")).toBe(a!.reference);
    expect(scorFallbackReference("")).toBe("");
    // Mirrors public.scor_reference: last 21 alphanumerics.
    expect(scorFallbackReference("X".repeat(30) + "-1").length).toBe(25);
  });

  it("a real QR-IBAN keeps QRR", () => {
    expect(resolveQrBillAccount({ iban: NORMAL, qrIban: SIX_SAMPLE_QR }, SIX_QRR, { invoiceNumber: "DL-1" })?.referenceType).toBe("QRR");
  });

  it("payload for the prod-shape entity (normal IBAN in both fields) carries a scannable SCOR bill", () => {
    const settings = sanitizePaymentSettings({ ...club, creditorName: "Synthetic Association", creditorStreet: "Rue D", iban: NORMAL, qrIban: NORMAL, twintNumber: "" });
    const lines = buildSpcPayload({ settings, amount: 1490, currency: "CHF", reference: SIX_QRR, invoiceNumber: "CLUB-2026-0004", message: "CLUB-2026-0004" }).split("\r\n");
    expect(lines).toHaveLength(31);
    expect(lines[3]).toBe(NORMAL);
    expect(lines.slice(4, 11)).toEqual(["S", "Synthetic Association", "Rue D", "1", "1000", "Lausanne", "CH"]);
    expect(lines[18]).toBe("1490.00");
    expect([lines[27], lines[28]]).toEqual(["SCOR", scorReference("CLUB20260004")]);
  });

  it("reconciliation accepts the RF fallback reference for the QRR invoice", () => {
    const inv = { id: "inv-1", number: "DL-2026-0231", familyName: "Synthetic", reference: SIX_QRR, currency: "CHF", balance: 1490 };
    const r = matchCredit({ amount: 1490, currency: "CHF", reference: groupBy4(scorReference("DL20260231")), debtorName: null, remittance: null }, [inv]);
    expect(r).toMatchObject({ invoiceId: "inv-1", kind: "reference", score: 100 });
    const wrong = matchCredit({ amount: 1, currency: "CHF", reference: scorReference("DL20260232"), debtorName: null, remittance: null }, [inv]);
    expect(wrong.kind).not.toBe("reference");
  });

  it("groups IBAN and RF in blocks of 4", () => {
    expect(groupBy4(NORMAL)).toBe("CH93 0076 2011 6238 5295 7");
    expect(groupBy4("RF18 5390 0754 7034")).toBe("RF18 5390 0754 7034");
  });
});

describe("PAY-10 one open checkout session per invoice", () => {
  const now = Date.parse("2026-12-20T10:00:00Z");
  const row = (o: Partial<StoredSession> = {}): StoredSession => ({
    stripe_session_id: "cs_1", installment_id: null, stripe_account_id: "acct_club", amount_minor: 149000, currency: "CHF",
    url: "https://checkout.stripe.test/1", status: "open", expires_at: new Date(now + 50 * 60_000).toISOString(), ...o,
  });
  const req = { invoiceId: "inv-1", installmentId: null, accountId: "acct_club", amountMinor: 149000, currency: "CHF", now };

  it("reuses an unexpired open session for the same amount", () => {
    const p = planCheckout([row()], req);
    expect(p.kind).toBe("reuse");
    if (p.kind === "reuse") { expect(p.session.stripe_session_id).toBe("cs_1"); expect(p.expire).toEqual([]); }
  });

  it("creates a new one and expires the old one when the amount changed (partial payment)", () => {
    const p = planCheckout([row()], { ...req, amountMinor: 49000 });
    expect(p.kind).toBe("create");
    if (p.kind === "create") expect(p.expire.map((s) => s.stripe_session_id)).toEqual(["cs_1"]);
  });

  it("does not reuse a session about to expire, nor one of another instalment / account / currency", () => {
    expect(planCheckout([row({ expires_at: new Date(now + REUSE_MARGIN_MS - 1).toISOString() })], req).kind).toBe("create");
    expect(planCheckout([row({ installment_id: "inst-2" })], req).kind).toBe("create");
    expect(planCheckout([row({ stripe_account_id: "acct_other" })], req).kind).toBe("create");
    expect(planCheckout([row({ currency: "EUR" })], req).kind).toBe("create");
  });

  it("keeps only one of several open sessions (the longest-lived), expires the rest", () => {
    const p = planCheckout([row(), row({ stripe_session_id: "cs_2", expires_at: new Date(now + 55 * 60_000).toISOString() })], req);
    expect(p.kind).toBe("reuse");
    if (p.kind === "reuse") { expect(p.session.stripe_session_id).toBe("cs_2"); expect(p.expire.map((s) => s.stripe_session_id)).toEqual(["cs_1"]); }
  });

  it("refuses when nothing is due", () => {
    expect(planCheckout([row()], { ...req, amountMinor: 0 }).kind).toBe("nothing_due");
    expect(planCheckout([], { ...req, amountMinor: -5 }).kind).toBe("nothing_due");
  });

  it("a recently completed session for the amount due blocks a second one", () => {
    const created = Math.floor((now - 5 * 60_000) / 1000);
    expect(blocksNewCheckout({ status: "complete", payment_status: "paid", amount_total: 149000, created }, 149000, now)).toBe(true);
    expect(blocksNewCheckout({ status: "complete", payment_status: "unpaid", amount_total: 149000, created }, 149000, now)).toBe(true);
    expect(blocksNewCheckout({ status: "open", amount_total: 149000, created }, 149000, now)).toBe(false);
    expect(blocksNewCheckout({ status: "complete", amount_total: 50000, created }, 149000, now)).toBe(false);
    expect(blocksNewCheckout({ status: "complete", amount_total: 149000, created: Math.floor((now - 4 * 86_400_000) / 1000) }, 149000, now)).toBe(false);
  });

  it("idempotency key is stable inside a 30-minute window and per amount / payer; expires_at is fixed per window", () => {
    const k1 = checkoutIdempotencyKey(req, "types", payerTag("a@example.test"));
    expect(checkoutIdempotencyKey({ ...req, now: now + 60_000 }, "types", payerTag("A@example.test "))).toBe(k1);
    expect(checkoutIdempotencyKey({ ...req, amountMinor: 1 }, "types")).not.toBe(k1);
    expect(checkoutIdempotencyKey(req, "auto", payerTag("a@example.test"))).not.toBe(k1);
    expect(k1).not.toContain("example");
    expect(checkoutExpiresAt(now)).toBe(checkoutExpiresAt(now + 60_000));
    const ttl = checkoutExpiresAt(now) * 1000 - now;
    expect(ttl).toBeGreaterThanOrEqual(60 * 60_000);
    expect(ttl).toBeLessThanOrEqual(90 * 60_000);
  });
});

describe("PAY-20 Connect required by default", () => {
  it("never falls back to the platform account unless explicitly off AND a test key", () => {
    expect(connectRequired(undefined)).toBe(true);
    expect(connectRequired("")).toBe(true);
    expect(connectRequired("true")).toBe(true);
    expect(connectRequired("false")).toBe(false);
    expect(platformFallbackAllowed(undefined, "sk_test_x")).toBe(false);
    expect(platformFallbackAllowed("false", "sk_live_x")).toBe(false);
    expect(platformFallbackAllowed("false", "rk_live_x")).toBe(false);
    expect(platformFallbackAllowed("false", "sk_test_x")).toBe(true);
  });
});

describe("PAY-10 overpayment amount", () => {
  it("nets refunds and ignores failed rows", () => {
    expect(overpaidAmount(1490, [{ amount_chf: 1490, status: "succeeded" }, { amount_chf: 1490, status: "succeeded" }])).toBe(1490);
    expect(overpaidAmount(1490, [{ amount_chf: 1490, status: "succeeded" }, { amount_chf: 1490, status: "failed" }])).toBe(0);
    expect(overpaidAmount(1490, [{ amount_chf: 2980, status: "succeeded" }, { amount_chf: -1490, status: "refunded" }])).toBe(0);
    expect(overpaidAmount(100, [{ amount_chf: 100.004, status: "succeeded" }])).toBe(0);
  });
});
