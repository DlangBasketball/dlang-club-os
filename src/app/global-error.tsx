"use client";

import "./globals.css";
import { useEffect, useState } from "react";
import { LOCALE_COOKIE } from "@/lib/i18n/config";
import { globalErrorStrings } from "@/lib/i18n/global-error-strings";

function preferredLang(): string | null {
  const m = document.cookie.split("; ").find((c) => c.startsWith(`${LOCALE_COOKIE}=`));
  return m ? decodeURIComponent(m.slice(LOCALE_COOKIE.length + 1)) : navigator.language ?? null;
}

/**
 * Last-resort boundary when the root layout itself fails (UX-27). It replaces
 * <html>, so there is no tenant theme, I18nProvider or app shell: it uses the
 * default design tokens from globals.css and a tiny translated string table.
 */
export default function GlobalError({ error, reset }: { error: Error & { digest?: string }; reset: () => void }) {
  // Server render and first client render agree on English; the visitor's
  // language is applied after mount (no hydration mismatch).
  const [lang, setLang] = useState<string>("en");
  useEffect(() => {
    setLang(preferredLang() ?? "en");
    console.error("global error", error.digest ?? error.message);
  }, [error]);
  const s = globalErrorStrings(lang);
  return (
    <html lang={lang.split(/[-_]/)[0]} data-theme="dark" className="dark">
      <body className="bg-bg text-text">
        <main role="alert" className="flex min-h-screen items-center justify-center px-4 py-16">
          <div className="mx-auto max-w-md rounded-lg border border-border bg-surface p-8 text-center shadow-lg">
            <h1 className="font-display text-2xl font-bold">{s.title}</h1>
            <p className="mt-3 text-sm text-text-secondary">{s.body}</p>
            {error.digest && <p className="mt-3 font-mono text-xs text-text-muted">{s.reference.replace("{ref}", error.digest)}</p>}
            <div className="mt-6 flex flex-col justify-center gap-3 sm:flex-row">
              <button type="button" onClick={() => reset()}
                className="inline-flex min-h-11 items-center justify-center rounded-md bg-brand-primary px-5 text-sm font-semibold text-on-brand hover:bg-brand-primary-dark focus-visible:outline-none focus-visible:shadow-focus">
                {s.retry}
              </button>
              <button type="button" onClick={() => window.location.reload()}
                className="inline-flex min-h-11 items-center justify-center rounded-md border border-border px-5 text-sm font-medium hover:bg-surface-elevated focus-visible:outline-none focus-visible:shadow-focus">
                {s.reload}
              </button>
            </div>
          </div>
        </main>
      </body>
    </html>
  );
}
