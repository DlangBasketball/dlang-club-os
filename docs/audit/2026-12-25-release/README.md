# Release: Easter Showcase Camp + cancellation terms (25 Dec 2026)

Status: prepared on a branch. Nothing is merged, deployed or run on production.
The founder approves the merge, the data script and the deployment (CLAUDE.md).

## What changes for families
- "Easter All Star Camp" becomes "Easter Showcase Camp", with the Showcase group (ages 13-18, 7-9 April) and the three overnight options from the website.
- Every camp shows its cancellation terms under the prices, beside the checkbox before booking, and in the basket (parent and player screens).
- The terms in force at booking are stored on each registration and cannot be changed later.

## Order
1. Check that a fresh production backup exists.
2. Run migration `20250420110000_camp_cancellation_terms.sql`.
3. Run `prod-data-easter-terms.sql`. It stops by itself if the Easter camp has bookings or a row changed since 25 Dec 2026.
4. Deploy the app. It also works if step 2 or 3 is late: the terms are simply not shown yet.
5. Check on a phone: /camps, the Easter camp, one basket up to (not including) payment.

## Rollback
App: redeploy the previous version. Data: `rollback/prod-data-easter-terms.sql`. Schema: `rollback/20250420110000_rollback.sql` (only if needed; export the stored booking terms first).

## Known limits
- Terms are entered in English and French; German, Italian and Spanish screens show the English text.
- The app does not enforce that a Showcase booking contains 7, 8 and 9 April. The camp text says so; staff check it.
- Duplicating a camp for next year does not copy the terms. Enter them again.
- Training prices are not part of this release: one personal session is already CHF 95.
