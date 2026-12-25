import { describe, expect, it } from "vitest";
import {
  applyBillingEntity, buildSpcPayload, isValidQrr, isValidScor, qrrCheckDigit, qrSafeText, validateSpcPayload, type PaymentSettings,
} from "@/lib/swiss-payments";

// QR-bill payloads checked against the SIX Swiss Implementation Guidelines
// QR-bill (structured addresses only; element order, lengths and reference
// rules). Synthetic entities and IBANs only.

/** Builds a valid IBAN (ISO 13616 check digits) for a country and BBAN. */
function iban(country: string, bban: string): string {
  const numeric = (bban + country + "00").replace(/[A-Z]/g, (c) => String(c.charCodeAt(0) - 55));
  let rem = 0;
  for (const d of numeric) rem = (rem * 10 + Number(d)) % 97;
  return `${country}${String(98 - rem).padStart(2, "0")}${bban}`;
}
const NORMAL_IBAN = "CH9300762011623852957";      // IID 00762: normal IBAN
const QR_IBAN = iban("CH", "30808000012345678");    // QR-IID 30808: QR-IBAN
const ASSOC_IBAN = iban("CH", "80808000011111111"); // IID 80808: normal IBAN (association)
const SARL_IBAN = iban("CH", "80808000022222222");  // IID 80808: normal IBAN (academy)

const club: PaymentSettings = {
  creditorName: "Club settings", creditorStreet: "", creditorBuilding: "", creditorZip: "", creditorCity: "", creditorCountry: "CH",
  iban: "", qrIban: "", twintNumber: "", referenceType: "QRR", referencePrefix: "",
};
const association = { name: "Synthetic Basketball Club", street: "Chemin du Test", building_number: "12", postal_code: "1018", city: "Lausanne", country: "CH", iban: ASSOC_IBAN };
const academy = { name: "Synthetic Academy", legal_name: "Synthetic Academy Sàrl", street: "Route d'Essai", building_number: "3", postal_code: "1055", city: "Froideville", country: "CH", iban: SARL_IBAN };

const qrr = (body26: string) => body26 + qrrCheckDigit(body26);
const lines = (p: string) => p.split("\r\n");

