/**
 * Amount paid above the amount due (major units, 0 when not overpaid).
 * Same netting as loadPayableInvoice / public.invoice_net_paid: succeeded
 * payments count, negative refund rows reduce the paid amount.
 */
export function overpaidAmount(amountDue: number, payments: { amount_chf: number | null; status: string }[]): number {
  const paid = payments.reduce((s, p) => {
    const a = Number(p.amount_chf ?? 0);
    return p.status === "succeeded" || a < 0 ? s + a : s;
  }, 0);
  const over = Math.round((paid - amountDue) * 100) / 100;
  return over > 0 ? over : 0;
}
