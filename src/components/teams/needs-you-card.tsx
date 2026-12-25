import Link from "next/link";
import { ChevronRight, Inbox } from "lucide-react";
import { Badge, Card, CardBody } from "@/components/ui";
import { getTranslations } from "@/lib/i18n/server";
import { getTeamRequestCount } from "@/lib/data/team-requests";
import { getPlacementQueue } from "@/lib/data/team-placement";

/** Home card: team requests waiting for a decision + players who need a team (hidden when both are zero). */
export async function NeedsYouCard({ href }: { href: string }) {
  const [t, requests, placement] = await Promise.all([getTranslations(), getTeamRequestCount(), getPlacementQueue()]);
  const needTeam = placement.items.length;
  if (!requests && !needTeam) return null;
  return (
    <Link href={href} className="block">
      <Card className="border-brand-primary/40 transition hover:border-brand-primary">
        <CardBody className="flex items-center justify-between gap-3">
          <span className="flex items-center gap-3">
            <Inbox className="h-5 w-5 text-brand-primary" aria-hidden />
            <span>
              <span className="block font-medium text-text">{t("teamRequests.staff.title")}</span>
              <span className="mt-1 flex flex-wrap gap-1.5 text-xs">
                {requests > 0 && <Badge tone="warning">{t("teamRequests.staff.count", { count: requests })}</Badge>}
                {needTeam > 0 && <Badge tone="warning">{t("teamPlacement.count", { count: needTeam })}</Badge>}
              </span>
            </span>
          </span>
          <ChevronRight className="h-4 w-4 text-text-muted" aria-hidden />
        </CardBody>
      </Card>
    </Link>
  );
}
