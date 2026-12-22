import { NextResponse } from "next/server";
import { timingSafeEqual } from "node:crypto";
import { createAdminClient } from "@/lib/supabase/admin";
import { runDemoReset } from "@/lib/demo/reset";

export const runtime = "nodejs";
export const dynamic = "force-dynamic";
export const maxDuration = 120;

function authorized(req: Request): boolean {
  const secret = process.env.CRON_SECRET;
  if (!secret) return false;
  const a = Buffer.from(req.headers.get("authorization") ?? "");
  const b = Buffer.from(`Bearer ${secret}`);
  return a.length === b.length && timingSafeEqual(a, b);
}

/**
 * GET /api/platform/cron/demo-reset — nightly reset of the demo sandbox clubs
 * (N21). Vercel Cron, `Authorization: Bearer $CRON_SECRET`, about 03:30
 * Europe/Zurich. Runs as the service role; only orgs with is_demo = true and
 * an id in the reserved demo range are touched, one transaction per org
 * (src/lib/demo/reset.ts). Returns org ids and error codes only.
 */
export async function GET(req: Request) {
  if (!authorized(req)) return NextResponse.json({ error: "Unauthorized" }, { status: 401 });
  const db = createAdminClient() as unknown as Parameters<typeof runDemoReset>[0];
  const summary = await runDemoReset(db);
  for (const o of summary.orgs) if (!o.ok) console.error("[demo-reset] failed:", o.orgId, o.error);
  if (!summary.installed) console.warn("[demo-reset] demo_reset_org is not installed on this project (scripts/demo/seed-demo-clubs.sql)");
  return NextResponse.json(summary, { status: summary.ok ? 200 : 500 });
}
