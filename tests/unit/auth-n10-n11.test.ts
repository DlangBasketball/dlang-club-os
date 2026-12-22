import { describe, expect, it } from "vitest";
import { aalFromAccessToken, decideMfaGate, mfaGatePath, needsChallenge } from "@/lib/auth/mfa-gate";
import { authCallbackPath, failedLinkDestination, linkFailureReason, loginErrorKey } from "@/lib/auth/auth-paths";
import { inviteActions, inviteDisplayStatus, isStaffInviteToken } from "@/lib/auth/invite-status";
import { isTotpCode, passwordProblem } from "@/lib/auth/password-policy";
import { render } from "@/lib/notifications/templates";

const jwt = (payload: object) =>
  `${Buffer.from('{"alg":"HS256"}').toString("base64url")}.${Buffer.from(JSON.stringify(payload)).toString("base64url")}.sig`;

describe("staff MFA gate (N10)", () => {
  it("never gates a club without the requirement, or non-staff", () => {
    expect(decideMfaGate({ required: false, staff: true, aal: "aal1", hasVerifiedFactor: false })).toBe("ok");
    expect(decideMfaGate({ required: true, staff: false, aal: "aal1", hasVerifiedFactor: false })).toBe("ok");
  });
  it("sends AAL1 staff to enrol (no factor) or to the challenge (has one)", () => {
    expect(decideMfaGate({ required: true, staff: true, aal: "aal1", hasVerifiedFactor: false })).toBe("enrol");
    expect(decideMfaGate({ required: true, staff: true, aal: "aal1", hasVerifiedFactor: true })).toBe("challenge");
    expect(decideMfaGate({ required: true, staff: true, aal: null, hasVerifiedFactor: true })).toBe("challenge");
  });
  it("lets AAL2 staff through", () => {
    expect(decideMfaGate({ required: true, staff: true, aal: "aal2", hasVerifiedFactor: true })).toBe("ok");
  });
  it("asks anyone with a factor for the code after an AAL1 sign-in", () => {
    expect(needsChallenge("aal1", true)).toBe(true);
    expect(needsChallenge("aal2", true)).toBe(false);
    expect(needsChallenge("aal1", false)).toBe(false);
  });
  it("builds gate paths with an encoded next", () => {
    expect(mfaGatePath("enrol")).toBe("/auth/security?setup=required");
    expect(mfaGatePath("challenge", "/admin/invoices?x=1")).toBe("/auth/mfa?next=%2Fadmin%2Finvoices%3Fx%3D1");
    expect(mfaGatePath("enrol", "/admin")).toBe("/auth/security?setup=required&next=%2Fadmin");
  });
  it("reads the aal claim of an access token, and nothing else", () => {
    expect(aalFromAccessToken(jwt({ aal: "aal2" }))).toBe("aal2");
    expect(aalFromAccessToken(jwt({ aal: "aal1" }))).toBe("aal1");
    expect(aalFromAccessToken(jwt({ aal: "aal3" }))).toBeNull();
    expect(aalFromAccessToken("garbage")).toBeNull();
    expect(aalFromAccessToken(null)).toBeNull();
  });
});

describe("sign-in links (AUTH-10 / AUTH-15)", () => {
  it("maps GoTrue errors to a reason", () => {
    expect(linkFailureReason({ error: "access_denied", code: "otp_expired", description: "Email link is invalid or has expired" })).toBe("expired");
    expect(linkFailureReason({ verifyError: "otp_expired Token has expired or is invalid" })).toBe("expired");
    expect(linkFailureReason({ verifyError: "Email link has already been used" })).toBe("used");
    expect(linkFailureReason({ error: "access_denied" })).toBe("denied");
    expect(linkFailureReason({})).toBe("invalid");
  });
  it("sends failed reset links to forgot-password and invite links back to the invite", () => {
    expect(failedLinkDestination("expired", "/auth/update-password")).toBe("/auth/forgot-password?error=expired");
    expect(failedLinkDestination("used", "/auth/invite/abc")).toBe("/auth/invite/abc");
    expect(failedLinkDestination("expired", "/admin/dashboard")).toBe("/login?error=link&reason=expired&redirect=%2Fadmin%2Fdashboard");
    expect(failedLinkDestination("invalid", "//evil.example")).toBe("/login?error=link&reason=invalid");
  });
  it("gives the login page a translated message key", () => {
    expect(loginErrorKey("link", "expired")).toBe("authFlows.link.expired");
    expect(loginErrorKey("link", "weird")).toBe("authFlows.link.invalid");
    expect(loginErrorKey("oauth", null)).toBe("authFlows.oauth.failed");
    expect(loginErrorKey(null, null)).toBeNull();
  });
  it("builds token_hash callback links that keep only a safe next", () => {
    expect(authCallbackPath({ tokenHash: "h1", type: "recovery", next: "/auth/update-password" })).toBe(
      "/auth/callback?token_hash=h1&type=recovery&next=%2Fauth%2Fupdate-password",
    );
    expect(authCallbackPath({ tokenHash: "h1", type: "magiclink", next: "https://evil.example" })).toBe("/auth/callback?token_hash=h1&type=magiclink");
  });
});

