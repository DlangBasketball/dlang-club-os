/**
 * User colour-scheme preference (UX-18): "system" follows the OS, "dark" and
 * "light" force a scheme. Stored in a first-party cookie the user sets
 * explicitly from the theme switcher (a user-interface customisation the user
 * asked for, so it is not an optional tracking cookie). No cookie = the club's
 * own default (the tenant palette: dark for DLang).
 */
export const THEME_COOKIE = "theme";
export const THEME_PREFERENCES = ["system", "dark", "light"] as const;
export type ThemePreference = (typeof THEME_PREFERENCES)[number];
export const THEME_COOKIE_MAX_AGE = 60 * 60 * 24 * 365;

export function parseThemePreference(v: string | null | undefined): ThemePreference | null {
  return (THEME_PREFERENCES as readonly string[]).includes(v ?? "") ? (v as ThemePreference) : null;
}
