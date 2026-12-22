"use server";

import QRCode from "qrcode";
import { headers } from "next/headers";
import * as A from "@/lib/player/actions";
import type * as C from "@/lib/player/contract";
import { getTranslations } from "@/lib/i18n/server";
import { isPlayerAccessMock, mockPairCode, mockStore } from "./mock";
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
  if (isPlayerAccessMock()) {
    (await mockStore()).status[athleteId] = "active";
    return withQr({ ok: true, data: mockPairCode() });
  }
  return withQr(await run(() => A.createPairingCode({ athleteId, acceptConsent: true })));
}

export async function inviteByEmail(athleteId: string, email: string): Promise<C.PlayerResult> {
  if (isPlayerAccessMock()) return { ok: true, data: undefined };
  return run(() => A.invitePlayerByEmail({ athleteId, email }));
}

export async function approveAccount(athleteId: string): Promise<C.PlayerResult<{ status: C.PlayerAccountStatus }>> {
  if (isPlayerAccessMock()) {
    (await mockStore()).status[athleteId] = "active";
    return { ok: true, data: { status: "active" } };
  }
  return run(() => A.approvePlayerAccount({ athleteId, acceptConsent: true }));
}

export async function approveAccountByToken(token: string): Promise<C.PlayerResult<{ status: C.PlayerAccountStatus; athleteId: string }>> {
  if (isPlayerAccessMock()) {
    (await mockStore()).status["mock-athlete"] = "active";
    return { ok: true, data: { status: "active", athleteId: "mock-athlete" } };
  }
  return run(() => A.approvePlayerAccountByToken({ token, acceptConsent: true }));
}

export async function revokeAccount(athleteId: string, reason: string | null): Promise<C.PlayerResult<{ status: C.PlayerAccountStatus }>> {
  if (isPlayerAccessMock()) {
    (await mockStore()).status[athleteId] = "revoked";
    return { ok: true, data: { status: "revoked" } };
  }
  return run(() => A.revokePlayerAccount({ athleteId, reason: reason?.trim() || null }));
}

export async function signOutDevices(athleteId: string): Promise<C.PlayerResult> {
  if (isPlayerAccessMock()) {
    (await mockStore()).signedOut[athleteId] = true;
    return { ok: true, data: undefined };
  }
  return run(() => A.signOutPlayerDevices(athleteId));
}

export async function approvePlayerRequest(consentRequestId: string, acceptedKeys: string[]): Promise<C.PlayerResult<C.ApproveRequestResult>> {
  if (isPlayerAccessMock()) {
    (await mockStore()).requests[consentRequestId] = "accepted";
    return { ok: true, data: { status: "accepted", invoiceIds: [], payPath: "/parent/invoices" } };
  }
  return run(() => A.approveRequest({ consentRequestId, acceptedKeys }));
}

/**
 * Decline a request. `note` is the optional message to the player; it is
 * forwarded once stream A's declineRequest accepts it (contract request in
 * docs/audit/2026-12-20/fixes/WAVE2-player-parent.md).
 */
export async function declinePlayerRequest(consentRequestId: string, note: string | null): Promise<C.PlayerResult> {
  void note;
  if (isPlayerAccessMock()) {
    (await mockStore()).requests[consentRequestId] = "declined";
    return { ok: true, data: undefined };
  }
  return run(() => A.declineRequest(consentRequestId));
}

export async function savePlayerPortalSettings(input: C.PlayerPortalSettingsInput): Promise<C.PlayerResult<C.PlayerPortalSettings>> {
  if (isPlayerAccessMock()) {
    const s = await mockStore();
    const floor = s.settings?.approvalAgeFloor ?? 0;
    if (input.approvalAge < floor) {
      const t = await getTranslations();
      return { ok: false, code: "APPROVAL_AGE_BELOW_FLOOR", error: t("playerAccess.settings.belowFloor", { floor }) };
    }
    s.settings = { featureEnabled: true, approvalAgeFloor: floor, ...input };
    return { ok: true, data: s.settings };
  }
  return run(() => A.updatePlayerPortalSettings(input));
}
