/**
 * Swiss payment helpers — QR reference, creditor reference (SCOR/RF), and the
 * Swiss QR-bill payload (Swiss Payment Code, SPC v0200) embedded in the QR.
 * Spec: SIX "Swiss Implementation Guidelines QR-bill".
 */

const QRR_TABLE = [0, 9, 4, 6, 8, 2, 7, 1, 3, 5];

/** Mod-10 recursive check digit (Swiss ESR / QR reference). */
export function qrrCheckDigit(ref: string): string {
  let carry = 0;
  for (const ch of ref.replace(/\D/g, "")) carry = QRR_TABLE[(carry + Number(ch)) % 10];
  return String((10 - carry) % 10);
}

/** True if a 27-digit QRR reference has a valid check digit. */
export function isValidQrr(ref: string): boolean {
  const digits = ref.replace(/\D/g, "");
  return digits.length === 27 && qrrCheckDigit(digits) === "0";
}

/** Display a QRR reference in blocks of 5 from the right: "21 00000 00003 …". */
export function formatQrReference(ref: string): string {
  const d = ref.replace(/\s/g, "");
  if (!d) return "";
  const groups: string[] = [];
  let rest = d;
  while (rest.length > 5) {
    groups.unshift(rest.slice(-5));
    rest = rest.slice(0, -5);
  }
  groups.unshift(rest);
  return groups.join(" ");
}

/** ISO 11649 creditor reference (RF…) for use with a normal (non-QR) IBAN. */
export function scorReference(raw: string): string {
  const ref = raw.replace(/[^0-9A-Za-z]/g, "").toUpperCase();
  const rearranged = `${ref}RF00`;
  const numeric = rearranged.replace(/[A-Z]/g, (c) => String(c.charCodeAt(0) - 55));
  let rem = 0;
  for (const d of numeric) rem = (rem * 10 + Number(d)) % 97;
  const check = String(98 - rem).padStart(2, "0");
  return `RF${check}${ref}`;
}

export type PaymentSettings = {
  creditorName: string;
  creditorStreet: string;
  creditorBuilding: string;
  creditorZip: string;
  creditorCity: string;
  creditorCountry: string;
  iban: string;
  qrIban: string;
  twintNumber: string;
  referenceType: "QRR" | "SCOR" | "NON";
  referencePrefix: string;
};

/**
 * Issuing entity of an invoice as snapshotted at issue
 * (invoices.billing_entity_snapshot, migration 20250420103500).
 */
export type BillingEntitySnapshot = {
  name?: string | null;
  legal_name?: string | null;
  street?: string | null;
  building_number?: string | null;
  postal_code?: string | null;
  city?: string | null;
  country?: string | null;
  iban?: string | null;
  qr_iban?: string | null;
  vat_number?: string | null;
};

const str = (v: unknown): string => (typeof v === "string" ? v.trim() : "");

/**
 * Creditor settings for one invoice: the issuing entity's name / address and
 * bank account when the invoice has one, else the club's settings unchanged
 * (today's behaviour). Name+address and the account are taken as blocks so a
 * slip never mixes one entity's address with another's IBAN.
 */
export function applyBillingEntity(settings: PaymentSettings, snapshot: unknown): PaymentSettings {
  if (!snapshot || typeof snapshot !== "object") return settings;
  const e = snapshot as BillingEntitySnapshot;
  const out: PaymentSettings = { ...settings };
  const name = str(e.legal_name) || str(e.name);
  if (name) {
    out.creditorName = name;
    out.creditorStreet = str(e.street);
    out.creditorBuilding = str(e.building_number);
    out.creditorZip = str(e.postal_code);
    out.creditorCity = str(e.city);
    out.creditorCountry = (str(e.country) || settings.creditorCountry || "").toUpperCase();
  }
  const iban = str(e.iban);
  const qrIban = str(e.qr_iban);
  if (iban || qrIban) {
    out.iban = iban;
    out.qrIban = qrIban;
  }
  return out;
}

