import { PageHeader } from "@/components/ui";
import { FamilyForm } from "@/components/family/family-form";
import { getTranslations } from "@/lib/i18n/server";

export default async function NewFamilyPage() {
  const t = await getTranslations();
  return (
    <div className="animate-fade-up">
      <PageHeader title={t("adminPeople.newFamilyTitle")} description={t("adminPeople.newFamilyDescription")} />
      <FamilyForm />
    </div>
  );
}
