#!/usr/bin/env node
/**
 * Copy public storage objects from one Supabase project to another, keeping
 * the same bucket and path, so links can then be rewritten to the new host
 * (scripts/ops/storage-links.sql, step 3).
 *
 *   TARGET_SUPABASE_URL=https://<target-ref>.supabase.co \
 *   TARGET_SERVICE_ROLE_KEY=...   (from the environment, never on the command line or in git) \
 *   node scripts/ops/copy-storage-objects.mjs urls.txt [--apply]
 *
 * urls.txt: one public object URL per line (the "url" column of
 * pg_temp.foreign_storage_links). Without --apply nothing is uploaded: each
 * line is checked and reported. Existing objects in the target are never
 * overwritten. Private (signed) URLs are skipped: copy those from the
 * dashboard or with the source project's service key.
 */
import { readFileSync } from "node:fs";

const [file, flag] = process.argv.slice(2);
const apply = flag === "--apply";
const target = (process.env.TARGET_SUPABASE_URL ?? "").replace(/\/$/, "");
const key = process.env.TARGET_SERVICE_ROLE_KEY ?? "";
if (!file || !/^https:\/\/[a-z0-9-]+\.supabase\.co$|^http:\/\/(127\.0\.0\.1|localhost):\d+$/.test(target) || (apply && !key)) {
  console.error("Usage: TARGET_SUPABASE_URL=... TARGET_SERVICE_ROLE_KEY=... node scripts/ops/copy-storage-objects.mjs urls.txt [--apply]");
  process.exit(2);
}

const PUBLIC = /^(https?:\/\/[^/]+)\/storage\/v1\/object\/public\/([^/]+)\/(.+)$/;
const lines = Array.from(new Set(readFileSync(file, "utf8").split(/\r?\n/).map((l) => l.trim()).filter(Boolean)));
const tally = { copied: 0, wouldCopy: 0, exists: 0, skipped: 0, failed: 0 };

for (const url of lines) {
  const m = url.split("?")[0].match(PUBLIC);
  if (!m) { console.log(`skip (not a public object URL): ${url}`); tally.skipped++; continue; }
  const [, sourceHost, bucket, path] = m;
  if (sourceHost === target) { console.log(`skip (already on target): ${bucket}/${path}`); tally.skipped++; continue; }
  const head = await fetch(`${target}/storage/v1/object/public/${bucket}/${path}`, { method: "HEAD" });
  if (head.ok) { console.log(`exists: ${bucket}/${path}`); tally.exists++; continue; }
  const src = await fetch(url.split("?")[0]);
  if (!src.ok) { console.log(`failed (source ${src.status}): ${url}`); tally.failed++; continue; }
  const body = Buffer.from(await src.arrayBuffer());
  const type = src.headers.get("content-type") ?? "application/octet-stream";
  if (!apply) { console.log(`would copy (${body.length} bytes, ${type}): ${bucket}/${path}`); tally.wouldCopy++; continue; }
  const up = await fetch(`${target}/storage/v1/object/${bucket}/${path}`, {
    method: "POST",
    headers: { Authorization: `Bearer ${key}`, apikey: key, "Content-Type": type, "x-upsert": "false", "cache-control": "3600" },
    body,
  });
  if (up.ok) { console.log(`copied: ${bucket}/${path}`); tally.copied++; }
  else { console.log(`failed (upload ${up.status} ${(await up.text()).slice(0, 120)}): ${bucket}/${path}`); tally.failed++; }
}
console.log(JSON.stringify(tally));
process.exit(tally.failed ? 1 : 0);
