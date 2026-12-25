import { PDFDocument, StandardFonts, rgb, type PDFFont, type PDFPage } from "pdf-lib";
import QRCode from "qrcode";
import { PLATFORM_NAME } from "@/lib/brand";
import { getStandaloneI18n } from "@/lib/i18n/messages";
import type { Translator } from "@/lib/i18n/translator";
import type { Formatter } from "@/lib/format";
import { formatQrAmount, type QrBill } from "@/lib/swiss-payments";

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
  /** Empty: the "Payable by (name/address)" corner-mark box is drawn instead. */
  debtorLines: string[];
  /** Null: blank amount, corner-mark box. */
  amount: number | null;
  currency: string;
};

/** Slip section of a built QR-bill (swiss-payments buildQrBill): the print shows exactly what the QR code carries. */
export function qrBillSection(qb: QrBill): QrBillSection {
  return {
    payload: qb.payload, iban: qb.iban, reference: qb.reference, additionalInfo: qb.message || null,
    creditorLines: qb.creditorLines, debtorLines: qb.debtorLines, amount: qb.amount, currency: qb.currency,
  };
}

/** Languages whose QR-bill wording SIX defines; any other invoice language prints the English headings. */
const SIX_LANGUAGES = new Set(["de", "fr", "it", "en"]);

/**
 * SIX QR-bill slip geometry (IG QR-bill v2.3, ch. 3.4-3.7), in mm from the
 * slip's top-left corner. The slip is 210 x 105 mm at the bottom of an A4
 * page: receipt 62 mm wide, payment part 148 mm wide.
 */
export const QR_SLIP = {
  height: 105, receiptWidth: 62, margin: 5,
  receipt: { title: 5, info: 12, amount: 68, acceptance: 82, heading: 6, value: 8, leading: 9, amountX: 17, amountBox: { x: 27, w: 30, h: 10 }, debtorBox: { w: 52, h: 20 } },
  payment: { title: 5, qrTop: 17, qrSize: 46, cross: 7, amount: 68, infoX: 56, info: 5, heading: 8, value: 10, leading: 11, amountX: 22, amountBox: { x: 16, w: 40, h: 15 }, debtorBox: { w: 65, h: 25 } },
  titleSize: 11,
} as const;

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

  // ----- Swiss QR-bill (SIX IG QR-bill v2.3: receipt 62 mm | payment part 148 mm, A6 height 105 mm) -----
  // At the bottom of the page, or of a page of its own when the invoice body
  // reaches into the slip area.
  if (d.qrBill) await drawQrSlip(pdf, slipOnOwnPage ? pdf.addPage([595.28, 841.89]) : page, d.qrBill, t, { font, bold, charset });

  return pdf.save();
}

/**
 * Scissors symbol (vector, so every viewer shows it) centred on (cx, cy),
 * blades along the cut line; `angle` 0 = pointing right, -90 = pointing down.
 */
function scissors(page: PDFPage, cx: number, cy: number, angle: 0 | -90) {
  const s = mm(5), BLACK = rgb(0, 0, 0);
  const P = (x: number, y: number) => (angle === 0 ? { x: cx + x * s, y: cy + y * s } : { x: cx + y * s, y: cy - x * s });
  page.drawRectangle({ x: cx - s * 0.55, y: cy - s * 0.55, width: s * 1.1, height: s * 1.1, color: rgb(1, 1, 1) });
  for (const sign of [1, -1]) {
    const h = P(-0.32, 0.24 * sign);
    page.drawCircle({ x: h.x, y: h.y, size: s * 0.14, borderColor: BLACK, borderWidth: 0.8 });
    page.drawLine({ start: P(-0.2, 0.15 * sign), end: P(0.5, -0.14 * sign), thickness: 0.9, color: BLACK });
  }
}

