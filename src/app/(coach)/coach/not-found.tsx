import { NotFoundView } from "@/components/system/not-found-view";

/** notFound() inside the coach area: translated 404 that leads back to the coach home (UX-03). */
export default function CoachNotFound() {
  return <NotFoundView areaHome="/coach" />;
}
