import { ScopedI18nProvider } from "@/lib/i18n/scoped-provider";

/**
 * Player route group: only the client catalog (PERF-05). The app shell and
 * the role gate live in player/(app)/layout.tsx, so the device pairing page
 * (/player/pair, works signed out) and the account state page
 * (/player/pending) render without them.
 */
export default function PlayerGroupLayout({ children }: { children: React.ReactNode }) {
  return <ScopedI18nProvider scope="player">{children}</ScopedI18nProvider>;
}
