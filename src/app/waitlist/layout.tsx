import { ScopedI18nProvider } from "@/lib/i18n/scoped-provider";

/**
 * Public booking / registration flows share one client catalog scope
 * ("flows", PERF-05): only the keys these pages' client components use are
 * serialised, not the whole catalog. Pages may still render a nested
 * provider with the club's own locale context (getI18n().messages).
 */
export default function WaitlistLayout({ children }: { children: React.ReactNode }) {
  return <ScopedI18nProvider scope="flows">{children}</ScopedI18nProvider>;
}
