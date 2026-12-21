"use client";

import * as React from "react";
import Link from "next/link";
import { CalendarCheck, CircleDollarSign, Gauge, Star } from "lucide-react";
import { Badge, StatCard, statusTone } from "@/components/ui";
import { PlayerHero } from "@/components/athletic/player-hero";
import { cn } from "@/lib/utils";
import { useT } from "@/lib/i18n/client";
import { CoverImage, type CoverEditConfig } from "@/components/media/cover-image";
import type { CoverView } from "@/lib/media/cover";

export type PlayerCardTeam = { teamId: string; teamName: string; color: string | null; jerseyNumber: number | null; position: string | null };

export type PlayerCardStats = {
  attendanceRate: number | null;
  seasonSessions: number;
  evaluation: { score: number | null; emoji: string | null; date: string | null } | null;
  /** null = not shown (role or module). */
  credits: number | null;
};

/**
 * Player-card hero (athletic template, see PlayerHero): brand gradient card
 * with the round photo, jersey watermark, "Team · #9" eyebrow and the name in
 * condensed capitals; position, age, status and team chips under the name;
 * the cover photo (with its editor) below; then quick stat tiles. Used on the admin player profile, the parent child page and the
 * coach view. Text sits on theme tokens only (dark + light themes).
 */
export function PlayerCard({
  name,
  photoUrl,
  cover,
  coverEdit,
  teams,
  positionPref,
  age,
  status,
  familyName,
  familyHref,
  teamHrefBase,
  actions,
  stats,
  showCredits = false,
  badges,
}: {
  name: string;
  photoUrl: string | null;
  cover: CoverView | null;
  coverEdit?: CoverEditConfig | null;
  teams: PlayerCardTeam[];
  positionPref?: string | null;
  age: number | null;
  status?: string | null;
  familyName?: string | null;
  familyHref?: string | null;
  /** Build a link for a team chip (admins); omit for plain chips. */
  /** Link prefix for team chips, e.g. "/admin/teams/" (strings only: this is a client component). */
  teamHrefBase?: string | null;
  actions?: React.ReactNode;
  stats?: PlayerCardStats | null;
  showCredits?: boolean;
  /** Extra status chips next to the player status (e.g. "Sponsored"). */
  badges?: React.ReactNode;
}) {
  const t = useT();
  const primary = teams.find((x) => x.jerseyNumber !== null) ?? teams[0] ?? null;
  const jersey = primary?.jerseyNumber ?? null;
  const rawPosition = primary?.position || positionPref || null;
  const position = rawPosition ? t.dynamic(`participants.positions.${rawPosition}`, undefined, rawPosition) : null;

  const eyebrow = [primary?.teamName, jersey !== null ? `#${jersey}` : null].filter(Boolean).join(" · ") || null;
  const showCover = !!cover?.url || !!coverEdit;

  return (
    <div className="space-y-4">
      {/* Athletic template hero (same look as PlayerHero on the parent / player homes). */}
      <PlayerHero
        name={name}
        photoUrl={photoUrl}
        photoAlt={t("athletePhoto.alt", { name })}
        eyebrow={eyebrow}
        jerseyNumber={jersey}
        headingLevel={1}
        actions={actions}
      >
        <div className="flex flex-wrap items-center gap-x-2 gap-y-1 text-sm text-on-brand/85">
          {position && <span>{position}</span>}
          {position && age !== null && <span aria-hidden>·</span>}
          {age !== null && <span>{t("media.profile.ageYears", { age })}</span>}
          {familyName && (
            <>
              <span aria-hidden>·</span>
              {familyHref ? <Link href={familyHref} className="underline-offset-2 hover:underline">{familyName}</Link> : <span>{familyName}</span>}
            </>
          )}
          {status && (
            <Badge tone={statusTone(status)}>{t.dynamic(`editPeople.athleteStatus.${status}`, undefined, status)}</Badge>
          )}
          {badges}
        </div>
        {teams.length > 0 && (
          <ul className="mt-2.5 flex flex-wrap gap-1.5" aria-label={t("media.roster.teamsTitle")}>
            {teams.map((tm) => {
              const chip = (
                <span className={cn("inline-flex items-center gap-1.5 rounded-full border border-cover-chip-border bg-cover-chip px-2.5 py-1 text-xs font-semibold text-cover-text", teamHrefBase && "hover:border-cover-text")}>
                  <span aria-hidden className="h-2 w-2 rounded-full bg-cover-text" style={tm.color ? { backgroundColor: tm.color } : undefined} />
                  {tm.teamName}
                  {tm.jerseyNumber !== null && <span className="text-cover-text-muted">#{tm.jerseyNumber}</span>}
                </span>
              );
              return <li key={tm.teamId}>{teamHrefBase ? <Link href={`${teamHrefBase}${tm.teamId}`}>{chip}</Link> : chip}</li>;
            })}
          </ul>
        )}
      </PlayerHero>
      {showCover && (
        <CoverImage cover={cover} variant="banner" edit={coverEdit ?? null} className="min-h-[6rem] rounded-[var(--radius-card)] sm:min-h-[8rem]" />
      )}

      {stats && (
        <div className={cn("grid grid-cols-2 gap-3", showCredits ? "lg:grid-cols-4" : "lg:grid-cols-3")}>
          <StatCard
            label={t("media.profile.statAttendance")}
            value={stats.attendanceRate !== null ? `${stats.attendanceRate}%` : "—"}
            hint={t("media.profile.statAttendanceHint")}
            icon={<CalendarCheck className="h-4 w-4" aria-hidden />}
            tone={stats.attendanceRate === null ? "brand" : stats.attendanceRate >= 80 ? "success" : stats.attendanceRate >= 60 ? "warning" : "danger"}
          />
          <StatCard
            label={t("media.profile.statSessions")}
            value={String(stats.seasonSessions)}
            hint={t("media.profile.statSessionsHint")}
            icon={<Gauge className="h-4 w-4" aria-hidden />}
          />
          <StatCard
            label={t("media.profile.statEvaluation")}
            value={
              stats.evaluation && (stats.evaluation.score !== null || stats.evaluation.emoji)
                ? [stats.evaluation.emoji, stats.evaluation.score !== null ? String(Math.round(stats.evaluation.score)) : null].filter(Boolean).join(" ")
                : "—"
            }
            hint={stats.evaluation?.score !== null && stats.evaluation?.score !== undefined ? t("media.profile.statEvaluationHint") : t("media.profile.statEvaluationNone")}
            icon={<Star className="h-4 w-4" aria-hidden />}
            accent
          />
          {showCredits && (
            <StatCard
              label={t("media.profile.statCredits")}
              value={stats.credits !== null ? String(stats.credits) : "—"}
              hint={t("media.profile.statCreditsHint")}
              icon={<CircleDollarSign className="h-4 w-4" aria-hidden />}
            />
          )}
        </div>
      )}
    </div>
  );
}
