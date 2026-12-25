# N22 SaaS billing: offline Playwright pass

No Supabase and no Stripe needed: `mock-supabase.mjs` answers auth, REST and
the `org_entitlements` RPC with synthetic data; the state is switched per step.

```
node tests/e2e-offline/n22-billing/mock-supabase.mjs 54399 &
NEXT_PUBLIC_SUPABASE_URL=http://127.0.0.1:54399 NEXT_PUBLIC_SUPABASE_ANON_KEY=fake \
SUPABASE_SERVICE_ROLE_KEY=fake NEXT_PUBLIC_SITE_URL=http://localhost:3105 \
NEXT_PUBLIC_DEFAULT_ORG_SLUG=zzs-club DEFAULT_ORG_SLUG=zzs-club \
PLATFORM_BILLING_ENABLED=true PLATFORM_STRIPE_SECRET_KEY=sk_test_fake \
PLATFORM_STRIPE_WEBHOOK_SECRET=whsec_fake npx next dev -p 3105 &
OUT_DIR=/tmp node tests/e2e-offline/n22-billing/billing-e2e.cjs
```

Checks: trial banner, past-due banner (grace), read-only banner, suspended
admin screen with exports, no banner when active, coach read-only notice,
billing page reachable while read-only, webhook refuses a bad signature.
Checkout itself is covered by `tests/unit/saas-billing-checkout.test.ts`
(fake Stripe); no Stripe API call is made here.
