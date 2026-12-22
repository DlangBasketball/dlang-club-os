import { NextResponse } from "next/server";
import type Stripe from "stripe";
import { createAdminClient } from "@/lib/supabase/admin";
import { applyBillingEvent, billingWebhookSecret, getBillingStripe } from "@/lib/platform/billing";
import { asPlatform } from "@/lib/platform/types";

export const runtime = "nodejs";
export const dynamic = "force-dynamic";

/** A claim older than this is from a crashed delivery and may be taken over. */
const CLAIM_LEASE_MS = 5 * 60 * 1000;

/**
 * Stripe BILLING webhook (SaaS subscriptions — tenants paying for the
 * product). Separate endpoint + secret from /api/stripe/webhook, which handles
 * families paying their club.
 *
 * 1. Verifies the Stripe signature against the RAW body.
 * 2. Idempotency: every event id is claimed atomically in
 *    public.billing_events (insert ... on conflict do nothing returning); only
 *    the claiming delivery applies it. An event already processed is
 *    acknowledged without re-applying it. A failed event releases its claim
 *    and is answered 500 so Stripe retries it.
 * 3. Applies subscription state via the service role (RLS-bypassing, server
 *    only) — never from client input.
 */
export async function POST(req: Request) {
  const stripe = getBillingStripe();
  const secret = billingWebhookSecret();
  if (!stripe || !secret) {
    return NextResponse.json({ error: "Billing not configured" }, { status: 503 });
  }

  const sig = req.headers.get("stripe-signature");
  if (!sig) return NextResponse.json({ error: "Missing signature" }, { status: 400 });

  const raw = await req.text();
  let event: Stripe.Event;
  try {
    event = stripe.webhooks.constructEvent(raw, sig, secret);
  } catch {
    return NextResponse.json({ error: "Invalid signature" }, { status: 400 });
  }

  const db = asPlatform(createAdminClient());

  // ---- Idempotency ledger: claim the event atomically (SF6) --------------
  // INSERT ... ON CONFLICT DO NOTHING RETURNING: only the delivery that
  // inserted the row applies it. A known, unprocessed event (an earlier
  // attempt failed) is re-claimed with a conditional UPDATE that only one
  // delivery can win: the claim must be released (failure) or stale (crash).
  const obj = event.data.object as { id?: string; object?: string };
  const now = new Date().toISOString();
  const { data: inserted, error: insErr } = await db
    .from("billing_events")
    .upsert(
      {
        id: event.id,
        type: event.type,
        // Minimal payload only (no customer PII): enough to trace in Stripe.
        payload: { object: obj.object ?? null, object_id: obj.id ?? null, livemode: event.livemode },
        attempts: 1,
        claimed_at: now,
      },
      { onConflict: "id", ignoreDuplicates: true },
    )
    .select("id");
  if (insErr) {
    console.error("[billing] ledger insert failed:", insErr.message);
    return NextResponse.json({ error: "Ledger unavailable" }, { status: 500 });
  }
  if (!inserted || inserted.length === 0) {
    const { data: prior } = await db
      .from("billing_events")
      .select("processed_at, attempts, claimed_at")
      .eq("id", event.id)
      .maybeSingle();
    if (!prior) return NextResponse.json({ error: "Ledger unavailable" }, { status: 500 });
    if (prior.processed_at) {
      return NextResponse.json({ received: true, duplicate: true });
    }
    const attempts = prior.attempts ?? 1;
    const reclaim = () =>
      db.from("billing_events").update({ attempts: attempts + 1, claimed_at: now, error: null }).eq("id", event.id).is("processed_at", null).eq("attempts", attempts);
    let { data: won } = await reclaim().is("claimed_at", null).select("id");
    if (!won || won.length === 0) {
      ({ data: won } = await reclaim().lt("claimed_at", new Date(Date.now() - CLAIM_LEASE_MS).toISOString()).select("id"));
    }
    if (!won || won.length === 0) {
      // Another delivery holds the claim: Stripe retries later.
      return NextResponse.json({ error: "In progress" }, { status: 409 });
    }
  }

  // ---- Apply --------------------------------------------------------------
  try {
    const result = await applyBillingEvent(stripe, event);
    await db
      .from("billing_events")
      .update({ processed_at: new Date().toISOString(), org_id: result.orgId, error: result.note ?? null })
      .eq("id", event.id);
    return NextResponse.json({ received: true });
  } catch (err) {
    const message = err instanceof Error ? err.message : String(err);
    console.error(`[billing] ${event.type} ${event.id} failed:`, message);
    // Release the claim so Stripe's retry can apply it.
    await db.from("billing_events").update({ error: message.slice(0, 1000), claimed_at: null }).eq("id", event.id);
    return NextResponse.json({ error: "Processing failed" }, { status: 500 });
  }
}
