#!/usr/bin/env bash
# Post-deploy smoke test. Usage:
#   scripts/deploy/smoke-test.sh https://app.example.com [HEALTH_CHECK_TOKEN]
# Exits non-zero on the first failed check. Read-only: creates no data
# (the only POST is the unsigned Stripe webhook, which must be rejected).
#
# Env:
#   EXPECT_VERSION=<sha|tag>  fail unless /api/health reports this version
#                             (deploy with --build-env APP_VERSION=<same>)
#   REGISTER_SLUG=<slug>      also check /register/<slug> renders (200)
#   ALLOW_DEGRADED=1          accept a "degraded" readiness (local checks only)
set -euo pipefail

BASE="${1:?usage: smoke-test.sh <base-url> [health-token]}"
BASE="${BASE%/}"
TOKEN="${2:-${HEALTH_CHECK_TOKEN:-}}"
fail() { echo "FAIL  $*" >&2; exit 1; }
ok() { echo "OK    $*"; }

# 1. Liveness
code=$(curl -s -o /dev/null -w '%{http_code}' "$BASE/api/health?probe=live")
[ "$code" = "200" ] || fail "liveness returned $code"
ok "liveness"

# 2. Readiness (database + config)
if [ -n "$TOKEN" ]; then
  body=$(curl -s -H "Authorization: Bearer $TOKEN" "$BASE/api/health")
else
  body=$(curl -s "$BASE/api/health")
fi
# Read one top-level/nested field of the JSON body (jq, else node). Prints "" when absent.
field() {
  if command -v jq >/dev/null 2>&1; then
    printf '%s' "$body" | jq -r "$1 // empty" 2>/dev/null || true
  else
    printf '%s' "$body" | node -e 'let s="";process.stdin.on("data",d=>s+=d).on("end",()=>{try{const v=process.argv[1].split(".").filter(Boolean).reduce((o,k)=>o==null?o:o[k],JSON.parse(s));process.stdout.write(v==null?"":String(v))}catch{}})' "$1" || true
  fi
}
status=$(field '.status')
db_status=$(field '.checks.database.status')
version=$(field '.version')
if [ "$status" != "ok" ]; then
  if [ "$status" = "degraded" ] && [ "${ALLOW_DEGRADED:-0}" = "1" ]; then
    echo "WARN  readiness is degraded (ALLOW_DEGRADED=1)"
  else
    echo "$body"; fail "readiness status is '${status:-missing}' (expected ok)"
  fi
fi
[ "$db_status" = "ok" ] || fail "database check is '${db_status:-missing}' (expected ok)"
if [ -n "${EXPECT_VERSION:-}" ]; then
  [ "$version" = "$EXPECT_VERSION" ] || fail "health version is '$version' (expected $EXPECT_VERSION)"
elif [ "$version" = "dev" ] || [ -z "$version" ]; then
  echo "WARN  health version is '${version:-missing}': deploy with --build-env APP_VERSION=\$(git rev-parse --short HEAD)"
fi
ok "readiness: status=$status version=$version region=$(field '.region')"

# 3. Public pages render
paths="/login /join"
[ -n "${REGISTER_SLUG:-}" ] && paths="$paths /register/$REGISTER_SLUG"
for path in $paths; do
  code=$(curl -s -o /dev/null -w '%{http_code}' "$BASE$path")
  [ "$code" = "200" ] || fail "$path returned $code"
  ok "$path"
done

# 4. Protected area redirects when signed out (auth middleware active)
code=$(curl -s -o /dev/null -w '%{http_code}' "$BASE/admin/dashboard")
case "$code" in 307|308|302|303) ok "/admin/dashboard redirects signed-out users ($code)";; *) fail "/admin/dashboard returned $code (expected redirect)";; esac

# 5. Stripe webhook rejects unsigned requests (must NOT be 2xx or a login redirect)
code=$(curl -s -o /dev/null -w '%{http_code}' -X POST "$BASE/api/stripe/webhook" -d '{}')
case "$code" in 400|503) ok "stripe webhook rejects unsigned request ($code)";; *) fail "stripe webhook returned $code (expected 400, or 503 if Stripe not configured)";; esac

# 6. Security headers
hdrs=$(curl -sI "$BASE/login")
echo "$hdrs" | grep -qi '^x-content-type-options: nosniff' || echo "WARN  X-Content-Type-Options missing (set via vercel.json or reverse proxy)"
echo "$hdrs" | grep -qi '^strict-transport-security' || echo "WARN  HSTS missing"

echo "Smoke test passed for $BASE"