describe("QR-bill payload (SIX IG)", () => {
  it("association invoice: its own IBAN and structured creditor; QRR stored -> RF creditor reference", () => {
    const settings = applyBillingEntity(club, association);
    const p = buildSpcPayload({
      settings, amount: 490, currency: "CHF", reference: qrr("21000000000313947143000901"), invoiceNumber: "CLUB-2026-0004",
      debtorName: "Synthetic Parent", debtorAddress: { street: "Rue Fictive", building: "5", zip: "1000", city: "Lausanne", country: "CH" }, message: "CLUB-2026-0004",
    });
    expect(validateSpcPayload(p)).toEqual([]);
    const l = lines(p);
    expect(l).toHaveLength(31);
    expect(l[3]).toBe(ASSOC_IBAN);
    expect(l.slice(4, 11)).toEqual(["S", "Synthetic Basketball Club", "Chemin du Test", "12", "1018", "Lausanne", "CH"]);
    expect(l.slice(20, 27)).toEqual(["S", "Synthetic Parent", "Rue Fictive", "5", "1000", "Lausanne", "CH"]);
    expect(l[27]).toBe("SCOR");
    expect(isValidScor(l[28]!)).toBe(true);
    expect(l[18]).toBe("490.00");
    expect(l[30]).toBe("EPD");
  });

  it("academy invoice: the Sàrl's legal name and IBAN, never the association's", () => {
    const settings = applyBillingEntity(club, academy);
    const p = buildSpcPayload({ settings, amount: 1490.5, currency: "CHF", reference: "", invoiceNumber: "CAMP-2026-0001", message: "CAMP-2026-0001" });
    expect(validateSpcPayload(p)).toEqual([]);
    const l = lines(p);
    expect(l[3]).toBe(SARL_IBAN);
    expect(l[5]).toBe("Synthetic Academy Sàrl");
    expect(l.slice(20, 27)).toEqual(["", "", "", "", "", "", ""]); // no debtor address -> empty block
    expect(l[27]).toBe("NON");
    expect(l[28]).toBe("");
  });

  it("QR-IBAN + QRR reference with a valid mod-10 check digit", () => {
    const settings = applyBillingEntity(club, { ...association, iban: null, qr_iban: QR_IBAN });
    const ref = qrr("00000000000000000000001234");
    expect(isValidQrr(ref)).toBe(true);
    const p = buildSpcPayload({ settings, amount: 50, currency: "EUR", reference: ref, invoiceNumber: "X-1" });
    expect(validateSpcPayload(p)).toEqual([]);
    expect(lines(p).slice(27, 29)).toEqual(["QRR", ref]);
    expect(lines(p)[19]).toBe("EUR");
  });

  it("a debtor without postcode / town is left empty (no invalid S block)", () => {
    const settings = applyBillingEntity(club, association);
    const p = buildSpcPayload({ settings, amount: 10, currency: "CHF", reference: "", debtorName: "Synthetic Parent", debtorAddress: { street: "Rue X" } });
    expect(lines(p).slice(20, 27)).toEqual(["", "", "", "", "", "", ""]);
    expect(validateSpcPayload(p)).toEqual([]);
  });

  it("characters outside the QR-bill set are folded or stripped; a too-long creditor name is refused, the message is cut", () => {
    expect(qrSafeText("Zoë Ñúñez – Ș")).toBe("Zoë Ñúñez Ș");
    expect(qrSafeText("Łódź")).toBe("Łódź");
    expect(qrSafeText("Club 🏀")).toBe("Club ");
    const long = applyBillingEntity(club, { ...association, name: "A".repeat(90) });
    expect(() => buildSpcPayload({ settings: long, amount: 1, currency: "CHF", reference: "" })).toThrow(/creditor/);
    const settings = applyBillingEntity(club, { ...association, name: "A".repeat(70) });
    const p = buildSpcPayload({ settings, amount: 1, currency: "CHF", reference: "", message: "m".repeat(200) });
    expect(lines(p)[5]).toHaveLength(70);
    expect(lines(p)[29]).toHaveLength(140);
    expect(validateSpcPayload(p)).toEqual([]);
  });

  it("refuses what the standard forbids", () => {
    const settings = applyBillingEntity(club, association);
    expect(() => buildSpcPayload({ settings, amount: 10, currency: "USD", reference: "" })).toThrow(/CHF or EUR/);
    expect(() => buildSpcPayload({ settings, amount: 0, currency: "CHF", reference: "" })).toThrow(/0\.01/);
    expect(() => buildSpcPayload({ settings: applyBillingEntity(club, { ...association, postal_code: "" }), amount: 1, currency: "CHF", reference: "" })).toThrow();
  });

  it("the validator catches invalid payloads", () => {
    const good = lines(buildSpcPayload({ settings: applyBillingEntity(club, association), amount: 10, currency: "CHF", reference: "", invoiceNumber: "A-1" }));
    const bad = (patch: (l: string[]) => void) => { const l = [...good]; patch(l); return validateSpcPayload(l.join("\r\n")); };
    expect(bad((l) => { l[4] = "K"; })).toContain("creditor: address type must be S (structured)");
    expect(bad((l) => { l[3] = "DE89370400440532013000"; })).toContain("account must be a valid CH / LI IBAN");
    expect(bad((l) => { l[27] = "QRR"; l[28] = "123"; }).length).toBeGreaterThan(0);
    expect(bad((l) => { l[18] = "10.5"; })).toContain("amount must be 0.01 to 999999999.99 with two decimals");
    expect(bad((l) => { l[19] = "USD"; })).toContain("currency must be CHF or EUR");
    expect(bad((l) => { l[30] = "END"; })).toContain("trailer must be EPD");
    expect(bad((l) => { l[11] = "X"; })).toContain("ultimate creditor must be empty (reserved)");
    expect(bad((l) => { l[20] = "S"; l[21] = "Name"; })).toContain("debtor: postcode required, max 16");
  });
});