/**
 * Creditor settings a payer may see for one invoice: the issuing entity's
 * snapshot applied over the club's settings (exactly as the PDF does), then
 * every sample / placeholder value removed (PAY-16).
 */
export function resolveInvoicePaymentSettings(club: PaymentSettings, snapshot: unknown): PaymentSettings {
  return sanitizePaymentSettings(applyBillingEntity(club, snapshot), club.creditorName);
}

export type QrBillInput = {
  settings: PaymentSettings;
  /** Open amount; null leaves the amount blank (payer fills it in, SIX corner-mark box). */
  amount: number | null;
  currency: string;
  reference: string; // raw QRR digits or RF reference
  debtorName?: string | null;
  /**
   * Debtor address. SIX v2.4: structured ("S") only, with name, postcode, town
   * and country. When any of these is missing or too long the debtor block
   * stays empty (the slip shows the "Payable by (name/address)" box); no part
   * is ever guessed (no country taken from the creditor).
   */
  debtorAddress?: { street?: string | null; building?: string | null; zip?: string | null; city?: string | null; country?: string | null } | null;
  /** Invoice number: RF reference when a QRR invoice is paid to a normal IBAN (resolveQrBillAccount). */
  invoiceNumber?: string | null;
  message?: string | null;
};

/**
 * Characters a QR-bill may carry (SIX IG QR-bill, extended Latin character set
 * in force since 21 Nov 2025): Basic Latin, Latin-1 Supplement, Latin
 * Extended-A, Ș ș Ț ț and €. Anything else is folded to its base letter
 * (NFD without combining marks) or stripped.
 */
const QR_ALLOWED = /[\u0020-\u007E\u00A0-\u00FF\u0100-\u017F\u0218-\u021B\u20AC]/;
export function qrSafeText(v: string | null | undefined): string {
  let out = "";
  for (const ch of (v ?? "").normalize("NFC").replace(/[\r\n\t]+/g, " ")) {
    if (QR_ALLOWED.test(ch)) { out += ch; continue; }
    const base = ch.normalize("NFD").replace(/[\u0300-\u036f]/g, "");
    if (base && [...base].every((c) => QR_ALLOWED.test(c))) out += base;
  }
  return out.replace(/[ \u00A0]{2,}/g, " ");
}

const cut = (v: string | null | undefined, n: number) => [...qrSafeText(v).trim()].slice(0, n).join("").trim();
const clean = (v: string | null | undefined) => qrSafeText(v).trim();
const len = (v: string) => [...v].length;

/** SIX IG QR-bill field limits of a structured (S) address. */
export const QR_ADDRESS_LIMITS = { name: 70, street: 70, building: 16, zip: 16, city: 35 } as const;

export type PostalAddressInput = {
  name?: string | null; street?: string | null; building?: string | null; zip?: string | null; city?: string | null; country?: string | null;
};
/** A complete, valid structured (type S) address, cleaned to the QR-bill character set. */
export type StructuredAddress = { name: string; street: string; building: string; zip: string; city: string; country: string };

const PO_BOX = /\b(postfach|case postale|casella postale|p\.?\s?o\.?\s?box|apartado)\b/i;

/**
 * Splits a one-line street ("Rue de Bourg 12", "12, avenue X") into street
 * name and building number for a structured address. Only splits a clear
 * house number; anything else stays in the street field as entered.
 */
export function splitStreetLine(street: string | null | undefined, building?: string | null): { street: string; building: string } {
  const s = clean(street), b = clean(building);
  if (b || !s || PO_BOX.test(s)) return { street: s, building: b };
  const trailing = /^(.*?[^\d\s,])\s*,?\s+(\d{1,5}\s?[A-Za-z]?(?:\s?[-/]\s?\d{1,5}\s?[A-Za-z]?)?)$/.exec(s);
  if (trailing) return { street: trailing[1], building: trailing[2].replace(/\s+/g, "") };
  const leading = /^(\d{1,5}\s?[A-Za-z]?(?:[-/]\d{1,5}[A-Za-z]?)?)\s*,?\s+(\D.*)$/.exec(s);
  if (leading) return { street: leading[2], building: leading[1].replace(/\s+/g, "") };
  return { street: s, building: "" };
}

