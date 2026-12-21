import * as React from "react";
import Link from "next/link";
import { ChevronRight } from "lucide-react";
import { cn } from "@/lib/utils";

/**
 * Section card of the athletic template (parent / player apps): condensed
 * uppercase title with an optional icon on the left, an optional link on the
 * right ("Calendar", "All games"), then the content. Theme tokens only.
 */
export function SectionCard({
  title,
  icon,
  link,
  actions,
  children,
  className,
  bodyClassName,
  as: Tag = "section",
}: {
  title?: React.ReactNode;
  icon?: React.ReactNode;
  link?: { href: string; label: React.ReactNode } | null;
  /** Free-form right-side content (used instead of / next to the link). */
  actions?: React.ReactNode;
  children?: React.ReactNode;
  className?: string;
  bodyClassName?: string;
  as?: "section" | "div" | "article";
}) {
  const label = typeof title === "string" ? title : undefined;
  const hasHeader = title || link || actions;
  return (
    <Tag aria-label={Tag === "div" ? undefined : label} className={cn("section-card", className)}>
      {hasHeader && (
        <div className="flex min-h-[3.25rem] items-center justify-between gap-3 px-5 pt-3">
          {title ? (
            <h2 className="section-title flex min-w-0 items-center gap-2">
              {icon && <span aria-hidden className="shrink-0 text-brand-primary [&>svg]:h-5 [&>svg]:w-5">{icon}</span>}
              <span className="min-w-0 truncate">{title}</span>
            </h2>
          ) : <span />}
          {(link || actions) && (
            <div className="flex shrink-0 items-center gap-2">
              {actions}
              {link && (
                <Link href={link.href as never} className="section-link">
                  {link.label} <ChevronRight className="h-4 w-4" aria-hidden />
                </Link>
              )}
            </div>
          )}
        </div>
      )}
      {children !== undefined && children !== null && (
        <div className={cn("px-5 pb-5", hasHeader ? "pt-2" : "pt-5", bodyClassName)}>{children}</div>
      )}
    </Tag>
  );
}
