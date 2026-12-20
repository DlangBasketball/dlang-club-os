import { PageHeader } from "@/components/ui";
import { SettingsNav } from "@/components/admin/settings-nav";
import { getTranslations } from "@/lib/i18n/server";

export default async function SettingsLayout({ children }: { children: React.ReactNode }) {
  const t = await getTranslations();
  return (
    <div className="animate-fade-up">
      <PageHeader title={t("settingsLayout.title")} description={t("settingsLayout.description")} />
      <SettingsNav />
      {children}
    </div>
  );
}
