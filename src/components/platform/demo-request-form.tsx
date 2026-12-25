"use client";

import { useMemo, useState, useTransition } from "react";
import { Button } from "@/components/ui";
import { FieldHint, Input, Label, Select, Textarea } from "@/components/ui/input";
import { useT } from "@/lib/i18n/client";
import { submitDemoRequest } from "@/lib/platform/demo-request";
import { ATHLETE_BANDS } from "@/lib/platform/demo-request-schema";

/** "Book a demo" form, shown on /signup while self-serve signup is closed. */
export function DemoRequestForm({
  sports,
  countries,
  renderedToken,
  privacyHref,
}: {
  sports: { code: string; name: string }[];
  countries: string[];
  /** Server-signed render time (fill-time trap); posted back unchanged. */
  renderedToken: string | null;
  /** Privacy notice that covers demo requests. */
  privacyHref: string;
}) {
  const t = useT();
  const [form, setForm] = useState({
    name: "", email: "", organization: "", phone: "", role: "", sport: "", country: "", athletesBand: "", message: "", website: "",
  });
  const [consent, setConsent] = useState(false);
  const [msg, setMsg] = useState<{ ok: boolean; text: string } | null>(null);
  const [pending, start] = useTransition();
  const regionName = useMemo(() => {
    try {
      const dn = new Intl.DisplayNames([t.locale], { type: "region" });
      return (c: string) => dn.of(c) ?? c;
    } catch {
      return (c: string) => c;
    }
  }, [t.locale]);
  const set = (k: keyof typeof form) => (e: { target: { value: string } }) => setForm((f) => ({ ...f, [k]: e.target.value }));

  if (msg?.ok) {
    return (
      <div role="status" className="space-y-2">
        <h2 className="font-display text-xl font-semibold text-ink">{t("signupGate.demo.thanksTitle")}</h2>
        <p className="text-sm text-ink-2">{msg.text}</p>
      </div>
    );
  }

  const submit = (e: React.FormEvent) => {
    e.preventDefault();
    setMsg(null);
    start(async () => {
      const r = await submitDemoRequest({ ...form, consent: consent as true, renderedToken });
      setMsg(r.ok ? { ok: true, text: r.message } : { ok: false, text: r.error });
    });
  };

  return (
    <form onSubmit={submit} className="space-y-4" noValidate>
      <div className="grid gap-4 sm:grid-cols-2">
        <div>
          <Label htmlFor="dr-name">{t("signupGate.demo.fields.name")}</Label>
          <Input id="dr-name" value={form.name} onChange={set("name")} maxLength={120} required autoComplete="name" />
        </div>
        <div>
          <Label htmlFor="dr-email">{t("signupGate.demo.fields.email")}</Label>
          <Input id="dr-email" type="email" value={form.email} onChange={set("email")} maxLength={254} required autoComplete="email" />
        </div>
        <div>
          <Label htmlFor="dr-org">{t("signupGate.demo.fields.organization")}</Label>
          <Input id="dr-org" value={form.organization} onChange={set("organization")} maxLength={160} required autoComplete="organization" />
        </div>
        <div>
          <Label htmlFor="dr-role">{t("signupGate.demo.fields.role")}</Label>
          <Input id="dr-role" value={form.role} onChange={set("role")} maxLength={80} autoComplete="organization-title" />
        </div>
        <div>
          <Label htmlFor="dr-phone">{t("signupGate.demo.fields.phone")}</Label>
          <Input id="dr-phone" type="tel" value={form.phone} onChange={set("phone")} maxLength={40} autoComplete="tel" />
        </div>
        <div>
          <Label htmlFor="dr-country">{t("signupGate.demo.fields.country")}</Label>
          <Select id="dr-country" value={form.country} onChange={set("country")}>
            <option value="">{t("signupGate.demo.choose")}</option>
            {countries.map((c) => (
              <option key={c} value={c}>{regionName(c)}</option>
            ))}
          </Select>
        </div>
        <div>
          <Label htmlFor="dr-sport">{t("signupGate.demo.fields.sport")}</Label>
          <Select id="dr-sport" value={form.sport} onChange={set("sport")}>
            <option value="">{t("signupGate.demo.choose")}</option>
            {sports.map((s) => (
              <option key={s.code} value={s.code}>{s.name}</option>
            ))}
            <option value="other">{t("signupGate.demo.otherSport")}</option>
          </Select>
        </div>
        <div>
          <Label htmlFor="dr-size">{t("signupGate.demo.fields.size")}</Label>
          <Select id="dr-size" value={form.athletesBand} onChange={set("athletesBand")}>
            <option value="">{t("signupGate.demo.choose")}</option>
            {ATHLETE_BANDS.map((b) => (
              <option key={b} value={b}>{t.dynamic(`signupGate.demo.bands.${b}`)}</option>
            ))}
          </Select>
        </div>
      </div>
      <div>
        <Label htmlFor="dr-message">{t("signupGate.demo.fields.message")}</Label>
        <Textarea id="dr-message" value={form.message} onChange={set("message")} rows={4} maxLength={3000} />
        <FieldHint>{t("signupGate.demo.messageHint")}</FieldHint>
      </div>
      {/* Honeypot: hidden from people, filled by bots. */}
      <div aria-hidden className="absolute -left-[9999px] h-px w-px overflow-hidden">
        <label htmlFor="dr-website">{t("signupGate.demo.fields.website")}</label>
        <input id="dr-website" tabIndex={-1} autoComplete="off" value={form.website} onChange={set("website")} />
      </div>
      <label className="flex items-start gap-3 text-sm text-ink-2">
        <input type="checkbox" className="mt-0.5 h-4 w-4 accent-[var(--brand-primary)]" checked={consent} onChange={(e) => setConsent(e.target.checked)} />
        <span>
          {t("signupGate.demo.consent")}{" "}
          <a href={privacyHref} target="_blank" rel="noopener noreferrer" className="text-ink underline underline-offset-2">
            {t("signupGate.demo.privacyLink")}
          </a>
        </span>
      </label>
      <div className="flex flex-wrap items-center gap-3">
        <Button type="submit" loading={pending} disabled={!consent}>
          {t("signupGate.demo.submit")}
        </Button>
        <span aria-live="polite">{msg && !msg.ok && <span role="alert" className="text-sm text-danger">{msg.text}</span>}</span>
      </div>
    </form>
  );
}
