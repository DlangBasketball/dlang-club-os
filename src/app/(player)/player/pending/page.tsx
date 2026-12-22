import { redirect } from "next/navigation";
import { requireAuth } from "@/lib/auth/get-user";
import { homeForRoles } from "@/lib/auth/roles";
import { AccountStateScreen } from "@/components/player/account-state-screen";
import { getI18n } from "@/lib/i18n/server";
import { portalAccount } from "../_lib/load";

export async function generateMetadata() {
  const { t } = await getI18n();
  return { title: t("playerPortal.state.metaTitle") };
}

/**
 * /player/pending: where a player login lands while its account is pending
 * (waiting for a guardian's approval) or revoked (paused by a guardian).
 * Needs a session but not the `player` role, which a pending login may not
 * hold yet. An active account goes straight to the portal.
 */
export default async function PlayerPendingPage() {
  const user = await requireAuth();
  const account = await portalAccount();
  if (!account) redirect(homeForRoles(user.roles));
  if (account.status === "active") redirect("/player/home");
  const { t } = await getI18n();
  return <AccountStateScreen state={account.status} firstName={account.firstName} t={t} checkHref="/player/pending" />;
}
