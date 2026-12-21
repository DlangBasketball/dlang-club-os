import * as React from "react";
import Link from "next/link";
import { Avatar } from "@/components/ui";
import { cn } from "@/lib/utils";

/**
 * Player hero card (athletic template): brand gradient, round photo at the
 * top right with a light ring (initials when there is no photo), a huge
 * faded jersey number as a watermark (only when the player has a number),
 * an eyebrow ("EYBL U16 · #9") and the name in big condensed capitals.
 *
 * `photoUrl` is a short-lived signed URL of the athlete's private photo
 * (photoUrlsForAthletes / signAthletePhotos); the photo is shown as is.
 * Everything is themed through CSS variables (.player-hero in globals.css).
 */
export function PlayerHero({
  name,
  photoUrl,
  photoAlt,
  teamName,
  jerseyNumber,
  eyebrow,
  href,
  compact,
  children,
  actions,
  className,
  headingLevel = 2,
}: {
  name: string;
  photoUrl: string | null;
  /** Alt text for the photo (e.g. t("athletePhoto.alt", { name })). */
  photoAlt?: string;
  teamName?: string | null;
  jerseyNumber?: number | null;
  /** Overrides the default "Team · #9" eyebrow. */
  eyebrow?: React.ReactNode;
  /** Makes the name a link (e.g. the player's page). */
  href?: string;
  /** Smaller variant for the horizontal strip ("All players"). */
  compact?: boolean;
  /** Extra content under the name (chips, meta line). */
  children?: React.ReactNode;
  /** Buttons placed at the bottom (e.g. edit cover / photo). */
  actions?: React.ReactNode;
  className?: string;
  headingLevel?: 1 | 2 | 3;
}) {
  const hasJersey = jerseyNumber !== null && jerseyNumber !== undefined;
  const line = eyebrow ?? ([teamName, hasJersey ? `#${jerseyNumber}` : null].filter(Boolean).join(" · ") || null);
  const H = `h${headingLevel}` as "h1" | "h2" | "h3";
  return (
    <article className={cn("player-hero", compact ? "player-hero-compact p-5" : "p-5 sm:p-6", className)}>
      {hasJersey && <span aria-hidden className="player-hero-watermark">{jerseyNumber}</span>}
      <div className="flex items-start justify-between gap-4">
        <div className={cn("min-w-0 flex-1", compact ? "pt-8" : "pt-12 sm:pt-14")}>
          {line && <p className="athletic-eyebrow truncate">{line}</p>}
          <H className={cn("athletic-title mt-1.5 break-words text-balance text-on-brand", compact ? "text-[40px]" : "text-[48px] sm:text-[60px]")}>
            {href ? <Link href={href as never} className="after:absolute after:inset-0 after:rounded-[var(--radius-card)] after:content-[''] focus-visible:outline-none focus-visible:after:shadow-focus">{name}</Link> : name}
          </H>
          {children && <div className="relative mt-2">{children}</div>}
        </div>
        <Avatar
          name={name}
          src={photoUrl}
          alt={photoUrl ? photoAlt ?? name : undefined}
          size="2xl"
          tone="neutral"
          className={cn("player-hero-photo", compact ? "h-16 w-16 text-xl" : "h-20 w-20 text-2xl sm:h-24 sm:w-24")}
        />
      </div>
      {actions && <div className="relative mt-4 flex flex-wrap gap-2">{actions}</div>}
    </article>
  );
}
