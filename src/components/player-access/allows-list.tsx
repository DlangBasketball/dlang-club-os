import { CalendarCheck, Ban, MessageSquare, Tent } from "lucide-react";
import { getTranslations } from "@/lib/i18n/server";

/**
 * "What the player account allows": the consent summary shown before every
 * approval (pairing, in-app approve, e-mail link). Server component.
 */
export async function AllowsList({ messaging = true, requests = true }: { messaging?: boolean; requests?: boolean }) {
  const t = await getTranslations();
  const rows = [
    { icon: <CalendarCheck />, text: t("playerAccess.common.allows.schedule") },
    ...(requests ? [{ icon: <Tent />, text: t("playerAccess.common.allows.requests") }] : []),
    ...(messaging ? [{ icon: <MessageSquare />, text: t("playerAccess.common.allows.messages") }] : []),
    { icon: <Ban />, text: t("playerAccess.common.allows.noMoney") },
  ];
  return (
    <ul className="space-y-2" aria-label={t("playerAccess.common.allowsTitle")}>
      {rows.map((r, i) => (
        <li key={i} className="flex items-start gap-2.5 text-sm text-text-secondary">
          <span aria-hidden className="mt-0.5 shrink-0 text-brand-primary [&>svg]:h-4 [&>svg]:w-4">{r.icon}</span>
          <span>{r.text}</span>
        </li>
      ))}
    </ul>
  );
}