/**
 * The structured address (SIX v2.4, type S) or null when it is incomplete
 * (no name, postcode, town or ISO country) or a field is longer than the
 * standard allows. Values are never cut or invented: an address that does not
 * fit is not printed.
 */
export function structuredAddress(a: PostalAddressInput | null | undefined): StructuredAddress | null {
  if (!a) return null;
  const { street, building } = splitStreetLine(a.street, a.building);
  const out: StructuredAddress = {
    name: clean(a.name), street, building, zip: clean(a.zip), city: clean(a.city), country: clean(a.country).toUpperCase(),
  };
  if (!out.name || !out.zip || !out.city || !/^[A-Z]{2}$/.test(out.country)) return null;
  for (const k of Object.keys(QR_ADDRESS_LIMITS) as (keyof typeof QR_ADDRESS_LIMITS)[]) {
    if (len(out[k]) > QR_ADDRESS_LIMITS[k]) return null;
  }
  return out;
}

/** The 7 payload lines of an address: S + fields, or 7 empty lines. */
function addressLines(a: StructuredAddress | null): string[] {
  return a ? ["S", a.name, a.street, a.building, a.zip, a.city, a.country] : ["", "", "", "", "", "", ""];
}

/** Address lines printed on the slip (exactly what the QR code carries). */
export function slipAddressLines(a: StructuredAddress | null): string[] {
  if (!a) return [];
  const town = `${a.country === "CH" ? "" : `${a.country}-`}${a.zip} ${a.city}`;
  return [a.name, `${a.street} ${a.building}`.trim(), town].filter(Boolean);
}

/** True when the creditor has a valid structured address (name, postcode, town, country, lengths). */
export function hasQrCreditorAddress(s: Pick<PaymentSettings, "creditorName" | "creditorZip" | "creditorCity" | "creditorCountry"> & Partial<Pick<PaymentSettings, "creditorStreet" | "creditorBuilding">>): boolean {
  return creditorAddress(s) !== null;
}

function creditorAddress(s: Partial<PaymentSettings>): StructuredAddress | null {
  return structuredAddress({
    name: s.creditorName, street: s.creditorStreet, building: s.creditorBuilding, zip: s.creditorZip, city: s.creditorCity, country: s.creditorCountry,
  });
}

/** Strip spaces from an IBAN for the payload. */
const cleanIban = (iban: string) => iban.replace(/\s/g, "").toUpperCase();

/** A Swiss/Liechtenstein IBAN (the only accounts a QR-bill may name). */
export function isChLiIban(iban: string | null | undefined): boolean {
  return /^(CH|LI)\d{2}[0-9A-Z]{17}$/.test(cleanIban(iban ?? ""));
}

/** A QR-IBAN: CH/LI IBAN whose institution id (QR-IID) is 30000–31999. */
export function isQrIban(iban: string | null | undefined): boolean {
  const c = cleanIban(iban ?? "");
  if (!isChLiIban(c)) return false;
  const iid = Number(c.slice(4, 9));
  return iid >= 30000 && iid <= 31999;
}

/** True for a well-formed ISO 11649 creditor reference (RFxx…, mod 97 = 1). */
export function isValidScor(ref: string): boolean {
  const r = ref.replace(/\s/g, "").toUpperCase();
  if (!/^RF\d{2}[0-9A-Z]{1,21}$/.test(r)) return false;
  const numeric = (r.slice(4) + r.slice(0, 4)).replace(/[A-Z]/g, (c) => String(c.charCodeAt(0) - 55));
  let rem = 0;
  for (const d of numeric) rem = (rem * 10 + Number(d)) % 97;
  return rem === 1;
}

