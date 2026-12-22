import "server-only";
import { createClient } from "@/lib/supabase/server";
import { logError } from "@/lib/log";
import { entityReportErrorCode, toEntityRows, type EntityReportErrorCode, type EntityReportRow } from "./entity-report";

/**
 * Finance per legal entity through the caller's session (the RPC checks admin /
 * finance and the org). Errors come back as a code (translated by the caller
 * under finance.entities.errors.<code>); the raw database message is only logged.
 */
export async function loadEntityReport(range: { from: string; to: string }): Promise<{ data: EntityReportRow[]; error: null } | { data: null; error: EntityReportErrorCode }> {
  const db = await createClient();
  const { data, error } = await db.rpc("finance_entity_report", { p_from: range.from, p_to: range.to });
  if (error) {
    const code = entityReportErrorCode(error.message);
    if (code === "generic") logError("finance.entityReport", error.message);
    return { data: null, error: code };
  }
  return { data: toEntityRows(data as Parameters<typeof toEntityRows>[0]), error: null };
}
