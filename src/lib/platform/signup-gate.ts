import "server-only";
import { createClient } from "@/lib/supabase/server";
import { asPlatform } from "./types";
import { getPlatformAdmin } from "./auth";

/**
 * Self-serve signup gate (roadmap N13, migration 20250420108700). Signup is
 * open only when BOTH switches are on:
 *   - env PUBLIC_SIGNUP_ENABLED=true (per deployment: on for staging / demo)
 *   - platform_settings.public_signup_enabled (database; provision_tenant()
 *     enforces it, so a stale page or a direct RPC call cannot get around it)
 * Default: closed. Any error reads as closed.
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
