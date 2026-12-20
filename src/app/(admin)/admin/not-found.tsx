import { NotFoundView } from "@/components/system/not-found-view";

/** notFound() inside the admin area: translated 404 that leads back to the admin home (UX-03). */
export default function AdminNotFound() {
  return <NotFoundView areaHome="/admin" />;
}
