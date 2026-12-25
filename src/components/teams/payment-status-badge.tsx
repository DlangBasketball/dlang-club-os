import { Badge } from "@/components/ui";
import type { Translator } from "@/lib/i18n/translator";
import type { PaymentStatus } from "@/lib/data/enrolment-payments";

const TONE: Record<PaymentStatus, "warning" | "info" | "success" | "danger"> = {
  due: "warning", partly_paid: "info", paid: "success", overdue: "danger",
};

/** "Payment due / Partly paid / Paid / Overdue": separate from the team place (shown to families, admins and finance only). */
export function PaymentStatusBadge({ status, t }: { status: PaymentStatus; t: Pick<Translator, "dynamic"> }) {
  return <Badge tone={TONE[status]} dot>{t.dynamic(`enrolmentPayments.status.${status}`)}</Badge>;
}
