import "server-only";
import { logError } from "@/lib/log";
import { playerDb } from "./db";
import { adminListSchema, mapAdminRows, mapAdminView, type AdminListStatus, type AdminPlayerAccountRow, type AdminPlayerAccountView } from "./admin";
import { uuid } from "./validation";

/**
 * Admin reads of the player portal (migration 20250420109860), through the
 * signed-in admin's own client: the SQL functions check admin + club. A
 * refused or failed read returns null / [] (logged), never another club's rows.
 */
type J = Record<string, unknown>;

/** The "Player app" panel of the admin athlete page (null: not an admin of this athlete's club, or an error). */
export async function getAdminPlayerAccount(athleteId: string): Promise<AdminPlayerAccountView | null> {
  if (!uuid.safeParse(athleteId).success) return null;
  const { data, error } = await (await playerDb()).rpc("player_account_admin_view", { p_athlete: athleteId });
  if (error) {
    if (!/NOT_AUTHORIZED/.test(error.message)) logError("player.admin.view", error);
    return null;
  }
  return data ? mapAdminView(data as J) : null;
}

/** Follow-up list (pending by default), filtered by status and name / family. */
export async function listAdminPlayerAccounts(input: { status?: string; q?: string }): Promise<{ rows: AdminPlayerAccountRow[]; status: AdminListStatus; q: string; error: boolean }> {
  const f = adminListSchema.parse({ status: input.status ?? "pending", q: input.q ?? "" });
  const { data, error } = await (await playerDb()).rpc("player_accounts_admin_list", { p_status: f.status, p_search: f.q || null, p_limit: 300 });
  if (error) {
    logError("player.admin.list", error);
    return { rows: [], status: f.status, q: f.q, error: true };
  }
  return { rows: mapAdminRows(Array.isArray(data) ? (data as J[]) : []), status: f.status, q: f.q, error: false };
}