export type ReferenceType = "QRR" | "SCOR" | "NON";

/** The reference type of a stored invoice reference (not the org setting). */
export function referenceTypeOf(reference: string | null | undefined): ReferenceType {
  const r = (reference ?? "").replace(/\s/g, "");
  if (!r) return "NON";
  if (isValidQrr(r)) return "QRR";
  if (isValidScor(r)) return "SCOR";
  return "NON";
}

export type QrBillAccount = { iban: string; referenceType: ReferenceType; reference: string };

/**
 * RF creditor reference derived from an invoice number (ISO 11649, the same
 * rule as public.scor_reference: alphanumerics, upper case, last 21 chars).
 * Used when an invoice stored a QRR reference but its issuing account is a
 * normal IBAN; public.find_invoice_by_reference and accounting/matching
 * accept it for that invoice. Empty when the number has no alphanumerics.
 */
export function scorFallbackReference(invoiceNumber: string | null | undefined): string {
  const body = (invoiceNumber ?? "").replace(/[^0-9A-Za-z]/g, "").toUpperCase().slice(-21);
  return body ? scorReference(body) : "";
}

/** Group an IBAN or RF reference in blocks of 4 for display (SIX layout). */
export function groupBy4(value: string): string {
  return value.replace(/\s/g, "").replace(/(.{4})(?=.)/g, "$1 ");
}

// ---------------------------------------------------------------------------
// Placeholder / sample payment data (PAY-16). Never shown to payers, never
// accepted on save. Documented samples from the SIX QR-bill implementation
// guidelines and examples, plus obviously fake values.
// ---------------------------------------------------------------------------
const SAMPLE_IBANS = new Set([
  "CH4431999123000889012", // SIX QR-IBAN sample
  "CH5800791123000889012", // SIX IBAN sample
  "CH3908704016075473007", // SIX IBAN sample
  "CH6431961000004421557", // SIX QR-IBAN sample
  "CH5204835012345671000", // SIX IBAN sample
  "CH2130808001234567827", // SIX QR-IBAN sample
]);

/** ISO 13616 mod-97 check of any IBAN. */
export function isValidIbanChecksum(iban: string | null | undefined): boolean {
  const c = cleanIban(iban ?? "");
  if (!/^[A-Z]{2}\d{2}[A-Z0-9]{11,30}$/.test(c)) return false;
  const moved = (c.slice(4) + c.slice(0, 4)).replace(/[A-Z]/g, (ch) => String(ch.charCodeAt(0) - 55));
  let rem = 0;
  for (const d of moved) rem = (rem * 10 + Number(d)) % 97;
  return rem === 1;
}

/** True for a documented sample IBAN or an obviously fake one (all-zero account). */
export function isPlaceholderIban(iban: string | null | undefined): boolean {
  const c = cleanIban(iban ?? "");
  if (!c) return false;
  if (SAMPLE_IBANS.has(c)) return true;
  return /^[A-Z]{2}\d{2}0+$/.test(c) || /^[A-Z]{2}\d{2}\d{5}0+$/.test(c);
}

/** An IBAN a payer can actually transfer to: well formed, checksum ok, not a sample. */
export function isUsableIban(iban: string | null | undefined): boolean {
  return isValidIbanChecksum(iban) && !isPlaceholderIban(iban);
}

/** Placeholder TWINT / phone numbers such as "+41 00 000 00 00". */
export function isPlaceholderTwint(number: string | null | undefined): boolean {
  const raw = (number ?? "").trim();
  if (!raw) return false;
  let d = raw.replace(/\D/g, "");
  if (d.startsWith("00")) d = d.slice(2);
  if (d.startsWith("41")) d = d.slice(2);
  else if (d.startsWith("423")) d = d.slice(3);
  else if (d.startsWith("0")) d = d.slice(1);
  if (d.length < 7) return true;
  if (/^0/.test(d)) return true; // no Swiss / LI subscriber number starts with 0 after the country code
  if (/^(\d)\1+$/.test(d)) return true;
  return /^(1234567|123456789|0123456789)/.test(d) || /0000000$/.test(d);
}

