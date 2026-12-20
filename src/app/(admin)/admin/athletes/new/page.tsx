import Link from "next/link";
import { PageHeader, Card, CardBody, EmptyState } from "@/components/ui";
import { AthleteForm } from "@/components/athlete/athlete-form";
import { listFamilies } from "@/lib/data/families";
import { Users } from "lucide-react";
import { getTranslations } from "@/lib/i18n/server";

export default async function NewAthletePage({
  searchParams,
}: {
  searchParams: Promise<{ family?: string }>;
}) {
  const { family } = await searchParams;
  const t = await getTranslations();

  if (!family) {
    const { data } = await listFamilies();
    return (
      <div className="animate-fade-up">
        <PageHeader title={t("adminPeople.addAthleteTitle")} description={t("adminPeople.chooseFamily")} />
        <Card>
          <CardBody className="p-0">
            {(data ?? []).length === 0 ? (
              <div className="p-5"><EmptyState icon={<Users className="h-5 w-5" />} title={t("adminPeople.noFamilies")} description={t("adminPeople.createFamilyFirst")} /></div>
            ) : (
              <ul>
                {(data ?? []).map((f) => (
                  <li key={f.id}>
                    <Link href={`/admin/athletes/new?family=${f.id}`} className="flex items-center justify-between border-b border-line-soft px-5 py-3 last:border-0 hover:bg-surface-elevated/50">
                      <span className="text-sm font-medium text-ink">{f.name}</span>
                      <span className="text-xs text-ink-3">{t("adminPeople.athleteCount", { count: f.athleteCount })}</span>
                    </Link>
                  </li>
                ))}
              </ul>
            )}
          </CardBody>
        </Card>
      </div>
    );
  }

  return (
    <div className="animate-fade-up">
      <PageHeader title={t("adminPeople.addAthleteTitle")} description={t("adminPeople.medicalLater")} />
      <AthleteForm familyId={family} />
    </div>
  );
}
