import Link from "next/link";
import { Compass } from "lucide-react";
import { getTranslations } from "@/lib/i18n/server";

/**
 * Branded, translated 404 (UX-03). Rendered by the root not-found.tsx (public
 * pages and unknown URLs) and by the per-area not-found.tsx files, which pass
 * their area home so a signed-in user lands back on their own dashboard.
 */
export async function NotFoundView({ areaHome }: { areaHome?: string }) {
  const t = await getTranslations();
  return (
    <main className="flex min-h-[60vh] items-center justify-center px-4 py-16">
      <div className="mx-auto max-w-md text-center animate-fade-up">
        <div aria-hidden className="mx-auto mb-5 flex h-14 w-14 items-center justify-center rounded-full border border-brand-primary/25 bg-brand-primary-soft text-brand-primary">
          <Compass className="h-6 w-6" />
        </div>
        <p className="font-mono text-xs uppercase tracking-widest text-text-muted">{t("systemPages.notFound.code")}</p>
        <h1 className="mt-2 font-display text-2xl font-bold text-text sm:text-3xl">{t("systemPages.notFound.title")}</h1>
        <p className="mt-3 text-sm text-text-secondary">{t("systemPages.notFound.body")}</p>
        <div className="mt-7 flex flex-col items-center justify-center gap-3 sm:flex-row">
          {areaHome && (
            <Link href={areaHome} className="inline-flex min-h-11 items-center justify-center rounded-md bg-brand-primary px-5 text-sm font-semibold text-on-brand hover:bg-brand-primary-dark focus-visible:outline-none focus-visible:shadow-focus">
              {t("systemPages.notFound.areaHome")}
            </Link>
          )}
          <Link href="/" className={areaHome
            ? "inline-flex min-h-11 items-center justify-center rounded-md border border-border px-5 text-sm font-medium text-text hover:bg-surface-elevated focus-visible:outline-none focus-visible:shadow-focus"
            : "inline-flex min-h-11 items-center justify-center rounded-md bg-brand-primary px-5 text-sm font-semibold text-on-brand hover:bg-brand-primary-dark focus-visible:outline-none focus-visible:shadow-focus"}>
            {t("systemPages.notFound.home")}
          </Link>
        </div>
      </div>
    </main>
  );
}
