import * as React from "react";
import { Badge } from "@/components/ui";
import type { Translator } from "@/lib/i18n/translator";
import { requestChip } from "./view";
import type { PlayerRequestStatus } from "./types";

/** Status chip of a camp / PT request ("Waiting for your parent", "Confirmed"). Never an amount. */
export function RequestStatusChip({ status, t, label }: { status: PlayerRequestStatus; t: Translator; label?: string }) {
  const chip = requestChip(status);
  const text = t.dynamic(chip.key);
  return (
    <Badge tone={chip.tone} dot data-status={status} aria-label={label ? `${label}: ${text}` : undefined}>
      {text}
    </Badge>
  );
}
