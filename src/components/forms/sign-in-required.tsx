"use client";

import * as React from "react";
import { usePathname } from "next/navigation";
import { useT } from "@/lib/i18n/client";
import { isSafeNextPath } from "@/lib/auth/safe-next";

/**
 * Shown when a public form is refused with SIGN_IN_REQUIRED (the e-mail
 * belongs to a family that has an account): a sign-in link that returns to
 * this same page, where the signed-in path reuses the family and children.
 */
export function SignInRequiredLink({ className }: { className?: string }) {
  const t = useT();
  const pathname = usePathname() ?? "/";
  const [back, setBack] = React.useState(pathname);
  React.useEffect(() => {
    const here = `${window.location.pathname}${window.location.search}`;
    setBack(isSafeNextPath(here) ? here : pathname);
  }, [pathname]);
  return (
    <a
      href={`/login?redirect=${encodeURIComponent(back)}`}
      className={className ?? "ml-1 font-medium text-maroon underline underline-offset-2 hover:no-underline"}
    >
      {t("registration.errors.signInLink")}
    </a>
  );
}
