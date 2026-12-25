import "server-only";
import { sportsDb } from "@/lib/sportsops/db";
import { logError } from "@/lib/log";

export type ReplyCounts = { going: number; maybe: number; out: number; noReply: number };

/**
 * Going / maybe / can't make it / no reply for one team event, counted over the
 * team's active roster (coach home hero card). RLS decides what the caller reads;
 * on any error the card simply shows no counts.
 */
export async function getReplyCounts(eventId: string, teamId: string | null): Promise<ReplyCounts | null> {
  if (!teamId) return null;
  try {
    const db = await sportsDb();
    const [{ data: roster, error: e1 }, { data: replies, error: e2 }] = await Promise.all([
      db.from("team_memberships").select("athlete_id").eq("team_id", teamId).eq("status", "active"),
      db.from("event_rsvps").select("athlete_id,status").eq("event_id", eventId),
    ]);
    if (e1 || e2) throw e1 ?? e2;
    const onRoster = new Set((roster ?? []).map((r) => r.athlete_id));
    const c: ReplyCounts = { going: 0, maybe: 0, out: 0, noReply: 0 };
    const answered = new Set<string>();
    for (const r of replies ?? []) {
      if (!onRoster.has(r.athlete_id)) continue;
      answered.add(r.athlete_id);
      if (r.status === "going") c.going++; else if (r.status === "maybe") c.maybe++; else c.out++;
    }
    c.noReply = Array.from(onRoster).filter((a) => !answered.has(a)).length;
    return c;
  } catch (e) {
    logError("sportsops.replyCounts", e);
    return null;
  }
}
