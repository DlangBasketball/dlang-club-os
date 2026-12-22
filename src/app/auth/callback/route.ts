import { NextResponse } from "next/server";
import type { EmailOtpType, Session } from "@supabase/supabase-js";
import { createClient } from "@/lib/supabase/server";
import { getSessionUser, postLoginDestination } from "@/lib/auth/get-user";
import { isSafeNextPath } from "@/lib/auth/safe-next";
import { failedLinkDestination, linkFailureReason } from "@/lib/auth/auth-paths";
import { aalFromAccessToken, mfaGatePath, needsChallenge } from "@/lib/auth/mfa-gate";
import type { FamilyClient } from "@/lib/family/db";
import { revalidatePersonEverywhere } from "@/lib/people/revalidate";

const OTP_TYPES: EmailOtpType[] = ["signup", "invite", "magiclink", "recovery", "email_change", "email"];

/**
 * Single callback for every email auth flow:
 *  - PKCE / magic link / OAuth -> ?code=...        -> exchangeCodeForSession
 *  - OTP / invite / recovery   -> ?token_hash=&type -> verifyOtp
 * Honors an optional ?next=, otherwise routes to the role/onboarding home.
 * An account with a verified MFA factor is asked for its code first (N10).
 */
export async function GET(request: Request) {
  const { searchParams, origin } = new URL(request.url);
  const code = searchParams.get("code");
  const tokenHash = searchParams.get("token_hash");
  const rawType = searchParams.get("type");
  const type = OTP_TYPES.includes(rawType as EmailOtpType) ? (rawType as EmailOtpType) : null;
  const nextParam = searchParams.get("next") ?? searchParams.get("redirect");
  const next = nextParam && isSafeNextPath(nextParam) ? nextParam : null;

  const supabase = await createClient();

  // AUTH-15: an expired, used or invalid link must not end on a blank login
  // page. GoTrue reports failures either as an error from verifyOtp /
  // exchangeCodeForSession or as ?error=... on the redirect itself.
  const gotrueError = searchParams.get("error");
  const gotrueCode = searchParams.get("error_code");
  let linkFailed = Boolean(gotrueError || gotrueCode);
  let verifyError: string | null = null;
  let session: Session | null = null;
  if (!linkFailed && tokenHash && type) {
    const { data, error } = await supabase.auth.verifyOtp({ type, token_hash: tokenHash });
    if (error) {
      linkFailed = true;
      verifyError = `${error.code ?? ""} ${error.message}`;
    } else session = data?.session ?? null;
  } else if (!linkFailed && code) {
    const { data, error } = await supabase.auth.exchangeCodeForSession(code);
    if (error) {
      linkFailed = true;
      verifyError = `${error.code ?? ""} ${error.message}`;
    } else session = data?.session ?? null;
  } else {
    linkFailed = true;
  }
  if (linkFailed) {
    // Someone who is already signed in (e.g. opened the same link twice) just continues.
    const current = await getSessionUser();
    if (!current) {
      const reason = linkFailureReason({
        error: gotrueError,
        code: gotrueCode,
        description: searchParams.get("error_description"),
        verifyError,
      });
      // An OAuth round trip (Google / Apple: cancelled, misconfigured) has its own message.
      const dest = searchParams.get("flow") === "oauth" ? "/login?error=oauth" : failedLinkDestination(reason, next);
      return NextResponse.redirect(`${origin}${dest}`);
    }
  }

  // Open invitations to further clubs (guest checkout, second guardian,
  // staff invite) become memberships; the current club does not change.
  try {
    const { data: claimed } = await (supabase as unknown as FamilyClient).rpc("claim_my_invitations");
    // A guardian / staff member joined: family pages, rosters and recipients change in every portal.
    if (claimed) revalidatePersonEverywhere((await getSessionUser())?.orgId ?? null);
  } catch {
    // Signed out or nothing to claim.
  }

  const user = await getSessionUser();
  const dest = next ?? (user ? postLoginDestination(user) : "/login");

  // A fresh AAL1 session of an account with a verified factor: code first.
  if (session && needsChallenge(aalFromAccessToken(session.access_token), (session.user.factors ?? []).some((f) => f.status === "verified"))) {
    return NextResponse.redirect(`${origin}${mfaGatePath("challenge", dest)}`);
  }
  // Staff of a club that requires MFA but without a factor yet: enrol first.
  if (user && (user.mfaGate === "enrol" || user.mfaGate === "challenge")) {
    return NextResponse.redirect(`${origin}${mfaGatePath(user.mfaGate, dest)}`);
  }
  return NextResponse.redirect(`${origin}${dest}`);
}
