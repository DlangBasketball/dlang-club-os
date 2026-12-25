import { I18nProvider } from "./client";
import { getLocaleContext } from "./server";
import { devFallbackMessages, getClientMessages, type ClientKeyGroup, type ClientKeyScope } from "./client-catalog";

/**
 * Client i18n provider for one layout scope (PERF-05): serialises only the
 * catalog keys that scope's client components use instead of the whole
 * catalog. Render it in the layout that owns the scope (the scope names are
 * declared in scripts/i18n-client-keys.mjs, which derives the allow-list).
 * Same locale context as the root provider.
 */
export async function ScopedI18nProvider({ scope, section, children }: { scope: ClientKeyGroup; section?: string; children: React.ReactNode }) {
  const ctx = await getLocaleContext();
  // Section (PERF-wave1): a directory inside the scope whose layout renders
  // this provider with `section`; it sends only the keys its own pages need
  // beyond the scope's shell catalog, merged on the client (`inherit`). The
  // literal `scope="..." section="..."` props are what the generator reads.
  const id = (section ? `${scope}/${section}` : scope) as ClientKeyScope;
  return (
    <I18nProvider ctx={ctx} messages={getClientMessages(id, ctx.catalogLocale)} devFallback={devFallbackMessages(ctx.catalogLocale)} inherit={!!section}>
      {children}
    </I18nProvider>
  );
}
