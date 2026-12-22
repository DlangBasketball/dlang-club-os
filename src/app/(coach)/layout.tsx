import { requireArea } from "@/lib/auth/get-user";
import { AppShell } from "@/components/layout/app-shell";
import { getMyOrgs } from "@/lib/family/orgs";
import { getNavNotifications } from "@/lib/data/notifications";
import { getMyCoachPhoto } from "@/lib/data/coaches";
import { AlertBanner } from "@/components/messaging/alerts";
import { getBannerAlerts } from "@/lib/messaging/data";
import { operationsHiddenHrefs } from "@/lib/operations/nav";
import { upgradeNav } from "@/lib/upgrades/nav";
import { FeatureGate } from "@/components/upgrades/feature-gate";
import { alumniHiddenHrefs } from "@/lib/alumni/data";
import { ScopedI18nProvider } from "@/lib/i18n/scoped-provider";
import { getOrgEntitlements } from "@/lib/platform/org-entitlements";
import { StaffReadOnlyNotice } from "@/components/billing/subscription-banner";
import { CoachOfflineLayer } from "@/components/attendance/offline/coach-offline-layer";
import { isOfflineSnapshotRequest } from "@/lib/attendance/offline/snapshot-server";

export default async function CoachGroupLayout({
  children,
}: {
  children: React.ReactNode;
}) {
  const user = await requireArea("coach", ["coach", "admin"]);
  // Offline copies (N20) never carry notifications.
  const snapshot = await isOfflineSnapshotRequest();
  const [notifs, me, alerts, opsHidden, orgs, upg, alumniHidden] = await Promise.all([snapshot ? Promise.resolve({ items: [], unread: 0 }) : getNavNotifications(), getMyCoachPhoto(user.id).catch(() => null), getBannerAlerts(user), operationsHiddenHrefs(user), getMyOrgs(), upgradeNav(user, "coach"), alumniHiddenHrefs(user)]);
  // Read-only club (trial ended / payment overdue): coaches keep reading their
  // data and are told why new sessions cannot be created (roadmap N22).
  const billing = user.orgId ? await getOrgEntitlements(user.orgId) : null;
  // Client catalog for this route group only (PERF-05).
  return (
    <ScopedI18nProvider scope="coach">
      <AppShell navKey="coach" user={user} orgs={orgs} notifications={{ data: notifs }} profilePhotoUrl={me ? me.photoUrl : undefined} hiddenHrefs={[...opsHidden, ...upg.hidden, ...alumniHidden]}>
        {billing && <StaffReadOnlyNotice state={billing} />}
        <CoachOfflineLayer userId={user.id} />
        <AlertBanner alerts={alerts} />
        <FeatureGate feature="coach_app" area="coach">{children}</FeatureGate>
      </AppShell>
    </ScopedI18nProvider>
  );
}
