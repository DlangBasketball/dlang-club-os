import { NextResponse } from "next/server";
import { z } from "zod";
import { saveAttendance } from "@/lib/actions/team-attendance";
import { MARK_STATUSES, uuidSchema } from "@/lib/attendance/types";
import { getSessionUser } from "@/lib/auth/get-user";
import { sameOrigin } from "@/lib/platform/route-helpers";

/*
 * Offline attendance queue -> server (roadmap N20). Called by the coach app
 * and by the service worker (Background Sync) with the session cookie. Same
 * checks as the sheet's own save (saveAttendance -> attendance_save: tenant
 * from the session, coach access, request-id replay, per-mark key, last
 * writer wins). The queue record belongs to one user: a record of another
 * user is never sent under this session (409, kept on the device).
 */
export const dynamic = "force-dynamic";

const bodySchema = z.object({
  userId: uuidSchema,
  eventId: uuidSchema,
  batch: z.object({
    requestId: uuidSchema,
    expectedVersion: z.number().int().min(1),
    ackReported: z.boolean(),
    marks: z.array(z.object({
      athleteId: uuidSchema,
      status: z.enum(MARK_STATUSES),
      baseRev: z.number().int().min(0),
      key: uuidSchema.optional(),
      at: z.number().int().positive().optional(),
    })).min(1).max(200),
  }),
});

const json = (body: unknown, status = 200) =>
  NextResponse.json(body, { status, headers: { "Cache-Control": "no-store" } });

export async function POST(req: Request) {
  if (!sameOrigin(req)) return json({ ok: false, code: "FORBIDDEN" }, 403);
  const me = await getSessionUser();
  if (!me?.orgId) return json({ ok: false, code: "NOT_SIGNED_IN" }, 401);
  const parsed = bodySchema.safeParse(await req.json().catch(() => null));
  if (!parsed.success) return json({ ok: false, code: "INVALID_INPUT" }, 400);
  const { userId, eventId, batch } = parsed.data;
  if (userId !== me.id) return json({ ok: false, code: "USER_MISMATCH" }, 409);

  const res = await saveAttendance({
    eventId,
    expectedVersion: batch.expectedVersion,
    requestId: batch.requestId,
    ackReported: batch.ackReported,
    marks: batch.marks.map((m) => ({
      athleteId: m.athleteId, status: m.status, baseRev: m.baseRev,
      ...(m.key ? { key: m.key } : {}),
      ...(m.at ? { clientAt: new Date(m.at).toISOString() } : {}),
    })),
  });
  if (!res.ok) return json({ ok: false, code: res.code ?? null, error: res.error });
  return json({ ok: true, data: res.data });
}
