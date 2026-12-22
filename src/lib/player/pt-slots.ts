import { generateSlots } from "@/lib/training/slots";
import type { PlayerPtAvailability, PlayerTrainingSlot } from "./contract";

/**
 * Private 1-on-1 (founder decision 2026-12-22, QA B): the bookable start
 * times of one individual service from the coaches' declared availability,
 * with the same slot generator as the parent booking flow
 * (src/lib/training/slots.ts). Times only: no other player is ever named.
 * The request itself is re-checked in SQL (bk_family_evaluate / bk_evaluate:
 * availability, capacity, lead time, blackouts, venue hours).
 */
export function ptSlotsFromAvailability(av: PlayerPtAvailability, now: Date, limit = 40): PlayerTrainingSlot[] {
  if (!av.service.id || av.coaches.length === 0) return [];
  const names = new Map(av.coaches.map((c) => [c.id, c.name]));
  const slots = generateSlots({
    timeZone: av.timezone,
    fromDate: av.fromDate,
    days: av.days,
    service: { id: av.service.id, durationMin: av.service.durationMin, maxParticipants: Math.max(1, av.service.maxParticipants), minParticipants: 1, venueId: av.service.venueId },
    coachIds: av.coaches.map((c) => c.id),
    templates: av.templates.map((x) => ({ ...x })),
    windows: av.windows.map((w) => ({ ...w })),
    blackouts: av.blackouts.map((b) => ({ ...b })),
    busy: av.busy.map((b) => ({ ...b })),
    venueHours: av.venueHours,
    stepMin: av.slotStepMin,
    now,
    leadMinutes: av.leadHours * 60,
  });
  return slots
    .filter((s) => s.spotsLeft > 0)
    .sort((a, b) => Date.parse(a.start) - Date.parse(b.start) || a.coachId.localeCompare(b.coachId))
    .slice(0, Math.max(0, limit))
    .map((s) => ({
      serviceId: av.service.id,
      serviceName: av.service.name,
      kind: "private",
      coachId: s.coachId,
      coachName: names.get(s.coachId) ?? null,
      sessionId: null,
      startsAt: s.start,
      endsAt: s.end,
      placesLeft: s.spotsLeft,
      location: null,
    }));
}
