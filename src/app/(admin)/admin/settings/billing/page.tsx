import { ErrorState } from "@/components/ui";
import { getTranslations } from "@/lib/i18n/server";
import { getClubSettings } from "@/lib/data/settings";
import { PaymentInstructionsForm, InvoiceSettingsForm, TaxForm } from "@/components/admin/settings-forms";

export default async function BillingPage() {
  const s = await getClubSettings();
  if (!s) return <ErrorState title={(await getTranslations())("settingsLayout.unavailable")} message={(await getTranslations())("settingsLayout.loadFailed")} />;
  return <div className="space-y-6"><PaymentInstructionsForm s={s} /><InvoiceSettingsForm s={s} /><TaxForm s={s} /></div>;
}
