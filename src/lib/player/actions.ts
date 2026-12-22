"use server";

import type * as C from "./contract";

/* Player portal server actions (contract: ./contract.ts PlayerActionsApi). Stubs until stream A lands the implementation. */

// eslint-disable-next-line @typescript-eslint/no-unused-vars
export async function setPlayerRsvp(input: { eventId: string; status: C.PlayerRsvp; note?: string | null }): Promise<C.PlayerResult> {
  throw new Error("NOT_IMPLEMENTED");
}

// eslint-disable-next-line @typescript-eslint/no-unused-vars
export async function requestCamp(input: C.RequestCampInput): Promise<C.PlayerResult<{ consentRequestId: string; itemId: string; expiresAt: string | null }>> {
  throw new Error("NOT_IMPLEMENTED");
}

// eslint-disable-next-line @typescript-eslint/no-unused-vars
export async function requestTraining(input: C.RequestTrainingInput): Promise<C.PlayerResult<{ consentRequestId: string; itemId: string; expiresAt: string | null }>> {
  throw new Error("NOT_IMPLEMENTED");
}

// eslint-disable-next-line @typescript-eslint/no-unused-vars
export async function cancelPlayerRequest(consentRequestId: string): Promise<C.PlayerResult> {
  throw new Error("NOT_IMPLEMENTED");
}

// eslint-disable-next-line @typescript-eslint/no-unused-vars
export async function startPlayerDirect(input: C.StartPlayerDirectInput): Promise<C.PlayerResult<{ conversationId: string }>> {
  throw new Error("NOT_IMPLEMENTED");
}

// eslint-disable-next-line @typescript-eslint/no-unused-vars
export async function sendPlayerMessage(input: C.SendPlayerMessageInput): Promise<C.PlayerResult<{ messageId: string }>> {
  throw new Error("NOT_IMPLEMENTED");
}

// eslint-disable-next-line @typescript-eslint/no-unused-vars
export async function markPlayerThreadRead(conversationId: string): Promise<C.PlayerResult> {
  throw new Error("NOT_IMPLEMENTED");
}

// eslint-disable-next-line @typescript-eslint/no-unused-vars
export async function blockThread(input: C.BlockThreadInput): Promise<C.PlayerResult> {
  throw new Error("NOT_IMPLEMENTED");
}

// eslint-disable-next-line @typescript-eslint/no-unused-vars
export async function reportPlayerMessage(input: C.ReportMessageInput): Promise<C.PlayerResult> {
  throw new Error("NOT_IMPLEMENTED");
}

// eslint-disable-next-line @typescript-eslint/no-unused-vars
export async function redeemPairingCode(input: C.RedeemPairingInput): Promise<C.PlayerResult<C.RedeemPairingResult>> {
  throw new Error("NOT_IMPLEMENTED");
}

// eslint-disable-next-line @typescript-eslint/no-unused-vars
export async function createPairingCode(input: C.CreatePairingInput): Promise<C.PlayerResult<C.PairingCode>> {
  throw new Error("NOT_IMPLEMENTED");
}

// eslint-disable-next-line @typescript-eslint/no-unused-vars
export async function invitePlayerByEmail(input: C.InvitePlayerInput): Promise<C.PlayerResult> {
  throw new Error("NOT_IMPLEMENTED");
}

// eslint-disable-next-line @typescript-eslint/no-unused-vars
export async function approvePlayerAccount(input: C.ApproveAccountInput): Promise<C.PlayerResult<{ status: C.PlayerAccountStatus }>> {
  throw new Error("NOT_IMPLEMENTED");
}

// eslint-disable-next-line @typescript-eslint/no-unused-vars
export async function approvePlayerAccountByToken(input: { token: string; acceptConsent: true }): Promise<C.PlayerResult<{ status: C.PlayerAccountStatus; athleteId: string }>> {
  throw new Error("NOT_IMPLEMENTED");
}

// eslint-disable-next-line @typescript-eslint/no-unused-vars
export async function revokePlayerAccount(input: C.RevokeAccountInput): Promise<C.PlayerResult<{ status: C.PlayerAccountStatus }>> {
  throw new Error("NOT_IMPLEMENTED");
}

// eslint-disable-next-line @typescript-eslint/no-unused-vars
export async function signOutPlayerDevices(athleteId: string): Promise<C.PlayerResult> {
  throw new Error("NOT_IMPLEMENTED");
}

// eslint-disable-next-line @typescript-eslint/no-unused-vars
export async function approveRequest(input: C.ApproveRequestInput): Promise<C.PlayerResult<C.ApproveRequestResult>> {
  throw new Error("NOT_IMPLEMENTED");
}

// eslint-disable-next-line @typescript-eslint/no-unused-vars
export async function declineRequest(consentRequestId: string): Promise<C.PlayerResult> {
  throw new Error("NOT_IMPLEMENTED");
}

// eslint-disable-next-line @typescript-eslint/no-unused-vars
export async function updatePlayerPortalSettings(input: C.PlayerPortalSettingsInput): Promise<C.PlayerResult<C.PlayerPortalSettings>> {
  throw new Error("NOT_IMPLEMENTED");
}
