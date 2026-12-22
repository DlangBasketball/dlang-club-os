"use client";

import { useState, useTransition } from "react";
import { useRouter } from "next/navigation";
import { Badge, Button } from "@/components/ui";
import { SectionCard } from "@/components/athletic/section-card";
import { useT } from "@/lib/i18n/client";
import { cn } from "@/lib/utils";
import { saveOrgSportPacks, upgradeOrgSportPack } from "@/lib/actions/sport-packs";

export type PickerPack = {
  code: string;
  name: string;
  description: string | null;
  kindLabel: string;
  /** Pinned version for selected packs, latest for the others. */
  version: number;
  upgradeTo: number | null;
};

/** Settings -> Sports: pick the club's sport packs and the primary one. */
export function SportPackPicker({
  packs,
  initialSelected,
  initialPrimary,
  canEdit,
}: {
  packs: PickerPack[];
  initialSelected: string[];
  initialPrimary: string | null;
  canEdit: boolean;
}) {
  const t = useT();
  const router = useRouter();
  const [selected, setSelected] = useState<string[]>(initialSelected);
  const [primary, setPrimary] = useState<string | null>(initialPrimary ?? initialSelected[0] ?? null);
  const [msg, setMsg] = useState<{ ok: boolean; text: string } | null>(null);
  const [pending, start] = useTransition();
  const dirty =
    primary !== (initialPrimary ?? initialSelected[0] ?? null) ||
    selected.length !== initialSelected.length ||
    selected.some((c) => !initialSelected.includes(c));

  const toggle = (code: string) => {
    setMsg(null);
    setSelected((cur) => {
      const next = cur.includes(code) ? cur.filter((c) => c !== code) : [...cur, code];
      if (!next.includes(primary ?? "")) setPrimary(next[0] ?? null);
      else if (!primary) setPrimary(code);
      return next;
    });
  };

  const save = () =>
    start(async () => {
      if (!primary || selected.length === 0) {
        setMsg({ ok: false, text: t("sportPacks.settings.errors.count") });
        return;
      }
      const r = await saveOrgSportPacks({ codes: selected, primary });
      setMsg(r.ok ? { ok: true, text: r.message } : { ok: false, text: r.error });
      if (r.ok) router.refresh();
    });

  const upgrade = (code: string) =>
    start(async () => {
      const r = await upgradeOrgSportPack(code);
      setMsg(r.ok ? { ok: true, text: r.message } : { ok: false, text: r.error });
      if (r.ok) router.refresh();
    });

  return (
    <SectionCard
      title={t("sportPacks.settings.chooseTitle")}
      actions={
        canEdit ? (
          <Button size="sm" onClick={save} loading={pending} disabled={!dirty || selected.length === 0}>
            {t("sportPacks.settings.save")}
          </Button>
        ) : null
      }
    >
      <p className="mb-4 text-sm text-text-muted">{t("sportPacks.settings.chooseHint")}</p>
      <ul className="grid gap-3 sm:grid-cols-2">
        {packs.map((p) => {
          const on = selected.includes(p.code);
          const isPrimary = on && primary === p.code;
          return (
            <li
              key={p.code}
              className={cn(
                "rounded-md border p-4 transition-colors",
                on ? "border-brand-primary bg-brand-primary-soft" : "border-border bg-surface",
              )}
            >
              <div className="flex items-start justify-between gap-3">
                <label className="flex min-w-0 cursor-pointer items-start gap-3">
                  <input
                    type="checkbox"
                    className="mt-1 h-4 w-4 accent-[var(--brand-primary)]"
                    checked={on}
                    disabled={!canEdit || pending}
                    onChange={() => toggle(p.code)}
                  />
                  <span className="min-w-0">
                    <span className="block font-medium text-text">{p.name}</span>
                    {p.description && <span className="mt-1 block text-xs text-text-muted">{p.description}</span>}
                  </span>
                </label>
                <div className="flex shrink-0 flex-col items-end gap-1">
                  <Badge tone="neutral">{p.kindLabel}</Badge>
                  {isPrimary && <Badge tone="brand">{t("sportPacks.settings.primaryBadge")}</Badge>}
                </div>
              </div>
              {on && (
                <div className="mt-3 flex flex-wrap items-center justify-between gap-2 pl-7 text-xs text-text-muted">
                  <label className="flex cursor-pointer items-center gap-2">
                    <input
                      type="radio"
                      name="primary-pack"
                      className="h-4 w-4 accent-[var(--brand-primary)]"
                      checked={isPrimary}
                      disabled={!canEdit || pending}
                      onChange={() => {
                        setMsg(null);
                        setPrimary(p.code);
                      }}
                    />
                    {t("sportPacks.settings.makePrimary")}
                  </label>
                  <span className="flex items-center gap-2">
                    {t("sportPacks.settings.version", { version: p.version })}
                    {canEdit && p.upgradeTo !== null && initialSelected.includes(p.code) && (
                      <Button size="sm" variant="outline" onClick={() => upgrade(p.code)} disabled={pending}>
                        {t("sportPacks.settings.upgrade", { version: p.upgradeTo })}
                      </Button>
                    )}
                  </span>
                </div>
              )}
            </li>
          );
        })}
      </ul>
      <div className="mt-4 min-h-5" aria-live="polite">
        {msg && <span role="status" className={msg.ok ? "text-sm text-success" : "text-sm text-danger"}>{msg.text}</span>}
        {!canEdit && <span className="text-sm text-text-muted">{t("sportPacks.settings.readOnly")}</span>}
      </div>
    </SectionCard>
  );
}
