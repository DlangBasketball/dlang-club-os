"use client";
import * as React from "react";
import { useRouter } from "next/navigation";
import { Button, Input, Label } from "@/components/ui";
import { updateChildMedical } from "@/lib/actions/parent";
import { useT } from "@/lib/i18n/client";

type Med = { allergies: string; conditions: string; medications: string; notes: string; emergencyContactName: string; emergencyContactPhone: string };
export function MedicalForm({ athleteId, initial }: { athleteId: string; initial: Med }) {
  const router = useRouter();
  const t = useT();
  const [m, setM] = React.useState<Med>(initial);
  const [msg, setMsg] = React.useState<string | null>(null);
  const [err, setErr] = React.useState<string | null>(null);
  const [pending, setPending] = React.useState(false);
  const set = (k: keyof Med) => (v: string) => setM((s) => ({ ...s, [k]: v }));

  async function onSubmit(e: React.FormEvent) {
    e.preventDefault(); setPending(true); setMsg(null); setErr(null);
    const res = await updateChildMedical(athleteId, m);
    setPending(false);
    if (res.ok) { setMsg(t("smallForms.medical.saved")); router.refresh(); } else setErr(res.error);
  }
  return (
    <form onSubmit={onSubmit} className="space-y-4">
      <div className="grid grid-cols-1 gap-4 sm:grid-cols-2">
        <div><Label htmlFor="al">{t("smallForms.medical.allergies")}</Label><Input id="al" value={m.allergies} onChange={(e) => set("allergies")(e.target.value)} /></div>
        <div><Label htmlFor="co">{t("smallForms.medical.conditions")}</Label><Input id="co" value={m.conditions} onChange={(e) => set("conditions")(e.target.value)} /></div>
        <div><Label htmlFor="md">{t("smallForms.medical.medications")}</Label><Input id="md" value={m.medications} onChange={(e) => set("medications")(e.target.value)} /></div>
        <div><Label htmlFor="no">{t("smallForms.medical.notes")}</Label><Input id="no" value={m.notes} onChange={(e) => set("notes")(e.target.value)} /></div>
        <div><Label htmlFor="en">{t("smallForms.medical.emergencyName")}</Label><Input id="en" value={m.emergencyContactName} onChange={(e) => set("emergencyContactName")(e.target.value)} /></div>
        <div><Label htmlFor="ep">{t("smallForms.medical.emergencyPhone")}</Label><Input id="ep" value={m.emergencyContactPhone} onChange={(e) => set("emergencyContactPhone")(e.target.value)} /></div>
      </div>
      {err && <p className="text-sm text-danger">{err}</p>}
      <div className="flex items-center gap-3">
        <Button type="submit" size="sm" disabled={pending}>{pending ? t("common.saving") : t("smallForms.medical.update")}</Button>
        {msg && <span className="text-sm text-success">{msg}</span>}
      </div>
      <p className="text-xs text-ink-3">{t("smallForms.medical.logged")}</p>
    </form>
  );
}