/** Draws the SIX payment part + receipt on the bottom 105 mm of `slip`. */
async function drawQrSlip(
  pdf: PDFDocument, slip: PDFPage, q: QrBillSection, pageT: Translator,
  fonts: { font: PDFFont; bold: PDFFont; charset: ReadonlySet<number> },
): Promise<void> {
  const { font, bold, charset } = fonts;
  // SIX defines the wording in de / fr / it / en; other languages use English.
  const t = SIX_LANGUAGES.has(pageT.locale.slice(0, 2)) ? pageT : defaultI18n().t;
  const G = QR_SLIP, R = G.receipt, P = G.payment;
  const W = slip.getSize().width;
  const BLACK = rgb(0, 0, 0), WHITE = rgb(1, 1, 1);
  /** y (PDF points, from the page bottom) of a line `v` mm below the slip top. */
  const Y = (v: number) => mm(G.height - v);
  const put = (s: string, x: number, yy: number, f: PDFFont, size: number) =>
    slip.drawText(toWinAnsi(s, charset), { x, y: yy, size, font: f, color: BLACK });
  const fit = (s: string, f: PDFFont, size: number, w: number) => {
    let out = toWinAnsi(s, charset);
    while (out.length > 1 && f.widthOfTextAtSize(out, size) > w) out = out.slice(0, -1);
    return out;
  };
  /** Blank field with corner marks (0.75 pt, 3 mm arms). */
  const corners = (x: number, yTop: number, w: number, h: number) => {
    const c = mm(3), th = 0.75;
    const L = (x1: number, y1: number, x2: number, y2: number) => slip.drawLine({ start: { x: x1, y: y1 }, end: { x: x2, y: y2 }, thickness: th, color: BLACK });
    const yB = yTop - h;
    L(x, yTop, x + c, yTop); L(x, yTop, x, yTop - c);
    L(x + w - c, yTop, x + w, yTop); L(x + w, yTop, x + w, yTop - c);
    L(x, yB, x + c, yB); L(x, yB, x, yB + c);
    L(x + w - c, yB, x + w, yB); L(x + w, yB, x + w, yB + c);
  };

  // Separation lines with scissors (PDF delivery) and the instruction above.
  const top = Y(0), RW = mm(G.receiptWidth);
  slip.drawLine({ start: { x: 0, y: top }, end: { x: W, y: top }, thickness: 0.5, color: BLACK, dashArray: [2, 2] });
  slip.drawLine({ start: { x: RW, y: 0 }, end: { x: RW, y: top }, thickness: 0.5, color: BLACK, dashArray: [2, 2] });
  scissors(slip, mm(G.margin + 3), top, 0);
  scissors(slip, RW, top - mm(G.margin + 3), -90);
  const sep = toWinAnsi(t("pdf.qrBill.separate"), charset);
  slip.drawText(sep, { x: (W - font.widthOfTextAtSize(sep, 7)) / 2, y: top + 3, size: 7, font, color: BLACK });

  // --- Receipt: title 11 pt, headings 6 pt bold, values 8 pt, 9 pt leading ---
  {
    const x = mm(G.margin), w = mm(G.receiptWidth - 2 * G.margin);
    put(t("pdf.qrBill.receipt"), x, Y(R.title) - G.titleSize, bold, G.titleSize);
    let yy = Y(R.info) - R.heading;
    const block = (label: string, lines: string[]) => {
      put(label, x, yy, bold, R.heading); yy -= R.leading;
      for (const ln of lines.filter(Boolean)) { put(fit(ln, font, R.value, w), x, yy, font, R.value); yy -= R.leading; }
      yy -= R.leading;
    };
    block(t("pdf.qrBill.account"), [q.iban, ...q.creditorLines]);
    if (q.reference) block(t("pdf.qrBill.reference"), [q.reference]);
    if (q.debtorLines.length) block(t("pdf.qrBill.payableBy"), q.debtorLines);
    else { put(t("pdf.qrBill.payableByBlank"), x, yy, bold, R.heading); corners(x, yy - 2, mm(R.debtorBox.w), mm(R.debtorBox.h)); }
    const ay = Y(R.amount) - R.heading;
    put(t("pdf.qrBill.currency"), x, ay, bold, R.heading);
    put(t("pdf.qrBill.amount"), mm(R.amountX), ay, bold, R.heading);
    put(q.currency, x, ay - R.leading - 2, font, R.value);
    if (q.amount !== null) put(formatQrAmount(q.amount), mm(R.amountX), ay - R.leading - 2, font, R.value);
    else corners(mm(R.amountBox.x), ay - 1, mm(R.amountBox.w), mm(R.amountBox.h));
    const ap = t("pdf.qrBill.acceptancePoint");
    put(ap, RW - mm(G.margin) - bold.widthOfTextAtSize(toWinAnsi(ap, charset), R.heading), Y(R.acceptance) - R.heading, bold, R.heading);
  }

  // --- Payment part: title 11 pt, headings 8 pt bold, values 10 pt, 11 pt leading ---
  {
    const x = RW + mm(G.margin);
    put(t("pdf.qrBill.paymentPart"), x, Y(P.title) - G.titleSize, bold, G.titleSize);
    // Swiss QR Code 46 x 46 mm (error correction M, no quiet zone inside), drawn as one vector path.
    const qr = QRCode.create(q.payload, { errorCorrectionLevel: "M" });
    const n = qr.modules.size, qs = mm(P.qrSize), cell = qs / n;
    const qx = x, qyTop = Y(P.qrTop), qy = qyTop - qs;
    let path = "";
    for (let r = 0; r < n; r++) {
      for (let c = 0; c < n; ) {
        if (!qr.modules.get(r, c)) { c++; continue; }
        const c0 = c;
        while (c < n && qr.modules.get(r, c)) c++;
        path += `M${c0} ${r}h${c - c0}v1h${c0 - c}z`;
      }
    }
    slip.drawSvgPath(path, { x: qx, y: qyTop, scale: cell, color: BLACK });
    // Swiss cross 7 x 7 mm in the centre (white rim, black square, white cross).
    const cx = qx + qs / 2, cy = qy + qs / 2;
    const outer = mm(P.cross), inner = mm(P.cross - 1), arm = mm(3.9), bar = mm(1.17);
    slip.drawRectangle({ x: cx - outer / 2, y: cy - outer / 2, width: outer, height: outer, color: WHITE });
    slip.drawRectangle({ x: cx - inner / 2, y: cy - inner / 2, width: inner, height: inner, color: BLACK });
    slip.drawRectangle({ x: cx - arm / 2, y: cy - bar / 2, width: arm, height: bar, color: WHITE });
    slip.drawRectangle({ x: cx - bar / 2, y: cy - arm / 2, width: bar, height: arm, color: WHITE });

    // Amount section under the QR code.
    const ax = RW + mm(P.amountX);
    const ay = Y(P.amount) - P.heading;
    put(t("pdf.qrBill.currency"), x, ay, bold, P.heading);
    put(t("pdf.qrBill.amount"), ax, ay, bold, P.heading);
    put(q.currency, x, ay - P.leading - 2, font, P.value);
    if (q.amount !== null) put(formatQrAmount(q.amount), ax, ay - P.leading - 2, font, P.value);
    else corners(RW + mm(P.amountBox.x), ay - 4, mm(P.amountBox.w), mm(P.amountBox.h));

    // Information section to the right of the QR code.
    const ix = RW + mm(P.infoX), iw = W - ix - mm(G.margin);
    let yy = Y(P.info) - P.heading;
    const block = (label: string, lines: string[]) => {
      put(label, ix, yy, bold, P.heading); yy -= P.leading;
      for (const ln of lines.filter(Boolean)) { put(fit(ln, font, P.value, iw), ix, yy, font, P.value); yy -= P.leading; }
      yy -= P.leading;
    };
    block(t("pdf.qrBill.account"), [q.iban, ...q.creditorLines]);
    if (q.reference) block(t("pdf.qrBill.reference"), [q.reference]);
    if (q.additionalInfo) block(t("pdf.qrBill.additionalInfo"), [q.additionalInfo]);
    if (q.debtorLines.length) block(t("pdf.qrBill.payableBy"), q.debtorLines);
    else { put(t("pdf.qrBill.payableByBlank"), ix, yy, bold, P.heading); corners(ix, yy - 3, mm(P.debtorBox.w), mm(P.debtorBox.h)); }
  }
}
