import * as React from "react";
import Link from "next/link";
import { cn } from "@/lib/utils";

/**
 * One event line of the athletic template: date badge, bold title, muted
 * meta line ("Training 18:30–20:00 · Hall"), optional right-side action and
 * optional content below (RSVP summary, pills). Works in server and client
 * components (no hooks).
 */
export function EventRow({
  badge,
  title,
  meta,
  action,
  href,
  muted,
  children,
  className,
}: {
  badge?: React.ReactNode;
  title: React.ReactNode;
  meta?: React.ReactNode;
  action?: React.ReactNode;
  /** Makes the title a link (the action stays a separate control). */
  href?: string;
  /** Cancelled / past: struck-through title, lower emphasis. */
  muted?: boolean;
  children?: React.ReactNode;
  className?: string;
}) {
  return (
    <div className={cn("space-y-2.5", className)}>
      <div className="flex items-center gap-3.5">
        {badge}
        <div className="min-w-0 flex-1">
          <p className={cn("line-clamp-2 text-base font-bold leading-snug", muted ? "text-text-muted line-through" : "text-text")}>
            {href ? <Link href={href as never} className="hover:underline">{title}</Link> : title}
          </p>
          {meta && <p className="truncate text-sm text-text-muted">{meta}</p>}
        </div>
        {action && <div className="shrink-0">{action}</div>}
      </div>
      {children}
    </div>
  );
}

/** Divided list of EventRows inside a SectionCard. */
export function EventList({ children, className }: { children: React.ReactNode; className?: string }) {
  return <ul className={cn("divide-y divide-border-soft [&>li]:py-3.5 [&>li:first-child]:pt-1 [&>li:last-child]:pb-0", className)}>{children}</ul>;
}
