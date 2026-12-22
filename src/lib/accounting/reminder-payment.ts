import {
  formatQrReference, groupBy4, resolveInvoicePaymentSettings, resolveQrBillAccount, type PaymentSettings,
} from "@/lib/swiss-payments";

/**
 * How a reminder tells the family to pay (ENG-15 + entity routing). An
 * invoice whose issuing entity takes card / TWINT gets "pay online"; every
 * other invoice gets the bank transfer / QR-bill instruction with that
 * entity's own creditor, IBAN and reference. Pure.
 */
export type ReminderPayment =
  | { kind: "online" }
  | { kind: "bank"; creditor: string; iban: string; reference: string }
  | { kind: "contact" };

export function reminderPayment(input: {
  online: boolean;
  club: PaymentSettings;
  snapshot: unknown;
  reference: string | null | undefined;
  invoiceNumber: string;
}): ReminderPayment {
  if (input.online) return { kind: "online" };
  const s = resolveInvoicePaymentSettings(input.club, input.snapshot);
  const acct = resolveQrBillAccount(s, input.reference, { invoiceNumber: input.invoiceNumber });
  const iban = acct?.iban ?? s.iban ?? "";
  if (!iban || !s.creditorName) return { kind: "contact" };
  const reference = acct?.reference
    ? acct.referenceType === "QRR" ? formatQrReference(acct.reference) : groupBy4(acct.reference)
    : input.invoiceNumber;
  return { kind: "bank", creditor: s.creditorName, iban: groupBy4(iban), reference };
}

type T = (key: string, params?: Record<string, string | number>) => string;

/** The e-mail row for a reminder (label + value), translated. */
export function reminderPaymentRow(p: ReminderPayment, t: T): { label: string; value: string } {
  const label = t("accounting.email.howToPay");
  if (p.kind === "online") return { label, value: t("accounting.email.payOnline") };
  if (p.kind === "bank") return { label, value: t("accounting.email.payBank", { creditor: p.creditor, iban: p.iban, reference: p.reference }) };
  return { label, value: t("accounting.email.payContact") };
}