describe("password policy", () => {
  it("checks length, confirmation and trivial passwords", () => {
    expect(passwordProblem("short", "short")).toBe("tooShort");
    expect(passwordProblem("a".repeat(129), "a".repeat(129))).toBe("tooLong");
    expect(passwordProblem("long enough pass", "long enough pasS")).toBe("mismatch");
    expect(passwordProblem("aaaaaaaaaaaa", "aaaaaaaaaaaa")).toBe("tooSimple");
    expect(passwordProblem("123456789012", "123456789012")).toBe("tooSimple");
    expect(passwordProblem("correct horse battery", "correct horse battery")).toBeNull();
  });
  it("accepts 6-digit codes with spaces only", () => {
    expect(isTotpCode("123456")).toBe(true);
    expect(isTotpCode("123 456")).toBe(true);
    expect(isTotpCode("12345")).toBe(false);
    expect(isTotpCode("12345a")).toBe(false);
  });
});

describe("invite display status (N11)", () => {
  const now = new Date("2026-12-22T12:00:00Z");
  const future = "2026-12-29T12:00:00Z";
  it("derives sent / opened / failed / expired / final states", () => {
    expect(inviteDisplayStatus({ status: "pending", expires_at: future }, now)).toBe("sent");
    expect(inviteDisplayStatus({ status: "pending", expires_at: future, opened_at: "2026-12-22T10:00:00Z" }, now)).toBe("opened");
    expect(inviteDisplayStatus({ status: "pending", expires_at: future, send_status: "failed" }, now)).toBe("failed");
    expect(inviteDisplayStatus({ status: "pending", expires_at: "2026-12-21T00:00:00Z", opened_at: "x" }, now)).toBe("expired");
    expect(inviteDisplayStatus({ status: "expired", expires_at: future }, now)).toBe("expired");
    expect(inviteDisplayStatus({ status: "accepted", expires_at: "2026-01-01T00:00:00Z" }, now)).toBe("accepted");
    expect(inviteDisplayStatus({ status: "revoked", expires_at: future }, now)).toBe("revoked");
  });
  it("offers resend for open and expired invites, revoke for open ones only", () => {
    expect(inviteActions("expired")).toEqual({ resend: true, revoke: false });
    expect(inviteActions("opened")).toEqual({ resend: true, revoke: true });
    expect(inviteActions("accepted")).toEqual({ resend: false, revoke: false });
    expect(inviteActions("revoked")).toEqual({ resend: false, revoke: false });
  });
  it("accepts only 43-character base64url tokens", () => {
    expect(isStaffInviteToken("A".repeat(43))).toBe(true);
    expect(isStaffInviteToken("A".repeat(42))).toBe(false);
    expect(isStaffInviteToken("../../etc/passwd".padEnd(43, "a"))).toBe(false);
  });
});

describe("e-mails", () => {
  it("renders the staff invitation in the recipient's language with the link", () => {
    const r = render("staff_invitation", { role: "coach", booker_name: "Ana", portal_path: "/auth/invite/tok", club_name: "Test Club" }, { language: "fr", baseUrl: "https://club.example" });
    expect(r.subject).toContain("Test Club");
    expect(r.subject).toContain("vous invite");
    expect(r.html).toContain("https://club.example/auth/invite/tok");
    expect(r.html).toContain("Ana");
  });
  it("renders the test invite without a role and the recovery link", () => {
    const t = render("staff_invitation", { is_test: true, portal_path: "/auth/invite/tok" });
    expect(t.subject.startsWith("Test:")).toBe(true);
    const rec = render("auth_link", { auth_kind: "recovery", portal_path: "/auth/callback?token_hash=x&type=recovery" }, { baseUrl: "https://club.example" });
    expect(rec.subject).toContain("Reset");
    expect(rec.html).toContain("https://club.example/auth/callback?token_hash=x&amp;type=recovery");
  });
});
