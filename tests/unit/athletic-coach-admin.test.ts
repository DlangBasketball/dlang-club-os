import { readFileSync } from "node:fs";
import path from "node:path";
import { describe, expect, it } from "vitest";

// Athletic template on the coach and admin apps (2026-12): both shells carry
// .app-athletic, and the new template classes use theme tokens only.
const read = (p: string) => readFileSync(path.resolve(__dirname, "../..", p), "utf8");
const shell = read("src/components/layout/app-shell.tsx");
const css = read("src/app/globals.css");

function block(selector: string): string {
  const i = css.indexOf(`${selector} {`);
  expect(i, selector).toBeGreaterThan(-1);
  return css.slice(i, css.indexOf("}", i) + 1);
}

describe("athletic template on coach and admin", () => {
  it("adds .app-athletic to the sidebar (admin) and bottom (coach/parent/player) shells", () => {
    expect(shell).toMatch(/className="app-athletic app-athletic-dense min-h-dvh/);
    expect(shell).toMatch(/className="app-athletic mx-auto flex min-h-dvh max-w-2xl/);
    expect(shell).not.toMatch(/navKey === "parent" \|\| navKey === "player"\) && "app-athletic"/);
  });

  it.each([".kpi-tile", ".kpi-tile-value", ".player-tile", ".player-tile-jersey", ".mark-btn", ".save-bar", ".filter-chip"])(
    "%s uses tokens only (no hex literals)",
    (sel) => {
      expect(block(sel)).not.toMatch(/#[0-9a-fA-F]{3,8}\b/);
    },
  );

  it("keeps attendance buttons at least the tap-target size and the save bar above the bottom nav", () => {
    expect(block(".mark-btn")).toMatch(/min-height:\s*max\(var\(--tap-target\)/);
    expect(block(".save-bar")).toMatch(/bottom:\s*calc\(4rem \+ env\(safe-area-inset-bottom/);
  });
});
