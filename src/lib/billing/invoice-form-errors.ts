import type { z } from "zod";

/**
 * OPS-19: the manual invoice form must never show zod's raw English text
 * ("String must contain at least 1 character(s)"). Maps the first issue to a
 * catalog key under `invoices.actionErrors.*`, plus the 1-based line number
 * when the issue is on a line item.
 */
export type InvoiceFormErrorKey =
  | "familyRequired"
  | "itemsRequired"
  | "lineDescriptionRequired"
  | "lineQuantityInvalid"
  | "linePriceInvalid"
  | "discountInvalid"
  | "invalid";

export function invoiceFormErrorKey(issues: readonly Pick<z.ZodIssue, "path">[]): { key: InvoiceFormErrorKey; line?: number } {
  const issue = issues[0];
  if (!issue) return { key: "invalid" };
  const [head, index, field] = issue.path;
  if (head === "family_id") return { key: "familyRequired" };
  if (head === "discount_chf") return { key: "discountInvalid" };
  if (head === "items") {
    if (typeof index !== "number") return { key: "itemsRequired" };
    const line = index + 1;
    if (field === "description") return { key: "lineDescriptionRequired", line };
    if (field === "quantity") return { key: "lineQuantityInvalid", line };
    if (field === "unit_price_chf") return { key: "linePriceInvalid", line };
    return { key: "invalid", line };
  }
  return { key: "invalid" };
}
