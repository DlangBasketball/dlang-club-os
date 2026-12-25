import { describe, expect, it } from "vitest";
import { mkdirSync, writeFileSync } from "node:fs";
import path from "node:path";
import { PDFArray, PDFDocument, PDFName, decodePDFRawStream, type PDFRawStream } from "pdf-lib";
import QRCode from "qrcode";
import { buildInvoicePdf, QR_SLIP, qrBillSection, type InvoicePdfData } from "@/lib/invoice-pdf";
import {
  applyBillingEntity, buildQrBill, formatQrAmount, formatSlipReference, isValidQrr, isValidScor, qrBillErrorKey, qrBillProblem,
  qrrCheckDigit, qrSafeText, QrBillError, scorFallbackReference, scorReference, splitStreetLine, structuredAddress,
  validateSpcPayload, type PaymentSettings, type QrBillErrorCode,
} from "@/lib/swiss-payments";
import { getStandaloneI18n } from "@/lib/i18n/messages";
import en from "@/messages/en.json";
import fr from "@/messages/fr.json";
import de from "@/messages/de.json";
import it_ from "@/messages/it.json";
import es from "@/messages/es.json";

// N05: Swiss QR-bill per SIX "Implementation Guidelines QR-bill" v2.3 with
// the v2.4 address rules (structured addresses only). Synthetic data only.

function iban(country: string, bban: string): string {
  const numeric = (bban + country + "00").replace(/[A-Z]/g, (c) => String(c.charCodeAt(0) - 55));
  let rem = 0;
  for (const d of numeric) rem = (rem * 10 + Number(d)) % 97;
  return `${country}${String(98 - rem).padStart(2, "0")}${bban}`;
}
const NORMAL_IBAN = iban("CH", "80808000022222222"); // IID 80808
const QR_IBAN = iban("CH", "30808000012345678");     // QR-IID 30808
const QRR = (b26: string) => b26 + qrrCheckDigit(b26);
const REF_QRR = QRR("00000000000000000000002120");

const club: PaymentSettings = {
  creditorName: "", creditorStreet: "", creditorBuilding: "", creditorZip: "", creditorCity: "", creditorCountry: "",
  iban: "", qrIban: "", twintNumber: "", referenceType: "QRR", referencePrefix: "",
};
// Billing entity snapshots (wave 1 routing): association vs Sàrl.
const association = { name: "Synthetic Basketball Club", street: "Chemin du Test", building_number: "12", postal_code: "1018", city: "Lausanne", country: "CH", qr_iban: QR_IBAN, iban: NORMAL_IBAN };
const academy = { name: "Synthetic Academy", legal_name: "Synthetic Academy Sàrl", street: "Route d'Essai", building_number: "3", postal_code: "1055", city: "Froideville", country: "CH", iban: NORMAL_IBAN };
const assoc = applyBillingEntity(club, association);
const sarl = applyBillingEntity(club, academy);
const debtor = { street: "Rue Fictive 5", zip: "1003", city: "Lausanne", country: "CH" };
const L = (p: string) => p.split("\r\n");

