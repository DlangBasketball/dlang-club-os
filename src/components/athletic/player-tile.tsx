import * as React from "react";
import { Avatar } from "@/components/ui/avatar";
import { cn } from "@/lib/utils";

/**
 * Compact roster tile (coach team page): round photo or initials, a faded
 * jersey number in the corner, the name (two lines max), then a small meta
 * line (position) and an optional status chip. Theme tokens only.
 */
export function PlayerTile({
  name,
  jersey,
  jerseyLabel,
  photoUrl,
  meta,
  status,
  dimmed,
  className,
}: {
  name: string;
  jersey: number | null;
  /** Accessible jersey text ("No. 9"), from the catalogs. */
  jerseyLabel?: string;
  photoUrl?: string | null;
  meta?: React.ReactNode;
  status?: React.ReactNode;
  dimmed?: boolean;
  className?: string;
}) {
  return (
    <div className={cn("player-tile", dimmed && "opacity-60", className)}>
      {jersey !== null && <span aria-hidden className="player-tile-jersey">{jersey}</span>}
      <Avatar name={name} src={photoUrl ?? null} size="xl" />
      <div className="min-w-0 max-w-full">
        <p className="line-clamp-2 text-sm font-bold leading-tight text-text [overflow-wrap:anywhere]">{name}</p>
        {(jerseyLabel || meta) && (
          <p className="mt-0.5 truncate text-xs text-text-muted">
            {jerseyLabel && <span className="tnum font-bold text-text-secondary">{jerseyLabel}</span>}
            {jerseyLabel && meta ? " · " : null}
            {meta}
          </p>
        )}
      </div>
      {status}
    </div>
  );
}

/** Responsive grid of PlayerTiles (3 across on a phone). */
export function PlayerTileGrid({ children, className }: { children: React.ReactNode; className?: string }) {
  return <ul className={cn("grid grid-cols-3 gap-2.5 sm:grid-cols-4", className)}>{children}</ul>;
}
