"use client";

import * as React from "react";
import { Suspense } from "react";
import { useSearchParams } from "next/navigation";
import { BrandMark } from "@/components/layout/brand-mark";
import { Button, Input, Label } from "@/components/ui";
import { SITE_URL } from "@/lib/constants";
import { MailCheck } from "lucide-react";
import { useTenant } from "@/lib/tenant/context";
import { useT } from "@/lib/i18n/client";
import { LanguageSwitcher } from "@/components/i18n/language-switcher";
import { isSafeNextPath } from "@/lib/auth/safe-next";
import { loginErrorKey, FORGOT_PASSWORD_PATH } from "@/lib/auth/auth-paths";
import { passwordSignIn } from "@/lib/actions/auth";

/**
 * Sign-in (N10): a one-time e-mail link, or the account password when one is
 * set ("Set a password" in the account security page), plus Google / Apple
 * when the deployment enables them (NEXT_PUBLIC_AUTH_GOOGLE / _APPLE = "true"
 * and the provider is configured in Supabase Auth). Password sign-in runs
 * through a throttled server action with one generic error message.
 */
const OAUTH_GOOGLE = process.env.NEXT_PUBLIC_AUTH_GOOGLE === "true";
const OAUTH_APPLE = process.env.NEXT_PUBLIC_AUTH_APPLE === "true";
const LAST_EMAIL_KEY = "clubos.lastLoginEmail";

function rememberEmail(email: string) {
  try {
    window.localStorage.setItem(LAST_EMAIL_KEY, email);
  } catch {
    /* storage off */
  }
}

export default function LoginPage() {
  // useSearchParams must be inside a Suspense boundary in Next 15.
  return (
    <Suspense fallback={null}>
      <LoginInner />
    </Suspense>
  );
}

