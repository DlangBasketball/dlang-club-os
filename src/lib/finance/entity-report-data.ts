import "server-only";
import { createClient } from "@/lib/supabase/server";
import { toEntityRows, type EntityReportRow } from "./entity-report";

/** Finance per legal entity through the caller's session (the RPC checks admin / finance and the org). */
export async function loadEntityReport(range: { from: string; to: string }): Promise<{ data: EntityReportRow[]; error: null } | { data: null; error: string }> {
  const db = await createClient();
  const { data, error } = await db.rpc("finance_entity_report", { p_from: range.from, p_to: range.to });
  if (error) return { data: null, error: error.message };
  return { data: toEntityRows(data as Parameters<typeof toEntityRows>[0]), error: null };
}
