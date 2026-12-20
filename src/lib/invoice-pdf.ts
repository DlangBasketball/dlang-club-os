import { PDFDocument, StandardFonts, rgb, type PDFFont, type PDFPage } from "pdf-lib";
import QRCode from "qrcode";
import { PLATFORM_NAME } from "@/lib/brand";
import { getStandaloneI18n } from "@/lib/i18n/messages";
import type { Translator } from "@/lib/i18n/translator";
import type { Formatter } from "@/lib/format";

/** Translator + formatter of the document's reader; default English (CH formats). */
export type PdfI18n = { t: Translator; f: Formatter };

function defaultI18n(currency?: string): PdfI18n {
  const { t, f } = getStandaloneI18n({ locale: "en", currency: currency ?? null });
  return { t, f };
}

export type QrBillSection = {
  payload: string; // Swiss Payment Code (SPC) string
  iban: string; // grouped in blocks of 4 for display
  reference: string; // formatted for display (empty: no reference)
  /** Unstructured message (e.g. the invoice number), shown as "Additional information". */
  additionalInfo?: string | null;
  creditorLines: string[];
  debtorLines: string[];
  amount: number;
  currency: string;
};

export type InvoicePdfData = {
  number: string;
  issuedAt: string;
  dueDate: string | null;
  status: string;
  familyName: string;
  contactName: string | null;
  contactEmail: string | null;
  items: { description: string; quantity: number; unitPrice: number; amount: number }[];
  total: number;
  /** Active credit / debit notes, write-offs, cancellations: label + signed amount. */
  adjustments?: { label: string; amount: number }[];
  paid: number;
  balance: number;
  qrBill?: QrBillSection | null;
  /** Issuing club (tenant) identity and the invoice currency. */
  club: { name: string; city?: string | null; country?: string | null };
  currency: string;
  /** Tenant brand colour (#RRGGBB); default: platform red. */
  brandColor?: string | null;
  /** White-label platform name printed under the club name. */
  platformName?: string | null;
  /** Footer line on how to pay, built from the club's enabled methods (paymentFooterText). */
  paymentNote?: string | null;
  /** Revenue category label (translated, or the programme series such as "EYBL") and what the invoice is for. */
  categoryLabel?: string | null;
  sourceLabel?: string | null;
  /** Instalment slip: translated line such as "Instalment 2 of 4 · due 1 May 2027 · CHF 250.00". */
  instalmentNote?: string | null;
  /** Reader's language and the club's formats (labels, dates, money). Default: English. */
  i18n?: PdfI18n | null;
};

const DEFAULT_BRAND = rgb(0.855, 0.149, 0.153); // #DA2627

function hexToRgb(hex: string | null | undefined) {
  const m = /^#?([0-9a-f]{6}|[0-9a-f]{3})$/i.exec(hex ?? "");
  if (!m) return DEFAULT_BRAND;
  const h = m[1].length === 3 ? m[1].split("").map((c) => c + c).join("") : m[1];
  const n = parseInt(h, 16);
  return rgb(((n >> 16) & 255) / 255, ((n >> 8) & 255) / 255, (n & 255) / 255);
}

/** Letters the standard fonts lack, mapped to their closest Latin-1 form. */
const FOLD: Record<string, string> = {
  "Ł": "L", "ł": "l", "Đ": "D", "đ": "d", "Ħ": "H", "ħ": "h", "ı": "i", "Ŀ": "L", "ŀ": "l",
  "Ŧ": "T", "ŧ": "t", "ĸ": "k", "Ŋ": "N", "ŋ": "n", "Ə": "E", "ə": "e", "ẞ": "SS",
  "\u2018": "'", "\u2019": "'", "\u201C": '"', "\u201D": '"', "\u2013": "-", "\u2014": "-", "\u00A0": " ", "\u202F": " ",
};

