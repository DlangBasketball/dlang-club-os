import { featureLayout } from "@/components/upgrades/feature-gate";
import { ScopedI18nProvider } from "@/lib/i18n/scoped-provider";

/** Locked module -> hidden for families (src/lib/upgrades/catalog.ts). */
const Gate = featureLayout("selection_programs", "parent");

/** Section client catalog (PERF-wave1): only this section's translations on top of the parent shell's. */
export default function Layout({ children }: { children: React.ReactNode }) {
  return (
    <ScopedI18nProvider scope="parent" section="programmes">
      <Gate>{children}</Gate>
    </ScopedI18nProvider>
  );
}