describe("payload: every field, order, line endings, trailer", () => {
  const qb = buildQrBill({ settings: assoc, amount: 1490, currency: "CHF", reference: REF_QRR, invoiceNumber: "SYN-2026-0001", debtorName: "Synthetic Parent", debtorAddress: debtor, message: "SYN-2026-0001" });
  const l = L(qb.payload);

  it("31 elements, CR-LF separated, no trailing line break, ends with EPD", () => {
    expect(l).toHaveLength(31);
    expect(qb.payload.includes("\n")).toBe(true);
    expect(qb.payload.replace(/\r\n/g, "").includes("\n")).toBe(false);
    expect(/[\r\n]$/.test(qb.payload)).toBe(false);
    expect(l[30]).toBe("EPD");
    expect(validateSpcPayload(qb.payload)).toEqual([]);
  });

  it("each element in the SIX order", () => {
    expect(l.slice(0, 3)).toEqual(["SPC", "0200", "1"]);
    expect(l[3]).toBe(QR_IBAN);
    expect(l.slice(4, 11)).toEqual(["S", "Synthetic Basketball Club", "Chemin du Test", "12", "1018", "Lausanne", "CH"]);
    expect(l.slice(11, 18)).toEqual(["", "", "", "", "", "", ""]);
    expect(l[18]).toBe("1490.00");
    expect(l[19]).toBe("CHF");
    expect(l.slice(20, 27)).toEqual(["S", "Synthetic Parent", "Rue Fictive", "5", "1003", "Lausanne", "CH"]);
    expect(l[27]).toBe("QRR");
    expect(l[28]).toBe(REF_QRR);
    expect(l[29]).toBe("SYN-2026-0001");
  });

  it("the printed fields come from the same data", () => {
    expect(qb.iban).toBe(QR_IBAN.replace(/(.{4})(?=.)/g, "$1 "));
    expect(qb.reference).toBe(`00 00000 00000 00000 00000 2120${REF_QRR.slice(-1)}`);
    expect(qb.reference.split(" ").slice(1).every((g) => g.length === 5)).toBe(true);
    expect(qb.creditorLines).toEqual(["Synthetic Basketball Club", "Chemin du Test 12", "1018 Lausanne"]);
    expect(qb.debtorLines).toEqual(["Synthetic Parent", "Rue Fictive 5", "1003 Lausanne"]);
  });

  it("blank amount when the amount is null (payer fills it in)", () => {
    const blank = buildQrBill({ settings: sarl, amount: null, currency: "EUR", reference: "", invoiceNumber: "X" });
    expect(L(blank.payload)[18]).toBe("");
    expect(L(blank.payload)[19]).toBe("EUR");
    expect(validateSpcPayload(blank.payload)).toEqual([]);
  });

  it("stays within 997 characters with every field at its maximum; the validator flags longer payloads", () => {
    const max = applyBillingEntity(club, {
      name: "N".repeat(70), street: "S".repeat(70), building_number: "B".repeat(16), postal_code: "Z".repeat(16), city: "T".repeat(35), country: "CH", qr_iban: QR_IBAN,
    });
    const p = buildQrBill({
      settings: max, amount: 999_999_999.99, currency: "CHF", reference: REF_QRR, debtorName: "n".repeat(70),
      debtorAddress: { street: "s".repeat(70), building: "b".repeat(16), zip: "z".repeat(16), city: "t".repeat(35), country: "LI" }, message: "m".repeat(400),
    }).payload;
    expect([...p].length).toBeLessThanOrEqual(997);
    expect(validateSpcPayload(p)).toEqual([]);
    const tooLong = L(p); tooLong[29] = "x".repeat(700);
    expect(validateSpcPayload(tooLong.join("\r\n"))).toContain("payload longer than 997 characters");
    expect(validateSpcPayload(`${p}\r\n`)).toContain("payload must not end with a line break");
  });
});

