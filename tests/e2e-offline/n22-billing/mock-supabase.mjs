// Minimal Supabase stand-in for the N22 Playwright pass (synthetic data only).
// Auth: any bearer token is the synthetic admin. REST: one fixture row per
// table, filters ignored. RPC org_entitlements answers the state set through
// POST /__state {kind}. Everything else: empty.
import http from "node:http";

const PORT = Number(process.argv[2] ?? 54399);
const ORG = "5a5a5a5a-0000-4000-8000-00000000c0de";
const UID = "5a5a5a5a-0000-4000-8000-00000000ad01";
const DAY = 86_400_000;
const iso = (ms) => new Date(ms).toISOString();

let kind = "trial";
function ent() {
  const now = Date.now();
  const base = { org_id: ORG, plan_code: "club", billing_source: "stripe", trial_ends_at: null, trial_days_left: null, past_due_since: null, grace_ends_at: null, suspends_at: null, enforced: true, live: true };
  switch (kind) {
    case "trial": return { ...base, status: "trialing", trial_ends_at: iso(now + 9.5 * DAY), trial_days_left: 10, access: "full", reason: "trial", can_write: true };
    case "past_due": return { ...base, status: "past_due", past_due_since: iso(now - 3 * DAY), grace_ends_at: iso(now + 11 * DAY), suspends_at: iso(now + 57 * DAY), access: "grace", reason: "past_due", can_write: true };
    case "read_only": return { ...base, status: "past_due", past_due_since: iso(now - 20 * DAY), grace_ends_at: iso(now - 6 * DAY), suspends_at: iso(now + 40 * DAY), access: "read_only", reason: "past_due", can_write: false };
    case "suspended": return { ...base, status: "unpaid", past_due_since: iso(now - 61 * DAY), grace_ends_at: iso(now - 47 * DAY), suspends_at: iso(now - DAY), access: "suspended", reason: "past_due", can_write: false };
    case "active": default: return { ...base, status: "active", access: "full", reason: "active", can_write: true };
  }
}

const user = { id: UID, aud: "authenticated", role: "authenticated", email: "admin@zzs-club.test", app_metadata: { provider: "email" }, user_metadata: {}, created_at: iso(0) };
const org = {
  id: ORG, slug: "zzs-club", name: "ZZS Synthetic Club", country: "CH", currency: "CHF", default_locale: "en", supported_locales: ["en"],
  timezone: "Europe/Zurich", status: "active", branding: {}, terminology: {}, sport: "basketball", custom_domain: null, suspended_at: null,
  data_region: "eu", app_name: null,
};
const tables = () => ({
  profiles: [{ id: UID, org_id: ORG, full_name: "Synthetic Admin", email: user.email, onboarding_completed_at: iso(0), locale: "en", active_mode: "admin" }],
  staff_roles: [{ role: "admin", org_id: ORG, profile_id: UID }],
  organizations: [org],
  app_settings: [{ org_id: ORG, currency: "CHF", default_locale: "en", enabled_locales: ["en"], timezone: "Europe/Zurich", settings: {}, payment_methods: [] }],
  subscriptions: [{ org_id: ORG, plan_code: "club", status: ent().status, currency: "CHF", billing_interval: "month", billing_source: "stripe", trial_ends_at: ent().trial_ends_at, current_period_end: null, feature_overrides: {}, limit_overrides: {}, stripe_customer_id: null, stripe_subscription_id: null, custom_amount: null, onboarding_fee_waived: false, onboarding_fee_paid_at: null }],
  plans: [{ code: "club", name: "Club", tagline: "", sort_order: 20, is_public: true, is_active: true, is_custom: false, trial_days: 14, max_athletes: 180, max_staff: 20, features: {} }],
  plan_prices: [{ plan_code: "club", currency: "CHF", billing_interval: "month", amount: 490, onboarding_fee: 1500, stripe_price_id: null }],
});
const rpc = {
  org_entitlements: () => [ent()],
  active_mode_state: () => ({ mode: "admin", available: ["admin"] }),
  is_player: () => false,
};

http.createServer((req, res) => {
  const url = new URL(req.url, "http://x");
  let body = "";
  req.on("data", (c) => (body += c));
  req.on("end", () => {
    const send = (status, data, headers = {}) => {
      res.writeHead(status, { "content-type": "application/json", ...headers });
      res.end(data === undefined ? "" : JSON.stringify(data));
    };
    if (url.pathname === "/__state") {
      try { kind = JSON.parse(body || "{}").kind ?? kind; } catch {}
      return send(200, { kind });
    }
    if (url.pathname === "/auth/v1/user") return send(200, user);
    if (url.pathname.startsWith("/auth/v1/")) return send(200, {});
    const m = url.pathname.match(/^\/rest\/v1\/(rpc\/)?([a-z0-9_]+)/);
    if (!m) return send(404, { message: "not found" });
    const wantsObject = (req.headers.accept ?? "").includes("vnd.pgrst.object");
    let rows;
    if (m[1]) {
      const fn = rpc[m[2]];
      const out = fn ? fn() : null;
      return send(200, out);
    }
    rows = req.method === "GET" || req.method === "HEAD" ? (tables()[m[2]] ?? []) : [];
    const headers = { "content-range": `0-${Math.max(rows.length - 1, 0)}/${rows.length}` };
    if (req.method === "HEAD") return send(200, undefined, headers);
    if (wantsObject) return rows.length ? send(200, rows[0], headers) : send(406, { code: "PGRST116", message: "no rows" });
    return send(200, rows, headers);
  });
}).listen(PORT, "127.0.0.1", () => console.log(`mock supabase on ${PORT}`));
