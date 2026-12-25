import type { Metadata, Viewport } from "next";
import { Barlow_Condensed, Fraunces, Geist, Geist_Mono } from "next/font/google";
import "./globals.css";
import { getTenant } from "@/lib/tenant/server";
import { TenantProvider } from "@/lib/tenant/context";
import { TenantGate } from "@/components/layout/tenant-gate";
import { brandingForScheme, brandingToCssVars, cssVarsDeclarations, googleFontsHref, isDarkPalette } from "@/lib/tenant/theme";
import { THEME_COOKIE, parseThemePreference } from "@/lib/theme/preference";
import { getLocaleContext, getTranslations } from "@/lib/i18n/server";
import { localizeTerminology } from "@/lib/tenant/terms";
import { cookies, headers } from "next/headers";
import { siteDocumentLang } from "@/lib/site/resolve";
import { devFallbackMessages, getClientMessages } from "@/lib/i18n/client-catalog";
import { I18nProvider } from "@/lib/i18n/client";
import { CookieConsentBanner } from "@/components/compliance/cookie-consent-banner";
import { CONSENT_COOKIE, parseConsent } from "@/lib/compliance/cookies";
import { PwaRegister } from "@/components/pwa/pwa-register";
import { MANIFEST_PATH, iconUrl, iconVersion } from "@/lib/pwa/manifest";

// Design-system fonts (docs/design/DESIGN_SYSTEM.md). Each exposes a CSS
// variable consumed by --font-display / --font-ui / --font-mono in globals.css.
// A tenant with custom fonts overrides those tokens (src/lib/tenant/theme.ts).
//
// Preloading (PERF-07): `subsets` only decides which files are preloaded; the
// @font-face rules still cover latin-ext (and more) through unicode-range, so
// accented names load on demand. Only the faces the app chrome paints first
// (Geist UI text, Barlow Condensed headings) are preloaded, Latin only.
// Fraunces (club website headings) and Geist Mono (figures) load on use.
const fontDisplay = Fraunces({
  subsets: ["latin", "latin-ext"],
  preload: false,
  variable: "--font-fraunces",
  display: "swap",
  style: ["normal", "italic"],
  axes: ["opsz"],
  fallback: ["Iowan Old Style", "Times New Roman", "serif"],
});
const fontUi = Geist({
  subsets: ["latin"],
  variable: "--font-geist",
  display: "swap",
  fallback: ["system-ui", "-apple-system", "Segoe UI", "Roboto", "sans-serif"],
});
// Athletic display face: heavy condensed capitals for page titles and big numbers.
const fontCondensed = Barlow_Condensed({
  subsets: ["latin"],
  weight: ["700", "800", "900"],
  variable: "--font-condensed",
  display: "swap",
  fallback: ["Arial Narrow", "system-ui", "sans-serif"],
});
const fontMono = Geist_Mono({
  subsets: ["latin", "latin-ext"],
  preload: false,
  variable: "--font-geist-mono",
  display: "swap",
  fallback: ["ui-monospace", "Menlo", "monospace"],
});

/** Per-tenant <title>, description and favicon. */
export async function generateMetadata(): Promise<Metadata> {
  const tenant = await getTenant();
  const icon = tenant.branding.faviconUrl ?? tenant.branding.logoUrl;
  // The club's own product name ("DLang OS"); falls back to the club name.
  const app = tenant.appName;
  return {
    title: { default: app, template: `%s · ${app}` },
    description: app === tenant.name ? app : `${app} · ${tenant.name}`,
    applicationName: app,
    // Installable club app (PWA): per-tenant manifest + generated icons.
    manifest: MANIFEST_PATH,
    appleWebApp: { capable: true, title: app, statusBarStyle: isDarkPalette(tenant.branding) ? "black" : "default" },
    icons: {
      ...(icon ? { icon } : {}),
      apple: [{ url: iconUrl("apple-touch", iconVersion(tenant)), sizes: "180x180", type: "image/png" }],
    },
    // Next emits only mobile-web-app-capable; older iOS still reads the apple- prefixed tag.
    other: { "apple-mobile-web-app-capable": "yes" },
  };
}

