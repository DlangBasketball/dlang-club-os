import "server-only";
import { createClient } from "@/lib/supabase/server";
import { asPlatform } from "./types";
import { getPlatformAdmin } from "./auth";

/**
 * Self-serve signup gate (roadmap N13, migrations 20250420108700 and
 * 20250420109000).
 *
 * THE GATE is the database setting platform_settings.public_signup_enabled:
 * provision_tenant() refuses with SIGNUP_CLOSED while it is off (platform
 * admins excepted), whatever the app shows, so a stale page or a direct RPC
 * call with the public anon key cannot get around it. Platform admins switch it
 * in the console (/platform/leads, audited).
 *
 * The env flag PUBLIC_SIGNUP_ENABLED is UI ONLY: per deployment it decides
 * whether /signup shows the form or "Book a demo" (and lets the server action
 * fail early with a friendly message). Setting it to true opens nothing by
 * itself; leaving it false only hides the form on that deployment.
 *
 * The form is shown when both are on. Default: closed. Any error reads as closed.
 */
export function signupEnvEnabled(value: string | undefined = process.env.PUBLIC_SIGNUP_ENABLED): boolean {
  return (value ?? "").trim().toLowerCase() === "true";
}

export async function isPublicSignupOpen(): Promise<boolean> {
  if (!signupEnvEnabled()) return false;
  try {
    const sb = asPlatform(await createClient());
    const { data, error } = await sb.rpc("public_signup_enabled", {});
    return !error && data === true;
  } catch {
    return false;
  }
}

/** The signup form may be used: signup is open, or the caller is a platform admin. */
export async function canUseSignup(): Promise<boolean> {
  if (await isPublicSignupOpen()) return true;
  try {
    return Boolean(await getPlatformAdmin());
  } catch {
    return false;
  }
}
