import { ErrorState } from "@/components/ui";
import { getTranslations } from "@/lib/i18n/server";
import { getClubSettings } from "@/lib/data/settings";
import { PrivacyForm, RetentionForm } from "@/components/admin/settings-forms";
import { ExportTool } from "@/components/admin/settings-export";
import { DeletionRequests } from "@/components/admin/deletion-requests";
import { CarerConsentSettingForm } from "@/components/admin/carer-consent-setting";
import { listDeletionRequests } from "@/lib/data/privacy";
import { SignupPauseSetting } from "@/components/teams/signup-pause-setting";
import { getSignupsPaused } from "@/lib/data/team-requests";

export default async function PrivacyPage() {
  const [s, delReqs, paused] = await Promise.all([getClubSettings(), listDeletionRequests(), getSignupsPaused()]);
  if (!s) return <ErrorState title={(await getTranslations())("settingsLayout.unavailable")} message={(await getTranslations())("settingsLayout.loadFailed")} />;
  return <div className="space-y-6"><SignupPauseSetting paused={paused} /><PrivacyForm s={s} /><CarerConsentSettingForm enabled={s.privacy.carersMayConsent} /><RetentionForm s={s} /><ExportTool /><DeletionRequests requests={delReqs} /></div>;
}
