import "server-only";
import { getSessionUser } from "@/lib/auth/get-user";
import { writeAudit } from "@/lib/people/server";

/**
 * OPS-25 / SEC-19 (CLAUDE.md section 8): reads of sensitive data leave one
 * `audit_logs` row: who (actor_id; acting_mode is filled by the
 * trg_audit_logs_acting_mode trigger), what (action, target table and id)
 * and when. The row never copies the sensitive content itself: `details`
 * carries only non-personal context (which view, which scope).
 *
 * `orgId` is the org of the RECORD read (a guardian of several clubs reads
 * in the record's club). Best effort: a failed audit write is logged and
 * never blocks the read.
 */
export type SensitiveReadAction = "medical.view" | "document.download";

export async function auditSensitiveRead(
  action: SensitiveReadAction,
  targetTable: "athlete_medical" | "documents",
  targetId: string,
  orgId: string | null | undefined,
  details: Record<string, string | number | boolean> = {},
): Promise<void> {
  const me = await getSessionUser();
  if (!me || !orgId) return;
  await writeAudit({ id: me.id, orgId }, action, targetTable, targetId, details);
}
