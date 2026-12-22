"use client";

import * as React from "react";
import { createTranslator, type Messages, type Translator } from "./translator";
import { createFormatter, type Formatter } from "@/lib/format";
import { BASE_LOCALES, DEFAULT_LOCALE, type Locale, type LocaleContext } from "./config";

type I18nValue = {
  ctx: LocaleContext;
  t: Translator;
  f: Formatter;
  /** The catalog this provider translates with (after any `inherit` merge). */
  messages: Messages;
};

type Tree = { [key: string]: string | Tree };

/** Deep merge, `extra` wins; shares untouched subtrees, never mutates its inputs. */
function overlay(base: Tree, extra: Tree): Tree {
  const out: Tree = { ...base };
  for (const [k, v] of Object.entries(extra)) {
    const cur = out[k];
    out[k] = typeof v === "object" && v && typeof cur === "object" && cur ? overlay(cur, v) : v;
  }
  return out;
}

const I18nContext = React.createContext<I18nValue | null>(null);

/**
 * Provides the active locale, its catalog and the tenant formatting context to
 * client components. Rendered by the root layout (and re-rendered nested on
 * tenant-specific public pages such as /register/[slug]).
 */
export function I18nProvider({
  ctx,
  messages: own,
  devFallback,
  inherit = false,
  children,
}: {
  ctx: LocaleContext;
  /** The scope's pruned catalog (src/lib/i18n/client-catalog.ts), not the whole catalog. */
  messages: Messages;
  /** Development only: the full catalog, used (and logged) for keys missing from the allow-list. */
  devFallback?: Messages;
  /**
   * Section providers (PERF-wave1): `messages` holds only the keys the
   * enclosing provider lacks; merge them over its catalog (same locale only).
   */
  inherit?: boolean;
  children: React.ReactNode;
}) {
  const outer = React.useContext(I18nContext);
  const base = inherit && outer && outer.ctx.catalogLocale === ctx.catalogLocale ? outer.messages : null;
  const messages = React.useMemo<Messages>(
    () => (base ? (overlay(base as unknown as Tree, own as unknown as Tree) as unknown as Messages) : own),
    [base, own],
  );
  const value = React.useMemo<I18nValue>(
    () => ({
      ctx,
      t: devFallback ? withAllowListFallback(ctx, messages, devFallback) : createTranslator(ctx.locale, messages, undefined, ctx.intlLocale),
      f: createFormatter({ locale: ctx.intlLocale, currency: ctx.currency, timeZone: ctx.timeZone }),
      messages,
    }),
    [ctx, messages, devFallback],
  );
  return <I18nContext.Provider value={value}>{children}</I18nContext.Provider>;
}

const warned = new Set<string>();

/**
 * Dev-only translator: pruned catalog first, then the full catalog with a
 * console warning, so a stale allow-list is visible without breaking the UI.
 */
function withAllowListFallback(ctx: LocaleContext, messages: Messages, full: Messages): Translator {
  const pruned = createTranslator(ctx.locale, messages, undefined, ctx.intlLocale);
  const all = createTranslator(ctx.locale, full, undefined, ctx.intlLocale);
  const pick = (key: string): Translator => {
    if (pruned.has(key) || !all.has(key)) return pruned;
    if (!warned.has(key)) {
      warned.add(key);
      console.warn(`[i18n] client key not in allow-list: "${key}". Run \`npm run i18n:client-keys\` (scripts/i18n-client-keys.mjs).`);
    }
    return all;
  };
  const t = ((key, values) => pick(key)(key, values)) as Translator;
  t.dynamic = (key, values, fb) => pick(key).dynamic(key, values, fb);
  t.has = (key) => all.has(key);
  t.locale = pruned.locale;
  return t;
}

const FALLBACK_CTX: LocaleContext = {
  locale: DEFAULT_LOCALE,
  catalogLocale: "en-GB",
  dir: "ltr",
  intlLocale: "en-CH",
  currency: "CHF",
  timeZone: "Europe/Zurich",
  country: "CH",
  languages: [...BASE_LOCALES],
  orgId: null,
};

function useI18n(): I18nValue {
  const v = React.useContext(I18nContext);
  if (!v) {
    throw new Error("useT/useFormat/useLocale must be used inside <I18nProvider> (rendered by the root layout).");
  }
  return v;
}

/** Translator for client components: `const t = useT(); t("nav.home")`. */
export function useT(): Translator {
  return useI18n().t;
}

/** Tenant-aware formatter: `const f = useFormat(); f.money(12)`. */
export function useFormat(): Formatter {
  return useI18n().f;
}

/** Active UI locale + tenant context. */
export function useLocale(): Locale {
  return useI18n().ctx.locale;
}

export function useLocaleContext(): LocaleContext {
  return React.useContext(I18nContext)?.ctx ?? FALLBACK_CTX;
}
