import { I18nProvider } from "./client";
import { getLocaleContext } from "./server";
import { devFallbackMessages, getClientMessages, type ClientKeyScope } from "./client-catalog";

/**
 * Client i18n provider for one layout scope (PERF-05): serialises only the
 * catalog keys that scope's client components use instead of the whole
 * catalog. Render it in the layout that owns the scope (the scope names are
 * declared in scripts/i18n-client-keys.mjs, which derives the allow-list).
 * Same locale context as the root provider.
 */
export async function ScopedI18nProvider({ scope, children }: { scope: ClientKeyScope; children: React.ReactNode }) {
  const ctx = await getLocaleContext();
  return (
    <I18nProvider ctx={ctx} messages={getClientMessages(scope, ctx.catalogLocale)} devFallback={devFallbackMessages(ctx.catalogLocale)}>
      {children}
    </I18nProvider>
  );
}
