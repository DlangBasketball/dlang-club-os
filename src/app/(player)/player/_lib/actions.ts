"use server";

import * as real from "@/lib/player/actions";
import type * as C from "@/lib/player/contract";

/**
 * Player portal server actions as the pages hand them to client components:
 * stream A's actions (src/lib/player/actions.ts). Every input is validated by
 * the real action; nothing is trusted here.
 */
export async function setPlayerRsvp(input: { eventId: string; status: C.PlayerRsvp; note?: string | null }) {
  return real.setPlayerRsvp(input);
}
export async function requestCamp(input: C.RequestCampInput) {
  return real.requestCamp(input);
}
export async function requestTraining(input: C.RequestTrainingInput) {
  return real.requestTraining(input);
}
/** "Pay now" for the player's own self-booked item (the database decides). */
export async function payMyInvoice(invoiceId: string) {
  return real.payMyInvoice(invoiceId);
}
export async function cancelPlayerRequest(consentRequestId: string) {
  return real.cancelPlayerRequest(consentRequestId);
}
export async function startPlayerDirect(input: C.StartPlayerDirectInput) {
  return real.startPlayerDirect(input);
}
export async function sendPlayerMessage(input: C.SendPlayerMessageInput) {
  return real.sendPlayerMessage(input);
}
export async function markPlayerThreadRead(conversationId: string) {
  return real.markPlayerThreadRead(conversationId);
}
export async function blockThread(input: C.BlockThreadInput) {
  return real.blockThread(input);
}
export async function reportPlayerMessage(input: C.ReportMessageInput) {
  return real.reportPlayerMessage(input);
}
export async function redeemPairingCode(input: C.RedeemPairingInput) {
  return real.redeemPairingCode(input);
}
