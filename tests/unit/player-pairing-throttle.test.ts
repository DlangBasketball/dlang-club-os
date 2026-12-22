import { beforeEach, describe, expect, it, vi } from "vitest";

// Player pairing: per-IP / per-device throttle on top of the database device
// lock (security review of the player portal, note "per-IP limit").
const state = { ip: "198.51.100.7" };
vi.mock("server-only", () => ({}));
vi.mock("next/headers", () => ({ headers: async () => new Headers({ "x-real-ip": state.ip }) }));

import { allowAuthAttempt, resetAuthThrottle } from "@/lib/auth/throttle";

describe("pairing throttle", () => {
  beforeEach(() => {
    resetAuthThrottle();
    state.ip = "198.51.100.7";
  });

  it("caps one device at 10 attempts per window", async () => {
    const dev = "a".repeat(64);
    for (let i = 0; i < 10; i++) expect(await allowAuthAttempt("pairing", dev)).toBe(true);
    expect(await allowAuthAttempt("pairing", dev)).toBe(false);
  });

  it("caps one IP that rotates device keys at 40 attempts", async () => {
    let allowed = 0;
    for (let i = 0; i < 60; i++) {
      if (await allowAuthAttempt("pairing", `dev-${i}`)) allowed++;
    }
    expect(allowed).toBe(40);
  });

  it("does not share buckets with other kinds or other IPs", async () => {
    for (let i = 0; i < 40; i++) await allowAuthAttempt("pairing", `dev-${i}`);
    expect(await allowAuthAttempt("invite", "someone@example.test")).toBe(true);
    state.ip = "203.0.113.9";
    expect(await allowAuthAttempt("pairing", "dev-other")).toBe(true);
  });
});
