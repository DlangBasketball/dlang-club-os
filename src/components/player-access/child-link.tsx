import Link from "next/link";
import { ChevronRight, Smartphone } from "lucide-react";
import { Badge } from "@/components/ui";
import { getTranslations } from "@/lib/i18n/server";
import { loadGuardianAccounts, playerPortalOn } from "./load";

const TONE = { none: "neutral", pending: "warning", active: "success", revoked: "danger" } as const;

/**
 * Entry on the child page: "Player app" with the login status, linking to
 * /parent/children/[id]/player. Nothing when the club does not have
 * `player_portal` or the child is not the guardian's own (linked relatives).
 */
export async function PlayerAccessChildLink({ athleteId }: { athleteId: string }) {
  if (!(await playerPortalOn())) return null;
  const [t, res] = await Promise.all([getTranslations(), loadGuardianAccounts()]);
  const a = res.data?.find((x) => x.athleteId === athleteId);
  if (!a) return null;
  return (
    <Link href={`/parent/children/${athleteId}/player`} data-testid="child-player-link"
      className="section-card flex min-h-14 items-center gap-3 px-5 py-3 transition-colors hover:border-brand-primary">
      <Smartphone className="h-5 w-5 shrink-0 text-brand-primary" aria-hidden />
      <span className="min-w-0 flex-1">
        <span className="block text-sm font-semibold text-text">{t("playerAccess.common.playerApp")}</span>
        <span className="block truncate text-xs text-text-muted">{t("playerAccess.pair.title")}</span>
      </span>
      <Badge tone={TONE[a.status]} dot>{t(`playerAccess.common.status.${a.status}`)}</Badge>
      <ChevronRight className="h-4 w-4 shrink-0 text-text-muted" aria-hidden />
    </Link>
  );
}
