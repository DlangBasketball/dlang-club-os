import { parseChannels, resolveDelivery } from "@/lib/messaging/preferences";

/**
 * Who of the club's guardians gets the announcement e-mail (pure, testable).
 *
 * E-mail goes out only when all of these hold:
 *   - the admin chose to send e-mail with the broadcast,
 *   - the person has an e-mail address,
 *   - their notification preferences allow e-mail for "announcements"
 *     (notification_preferences.channels; default on),
 *   - at least one of their family links in this club receives e-mails
 *     (family_members.receives_emails, default true).
 * Quiet hours are not applied: a broadcast is sent once, so a quiet-hour
 * suppression would drop the e-mail instead of delaying it.
 * The in-app notification is always recorded (it is the club's record).
 */
export type AnnouncementPerson = { id: string; email: string | null };
export type AnnouncementMembership = { profile_id: string; receives_emails?: boolean | null };
export type AnnouncementPref = { profile_id: string; channels: unknown };

export function announcementEmailRecipients(opts: {
  sendEmail: boolean;
  people: AnnouncementPerson[];
  memberships: AnnouncementMembership[];
  prefs: AnnouncementPref[];
  now?: Date;
}): Set<string> {
  const out = new Set<string>();
  if (!opts.sendEmail) return out;
  const receives = new Set<string>();
  for (const m of opts.memberships) if (m.receives_emails !== false) receives.add(m.profile_id);
  const prefBy = new Map(opts.prefs.map((p) => [p.profile_id, parseChannels(p.channels)]));
  const now = opts.now ?? new Date();
  for (const p of opts.people) {
    if (!p.email || !receives.has(p.id)) continue;
    const d = resolveDelivery({ category: "announcements", prefs: prefBy.get(p.id) ?? null, hasEmail: true, now, timeZone: "UTC" });
    if (d.email) out.add(p.id);
  }
  return out;
}
