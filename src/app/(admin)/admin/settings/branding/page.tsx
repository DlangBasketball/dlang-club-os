import { ErrorState } from "@/components/ui";
import { getTranslations } from "@/lib/i18n/server";
import { getClubSettings } from "@/lib/data/settings";
import { VenuesEditor } from "@/components/admin/settings-forms";
import { getSessionUser } from "@/lib/auth/get-user";
import { createAdminClient } from "@/lib/supabase/admin";
import { asPlatform } from "@/lib/platform/types";
import { rowToTenant } from "@/lib/tenant/normalize";
import type { PublicTenantRow } from "@/lib/tenant/types";
import { BrandingEditor, type PlatformInfo } from "./branding-editor";

export const metadata = { title: "Branding" };

export default async function BrandingPage() {
  const me = await getSessionUser();
  if (!me?.orgId) return <ErrorState title={(await getTranslations())("settingsLayout.unavailable")} message={(await getTranslations())("settingsLayout.loadFailed")} />;

  const admin = createAdminClient();
  // Plan and status come from subscriptions, the single plan source (SCALE-12);
  // organizations.plan is a legacy mirror, dropped in the contract step.
  const [{ data: org }, s, { data: sub }] = await Promise.all([
    admin
      .from("organizations")
      .select("id,slug,name,custom_domain,branding,terminology,sport,country,default_locale,supported_locales,currency,timezone,status,data_region")
      .eq("id", me.orgId)
      .maybeSingle(),
    getClubSettings(),
    asPlatform(admin).from("subscriptions").select("plan_code,status").eq("org_id", me.orgId).maybeSingle(),
  ]);
  if (!org) return <ErrorState title={(await getTranslations())("settingsLayout.unavailable")} message={(await getTranslations())("settingsLayout.loadFailed")} />;

  const tenant = rowToTenant(org as unknown as PublicTenantRow, "default");
  const platform: PlatformInfo = {
    slug: org.slug,
    customDomain: org.custom_domain ?? null,
    plan: sub?.plan_code ?? "—",
    status: sub?.status ?? org.status ?? "—",
    dataRegion: org.data_region ?? "eu",
    rootDomain: process.env.PLATFORM_ROOT_DOMAIN ?? process.env.NEXT_PUBLIC_PLATFORM_ROOT_DOMAIN ?? null,
  };
  const canEdit = me.roles.includes("admin");

  return (
    <div className="space-y-6">
      <BrandingEditor tenant={tenant} platform={platform} canEdit={canEdit} />
      {s && <VenuesEditor s={s} />}
    </div>
  );
}