/**
 * Make text drawable with a WinAnsi standard font: keeps every character the
 * font can encode, folds the rest to their base letter (Č -> C, ő -> o,
 * Ł -> L, Nguyễn -> Nguyen) and replaces anything left with "?". pdf-lib's
 * drawText throws on unencodable characters, which used to 500 the invoice.
 */
export function toWinAnsi(input: string, supported: ReadonlySet<number>): string {
  let out = "";
  for (const ch of input) {
    const cp = ch.codePointAt(0)!;
    if (supported.has(cp)) { out += ch; continue; }
    if (FOLD[ch] !== undefined) { out += FOLD[ch]; continue; }
    const base = ch.normalize("NFD").replace(/[\u0300-\u036f]/g, "");
    out += base && [...base].every((c) => supported.has(c.codePointAt(0)!)) ? base : "?";
  }
  return out;
}

/** "How to pay" footer from the methods the payer can actually use (no TWINT outside CH, etc.). */
export function paymentFooterText(methods: { key: string; label: string; via: "stripe" | "offline" }[], t: Translator = defaultI18n().t): string {
  const online = Array.from(new Set(methods.filter((m) => m.via === "stripe" && m.key !== "manual").map((m) => m.label)));
  const bank = methods.some((m) => m.via === "offline" && (m.key === "bank_transfer" || m.key === "qr_bill"));
  // "Card, TWINT": a list, not a sentence ("and" would need ICU list data per language).
  const list = online.length ? new Intl.ListFormat(t.locale, { style: "short", type: "unit" }).format(online) : "";
  if (online.length && bank) return t("pdf.payment.onlineAndBank", { methods: list });
  if (online.length) return t("pdf.payment.online", { methods: list });
  if (bank) return t("pdf.payment.bank");
  return t("pdf.payment.contact");
}
const INK = rgb(0.1, 0.1, 0.1);
/** Millimetres to PDF points. */
const mm = (n: number) => (n * 72) / 25.4;
const MUTE = rgb(0.45, 0.45, 0.45);
const LINE = rgb(0.85, 0.85, 0.85);

