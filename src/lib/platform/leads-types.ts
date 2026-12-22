/** Statuses offered in the leads inbox (the database also accepts "qualified"). */
export const LEAD_STATUSES = ["new", "contacted", "closed"] as const;
export type LeadStatus = (typeof LEAD_STATUSES)[number];

export type PlatformLeadRow = {
  id: string;
  created_at: string;
  organization: string;
  sport: string | null;
  country: string | null;
  athletes_band: string | null;
  name: string;
  email: string;
  phone: string | null;
  role_title: string | null;
  message: string | null;
  status: "new" | "contacted" | "qualified" | "closed";
  closed_at: string | null;
  anonymised_at: string | null;
};
