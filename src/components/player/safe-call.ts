import type { PlayerResult } from "@/lib/player/contract";

/**
 * Run a server action from a client component; a network failure or a
 * thrown error becomes { ok: false, error: "" } so the caller shows its
 * generic, translated message instead of an unhandled rejection.
 */
export async function safeCall<T>(fn: () => Promise<PlayerResult<T>>): Promise<PlayerResult<T>> {
  try {
    return await fn();
  } catch {
    return { ok: false, code: "UNKNOWN", error: "" };
  }
}
