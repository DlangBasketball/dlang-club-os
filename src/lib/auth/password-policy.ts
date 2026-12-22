/**
 * Password rules of the account page and the reset page (N10). Pure and
 * unit-tested; Supabase Auth applies its own minimum on top (project setting).
 */
export const PASSWORD_MIN = 10;
export const PASSWORD_MAX = 128;

export type PasswordProblem = "tooShort" | "tooLong" | "mismatch" | "tooSimple";

export function passwordProblem(password: unknown, confirm: unknown): PasswordProblem | null {
  if (typeof password !== "string" || password.length < PASSWORD_MIN) return "tooShort";
  if (password.length > PASSWORD_MAX) return "tooLong";
  if (password !== confirm) return "mismatch";
  // Very weak shapes: one repeated character, or only digits.
  if (/^(.)\1+$/.test(password) || /^\d+$/.test(password)) return "tooSimple";
  return null;
}

/** A 6-digit TOTP code (spaces allowed, e.g. "123 456"). */
export function isTotpCode(code: unknown): code is string {
  return typeof code === "string" && /^\d{6}$/.test(code.replace(/\s/g, ""));
}
