import { redirect } from "next/navigation";
import { requireAuth } from "@/lib/auth/get-user";
import { hasAnyRole, homeForRoles } from "@/lib/auth/roles";
import { AppShell } from "@/components/layout/app-shell";
import { AccountStateScreen } from "@/components/player/account-state-screen";
import { playerHiddenHrefs } from "@/components/player/view";
import { getMyOrgs } from "@/lib/family/orgs";
import { getNavNotifications } from "@/lib/data/notifications";
import { getI18n } from "@/lib/i18n/server";
import { portalAccount } from "../_lib/load";

/**
 * Player portal (/player): an athlete's own login. Same mobile shell as the
 * parent and coach apps. Only the `player` role enters (derived from
 * athletes.player_profile_id, never a staff role); other roles are sent to
 * their own home. The player RPCs re-check on the server, and the portal
 * never shows guardian contacts, medical data, staff notes or money.
 *
 * Player portal flag (`player_portal`, spec 2026-12-player-portal): when on,
 * a pending or revoked account sees only the full-screen state (no data is
 * readable anyway: current_player_athlete_id() requires an active account),
 * and the nav gains Schedule, Book, Messages, Team and Account. Flag off: the
 * classic four tabs, unchanged.
 */
export default async function PlayerAppLayout({ children }: { children: React.ReactNode }) {
  const user = await requireAuth();
  const account = await portalAccount();
  if (account && account.status !== "active") {
    const { t } = await getI18n();
    return <AccountStateScreen state={account.status} firstName={account.firstName} t={t} />;
  }
  if (!hasAnyRole(user.roles, ["player"])) redirect(homeForRoles(user.roles));

  const [notifs, orgs] = await Promise.all([getNavNotifications(), getMyOrgs()]);
  return (
    <AppShell navKey="player" user={user} orgs={orgs} notifications={{ data: notifs }} hiddenHrefs={playerHiddenHrefs(!!account, account)}>
      {children}
    </AppShell>
  );
}
