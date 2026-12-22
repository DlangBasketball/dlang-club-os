"use client";
import Link from "next/link";
import { usePathname } from "next/navigation";
import { cn } from "@/lib/utils";
import { useT } from "@/lib/i18n/client";

const TABS: { href: string; label?: string; labelKey?: "appSettings.tab" | "website.admin.tab" | "languageSettings.tab" | "billing.entities.tab" | "billing.seasons.tab" | "sportPacks.settings.tab" | "authFlows.security.tab" | "playerAccess.settings.tab" }[] = [
  { href: "/admin/settings", label: "Club profile" },
  { href: "/admin/settings/branding", label: "Branding & venues" },
  { href: "/admin/settings/app", labelKey: "appSettings.tab" },
  { href: "/admin/settings/languages", labelKey: "languageSettings.tab" },
  { href: "/admin/settings/sport-packs", labelKey: "sportPacks.settings.tab" },
  { href: "/admin/settings/billing", label: "Billing & tax" },
  { href: "/admin/settings/billing-entities", labelKey: "billing.entities.tab" },
  { href: "/admin/settings/seasons", labelKey: "billing.seasons.tab" },
  { href: "/admin/settings/payments", label: "Online payments" },
  { href: "/admin/settings/website", labelKey: "website.admin.tab" },
  { href: "/admin/settings/staff", label: "Staff & roles" },
  { href: "/admin/settings/security", labelKey: "authFlows.security.tab" },
  { href: "/admin/settings/player-app", labelKey: "playerAccess.settings.tab" },
  { href: "/admin/settings/notifications", label: "Templates" },
  { href: "/admin/settings/privacy", label: "Privacy & data" },
  { href: "/admin/settings/audit", label: "Audit log" },
];

export function SettingsNav() {
  const pathname = usePathname();
  const tr = useT();
  return (
    <nav className="mb-6 flex flex-wrap gap-1 border-b border-line">
      {TABS.map((t) => {
        const active = pathname === t.href || (t.href === "/admin/settings/website" && pathname.startsWith(`${t.href}/`));
        return (
          <Link key={t.href} href={t.href as never}
            className={cn("rounded-t-md border-b-2 px-3 py-2 text-sm transition-colors", active ? "border-maroon text-ink" : "border-transparent text-ink-3 hover:text-ink")}>
            {t.labelKey ? tr(t.labelKey) : t.label}
          </Link>
        );
      })}
    </nav>
  );
}
