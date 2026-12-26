import type { SupportedLocale } from "@/lib/i18n/config";
import { careTranslator, careDate, type CareTranslate } from "@/lib/i18n/customerCare";
import { randomUUID } from "node:crypto";
import Link from "next/link";
import { readWithdrawalEconomics } from "@/lib/withdrawalEconomicsServer";
import { withdrawalEconomicAction } from "./economicActions";
import type { WithdrawalRight } from "@/lib/withdrawalEconomics";
const labels:Record<string,string>={saved:"Operace je evidována.",registered:"Rezervace je evidována.",already_registered:"Emise již byla posouzena.",review_only:"Původ nebo stav emise nelze spolehlivě ověřit. Bez zásahu do zůstatku.",other_case:"Emise je již spojena s jiným případem.",invalid:"Zkontrolujte údaje.",stale_case:"Případ mezitím někdo změnil. Zkontrolujte aktuální rozhodnutí.",right_not_proven:"Oprávnění již není prokazatelně a výhradně hrazeno z této emise.",no_active_hold:"Rezervace již není aktivní.",request_conflict:"Identifikátor požadavku byl již použit pro jiné rozhodnutí.",reservation_changed:"Rezervace se změnila. Vyžaduje ruční kontrolu.",unconfirmed:"Výsledek není potvrzen. Obnovte stránku a zkontrolujte historii."};
function Fields({user,caseId,kind,revision,right}:{user:string;caseId:string;kind:string;revision:number;right?:WithdrawalRight}){
 return <><input type="hidden" name="user_id" value={user}/><input type="hidden" name="case_id" value={caseId}/><input type="hidden" name="request_id" value={randomUUID()}/><input type="hidden" name="kind" value={kind}/><input type="hidden" name="revision" value={revision}/>{right&&<><input type="hidden" name="entitlement_id" value={right.entitlement_id}/><input type="hidden" name="funding_id" value={right.funding_debit}/><input type="hidden" name="funding_ledger" value={right.funding_ledger}/></>}</>;
}
function Confirm({text,t}:{text:string;t:CareTranslate}){return <><label>{t("Důvod rozhodnutí")}<textarea name="note" required maxLength={2000} rows={2}/></label><label><input type="checkbox" required name="attested" value="yes"/> {text}</label></>;}
export default async function WithdrawalEconomicsPanel({user,caseId,revision,closed,feedback,locale}:{locale:SupportedLocale;user:string;caseId:string;revision:number;closed:boolean;feedback?:string}){
 const t=careTranslator(locale);
 const date=(value:string|null|undefined)=>careDate(value,locale);
 const result=await readWithdrawalEconomics(caseId);
 return <section className="artales-member-panel" id="withdrawal-economics">
  <h2>{t("Vypořádání odstoupení")}</h2>
  {feedback&&<p role="status">{t(labels[feedback]??labels.unconfirmed)}</p>}
  {!result?<p>{t("Ekonomická evidence není dostupná. Žádné operace nejsou povoleny.")}</p>:result.code==="other_case"?<p>{t("Emise je již vedena v")}{" "}<Link href={`/member/admin/customers/${user}/cases/${result.case_id}`}>{t("jiném případu")}</Link>.</p>:result.code==="review_only"?<>
    <p>{t("Bez doložené emise není možné odebrat AT ani příslušná oprávnění. Nezaplacené, historické a jiné neprokazatelné případy vyžadují ruční posouzení.")}</p>
    {!closed&&result.order_id&&<form action={withdrawalEconomicAction} className="artales-member-inline-form">
      <Fields user={user} caseId={caseId} kind="reserve" revision={revision}/>
      <label><input type="checkbox" required name="attested" value="yes"/>{" "}{t("Ověřil/a jsem prohlášení o odstoupení, zákazníka a objednávku. Rezervovat pouze prokazatelně zbývající AT.")}</label>
      <button className="artales-button-secondary">{t("Ověřit a rezervovat emisi")}</button>
    </form>}
  </>:<>
   <dl className="artales-credit-payment-meta">
    <div><dt>{t("Vydáno")}</dt><dd>{result.issued} AT</dd></div><div><dt>{t("Vyčerpáno při rezervaci")}</dt><dd>{result.consumed_at_registration} AT</dd></div><div><dt>{t("Rezervováno nyní")}</dt><dd>{result.held} AT</dd></div><div><dt>{t("Disponibilní celkem")}</dt><dd>{result.available} AT</dd></div>
   </dl>
   <p>{t("Emise")}{" "}{result.emission_id}. {result.resolution==="reverse"?t("Zbývající AT stornovány."):result.resolution==="release"?t("Rezervace uvolněna."):result.held>0?t("Nevyčerpané rezervované AT nelze utratit."):t("Při registraci nezbývaly žádné AT k rezervaci.")}{" "}{t("Bankovní refundace je samostatný krok.")}</p>
   {!closed&&result.held>0&&<div className="artales-admin-dashboard__columns">
     {(["release","reverse"] as const).map(kind=><form key={kind} action={withdrawalEconomicAction} className="artales-member-panel artales-member-inline-form">
       <Fields user={user} caseId={caseId} kind={kind} revision={revision}/>
       <Confirm t={t} text={kind==="release"?t("Uvolnit rezervaci zpět do disponibilního zůstatku."):t("Stornovat přesně rezervovaný zbytek AT. Peníze tím nevracím.")}/>
       <button className="artales-button-secondary">{kind==="release"?t("Uvolnit rezervaci"):t("Stornovat rezervované AT")}</button>
     </form>)}
   </div>}
   <h3>{t("Oprávnění získaná z této emise")}</h3>
   {result.rights.length===0&&<p>{t("Žádné současné oprávnění s doloženou vazbou. Spotřebované AT mohou představovat jiný či historický benefit.")}</p>}
   {result.rights.map(r=><article className="artales-member-panel" key={r.funding_ledger+r.funding_debit}>
      <strong>{r.title??r.entitlement_id}</strong><p>{r.entitlement_type==="membership_access"?t("Členství"):t("Online čtení")} · {r.is_active?t("Neodvoláno"):t("Odebráno / neaktivní")} · {r.fully_attributable?t("Plně hrazeno z emise"):t("Smíšené financování – individuální posouzení")}</p>
      {r.entitlement_type==="membership_access"&&<p>{t("Období:")}{" "}{date(r.starts_at)} – {r.expires_at?date(r.expires_at):t("bez konce")}</p>}
      {r.entitlement_type==="membership_access"&&<p>{t("Nevyčerpaná členská odemčení:")}{" "}{r.allowance_remaining??t("nelze ověřit")}{t(". Již získané knihy zůstávají samostatnými rozhodnutími.")}</p>}
      <small>{t("Oprávnění:")}{" "}{r.entitlement_id}</small>
      {!closed&&r.is_active&&r.fully_attributable&&r.allowance_remaining!==null&&<form action={withdrawalEconomicAction} className="artales-member-inline-form">
       <Fields user={user} caseId={caseId} kind="revoke" revision={revision} right={r}/><Confirm t={t} text={r.entitlement_type==="membership_access"?t("Ukončit právě toto členství a stornovat jeho doložená nevyčerpaná členská odemčení."):t("Odebrat právě toto oprávnění. Jiná oprávnění ani nový nákup nesmí být dotčeny.")}/>
       <button className="artales-button-secondary">{r.entitlement_type==="membership_access"?t("Ukončit členství"):t("Odebrat přístup")}</button>
      </form>}
    </article>)}
   <h3>{t("Rozhodnutí")}</h3>
   {result.decisions.length===0?<p>{t("Dosud bez vypořádání.")}</p>:result.decisions.map(d=><article key={d.id} className="artales-member-panel"><p><strong>{d.kind==="release"?t("Uvolnění AT"):d.kind==="reverse"?t("Storno AT"):t("Odebrání oprávnění")}</strong> · {date(d.recorded_at)}</p><p>{d.note}</p><p>{d.at_quantity>0?`AT: ${d.at_quantity}`:""} {d.member_quantity>0?`${t("Členská odemčení:")} ${d.member_quantity}`:""}</p><small>{d.actor_id} · {d.id}</small></article>)}
  </>}
 </section>;
}