export async function generateViewport(): Promise<Viewport> {
  const tenant = await getTenant();
  const pref = parseThemePreference((await cookies()).get(THEME_COOKIE)?.value);
  const scheme = pref ?? (isDarkPalette(tenant.branding) ? "dark" : "light");
  if (scheme === "system") return { colorScheme: "light dark", themeColor: tenant.branding.colors.background };
  return {
    themeColor: brandingForScheme(tenant.branding, scheme).colors.background,
    colorScheme: scheme,
  };
}

export default async function RootLayout({ children }: { children: React.ReactNode }) {
  const tenant = await getTenant();
  // No orgId: the signed-in user's org wins (then the host tenant), the same
  // context server pages get from getFormatter()/getTranslations(), so the
  // client I18nProvider and server-rendered numbers/dates agree.
  const i18n = await getLocaleContext();
  // Club website pages carry their own content language (any BCP 47 tag,
  // right-to-left ones included); the middleware passes the path.
  const siteDoc = await siteDocumentLang((await headers()).get("x-site-path"));
  // Tenant theme -> design-system CSS variables on <html>: the inline style
  // beats the :root defaults (and the light-theme block) in globals.css, so
  // the whole UI rebrands with no component changes.
  // Colour scheme (UX-18): the user's choice from the theme switcher (cookie),
  // else the club's own palette (dark for DLang). Brand hues stay the club's
  // in both schemes. Rendered on the server, so there is no flash.
  const cookieStore = await cookies();
  const pref = parseThemePreference(cookieStore.get(THEME_COOKIE)?.value);
  const scheme = pref ?? (isDarkPalette(tenant.branding) ? "dark" : "light");
  // Cookie banner server-rendered when no choice is stored (PERF-06); embeds never show it.
  const requestPath = (await headers()).get("x-request-path") ?? "";
  const consentPending = !parseConsent(cookieStore.get(CONSENT_COOKIE)?.value) && !requestPath.startsWith("/embed");
  const fontsHref = googleFontsHref(tenant.branding);
  const dark = scheme === "dark";
  // "system": both palettes in a <style> rule, switched by prefers-color-scheme
  // (an inline style cannot hold a media query). Selector specificity beats the
  // :root[data-theme="system"] defaults in globals.css.
  const systemCss = scheme === "system"
    ? `:root[data-theme="system"][data-tenant]{${cssVarsDeclarations(brandingToCssVars(brandingForScheme(tenant.branding, "dark")))};color-scheme:dark}` +
      `@media (prefers-color-scheme: light){:root[data-theme="system"][data-tenant]{${cssVarsDeclarations(brandingToCssVars(brandingForScheme(tenant.branding, "light")))};color-scheme:light}}`
    : null;
  const htmlStyle = scheme === "system"
    ? undefined
    : ({ ...brandingToCssVars(brandingForScheme(tenant.branding, scheme)), colorScheme: scheme } as React.CSSProperties);
  return (
    <html
      lang={siteDoc?.lang ?? i18n.catalogLocale}
      dir={siteDoc?.dir ?? i18n.dir}
      className={`${fontDisplay.variable} ${fontUi.variable} ${fontCondensed.variable} ${fontMono.variable}${dark ? " dark" : ""}`}
      style={htmlStyle}
      data-theme={scheme}
      data-theme-pref={pref ?? "default"}
      data-tenant={tenant.slug}
    >
      <head>
        {systemCss && <style id="tenant-theme-system" dangerouslySetInnerHTML={{ __html: systemCss }} />}
        {fontsHref && (
          <>
            <link rel="preconnect" href="https://fonts.googleapis.com" />
            <link rel="preconnect" href="https://fonts.gstatic.com" crossOrigin="" />
            <link rel="stylesheet" href={fontsHref} />
          </>
        )}
      </head>
      <body>
        <TenantProvider tenant={{ ...tenant, terminology: localizeTerminology(tenant.terminology, await getTranslations()) }}>
          {/* Only the root scope's client keys (PERF-05); route groups add their own ScopedI18nProvider. */}
          <I18nProvider ctx={i18n} messages={getClientMessages("root", i18n.catalogLocale)} devFallback={devFallbackMessages(i18n.catalogLocale)}>
            <TenantGate tenant={tenant}>{children}</TenantGate>
            <CookieConsentBanner policyHref={`/legal/${tenant.slug}/cookies`} initialOpen={consentPending} />
            <PwaRegister />
          </I18nProvider>
        </TenantProvider>
      </body>
    </html>
  );
}