const PLACEHOLDER_WORDS = /(^|[^\p{L}])(demo|sample|example|exemple|beispiel|muster|esempio|ejemplo|placeholder|lorem)([^\p{L}]|$)/iu;

/** Creditor names / streets marked as demo or example data ("DLang (Demo)", "Avenue de l'Exemple"). */
export function isPlaceholderText(value: string | null | undefined): boolean {
  return PLACEHOLDER_WORDS.test((value ?? "").trim());
}

export type PaymentDataIssue = "iban" | "qrIban" | "qrIbanNotQr" | "twint" | "creditorName" | "creditorStreet";

/** Problems that make a payment setting unusable for payers (empty fields are not issues). */
export function paymentDataIssues(s: Partial<Pick<PaymentSettings, "iban" | "qrIban" | "twintNumber" | "creditorName" | "creditorStreet">>): PaymentDataIssue[] {
  const out: PaymentDataIssue[] = [];
  if (s.iban?.trim() && !isUsableIban(s.iban)) out.push("iban");
  if (s.qrIban?.trim()) {
    if (!isUsableIban(s.qrIban)) out.push("qrIban");
    else if (!isQrIban(s.qrIban)) out.push("qrIbanNotQr");
  }
  if (s.twintNumber?.trim() && isPlaceholderTwint(s.twintNumber)) out.push("twint");
  if (s.creditorName?.trim() && isPlaceholderText(s.creditorName)) out.push("creditorName");
  if (s.creditorStreet?.trim() && isPlaceholderText(s.creditorStreet)) out.push("creditorStreet");
  return out;
}

/**
 * Payer-facing settings with every sample / placeholder value removed: a
 * sample or invalid IBAN is dropped, a normal IBAN stored as "QR-IBAN" is
 * used as the normal IBAN (when none is set) instead of as a QR-IBAN, a
 * placeholder TWINT number is dropped, a demo creditor name falls back to
 * `fallbackName` (the club / entity name) and a demo street is dropped.
 */
export function sanitizePaymentSettings(s: PaymentSettings, fallbackName = ""): PaymentSettings {
  const out: PaymentSettings = { ...s };
  const iban = isUsableIban(s.iban) ? cleanIban(s.iban) : "";
  const qr = isUsableIban(s.qrIban) ? cleanIban(s.qrIban) : "";
  out.iban = iban || (qr && !isQrIban(qr) ? qr : "");
  out.qrIban = qr && isQrIban(qr) ? qr : "";
  out.twintNumber = isPlaceholderTwint(s.twintNumber) ? "" : s.twintNumber;
  if (isPlaceholderText(s.creditorName)) out.creditorName = isPlaceholderText(fallbackName) ? "" : fallbackName.trim();
  if (isPlaceholderText(s.creditorStreet)) { out.creditorStreet = ""; out.creditorBuilding = ""; }
  return out;
}

/**
 * Picks the account and reference for a Swiss QR-bill from the invoice's
 * actual reference (SIX rules): a QRR reference needs a QR-IBAN; an SCOR
 * reference or no reference needs a normal (non-QR) CH/LI IBAN; NON carries an
 * empty reference. Returns null when no valid combination exists (no QR-bill
 * should be printed then, e.g. an EU club whose IBAN is not CH/LI).
 */
