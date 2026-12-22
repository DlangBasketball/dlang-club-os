import "server-only";
import { createClient } from "@/lib/supabase/server";
import { createAdminClient } from "@/lib/supabase/admin";

/**
 * Player portal RPCs (migrations 20250420109800 / 109810 / 109820). Kept as
 * a small untyped-RPC view, like the other module-local db files, so the
 * generated Database type needs no hand edit until `npm run types` runs.
 */
export type RpcError = { message: string; code?: string } | null;
export type RpcClient = {
  rpc: (fn: PlayerRpc, args?: Record<string, unknown>) => Promise<{ data: unknown; error: RpcError }>;
};

export type PlayerRpc =
  // accounts (109800)
  | "player_account_state"
  | "player_pair_create"
  | "player_pair_peek"
  | "player_pair_redeem"
  | "player_account_approve"
  | "player_account_revoke"
  | "player_account_issue_token"
  | "player_account_revoke_view"
  | "player_account_revoke_token"
  | "player_account_view"
  | "player_account_approve_token"
  | "player_account_expire"
  | "player_accounts_to_notify"
  | "player_guardian_recipients"
  | "guardian_player_accounts"
  | "player_devices"
  | "player_sign_out_sessions"
  | "player_invite_create"
  | "player_portal_settings"
  | "player_portal_settings_save"
  | "player_team_roster"
  | "player_schedule"
  // admin-assisted set-up and approval (109860)
  | "player_pair_create_admin"
  | "player_invite_create_admin"
  | "player_account_assisted_approve"
  | "player_account_admin_view"
  | "player_accounts_admin_list"
  | "player_assisted_notices_due"
  // revoke protection, notice lease (109870)
  | "player_assisted_notice_settle"
  // requests (109810)
  | "player_request_camp"
  | "player_request_training"
  | "player_request_cancel"
  | "player_requests"
  | "player_camp_offers"
  | "player_training_catalog"
  | "guardian_requests"
  | "guardian_consent_accept_in_app"
  | "guardian_consent_decline_in_app"
  // self-booking and self-pay (109900)
  | "player_self_booking_status"
  | "player_training_availability"
  | "player_invoice_payable"
  | "player_self_booked_notice"
  // guardian-copy outbox (109910)
  | "player_self_booked_notices_due"
  | "player_self_booked_notice_settle"
  | "guardian_self_booking_view"
  | "guardian_self_booking_set"
  | "guardian_self_booking_limit"
  | "player_self_booking_admin_set"
  // messaging (109820)
  | "msg_start_direct"
  | "msg_block"
  | "msg_player_quiet_notice"
  | "msg_player_contacts"
  | "msg_inbox"
  | "msg_people"
  | "msg_contacts"
  | "msg_mark_read"
  | "msg_can_post"
  | "msg_purge_minor_threads"
  | "msg_quiet_recipients"
  | "set_event_rsvp";

/** The signed-in user's session client: every RPC re-checks the caller. */
export async function playerDb(): Promise<RpcClient> {
  return (await createClient()) as unknown as RpcClient;
}

/** Service role: server-only (pairing redeem, jobs). Always pass / filter the org explicitly. */
export function playerAdminDb(): RpcClient {
  return createAdminClient() as unknown as RpcClient;
}
