"use client";

import * as React from "react";
import { useRouter } from "next/navigation";
import { Monitor, Moon, Sun } from "lucide-react";
import { useT } from "@/lib/i18n/client";
import { THEME_COOKIE, THEME_COOKIE_MAX_AGE, THEME_PREFERENCES, parseThemePreference, type ThemePreference } from "@/lib/theme/preference";
import { cn } from "@/lib/utils";

const ICON: Record<ThemePreference, React.ComponentType<{ className?: string }>> = { system: Monitor, dark: Moon, light: Sun };

/** Current preference as rendered by the root layout (data-theme-pref on <html>). */
function currentPreference(): ThemePreference | null {
  return typeof document === "undefined" ? null : parseThemePreference(document.documentElement.dataset.themePref);
}

/**
 * Colour-theme switcher (UX-18): System / Dark / Light. Stores the choice in
 * a cookie and re-renders on the server, which applies the scheme to <html>
 * (no flash on later page loads). Without a choice the club's palette applies.
 *  - variant "compact": icon button for headers (native select on top, so it
 *    stays keyboard and screen-reader accessible)
 *  - variant "select": labelled select for the account page
 */
export function ThemeSwitcher({ variant = "compact", className, fallback = "dark" }: {
  variant?: "compact" | "select";
  className?: string;
  /** Shown as selected when the user has not chosen yet (the club's palette). */
  fallback?: ThemePreference;
}) {
  const t = useT();
  const router = useRouter();
  const id = React.useId();
  const [pending, startTransition] = React.useTransition();
  // Server and first client render agree on the fallback; the stored choice is read after mount.
  const [value, setValue] = React.useState<ThemePreference>(fallback);
  React.useEffect(() => {
    const cur = currentPreference();
    if (cur) setValue(cur);
    else setValue(document.documentElement.dataset.theme === "light" ? "light" : "dark");
  }, []);

  function change(next: ThemePreference) {
    setValue(next);
    const secure = location.protocol === "https:" ? "; Secure" : "";
    document.cookie = `${THEME_COOKIE}=${next}; Path=/; Max-Age=${THEME_COOKIE_MAX_AGE}; SameSite=Lax${secure}`;
    document.documentElement.dataset.themePref = next;
    startTransition(() => router.refresh());
  }

  const Icon = ICON[value];
  const options = THEME_PREFERENCES.map((p) => <option key={p} value={p} className="bg-bg-secondary text-ink">{t(`themePreference.${p}`)}</option>);

  if (variant === "select") {
    return (
      <div className={cn("space-y-1.5", className)}>
        <label htmlFor={`${id}-theme`} className="text-sm font-medium text-text">{t("themePreference.label")}</label>
        <div className="relative flex items-center">
          <Icon className="pointer-events-none absolute start-3 h-4 w-4 text-text-muted" aria-hidden />
          <select id={`${id}-theme`} value={value} disabled={pending} onChange={(e) => change(e.target.value as ThemePreference)}
            aria-describedby={`${id}-hint`}
            className="h-11 w-full max-w-xs cursor-pointer rounded-md border border-border bg-surface-input ps-9 pe-3 text-sm text-text focus-visible:outline-none focus-visible:shadow-focus">
            {options}
          </select>
        </div>
        <p id={`${id}-hint`} className="text-xs text-text-muted">{t("themePreference.hint")}</p>
      </div>
    );
  }

  return (
    <span className={cn("relative inline-flex h-9 w-9 items-center justify-center rounded-md text-ink-3 transition-colors hover:text-ink focus-within:shadow-focus", pending && "opacity-60", className)}
      title={t("themePreference.label")}>
      <Icon className="h-4 w-4" aria-hidden />
      <select value={value} disabled={pending} onChange={(e) => change(e.target.value as ThemePreference)}
        aria-label={t("themePreference.label")}
        className="absolute inset-0 h-full w-full cursor-pointer appearance-none opacity-0">
        {options}
      </select>
    </span>
  );
}
