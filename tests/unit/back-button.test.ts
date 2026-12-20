import { describe, expect, it, vi } from "vitest";

vi.mock("@/lib/i18n/client", () => ({ useT: () => (k: string) => k }));
vi.mock("next/navigation", () => ({ usePathname: () => "/", useRouter: () => ({ back() {}, push() {} }) }));

import { backTarget } from "@/components/layout/back-button";

describe("backTarget", () => {
  it("hides the button on each area's home", () => {
    for (const p of ["/admin/dashboard", "/coach", "/parent/home", "/player/home", "/admin", "/parent", "/"]) {
      expect(backTarget(p)).toBeNull();
    }
  });
  it("goes up one level on deep pages", () => {
    expect(backTarget("/admin/teams/abc/edit")).toBe("/admin/teams/abc");
    expect(backTarget("/coach/team/events/new")).toBe("/coach/team/events");
    expect(backTarget("/parent/children/xyz")).toBe("/parent/children");
  });
  it("goes to the area home from a top-level section", () => {
    expect(backTarget("/admin/memberships")).toBe("/admin/dashboard");
    expect(backTarget("/coach/team")).toBe("/coach");
    expect(backTarget("/parent/schedule")).toBe("/parent/home");
    expect(backTarget("/player/schedule")).toBe("/player/home");
  });
});
