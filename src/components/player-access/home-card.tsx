import Link from "next/link";
import { BellRing, Inbox, ShieldQuestion } from "lucide-react";
import { SectionCard } from "@/components/athletic/section-card";
import { Button } from "@/components/ui";
import { getTranslations } from "@/lib/i18n/server";
import { ApproveAccountButton } from "./account-actions";
import { loadGuardianAccounts, loadGuardianRequests, playerPortalOn } from "./load";
import { isRecentNotice } from "./rules";

/**
 * Parent home: one card per child whose player login waits for approval
 * (under the approval age), a notice for a new 12-17 login (with the way to
 * revoke) and the number of camp / training requests waiting. Renders nothing
 * when the club does not have `player_portal` or nothing is waiting, so the
 * parent home is unchanged with the flag off. Errors stay silent here (the
 * dedicated pages show them).
 */
export async function PlayerAccessHomeCard() {
  if (!(await playerPortalOn())) return null;
  const [t, accounts, requests] = await Promise.all([getTranslations(), loadGuardianAccounts(), loadGuardianRequests()]);
  const list = accounts.data ?? [];
  const pending = list.filter((a) => a.status === "pending");
  const notices = list.filter((a) => isRecentNotice(a));
  const open = (requests.data ?? []).filter((r) => r.status === "pending").length;
  if (!pending.length && !notices.length && !open) return null;

  return (
    <div className="space-y-4" data-testid="player-access-home">
      {pending.map((a) => (
        <SectionCard key={a.athleteId} title={t("playerAccess.card.approveTitle", { child: a.firstName })} icon={<ShieldQuestion />} className="border-brand-primary/40">
          <p className="text-sm text-text-secondary">{t("playerAccess.card.approveBody", { child: a.firstName })}</p>
          <div className="mt-3 flex flex-wrap items-start gap-2">
            <ApproveAccountButton athleteId={a.athleteId} child={a.firstName} />
            <Link href={`/parent/children/${a.athleteId}/player`}><Button variant="ghost">{t("playerAccess.card.review")}</Button></Link>
          </div>
        </SectionCard>
      ))}
      {notices.map((a) => (
        <SectionCard key={a.athleteId} title={t("playerAccess.card.noticeTitle", { child: a.firstName })} icon={<BellRing />}
          link={{ href: `/parent/children/${a.athleteId}/player`, label: t("playerAccess.card.setupLink") }}>
          <p className="text-sm text-text-secondary">{t("playerAccess.card.noticeBody")}</p>
        </SectionCard>
      ))}
      {open > 0 && (
        <SectionCard title={t("playerAccess.card.requestsTitle", { count: open })} icon={<Inbox />}
          link={{ href: "/parent/requests", label: t("playerAccess.card.requestsLink") }} />
      )}
    </div>
  );
}
