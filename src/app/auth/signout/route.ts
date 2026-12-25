import { NextResponse } from "next/server";
import { createClient } from "@/lib/supabase/server";
import { isSafeNextPath } from "@/lib/auth/safe-next";

export async function POST(request: Request) {
  const supabase = await createClient();
  await supabase.auth.signOut();
  // Optional same-origin page to come back to after signing in again
  // (e.g. an invite opened while signed in with another account).
  let next: string | null = null;
  try {
    const v = (await request.formData()).get("next");
    next = typeof v === "string" && isSafeNextPath(v) ? v : null;
  } catch {
    next = null;
  }
  const url = new URL("/login", request.url);
  if (next) url.searchParams.set("redirect", next);
  return NextResponse.redirect(url, { status: 303 });
}
