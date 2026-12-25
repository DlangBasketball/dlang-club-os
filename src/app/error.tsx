"use client";

import { RouteError } from "@/components/ui/route-error";

/**
 * Error boundary for every route without its own error.tsx (public pages:
 * register, club, shop, book, signup, legal, onboarding...). Translated and
 * with a retry button (UX-27). Errors in the root layout itself are handled
 * by global-error.tsx.
 */
export default function RootError(props: { error: Error & { digest?: string }; reset: () => void }) {
  return (
    <main className="mx-auto max-w-3xl px-4">
      <RouteError {...props} />
    </main>
  );
}