describe("references", () => {
  it("QRR mod-10 recursive: SIX sample and stability of already-issued references", () => {
    expect(qrrCheckDigit("21000000000313947143000901")).toBe("7");
    expect(isValidQrr("210000000003139471430009017")).toBe(true);
    expect(isValidQrr("210000000003139471430009018")).toBe(false);
    // The format of a reference generated at issue (audit PAY-02) is unchanged and still valid.
    expect(isValidQrr("000000000000000021202602280")).toBe(true);
  });
  it("SCOR ISO 11649 and the RF fallback stay stable for issued invoice numbers", () => {
    expect(scorReference("539007547034")).toBe("RF18539007547034");
    expect(isValidScor("RF18 5390 0754 7034")).toBe(true);
    expect(isValidScor("RF19539007547034")).toBe(false);
    expect(scorFallbackReference("DL-2026-0231")).toBe(scorReference("DL20260231"));
    expect(formatSlipReference("SCOR", "RF18539007547034")).toBe("RF18 5390 0754 7034");
  });
  it("QR-IBAN gets QRR, a normal IBAN gets SCOR or NON", () => {
    expect(L(buildQrBill({ settings: assoc, amount: 1, currency: "CHF", reference: REF_QRR }).payload)[27]).toBe("QRR");
    const s = L(buildQrBill({ settings: sarl, amount: 1, currency: "CHF", reference: REF_QRR, invoiceNumber: "CAMP-2026-0001" }).payload);
    expect(s[3]).toBe(NORMAL_IBAN);
    expect(s[27]).toBe("SCOR");
    expect(s[28]).toBe(scorFallbackReference("CAMP-2026-0001"));
    expect(L(buildQrBill({ settings: sarl, amount: 1, currency: "CHF", reference: "" }).payload).slice(27, 29)).toEqual(["NON", ""]);
  });
  it("wrong combinations are refused with a translated error code", () => {
    const onlyQr = applyBillingEntity(club, { ...association, iban: null });
    const cases: [QrBillErrorCode, () => unknown][] = [
      ["scorNeedsIban", () => buildQrBill({ settings: onlyQr, amount: 1, currency: "CHF", reference: scorReference("ABC") })],
      ["scorNeedsIban", () => buildQrBill({ settings: onlyQr, amount: 1, currency: "CHF", reference: "" })],
      ["accountCountry", () => buildQrBill({ settings: { ...sarl, iban: "DE89370400440532013000" }, amount: 1, currency: "EUR", reference: "" })],
      ["noAccount", () => buildQrBill({ settings: { ...sarl, iban: "" }, amount: 1, currency: "CHF", reference: "" })],
      ["creditorAddress", () => buildQrBill({ settings: { ...sarl, creditorCity: "" }, amount: 1, currency: "CHF", reference: "" })],
      ["currency", () => buildQrBill({ settings: sarl, amount: 1, currency: "USD", reference: "" })],
      ["amount", () => buildQrBill({ settings: sarl, amount: 0, currency: "CHF", reference: "" })],
    ];
    for (const [code, run] of cases) {
      let err: unknown;
      try { run(); } catch (e) { err = e; }
      expect(err, code).toBeInstanceOf(QrBillError);
      expect((err as QrBillError).code).toBe(code);
    }
    expect(qrBillProblem({ settings: onlyQr, currency: "CHF", reference: "" })).toBe("scorNeedsIban");
    expect(qrBillProblem({ settings: assoc, currency: "CHF", reference: REF_QRR })).toBeNull();
  });
  it("every error has a message in all five catalogs", () => {
    const codes: QrBillErrorCode[] = ["noAccount", "accountCountry", "scorNeedsIban", "creditorAddress", "currency", "amount", "invalidPayload"];
    for (const cat of [en, fr, de, it_, es]) {
      const errors = (cat as { pdf: { qrBill: { errors: Record<string, string> } } }).pdf.qrBill.errors;
      expect(errors.title).toBeTruthy();
      for (const c of codes) expect(errors[qrBillErrorKey(c).split(".").pop()!], c).toBeTruthy();
    }
  });
});

