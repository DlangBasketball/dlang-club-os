import Link from "next/link";
import { getSessionUser } from "@/lib/auth/get-user";
import { homeForRoles } from "@/lib/auth/roles";
import { COUNTRIES, PLATFORM_NAME, TRIAL_DAYS } from "@/lib/platform/catalog";
import { SALES_EMAIL, getSignupPlans, platformPrivacyHref } from "@/lib/platform/signup-data";
import { issueDemoFormToken } from "@/lib/platform/demo-request-token";
import { SignupForm } from "./signup-form";
import { getTranslations } from "@/lib/i18n/server";
import { canUseSignup } from "@/lib/platform/signup-gate";
import { listSportPackCatalogue } from "@/lib/data/sport-packs";
import { DemoRequestForm } from "@/components/platform/demo-request-form";

export const dynamic = "force-dynamic";

/**
 * Public club self-signup. Signed-out visitors confirm their email with a
 * magic link first (then finish on /signup/complete); a signed-in account that
 * doesn't belong to any club yet can create its organization right away.
 */
export default async function SignupPage() {
  // Signup gate (migration 20250420108700): closed by default -> "Book a demo".
  if (!(await canUseSignup())) return <BookDemo />;
  const [user, plans, t] = await Promise.all([getSessionUser(), getSignupPlans(), getTranslations()]);
  const isMember = Boolean(user && user.roles.length > 0);

  return (
    <div className="animate-fade-up space-y-8 pt-4">
      <div>
        <h1 className="font-display text-3xl font-semibold sm:text-4xl">{t("signupPage.headline")}</h1>
        <p className="mt-3 max-w-xl text-ink-2">
          {t("signupPage.intro", { days: TRIAL_DAYS })}
        </p>
      </div>

      <div className="rounded-lg border border-line bg-surface p-6 shadow-lg sm:p-8">
        {isMember ? (
          <div className="space-y-3 text-sm text-ink-2">
            <p>
              {t("signupPage.signedInAs", { email: user!.email ?? "", platform: PLATFORM_NAME })}
            </p>
            <p>{t("signupPage.another")}</p>
            <div className="flex gap-3 pt-2">
              <Link
                href={homeForRoles(user!.roles) as never}
                className="rounded border border-line px-4 py-2 text-ink hover:border-maroon/60"
              >
                {t("signupPage.goToClub")}
              </Link>
              <form action="/auth/signout" method="post">
                <button type="submit" className="rounded px-4 py-2 text-ink-3 hover:text-danger">
                  {t("signupPage.signOut")}
                </button>
              </form>
            </div>
          </div>
        ) : (
          <SignupForm
            mode={user ? "direct" : "email"}
            plans={plans}
            email={user?.email}
            initial={{ fullName: user?.fullName && user.fullName !== user.email ? user.fullName : "" }}
            salesEmail={SALES_EMAIL}
          />
        )}
      </div>

      <p className="text-center text-xs text-ink-3">
        {t("signupPage.footer")}{" "}
        <Link href="/login" className="text-ink-2 underline-offset-2 hover:underline">
          {t("signupPage.signIn")}
        </Link>
      </p>
    </div>
  );
}

/** Shown instead of the signup form while self-serve signup is closed. */
async function BookDemo() {
  const [t, packs, privacyHref] = await Promise.all([getTranslations(), listSportPackCatalogue(), platformPrivacyHref()]);
  return (
    <div className="animate-fade-up space-y-8 pt-4">
      <div>
        <h1 className="font-display text-3xl font-semibold sm:text-4xl">{t("signupGate.demo.headline")}</h1>
        <p className="mt-3 max-w-xl text-ink-2">{t("signupGate.demo.intro", { platform: PLATFORM_NAME })}</p>
      </div>
      <div className="rounded-lg border border-line bg-surface p-6 shadow-lg sm:p-8">
        <DemoRequestForm
          sports={packs.map((p) => ({ code: p.code, name: p.name }))}
          countries={COUNTRIES.map((c) => c.code)}
          renderedToken={issueDemoFormToken()}
          privacyHref={privacyHref}
        />
      </div>
      <p className="text-center text-xs text-ink-3">
        {t("signupGate.demo.footer")}{" "}
        <Link href="/login" className="text-ink-2 underline-offset-2 hover:underline">
          {t("signupPage.signIn")}
        </Link>
      </p>
    </div>
  );
}