export function resolveQrBillAccount(
  settings: Pick<PaymentSettings, "iban" | "qrIban">,
  reference: string | null | undefined,
  opts: { invoiceNumber?: string | null } = {},
): QrBillAccount | null {
  const type = referenceTypeOf(reference);
  const normal = [settings.iban, settings.qrIban].map(cleanIban).find((i) => isChLiIban(i) && !isQrIban(i));
  if (type === "QRR") {
    const iban = [settings.qrIban, settings.iban].map(cleanIban).find((i) => isQrIban(i));
    if (iban) return { iban, referenceType: "QRR", reference: (reference ?? "").replace(/\D/g, "") };
    // PAY-15: the issuing entity has no real QR-IBAN (IID 30000-31999), only a
    // normal IBAN. A QRR reference is not allowed on a normal IBAN, so the slip
    // carries the invoice's RF creditor reference (scorFallbackReference, which
    // reconciliation also accepts for this invoice) or, failing that, none.
    if (!normal) return null;
    const rf = scorFallbackReference(opts.invoiceNumber);
    return rf ? { iban: normal, referenceType: "SCOR", reference: rf } : { iban: normal, referenceType: "NON", reference: "" };
  }
  const iban = normal;
  if (!iban) return null;
  return type === "SCOR"
    ? { iban, referenceType: "SCOR", reference: (reference ?? "").replace(/\s/g, "").toUpperCase() }
    : { iban, referenceType: "NON", reference: "" };
}

/**
 * Why a Swiss QR-bill cannot be printed. Each code has a translated message
 * at `pdf.qrBill.errors.<code>` (qrBillErrorKey).
 *   noAccount        the issuing entity has no IBAN
 *   accountCountry   the IBAN is not a CH / LI account
 *   scorNeedsIban    only a QR-IBAN, but the invoice carries an RF reference or none (a QR-IBAN needs QRR)
 *   creditorAddress  creditor name, postcode, town or country missing or too long
 *   currency         not CHF or EUR
 *   amount           outside 0.01 - 999 999 999.99
 *   invalidPayload   the payload failed the SIX checks (validateSpcPayload)
 */
export type QrBillErrorCode = "noAccount" | "accountCountry" | "scorNeedsIban" | "creditorAddress" | "currency" | "amount" | "invalidPayload";

export class QrBillError extends Error {
  readonly code: QrBillErrorCode;
  readonly issues: string[];
  constructor(code: QrBillErrorCode, message: string, issues: string[] = []) {
    super(message);
    this.name = "QrBillError";
    this.code = code;
    this.issues = issues;
  }
}

/** Catalog key of the translated message for a QR-bill error. */
export const qrBillErrorKey = (code: QrBillErrorCode) => `pdf.qrBill.errors.${code}` as const;

/** Why resolveQrBillAccount found no account for this reference, or null when it did. */
export function qrBillAccountProblem(
  settings: Pick<PaymentSettings, "iban" | "qrIban">,
  reference: string | null | undefined,
  opts: { invoiceNumber?: string | null } = {},
): QrBillErrorCode | null {
  if (resolveQrBillAccount(settings, reference, opts)) return null;
  const all = [settings.iban, settings.qrIban].map((i) => cleanIban(i ?? "")).filter(Boolean);
  if (!all.length) return "noAccount";
  if (!all.some(isChLiIban)) return "accountCountry";
  if (referenceTypeOf(reference) !== "QRR" && all.some(isQrIban)) return "scorNeedsIban";
  return "noAccount";
}

/** SIX amount display: space as thousands separator, two decimals ("1 490.00"). */
export function formatQrAmount(amount: number): string {
  const [int, dec] = amount.toFixed(2).split(".");
  return `${int.replace(/\B(?=(\d{3})+(?!\d))/g, " ")}.${dec}`;
}

/** Reference as printed: QRR in blocks of 5 from the right, SCOR in blocks of 4, NON empty. */
export function formatSlipReference(type: ReferenceType, reference: string): string {
  if (type === "QRR") return formatQrReference(reference);
  if (type === "SCOR") return groupBy4(reference);
  return "";
}

/** Everything a QR-bill slip shows, derived from one source so the print and the QR code agree. */
export type QrBill = {
  payload: string;
  account: QrBillAccount;
  /** IBAN in blocks of 4. */
  iban: string;
  /** Reference formatted for print (empty for NON). */
  reference: string;
  creditor: StructuredAddress;
  debtor: StructuredAddress | null;
  creditorLines: string[];
  debtorLines: string[];
  amount: number | null;
  currency: "CHF" | "EUR";
  message: string;
};

