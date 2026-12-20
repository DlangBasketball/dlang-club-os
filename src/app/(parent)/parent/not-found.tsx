import { NotFoundView } from "@/components/system/not-found-view";

/** notFound() inside the parent area: translated 404 that leads back to the parent home (UX-03). */
export default function ParentNotFound() {
  return <NotFoundView areaHome="/parent" />;
}
