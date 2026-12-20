import { PageHeader } from "@/components/ui";
import { listAllDocuments, documentTargets } from "@/lib/data/documents";
import { DocumentManager } from "@/components/admin/document-manager";
import { getTranslations } from "@/lib/i18n/server";

export default async function AdminDocumentsPage() {
  const [docs, targets, t] = await Promise.all([listAllDocuments(), documentTargets(), getTranslations()]);
  return (
    <div className="animate-fade-up">
      <PageHeader title={t("adminDocuments.title")} description={t("adminDocuments.description")} />
      <DocumentManager docs={docs} targets={targets} />
    </div>
  );
}
