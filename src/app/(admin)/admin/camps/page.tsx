import { redirect } from "next/navigation";

/**
 * /admin/camps has no screen of its own (camps are programmes of kind "camp";
 * /admin/camps/* holds approvals and the basket). The Upgrades "Open" link and
 * any old bookmark land on the camp view of the programme list (UX-02).
 */
export default function AdminCampsIndex() {
  redirect("/admin/programs?kind=camp");
}
