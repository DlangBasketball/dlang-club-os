# Monitoring setup: founder's 10-minute steps (roadmap N02)

Date: 2026-12-22. Owner: devops-sre. Status: the code is ready; the three accounts below are not set up yet.

Today production `/api/health` shows `errorReporting: not_configured` (audit SEC-27, OPSX-01). Server errors are written to the Vercel logs only. Nobody is paged when the site, the database or the payment webhook fails.

You need three things. Each is about 3 minutes of clicks. Do them in this order. None needs a deploy, except step 1.4 (a redeploy, so the new variable is used).

| # | What | Why | Cost (list prices, December 2026, check before you buy) |
|---|---|---|---|
| 1 | Sentry, **EU region** | You see every server error with its route and a reference id. You get an email on a new issue. | Free "Developer" plan: 1 user, about 5 000 errors/month. That is enough for DLang alone. "Team" plan is about USD 26/month (more users, more volume, alert rules). Start free. |
| 2 | Uptime monitor on `/api/health`, EU company and EU probe locations | It pages you when the site or the database is down. Sentry cannot see a site that does not answer. | Free tiers are enough to start. Better Stack (Prague, CZ): free tier, 10 monitors, 3-min checks, email alerts. Paid plans add 30-s checks, phone and SMS (about USD 25-30/month). |
| 3 | Supabase **Point-in-Time Recovery (PITR)** | Without it, a mistake or a breach can lose up to 24 h of payments, registrations and consents (daily backup only). With it you restore to any second of the last 7 days. | Add-on, about USD 100/month per project for 7 days. It needs the Pro plan (USD 25/month) and at least the "Small" compute add-on. See `BACKUP_DR.md`. |

Total to start: about USD 100-125/month, almost all of it PITR. Sentry and uptime can start on free tiers.

## 1. Sentry (EU)

The app sends errors to Sentry with plain HTTP (`src/lib/observability/error-reporting.ts`). There is no SDK and nothing runs in the visitor's browser.

1. Go to sentry.io and click "Sign up". On the "Data storage location" step choose **European Union (Frankfurt)**. You cannot change this later. If you already have a US organisation, create a new organisation for the EU.
2. Create a project: platform **Node.js**, name `club-os-prod`. Alert frequency: "Alert me on every new issue".
3. Copy the **DSN**. It must look like `https://<key>@o<number>.ingest.de.sentry.io/<number>`. The `.de.` part is the EU region.
   - The app accepts **only** `*.ingest.de.sentry.io`. A US DSN (`ingest.sentry.io` or `ingest.us.sentry.io`) is ignored, and `/api/health` then shows `errorReporting: rejected_non_eu`.
4. In Vercel, open the project, then Settings, then Environment Variables. Add:
   - `SENTRY_DSN` = the DSN, environment **Production** only;
   - `SENTRY_ENVIRONMENT` = `production`.
   For Staging, create a second Sentry project `club-os-staging` and use its DSN on Preview.
   Then redeploy (Deployments, the latest one, "Redeploy"). This counts as a production deploy, so you approve it.
5. In Sentry, open Project Settings, then Security & Privacy. Turn on:
   - "Data Scrubber" and "Use Default Scrubbers";
   - "Prevent Storing of IP Addresses".
   The app already removes the data itself (see below), so this is a second layer.
6. Check: open `https://<your domain>/api/health`. You should see `"errorReporting":{"status":"ok"}`.

What is sent, and what is not (enforced in code, tested in `tests/unit/error-reporting-scrub.test.ts`):

- Sent: the error type and message, the stack trace, the route pattern (for example `/register/[programSlug]`), the method, the release, the environment, the org id and the user id (random UUIDs, no name or email), and a reference id.
- Removed before sending (`src/lib/observability/scrub.ts`): emails, phone numbers, IBANs, API keys, JWTs, `Bearer` tokens, Supabase auth cookies, URL parameters such as `token`, `code` and `signature`, and the row values that Postgres puts in error messages (`Key (...)=(...)`, `Failing row contains (...)`), which can contain children's names and dates of birth. Any extra field whose name points to a person (name, child, guardian, address, birth, health, medical, note, cookie, session, IP, ...) is replaced by `[redacted]`.
- Never set: the user's email, name or IP address.

Data protection: Sentry (Functional Software Inc.) is a sub-processor. Sign its DPA (in Sentry, Settings, Legal & Compliance) and add it to the sub-processor list and the ROPA. Ask privacy-compliance-officer.

## 2. Uptime monitor (EU)

Example with Better Stack (Prague). Any provider with EU probe locations works the same way.

1. Sign up at betterstack.com (Uptime). Choose the EU data region if you are asked.
2. Create monitor 1, "health":
   - URL `https://<your domain>/api/health`;
   - type "Status 2xx" (the endpoint returns 503 when the database is down);
   - interval: the shortest your plan allows (3 min free, 1 min paid);
   - regions: **Europe** only;
   - "Confirmation period": 1 minute (2 failed checks).
3. Create monitor 2, "health degraded": same URL, type "Keyword", keyword `"status":"ok"`, alert after 10 minutes. This catches `degraded` (for example missing configuration) while the site still answers.
4. Create monitor 3, "login": URL `https://<your domain>/login`, type "Status 2xx".
5. On-call: add your phone number and email, and a second person if you have one (`ONCALL.md`).
6. Test it: pause and resume a monitor, or point a test monitor at `https://<your domain>/api/health-does-not-exist` and check that you get the alert. Then delete the test monitor.

The endpoint never returns secrets or tenant data. Configuration details are only shown with `Authorization: Bearer <HEALTH_CHECK_TOKEN>`; the monitors do not need that token.

What `/api/health` reports in `checks.errorReporting.status`:

| Value | Meaning |
|---|---|
| `ok` | An EU Sentry DSN is set; errors are sent. |
| `not_configured` | `SENTRY_DSN` is empty; errors go to the logs only. |
| `rejected_non_eu` | A DSN is set but it is not `*.ingest.de.sentry.io`; it is ignored. |
| `invalid` | The DSN is not a valid `https://key@host/project` URL. |

## 3. Supabase PITR

1. Supabase dashboard, open the **production** project, then Project Settings, then Add-ons.
2. If "Compute size" is "Micro", change it to at least **Small** (PITR needs it). This restarts the database for about 1-2 minutes, so do it outside club hours (for example 22:00).
3. "Point in Time Recovery": choose **7 days**, then Confirm.
4. Check: Database, then Backups, then "Point in Time". You should see a restore window that starts today.
5. Take a screenshot for the release record (N02 acceptance).
6. Within a month: do the first restore drill into a **new, throwaway** project (`BACKUP_DR.md` §3) and log it in `docs/ops/CHANGELOG.md`.

Why now: payments, registrations and guardian consents are live. With daily backups only, a bad import or a bad migration in the afternoon loses everything since the night before. Season registration peaks from June to September; the drill must be done well before that.

## 4. What is not covered yet

- Browser (client) errors are still only written to the browser console (`src/components/ui/route-error.tsx`). Sending them needs an API route with rate limiting; this is a later item.
- Stripe webhook failures: Stripe emails the account owner when a webhook endpoint keeps failing. Check that the email goes to a monitored address (Stripe, Developers, Webhooks, the endpoint, "Alert" settings).
- Email delivery failures: Resend dashboard, Webhooks (later item).
