import * as React from "react";
import { Avatar, Badge } from "@/components/ui";
import type { Translator } from "@/lib/i18n/translator";
import { cn } from "@/lib/utils";
import { rosterName } from "./view";
import type { PlayerRosterRow } from "./types";

/**
 * Team roster for a player (spec §3.6): first name + last initial, jersey
 * number and position. Nothing else: no full name, date of birth, contact,
 * medical data or attendance. A photo only when the teammate has media
 * consent (the server signs it; otherwise initials).
 */
export function TeammatesList({ rows, photos, t }: { rows: PlayerRosterRow[]; photos?: Map<string, string | null>; t: Translator }) {
  const sorted = [...rows].sort((a, b) => (a.jerseyNumber ?? 999) - (b.jerseyNumber ?? 999) || a.firstName.localeCompare(b.firstName));
  return (
    <ul className="divide-y divide-border-soft" data-testid="teammates">
      {sorted.map((r) => {
        const name = rosterName(r.firstName, r.lastInitial);
        return (
          <li key={r.athleteId} className={cn("flex items-center gap-3 py-3 first:pt-0 last:pb-0", r.isMe && "font-bold")}>
            <span aria-hidden className="athletic-num w-9 shrink-0 text-center text-2xl text-brand-primary">{r.jerseyNumber ?? "–"}</span>
            <Avatar name={name} src={photos?.get(r.athleteId) ?? null} size="md" tone="neutral" />
            <span className="min-w-0 flex-1">
              <span className="block truncate text-base text-text">{name}</span>
              <span className="sr-only">{r.jerseyNumber !== null ? t("playerPortal.team.number", { number: r.jerseyNumber }) : ""}</span>
            </span>
            <span className="flex shrink-0 items-center gap-1.5">
              {r.position && <Badge>{r.position}</Badge>}
              {r.isMe && <Badge tone="brand">{t("playerPortal.team.you")}</Badge>}
            </span>
          </li>
        );
      })}
    </ul>
  );
}
