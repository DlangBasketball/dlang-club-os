import Link from "next/link";
import { notFound } from "next/navigation";
import { ChevronLeft } from "lucide-react";
import { PageHeader, ErrorState, Card, CardHeader, CardTitle, CardBody } from "@/components/ui";
import { AthleteForm } from "@/components/athlete/athlete-form";
import { getSportsProfile } from "@/lib/participants/server";
import { MedicalForm } from "@/components/athlete/medical-form";
import { LicenceForm } from "@/components/athlete/licence-form";
import { SponsorshipFields } from "@/components/athlete/sponsorship-form";
import { PhotoManager } from "@/components/athlete/photo-manager";
import { AthleteProgrammes, AthleteConsents } from "@/components/athlete/athlete-records";
import { getAthleteDetail, getPendingMedicalSubmission } from "@/lib/data/athletes";
import { ResolveFlagForm } from "@/components/attendance/admin/actions";
import { getAthleteEditContext } from "@/lib/data/people-edit";
import { getSessionUser } from "@/lib/auth/get-user";
import { getI18n } from "@/lib/i18n/server";
import { signAthletePhotos } from "@/lib/people/server";
import { PlayerTeamsCard } from "@/components/teams/player-teams-card";
import { CoverImage } from "@/components/media/cover-image";
import { getAthleteCover } from "@/lib/media/server";
import { getPlayerTeams, getTeamPickerOptions } from "@/lib/data/player-profile";

export default async function EditAthletePage({ params }: { params: Promise<{ id: string }> }) {
  const { id } = await params;
  const [{ data, error }, user, { t, f }] = await Promise.all([getAthleteDetail(id), getSessionUser(), getI18n()]);
  if (error) return <ErrorState title={t("common.error")} message={error} />;
  if (!data) notFound();
  const a = data.athlete;
  const isAdmin = !!user?.roles.includes("admin");
  const name = `${a.firstName} ${a.lastName}`;
  if (!isAdmin) {
    return <ErrorState title={t("editPeople.errors.forbidden")} message={t("editPeople.readOnly")} />;
  }

  const [ctx, photos, cover, teams, teamOptions, sports, submission] = await Promise.all([
    getAthleteEditContext(id, a.familyId),
    signAthletePhotos([{ id: a.id, photoPath: a.photoPath }], a.orgId),
    getAthleteCover(a.id),
    getPlayerTeams(a.id),
    getTeamPickerOptions(),
    getSportsProfile(id),
    getPendingMedicalSubmission(id),
  ]);
  const submitted = submission
    ? ([
        ["allergies", submission.allergies],
        ["conditions", submission.conditions],
        ["notes", submission.notes],
        ["emergencyName", submission.emergencyContactName],
        ["emergencyPhone", submission.emergencyContactPhone],
      ] as const).filter(([, v]) => !!v)
    : [];
  const num = (v: number | null | undefined) => (v === null || v === undefined ? "" : String(v));

  return (
    <div className="animate-fade-up space-y-8">
      <div>
        <Link href={`/admin/athletes/${id}`} className="mb-3 inline-flex items-center gap-1 text-sm text-ink-3 hover:text-ink">
          <ChevronLeft className="h-4 w-4" /> {t("editPeople.backToProfile")}
        </Link>
        <PageHeader title={t("editPeople.editTitle", { name })} />
      </div>

      <Card className="max-w-2xl">
        <CardHeader><CardTitle>{t("athletePhoto.title")}</CardTitle></CardHeader>
        <CardBody>
          <PhotoManager athleteId={id} name={name} photoUrl={photos.get(id) ?? null} />
        </CardBody>
      </Card>

      <section className="max-w-2xl space-y-2">
        <h2 className="text-lg font-semibold">{t("media.profile.coverTitle")}</h2>
        <CoverImage cover={cover} variant="compact" edit={{ target: "athlete", id, canUseLibrary: true }} />
        <p className="text-xs text-text-muted">{t("media.cover.athletePrivacy")}</p>
      </section>

      <section className="space-y-3">
        <h2 className="text-lg font-semibold">{t("editPeople.athlete.sectionProfile")}</h2>
        <AthleteForm
          familyId={a.familyId}
          athleteId={id}
          families={ctx.families}
          initial={{
            firstName: a.firstName, lastName: a.lastName, dob: a.dob,
            gender: a.gender, nationality: a.nationality, school: a.school,
            jerseySize: a.jerseySize, dominantHand: a.dominantHand,
            positionPref: a.positionPref, status: a.status, notes: a.notes,
            heightCm: num(sports?.heightCm), weightKg: num(sports?.weightKg), preferredJerseyNumber: num(sports?.preferredJerseyNumber),
          }}
        />
      </section>

      <div id="licence" className="scroll-mt-6">
        <LicenceForm athleteId={id} initial={a.licence} />
      </div>

      <div id="sponsorship" className="scroll-mt-6">
        <Card className="max-w-2xl">
          <CardHeader><CardTitle>{t("sponsorship.title")}</CardTitle></CardHeader>
          <CardBody><SponsorshipFields target={{ athleteId: id }} initial={a.sponsorship} /></CardBody>
        </Card>
      </div>

      <PlayerTeamsCard athleteId={id} teams={teams} options={teamOptions} editable className="max-w-2xl" />

      <AthleteProgrammes athleteId={id} registrations={ctx.registrations} teams={ctx.teams} programs={ctx.programs} showTeams={false} />

      <div id="medical" className="scroll-mt-6 space-y-4">
        {submission && (
          <Card className="max-w-2xl border-warning">
            <CardHeader><CardTitle>{t("editPeople.medicalSubmission.title")}</CardTitle></CardHeader>
            <CardBody className="space-y-3">
              <p className="text-xs text-text-muted">{t("editPeople.medicalSubmission.hint")}</p>
              <p className="text-xs text-text-muted">
                {t("editPeople.medicalSubmission.submittedOn", { date: f.dateTime(submission.updatedAt), count: f.number(submission.submissionCount) })}
              </p>
              <dl className="grid grid-cols-1 gap-2 sm:grid-cols-[12rem_1fr]">
                {submitted.map(([k, v]) => (
                  <div key={k} className="contents">
                    <dt className="text-xs font-medium text-text-muted">{t.dynamic(`editPeople.medical.${k}`, undefined, k)}</dt>
                    <dd className="whitespace-pre-wrap text-sm text-text">{v}</dd>
                  </div>
                ))}
              </dl>
              <ResolveFlagForm flagId={submission.flagId} />
            </CardBody>
          </Card>
        )}
        <MedicalForm
          athleteId={id}
          initial={
            data.medical
              ? {
                  allergies: data.medical.allergies ?? "",
                  conditions: data.medical.conditions ?? "",
                  medications: data.medical.medications ?? "",
                  insurance: data.medical.insurance ?? "",
                  emergencyContactName: data.medical.emergencyContactName ?? "",
                  emergencyContactPhone: data.medical.emergencyContactPhone ?? "",
                  notes: data.medical.notes ?? "",
                }
              : undefined
          }
        />
      </div>

      <div id="consents" className="scroll-mt-6">
        <AthleteConsents athleteId={id} consents={ctx.consents} forms={ctx.consentForms} guardians={ctx.guardians} />
      </div>
    </div>
  );
}
