"use client";

import * as React from "react";
import { usePathname, useRouter } from "next/navigation";
import { ChevronLeft } from "lucide-react";
import { useT } from "@/lib/i18n/client";
import { cn } from "@/lib/utils";

/** Home page of each signed-in area: no back button there. */
const AREA_HOME: Record<string, string> = {
  admin: "/admin/dashboard",
  coach: "/coach",
  parent: "/parent/home",
  player: "/player/home",
  platform: "/platform",
};

/** Where "back" goes when there is no in-app history: the parent path, else the area home. */
export function backTarget(pathname: string): string | null {
  const parts = pathname.split("/").filter(Boolean);
  const area = parts[0] ?? "";
  const home = AREA_HOME[area] ?? "/";
  if (!parts.length || pathname === home || (parts.length === 1 && area in AREA_HOME)) return null;
  return parts.length > 2 ? `/${parts.slice(0, -1).join("/")}` : home;
}

/**
 * One back chevron in the app header on every page except an area's home.
 * Goes to the previous in-app page (keeps filters and scroll), or up one level
 * when the page was opened directly (link, bookmark, notification).
 */
export function BackButton({ className }: { className?: string }) {
  const t = useT();
  const router = useRouter();
  const pathname = usePathname() ?? "/";
  const target = backTarget(pathname);
  if (!target) return null;
  const onClick = () => {
    let inApp = false;
    try {
      inApp = window.history.length > 1 && !!document.referrer && new URL(document.referrer).origin === window.location.origin;
    } catch { inApp = false; }
    if (inApp) router.back();
    else router.push(target);
  };
  return (
    <button
      type="button"
      onClick={onClick}
      aria-label={t("common.back")}
      title={t("common.back")}
      className={cn(
        "inline-flex h-11 min-w-11 items-center justify-center gap-1 rounded-md pl-1 pr-2 text-sm font-semibold text-text hover:bg-surface-elevated focus-visible:outline-none",
        className,
      )}
    >
      <ChevronLeft className="h-5 w-5" aria-hidden />
      <span className="hidden sm:inline">{t("common.back")}</span>
    </button>
  );
}
