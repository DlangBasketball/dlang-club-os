import { beforeEach, describe, expect, it, vi } from "vitest";

/**
 * PERF-13: club-admin waitlist loaders use grouped counts (one RPC) instead of
 * one count query per list, and every service-role read is filtered by org_id.
 */
type Call = { table: string; ops: [string, unknown[]][] };
const calls: Call[] = [];
const rpcCalls: { fn: string; args: Record<string, unknown> }[] = [];
let rows: Record<string, unknown[]> = {};
let rpcData: unknown[] = [];

function chain(table: string) {
  const call: Call = { table, ops: [] };
  calls.push(call);
  const target = {
    then(resolve: (v: unknown) => unknown) {
      return Promise.resolve({ data: rows[table] ?? [], error: null, count: null }).then(resolve);
    },
  };
  const proxy: unknown = new Proxy(target, {
    get(t, prop: string) {
      if (prop === "then") return t.then;
      return (...args: unknown[]) => {
        call.ops.push([prop, args]);
        return proxy;
      };
    },
  });
  return proxy;
}

const fakeClient = {
  from: (table: string) => chain(table),
  rpc: async (fn: string, args: Record<string, unknown>) => {
    rpcCalls.push({ fn, args });
    return { data: rpcData, error: null };
  },
};

vi.mock("@/lib/club-admin/db", () => ({
  caAdminDb: () => fakeClient,
  caDb: async () => fakeClient,
}));

const ORG = "00000000-0000-0000-0000-000000000001";

beforeEach(() => {
  calls.length = 0;
  rpcCalls.length = 0;
  rows = {};
  rpcData = [];
});

const hasOrgFilter = (c: Call) => c.ops.some(([op, a]) => op === "eq" && a[0] === "org_id" && a[1] === ORG);

describe("waitlistTargets", () => {
  it("uses one grouped count for any number of programmes and camp weeks, all reads org-scoped", async () => {
    const { waitlistTargets } = await import("@/lib/club-admin/data");
    const progs = Array.from({ length: 12 }, (_, i) => ({ id: `p${i}`, name: `Prog ${i}`, capacity: 2, ends_on: null }));
    const eds = Array.from({ length: 9 }, (_, i) => ({ id: `e${i}`, program_id: "camp1", name: null, starts_on: "2027-07-01", ends_on: "2027-07-05", capacity: 3 }));
    rows = { programs: progs, camp_editions: eds };
    rpcData = [
      { kind: "program", target_id: "p0", taken: 2 },
      { kind: "camp_edition", target_id: "e1", taken: "3" },
    ];
    // Second programs() read (camp programme names) returns the same rows; give it camp1.
    rows.programs = [...progs, { id: "camp1", name: "Camp" }];
    const res = await waitlistTargets(ORG, "2026-12-20");

    expect(rpcCalls).toHaveLength(1);
    expect(rpcCalls[0].fn).toBe("ca_capacity_taken");
    expect(rpcCalls[0].args.p_org).toBe(ORG);
    expect(calls.filter((c) => c.table === "registrations")).toHaveLength(0);
    for (const c of calls) expect(hasOrgFilter(c), `${c.table} read must filter org_id`).toBe(true);
    // 2 list reads + 3 detail reads, independent of the number of lists.
    expect(calls.length).toBe(5);

    const p0 = res.targets.find((t) => t.id === "p0");
    const p1 = res.targets.find((t) => t.id === "p1");
    const e1 = res.targets.find((t) => t.id === "e1");
    expect(p0?.full).toBe(true);
    expect(p1?.full).toBe(false);
    expect(e1?.full).toBe(true);
  });
});

describe("capacityTaken", () => {
  it("skips the database when there is nothing to count", async () => {
    const { capacityTaken } = await import("@/lib/club-admin/data");
    const r = await capacityTaken(ORG, [], []);
    expect(rpcCalls).toHaveLength(0);
    expect(r.program.size + r.camp_edition.size).toBe(0);
  });

  it("dedupes ids and maps counts by kind", async () => {
    const { capacityTaken } = await import("@/lib/club-admin/data");
    rpcData = [{ kind: "program", target_id: "a", taken: "4" }, { kind: "bogus", target_id: "x", taken: 1 }];
    const r = await capacityTaken(ORG, ["a", "a", "b"], ["e"]);
    expect(rpcCalls[0].args).toEqual({ p_org: ORG, p_programs: ["a", "b"], p_editions: ["e"] });
    expect(r.program.get("a")).toBe(4);
    expect(r.program.has("x")).toBe(false);
  });
});

describe("parentWaitlist", () => {
  it("computes the place in line from one org-scoped query", async () => {
    const { parentWaitlist } = await import("@/lib/club-admin/data");
    rows = {
      waitlist_entries: [
        { id: "w1", target_key: "k1", status: "waiting", position: 3, athlete_id: "a1", target_kind: "program", program_id: "p", camp_edition_id: null, service_id: null, slot_start: null },
        { id: "w2", target_key: "k2", status: "waiting", position: 1, athlete_id: "a1", target_kind: "program", program_id: "p", camp_edition_id: null, service_id: null, slot_start: null },
      ],
    };
    // The queue read returns positions for both keys (same mock table).
    const queue = [
      { target_key: "k1", position: 1 },
      { target_key: "k1", position: 2 },
      { target_key: "k1", position: 3 },
      { target_key: "k2", position: 1 },
    ];
    const orig = rows.waitlist_entries;
    let n = 0;
    Object.defineProperty(rows, "waitlist_entries", { get: () => (n++ === 0 ? orig : queue) });
    const out = await parentWaitlist(ORG);
    const wl = calls.filter((c) => c.table === "waitlist_entries");
    expect(wl).toHaveLength(2);
    for (const c of wl) expect(hasOrgFilter(c)).toBe(true);
    expect(out.find((r) => r.id === "w1")?.place).toBe(3);
    expect(out.find((r) => r.id === "w2")?.place).toBe(1);
  });
});
