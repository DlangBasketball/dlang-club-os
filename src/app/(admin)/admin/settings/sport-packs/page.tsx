import { ErrorState } from "@/components/ui";
import { SectionCard } from "@/components/athletic/section-card";
import { SportPackPicker, type PickerPack } from "@/components/sport-packs/sport-pack-picker";
import { getSessionUser } from "@/lib/auth/get-user";
import { getI18n, getTranslations } from "@/lib/i18n/server";
import { getOrgSportPacks, getSportPackDetail, listSportPackCatalogue, type LabelledItem } from "@/lib/data/sport-packs";
import { TERM_KEYS } from "@/lib/tenant/types";
import { PACK_EXTRA_TERM_KEYS } from "@/lib/sport-packs/core";

export async function generateMetadata() {
  const t = await getTranslations();
  return { title: t("sportPacks.settings.tab") };
}

function Chips({ items }: { items: LabelledItem[] }) {
  return (
    <ul className="flex flex-wrap gap-1.5">
      {items.map((i) => (
        <li key={i.key} className="rounded-full border border-border bg-surface-elevated px-2.5 py-0.5 text-xs text-text-secondary">
          {i.label}
        </li>
      ))}
    </ul>
  );
}

/** Settings -> Sports: the club's sport packs (data only; see migration 20250420108600). */
export default async function SportPacksSettingsPage() {
  const [{ t, ctx }, me] = await Promise.all([getI18n(), getSessionUser()]);
  if (!me?.orgId) return <ErrorState message={t("sportPacks.settings.errors.forbidden")} />;
  const [catalogue, selection] = await Promise.all([listSportPackCatalogue(), getOrgSportPacks()]);
  if (catalogue.length === 0) return <ErrorState message={t("sportPacks.settings.errors.generic")} />;

  const byCode = new Map(selection.map((s) => [s.code, s]));
  const kindLabel = (k: string) => t.dynamic(`sportPacks.settings.kinds.${k}`);
  const packs: PickerPack[] = catalogue.map((p) => {
    const s = byCode.get(p.code);
    return {
      code: p.code,
      name: p.name,
      description: p.description,
      kindLabel: kindLabel(p.kind),
      version: s?.version ?? p.version,
      upgradeTo: s?.upgradeAvailable ? s.latestVersion : null,
    };
  });
  const primary = selection.find((s) => s.isPrimary) ?? null;
  const detail = primary ? await getSportPackDetail(primary.code, primary.version) : null;
  const month = new Intl.DateTimeFormat(ctx.intlLocale, { month: "short", timeZone: "UTC" });
  const monthName = (m: number) => month.format(new Date(Date.UTC(2026, m - 1, 15)));

  return (
    <div className="space-y-6">
      <SportPackPicker
        packs={packs}
        initialSelected={selection.map((s) => s.code)}
        initialPrimary={primary?.code ?? null}
        canEdit={me.roles.includes("admin")}
      />

      {detail ? (
        <SectionCard title={t("sportPacks.settings.previewTitle", { pack: detail.name })}>
          <p className="mb-4 text-sm text-text-muted">{t("sportPacks.settings.previewHint")}</p>
          <dl className="grid gap-5 md:grid-cols-2">
            <div>
              <dt className="section-title mb-2">{t("sportPacks.settings.sections.terms")}</dt>
              <dd>
                <ul className="space-y-1 text-sm">
                  {[...TERM_KEYS, ...PACK_EXTRA_TERM_KEYS]
                    .filter((k) => detail.terms[k])
                    .map((k) => (
                      <li key={k} className="flex justify-between gap-3">
                        <span className="text-text-muted">{t.dynamic(`sportPacks.settings.termKeys.${k}`)}</span>
                        <span className="text-text">{detail.terms[k]!.one}</span>
                      </li>
                    ))}
                </ul>
              </dd>
            </div>
            {detail.positions.length > 0 && (
              <div>
                <dt className="section-title mb-2">{t("sportPacks.settings.sections.positions")}</dt>
                <dd><Chips items={detail.positions} /></dd>
              </div>
            )}
            <div>
              <dt className="section-title mb-2">{t("sportPacks.settings.sections.stats")}</dt>
              <dd><Chips items={detail.stats} /></dd>
            </div>
            <div>
              <dt className="section-title mb-2">{t("sportPacks.settings.sections.sessionTypes")}</dt>
              <dd><Chips items={detail.sessionTypes} /></dd>
            </div>
            <div>
              <dt className="section-title mb-2">{t("sportPacks.settings.sections.rubric")}</dt>
              <dd className="space-y-2">
                <Chips items={detail.rubric.skills} />
                <p className="text-xs text-text-muted">
                  {t("sportPacks.settings.scale", { scale: detail.rubric.scale.map((s) => `${s.key} ${s.label}`).join(" · ") })}
                </p>
              </dd>
            </div>
            <div>
              <dt className="section-title mb-2">{t("sportPacks.settings.sections.season")}</dt>
              <dd>
                <ul className="space-y-1 text-sm">
                  {detail.seasonPhases.map((ph) => (
                    <li key={ph.key} className="flex justify-between gap-3">
                      <span className="text-text">{ph.label}</span>
                      <span className="text-text-muted">{t("sportPacks.settings.months", { from: monthName(ph.startMonth), to: monthName(ph.endMonth) })}</span>
                    </li>
                  ))}
                </ul>
              </dd>
            </div>
            {detail.events.length > 0 && (
              <div>
                <dt className="section-title mb-2">{t("sportPacks.settings.sections.events")}</dt>
                <dd><Chips items={detail.events} /></dd>
              </div>
            )}
            {detail.levels.length > 0 && (
              <div>
                <dt className="section-title mb-2">{t("sportPacks.settings.sections.levels")}</dt>
                <dd><Chips items={detail.levels} /></dd>
              </div>
            )}
          </dl>
        </SectionCard>
      ) : (
        <SectionCard title={t("sportPacks.settings.noPrimaryTitle")}>
          <p className="text-sm text-text-muted">{t("sportPacks.settings.noPrimary")}</p>
        </SectionCard>
      )}
    </div>
  );
}
