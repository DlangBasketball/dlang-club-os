import "server-only";

/**
 * Centralised environment-variable access with validation.
 * Secrets (service role key, Stripe/Resend keys) are read ONLY here, ONLY on
 * the server. NEXT_PUBLIC_* values are the only ones that may reach the client.
 */
function required(name: string): string {
  const v = process.env[name];
  if (!v || v.trim() === "") {
    throw new Error(`Missing required environment variable: ${name}`);
  }
  return v;
}
function optional(name: string): string | undefined {
  const v = process.env[name];
  return v && v.trim() !== "" ? v : undefined;
}

export const env = {
  // Public (safe to expose to the browser)
  supabaseUrl: () => required("NEXT_PUBLIC_SUPABASE_URL"),
  supabaseAnonKey: () => required("NEXT_PUBLIC_SUPABASE_ANON_KEY"),
  siteUrl: () => optional("NEXT_PUBLIC_SITE_URL") ?? "http://localhost:3000",
  /**
   * Social sign-in buttons on /login (N10). "true" only shows the button: the
   * provider must also be enabled in Supabase Auth (docs/audit/2026-12-20/fixes/WAVE2-auth.md).
   */
  authGoogle: () => optional("NEXT_PUBLIC_AUTH_GOOGLE")?.trim().toLowerCase() === "true",
  authApple: () => optional("NEXT_PUBLIC_AUTH_APPLE")?.trim().toLowerCase() === "true",
  // Server-only secrets
  serviceRoleKey: () => required("SUPABASE_SERVICE_ROLE_KEY"),
  resendApiKey: () => optional("RESEND_API_KEY"),
  stripeSecretKey: () => optional("STRIPE_SECRET_KEY"),
  stripeWebhookSecret: () => optional("STRIPE_WEBHOOK_SECRET"),
  anthropicApiKey: () => optional("ANTHROPIC_API_KEY"),
  // Model identifier is configuration, never hard-coded (set ANTHROPIC_MODEL).
  anthropicModel: () => optional("ANTHROPIC_MODEL"),
  // Payments policy switches (pure readers in src/lib/payments/connect-policy.ts
  // and src/lib/plans/autopay-gate.ts). Defaults: Connect required, autopay off.
  stripeConnectRequired: () => optional("STRIPE_CONNECT_REQUIRED")?.trim().toLowerCase() !== "false",
  autopayEnabled: () => optional("AUTOPAY_ENABLED")?.trim().toLowerCase() === "true",
  /**
   * Key for the client-IP HMAC of the public forms and for signing form
   * timestamps. Required in production: when it is missing there, this returns
   * undefined, no IP hash is stored (fail closed) and the demo form refuses.
   * Outside production CRON_SECRET may stand in, for local development only.
   * Never the service-role key, never a constant.
   */
  contactFormSecret: (): string | undefined => {
    const own = optional("CONTACT_FORM_SECRET");
    if (own) return own;
    if (process.env.NODE_ENV === "production") return undefined;
    return optional("CRON_SECRET");
  },
  /**
   * SaaS billing on the PLATFORM's own Stripe account (clubs paying for the
   * software). Off by default; separate from the clubs' Connect keys above.
   * Readers: src/lib/platform/billing-config.ts.
   */
  platformBillingEnabled: () => optional("PLATFORM_BILLING_ENABLED")?.trim().toLowerCase() === "true",
  platformStripeSecretKey: () => optional("PLATFORM_STRIPE_SECRET_KEY") ?? optional("STRIPE_BILLING_SECRET_KEY"),
  platformStripeWebhookSecret: () => optional("PLATFORM_STRIPE_WEBHOOK_SECRET") ?? optional("STRIPE_BILLING_WEBHOOK_SECRET"),
  /** Where new "Book a demo" requests are announced; unset = no email. */
  platformSalesEmail: (): string | undefined => {
    const v = optional("PLATFORM_SALES_EMAIL")?.trim();
    return v && /^[^@\s]+@[^@\s]+\.[^@\s]+$/.test(v) ? v : undefined;
  },
};

/** Fail fast at boot if critical secrets are absent or obviously misplaced. */
export function assertServerEnv(): void {
  required("NEXT_PUBLIC_SUPABASE_URL");
  required("NEXT_PUBLIC_SUPABASE_ANON_KEY");
  required("SUPABASE_SERVICE_ROLE_KEY");
  // Guard against the classic footgun: a secret leaking through a public var.
  for (const [k, v] of Object.entries(process.env)) {
    if (k.startsWith("NEXT_PUBLIC_") && typeof v === "string" && /service_role|sk_live|sk_test|re_[A-Za-z0-9]/.test(v)) {
      throw new Error(`Public env var ${k} appears to contain a secret — never expose secrets via NEXT_PUBLIC_*`);
    }
  }
}
