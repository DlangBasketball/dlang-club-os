import { ErrorState } from "@/components/ui";
import { getTranslations } from "@/lib/i18n/server";
import { getClubSettings } from "@/lib/data/settings";
import { ClubProfileForm } from "@/components/admin/settings-forms";

export default async function ClubProfilePage() {
  const s = await getClubSettings();
  if (!s) return <ErrorState title={(await getTranslations())("settingsLayout.unavailable")} message={(await getTranslations())("settingsLayout.loadFailed")} />;
  return <ClubProfileForm s={s} />;
}
