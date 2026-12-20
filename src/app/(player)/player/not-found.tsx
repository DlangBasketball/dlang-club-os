import { NotFoundView } from "@/components/system/not-found-view";

/** notFound() inside the player area: translated 404 that leads back to the player home (UX-03). */
export default function PlayerNotFound() {
  return <NotFoundView areaHome="/player" />;
}
