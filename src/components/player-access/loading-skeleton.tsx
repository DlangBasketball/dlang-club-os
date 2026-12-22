import { Skeleton } from "@/components/ui";

/** Loading state of the player-access pages (mobile first). */
export function PlayerAccessSkeleton() {
  return (
    <div className="animate-fade-up space-y-4" aria-busy="true">
      <div className="space-y-2"><Skeleton className="h-4 w-24" /><Skeleton className="h-8 w-56" /></div>
      <Skeleton className="h-28 w-full rounded-xl" />
      <Skeleton className="h-40 w-full rounded-xl" />
      <Skeleton className="h-24 w-full rounded-xl" />
    </div>
  );
}
