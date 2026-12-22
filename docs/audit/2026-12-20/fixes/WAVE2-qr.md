# WAVE2-qr: Swiss QR-bill that a bank and an auditor accept (N05, PAY-14)

Reference: SIX Swiss Payment Standards, "Implementation Guidelines QR-bill" v2.3, with the v2.4 address rules (structured addresses only, type S).

## What changed

- `src/lib/swiss-payments.ts`
  - New `buildQrBill()`: builds the payload and the printed fields from one source, so the slip always shows what the QR code carries. `buildSpcPayload()` now wraps it, and its signature is unchanged.
  - Every payload goes through `validateSpcPayload()` before it is printed. The validator now also rejects a payload that ends with a line break.
  - Structured addresses (`structuredAddress`, `splitStreetLine`):
    - Name 70, street 70, building number 16, postcode 16, town 35, country ISO-2.
    - An address that is incomplete or too long is omitted. It is never cut and never completed.
    - The debtor country is no longer taken from the creditor.
    - A one-line street such as "Rue X 12" or "12, rue X" is split into street and building number only when the house number is unambiguous. P.O. boxes are never split.
  - `qrSafeText` now strips characters outside the Swiss Latin set; it used to replace them with ".". Accents, umlauts, Ș/Ț and € are kept.
  - `QrBillError` uses the codes `noAccount`, `accountCountry`, `scorNeedsIban`, `creditorAddress`, `currency`, `amount` and `invalidPayload`. Each has a translated message at `pdf.qrBill.errors.*` in all 5 catalogs. `qrBillProblem()` returns the code.
  - QR-IBAN gets QRR. A normal IBAN gets SCOR or NON. A QR-IBAN with an RF reference or no reference is refused (`scorNeedsIban`).
  - The wave 1 RF fallback (a QRR stored on an entity that has only a normal IBAN) is kept. Reference generation is not touched, so references already sent stay the same.
  - `applyBillingEntity` no longer defaults the creditor country to "CH" in code. The country comes from the entity snapshot or the club settings.
- `src/lib/invoice-pdf.ts`: the slip is redrawn to the SIX geometry, with the constants in `QR_SLIP`.
  - Receipt 62 mm and payment part 148 mm, both 105 mm high, at the bottom of A4. The slip moves to its own page when the invoice body is long.
  - Dashed separation lines with vector scissors, plus the "Separate before paying in" text.
  - Title 11 pt. Payment part: headings 8 pt, values 10 pt. Receipt: headings 6 pt, values 8 pt.
  - The QR code is a 46 × 46 mm vector path, with error correction M and no internal quiet zone, placed at 67 mm / 17 mm. The 7 × 7 mm Swiss cross sits in the centre.
  - IBAN in blocks of 4. QRR in blocks of 5 from the right, SCOR in blocks of 4.
  - The amount uses a space as thousands separator and 2 decimals.
  - Corner-mark boxes: debtor 52×20 mm and 65×25 mm, amount 30×10 mm and 40×15 mm.
  - Headings are in the invoice language for de, fr, it and en, and in English for every other language (for example es).
- `src/lib/invoice-pdf-response.ts`, `src/lib/operations/pdf.ts`: use `buildQrBill()`. A family address has no country on record, so the debtor block is omitted and the blank "Payable by (name/address)" box is drawn.
- `src/app/(admin)/admin/invoices/[id]/page.tsx`: for an open CHF/EUR invoice of a CH club, the "Swiss payment details" card shows the translated reason why the PDF has no QR-bill.
- Unchanged: invoice numbering, sending, payment states and the database (no migration).

## Tests

- `tests/unit/qrbill-v24.test.ts` (18 tests) covers:
  - The payload: every field, the element order, CR-LF, no trailing break, `EPD`, a maximal payload within 997 characters, and the validator's limits.
  - QRR and SCOR checksums, and the stability of issued references.
  - The account and reference combinations and their error codes, with the messages present in all catalogs.
  - Addresses: umlauts and accents, stripped characters, the limits, the street split, the missing country, and Sàrl vs association.
  - The PDF read back with pdf-lib: the A4 size, the font sizes, x and y bands per section, the SIX element order, the QR origin and its 46 mm scale, the corner marks, and the de/fr/en/es wording.
- I updated `tests/unit/swiss-payments.test.ts` and `qr-bill-spec.test.ts` for the stricter rules.
- Results:
  - `npx vitest run`: 1835 tests pass.
  - `npm run test:payments`: 22 tests pass.
  - `tsc`, lint and i18n strict (0/0) are clean.
- Evidence is in `docs/audit/2026-12-20/evidence/qrbill-v24/`:
  - 3 synthetic PDFs: a de QRR invoice with a debtor, an es SCOR invoice with a blank amount and no debtor, and a fr NON invoice with the slip on its own page.
  - Their 300 dpi PNG renders (`pdftoppm`).
  - `*.render-check.json` from `scripts/qrbill-render-check.mjs`. It samples every module of the rendered QR against the matrix of the encoded payload. Result: 0 mismatches and a clean quiet zone. Modules under the cross are skipped.
  - No JS QR decoder is in node_modules, so the rendered QR was compared module by module with the payload's own QR matrix instead of being decoded.

## Production steps

None. This is code only, with no migration and no data change.

## Rollback

Revert the commit. No stored data depends on it.

## Founder actions

1. **Bank test before reminders go live.**
   - Open one real open invoice PDF of each billing entity: the association, and the Sàrl (camp).
   - Scan each with a Swiss banking app, for example PostFinance or UBS/Raiffeisen.
   - Check that the payee name, IBAN, amount, currency and reference are pre-filled.
   - Optionally, upload one PDF to the SIX QR-bill validation portal.
   - Do this before payment reminders are switched on.
2. Families have no `country` column.
   - Because of this, the slip shows the blank "Payable by" box instead of the parent's address. This is valid under SIX.
   - To print the address, a later migration (backend-db-engineer) must add `families.country`. Then add it to `bk_payer_snapshot`.
3. Check that each billing entity has a full address: street, number, postcode, town and country.
   - The SIX limits are 70/16/16/35. An entity outside them now gets no QR-bill.
   - The admin invoice page shows the reason.