function LoginInner() {
  const tenant = useTenant();
  const params = useSearchParams();
  const t = useT();
  const redirect = params.get("redirect");
  const emailRef = React.useRef<HTMLInputElement>(null);
  const [email, setEmail] = React.useState("");
  const [password, setPassword] = React.useState("");
  const usePassword = password.length > 0;
  const [status, setStatus] = React.useState<"idle" | "loading" | "sent" | "error">(
    "idle",
  );
  // AUTH-15: /auth/callback sends a failed e-mail / OAuth link here with ?error=link&reason=… or ?error=oauth.
  const linkErrorKey = loginErrorKey(params.get("error"), params.get("reason"));
  const [error, setError] = React.useState<string | null>(() => (linkErrorKey ? t.dynamic(linkErrorKey, undefined, t("auth.linkExpired")) : null));
  const [lastEmail, setLastEmail] = React.useState<string | null>(null);

  React.useEffect(() => {
    try {
      const v = window.localStorage.getItem(LAST_EMAIL_KEY);
      if (v) {
        setLastEmail(v);
        setEmail((e) => e || v);
      }
    } catch {
      /* storage off */
    }
  }, []);

  async function sendLink(address: string) {
    setStatus("loading");
    setError(null);
    // Loaded on submit, not with the page (PERF-09): keeps the Supabase
    // browser client out of the first-load bundle of this public page.
    const { createClient } = await import("@/lib/supabase/client");
    const supabase = createClient();
    const emailRedirectTo = `${SITE_URL}/auth/callback${
      isSafeNextPath(redirect) ? `?redirect=${encodeURIComponent(redirect)}` : ""
    }`;
    const { error } = await supabase.auth.signInWithOtp({
      email: address.trim(),
      options: { emailRedirectTo },
    });
    if (error) {
      // AUTH-09: never show GoTrue's raw (English) text; keep it in the console for support.
      console.warn("[auth] magic link not sent:", error.status ?? "", error.message);
      setError(t(error.status === 429 ? "auth.errorRateLimited" : "auth.errorGeneric"));
      setStatus("error");
    } else {
      rememberEmail(address.trim());
      setEmail(address.trim());
      setStatus("sent");
    }
  }

  async function onSubmit(e: React.FormEvent) {
    e.preventDefault();
    if (!usePassword) return sendLink(email);
    setStatus("loading");
    setError(null);
    const res = await passwordSignIn({ email, password, redirect });
    if (!res.ok) {
      setError(res.error);
      setStatus("error");
      return;
    }
    rememberEmail(email.trim());
    // Full navigation so the server sees the new session cookies.
    window.location.assign(res.data.next);
  }

  /** One tap after a failed link: a new link to the last address, else focus the field. */
  function resend() {
    if (lastEmail) void sendLink(lastEmail);
    else emailRef.current?.focus();
  }

  async function oauth(provider: "google" | "apple") {
    setStatus("loading");
    setError(null);
    const { createClient } = await import("@/lib/supabase/client");
    const supabase = createClient();
    const q = new URLSearchParams({ flow: "oauth" });
    if (isSafeNextPath(redirect)) q.set("redirect", redirect);
    const { error } = await supabase.auth.signInWithOAuth({ provider, options: { redirectTo: `${SITE_URL}/auth/callback?${q.toString()}` } });
    if (error) {
      console.warn("[auth] oauth not started:", error.status ?? "", error.message);
      setError(t("authFlows.oauth.failed"));
      setStatus("error");
    }
  }

  const [heroPre, heroPost] = t("auth.heroLine2", { em: "\u0001" }).split("\u0001");
  let country = tenant.country;
  try {
    country = new Intl.DisplayNames([tenant.defaultLocale], { type: "region" }).of(tenant.country) ?? tenant.country;
  } catch {
    /* unknown region code: show it as-is */
  }

  return (
    <div className="grain relative grid min-h-dvh bg-bg lg:grid-cols-[1.05fr_1fr]">
      <div className="absolute right-4 top-4 z-10">
        <LanguageSwitcher />
      </div>
      {/* Brand panel (prototype .login-left) — desktop only */}
      <aside className="relative hidden flex-col justify-between overflow-hidden border-r border-border px-14 py-10 lg:flex bg-brand-banner">
        <div
          aria-hidden
          className="pointer-events-none absolute -bottom-48 -left-24 h-[420px] w-[420px] rounded-full bg-[radial-gradient(circle,color-mix(in_srgb,var(--brand-primary)_18%,transparent),transparent_65%)]"
        />
        <BrandMark className="relative" />
        <div className="relative">
          <p className="max-w-[480px] font-display text-[38px] font-normal leading-[1.15] tracking-[-0.025em] text-text">
            {t("auth.heroLine1")}
            <br />
            {heroPre}
            <em className="not-italic text-brand-primary">{t("auth.heroLine2Em")}</em>
            {heroPost}
            <br />
            {t("auth.heroLine3")}
          </p>
          <p className="mt-6 max-w-[420px] text-[13px] leading-relaxed tracking-[0.02em] text-text-muted">
            {t("auth.heroBody")}
          </p>
        </div>
        <div className="relative flex gap-8 border-t border-border pt-5 text-[11px] uppercase tracking-[0.14em] text-text-muted">
          <span>
            <strong className="font-medium text-text-secondary">{tenant.name}</strong> · {country}
          </span>
          <span>
            {t("auth.statusLabel")}: <strong className="font-medium text-text-secondary">{t("auth.statusOperational")}</strong>
          </span>
        </div>
      </aside>

      {/* Sign-in panel (prototype .login-right / .login-card) */}
      <main className="flex items-center justify-center bg-bg-secondary px-4 py-10 sm:px-10">
        <div className="w-full max-w-[400px] animate-fade-up">
          <div className="mb-8 flex justify-center lg:hidden">
            <BrandMark />
          </div>

          <div className="rounded-lg border border-border bg-surface p-6 shadow-lg sm:p-8">
            {status === "sent" ? (
              <div className="flex flex-col items-center py-6 text-center" role="status">
                <div className="mb-4 flex h-12 w-12 items-center justify-center rounded-full border border-success/30 bg-success-soft text-success">
                  <MailCheck className="h-6 w-6" aria-hidden />
                </div>
                <h1 className="font-display text-2xl font-bold">{t("auth.checkInbox")}</h1>
                <p className="mt-2 text-sm text-text-muted">{t("auth.linkSent", { email })}</p>
                <button
                  type="button"
                  onClick={() => setStatus("idle")}
                  className="mt-4 text-xs text-text-muted underline-offset-4 hover:text-text hover:underline"
                >
                  {t("auth.useDifferentEmail")}
                </button>
              </div>
            ) : (
              <>
                <h1 className="font-display text-[32px] font-bold leading-tight tracking-[-0.02em]">{t("auth.signInTitle")}</h1>
                <p className="mt-1.5 text-sm text-text-muted">{t("auth.signInSubtitle")}</p>
                <form onSubmit={onSubmit} className="mt-8 space-y-4">
                  <div>
                    <Label htmlFor="email">{t("auth.emailLabel")}</Label>
                    <Input
                      id="email"
                      ref={emailRef}
                      type="email"
                      autoComplete="email"
                      autoCapitalize="none"
                      autoCorrect="off"
                      spellCheck={false}
                      required
                      placeholder={t("auth.emailPlaceholder")}
                      value={email}
                      onChange={(e) => setEmail(e.target.value)}
                      aria-invalid={status === "error" || undefined}
                      aria-describedby={error ? "email-error" : undefined}
                    />
                  </div>
                  <div>
                      <div className="flex items-baseline justify-between gap-2">
                        <Label htmlFor="password">{t("auth.passwordLabel")}</Label>
                        <a href={FORGOT_PASSWORD_PATH} className="text-xs font-medium text-brand-primary hover:underline">
                          {t("authFlows.forgot.link")}
                        </a>
                      </div>
                      <Input
                        id="password"
                        type="password"
                        autoComplete="current-password"
                        autoCapitalize="none"
                        autoCorrect="off"
                        spellCheck={false}
                        value={password}
                        onChange={(e) => setPassword(e.target.value)}
                        aria-describedby="password-hint"
                      />
                      <p id="password-hint" className="mt-1 text-xs text-text-muted">
                        {t("auth.passwordHint")}
                      </p>
                  </div>
                  {error && (
                    <div id="email-error" role="alert" className="space-y-2 rounded-md border border-danger/30 bg-danger-soft px-3 py-2 text-xs text-danger">
                      <p>{error}</p>
                      {linkErrorKey && (
                        <button type="button" onClick={resend} className="font-semibold underline underline-offset-4">
                          {lastEmail ? t("authFlows.link.resendTo", { email: lastEmail }) : t("authFlows.link.resend")}
                        </button>
                      )}
                    </div>
                  )}
                  <Button type="submit" size="lg" className="w-full" loading={status === "loading"}>
                    {usePassword
                      ? status === "loading"
                        ? t("auth.signingIn")
                        : t("auth.signIn")
                      : status === "loading"
                        ? t("auth.sending")
                        : t("auth.sendLink")}
                  </Button>
                </form>
                {(OAUTH_GOOGLE || OAUTH_APPLE) && (
                  <div className="mt-5 space-y-2">
                    <p className="flex items-center gap-3 text-xs uppercase tracking-[0.14em] text-text-muted">
                      <span className="h-px flex-1 bg-border" aria-hidden />
                      {t("authFlows.oauth.or")}
                      <span className="h-px flex-1 bg-border" aria-hidden />
                    </p>
                    {OAUTH_GOOGLE && (
                      <Button type="button" variant="secondary" size="lg" className="w-full" disabled={status === "loading"} onClick={() => void oauth("google")}>
                        {t("authFlows.oauth.google")}
                      </Button>
                    )}
                    {OAUTH_APPLE && (
                      <Button type="button" variant="secondary" size="lg" className="w-full" disabled={status === "loading"} onClick={() => void oauth("apple")}>
                        {t("authFlows.oauth.apple")}
                      </Button>
                    )}
                  </div>
                )}
                {/* New club customers (no invitation needed): sign up and come back to the same page. */}
                {tenant.id && (
                  <p className="mt-4 text-center text-sm text-text-muted">
                    {t("entry.login.newHere")}{" "}
                    <a href={`/join${redirect ? `?next=${encodeURIComponent(redirect)}` : ""}`} className="font-medium text-brand-primary hover:underline">
                      {t("entry.login.createAccount")}
                    </a>
                  </p>
                )}
              </>
            )}
          </div>

          <p className="mt-6 text-center text-xs text-text-muted">
            {tenant.appName} · {t("auth.footer")}
          </p>
        </div>
      </main>
    </div>
  );
}
