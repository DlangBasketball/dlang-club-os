import { describe, expect, it } from "vitest";
import { announcementEmailRecipients } from "@/lib/notifications/announcement-recipients";

const people = [
  { id: "a", email: "a@example.test" },
  { id: "b", email: "b@example.test" },
  { id: "c", email: null },
  { id: "d", email: "d@example.test" },
  { id: "e", email: "e@example.test" },
];
const memberships = [
  { profile_id: "a", receives_emails: true },
  { profile_id: "b", receives_emails: true },
  { profile_id: "c", receives_emails: true },
  { profile_id: "d", receives_emails: false },
  { profile_id: "e" },
];

describe("announcementEmailRecipients", () => {
  it("honours the announcements e-mail opt-out, receives_emails and missing addresses", () => {
    const r = announcementEmailRecipients({
      sendEmail: true,
      people,
      memberships,
      prefs: [
        { profile_id: "b", channels: { announcements: { in_app: true, email: false } } },
        { profile_id: "a", channels: { payments: { email: false } } },
      ],
    });
    expect([...r].sort()).toEqual(["a", "e"]);
  });

  it("sends no e-mail when the admin did not ask for it", () => {
    expect(announcementEmailRecipients({ sendEmail: false, people, memberships, prefs: [] }).size).toBe(0);
  });

  it("a guardian with one family link that receives e-mails still gets it", () => {
    const r = announcementEmailRecipients({
      sendEmail: true,
      people: [{ id: "d", email: "d@example.test" }],
      memberships: [{ profile_id: "d", receives_emails: false }, { profile_id: "d", receives_emails: true }],
      prefs: [],
    });
    expect(r.has("d")).toBe(true);
  });

  it("ignores quiet hours (a broadcast is not re-sent later)", () => {
    const r = announcementEmailRecipients({
      sendEmail: true,
      people: [{ id: "a", email: "a@example.test" }],
      memberships: [{ profile_id: "a" }],
      prefs: [{ profile_id: "a", channels: {} }],
      now: new Date("2026-12-20T02:00:00Z"),
    });
    expect(r.has("a")).toBe(true);
  });
});
