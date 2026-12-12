import Link from "next/link";
import {requireAccountProfile} from "@/lib/account";
import {getCookieLocale,resolveProfileLocale} from "@/lib/i18n/server";
import {readOwnOffers} from "@/lib/reconciliationServer";
import {choices,type Choice,type Offer} from "@/lib/reconciliationContract";
import {chooseReconciliationAction} from "./actions";
export const dynamic="force-dynamic";
const labels={
 cs:{alternative_at:"Použít jiné AT",replacement_payment:"Zaplatit znovu",unwind_review:"Zrušit dotčené nákupy",
 awaiting_choice:"Čeká na vaše rozhodnutí",recorded:"Čeká na potvrzení ARTales",stale:"Čeká na aktualizaci",closed:"Platba vyřešena"},
 en:{alternative_at:"Use other AT",replacement_payment:"Make a new payment",unwind_review:"Cancel affected purchases",
 awaiting_choice:"Awaiting your decision",recorded:"Awaiting ARTales confirmation",stale:"Awaiting an update",closed:"Payment resolved"},
};
function OfferCard({offer:f,available,locale}:{offer:Offer;available:number;locale:"cs"|"en"}){
 const cs=locale==="cs";const t=labels[locale];
 const money=f.replacementMinor===null?null:new Intl.NumberFormat(cs?"cs-CZ":"en-GB",{style:"currency",currency:f.currency}).format(f.replacementMinor/100);
 function allowed(c:Choice){return c==="alternative_at"?f.alternativeSupported&&f.consumed>0&&f.alternativeAvailable>=f.consumed:c==="replacement_payment"?money!==null:true;}
 return <article className="artales-account-card">
 <p className="artales-account-card__label">{f.commercialLoss?(cs?"Případ uzavřen":"Issue closed"):t[f.status]} · {cs?"Platba":"Payment"}</p>
 <h2>{cs?"Problém s platbou":"Payment issue"}</h2>
 <p>{cs?"Původně připsáno":"Originally added"}: {f.issued} AT · {cs?"Použito":"Used"}: {f.consumed} AT</p>
 {f.status!=="closed"&&f.held>0?<p>{cs?`${f.held} AT je dočasně nedostupných kvůli této platbě.`:`${f.held} AT is temporarily unavailable because of this payment.`}</p>:null}
 {f.reversed>0?<p>{cs?`${f.reversed} nepoužitých AT bylo odečteno.`:`${f.reversed} unused AT was removed.`}</p>:null}
 {f.commercialLoss?<p>{cs?"Za skončené členství po vás nebudeme požadovat doplatek. Knihy a členská odemčení z tohoto členství vám zůstávají.":"We will not ask you to pay again for the expired membership. You keep the books and member unlocks from that membership."}</p>:null}
 {f.creditFollowup?<p>{cs?`Použili jsme ${f.creditFollowup.settledAtCredit} AT z vašeho účtu.`:`We used ${f.creditFollowup.settledAtCredit} AT from your account.`}</p>:null}
 {f.creditFollowup&&f.creditFollowup.removedAt>0?<p>{cs?`${f.creditFollowup.removedAt} nepoužitých AT z původní platby bylo odečteno.`:`${f.creditFollowup.removedAt} unused AT from the original payment was removed.`}</p>:null}
 {f.membershipUnwind?<p>{cs?"Dotčené členství a související nákupy jsme zrušili. Ostatní nákupy jsme nezměnili.":"We cancelled the affected membership and related purchases. Your other purchases are unchanged."}</p>:null}
 {f.membershipUnwind&&f.membershipUnwind.returnedAt>0?<p>{cs?`Na účet jsme vám vrátili ${f.membershipUnwind.returnedAt} AT.`:`We returned ${f.membershipUnwind.returnedAt} AT to your account.`}</p>:null}
 {f.membershipUnwind&&f.membershipUnwind.removedUnlocks>0?<p>{cs?`Odečetli jsme ${f.membershipUnwind.removedUnlocks} nevyužitých členských odemčení.`:`We removed ${f.membershipUnwind.removedUnlocks} unused member unlocks.`}</p>:null}
 {f.membershipUnwind&&f.membershipUnwind.removedAt>0?<p>{cs?`Odečetli jsme ${f.membershipUnwind.removedAt} nepoužitých AT z původní platby.`:`We removed ${f.membershipUnwind.removedAt} unused AT from the original payment.`}</p>:null}
 {f.bookUnwind?<p>{cs?`Dotčené knižní nákupy jsme zrušili (${f.bookUnwind.bookCount}). Knihy si můžete znovu odemknout.`:`We cancelled the affected book purchases (${f.bookUnwind.bookCount}). You can unlock the books again.`}</p>:null}
 {f.bookUnwind&&f.bookUnwind.removedAt>0?<p>{cs?`Odečetli jsme ${f.bookUnwind.removedAt} nepoužitých AT z původní platby.`:`We removed ${f.bookUnwind.removedAt} unused AT from the original payment.`}</p>:null}
 {f.paymentFollowup?<p>{cs?`Potvrzená platba: ${money}.`:`Confirmed payment: ${money}.`}</p>:null}
 {f.status==="closed"&&f.membershipPending?<p role="status">{cs?"Členství je ještě pozastavené. Jeho obnovení vám potvrdíme zvlášť.":"Your membership is still paused. We will confirm its restoration separately."} <Link href="/account/membership">{cs?"Zobrazit členství":"View membership"}</Link></p>:null}
 {f.choice&&!f.commercialLoss?<p>{cs?"Vaše volba":"Your choice"}: {t[f.choice]}. {f.status==="recorded"?(cs?"Počkejte prosím na naše potvrzení.":"Please wait for our confirmation."):null}</p>:null}
 {f.status==="awaiting_choice"?<><p>{cs?"Dostupné AT":"Available AT"}: {available}</p>
 {choices.map(c=><form action={chooseReconciliationAction} key={c} className="artales-account-actions">
   <input type="hidden" name="offer_id" value={f.id}/><input type="hidden" name="choice" value={c}/>
   <p><strong>{t[c]}</strong></p>
   <p>{c==="alternative_at"?(cs?`Použijeme ${f.consumed} jiných AT, abyste si mohli ponechat dotčené knihy a členství. Nepoužité AT z této platby nezůstanou na účtu.`:`We will use ${f.consumed} other AT so you can keep the affected books and membership. Unused AT from this payment will not be retained.`):
    c==="replacement_payment"?(money?(cs?`Zaplatíte ${money}. S platbou prosím počkejte na naše pokyny.`:`You will pay ${money}. Please wait for our payment instructions.`):(cs?"Částku vám nejprve upřesníme.":"We need to confirm the amount first.")):
    (cs?"Prověříme, které knihy a členství lze zrušit. Vaše ostatní nákupy tím nejsou dotčeny.":"We will review which books and membership purchases can be cancelled. Your other purchases are not affected.")}</p>
   {c==="unwind_review"&&f.membershipUnwindEligible&&f.membershipReturnAt!==null&&f.membershipReturnAt>0?<p>{cs?`Pokud zrušení potvrdíme za těchto podmínek, vrátíme vám ${f.membershipReturnAt} AT z ostatních kreditů.`:`If cancellation is confirmed on these terms, we will return ${f.membershipReturnAt} AT from your other credits.`}</p>:null}
   {allowed(c)?<><label><input type="checkbox" name="confirmed" value="yes" required/> {cs?"Souhlasím s uvedeným řešením.":"I agree to the option described above."}</label><button className="artales-button-secondary" type="submit">{cs?"Potvrdit volbu":"Confirm choice"}</button></>:<p>{cs?"Tato možnost nyní není dostupná.":"This option is currently unavailable."}</p>}
 </form>)}</>:null}
 </article>;
}
export default async function ReconciliationPage({searchParams}:{searchParams?:Promise<Record<string,string|string[]|undefined>>}){
 const profile=await requireAccountProfile();const locale=resolveProfileLocale(profile,await getCookieLocale());const cs=locale==="cs";
 const params=(await searchParams)??{};const offset=typeof params.offset==="string"&&/^\d+$/.test(params.offset)?Math.min(1000000,Number(params.offset)):0;
 let data:Awaited<ReturnType<typeof readOwnOffers>>|null=null;try{data=await readOwnOffers(offset);}catch{/* unknown is not no offers */}
 return <section className="artales-account-page"><p><Link href="/account/inbox">Inbox</Link></p>
 <h1>{cs?"Problémy s platbami":"Payment issues"}</h1>
 <p>{cs?"Vyberte, jak chcete problém vyřešit. Změny provedeme až po potvrzení ze strany ARTales.":"Choose how to resolve the issue. Changes will be made only after ARTales confirms them."}</p>
 {params.error?<p role="alert">{cs?"Rozhodnutí nebylo potvrzeno. Ověřte aktuální nabídku.":"Choice was not confirmed. Check the current offer."}</p>:null}
 {!data?<p role="alert">{cs?"Nabídky nejsou dostupné.":"Offers unavailable."}</p>:<>
 <p>{cs?"Čeká na rozhodnutí":"Awaiting choice"}: {data.pending}</p>
 {data.offers.length===0?<p>{cs?"Na této stránce nejsou nabídky.":"No offers on this page."}</p>:data.offers.map(f=><OfferCard key={f.id} offer={f} available={data.available} locale={locale}/>)}
 {offset>0?<Link href={`/account/inbox/reconciliation?offset=${Math.max(0,offset-20)}`}>{cs?"Předchozí":"Previous"}</Link>:null}
 {offset+20<data.total?<Link href={`/account/inbox/reconciliation?offset=${offset+20}`}>{cs?"Další":"Next"}</Link>:null}
 </>}
 </section>;
}
