import Link from "next/link";
import { randomUUID } from "node:crypto";
import { getCookieLocale } from "@/lib/i18n/server";
import { getCurrentProfile } from "@/lib/auth";
import { WITHDRAWAL_WEB_OPEN } from "@/lib/withdrawalContract";
import { withdrawalNoticeHref } from "@/lib/purchaseContact";
import { isInboxId } from "@/lib/inboxContract";
import { InfoPage } from "../info";
import WithdrawalForm from "./WithdrawalForm";
export const dynamic = "force-dynamic";
export default async function WithdrawalPage({searchParams}:{searchParams:Promise<{order?:string}>}) {
  const locale=await getCookieLocale(), cs=locale==="cs";
  const params=await searchParams;
  const profile=WITHDRAWAL_WEB_OPEN ? await getCurrentProfile() : null;
  return <InfoPage current="purchases" locale={locale}><h2>{cs ? "Odstoupit od smlouvy" : "Withdraw from a contract"}</h2>
    {WITHDRAWAL_WEB_OPEN ? <WithdrawalForm requestId={randomUUID()} locale={cs?"cs":"en"} name={profile?.display_name??""} email={profile?.email??""} contract={isInboxId(params.order)?params.order:""}/> : <p>{cs ? "Oznámení o odstoupení můžete odeslat e-mailem. Online formulář zatím není v provozu." : "You can send a withdrawal notice by email. The online form is not active yet."}</p>}
    <p><a className="artales-info-action" href={withdrawalNoticeHref(locale)}>{cs ? "Připravit oznámení e-mailem" : "Prepare notice by email"}</a></p>
    <p><Link href="/legal/purchases">{cs ? "Informace o nákupech a reklamacích" : "Purchase and complaint information"}</Link></p>
  </InfoPage>;
}
