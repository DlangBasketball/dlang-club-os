import { headers } from "next/headers";
import { env } from "@/lib/env";

/**
 * Family invite link for a team: club sign-up/sign-in, then the parent team
 * picker with the team preselected (/parent/athletes?team=<id>). Built on the
 * host the staff member is using so custom club domains keep working.
 */
export async function teamInviteUrl(teamId: string, clubSlug: string | null): Promise<string> {
  const h = await headers();
  const host = h.get("x-forwarded-host") ?? h.get("host");
  const proto = h.get("x-forwarded-proto") ?? (host?.startsWith("localhost") ? "http" : "https");
  const origin = host ? `${proto}://${host}` : env.siteUrl();
  const q = new URLSearchParams({ intent: "join", next: `/parent/athletes?team=${teamId}` });
  if (clubSlug) q.set("club", clubSlug);
  return `${origin}/join?${q.toString()}`;
}
