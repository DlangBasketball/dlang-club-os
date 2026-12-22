import "server-only";
import type * as C from "./contract";

/** Player portal loaders (contract: ./contract.ts PlayerDataApi). Stubs until stream A lands the implementation. */

// eslint-disable-next-line @typescript-eslint/no-unused-vars
export async function getPlayerAccountState(): Promise<C.PlayerAccountState> {
  throw new Error("NOT_IMPLEMENTED");
}

// eslint-disable-next-line @typescript-eslint/no-unused-vars
export async function getPlayerHome(): Promise<C.PlayerHome | null> {
  throw new Error("NOT_IMPLEMENTED");
}

// eslint-disable-next-line @typescript-eslint/no-unused-vars
export async function getPlayerWeek(from?: string, days?: number): Promise<C.PlayerWeek | null> {
  throw new Error("NOT_IMPLEMENTED");
}

// eslint-disable-next-line @typescript-eslint/no-unused-vars
export async function getPlayerTeamRoster(teamId: string): Promise<C.PlayerRosterRow[]> {
  throw new Error("NOT_IMPLEMENTED");
}

// eslint-disable-next-line @typescript-eslint/no-unused-vars
export async function listPlayerCamps(): Promise<C.PlayerCampOffer[]> {
  throw new Error("NOT_IMPLEMENTED");
}

// eslint-disable-next-line @typescript-eslint/no-unused-vars
export async function getPlayerTrainingCatalog(): Promise<C.PlayerTrainingCatalog | null> {
  throw new Error("NOT_IMPLEMENTED");
}

// eslint-disable-next-line @typescript-eslint/no-unused-vars
export async function listPlayerRequests(): Promise<C.PlayerRequest[]> {
  throw new Error("NOT_IMPLEMENTED");
}

// eslint-disable-next-line @typescript-eslint/no-unused-vars
export async function listPlayerThreads(): Promise<C.PlayerThreadSummary[]> {
  throw new Error("NOT_IMPLEMENTED");
}

// eslint-disable-next-line @typescript-eslint/no-unused-vars
export async function getPlayerThread(conversationId: string): Promise<C.PlayerThread | null> {
  throw new Error("NOT_IMPLEMENTED");
}

// eslint-disable-next-line @typescript-eslint/no-unused-vars
export async function listPlayerContacts(): Promise<C.PlayerContact[]> {
  throw new Error("NOT_IMPLEMENTED");
}

// eslint-disable-next-line @typescript-eslint/no-unused-vars
export async function listGuardianPlayerAccounts(): Promise<C.GuardianPlayerAccount[]> {
  throw new Error("NOT_IMPLEMENTED");
}

// eslint-disable-next-line @typescript-eslint/no-unused-vars
export async function listPlayerDevices(athleteId: string): Promise<C.PlayerDevice[]> {
  throw new Error("NOT_IMPLEMENTED");
}

// eslint-disable-next-line @typescript-eslint/no-unused-vars
export async function listGuardianRequests(): Promise<C.GuardianRequest[]> {
  throw new Error("NOT_IMPLEMENTED");
}

// eslint-disable-next-line @typescript-eslint/no-unused-vars
export async function getPlayerAccountByToken(token: string): Promise<C.PlayerAccountTokenView | null> {
  throw new Error("NOT_IMPLEMENTED");
}

// eslint-disable-next-line @typescript-eslint/no-unused-vars
export async function getPlayerPortalSettings(): Promise<C.PlayerPortalSettings | null> {
  throw new Error("NOT_IMPLEMENTED");
}

// eslint-disable-next-line @typescript-eslint/no-unused-vars
export async function getQuietHoursNotice(conversationId: string): Promise<C.QuietHoursNotice> {
  throw new Error("NOT_IMPLEMENTED");
}
