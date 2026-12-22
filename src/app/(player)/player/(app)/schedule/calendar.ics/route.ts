import { buildIcs } from "@/lib/calendar/ics";
import { scheduleToCalendarItems } from "@/components/player/ics";
import { getI18n } from "@/lib/i18n/server";
import { playerData } from "../../../_lib/data";
import { zonedDayKey } from "@/lib/staff/hours";
import { activePortalAccount, safe } from "../../../_lib/load";

export const dynamic = "force-dynamic";

const DAY_RE = /^\d{4}-\d{2}-\d{2}$/;
const UUID_RE = /^[0-9a-f-]{36}$/i;
const notFound = () => new Response("Not found", { status: 404, headers: { "Cache-Control": "no-store" } });

/**
 * GET /player/schedule/calendar.ics[?from=YYYY-MM-DD&days=N | ?event=<id>]:
 * "Add to calendar" for the player (one-off download, not a subscription).
 * Session + active portal account required; the data comes from the same
 * player loader as the page (RLS: only events the player sees).
 */
export async function GET(req: Request) {
  const account = await activePortalAccount();
  if (!account) return notFound();
  const url = new URL(req.url);
  const tz = account.timezone || "UTC";
  const today = zonedDayKey(new Date(), tz);
  const event = url.searchParams.get("event");
  const fromParam = url.searchParams.get("from");
  const from = fromParam && DAY_RE.test(fromParam) ? fromParam : today;
  const days = event ? 31 : Math.max(1, Math.min(31, Number.parseInt(url.searchParams.get("days") ?? "7", 10) || 7));
  if (event && !UUID_RE.test(event)) return notFound();
  const read = await safe(() => playerData.getPlayerWeek(event ? today : from, days), "ics");
  if (read.error || !read.data) return new Response("Unavailable", { status: 503, headers: { "Cache-Control": "no-store" } });
  const items = event ? read.data.items.filter((i) => i.eventId === event) : read.data.items;
  if (event && items.length === 0) return notFound();

  const { t } = await getI18n();
  const host = req.headers.get("x-forwarded-host") ?? req.headers.get("host") ?? "localhost";
  const proto = req.headers.get("x-forwarded-proto") ?? "https";
  const body = buildIcs(
    scheduleToCalendarItems(items, (i) => t.dynamic(`familyAttendance.upcoming.types.${i.type}`, undefined, i.type)),
    { calendarName: t("playerPortal.schedule.calendarName"), domain: host.replace(/:\d+$/, ""), baseUrl: `${proto}://${host}` },
  );
  return new Response(body, {
    status: 200,
    headers: {
      "Content-Type": "text/calendar; charset=utf-8",
      "Content-Disposition": `attachment; filename="${event ? "event" : "schedule"}.ics"`,
      "Cache-Control": "private, no-store",
      "X-Robots-Tag": "noindex",
    },
  });
}