describe("addresses (structured, v2.4)", () => {
  it("keeps umlauts and accents, strips characters outside the Swiss Latin set", () => {
    expect(qrSafeText("Zürich Genève Neuchâtel Ærøskøbing")).toBe("Zürich Genève Neuchâtel Ærøskøbing");
    expect(qrSafeText("Familie 🏀 Müller")).toBe("Familie Müller");
    expect(qrSafeText("李 Dupont")).toBe(" Dupont");
    expect(qrSafeText("Ș ș Ț ț €")).toBe("Ș ș Ț ț €");
    expect(qrSafeText("Nguyễn")).toBe("Nguyen");
    expect(qrSafeText("Line\r\nbreak\ttab")).toBe("Line break tab");
    const a = structuredAddress({ name: "Famille Müller-Šťastná 🏀", street: "Rue de l'Église 7b", zip: "1003", city: "Lausanne", country: "ch" });
    expect(a).toEqual({ name: "Famille Müller-Šťastná", street: "Rue de l'Église", building: "7b", zip: "1003", city: "Lausanne", country: "CH" });
  });
  it("splits a one-line street only when the house number is clear", () => {
    expect(splitStreetLine("Bahnhofstrasse 10")).toEqual({ street: "Bahnhofstrasse", building: "10" });
    expect(splitStreetLine("12, avenue de la Gare")).toEqual({ street: "avenue de la Gare", building: "12" });
    expect(splitStreetLine("Via Nassa 3A")).toEqual({ street: "Via Nassa", building: "3A" });
    expect(splitStreetLine("Avenue du 1er-Mars 12-14")).toEqual({ street: "Avenue du 1er-Mars", building: "12-14" });
    expect(splitStreetLine("Route 66 12")).toEqual({ street: "Route 66 12", building: "" }); // ambiguous: left as entered
    expect(splitStreetLine("Case postale 123")).toEqual({ street: "Case postale 123", building: "" });
    expect(splitStreetLine("Chemin des Vignes")).toEqual({ street: "Chemin des Vignes", building: "" });
    expect(splitStreetLine("Rue X", "4")).toEqual({ street: "Rue X", building: "4" });
  });
  it("incomplete or too-long debtor addresses are omitted, never cut or completed", () => {
    const ok = { name: "P", street: "Rue", building: "1", zip: "1003", city: "Lausanne", country: "CH" };
    expect(structuredAddress(ok)).not.toBeNull();
    expect(structuredAddress({ ...ok, street: "" })).not.toBeNull(); // street is optional in S
    for (const bad of [
      { ...ok, name: "" }, { ...ok, zip: "" }, { ...ok, city: "" }, { ...ok, country: "" }, { ...ok, country: "CHE" },
      { ...ok, name: "x".repeat(71) }, { ...ok, street: "x".repeat(71) }, { ...ok, building: "x".repeat(17) },
      { ...ok, zip: "x".repeat(17) }, { ...ok, city: "x".repeat(36) },
    ]) expect(structuredAddress(bad), JSON.stringify(bad).slice(0, 60)).toBeNull();
    // At the limit is fine.
    expect(structuredAddress({ ...ok, name: "x".repeat(70), street: "y".repeat(70), building: "z".repeat(16), zip: "1".repeat(16), city: "c".repeat(35) })).not.toBeNull();
    // Family without a country on record: no debtor block, the blank box is printed instead.
    const qb = buildQrBill({ settings: sarl, amount: 5, currency: "CHF", reference: "", debtorName: "Synthetic Family", debtorAddress: { street: "Rue 1", zip: "1003", city: "Lausanne" } });
    expect(L(qb.payload).slice(20, 27)).toEqual(["", "", "", "", "", "", ""]);
    expect(qb.debtorLines).toEqual([]);
  });
  it("creditor = the invoice's billing entity (Sàrl vs association), country never defaulted in code", () => {
    expect(L(buildQrBill({ settings: sarl, amount: 1, currency: "CHF", reference: "" }).payload)[5]).toBe("Synthetic Academy Sàrl");
    expect(L(buildQrBill({ settings: assoc, amount: 1, currency: "CHF", reference: REF_QRR }).payload)[5]).toBe("Synthetic Basketball Club");
    const noCountry = applyBillingEntity(club, { ...academy, country: null });
    expect(noCountry.creditorCountry).toBe("");
    expect(qrBillProblem({ settings: noCountry, currency: "CHF", reference: "" })).toBe("creditorAddress");
    // A foreign debtor shows its country code before the postcode.
    const fr_ = buildQrBill({ settings: sarl, amount: 1, currency: "EUR", reference: "", debtorName: "Payeur", debtorAddress: { street: "Rue A 2", zip: "74100", city: "Annemasse", country: "FR" } });
    expect(fr_.debtorLines[2]).toBe("FR-74100 Annemasse");
  });
  it("amount display: space as thousands separator, two decimals", () => {
    expect(formatQrAmount(1490)).toBe("1 490.00");
    expect(formatQrAmount(999_999_999.99)).toBe("999 999 999.99");
    expect(formatQrAmount(0.5)).toBe("0.50");
  });
});

