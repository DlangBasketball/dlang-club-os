"use client";
import * as React from "react";
import { useRouter } from "next/navigation";
import { Button, Input, Label } from "@/components/ui";
import { updateContact } from "@/lib/actions/parent";
import { useT } from "@/lib/i18n/client";

type Props = {
  fullName: string; email: string; profilePhone: string;
  familyId: string | null; familyPhone: string; familyAddress: string; contactEmail: string;
};
export function ContactForm(p: Props) {
  const router = useRouter();
  const t = useT();
  const [f, setF] = React.useState(p);
  const [msg, setMsg] = React.useState<string | null>(null);
  const [err, setErr] = React.useState<string | null>(null);
  const [pending, setPending] = React.useState(false);
  const set = (k: keyof Props) => (v: string) => setF((s) => ({ ...s, [k]: v }));

  async function onSubmit(e: React.FormEvent) {
    e.preventDefault(); setPending(true); setMsg(null); setErr(null);
    const res = await updateContact({
      fullName: f.fullName, profilePhone: f.profilePhone,
      familyId: f.familyId ?? undefined, familyPhone: f.familyPhone, familyAddress: f.familyAddress, contactEmail: f.contactEmail || "",
    });
    setPending(false);
    if (res.ok) { setMsg(t("parentAccount.saved")); router.refresh(); } else setErr(res.error);
  }

  return (
    <form onSubmit={onSubmit} className="space-y-4">
      <div className="grid grid-cols-1 gap-4 sm:grid-cols-2">
        <div><Label htmlFor="n">{t("parentAccount.yourName")}</Label><Input id="n" value={f.fullName} onChange={(e) => set("fullName")(e.target.value)} /></div>
        <div><Label htmlFor="e">{t("parentAccount.email")}</Label><Input id="e" value={f.email} disabled className="opacity-60" /></div>
        <div><Label htmlFor="pp">{t("parentAccount.yourPhone")}</Label><Input id="pp" value={f.profilePhone} onChange={(e) => set("profilePhone")(e.target.value)} /></div>
      </div>
      {f.familyId && (
        <div className="rounded-md border border-line bg-surface-elevated/50 p-4">
          <div className="mb-3 text-sm font-medium text-ink">{t("parentAccount.household")}</div>
          <div className="grid grid-cols-1 gap-4 sm:grid-cols-2">
            <div><Label htmlFor="fp">{t("parentAccount.familyPhone")}</Label><Input id="fp" value={f.familyPhone} onChange={(e) => set("familyPhone")(e.target.value)} /></div>
            <div><Label htmlFor="ce">{t("parentAccount.billingEmail")}</Label><Input id="ce" value={f.contactEmail} onChange={(e) => set("contactEmail")(e.target.value)} /></div>
            <div className="sm:col-span-2"><Label htmlFor="fa">{t("parentAccount.address")}</Label><Input id="fa" value={f.familyAddress} onChange={(e) => set("familyAddress")(e.target.value)} /></div>
          </div>
        </div>
      )}
      {err && <p className="text-sm text-danger">{err}</p>}
      <div className="flex items-center gap-3">
        <Button type="submit" disabled={pending}>{pending ? t("parentAccount.saving") : t("parentAccount.save")}</Button>
        {msg && <span className="text-sm text-success">{msg}</span>}
      </div>
    </form>
  );
}