/** The first reason this input cannot become a valid QR-bill, or null. */
export function qrBillProblem(input: Pick<QrBillInput, "settings" | "currency" | "reference" | "invoiceNumber"> & { amount?: number | null }): QrBillErrorCode | null {
  try {
    buildQrBill({ ...input, amount: input.amount === undefined ? 1 : input.amount });
    return null;
  } catch (e) {
    if (e instanceof QrBillError) return e.code;
    throw e;
  }
}

/**
 * Builds a Swiss QR-bill (SIX IG QR-bill v2.3, v2.4 address rules). The
 * reference type and account are derived from the invoice's reference
 * (resolveQrBillAccount), not from the org's reference-type setting. Throws a
 * QrBillError when no valid slip exists.
 */
export function buildQrBill(input: QrBillInput): QrBill {
  const s = input.settings;
  const account = resolveQrBillAccount(s, input.reference, { invoiceNumber: input.invoiceNumber });
  if (!account) {
    const code = qrBillAccountProblem(s, input.reference, { invoiceNumber: input.invoiceNumber }) ?? "noAccount";
    throw new QrBillError(code, "No IBAN matches this reference for a Swiss QR-bill");
  }
  const creditor = creditorAddress(s);
  if (!creditor) throw new QrBillError("creditorAddress", "The creditor needs a name, postcode, town and country (within the SIX lengths) for a Swiss QR-bill");
  const currency = (input.currency ?? "").toUpperCase();
  if (currency !== "CHF" && currency !== "EUR") throw new QrBillError("currency", "A Swiss QR-bill is only valid in CHF or EUR");
  const amount = input.amount === null ? null : Math.round(input.amount * 100) / 100;
  if (amount !== null && !(amount >= 0.01 && amount <= 999_999_999.99)) throw new QrBillError("amount", "QR-bill amount must be between 0.01 and 999999999.99");
  const d = input.debtorAddress ?? null;
  const debtor = d ? structuredAddress({ name: input.debtorName, street: d.street, building: d.building, zip: d.zip, city: d.city, country: d.country }) : null;
  const message = cut(input.message, 140);

  // 31 elements (no billing information / alternative schemes), CR-LF separated, no trailing separator.
  const lines = [
    "SPC", "0200", "1",            // QRType, Version, Coding (UTF-8)
    account.iban,                  // Account (IBAN / QR-IBAN)
    ...addressLines(creditor),     // Creditor (structured)
    "", "", "", "", "", "", "",    // Ultimate creditor (reserved): 7 empty lines
    amount === null ? "" : amount.toFixed(2), // Amount (empty: payer fills it in)
    currency,                      // Currency (CHF | EUR)
    ...addressLines(debtor),       // Ultimate debtor: empty unless complete
    account.referenceType,         // Reference type: QRR | SCOR | NON
    account.reference,             // Reference (empty for NON)
    message,                       // Unstructured message
    "EPD",                         // Trailer
  ];
  const payload = lines.join("\r\n");
  const issues = validateSpcPayload(payload);
  if (issues.length) throw new QrBillError("invalidPayload", `Invalid QR-bill payload: ${issues.join("; ")}`, issues);
  return {
    payload, account,
    iban: groupBy4(account.iban),
    reference: formatSlipReference(account.referenceType, account.reference),
    creditor, debtor,
    creditorLines: slipAddressLines(creditor),
    debtorLines: slipAddressLines(debtor),
    amount, currency, message,
  };
}

/** The Swiss QR Code payload (SPC) only; see buildQrBill. */
export function buildSpcPayload(input: QrBillInput): string {
  return buildQrBill(input).payload;
}

