import { randomUUID } from "node:crypto";
import Link from "next/link";
import { readWithdrawalEconomics } from "@/lib/withdrawalEconomicsServer";
import { displayDate } from "@/lib/adminCustomerCare";
import { withdrawalEconomicAction } from "./economicActions";
import type { WithdrawalRight } from "@/lib/withdrawalEconomics";
const labels:Record<string,string>={saved:"Operace je evidována.",registered:"Rezervace je evidována.",already_registered:"Emise již byla posouzena.",review_only:"Původ nebo stav emise nelze spolehlivě ověřit. Bez zásahu do zůstatku.",other_case:"Emise je již spojena s jiným případem.",invalid:"Zkontrolujte údaje.",stale_case:"Případ mezitím někdo změnil. Zkontrolujte aktuální rozhodnutí.",right_not_proven:"Oprávnění již není prokazatelně a výhradně hrazeno z této emise.",no_active_hold:"Rezervace již není aktivní.",request_conflict:"Identifikátor požadavku byl již použit pro jiné rozhodnutí.",reservation_changed:"Rezervace se změnila. Vyžaduje ruční kontrolu.",unconfirmed:"Výsledek není potvrzen. Obnovte stránku a zkontrolujte historii."};
function Fields({user,caseId,kind,revision,right}:{user:string;caseId:string;kind:string;revision:number;right?:WithdrawalRight}){
 return <><input type="hidden" name="user_id" value={user}/><input type="hidden" name="case_id" value={caseId}/><input type="hidden" name="request_id" value={randomUUID()}/><input type="hidden" name="kind" value={kind}/><input type="hidden" name="revision" value={revision}/>{right&&<><input type="hidden" name="entitlement_id" value={right.entitlement_id}/><input type="hidden" name="funding_id" value={right.funding_debit}/><input type="hidden" name="funding_ledger" value={right.funding_ledger}/></>}</>;
}
function Confirm({text}:{text:string}){return <><label>Důvod rozhodnutí<textarea name="note" required maxLength={2000} rows={2}/></label><label><input type="checkbox" required name="attested" value="yes"/> {text}</label></>;}
export default async function WithdrawalEconomicsPanel({user,caseId,revision,closed,feedback}:{user:string;caseId:string;revision:number;closed:boolean;feedback?:string}){
 const result=await readWithdrawalEconomics(caseId);
 return <section className="artales-member-panel" id="withdrawal-economics">
  <h2>Vypořádání odstoupení</h2>
  {feedback&&<p role="status">{labels[feedback]??labels.unconfirmed}</p>}
  {!result?<p>Ekonomická evidence není dostupná. Žádné operace nejsou povoleny.</p>:result.code==="other_case"?<p>Emise je již vedena v <Link href={`/member/admin/customers/${user}/cases/${result.case_id}`}>jiném případu</Link>.</p>:result.code==="review_only"?<>
    <p>Bez doložené emise není možné odebrat AT ani příslušná oprávnění. Nezaplacené, historické a jiné neprokazatelné případy vyžadují ruční posouzení.</p>
    {!closed&&result.order_id&&<form action={withdrawalEconomicAction} className="artales-member-inline-form">
      <Fields user={user} caseId={caseId} kind="reserve" revision={revision}/>
      <label><input type="checkbox" required name="attested" value="yes"/> Ověřil/a jsem prohlášení o odstoupení, zákazníka a objednávku. Rezervovat pouze prokazatelně zbývající AT.</label>
      <button className="artales-button-secondary">Ověřit a rezervovat emisi</button>
    </form>}
  </>:<>
   <dl className="artales-credit-payment-meta">
    <div><dt>Vydáno</dt><dd>{result.issued} AT</dd></div><div><dt>Vyčerpáno při rezervaci</dt><dd>{result.consumed_at_registration} AT</dd></div><div><dt>Rezervováno nyní</dt><dd>{result.held} AT</dd></div><div><dt>Disponibilní celkem</dt><dd>{result.available} AT</dd></div>
   </dl>
   <p>Emise {result.emission_id}. {result.resolution==="reverse"?"Zbývající AT stornovány.":result.resolution==="release"?"Rezervace uvolněna.":result.held>0?"Nevyčerpané rezervované AT nelze utratit.":"Při registraci nezbývaly žádné AT k rezervaci."} Bankovní refundace je samostatný krok.</p>
   {!closed&&result.held>0&&<div className="artales-admin-dashboard__columns">
     {(["release","reverse"] as const).map(kind=><form key={kind} action={withdrawalEconomicAction} className="artales-member-panel artales-member-inline-form">
       <Fields user={user} caseId={caseId} kind={kind} revision={revision}/>
       <Confirm text={kind==="release"?"Uvolnit rezervaci zpět do disponibilního zůstatku.":"Stornovat přesně rezervovaný zbytek AT. Peníze tím nevracím."}/>
       <button className="artales-button-secondary">{kind==="release"?"Uvolnit rezervaci":"Stornovat rezervované AT"}</button>
     </form>)}
   </div>}
   <h3>Oprávnění získaná z této emise</h3>
   {result.rights.length===0&&<p>Žádné současné oprávnění s doloženou vazbou. Spotřebované AT mohou představovat jiný či historický benefit.</p>}
   {result.rights.map(r=><article className="artales-member-panel" key={r.funding_ledger+r.funding_debit}>
      <strong>{r.title??r.entitlement_id}</strong><p>{r.entitlement_type==="membership_access"?"Členství":"Online čtení"} · {r.is_active?"Neodvoláno":"Odebráno / neaktivní"} · {r.fully_attributable?"Plně hrazeno z emise":"Smíšené financování – individuální posouzení"}</p>
      {r.entitlement_type==="membership_access"&&<p>Období: {displayDate(r.starts_at)} – {r.expires_at?displayDate(r.expires_at):"bez konce"}</p>}
      {r.entitlement_type==="membership_access"&&<p>Nevyčerpaná členská odemčení: {r.allowance_remaining??"nelze ověřit"}. Již získané knihy zůstávají samostatnými rozhodnutími.</p>}
      <small>Oprávnění: {r.entitlement_id}</small>
      {!closed&&r.is_active&&r.fully_attributable&&r.allowance_remaining!==null&&<form action={withdrawalEconomicAction} className="artales-member-inline-form">
       <Fields user={user} caseId={caseId} kind="revoke" revision={revision} right={r}/><Confirm text={r.entitlement_type==="membership_access"?"Ukončit právě toto členství a stornovat jeho doložená nevyčerpaná členská odemčení.":"Odebrat právě toto oprávnění. Jiná oprávnění ani nový nákup nesmí být dotčeny."}/>
       <button className="artales-button-secondary">{r.entitlement_type==="membership_access"?"Ukončit členství":"Odebrat přístup"}</button>
      </form>}
    </article>)}
   <h3>Rozhodnutí</h3>
   {result.decisions.length===0?<p>Dosud bez vypořádání.</p>:result.decisions.map(d=><article key={d.id} className="artales-member-panel"><p><strong>{d.kind==="release"?"Uvolnění AT":d.kind==="reverse"?"Storno AT":"Odebrání oprávnění"}</strong> · {displayDate(d.recorded_at)}</p><p>{d.note}</p><p>{d.at_quantity>0?`AT: ${d.at_quantity}`:""} {d.member_quantity>0?`Členská odemčení: ${d.member_quantity}`:""}</p><small>{d.actor_id} · {d.id}</small></article>)}
  </>}
 </section>;
}
