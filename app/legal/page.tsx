import { getCookieLocale } from "@/lib/i18n/server";
import { InfoCards, InfoPage, infoMetadata } from "./info";

export const dynamic = "force-dynamic";
export const generateMetadata = () => infoMetadata("overview");

export default async function LegalIndexPage() {
  const locale = await getCookieLocale();
  return (
    <InfoPage current="overview" locale={locale}>
      <InfoCards locale={locale} />
    </InfoPage>
  );
}
