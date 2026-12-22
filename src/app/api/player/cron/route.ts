import { NextResponse } from "next/server";
import { timingSafeEqual } from "node:crypto";
import { runPlayerPortalJobs } from "@/lib/player/jobs";

export const runtime = "nodejs";
export const dynamic = "force-dynamic";

function authorized(req: Request): boolean {
  const secret = process.env.CRON_SECRET;
  if (!secret) return false;
  const a = Buffer.from(req.headers.get("authorization") ?? "");
  const b = Buffer.from(`Bearer ${secret}`);
  return a.length === b.length && timingSafeEqual(a, b);
}

/** Player portal daily job: expiry, legacy confirmation, guardian notices, minors' message retention. */
export async function GET(req: Request) {
  if (!authorized(req)) return NextResponse.json({ error: "Unauthorized" }, { status: 401 });
  const result = await runPlayerPortalJobs();
  return NextResponse.json({ ok: true, ...result });
}
