import Link from "next/link";
import {requireAccountProfile} from "@/lib/account";
import {getCookieLocale,resolveProfileLocale} from "@/lib/i18n/server";
import {readOwnOffers} from "@/lib/reconciliationServer";
import {choices,type Choice,type Offer} from "@/lib/reconciliationContract";
import {chooseReconciliationAction} from "./actions";
export const dynamic="force-dynamic";
const labels={
 cs:{alternative_at:"Použít jiné AT a zachovat benefity",replacement_payment:"Domluvit náhradní platbu",unwind_review:"Požádat o posouzení navrácení benefitů",
 awaiting_choice:"Čeká na vaše rozhodnutí",recorded:"Rozhodnutí zaznamenáno",stale:"Nabídka již není aktuální",closed:"Ekonomicky uzavřeno"},
 en:{alternative_at:"Use other AT to retain benefits",replacement_payment:"Arrange a replacement payment",unwind_review:"Request review of benefit reversal",
 awaiting_choice:"Awaiting your decision",recorded:"Choice recorded",stale:"Offer is no longer current",closed:"Economic case resolved"},
};
function OfferCard({offer:f,available,locale}:{offer:Offer;available:number;locale:"cs"|"en"}){
 const cs=locale==="cs";const t=labels[locale];
 const money=f.replacementMinor===null?null:new Intl.NumberFormat(cs?"cs-CZ":"en-GB",{style:"currency",currency:f.currency}).format(f.replacementMinor/100);
 function allowed(c:Choice){return c==="alternative_at"?f.consumed>0&&available>=f.consumed:c==="replacement_payment"?money!==null:true;}
 return <article className="artales-account-card">
 <p className="artales-account-card__label">{t[f.status]} · {cs?"Nabídka":"Offer"} {f.version}</p>
 <h2>{cs?"Vypořádání platby":"Payment reconciliation"}</h2>
 <p>{cs?"Původní emise":"Original issuance"}: {f.issued} AT · {cs?"blokováno":"held"} {f.held} AT · {cs?"již odečteno":"already reversed"} {f.reversed} AT · {cs?"čerpaná hodnota":"consumed value"} {f.consumed} AT</p>
 <p>{cs?"Doložené historické nároky":"Documented historical benefits"}: {f.books} {cs?"odemčení knih":"book unlocks"}, {f.memberships} {cs?"členství":"membership periods"}, {f.memberBooks} {cs?"členských odemčení":"membership unlocks"}.</p>
 {f.choice?<p>{cs?"Zaznamenaná volba":"Recorded choice"}: {t[f.choice]}. {cs?"Samotná volba neprovádí ekonomický zásah.":"The choice itself performs no economic action."}</p>:null}
 {f.status==="awaiting_choice"?<><p>{cs?"Disponibilní AT":"Available AT"}: {available}</p>
 {choices.map(c=><form action={chooseReconciliationAction} key={c} className="artales-account-actions">
   <input type="hidden" name="offer_id" value={f.id}/><input type="hidden" name="choice" value={c}/>
   <p><strong>{t[c]}</strong></p>
   <p>{c==="alternative_at"?(cs?`Souhlas s použitím ${f.consumed} jiných AT na čerpanou hodnotu; zbývající sporné AT nebudou zachovány.`:`Consent to use ${f.consumed} other AT for consumed value; remaining disputed AT will not be retained.`):
    c==="replacement_payment"?(money?(cs?`Navržená náhradní platba ${money}. Vyčkejte na pokyny ARTales; neplaťte pouze na základě této zprávy.`:`Proposed replacement payment ${money}. Wait for ARTales instructions before paying.`):(cs?"Částka vyžaduje ruční posouzení.":"Amount requires manual review.")):
    (cs?"Požadavek na individuální posouzení dotčených nároků, nikoli automatická ztráta přístupu.":"Request an individual review of affected benefits, not automatic loss of access.")}</p>
   {allowed(c)?<><label><input type="checkbox" name="confirmed" value="yes" required/> {cs?"Potvrzuji tuto konkrétní volbu.":"I confirm this specific choice."}</label><button className="artales-button-secondary" type="submit">{cs?"Zaznamenat rozhodnutí":"Record choice"}</button></>:<p>{cs?"Tato možnost nyní není dostupná.":"This option is currently unavailable."}</p>}
 </form>)}</>:null}
 </article>;
}
export default async function ReconciliationPage({searchParams}:{searchParams?:Promise<Record<string,string|string[]|undefined>>}){
 const profile=await requireAccountProfile();const locale=resolveProfileLocale(profile,await getCookieLocale());const cs=locale==="cs";
 const params=(await searchParams)??{};const offset=typeof params.offset==="string"&&/^\d+$/.test(params.offset)?Math.min(1000000,Number(params.offset)):0;
 let data:Awaited<ReturnType<typeof readOwnOffers>>|null=null;try{data=await readOwnOffers(offset);}catch{/* unknown is not no offers */}
 return <section className="artales-account-page"><p><Link href="/account/inbox">Inbox</Link></p>
 <h1>{cs?"Vypořádání plateb":"Payment reconciliation"}</h1>
 <p>{cs?"Zvolte možnost řešení. Zaznamenání rozhodnutí neznamená provedený odečet, platbu nebo změnu přístupu.":"Choose a resolution option. Recording a choice does not mean a debit, payment or access change has occurred."}</p>
 {params.error?<p role="alert">{cs?"Rozhodnutí nebylo potvrzeno. Ověřte aktuální nabídku.":"Choice was not confirmed. Check the current offer."}</p>:null}
 {!data?<p role="alert">{cs?"Nabídky nejsou dostupné.":"Offers unavailable."}</p>:<>
 <p>{cs?"Čeká na rozhodnutí":"Awaiting choice"}: {data.pending}</p>
 {data.offers.length===0?<p>{cs?"Na této stránce nejsou nabídky.":"No offers on this page."}</p>:data.offers.map(f=><OfferCard key={f.id} offer={f} available={data.available} locale={locale}/>)}
 {offset>0?<Link href={`/account/inbox/reconciliation?offset=${Math.max(0,offset-20)}`}>{cs?"Předchozí":"Previous"}</Link>:null}
 {offset+20<data.total?<Link href={`/account/inbox/reconciliation?offset=${offset+20}`}>{cs?"Další":"Next"}</Link>:null}
 </>}
 </section>;
}
