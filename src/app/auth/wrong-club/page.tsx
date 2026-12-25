import type { Metadata } from "next";
import { redirect } from "next/navigation";
import { Building2 } from "lucide-react";
import { Button, Card, CardBody, buttonVariants } from "@/components/ui";
import { BrandMark } from "@/components/layout/brand-mark";
import { getSessionUser, postLoginDestination } from "@/lib/auth/get-user";
import { getI18n } from "@/lib/i18n/server";
import { createClient } from "@/lib/supabase/server";
import { getTenant } from "@/lib/tenant/server";
import { decideHostAccess } from "@/lib/tenant/host-guard";
import { headers } from "next/headers";
import { TENANT_HOST_HEADER, normalizeHost } from "@/lib/tenant/host";
import { tenantBaseUrl, tenantLink } from "@/lib/tenant/url";
import { SwitchClubButton } from "./switch-club-button";

export const metadata: Metadata = { robots: { index: false } };
export const dynamic = "force-dynamic";

/**
 * SCALE-04: the signed-in account belongs to another club than the one this
 * host (subdomain / custom domain) names. Nothing of the account's club is
 * shown here except its name. Offers: switch to this club (only when the
 * person is an active member of it), open their own club's address, sign out.
 */
export default async function WrongClubPage() {
  const me = await getSessionUser();
  if (!me) redirect("/login");
  const tenant = await getTenant();
  const decision = decideHostAccess({ sessionOrgId: me.orgId, tenant });
  if (decision.kind === "ok") redirect(postLoginDestination(me));

  const { t } = await getI18n();
  const db = await createClient();
  const [{ data: own }, { data: membership }] = await Promise.all([
    db.from("organizations").select("name,slug,custom_domain").eq("id", me.orgId as string).maybeSingle(),
    db.from("org_memberships").select("org_id").eq("profile_id", me.id).eq("org_id", decision.hostOrgId).eq("status", "active").maybeSingle(),
  ]);
  const o = own as { name?: string | null; slug?: string | null; custom_domain?: string | null } | null;
  const ownName = o?.name ?? "";
  const ownBase = tenantBaseUrl({ slug: o?.slug, customDomain: o?.custom_domain });
  const ownHost = (() => {
    try {
      return ownBase ? normalizeHost(new URL(ownBase).host) : null;
    } catch {
      return null;
    }
  })();
  const h = await headers();
  const here = normalizeHost(h.get(TENANT_HOST_HEADER) ?? h.get("host"));
  const showOwn = Boolean(ownBase) && ownHost !== here;

  return (
    <div className="mx-auto flex min-h-dvh max-w-md flex-col justify-center gap-6 px-4">
      <BrandMark />
      <Card><CardBody className="space-y-4 py-6">
        <div className="flex items-center gap-2 text-brand-primary">
          <Building2 className="h-5 w-5" aria-hidden />
          <h1 className="font-display text-xl text-text">{t("hostGuard.title")}</h1>
        </div>
        <p className="text-sm text-text-secondary">
          {ownName ? t("hostGuard.body", { own: ownName, host: tenant.name }) : t("hostGuard.bodyNoName", { host: tenant.name })}
        </p>
        <div className="flex flex-wrap gap-2">
          {membership && (
            <SwitchClubButton orgId={decision.hostOrgId} label={t("hostGuard.switch", { host: tenant.name })} />
          )}
          {showOwn && (
            <a href={tenantLink(ownBase, "/")} className={buttonVariants({ variant: "secondary" })}>
              {ownName ? t("hostGuard.openOwn", { own: ownName }) : t("hostGuard.openOwnNoName")}
            </a>
          )}
          <form action="/auth/signout" method="post">
            <Button type="submit" variant="ghost">{t("hostGuard.signOut")}</Button>
          </form>
        </div>
      </CardBody></Card>
    </div>
  );
}
