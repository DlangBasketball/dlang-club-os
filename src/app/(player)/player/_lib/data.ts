import "server-only";
import * as real from "@/lib/player/data";
import * as M from "./mock";

/**
 * The player portal loaders the pages use: stream A's implementations
 * (src/lib/player/data.ts), or the development preview data when
 * PLAYER_PORTAL_UI_MOCK=1 outside production (./mock.ts).
 */
export const playerData = {
  getPlayerAccountState: () => (M.mockOn() ? M.mockAccountState() : real.getPlayerAccountState()),
  getPlayerHome: async () => {
    if (!M.mockOn()) return real.getPlayerHome();
    const account = await M.mockAccountState();
    if (!account.linked || account.status !== "active") return null;
    const threads = M.mockThreads();
    return {
      account,
      week: await M.mockWeek(),
      messages: { unread: threads.reduce((n, x) => n + x.unread, 0), threads },
      camps: M.mockCamps(),
      trainingSlots: M.mockTraining().slots,
      requests: M.mockRequests(),
    };
  },
  getPlayerWeek: (from?: string, days?: number) => (M.mockOn() ? M.mockWeek(from, days) : real.getPlayerWeek(from, days)),
  getPlayerTeamRoster: async (teamId: string) => {
    if (!M.mockOn()) return real.getPlayerTeamRoster(teamId);
    const a = await M.mockAccountState();
    return M.mockRoster(teamId, a.linked ? a.athleteId : "me");
  },
  listPlayerCamps: async () => (M.mockOn() ? M.mockCamps() : real.listPlayerCamps()),
  getPlayerTrainingCatalog: async () => (M.mockOn() ? M.mockTraining() : real.getPlayerTrainingCatalog()),
  listPlayerRequests: async () => (M.mockOn() ? M.mockRequests() : real.listPlayerRequests()),
  listPlayerThreads: async () => (M.mockOn() ? M.mockThreads() : real.listPlayerThreads()),
  getPlayerThread: async (id: string) => (M.mockOn() ? M.mockThread(id) : real.getPlayerThread(id)),
  listPlayerContacts: async () => (M.mockOn() ? M.mockContacts() : real.listPlayerContacts()),
};
