import * as React from "react";
import { BrandMark } from "@/components/layout/brand-mark";
import { LanguageSwitcher } from "@/components/i18n/language-switcher";
import { cn } from "@/lib/utils";

/**
 * Frame of the sign-in side pages (forgot / update password, MFA, invites,
 * account security): club brand, language switch, one card with a condensed
 * athletic heading. Mobile first (390 px), theme tokens only.
 */
export function AuthShell({
  title,
  eyebrow,
  icon,
  intro,
  children,
  wide = false,
}: {
  title: React.ReactNode;
  eyebrow?: React.ReactNode;
  icon?: React.ReactNode;
  intro?: React.ReactNode;
  children?: React.ReactNode;
  wide?: boolean;
}) {
  return (
    <div className="relative min-h-dvh bg-bg-secondary">
      <header className="mx-auto flex w-full max-w-2xl items-center justify-between gap-3 px-4 py-5">
        <BrandMark />
        <LanguageSwitcher />
      </header>
      <main className={cn("mx-auto w-full px-4 pb-12", wide ? "max-w-2xl" : "max-w-md")}>
        <div className="section-card animate-fade-up p-5 sm:p-7">
          {eyebrow && <p className="text-xs font-bold uppercase tracking-[0.16em] text-brand-primary">{eyebrow}</p>}
          <h1 className="athletic-title mt-1 flex items-center gap-2 text-[2rem] text-text">
            {icon && <span aria-hidden className="shrink-0 text-brand-primary [&>svg]:h-7 [&>svg]:w-7">{icon}</span>}
            <span className="min-w-0">{title}</span>
          </h1>
          {intro && <div className="mt-3 text-sm leading-relaxed text-text-secondary">{intro}</div>}
          <div className="mt-6">{children}</div>
        </div>
      </main>
    </div>
  );
}

/** Polite status / alert line under a form (aria-live). */
export function FormMessage({ msg, id }: { msg: { ok: boolean; text: string } | null; id?: string }) {
  return (
    <p id={id} role={msg && !msg.ok ? "alert" : "status"} aria-live="polite" className={cn("min-h-[1.25rem] text-sm", msg?.ok ? "text-success" : "text-danger")}>
      {msg?.text ?? ""}
    </p>
  );
}
