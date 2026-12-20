/**
 * Strings for src/app/global-error.tsx only.
 *
 * global-error replaces the root layout, so it renders without the
 * I18nProvider and must not import the ~700 KB catalogs into the client
 * bundle. These values are copies of the catalog keys named below and are
 * kept identical by tests/unit/global-error-strings.test.ts: change the
 * catalogs first, then copy here.
 */
export type GlobalErrorStrings = {
  /** common.routeError.title */ title: string;
  /** common.routeError.body */ body: string;
  /** common.routeError.reference ("{ref}" placeholder) */ reference: string;
  /** common.routeError.retry */ retry: string;
  /** systemPages.globalError.reload */ reload: string;
};

export const GLOBAL_ERROR_STRINGS: Record<"en" | "fr" | "de" | "it" | "es", GlobalErrorStrings> = {
  en: {
    title: "Something went wrong",
    body: "This page couldn't load its data. Nothing was changed: try again, or reload the page in a moment.",
    reference: "Reference: {ref}",
    retry: "Try again",
    reload: "Reload the page",
  },
  fr: {
    title: "Une erreur s'est produite",
    body: "Cette page n'a pas pu charger ses données. Rien n'a été modifié : réessayez ou rechargez la page dans un instant.",
    reference: "Référence : {ref}",
    retry: "Réessayer",
    reload: "Recharger la page",
  },
  de: {
    title: "Etwas ist schiefgelaufen",
    body: "Diese Seite konnte ihre Daten nicht laden. Es wurde nichts geändert: Versuchen Sie es erneut oder laden Sie die Seite gleich neu.",
    reference: "Referenz: {ref}",
    retry: "Erneut versuchen",
    reload: "Seite neu laden",
  },
  it: {
    title: "Qualcosa è andato storto",
    body: "Questa pagina non è riuscita a caricare i dati. Non è stato modificato nulla: riprova o ricarica la pagina tra un momento.",
    reference: "Riferimento: {ref}",
    retry: "Riprova",
    reload: "Ricarica la pagina",
  },
  es: {
    title: "Algo salió mal",
    body: "Esta página no pudo cargar sus datos. No se ha cambiado nada: vuelve a intentarlo o recarga la página en un momento.",
    reference: "Referencia: {ref}",
    retry: "Reintentar",
    reload: "Recargar la página",
  },
};

/** Pick the strings for a locale cookie / navigator language ("fr-CH" -> fr). */
export function globalErrorStrings(lang: string | null | undefined): GlobalErrorStrings {
  const base = (lang ?? "").toLowerCase().split(/[-_]/)[0] as keyof typeof GLOBAL_ERROR_STRINGS;
  return GLOBAL_ERROR_STRINGS[base] ?? GLOBAL_ERROR_STRINGS.en;
}
