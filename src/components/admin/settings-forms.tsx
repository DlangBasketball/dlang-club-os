"use client";
import * as React from "react";
import { useRouter } from "next/navigation";
import { Plus, Trash2 } from "lucide-react";
import { Card, CardHeader, CardTitle, CardBody, Button, Input, Label } from "@/components/ui";
import {
  updateClubProfile, updateBranding, updateVenues, updateLocalization,
  updatePaymentInstructions, updateInvoiceSettings, updateTax, updatePrivacy, updateRetention,
} from "@/lib/actions/settings";
import type { ClubSettings, Venue } from "@/lib/data/settings";
import { CURRENCIES, LOCALES, LOCALE_NAMES } from "@/lib/i18n/config";
import { useT } from "@/lib/i18n/client";

type Res = { ok: boolean; error?: string };
function useSaver() {
  const router = useRouter();
  const t = useT();
  const [busy, setBusy] = React.useState(false);
  const [msg, setMsg] = React.useState<{ ok: boolean; text: string } | null>(null);
  async function run(fn: () => Promise<Res>) {
    setBusy(true); setMsg(null);
    const res = await fn();
    setBusy(false);
    setMsg({ ok: res.ok, text: res.ok ? t("settingsForms.saved") : res.error ?? t("settingsForms.failed") });
    if (res.ok) router.refresh();
  }
  return { busy, msg, run };
}
function SaveRow({ busy, msg, label }: { busy: boolean; msg: { ok: boolean; text: string } | null; label?: string }) {
  const t = useT();
  return (
    <div className="flex items-center gap-3">
      <Button type="submit" disabled={busy}>{busy ? t("settingsForms.saving") : label ?? t("settingsForms.saveChanges")}</Button>
      {msg && <span className={msg.ok ? "text-sm text-success" : "text-sm text-danger"}>{msg.text}</span>}
    </div>
  );
}
const sel = "mt-1 w-full rounded border border-line bg-surface-input px-3 py-2 text-sm text-ink";

export function ClubProfileForm({ s }: { s: ClubSettings }) {
  const { busy, msg, run } = useSaver();
  const t = useT();
  const id = React.useId();
  const [f, setF] = React.useState({ ...s.profile });
  const set = (k: keyof typeof f) => (e: React.ChangeEvent<HTMLInputElement>) => setF({ ...f, [k]: e.target.value });
  return (
    <Card className="max-w-2xl">
      <CardHeader><CardTitle>{t("settingsForms.profile.title")}</CardTitle></CardHeader>
      <CardBody>
        <form className="space-y-4" onSubmit={(e) => { e.preventDefault(); run(() => updateClubProfile(f)); }}>
          <div><Label htmlFor={`${id}-name`}>{t("settingsForms.profile.name")}</Label><Input id={`${id}-name`} value={f.name} onChange={set("name")} /></div>
          <div className="grid grid-cols-1 gap-4 sm:grid-cols-2">
            <div><Label htmlFor={`${id}-legal`}>{t("settingsForms.profile.legalName")}</Label><Input id={`${id}-legal`} value={f.legalName} onChange={set("legalName")} /></div>
            <div><Label htmlFor={`${id}-country`}>{t("settingsForms.profile.country")}</Label><Input id={`${id}-country`} value={f.country} onChange={set("country")} placeholder="CH" /></div>
          </div>
          <div><Label htmlFor={`${id}-address`}>{t("settingsForms.profile.address")}</Label><Input id={`${id}-address`} value={f.address} onChange={set("address")} placeholder={t("settingsForms.profile.addressPlaceholder")} /></div>
          <div className="grid grid-cols-1 gap-4 sm:grid-cols-2">
            <div><Label htmlFor={`${id}-email`}>{t("settingsForms.profile.contactEmail")}</Label><Input id={`${id}-email`} type="email" value={f.contactEmail} onChange={set("contactEmail")} /></div>
            <div><Label htmlFor={`${id}-phone`}>{t("settingsForms.profile.contactPhone")}</Label><Input id={`${id}-phone`} value={f.contactPhone} onChange={set("contactPhone")} /></div>
          </div>
          <div><Label htmlFor={`${id}-web`}>{t("settingsForms.profile.website")}</Label><Input id={`${id}-web`} value={f.website} onChange={set("website")} placeholder="https://…" /></div>
          <SaveRow busy={busy} msg={msg} />
        </form>
      </CardBody>
    </Card>
  );
}