// ---------------------------------------------------------------------------
// Payload validation against the SIX Swiss Implementation Guidelines QR-bill
// (structured addresses only, element order and lengths, reference rules).
// Used by the tests and as a last check before a slip is printed.
// ---------------------------------------------------------------------------
function checkAddress(lines: string[], who: "creditor" | "debtor", issues: string[]) {
  const [type, name, street, building, zip, city, country] = lines;
  const empty = lines.every((l) => l === "");
  if (who === "debtor" && empty) return;
  if (type !== "S") { issues.push(`${who}: address type must be S (structured)`); return; }
  if (!name || len(name) > 70) issues.push(`${who}: name required, max 70`);
  if (len(street) > 70) issues.push(`${who}: street max 70`);
  if (len(building) > 16) issues.push(`${who}: building number max 16`);
  if (!zip || len(zip) > 16) issues.push(`${who}: postcode required, max 16`);
  if (!city || len(city) > 35) issues.push(`${who}: town required, max 35`);
  if (!/^[A-Z]{2}$/.test(country)) issues.push(`${who}: country must be ISO 3166-1 alpha-2`);
}

/** Issues found in a Swiss QR-bill payload; empty when it is valid. */
export function validateSpcPayload(payload: string): string[] {
  const issues: string[] = [];
  const lines = payload.split(/\r\n|\n/);
  if (len(payload) > 997) issues.push("payload longer than 997 characters");
  if (/[\r\n]$/.test(payload)) issues.push("payload must not end with a line break");
  if (lines.length < 31 || lines.length > 34) { issues.push(`expected 31 to 34 elements, got ${lines.length}`); return issues; }
  if (lines[0] !== "SPC" || lines[1] !== "0200" || lines[2] !== "1") issues.push("header must be SPC / 0200 / 1");
  for (const l of lines) if ([...l].some((c) => !QR_ALLOWED.test(c))) { issues.push("character outside the QR-bill character set"); break; }
  const iban = lines[3];
  if (!isChLiIban(iban) || !isValidIbanChecksum(iban)) issues.push("account must be a valid CH / LI IBAN");
  checkAddress(lines.slice(4, 11), "creditor", issues);
  if (lines.slice(11, 18).some((l) => l !== "")) issues.push("ultimate creditor must be empty (reserved)");
  const amount = lines[18], currency = lines[19];
  if (amount !== "" && (!/^\d{1,9}\.\d{2}$/.test(amount) || Number(amount) < 0.01)) issues.push("amount must be 0.01 to 999999999.99 with two decimals");
  if (currency !== "CHF" && currency !== "EUR") issues.push("currency must be CHF or EUR");
  checkAddress(lines.slice(20, 27), "debtor", issues);
  const refType = lines[27], ref = lines[28];
  if (refType === "QRR") {
    if (!isQrIban(iban)) issues.push("QRR reference needs a QR-IBAN");
    if (!/^\d{27}$/.test(ref) || !isValidQrr(ref)) issues.push("QRR reference must be 27 digits with a valid check digit");
  } else if (refType === "SCOR") {
    if (isQrIban(iban)) issues.push("SCOR reference needs a normal IBAN, not a QR-IBAN");
    if (!isValidScor(ref) || len(ref) > 25) issues.push("SCOR reference must be a valid ISO 11649 RF reference (max 25)");
  } else if (refType === "NON") {
    if (isQrIban(iban)) issues.push("NON reference needs a normal IBAN, not a QR-IBAN");
    if (ref !== "") issues.push("NON must have an empty reference");
  } else issues.push("reference type must be QRR, SCOR or NON");
  if (len(lines[29]) > 140) issues.push("unstructured message max 140");
  if (lines[30] !== "EPD") issues.push("trailer must be EPD");
  if (lines.length > 31 && len(lines[31]) > 140) issues.push("billing information max 140");
  if (len(lines[29]) + (lines.length > 31 ? len(lines[31]) : 0) > 140) issues.push("message and billing information together max 140");
  return issues;
}
