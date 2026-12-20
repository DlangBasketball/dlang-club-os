import { PageHeader, Card, CardHeader, CardTitle, CardBody, ErrorState } from "@/components/ui";
import { getAccount } from "@/lib/data/parent";
import { PrivacyTools } from "@/components/parent/privacy-tools";
import { ContactForm } from "@/components/parent/contact-form";
import { LanguagePreferenceCard } from "@/components/i18n/language-preference-card";
import { getTranslations } from "@/lib/i18n/server";
import { ThemeSwitcher } from "@/components/theme/theme-switcher";

export default async function ParentAccountPage() {
  const [{ data, error }, t] = await Promise.all([getAccount(), getTranslations()]);
  if (error) return (<div className="animate-fade-up"><PageHeader title={t("parentAccount.shortTitle")} /><ErrorState title={t("parentAccount.loadError")} message={error} /></div>);
  const { profile, family } = data!;
  return (
    <div className="animate-fade-up space-y-6">
      <PageHeader title={t("parentAccount.title")} description={t("parentAccount.description")} />
      <Card>
        <CardHeader><CardTitle>{t("parentAccount.contactTitle")}</CardTitle></CardHeader>
        <CardBody>
          <ContactForm
            fullName={profile.fullName ?? ""} email={profile.email} profilePhone={profile.phone ?? ""}
            familyId={family?.id ?? null} familyPhone={family?.phone ?? ""} familyAddress={family?.address ?? ""} contactEmail={family?.contactEmail ?? ""}
          />
        </CardBody>
      </Card>
      <LanguagePreferenceCard />
      <Card>
        <CardHeader><CardTitle>{t("themePreference.cardTitle")}</CardTitle></CardHeader>
        <CardBody><ThemeSwitcher variant="select" /></CardBody>
      </Card>
      <PrivacyTools />
    </div>
  );
}
