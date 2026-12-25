"use server";

import QRCode from "qrcode";
import { headers } from "next/headers";
import * as A from "@/lib/player/actions";
import * as AA from "@/lib/player/admin-actions";
import type { AssistedApproveInput } from "@/lib/player/admin";
import type * as C from "@/lib/player/contract";
import { getTranslations } from "@/lib/i18n/server";
import { pairUrl } from "./pairing";

export type PairingView = C.PairingCode & { url: string; qr: string | null };

/** The club host the parent is on (the child's phone opens the same host). */
async function requestOrigin(): Promise<string> {
  const h = await headers();
  const host = h.get("x-forwarded-host") ?? h.get("host") ?? "";
  const proto = h.get("x-forwarded-proto") ?? (host.startsWith("localhost") || host.startsWith("127.") ? "http" : "https");
  return host ? `${proto}://${host}` : "";
}

/** Code -> QR (PNG data URL, rendered server-side; the code itself is the secret, valid 10 minutes). */
async function withQr(r: C.PlayerResult<C.PairingCode>): Promise<C.PlayerResult<PairingView>> {
  if (!r.ok) return r;
  const url = pairUrl(await requestOrigin(), r.data.code);
  let qr: string | null = null;
  try {
    qr = await QRCode.toDataURL(url, { margin: 1, width: 240, errorCorrectionLevel: "M" });
  } catch {
    qr = null;
  }
  return { ok: true, data: { ...r.data, url, qr } };
}

/**
 * Parent / admin actions of the player portal (stream C). Each one forwards to
 * the stream A server action of the same purpose (`@/lib/player/actions`),
 * which validates with zod, resolves the org from the session and lets the
 * database decide. These wrappers only turn an unexpected throw into a
 * translated error result. No org, role or user id is accepted from here.
 */

async function generic<T>(): Promise<C.PlayerResult<T>> {
  const t = await getTranslations();
  return { ok: false, code: "UNKNOWN", error: t("playerAccess.common.genericError") };
}

async function run<T>(fn: () => Promise<C.PlayerResult<T>>): Promise<C.PlayerResult<T>> {
  try {
    return await fn();
  } catch {
    return generic<T>();
  }
}

export async function createPairing(athleteId: string): Promise<C.PlayerResult<PairingView>> {
  return withQr(await run(() => A.createPairingCode({ athleteId, acceptConsent: true })));
}

export async function inviteByEmail(athleteId: string, email: string): Promise<C.PlayerResult> {
  return run(() => A.invitePlayerByEmail({ athleteId, email }));
}

export async function approveAccount(athleteId: string): Promise<C.PlayerResult<{ status: C.PlayerAccountStatus }>> {
  return run(() => A.approvePlayerAccount({ athleteId, acceptConsent: true }));
}

export async function approveAccountByToken(token: string): Promise<C.PlayerResult<{ status: C.PlayerAccountStatus; athleteId: string }>> {
  return run(() => A.approvePlayerAccountByToken({ token, acceptConsent: true }));
}

export async function revokeAccount(athleteId: string, reason: string | null): Promise<C.PlayerResult<{ status: C.PlayerAccountStatus }>> {
  return run(() => A.revokePlayerAccount({ athleteId, reason: reason?.trim() || null }));
}

export async function signOutDevices(athleteId: string): Promise<C.PlayerResult> {
  return run(() => A.signOutPlayerDevices(athleteId));
}

export async function approvePlayerRequest(consentRequestId: string, acceptedKeys: string[]): Promise<C.PlayerResult<C.ApproveRequestResult>> {
  return run(() => A.approveRequest({ consentRequestId, acceptedKeys }));
}

/** Decline a request; `note` is the optional message shown to the player. */
export async function declinePlayerRequest(consentRequestId: string, note: string | null): Promise<C.PlayerResult> {
  return run(() => A.declineRequest(consentRequestId, note?.trim() || null));
}

export async function savePlayerPortalSettings(input: C.PlayerPortalSettingsInput): Promise<C.PlayerResult<C.PlayerPortalSettings>> {
  return run(() => A.updatePlayerPortalSettings(input));
}

// ---------------------------------------------------------------------------
// Self-booking and self-pay (migration 20250420109900)
// ---------------------------------------------------------------------------
/** Guardian: "Allow <first name> to book and pay in the app". */
export async function setChildSelfBooking(athleteId: string, allowed: boolean): Promise<C.PlayerResult<C.GuardianSelfBookingView>> {
  return run(() => A.setSelfBooking({ athleteId, allowed }));
}

/** Guardian: optional monthly limit (null removes it). */
export async function setChildSelfBookingLimit(athleteId: string, limit: number | null): Promise<C.PlayerResult<C.GuardianSelfBookingView>> {
  return run(() => A.setSelfBookingLimit({ athleteId, limit }));
}

/** Admin: on a named guardian's confirmation (assisted form). */
export async function adminSetChildSelfBooking(input: Parameters<typeof A.adminSetSelfBooking>[0]): Promise<C.PlayerResult<C.GuardianSelfBookingView>> {
  return run(() => A.adminSetSelfBooking(input));
}

/** The e-mailed one-time revoke link (works signed out: the safe direction). */
export async function revokeAccountByToken(token: string): Promise<C.PlayerResult<{ status: C.PlayerAccountStatus }>> {
  return run(() => A.revokePlayerAccountByToken(token));
}

// ---------------------------------------------------------------------------
// Admin-assisted set-up and approval (migration 20250420109860)
// ---------------------------------------------------------------------------
/** Admin: a pairing code / QR for the family (gives no approval). */
export async function adminPairing(athleteId: string): Promise<C.PlayerResult<PairingView>> {
  return withQr(await run(() => AA.adminCreatePairingCode({ athleteId })));
}

/** Admin: invite the child's own e-mail (gives no approval). */
export async function adminInviteByEmail(athleteId: string, email: string): Promise<C.PlayerResult> {
  return run(() => AA.adminInvitePlayer({ athleteId, email }));
}

/** Admin: confirm on behalf of a named guardian (assisted consent). */
export async function adminAssistApproval(input: AssistedApproveInput): Promise<C.PlayerResult<{ status: C.PlayerAccountStatus; kind: "approve" | "restore" | null }>> {
  return run(() => AA.adminAssistedApprove(input));
}
