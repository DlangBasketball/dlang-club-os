"use server";

import * as real from "@/lib/player/actions";
import type * as C from "@/lib/player/contract";
import { getI18n } from "@/lib/i18n/server";
import { mockOn } from "./mock";

/**
 * Player portal server actions as the pages hand them to client components:
 * stream A's actions (src/lib/player/actions.ts), or harmless "ok" answers in
 * the development preview (PLAYER_PORTAL_UI_MOCK=1, never in production).
 * Every input is validated by the real action; nothing is trusted here.
 */
const ok = async <T,>(data: T): Promise<C.PlayerResult<T>> => ({ ok: true, data });

export async function requestCamp(input: C.RequestCampInput) {
  return mockOn() ? ok({ consentRequestId: "mock", itemId: "mock", expiresAt: null }) : real.requestCamp(input);
}
export async function requestTraining(input: C.RequestTrainingInput) {
  return mockOn() ? ok({ consentRequestId: "mock", itemId: "mock", expiresAt: null }) : real.requestTraining(input);
}
export async function cancelPlayerRequest(consentRequestId: string) {
  return mockOn() ? ok(undefined) : real.cancelPlayerRequest(consentRequestId);
}
export async function startPlayerDirect(input: C.StartPlayerDirectInput) {
  return mockOn() ? ok({ conversationId: "a0000000-0000-4000-8000-000000000002" }) : real.startPlayerDirect(input);
}
export async function sendPlayerMessage(input: C.SendPlayerMessageInput) {
  return mockOn() ? ok({ messageId: "mock" }) : real.sendPlayerMessage(input);
}
export async function markPlayerThreadRead(conversationId: string) {
  return mockOn() ? ok(undefined) : real.markPlayerThreadRead(conversationId);
}
export async function blockThread(input: C.BlockThreadInput) {
  return mockOn() ? ok(undefined) : real.blockThread(input);
}
export async function reportPlayerMessage(input: C.ReportMessageInput) {
  return mockOn() ? ok(undefined) : real.reportPlayerMessage(input);
}
export async function redeemPairingCode(input: C.RedeemPairingInput) {
  if (mockOn()) {
    const { normalizePairCode } = await import("@/components/player/view");
    const code = normalizePairCode(input.code);
    // Preview: "EXPIRED1" shows the expired-code error, anything else the generic shape check.
    const { t } = await getI18n();
    const c = code === "EXPIRED1" ? ("CODE_EXPIRED" as const) : ("CODE_INVALID" as const);
    return { ok: false as const, code: c, error: t.dynamic(`playerPortal.errors.${c}`, undefined, t("playerPortal.common.genericError")) };
  }
  return real.redeemPairingCode(input);
}
