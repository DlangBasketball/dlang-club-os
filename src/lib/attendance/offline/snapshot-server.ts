import "server-only";
import { headers } from "next/headers";
import { OFFLINE_SNAPSHOT_HEADER } from "./snapshot";

/** True when the coach app asked for an offline copy of this page (see snapshot.ts). */
export async function isOfflineSnapshotRequest(): Promise<boolean> {
  try {
    return (await headers()).get(OFFLINE_SNAPSHOT_HEADER) === "1";
  } catch {
    return false;
  }
}
