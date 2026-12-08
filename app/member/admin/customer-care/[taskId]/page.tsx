import Link from "next/link";
import {randomUUID} from "node:crypto";
import {requireAdmin} from "@/lib/guards";
import {readCustomerCare} from "@/lib/customerCareServer";
import {careDraft,type CareKind} from "@/lib/customerCareContract";
import {careLabels,careDate} from "../labels";
import {recordCareAction} from "../actions";
export const dynamic="force-dynamic";
type Task=Awaited<ReturnType<typeof readCustomerCare>>;
function EventForm({task,kind,description}:{task:Task;kind:CareKind;description:string}){
  return <form action={recordCareAction} className="artales-member-inline-form">
    <input type="hidden" name="task_id" value={task.id}/><input type="hidden" name="event_id" value={randomUUID()}/>
    <input type="hidden" name="revision" value={task.revision}/><input type="hidden" name="kind" value={kind}/>
    {kind!=="prepared"?<>
      <label>Interní reference (bez osobních či bankovních údajů)<input name="evidence_ref" minLength={8} maxLength={100} required autoComplete="off"/></label>
      <label>{kind==="review_extended"?"Nový termín posouzení (UTC)":"Skutečný čas události (UTC)"}<input name="observed_at" type="datetime-local" step="1" required/></label>
      <label><input type="checkbox" name="attested" value="yes" required/> {description}</label>
    </>:<p>{description}</p>}
    <button className="artales-button-secondary" type="submit">{careLabels[kind]}</button>
  </form>;
}
export default async function CareTaskPage({params,searchParams}:{params:Promise<{taskId:string}>;searchParams?:Promise<Record<string,string|string[]|undefined>>}){
  const actor=await requireAdmin();
  const {taskId}=await params;const notice=(await searchParams)??{};
  let t:Task|null=null;try{t=await readCustomerCare(actor.id,taskId);}catch{/* fail closed */}
  return <main className="artales-admin-dashboard">
    <div className="artales-admin-dashboard__header"><div><h1>Komunikační úkol</h1></div><Link href="/member/admin/customer-care" className="artales-button-secondary">Zpět na úkoly</Link></div>
    {!t?<p role="alert">Úkol není dostupný.</p>:<>
      {notice.error?<p role="alert">Záznam nebyl potvrzen. Ověř aktuální stav před dalším krokem.</p>:null}
      {notice.success==="recorded"?<p role="status">Událost byla zaznamenána.</p>:null}
      <section className="artales-member-panel"><h2>{careLabels[t.state]}</h2><p>Preferovaný jazyk účtu: {t.preferredLocale.toUpperCase()} · termín posouzení {careDate(t.dueAt)}</p>
        <Link href={`/member/admin/payments/corrections/${t.caseId}`}>Ekonomický případ</Link>
        {t.customerChoice?<p role="status">Rozhodnutí zákazníka: {t.customerChoice}. Termín čekání se již nezobrazuje; ekonomické vypořádání vyžaduje samostatný krok.</p>:null}
        <p>Termín je pouze provozní upozornění. Nejde o schválenou zákonnou lhůtu nebo automatické odnětí přístupu.</p>
      </section>
      {t.state==="contact_required"||t.state==="contact_failed"||t.state==="prepared"?<section className="artales-member-panel">
        <h2>Příprava e-mailu</h2>
        <EventForm task={t} kind="prepared" description="Připraví aktuální šablonu podle uloženého jazyka účtu. Nic se neodešle."/>
        {t.state==="prepared"&&t.draftLocale&&t.draftRecipientMatches?<><p>Adresát: {t.recipient} · jazyk návrhu: {t.draftLocale.toUpperCase()}</p>
          <label>Předmět<input readOnly value={careDraft(t.draftLocale).subject}/></label>
          <label>Text k ručnímu odeslání<textarea readOnly rows={12} value={careDraft(t.draftLocale).body}/></label>
          <EventForm task={t} kind="sent_attested" description="Potvrzuji skutečné ruční odeslání této šablony tomuto adresátovi; nikoli doručení."/>
        </>:t.state==="prepared"?<p role="alert">Adresát se změnil nebo již není dostupný. Připrav nový návrh.</p>:null}
      </section>:null}
      {t.state==="sent_attested"?<section className="artales-member-panel"><h2>Doložení kontaktu</h2>
        <EventForm task={t} kind="delivery_attested" description="Mám doložené potvrzení přijetí oznámení. Záznam nastaví pouze provozní datum posouzení za 14 dní, nikoli automatickou sankci."/>
      </section>:null}
      {t.state==="delivery_attested"||t.state==="review_extended"?<section className="artales-member-panel">
        <EventForm task={t} kind="review_extended" description="Potvrzuji dohodnuté prodloužení provozního termínu."/>
      </section>:null}
      {t.state!=="review_completed"?<section className="artales-member-panel"><h2>Další vývoj</h2>
        {t.state!=="reply_received"?<EventForm task={t} kind="contact_failed" description="Kontakt selhal nebo bylo oznámení nedoručitelné. Případ zůstává k posouzení."/>:null}
        <EventForm task={t} kind="reply_received" description="Eviduji skutečné přijetí odpovědi. Tento záznam sám o sobě není souhlas s odečtem ani vypořádáním."/>
        {t.economicClosed&&t.membershipPending?<p role="status">Platba je vypořádána, ale členství ještě není obnoveno. <Link href={`/member/admin/payments/corrections/${t.caseId}`}>Dokončit členství</Link></p>:null}
        {t.economicClosed&&!t.membershipPending?<EventForm task={t} kind="review_completed" description="Ekonomický případ je vyřešen a administrativní práci lze uzavřít."/>:null}
      </section>:null}
      <section className="artales-member-panel"><h2>Historie (nejvýše 100 nejnovějších záznamů)</h2>
        {t.events.map(e=><article key={e.id}><p><strong>{e.revision}. {careLabels[e.kind]}</strong> · {careDate(e.recordedAt)}</p>
          <p>Čas události: {careDate(e.observedAt)} · reference: {e.evidenceRef??"—"} · jazyk: {e.locale?.toUpperCase()??"—"} · termín: {careDate(e.dueAt)}</p></article>)}
      </section>
    </>}
  </main>;
}