// ---------------------------------------------------------------------------
// Layout, read back from the PDF content stream.
// ---------------------------------------------------------------------------
type TextRun = { text: string; x: number; y: number; size: number; bold: boolean };

async function readPdf(bytes: Uint8Array) {
  const doc = await PDFDocument.load(bytes);
  const pages = doc.getPages().map((page) => {
    const c = page.node.lookup(PDFName.of("Contents"));
    const streams = c instanceof PDFArray ? c.asArray().map((r) => doc.context.lookup(r)) : [c];
    let ops = "";
    for (const s of streams) ops += new TextDecoder("latin1").decode(decodePDFRawStream(s as PDFRawStream).decode()) + "\n";
    const runs: TextRun[] = [];
    const re = /\/(\S+) ([\d.]+) Tf[\s\S]*?([-\d.e]+) ([-\d.e]+) ([-\d.e]+) ([-\d.e]+) ([-\d.e]+) ([-\d.e]+) Tm\s*<([0-9A-Fa-f]*)> Tj/g;
    for (const m of ops.matchAll(re)) {
      const text = (m[9].match(/../g) ?? []).map((h) => String.fromCharCode(parseInt(h, 16))).join("");
      runs.push({ text, x: Number(m[7]), y: Number(m[8]), size: Number(m[2]), bold: m[1].includes("Bold") });
    }
    return { size: page.getSize(), runs, ops };
  });
  return pages;
}
const mmToPt = (v: number) => (v * 72) / 25.4;
const ptToMm = (v: number) => (v * 25.4) / 72;
/** mm below the slip top (the slip is the bottom 105 mm). */
const fromSlipTop = (y: number) => QR_SLIP.height - ptToMm(y);

function invoice(over: Partial<InvoicePdfData> = {}): InvoicePdfData {
  return {
    number: "SYN-2026-0001", issuedAt: "2026-12-01", dueDate: "2026-12-15", status: "sent", familyName: "Synthetic Family",
    contactName: "Synthetic Parent", contactEmail: "parent@example.test",
    items: [{ description: "Synthetic camp week", quantity: 1, unitPrice: 1490, amount: 1490 }],
    total: 1490, paid: 0, balance: 1490, club: { name: "Synthetic Basketball Club", city: "Lausanne", country: "CH" }, currency: "CHF",
    ...over,
  };
}

const EVIDENCE = process.env.QRBILL_EVIDENCE_DIR;
function evidence(name: string, bytes: Uint8Array, payload: string) {
  if (!EVIDENCE) return;
  mkdirSync(EVIDENCE, { recursive: true });
  writeFileSync(path.join(EVIDENCE, `${name}.pdf`), bytes);
  writeFileSync(path.join(EVIDENCE, `${name}.payload.txt`), payload);
}

