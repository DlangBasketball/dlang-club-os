import { isValidIbanChecksum, paymentDataIssues } from "@/lib/swiss-payments";

/**
 * Save-time check of payer-facing account data (billing entities, club
 * payment instructions). Returns a billing.errors.<CODE> key or null.
 *   INVALID_IBAN              malformed IBAN / wrong check digits
 *   PLACEHOLDER_PAYMENT_DATA  sample IBAN (SIX docs), "+41 00 000 00 00", "Demo" names
 *   QR_IBAN_NOT_QR            a normal IBAN entered as QR-IBAN (QR-IID must be 30000-31999)
 * Empty fields are fine (the club may not have a QR-IBAN or TWINT number).
 */
export type PaymentAccountErrorCode = "INVALID_IBAN" | "PLACEHOLDER_PAYMENT_DATA" | "QR_IBAN_NOT_QR";

export function paymentAccountError(input: {
  iban?: string | null; qrIban?: string | null; twintNumber?: string | null; creditorName?: string | null; creditorStreet?: string | null;
}): PaymentAccountErrorCode | null {
  for (const v of [input.iban, input.qrIban]) if (v?.trim() && !isValidIbanChecksum(v)) return "INVALID_IBAN";
  const issues = paymentDataIssues({
    iban: input.iban ?? "", qrIban: input.qrIban ?? "", twintNumber: input.twintNumber ?? "",
    creditorName: input.creditorName ?? "", creditorStreet: input.creditorStreet ?? "",
  });
  if (issues.some((i) => i !== "qrIbanNotQr")) return "PLACEHOLDER_PAYMENT_DATA";
  if (issues.includes("qrIbanNotQr")) return "QR_IBAN_NOT_QR";
  return null;
}