export function BrandingForm({ s }: { s: ClubSettings }) {
  const { busy, msg, run } = useSaver();
  const t = useT();
  const id = React.useId();
  const [color, setColor] = React.useState(s.brand.primaryColor);
  const [logo, setLogo] = React.useState(s.brand.logoUrl);
  return (
    <Card className="max-w-2xl">
      <CardHeader><CardTitle>{t("settingsForms.brand.title")}</CardTitle></CardHeader>
      <CardBody>
        <form className="space-y-4" onSubmit={(e) => { e.preventDefault(); run(() => updateBranding({ primaryColor: color, logoUrl: logo })); }}>
          <div className="flex items-end gap-3">
            <div className="flex-1"><Label htmlFor={`${id}-color`}>{t("settingsForms.brand.primary")}</Label><Input id={`${id}-color`} value={color} onChange={(e) => setColor(e.target.value)} placeholder="#DA2627" className="tnum" /></div>
            <input type="color" value={/^#[0-9a-fA-F]{6}$/.test(color) ? color : "#DA2627"} onChange={(e) => setColor(e.target.value)} className="h-10 w-12 rounded border border-line bg-transparent" aria-label={t("settingsForms.brand.pick")} />
            <div className="h-10 w-10 rounded border border-line" style={{ background: /^#[0-9a-fA-F]{6}$/.test(color) ? color : "#DA2627" }} />
          </div>
          <div><Label htmlFor={`${id}-logo`}>{t("settingsForms.brand.logoUrl")}</Label><Input id={`${id}-logo`} value={logo} onChange={(e) => setLogo(e.target.value)} placeholder="https://…/logo.png" /></div>
          <p className="text-xs text-ink-4">{t("settingsForms.brand.hint")}</p>
          <SaveRow busy={busy} msg={msg} />
        </form>
      </CardBody>
    </Card>
  );
}

export function VenuesEditor({ s }: { s: ClubSettings }) {
  const { busy, msg, run } = useSaver();
  const t = useT();
  const [venues, setVenues] = React.useState<Venue[]>(s.venues.length ? s.venues : []);
  const update = (i: number, k: keyof Venue, v: string) => setVenues(venues.map((x, j) => (j === i ? { ...x, [k]: v } : x)));
  return (
    <Card className="max-w-2xl">
      <CardHeader><CardTitle>{t("settingsForms.venues.title")}</CardTitle></CardHeader>
      <CardBody>
        <form className="space-y-3" onSubmit={(e) => { e.preventDefault(); run(() => updateVenues(venues)); }}>
          {venues.length === 0 && <p className="text-sm text-ink-3">{t("settingsForms.venues.empty")}</p>}
          {venues.map((v, i) => (
            <div key={i} className="flex items-center gap-2">
              <Input value={v.name} onChange={(e) => update(i, "name", e.target.value)} placeholder={t("settingsForms.venues.name")} aria-label={t("settingsForms.venues.name")} />
              <Input value={v.address} onChange={(e) => update(i, "address", e.target.value)} placeholder={t("settingsForms.venues.address")} aria-label={t("settingsForms.venues.address")} />
              <Button type="button" size="sm" variant="ghost" onClick={() => setVenues(venues.filter((_, j) => j !== i))} aria-label={t("settingsForms.venues.remove")}><Trash2 className="h-4 w-4 text-danger" /></Button>
            </div>
          ))}
          <Button type="button" size="sm" variant="secondary" onClick={() => setVenues([...venues, { name: "", address: "" }])}><Plus className="h-4 w-4" /> {t("settingsForms.venues.add")}</Button>
          <SaveRow busy={busy} msg={msg} label={t("settingsForms.venues.save")} />
        </form>
      </CardBody>
    </Card>
  );
}

const ALL_LANGS = LOCALES.map((k) => ({ k, l: LOCALE_NAMES[k] }));
export function LocalizationForm({ s }: { s: ClubSettings }) {
  const { busy, msg, run } = useSaver();
  const t = useT();
  const id = React.useId();
  const [currency, setCurrency] = React.useState(s.localization.currency);
  const [locale, setLocale] = React.useState(s.localization.defaultLocale);
  const [langs, setLangs] = React.useState<string[]>(s.localization.languages);
  const toggle = (k: string) => setLangs(langs.includes(k) ? langs.filter((x) => x !== k) : [...langs, k]);
  return (
    <Card className="max-w-2xl">
      <CardHeader><CardTitle>{t("settingsForms.localization.title")}</CardTitle></CardHeader>
      <CardBody>
        <form className="space-y-4" onSubmit={(e) => { e.preventDefault(); run(() => updateLocalization({ currency, defaultLocale: locale, languages: langs })); }}>
          <div className="grid grid-cols-2 gap-4">
            <div><Label htmlFor={`${id}-cur`}>{t("settingsForms.localization.currency")}</Label><select id={`${id}-cur`} className={sel} value={currency} onChange={(e) => setCurrency(e.target.value)}>{(CURRENCIES as readonly string[]).concat((CURRENCIES as readonly string[]).includes(currency) ? [] : [currency]).map((c) => <option key={c} value={c}>{c}</option>)}</select></div>
            <div><Label htmlFor={`${id}-loc`}>{t("settingsForms.localization.defaultLanguage")}</Label><select id={`${id}-loc`} className={sel} value={locale} onChange={(e) => setLocale(e.target.value)}>{ALL_LANGS.map((l) => <option key={l.k} value={l.k}>{l.l}</option>)}</select></div>
          </div>
          <div>
            <p className="text-sm font-medium text-ink-2">{t("settingsForms.localization.enabled")}</p>
            <div className="mt-1 flex flex-wrap gap-3">{ALL_LANGS.map((l) => (
              <label key={l.k} className="flex items-center gap-2 text-sm text-ink-2"><input type="checkbox" checked={langs.includes(l.k)} onChange={() => toggle(l.k)} className="accent-maroon" /> {l.l}</label>
            ))}</div>
          </div>
          <SaveRow busy={busy} msg={msg} />
        </form>
      </CardBody>
    </Card>
  );
}

export function PaymentInstructionsForm({ s }: { s: ClubSettings }) {
  const { busy, msg, run } = useSaver();
  const t = useT();
  const id = React.useId();
  const [f, setF] = React.useState({ ...s.payments });
  const set = (k: keyof typeof f) => (e: React.ChangeEvent<HTMLInputElement | HTMLSelectElement>) => setF({ ...f, [k]: e.target.value });
  return (
    <Card className="max-w-2xl">
      <CardHeader><CardTitle>{t("settingsForms.payment.title")}</CardTitle></CardHeader>
      <CardBody>
        <form className="space-y-4" onSubmit={(e) => { e.preventDefault(); run(() => updatePaymentInstructions(f)); }}>
          <div><Label htmlFor={`${id}-cred`}>{t("settingsForms.payment.creditor")}</Label><Input id={`${id}-cred`} value={f.creditor} onChange={set("creditor")} /></div>
          <div className="grid grid-cols-1 gap-4 sm:grid-cols-2">
            <div><Label htmlFor={`${id}-iban`}>{t("billing.entities.fields.iban")}</Label><Input id={`${id}-iban`} value={f.iban} onChange={set("iban")} className="tnum" /></div>
            <div><Label htmlFor={`${id}-qriban`}>{t("billing.entities.fields.qrIban")}</Label><Input id={`${id}-qriban`} value={f.qrIban} onChange={set("qrIban")} className="tnum" /></div>
          </div>
          <div className="grid grid-cols-1 gap-4 sm:grid-cols-3">
            <div><Label htmlFor={`${id}-twint`}>{t("settingsForms.payment.twint")}</Label><Input id={`${id}-twint`} value={f.twint} onChange={set("twint")} /></div>
            <div><Label htmlFor={`${id}-reftype`}>{t("settingsForms.payment.referenceType")}</Label><select id={`${id}-reftype`} className={sel} value={f.referenceType} onChange={set("referenceType")}><option value="QRR">QRR</option><option value="SCOR">SCOR</option><option value="NON">NON</option></select></div>
            <div><Label htmlFor={`${id}-refprefix`}>{t("settingsForms.payment.referencePrefix")}</Label><Input id={`${id}-refprefix`} value={f.referencePrefix} onChange={set("referencePrefix")} className="tnum" /></div>
          </div>
          <SaveRow busy={busy} msg={msg} />
        </form>
      </CardBody>
    </Card>
  );
}

const METHODS = ["card", "twint", "bank_transfer", "manual"];
export function InvoiceSettingsForm({ s }: { s: ClubSettings }) {
  const { busy, msg, run } = useSaver();
  const t = useT();
  const id = React.useId();
  const [pattern, setPattern] = React.useState(s.invoicing.pattern);
  const [next, setNext] = React.useState(s.invoicing.nextCounter);
  const [methods, setMethods] = React.useState<string[]>(s.acceptedMethods.length ? s.acceptedMethods : METHODS);
  const toggle = (m: string) => setMethods(methods.includes(m) ? methods.filter((x) => x !== m) : [...methods, m]);
  return (
    <Card className="max-w-2xl">
      <CardHeader><CardTitle>{t("settingsForms.invoice.title")}</CardTitle></CardHeader>
      <CardBody>
        <form className="space-y-4" onSubmit={(e) => { e.preventDefault(); run(() => updateInvoiceSettings({ pattern, nextCounter: next, acceptedMethods: methods })); }}>
          <div><Label htmlFor={`${id}-pattern`}>{t("settingsForms.invoice.pattern")}</Label><Input id={`${id}-pattern`} value={pattern} onChange={(e) => setPattern(e.target.value)} className="tnum" /><p className="mt-1 text-xs text-ink-4">{t("settingsForms.invoice.tokens", { year: "{YYYY}", counter: "{####}" })}</p></div>
          <div><Label htmlFor={`${id}-next`}>{t("settingsForms.invoice.next")}</Label><Input id={`${id}-next`} type="number" min={1} value={next} onChange={(e) => setNext(Number(e.target.value))} className="tnum" /></div>
          <div><p className="text-sm font-medium text-ink-2">{t("settingsForms.invoice.methods")}</p><div className="mt-1 flex flex-wrap gap-3">{METHODS.map((m) => (<label key={m} className="flex items-center gap-2 text-sm text-ink-2"><input type="checkbox" checked={methods.includes(m)} onChange={() => toggle(m)} className="accent-maroon" /> {m === "twint" ? "TWINT" : t.dynamic(`settingsForms.invoice.method.${m}`, undefined, m)}</label>))}</div></div>
          <SaveRow busy={busy} msg={msg} />
        </form>
      </CardBody>
    </Card>
  );
}

export function TaxForm({ s }: { s: ClubSettings }) {
  const { busy, msg, run } = useSaver();
  const t = useT();
  const id = React.useId();
  const [rate, setRate] = React.useState(s.tax.vatRate);
  const [num, setNum] = React.useState(s.tax.vatNumber);
  const [inclusive, setInclusive] = React.useState(s.tax.inclusive);
  return (
    <Card className="max-w-2xl">
      <CardHeader><CardTitle>{t("settingsForms.tax.title")}</CardTitle></CardHeader>
      <CardBody>
        <form className="space-y-4" onSubmit={(e) => { e.preventDefault(); run(() => updateTax({ vatRate: rate, vatNumber: num, inclusive })); }}>
          <div className="grid grid-cols-2 gap-4">
            <div><Label htmlFor={`${id}-vat`}>{t("settingsForms.tax.rate")}</Label><Input id={`${id}-vat`} type="number" step="0.1" min={0} max={100} value={rate} onChange={(e) => setRate(Number(e.target.value))} className="tnum" /></div>
            <div><Label htmlFor={`${id}-vatno`}>{t("settingsForms.tax.number")}</Label><Input id={`${id}-vatno`} value={num} onChange={(e) => setNum(e.target.value)} placeholder="CHE-123.456.789" /></div>
          </div>
          <label className="flex items-center gap-2 text-sm text-ink-2"><input type="checkbox" checked={inclusive} onChange={(e) => setInclusive(e.target.checked)} className="accent-maroon" /> {t("settingsForms.tax.inclusive")}</label>
          <SaveRow busy={busy} msg={msg} />
        </form>
      </CardBody>
    </Card>
  );
}

export function PrivacyForm({ s }: { s: ClubSettings }) {
  const { busy, msg, run } = useSaver();
  const t = useT();
  const [att, setAtt] = React.useState(s.privacy.parentAttendanceVisible);
  const [media, setMedia] = React.useState(s.privacy.shareMediaInternally);
  return (
    <Card className="max-w-2xl">
      <CardHeader><CardTitle>{t("settingsForms.privacy.title")}</CardTitle></CardHeader>
      <CardBody>
        <form className="space-y-3" onSubmit={(e) => { e.preventDefault(); run(() => updatePrivacy({ parentAttendanceVisible: att, shareMediaInternally: media })); }}>
          <label className="flex items-center gap-2 text-sm text-ink-2"><input type="checkbox" checked={att} onChange={(e) => setAtt(e.target.checked)} className="accent-maroon" /> {t("settingsForms.privacy.attendance")}</label>
          <label className="flex items-center gap-2 text-sm text-ink-2"><input type="checkbox" checked={media} onChange={(e) => setMedia(e.target.checked)} className="accent-maroon" /> {t("settingsForms.privacy.media")}</label>
          <SaveRow busy={busy} msg={msg} />
        </form>
      </CardBody>
    </Card>
  );
}

export function RetentionForm({ s }: { s: ClubSettings }) {
  const { busy, msg, run } = useSaver();
  const t = useT();
  const id = React.useId();
  const [months, setMonths] = React.useState(s.retention.months);
  return (
    <Card className="max-w-2xl">
      <CardHeader><CardTitle>{t("settingsForms.retention.title")}</CardTitle></CardHeader>
      <CardBody>
        <form className="space-y-3" onSubmit={(e) => { e.preventDefault(); run(() => updateRetention(months)); }}>
          <div><Label htmlFor={`${id}-months`}>{t("settingsForms.retention.months")}</Label><Input id={`${id}-months`} type="number" min={1} value={months} onChange={(e) => setMonths(Number(e.target.value))} className="tnum max-w-[140px]" /></div>
          <p className="text-xs text-ink-4">{t("settingsForms.retention.hint")}</p>
          <SaveRow busy={busy} msg={msg} />
        </form>
      </CardBody>
    </Card>
  );
}
