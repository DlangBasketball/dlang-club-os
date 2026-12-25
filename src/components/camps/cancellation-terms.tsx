"use client";
import { useLocale, useT } from "@/lib/i18n/client";
import { groupTerms, type TermsByLocale } from "@/lib/camps/terms";

/** The camps' own cancellation terms, in the reader's language. Renders nothing when a camp has none. */
export function CancellationTerms({ items, showNames = false, showTitle = true, className = "" }: {
  items: { name: string; terms: TermsByLocale | null | undefined }[];
  /** Basket: say which camps each text belongs to. */
  showNames?: boolean;
  showTitle?: boolean;
  className?: string;
}) {
  const t = useT();
  const groups = groupTerms(items, useLocale());
  if (!groups.length) return null;
  return (
    <div className={`space-y-2 text-sm ${className}`} data-testid="cancellation-terms">
      {showTitle && <div className="font-medium text-ink">{t("camps.terms.title")}</div>}
      {groups.map((g) => (
        <div key={g.text}>
          {showNames && <div className="text-xs font-medium text-ink">{g.names.join(", ")}</div>}
          <p lang={g.lang} className="whitespace-pre-line leading-relaxed text-ink-2">{g.text}</p>
        </div>
      ))}
    </div>
  );
}
