import Link from "next/link";
import { LifeBuoy, Mail, Receipt, CalendarClock, ShieldCheck } from "lucide-react";
import { PageHeader, Card, CardHeader, CardTitle, CardBody } from "@/components/ui";
import { getClubContactEmail } from "@/lib/data/settings";
import { getTranslations } from "@/lib/i18n/server";

const FAQ = ["pay", "medical", "book", "data"] as const;

export default async function ParentSupportPage() {
  const [email, t] = await Promise.all([getClubContactEmail(), getTranslations()]);
  const faq = FAQ.map((k) => ({ q: t(`parentSupport.faq.${k}Q`), a: t(`parentSupport.faq.${k}A`) }));
  return (
    <div className="animate-fade-up space-y-6">
      <PageHeader title={t("parentSupport.title")} description={t("parentSupport.description")} />
      <Card>
        <CardHeader><CardTitle className="flex items-center gap-2"><Mail className="h-4 w-4 text-maroon" /> {t("parentSupport.contactTitle")}</CardTitle></CardHeader>
        <CardBody className="space-y-1 text-sm text-ink-2">
          {email && <p>{t("parentSupport.emailLabel")} <a href={`mailto:${email}`} className="text-maroon hover:underline">{email}</a></p>}
          <p>{t("parentSupport.replyTime")}</p>
        </CardBody>
      </Card>
      <Card>
        <CardHeader><CardTitle className="flex items-center gap-2"><LifeBuoy className="h-4 w-4" /> {t("parentSupport.faqTitle")}</CardTitle></CardHeader>
        <CardBody className="divide-y divide-line-soft">
          {faq.map((f, i) => (
            <div key={i} className="py-3 first:pt-0 last:pb-0">
              <p className="text-sm font-medium text-ink">{f.q}</p>
              <p className="mt-1 text-sm text-ink-3">{f.a}</p>
            </div>
          ))}
        </CardBody>
      </Card>
      <div className="grid grid-cols-3 gap-3">
        <Link href="/parent/invoices"><Card className="transition active:scale-95 hover:border-maroon/40"><CardBody className="flex flex-col items-center gap-2 py-4 text-center"><Receipt className="h-5 w-5 text-maroon" /><span className="text-xs text-ink-2">{t("parentSupport.linkInvoices")}</span></CardBody></Card></Link>
        <Link href="/parent/bookings"><Card className="transition active:scale-95 hover:border-maroon/40"><CardBody className="flex flex-col items-center gap-2 py-4 text-center"><CalendarClock className="h-5 w-5 text-maroon" /><span className="text-xs text-ink-2">{t("parentSupport.linkBookings")}</span></CardBody></Card></Link>
        <Link href="/parent/documents"><Card className="transition active:scale-95 hover:border-maroon/40"><CardBody className="flex flex-col items-center gap-2 py-4 text-center"><ShieldCheck className="h-5 w-5 text-maroon" /><span className="text-xs text-ink-2">{t("parentSupport.linkConsents")}</span></CardBody></Card></Link>
      </div>
    </div>
  );
}
