import * as React from "react";
import Link from "next/link";

/** Home-screen header: small date / context line, then one big condensed title. */
export function HomeHeader({ eyebrow, title, actions }: { eyebrow?: React.ReactNode; title: React.ReactNode; actions?: React.ReactNode }) {
  return (
    <header className="flex flex-col gap-4 sm:flex-row sm:items-end sm:justify-between">
      <div className="min-w-0">
        {eyebrow && <p className="athletic-eyebrow">{eyebrow}</p>}
        <h1 className="athletic-title mt-1.5 text-balance text-[48px] text-text sm:text-[64px]">{title}</h1>
      </div>
      {actions && <div className="flex flex-wrap items-center gap-2">{actions}</div>}
    </header>
  );
}

/** A big-number tile (home screens). */
export function NumberTile({ label, value, hint, tone, href }: {
  label: string; value: React.ReactNode; hint?: React.ReactNode; tone?: "warning" | "success" | "brand"; href?: string;
}) {
  const color = tone === "warning" ? "text-warning" : tone === "success" ? "text-success" : tone === "brand" ? "text-brand-primary" : "text-text";
  const body = (
    <>
      <p className="athletic-eyebrow">{label}</p>
      <p className={`athletic-num mt-2 text-[40px] sm:text-[48px] ${color}`}>{value}</p>
      {hint && <p className="mt-1 text-sm text-text-muted">{hint}</p>}
    </>
  );
  return href
    ? <Link href={href} className="card-tile block p-5 transition-colors hover:border-border-strong">{body}</Link>
    : <div className="card-tile p-5">{body}</div>;
}

/** "Sunday 20 December" / "Sun 20": a home-screen date without the year, in the club's locale and time zone. */
export function dayLabel(d: Date | string, locale: string, timeZone: string, width: "long" | "short" = "long"): string {
  const date = typeof d === "string" ? new Date(d) : d;
  return new Intl.DateTimeFormat(locale, width === "long"
    ? { weekday: "long", day: "numeric", month: "long", timeZone }
    : { weekday: "short", day: "numeric", timeZone }).format(date);
}
