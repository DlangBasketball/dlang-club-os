import "server-only";
import { createAdminClient } from "@/lib/supabase/admin";
import { getOrgEmailContext } from "@/lib/email/org-context";
import { getStandaloneI18n } from "@/lib/i18n/messages";
import { logError } from "@/lib/log";
import { overpaidAmount } from "./overpayment-math";

/**
 * PAY-10: an invoice paid more than once (two checkout sessions, a card
 * payment on top of a bank transfer, ...) raises an in-app finance alert
 * (notifications, type "payment") for every admin and finance user of the
 * invoice's club, in their language, linking to the invoice, so someone
 * refunds the family or books the surplus as family credit. Never refunds or
 * charges anything itself. Idempotent per recipient + overpaid amount.
 * The org comes from the invoice row (server-side), never from the event.
 */
export async function notifyOverpayment(invoiceId: string): Promise<number> {
  try {
    const admin = createAdminClient();
    const { data: inv } = await admin.from("invoices")
      .select("id,org_id,number,currency,total_chf,adjustments_total").eq("id", invoiceId).maybeSingle();
    if (!inv) return 0;
    const { data: pays } = await admin.from("payments").select("amount_chf,status").eq("invoice_id", invoiceId).eq("org_id", inv.org_id)
      .in("status", ["succeeded", "refunded", "partially_refunded"]);
    const over = overpaidAmount(Number(inv.total_chf ?? 0) + Number(inv.adjustments_total ?? 0), (pays ?? []) as { amount_chf: number | null; status: string }[]);
    if (over <= 0) return 0;

    const { data: roles } = await admin.from("staff_roles").select("profile_id,role").eq("org_id", inv.org_id).in("role", ["admin", "finance"]);
    const ids = Array.from(new Set(((roles ?? []) as { profile_id: string }[]).map((r) => r.profile_id)));
    if (!ids.length) return 0;
    const { data: profiles } = await admin.from("profiles").select("id,locale,org_id").in("id", ids).eq("org_id", inv.org_id);
    const org = await getOrgEmailContext(inv.org_id);
    const link = `/admin/invoices/${inv.id}`;
    let sent = 0;
    for (const p of (profiles ?? []) as { id: string; locale: string | null }[]) {
      const { t, f } = getStandaloneI18n({ locale: p.locale ?? org.brand.language ?? undefined, currency: inv.currency ?? org.brand.currency ?? null, timeZone: org.f.timeZone });
      const amount = f.money(over, inv.currency ?? org.brand.currency ?? undefined);
      const title = t("payments.overpaidAlert.title", { number: inv.number, amount });
      const { count } = await admin.from("notifications").select("id", { count: "exact", head: true })
        .eq("org_id", inv.org_id).eq("recipient_id", p.id).eq("link", link).eq("title", title);
      if ((count ?? 0) > 0) continue;
      const { error } = await admin.from("notifications").insert({
        org_id: inv.org_id, recipient_id: p.id, type: "payment", title, body: t("payments.overpaidAlert.body", { amount }), link,
      });
      if (!error) sent += 1;
    }
    return sent;
  } catch (e) {
    // An alert must never fail the payment that triggered it.
    logError("payments.notifyOverpayment", e);
    return 0;
  }
}
