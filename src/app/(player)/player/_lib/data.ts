import "server-only";
import * as real from "@/lib/player/data";

/** The player portal loaders the pages use (stream A, src/lib/player/data.ts). */
export const playerData = {
  getPlayerAccountState: () => real.getPlayerAccountState(),
  getPlayerHome: () => real.getPlayerHome(),
  getPlayerWeek: (from?: string, days?: number) => real.getPlayerWeek(from, days),
  getPlayerTeamRoster: (teamId: string) => real.getPlayerTeamRoster(teamId),
  listPlayerCamps: () => real.listPlayerCamps(),
  getPlayerTrainingCatalog: () => real.getPlayerTrainingCatalog(),
  listPlayerRequests: () => real.listPlayerRequests(),
  getPlayerSelfBookingStatus: () => real.getPlayerSelfBookingStatus(),
  getPlayerPtAvailability: (serviceId: string, fromDate?: string | null, days?: number) => real.getPlayerPtAvailability(serviceId, fromDate, days),
  listPlayerThreads: () => real.listPlayerThreads(),
  getPlayerThread: (id: string) => real.getPlayerThread(id),
  listPlayerContacts: () => real.listPlayerContacts(),
};
