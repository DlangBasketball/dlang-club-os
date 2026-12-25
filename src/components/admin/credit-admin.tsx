"use client";
import * as React from "react";
import { useRouter } from "next/navigation";
import { Button, Input } from "@/components/ui";
import { createCreditPackage, grantCredits } from "@/lib/actions/booking";
import { useLocaleContext, useT } from "@/lib/i18n/client";

type Cat = "personal" | "nutrition" | "mental";
export function PackageForm() {
  const router = useRouter();
  const t = useT();
  const { currency } = useLocaleContext();
  const id = React.useId();
  const [f, setF] = React.useState({ name: "", creditCategory: "personal" as Cat, credits: 5, priceChf: 0 });
  const [msg, setMsg] = React.useState<string | null>(null);
  const [pending, setPending] = React.useState(false);
  async function save() {
    setPending(true); setMsg(null);
    const res = await createCreditPackage(f); setPending(false);
    if (res.ok) { setMsg(t("adminCredits.created")); setF({ ...f, name: "" }); router.refresh(); } else setMsg(res.error);
  }
  return (
    <div className="flex flex-wrap items-end gap-2">
      <div><label htmlFor={`${id}-name`} className="text-xs text-ink-3">{t("adminCredits.name")}</label><Input id={`${id}-name`} value={f.name} onChange={(e) => setF({ ...f, name: e.target.value })} className="w-44" /></div>
      <div><label htmlFor={`${id}-cat`} className="text-xs text-ink-3">{t("editMoney.training.category")}</label>
        <select id={`${id}-cat`} value={f.creditCategory} onChange={(e) => setF({ ...f, creditCategory: e.target.value as Cat })} className="h-10 w-32 rounded border border-line bg-surface-input px-2 text-sm text-ink">
          {(["personal", "nutrition", "mental"] as const).map((c) => <option key={c} value={c}>{t(`editMoney.training.categories.${c}`)}</option>)}</select></div>
      <div><label htmlFor={`${id}-credits`} className="text-xs text-ink-3">{t("editMoney.training.credits")}</label><Input id={`${id}-credits`} type="number" value={f.credits} onChange={(e) => setF({ ...f, credits: Number(e.target.value) })} className="w-24" /></div>
      <div><label htmlFor={`${id}-price`} className="text-xs text-ink-3">{t("adminCredits.priceIn", { currency })}</label><Input id={`${id}-price`} type="number" step="0.01" value={f.priceChf} onChange={(e) => setF({ ...f, priceChf: Number(e.target.value) })} className="w-28" /></div>
      <Button size="sm" disabled={pending} onClick={save}>{pending ? "…" : t("adminCredits.addPackage")}</Button>
      {msg && <span className="pb-2 text-xs text-success">{msg}</span>}
    </div>
  );
}

export function GrantCreditsForm({ athletes }: { athletes: { athleteId: string; name: string }[] }) {
  const router = useRouter();
  const t = useT();
  const id = React.useId();
  const [athleteId, setAthleteId] = React.useState(athletes[0]?.athleteId ?? "");
  const [cat, setCat] = React.useState<Cat>("personal");
  const [credits, setCredits] = React.useState(1);
  const [msg, setMsg] = React.useState<string | null>(null);
  const [pending, setPending] = React.useState(false);
  async function grant() {
    setPending(true); setMsg(null);
    const res = await grantCredits(athleteId, cat, credits); setPending(false);
    if (res.ok) { setMsg(t("adminCredits.granted")); router.refresh(); } else setMsg(res.error);
  }
  return (
    <div className="flex flex-wrap items-end gap-2">
      <div><label htmlFor={`${id}-athlete`} className="text-xs text-ink-3">{t("editMoney.training.athlete")}</label>
        <select id={`${id}-athlete`} value={athleteId} onChange={(e) => setAthleteId(e.target.value)} className="h-10 w-48 rounded border border-line bg-surface-input px-2 text-sm text-ink">
          {athletes.map((a) => <option key={a.athleteId} value={a.athleteId}>{a.name}</option>)}</select></div>
      <div><label htmlFor={`${id}-gcat`} className="text-xs text-ink-3">{t("editMoney.training.category")}</label>
        <select id={`${id}-gcat`} value={cat} onChange={(e) => setCat(e.target.value as Cat)} className="h-10 w-32 rounded border border-line bg-surface-input px-2 text-sm text-ink">
          {(["personal", "nutrition", "mental"] as const).map((c) => <option key={c} value={c}>{t(`editMoney.training.categories.${c}`)}</option>)}</select></div>
      <div><label htmlFor={`${id}-gcredits`} className="text-xs text-ink-3">{t("editMoney.training.credits")}</label><Input id={`${id}-gcredits`} type="number" value={credits} onChange={(e) => setCredits(Number(e.target.value))} className="w-24" /></div>
      <Button size="sm" disabled={pending} onClick={grant}>{pending ? "…" : t("editMoney.training.grant")}</Button>
      {msg && <span className="pb-2 text-xs text-success">{msg}</span>}
    </div>
  );
}
