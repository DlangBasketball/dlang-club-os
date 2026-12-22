import { ScopedI18nProvider } from "@/lib/i18n/scoped-provider";

/** Section client catalog (PERF-wave1): only this section's translations on top of the parent shell's. */
export default function Layout({ children }: { children: React.ReactNode }) {
  return <ScopedI18nProvider scope="parent" section="club-programmes">{children}</ScopedI18nProvider>;
}
