/**
 * Production data lives in the EU/CH; so does its error data. Only Sentry's
 * EU (Frankfurt) ingest is accepted: `o<id>.ingest.de.sentry.io`. A US DSN
 * (`*.ingest.sentry.io`, `*.ingest.us.sentry.io`) or any other host is refused
 * and reported by /api/health as `rejected_non_eu`.
 */
export function isEuSentryHost(host: string): boolean {
  const h = host.toLowerCase();
  return h === "ingest.de.sentry.io" || h.endsWith(".ingest.de.sentry.io");
}
