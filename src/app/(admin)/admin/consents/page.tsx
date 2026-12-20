import { PageHeader } from "@/components/ui";
import { listConsentForms } from "@/lib/data/consents-admin";
import { ConsentManager } from "@/components/admin/consent-manager";
import { getTranslations } from "@/lib/i18n/server";

export default async function AdminConsentsPage() {
  const [forms, t] = await Promise.all([listConsentForms(), getTranslations()]);
  return (
    <div className="animate-fade-up">
      <PageHeader title={t("adminConsents.title")} description={t("adminConsents.description")} />
      <ConsentManager forms={forms} />
    </div>
  );
}