describe("QR-bill slip layout (read back from the PDF)", () => {
  it("A4 page, receipt and payment part at the SIX positions, sizes and wording (de)", async () => {
    const qb = buildQrBill({ settings: assoc, amount: 1490, currency: "CHF", reference: REF_QRR, invoiceNumber: "SYN-2026-0001", debtorName: "Synthetic Parent", debtorAddress: debtor, message: "SYN-2026-0001" });
    const { t, f } = getStandaloneI18n({ locale: "de", currency: "CHF" });
    const bytes = await buildInvoicePdf(invoice({ qrBill: qrBillSection(qb), i18n: { t, f } }));
    evidence("qrbill-de-qrr-debtor", bytes, qb.payload);
    const [page] = await readPdf(bytes);
    expect(page.size.width).toBeCloseTo(595.28, 1);
    expect(page.size.height).toBeCloseTo(841.89, 1);
    const find = (text: string, side: "receipt" | "payment") => page.runs.filter((r) => r.text === text && (side === "receipt" ? r.x < mmToPt(62) : r.x >= mmToPt(62)));
    const one = (text: string, side: "receipt" | "payment") => { const r = find(text, side); expect(r, `${text} on ${side}`).toHaveLength(1); return r[0]; };

    // Titles: 11 pt bold, 5 mm margins, in the 7 mm title band.
    const rt = one("Empfangsschein", "receipt"), pt = one("Zahlteil", "payment");
    for (const r of [rt, pt]) { expect(r.size).toBe(11); expect(r.bold).toBe(true); expect(fromSlipTop(r.y)).toBeGreaterThan(5); expect(fromSlipTop(r.y)).toBeLessThan(12); }
    expect(ptToMm(rt.x)).toBeCloseTo(5, 1);
    expect(ptToMm(pt.x)).toBeCloseTo(67, 1);

    // Receipt: headings 6 pt bold, values 8 pt; information band 12-68 mm.
    for (const h of ["Konto / Zahlbar an", "Referenz", "Zahlbar durch"]) {
      const r = one(h, "receipt"); expect(r.size).toBe(6); expect(r.bold).toBe(true);
      expect(fromSlipTop(r.y)).toBeGreaterThan(12); expect(fromSlipTop(r.y)).toBeLessThan(68);
    }
    const ribanv = one(qb.iban, "receipt"); expect(ribanv.size).toBe(8);
    expect(qb.iban).toMatch(/^CH\d{2} \d{4} \d{4} \d{4} \d{4} \d$/);
    // Receipt amount band 68-82 mm, acceptance point 82-100 mm right-aligned.
    for (const h of ["Währung", "Betrag"]) { const r = one(h, "receipt"); expect(r.size).toBe(6); expect(fromSlipTop(r.y)).toBeGreaterThan(68); expect(fromSlipTop(r.y)).toBeLessThan(82); }
    const ra = one("1 490.00", "receipt"); expect(ra.size).toBe(8); expect(fromSlipTop(ra.y)).toBeLessThan(82);
    const ap = one("Annahmestelle", "receipt"); expect(fromSlipTop(ap.y)).toBeGreaterThan(82); expect(fromSlipTop(ap.y)).toBeLessThan(100);
    expect(find("Zusätzliche Informationen", "receipt")).toHaveLength(0); // never on the receipt

    // Payment part: information section at 56 mm from the payment part edge, headings 8 pt, values 10 pt.
    for (const h of ["Konto / Zahlbar an", "Referenz", "Zusätzliche Informationen", "Zahlbar durch"]) {
      const r = one(h, "payment"); expect(r.size).toBe(8); expect(r.bold).toBe(true);
      expect(ptToMm(r.x)).toBeCloseTo(62 + 56, 1);
      expect(fromSlipTop(r.y)).toBeGreaterThan(5); expect(fromSlipTop(r.y)).toBeLessThan(95);
    }
    const headings = ["Konto / Zahlbar an", "Referenz", "Zusätzliche Informationen", "Zahlbar durch"].map((h) => one(h, "payment").y);
    expect([...headings].sort((a, b) => b - a)).toEqual(headings); // SIX order, top to bottom
    expect(one(qb.iban, "payment").size).toBe(10);
    expect(one(qb.reference, "payment").size).toBe(10);
    expect(one("Rue Fictive 5", "payment").size).toBe(10);
    // Amount section 68-90 mm under the QR code.
    for (const h of ["Währung", "Betrag"]) { const r = one(h, "payment"); expect(r.size).toBe(8); expect(fromSlipTop(r.y)).toBeGreaterThan(68); expect(fromSlipTop(r.y)).toBeLessThan(90); }
    const pa = one("1 490.00", "payment"); expect(pa.size).toBe(10);
    expect(one("CHF", "payment").size).toBe(10);

    // Every slip text sits inside the bottom 105 mm; the instruction above the line.
    const slipRuns = page.runs.filter((r) => r.y < mmToPt(105));
    expect(slipRuns.length).toBeGreaterThan(20);
    const sep = page.runs.find((r) => r.text === "Vor der Einzahlung abzutrennen");
    expect(sep && sep.y).toBeGreaterThan(mmToPt(105));
    // Dashed separation lines at 105 mm (horizontal) and 62 mm (vertical).
    expect(page.ops).toMatch(/\[2 2\] 0 d/);
    // QR code: 46 mm path scaled from the module grid, origin 67 mm / 17 mm from the slip top.
    const n = QRCode.create(qb.payload, { errorCorrectionLevel: "M" }).modules.size;
    const scale = mmToPt(46) / n;
    const origin = [...page.ops.matchAll(/1 0 0 1 ([\d.]+) ([\d.]+) cm\n(?:1 0 0 1 0 0 cm\n)*([\d.]+) 0 0 -([\d.]+) 0 0 cm/g)];
    expect(origin).toHaveLength(1);
    const [, ox, oy, sx] = origin[0].map(Number);
    expect(ptToMm(ox)).toBeCloseTo(67, 3);
    expect(fromSlipTop(oy)).toBeCloseTo(17, 3);
    expect(sx * n).toBeCloseTo(mmToPt(46), 3);
    expect(sx).toBeCloseTo(scale, 6);
  });

  it("no debtor and no amount: corner-mark boxes, English wording for Spanish", async () => {
    const qb = buildQrBill({ settings: sarl, amount: null, currency: "CHF", reference: scorReference("SYN20260002"), invoiceNumber: "SYN-2026-0002", message: "SYN-2026-0002" });
    expect(qb.debtorLines).toEqual([]);
    const { t, f } = getStandaloneI18n({ locale: "es", currency: "CHF" });
    const bytes = await buildInvoicePdf(invoice({ number: "SYN-2026-0002", qrBill: qrBillSection(qb), i18n: { t, f } }));
    evidence("qrbill-es-scor-blank", bytes, qb.payload);
    const [page] = await readPdf(bytes);
    const texts = page.runs.map((r) => r.text);
    for (const h of ["Receipt", "Payment part", "Account / Payable to", "Reference", "Additional information", "Payable by (name/address)", "Currency", "Amount", "Acceptance point"]) {
      expect(texts, h).toContain(h);
    }
    expect(texts).not.toContain("Recibo");
    expect(texts).toContain("RF" + qb.reference.slice(2)); // SCOR in blocks of 4
    expect(qb.reference).toMatch(/^RF\d{2}( [0-9A-Z]{1,4})+$/);
    expect(texts.some((x) => /\d \d{3}\.\d{2}|\d+\.\d{2}/.test(x) && x !== "1 490.00" && !x.includes("CHF"))).toBe(false);
    // Corner marks: 4 corners x 2 strokes each for 4 boxes (2 debtor + 2 amount) at 0.75 pt.
    expect((page.ops.match(/0\.75 w/g) ?? []).length).toBeGreaterThanOrEqual(32);
  });

  it("English and French wording, slip on its own page when the invoice body is long", async () => {
    const qb = buildQrBill({ settings: sarl, amount: 12345.6, currency: "EUR", reference: "", invoiceNumber: "SYN-2026-0003", message: "SYN-2026-0003" });
    const items = Array.from({ length: 22 }, (_, i) => ({ description: `Synthetic item ${i + 1}`, quantity: 1, unitPrice: 561.16, amount: 561.16 }));
    const { t, f } = getStandaloneI18n({ locale: "fr", currency: "EUR" });
    const bytes = await buildInvoicePdf(invoice({ number: "SYN-2026-0003", items, currency: "EUR", qrBill: qrBillSection(qb), i18n: { t, f } }));
    evidence("qrbill-fr-non-ownpage", bytes, qb.payload);
    const pages = await readPdf(bytes);
    expect(pages).toHaveLength(2);
    const texts = pages[1].runs.map((r) => r.text);
    for (const h of ["Récépissé", "Section paiement", "Compte / Payable à", "Payable par (nom/adresse)", "Monnaie", "Montant", "Point de dépôt", "12 345.60"]) {
      expect(texts, h).toContain(h);
    }
    expect(texts).not.toContain("Référence"); // NON: no reference block
  });
});
