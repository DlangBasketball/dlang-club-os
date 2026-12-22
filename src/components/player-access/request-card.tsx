"use client";

import * as React from "react";
import Link from "next/link";
import { useRouter } from "next/navigation";
import { CalendarDays, Check, CreditCard, X } from "lucide-react";
import { Badge, Button, Label, Textarea } from "@/components/ui";
import { useT } from "@/lib/i18n/client";
import { approvePlayerRequest, declinePlayerRequest } from "./actions";

export type RequestCardData = {
  id: string;
  child: string;
  status: "pending" | "accepted" | "declined" | "expired" | "revoked";
  heldUntil: string | null;
  /** Already formatted on the server (club locale / time zone / record currency). */
  items: { kind: "camp" | "training"; title: string; when: string | null; price: string | null }[];
  total: string | null;
  forms: { key: string; title: string; version: number; required: boolean }[];
  /** Approved: the family invoice to pay (server data; survives the refresh). */
  payPath?: string | null;
  /** Booked by the child under the self-booking rule (109900): no decision needed. */
  selfBooked?: boolean;
  athleteId?: string;
};

const TONE = { pending: "warning", accepted: "success", declined: "neutral", expired: "neutral", revoked: "neutral" } as const;
const STATUS_KEY = { pending: "awaiting", accepted: "approved", declined: "declined", expired: "expired", revoked: "cancelled" } as const;

/**
 * One camp / PT request from a child (spec S5/S6, guardian side): price for
 * the guardian only, approve (ticking the activity's consents) then pay the
 * family invoice through the normal invoice page (card / TWINT / QR-bill), or
 * decline with an optional note to the child.
 */
