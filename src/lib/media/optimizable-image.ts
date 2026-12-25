/**
 * True when next/image may optimise this URL: Supabase Storage objects (the
 * hosts allowed in next.config.mjs `images.remotePatterns`), raster formats
 * only. Tenant logos can be any URL or an SVG; those fall back to a plain
 * <img> (PERF-08).
 */
export function isOptimizableImageUrl(src: string | null | undefined): boolean {
  if (!src) return false;
  let u: URL;
  try {
    u = new URL(src);
  } catch {
    return false;
  }
  if (!u.pathname.startsWith("/storage/v1/object/")) return false;
  if (/\.svg$/i.test(u.pathname)) return false;
  const own = (() => {
    try {
      return process.env.NEXT_PUBLIC_SUPABASE_URL ? new URL(process.env.NEXT_PUBLIC_SUPABASE_URL).host : null;
    } catch {
      return null;
    }
  })();
  if (own && u.host === own) return true;
  return u.protocol === "https:" && u.hostname.endsWith(".supabase.co");
}