export async function buildInvoicePdf(d: InvoicePdfData): Promise<Uint8Array> {
  const { t, f } = d.i18n ?? defaultI18n(d.currency);
  const chf = (n: number) => f.money(n, d.currency);
  const fmtDate = (s: string | null) => (s ? f.date(s, { style: "medium" }) : "—");
  const upper = (s: string) => s.toLocaleUpperCase(t.locale);
  const place = [d.club.city, d.club.country].filter(Boolean).join(" · ");
  const initial = (d.club.name.trim().match(/[\p{L}\p{N}]/u)?.[0] ?? "C").toUpperCase();
  const pdf = await PDFDocument.create();
  const page = pdf.addPage([595.28, 841.89]); // A4
  const font = await pdf.embedFont(StandardFonts.Helvetica);
  const bold = await pdf.embedFont(StandardFonts.HelveticaBold);
  const charset = new Set(font.getCharacterSet());
  const MAROON = hexToRgb(d.brandColor);
  const platform = d.platformName?.trim() || PLATFORM_NAME;
  const { width, height } = page.getSize();
  const M = 50;
  let y = height - M;

  const text = (p: PDFPage, s: string, x: number, yy: number, f: PDFFont, size: number, color = INK) =>
    p.drawText(toWinAnsi(s, charset), { x, y: yy, size, font: f, color });
  const right = (s: string, xRight: number, yy: number, f: PDFFont, size: number, color = INK) =>
    text(page, s, xRight - f.widthOfTextAtSize(toWinAnsi(s, charset), size), yy, f, size, color);

  // Header
  page.drawRectangle({ x: M, y: y - 6, width: 30, height: 30, color: MAROON });
  text(page, initial, M + 9, y + 1, bold, 20, rgb(1, 1, 1));
  text(page, d.club.name, M + 42, y + 8, bold, 15);
  text(page, place ? `${platform} · ${place}` : platform, M + 42, y - 5, font, 9, MUTE);
  right(upper(t("pdf.invoice.title")), width - M, y + 6, bold, 22, MAROON);
  right(d.number, width - M, y - 10, font, 11, MUTE);
  const catLine = [d.categoryLabel, d.sourceLabel].map((x) => (x ?? "").trim()).filter(Boolean).join(" · ");
  if (catLine) right(catLine.slice(0, 90), width - M, y - 23, font, 9, MUTE);
  y -= 54;
  page.drawLine({ start: { x: M, y }, end: { x: width - M, y }, thickness: 1, color: LINE });
  y -= 28;

  // Bill-to + meta
  text(page, upper(t("pdf.invoice.billTo")), M, y, bold, 9, MUTE);
  text(page, upper(t("pdf.invoice.details")), width / 2 + 20, y, bold, 9, MUTE);
  y -= 16;
  text(page, d.familyName, M, y, bold, 11);
  text(page, t("pdf.invoice.issued"), width / 2 + 20, y, font, 10, MUTE);
  right(fmtDate(d.issuedAt), width - M, y, font, 10);
  y -= 15;
  if (d.contactName) { text(page, d.contactName, M, y, font, 10, MUTE); }
  text(page, t("pdf.invoice.due"), width / 2 + 20, y, font, 10, MUTE);
  right(fmtDate(d.dueDate), width - M, y, font, 10);
  y -= 15;
  if (d.contactEmail) { text(page, d.contactEmail, M, y, font, 10, MUTE); }
  text(page, t("pdf.invoice.status"), width / 2 + 20, y, font, 10, MUTE);
  right(upper(t.dynamic(`status.${d.status}`, undefined, d.status.replace(/_/g, " "))), width - M, y, bold, 10, MAROON);
  y -= 34;

  // Items table header
  page.drawRectangle({ x: M, y: y - 4, width: width - 2 * M, height: 22, color: rgb(0.96, 0.96, 0.96) });
  text(page, upper(t("pdf.invoice.description")), M + 8, y + 3, bold, 9, MUTE);
  right(upper(t("pdf.invoice.qty")), M + 330, y + 3, bold, 9, MUTE);
  right(upper(t("pdf.invoice.unit")), M + 415, y + 3, bold, 9, MUTE);
  right(upper(t("pdf.invoice.amount")), width - M - 8, y + 3, bold, 9, MUTE);
  y -= 26;

  for (const it of d.items) {
    text(page, it.description.slice(0, 60), M + 8, y, font, 10);
    right(f.number(it.quantity), M + 330, y, font, 10);
    right(chf(it.unitPrice), M + 415, y, font, 10);
    right(chf(it.amount), width - M - 8, y, font, 10);
    y -= 20;
    page.drawLine({ start: { x: M, y: y + 6 }, end: { x: width - M, y: y + 6 }, thickness: 0.5, color: LINE });
  }

  // Totals
  y -= 12;
  const totalsX = width - M - 200;
  const totalRow = (label: string, value: string, f = font, color = INK) => {
    text(page, label, totalsX, y, f, 10, color);
    right(value, width - M - 8, y, f, 10, color);
    y -= 18;
  };
  totalRow(t("pdf.invoice.total"), chf(d.total), bold);
  // Adjustment documents keep the issued total intact (ASCII sign: WinAnsi font).
  for (const a of d.adjustments ?? []) totalRow(a.label.slice(0, 34), `${a.amount < 0 ? "-" : "+"} ${chf(Math.abs(a.amount))}`);
  if (d.paid > 0) totalRow(t("pdf.invoice.paid"), `- ${chf(d.paid)}`, font, rgb(0.18, 0.62, 0.33));
  page.drawLine({ start: { x: totalsX, y: y + 8 }, end: { x: width - M, y: y + 8 }, thickness: 1, color: LINE });
  y -= 4;
  text(page, t("pdf.invoice.balanceDue"), totalsX, y, bold, 12, MAROON);
  right(chf(d.balance), width - M - 8, y, bold, 12, MAROON);
  if (d.instalmentNote) {
    y -= 24;
    page.drawRectangle({ x: M, y: y - 6, width: width - 2 * M, height: 22, color: rgb(0.96, 0.96, 0.96) });
    text(page, d.instalmentNote.slice(0, 110), M + 8, y, bold, 10, MAROON);
  }

  // Footer: above the QR-bill slip when there is one on this page.
  const SLIP_H = mm(105);
  const slipOnOwnPage = Boolean(d.qrBill) && y < SLIP_H + 60;
  const footY = d.qrBill && !slipOnOwnPage ? SLIP_H + 24 : M;
  if (d.paymentNote) text(page, d.paymentNote, M, footY + 16, font, 9, MUTE);
  text(page, [d.club.name, place].filter(Boolean).join(" · "), M, footY, font, 9, MUTE);

  // ----- Swiss QR-bill (SIX Swiss Payment Standards, A6 slip 210 x 105 mm) -----
  // Receipt 62 mm | payment part 148 mm at the bottom of the page (or of a
  // page of its own when the invoice body reaches into the slip area).
  if (d.qrBill) {
    const q = d.qrBill;
    const slip = slipOnOwnPage ? pdf.addPage([595.28, 841.89]) : page;
    const BLACK = rgb(0, 0, 0);
    const put = (s: string, x: number, yy: number, f: PDFFont, size: number) =>
      slip.drawText(toWinAnsi(s, charset), { x, y: yy, size, font: f, color: BLACK });
    const fit = (s: string, f: PDFFont, size: number, w: number) => {
      let out = toWinAnsi(s, charset);
      while (out.length > 1 && f.widthOfTextAtSize(out, size) > w) out = out.slice(0, -1);
      return out;
    };
    const RW = mm(62), PX = RW, top = SLIP_H, m5 = mm(5);
    // Separation lines + instruction (PDF delivery: no perforation).
    slip.drawLine({ start: { x: 0, y: top }, end: { x: 595.28, y: top }, thickness: 0.5, color: BLACK, dashArray: [2, 2] });
    slip.drawLine({ start: { x: RW, y: 0 }, end: { x: RW, y: top }, thickness: 0.5, color: BLACK, dashArray: [2, 2] });
    const sep = toWinAnsi(t("pdf.qrBill.separate"), charset);
    slip.drawText(sep, { x: (595.28 - font.widthOfTextAtSize(sep, 7)) / 2, y: top + 3, size: 7, font, color: MUTE });

    // Blank field with corner marks ("Payable by (name/address)" without a debtor).
    const corners = (x: number, yTop: number, w: number, h: number) => {
      const c = mm(3), th = 0.75;
      const L = (x1: number, y1: number, x2: number, y2: number) => slip.drawLine({ start: { x: x1, y: y1 }, end: { x: x2, y: y2 }, thickness: th, color: BLACK });
      const yB = yTop - h;
      L(x, yTop, x + c, yTop); L(x, yTop, x, yTop - c);
      L(x + w - c, yTop, x + w, yTop); L(x + w, yTop, x + w, yTop - c);
      L(x, yB, x + c, yB); L(x, yB, x, yB + c);
      L(x + w - c, yB, x + w, yB); L(x + w, yB, x + w, yB + c);
    };
    const amountText = (n: number) => {
      const [int, dec] = n.toFixed(2).split(".");
      return `${int.replace(/\B(?=(\d{3})+(?!\d))/g, " ")}.${dec}`;
    };

    // --- Receipt (headings 6 pt bold, values 8 pt, 9 pt line spacing) ---
    {
      const x = m5, w = RW - 2 * m5;
      let yy = top - m5 - 11;
      put(t("pdf.qrBill.receipt"), x, yy, bold, 11);
      yy = top - mm(12) - 6;
      const block = (label: string, lines: string[]) => {
        put(label, x, yy, bold, 6); yy -= 9;
        for (const ln of lines.filter(Boolean)) { put(fit(ln, font, 8, w), x, yy, font, 8); yy -= 9; }
        yy -= 9;
      };
      block(t("pdf.qrBill.account"), [q.iban, ...q.creditorLines]);
      if (q.reference) block(t("pdf.qrBill.reference"), [q.reference]);
      if (q.debtorLines.some(Boolean)) block(t("pdf.qrBill.payableBy"), q.debtorLines);
      else { put(t("pdf.qrBill.payableByBlank"), x, yy, bold, 6); corners(x, yy - 4, mm(52), mm(20)); }
      const ay = mm(5) + mm(18) + mm(14) - 6 - mm(1);
      put(t("pdf.qrBill.currency"), x, ay, bold, 6);
      put(t("pdf.qrBill.amount"), x + mm(12), ay, bold, 6);
      put(q.currency, x, ay - 11, font, 8);
      put(amountText(q.amount), x + mm(12), ay - 11, font, 8);
      const ap = t("pdf.qrBill.acceptancePoint");
      put(ap, RW - m5 - bold.widthOfTextAtSize(toWinAnsi(ap, charset), 6), mm(5) + mm(18) - 6 - mm(1), bold, 6);
    }

    // --- Payment part (headings 8 pt bold, values 10 pt, 11 pt line spacing) ---
    {
      const x = PX + m5;
      put(t("pdf.qrBill.paymentPart"), x, top - m5 - 11, bold, 11);
      // QR code 46 x 46 mm (error correction M) with the Swiss cross (7 x 7 mm) in the centre.
      const qrPng = await QRCode.toBuffer(q.payload, { errorCorrectionLevel: "M", margin: 0, width: 600, type: "png" });
      const qrImg = await pdf.embedPng(qrPng);
      const qs = mm(46);
      const qx = x, qy = top - mm(12) - qs;
      slip.drawImage(qrImg, { x: qx, y: qy, width: qs, height: qs });
      const cx = qx + qs / 2, cy = qy + qs / 2;
      const outer = mm(7), inner = mm(6), arm = mm(3.9), bar = mm(1.17);
      slip.drawRectangle({ x: cx - outer / 2, y: cy - outer / 2, width: outer, height: outer, color: rgb(1, 1, 1) });
      slip.drawRectangle({ x: cx - inner / 2, y: cy - inner / 2, width: inner, height: inner, color: BLACK });
      slip.drawRectangle({ x: cx - arm / 2, y: cy - bar / 2, width: arm, height: bar, color: rgb(1, 1, 1) });
      slip.drawRectangle({ x: cx - bar / 2, y: cy - arm / 2, width: bar, height: arm, color: rgb(1, 1, 1) });
      // Amount section under the QR code.
      const ay = mm(5) + mm(22) - 8;
      put(t("pdf.qrBill.currency"), x, ay, bold, 8);
      put(t("pdf.qrBill.amount"), x + mm(14), ay, bold, 8);
      put(q.currency, x, ay - 13, font, 10);
      put(amountText(q.amount), x + mm(14), ay - 13, font, 10);

      // Information section to the right of the QR code.
      const ix = PX + mm(56), iw = 595.28 - ix - m5;
      let yy = top - m5 - 8;
      const block = (label: string, lines: string[]) => {
        put(label, ix, yy, bold, 8); yy -= 11;
        for (const ln of lines.filter(Boolean)) { put(fit(ln, font, 10, iw), ix, yy, font, 10); yy -= 11; }
        yy -= 11;
      };
      block(t("pdf.qrBill.account"), [q.iban, ...q.creditorLines]);
      if (q.reference) block(t("pdf.qrBill.reference"), [q.reference]);
      if (q.additionalInfo) block(t("pdf.qrBill.additionalInfo"), [q.additionalInfo]);
      if (q.debtorLines.some(Boolean)) block(t("pdf.qrBill.payableBy"), q.debtorLines);
      else { put(t("pdf.qrBill.payableByBlank"), ix, yy, bold, 8); corners(ix, yy - 4, mm(65), mm(25)); }
    }
  }

  return pdf.save();
}