export function RequestCard({ r }: { r: RequestCardData }) {
  const t = useT();
  const router = useRouter();
  const [keys, setKeys] = React.useState<string[]>([]);
  const [busy, setBusy] = React.useState<"approve" | "decline" | null>(null);
  const [msg, setMsg] = React.useState<{ ok: boolean; text: string } | null>(null);
  const [approvedPath, setPayPath] = React.useState<string | null>(null);
  // After approval the refresh moves this request into the history (a new
  // card instance): the server's pay path keeps the "Pay the invoice" button.
  const payPath = approvedPath ?? r.payPath ?? null;
  const [declining, setDeclining] = React.useState(false);
  const [note, setNote] = React.useState("");
  const id = React.useId();
  const missing = r.forms.some((f) => f.required && !keys.includes(f.key));
  const toggle = (k: string) => setKeys((x) => (x.includes(k) ? x.filter((y) => y !== k) : [...x, k]));
  const open = r.status === "pending" && !payPath;

  async function approve() {
    setBusy("approve"); setMsg(null);
    const res = await approvePlayerRequest(r.id, keys);
    setBusy(null);
    if (res.ok) {
      setMsg({ ok: true, text: t("playerAccess.requests.approved") });
      setPayPath(res.data.payPath);
      router.refresh();
    } else setMsg({ ok: false, text: res.error });
  }
  async function decline() {
    if (!window.confirm(t("playerAccess.requests.declineConfirm"))) return;
    setBusy("decline"); setMsg(null);
    const res = await declinePlayerRequest(r.id, note.trim() || null);
    setBusy(null);
    setMsg({ ok: res.ok, text: res.ok ? t("playerAccess.requests.declined") : res.error });
    if (res.ok) router.refresh();
  }

  return (
    <article className="section-card p-5" aria-labelledby={`${id}-h`} data-testid={`request-${r.id}`}>
      <div className="flex items-start justify-between gap-3">
        <div className="min-w-0">
          <div className="text-[11px] font-medium uppercase tracking-[0.12em] text-brand-primary">{r.child}</div>
          <h3 id={`${id}-h`} className="mt-0.5 text-base font-semibold text-text">
            {t(`playerAccess.requests.kind.${r.items[0]?.kind ?? "camp"}`)}
          </h3>
        </div>
        {r.selfBooked ? (
          <Badge tone="info" data-testid="self-booked-badge">{t("playerAccess.selfBooking.badge")}</Badge>
        ) : (
          <Badge tone={payPath ? "success" : TONE[r.status]}>{t(`playerAccess.requests.status.${payPath ? "approved" : STATUS_KEY[r.status]}`)}</Badge>
        )}
      </div>
      {r.selfBooked && (
        <p className="mt-2 text-sm text-text-secondary" data-testid="self-booked-note">
          {t("playerAccess.selfBooking.requestNote", { child: r.child })}{" "}
          {r.athleteId && <Link href={`/parent/children/${r.athleteId}/player`} className="text-brand-primary hover:underline">{t("playerAccess.selfBooking.manage")}</Link>}
        </p>
      )}

      <ul className="mt-3 space-y-2">
        {r.items.map((it, i) => (
          <li key={i} className="flex items-start gap-2 text-sm text-text">
            <CalendarDays className="mt-0.5 h-4 w-4 shrink-0 text-text-muted" aria-hidden />
            <span className="min-w-0 flex-1">
              <span className="font-medium">{it.title}</span>
              {it.when && <span className="block text-text-muted">{it.when}</span>}
            </span>
            {it.price && <span className="shrink-0 font-mono text-sm text-text">{it.price}</span>}
          </li>
        ))}
      </ul>
      {r.total && r.items.length > 1 && (
        <div className="mt-2 flex justify-between border-t border-border-soft pt-2 text-sm">
          <span className="text-text-muted">{t("playerAccess.requests.price")}</span>
          <span className="font-mono font-semibold text-text">{r.total}</span>
        </div>
      )}
      {open && r.heldUntil && <p className="mt-2 text-xs text-text-muted">{t("playerAccess.requests.heldUntil", { when: r.heldUntil })}</p>}

      {open && r.forms.length > 0 && (
        <fieldset className="mt-4 space-y-2">
          <legend className="text-sm font-semibold text-text">{t("playerAccess.requests.forms")}</legend>
          {r.forms.map((f) => (
            <label key={f.key} className="flex min-h-11 cursor-pointer items-start gap-3 rounded-md border border-border p-3 text-sm text-text">
              <input type="checkbox" className="mt-0.5 h-5 w-5 shrink-0 accent-[var(--red-primary)]" checked={keys.includes(f.key)} onChange={() => toggle(f.key)} />
              <span className="flex-1">{f.title}{" "}
                <Badge tone={f.required ? "warning" : "neutral"}>{f.required ? t("playerAccess.requests.required") : t("playerAccess.requests.optional")}</Badge>
              </span>
            </label>
          ))}
        </fieldset>
      )}

      <p aria-live="polite" role={msg && !msg.ok ? "alert" : undefined} className={msg ? (msg.ok ? "mt-3 text-sm text-success" : "mt-3 text-sm text-danger") : "sr-only"}>{msg?.text ?? ""}</p>

      {payPath && (
        <div className="mt-3 space-y-2">
          <Link href={payPath} className="block"><Button size="lg" className="w-full" data-testid="pay-invoice"><CreditCard className="h-4 w-4" aria-hidden /> {t("playerAccess.requests.payNow")}</Button></Link>
          <p className="text-xs text-text-muted">{t("playerAccess.requests.payHint")}</p>
        </div>
      )}

      {open && (
        <div className="mt-4 space-y-3">
          <Button type="button" size="lg" className="w-full" onClick={() => void approve()} loading={busy === "approve"} disabled={missing || busy !== null} data-testid="approve-request">
            <Check className="h-4 w-4" aria-hidden /> {r.total ? t("playerAccess.requests.approvePay") : t("playerAccess.requests.approve")}
          </Button>
          {r.total && <p className="text-xs text-text-muted">{t("playerAccess.requests.payHint")}</p>}
          {missing && <p className="text-xs text-text-muted">{t("playerAccess.requests.requiredHint")}</p>}
          {!declining ? (
            <Button type="button" variant="ghost" className="w-full" onClick={() => setDeclining(true)} disabled={busy !== null} data-testid="decline-open">
              <X className="h-4 w-4" aria-hidden /> {t("playerAccess.requests.decline")}
            </Button>
          ) : (
            <div className="space-y-2 rounded-md border border-border p-3">
              <Label htmlFor={`${id}-note`}>{t("playerAccess.requests.declineNote", { child: r.child })}</Label>
              <Textarea id={`${id}-note`} value={note} maxLength={500} onChange={(e) => setNote(e.target.value)} className="min-h-[64px]" />
              <div className="flex flex-wrap gap-2">
                <Button type="button" variant="danger" onClick={() => void decline()} loading={busy === "decline"} disabled={busy !== null} data-testid="decline-confirm">
                  {t("playerAccess.requests.decline")}
                </Button>
                <Button type="button" variant="ghost" onClick={() => setDeclining(false)} disabled={busy !== null}>{t("playerAccess.requests.cancel")}</Button>
              </div>
            </div>
          )}
        </div>
      )}
    </article>
  );
}
