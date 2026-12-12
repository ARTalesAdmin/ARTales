import Link from "next/link";
import { requireAdmin } from "@/lib/guards";
import { readCorrectionDossier } from "@/lib/correctionEconomicServer";
import { findCustomerCareTask } from "@/lib/customerCareServer";
import { readAdminOffer, readReconciliationDependencies, readCaseMembershipPauses, readElapsedLossReview } from "@/lib/reconciliationServer";
import { publishOfferAction, confirmReconciliationPaymentAction, confirmReconciliationCreditAction, changeMembershipPauseAction, confirmBookUnwindAction, confirmMembershipUnwindAction, confirmElapsedLossAction } from "./offerActions";
import type { CorrectionDossier } from "@/lib/correctionEconomicContract";
import { dismissCorrectionAction, settleCorrectionAction } from "./actions";
export const dynamic="force-dynamic";
export default async function CorrectionDetailPage({params,searchParams}:{
  params:Promise<{caseId:string}>;searchParams?:Promise<Record<string,string|string[]|undefined>>;
}){
  const actor=await requireAdmin();
  const {caseId}=await params;
  const notice=(await searchParams)??{};
  let d:CorrectionDossier|null=null;
  try { d=await readCorrectionDossier(caseId,actor.id); } catch { /* fail closed */ }
  let offer:Awaited<ReturnType<typeof readAdminOffer>>|undefined;
  if(d){try{offer=await readAdminOffer(d.caseId);}catch{/* unavailable */}}
  let dependencies:Awaited<ReturnType<typeof readReconciliationDependencies>>|undefined;
  if(d){try{dependencies=await readReconciliationDependencies(d.caseId);}catch{/* fail closed for dependent review */}}
  let membershipPauses:Awaited<ReturnType<typeof readCaseMembershipPauses>>|undefined;
  if(d){try{membershipPauses=await readCaseMembershipPauses(d.caseId);}catch{/* unknown */}}
  let lossReview:Awaited<ReturnType<typeof readElapsedLossReview>>|undefined;
  if(d){try{lossReview=await readElapsedLossReview(d.caseId);}catch{/* unknown */}}
  let careTaskId:string|null=null;
  if(d){try{careTaskId=await findCustomerCareTask(actor.id,d.caseId);}catch{/* task state unavailable */}}
  return <main className="artales-admin-dashboard">
    <div className="artales-admin-dashboard__header"><div><h1>Posouzení ekonomického případu</h1>
      <p>Historické alokace a doložená blokace původní emise. Nejde o automatickou refundaci ani odnímání přístupu.</p></div>
      <Link href="/member/admin/payments?status=all" className="artales-button-secondary">Zpět na platby</Link>
      <Link href={careTaskId?`/member/admin/customer-care/${careTaskId}`:"/member/admin/customer-care"} className="artales-button-secondary">{careTaskId?"Komunikační úkol":"Zákaznická péče"}</Link>
    </div>
    {!d ? <p role="alert">Důkazní stav není dostupný nebo konzistentní. Žádné rozhodnutí nelze potvrdit.</p> : <>
      {notice.error ? <p role="alert">Výsledek rozhodnutí nebyl potvrzen. Zkontroluj aktuální stav před opakováním stejného rozhodnutí.</p> : null}
      {notice.success==="dismissed" && d.resolution==="dismissed_after_review" ? <p role="status">Rozhodnutí je zaznamenáno. Uvolněno {d.heldAtReleased} AT, bez změny účetního zůstatku či platby.</p> : null}
      <section className="artales-member-panel">
        <h2>Případ {d.caseId}</h2>
        <p>Objednávka: {d.orderId} · důvod: {d.reason}</p>
        <p>Stav: {lossReview?.loss?"Uzavřeno přijetím obchodní ztráty":offer?.membershipUnwind?"Dotčené členství a nákupy zrušeny":offer?.bookUnwind?"Dotčené knihy zrušeny":offer?.creditFollowup?"Vypořádáno jinými AT":d.resolution==="dismissed_after_review" ? "Uzavřen jako neopodstatněný po posouzení" :
          d.resolution==="replacement_verified" ? "Náhradní platba doložena" :
          d.resolution==="remaining_reversed" ? (offer?.paymentFollowup ? "Následná náhradní platba doložena" : d.unsettledAtCredit ? "Částečná korekce · čerpaná hodnota nevyřešena" : "Interní korekce zbývajících AT") : d.originalOutcome==="internal_corrected" ? "Interní korekce" : "K posouzení"}</p>
        <p>Emise: {d.emissionId??"Nedoložená"} · vydáno {d.issuedAt??"?"} AT · zbývá {d.remainingAt??"?"} AT · blokováno {d.heldAt} AT</p>
        {d.provenance!=="allocated" ? <p>Historická alokace není prokázána. Nelze z ní odvodit odebrání hodnoty ani nároků.</p> : null}
        {d.resolution ? <p>Rozhodnutí: {d.resolutionId} · reference {d.reviewReference} · uvolněno {d.heldAtReleased} AT · {d.resolvedAt}</p> : null}
        {d.resolution==="replacement_verified" ? <p>Doložená náhradní platba: {(d.replacementAmountMinor??0)/100} {d.replacementCurrency}. Bez nové emise AT.</p> : null}
        {d.resolution==="remaining_reversed" ? <p>Odečteno {d.reversedAtCredit} AT · kompenzační záznam {d.reversalId} · čerpání nevyřešené v okamžiku korekce {d.unsettledAtCredit} AT. Nejde o dluh ani provedenou refundaci.</p> : null}
      </section>
      <section className="artales-member-panel"><h2>Doložené historické čerpání</h2>
        <p>Vazba na nárok neprokazuje, že jej dnes lze odejmout. Čerpání může být financováno i z jiné emise.</p>
        {d.returnedAllocations.length>0?<section className="artales-member-panel">
          <h3>Historické alokace vrácené do tohoto zdroje</h3>
          {d.returnedAllocations.map(x=><p key={x.creditId}>{x.quantity} AT · původní debit {x.debitId} · kompenzační kredit {x.creditId} · <Link href={`/member/admin/payments/corrections/${x.caseId}`}>Případ zrušení</Link></p>)}
        </section>:null}
        {d.allocations.length===0 ? <p>Žádné doložené alokace.</p> : d.allocations.map(a=><article key={a.debitId} className="artales-member-panel">
          <h3>{a.kind??a.source}: {a.allocatedAt} z {a.debitAt} AT</h3>
          <p>Debit: {a.debitId}</p>
          {a.entitlementId ? <p>Historické oprávnění: {a.entitlementId}</p> : null}
          {a.allowanceId ? <p>Členský příděl: {a.allowanceId}</p> : null}
          {a.memberClaims.map(m=><p key={m.debitId}>Čerpání přídělu: {m.quantity} · debit {m.debitId} · nárok {m.entitlementId??"Nedoložen"}</p>)}
        </article>)}
      </section>
      {d.reason==="payment_failure"&&d.allocations.some(a=>a.kind==="membership_activation")?<section className="artales-member-panel">
        <h2>Pozastavení a obnovení členství</h2>
        {membershipPauses===undefined?<p role="alert">Stav členství není dostupný.</p>:<>
          <p>Ruční krok pouze u jednoznačně financovaných období. Původní granty zůstávají beze změny. Smíšená nebo překrývající se období vyžadují posouzení.</p>
          {membershipPauses.pauses.map(p=><article key={p.id}><p>{p.plan} · {p.cancelledAt?"Zrušeno":p.resumedAt?"Obnoveno":"Pozastaveno"} · {p.pausedAt} · zbývající čas {(p.remainingUs/86400000000).toFixed(3)} dne</p>
            {p.cancelledAt?<p>Zrušeno {p.cancelledAt}. Zbývající doba se neobnovuje.</p>:p.resumedAt?<p>Obnovené období: {p.effectiveStart} – {p.effectiveEnd}</p>:membershipPauses.economicClosed?<form action={changeMembershipPauseAction} className="artales-member-inline-form">
              <input type="hidden" name="case_id" value={d.caseId}/><input type="hidden" name="target_id" value={p.id}/><input type="hidden" name="kind" value="resume"/>
              <label>Reference posouzení<input name="review_ref" minLength={8} maxLength={100} required/></label>
              <label><input type="checkbox" name="confirmed" value="yes" required/> Potvrzuji obnovení zbývající doby po doloženém vypořádání.</label>
              <button type="submit" className="artales-button-secondary">Obnovit členství</button>
            </form>:<p>Čeká na vypořádání platby.</p>}
          </article>)}
          {!membershipPauses.economicClosed?d.allocations.filter(a=>a.kind==="membership_activation"&&a.entitlementId&&!membershipPauses.pauses.some(p=>p.entitlementId===a.entitlementId)).map(a=>
            <article key={a.debitId}>{a.allocatedAt!==a.debitAt?<p>Smíšené financování {a.allocatedAt}/{a.debitAt} AT – ruční posouzení.</p>:<form action={changeMembershipPauseAction} className="artales-member-inline-form">
              <input type="hidden" name="case_id" value={d.caseId}/><input type="hidden" name="target_id" value={a.entitlementId??""}/><input type="hidden" name="kind" value="pause"/>
              <p>Členství {a.entitlementId}</p><label>Reference posouzení<input name="review_ref" minLength={8} maxLength={100} required/></label>
              <label><input type="checkbox" name="confirmed" value="yes" required/> Potvrzuji oprávněnost skutečného pozastavení. Zbývající čas se uchová.</label>
              <button type="submit" className="artales-button-secondary">Pozastavit členství</button>
            </form>}</article>):null}
        </>}
      </section>:null}
      {dependencies===undefined?<p role="alert">Návazné financování není dostupné.</p>:dependencies.length>0?<section className="artales-member-panel">
        <h2>Nákupy financované následným vypořádáním</h2>
        <p>Vyžadují individuální posouzení. Nevytvářej automatickou korekci již čerpaných nároků.</p>
        {dependencies.map(x=><p key={x.caseId+":"+x.debitId}><Link href={`/member/admin/payments/corrections/${x.caseId}`}>Původní případ {x.caseId}</Link> · {x.quantity} AT · debit {x.debitId} · nárok {x.entitlementId}</p>)}
      </section>:null}
      {d.canDismiss ? <section className="artales-member-panel"><h2>Uzavřít neopodstatněný případ</h2>
        <p>Pouze když posouzení potvrdilo platnost původní platby a neopodstatněnost korekce. Uvolní se doložený blokovaný zbytek, neprovádí se nová platba.</p>
        <form action={dismissCorrectionAction} className="artales-member-inline-form">
          <input type="hidden" name="case_id" value={d.caseId}/>
          <label>Interní reference posouzení (bez osobních nebo bankovních údajů)
            <input name="review_reference" minLength={8} maxLength={100} pattern="[A-Za-z0-9._:\\-]{8,100}" required autoComplete="off"/>
          </label>
          <label><input type="checkbox" name="review_attested" value="yes" required/> Potvrzuji, že původní platba je platná a korekční případ je neopodstatněný.</label>
          <button type="submit" className="artales-button-secondary">Zaznamenat rozhodnutí a uvolnit blokaci</button>
        </form></section> : null}
      {lossReview===undefined?<p role="alert">Posouzení skončeného členství není dostupné.</p>:lossReview.status==="not_applicable"||lossReview.status==="resolved_otherwise"?null:<section className="artales-member-panel">
        <h2>Dodatečně zjištěný problém u skončeného členství</h2>
        {lossReview.loss?<p>Uzavřeno: přijato {lossReview.loss.acceptedAt} AT poskytnuté hodnoty · nově odečteno {lossReview.loss.removedAt} AT · dříve odečteno {lossReview.loss.previouslyReversedAt} AT · zachováno {lossReview.loss.bookCount} odemčených knih a {lossReview.loss.retainedUnlocks} tehdy nevyužitých členských odemčení · záznam {lossReview.loss.id}. Bez pohledávky či peněžní refundace.</p>:lossReview.quote?<form action={confirmElapsedLossAction} className="artales-member-inline-form">
          <p>Nežádat doplatek za {lossReview.quote.membershipCount} skončených období. Přijmout {lossReview.quote.acceptedAt} AT poskytnuté hodnoty, odečíst {lossReview.quote.removedAt} nepoužitých AT a zachovat {lossReview.quote.bookCount} odemčených knih a {lossReview.quote.retainedUnlocks} nevyužitých členských odemčení. Bez vracení jiných AT, peněžní refundace nebo nového dluhu.</p>
          <input type="hidden" name="case_id" value={d.caseId}/>
          <input type="hidden" name="review_digest" value={lossReview.quote.reviewDigest}/>
          <label>Interní reference doloženého posouzení<input name="review_ref" minLength={8} maxLength={100} required autoComplete="off"/></label>
          <label><input type="checkbox" name="confirmed" value="yes" required/> Potvrzuji, že problém byl poprvé zjištěn až po skutečném skončení členství, nejde o úmyslné zneužití ani podvod a přijímám uvedenou obchodní ztrátu.</label>
          <button type="submit" className="artales-button-secondary">Uzavřít bez požadavku na doplatek</button>
        </form>:<p>Nelze jednoznačně uzavřít tímto postupem. Kombinované případy, nejasné zdroje či změněné nároky vyžadují individuální posouzení; žádný zásah se neprovedl.</p>}
      </section>}
      {d.canReplace && lossReview?.status==="not_applicable" ? <section className="artales-member-panel">
        <h2>Doložit náhradní platbu</h2>
        <p>Ověř novou příchozí platbu přesně podle původní částky a měny. Původní záznam zůstane beze změny; nevzniknou nové AT.</p>
        <form action={settleCorrectionAction} className="artales-member-inline-form">
          <input type="hidden" name="case_id" value={d.caseId}/>
          <input type="hidden" name="decision" value="replacement_verified"/>
          <label>Interní reference posouzení<input name="review_reference" minLength={8} maxLength={100} required autoComplete="off"/></label>
          <label>Identifikátor nové bankovní transakce<input name="bank_transaction_id" maxLength={200} required autoComplete="off"/></label>
          <label>Skutečně přijatá částka<input name="received_amount" inputMode="decimal" required/></label>
          <label>Měna<select name="received_currency" required defaultValue=""><option value="" disabled>Vyber</option><option value="EUR">EUR</option><option value="CZK">CZK</option></select></label>
          <label><input type="checkbox" name="settlement_attested" value="yes" required/> Ověřil/a jsem novou transakci, souhlas zákazníka s vypořádáním a shodu s původní objednávkou.</label>
          <button type="submit" className="artales-button-secondary">Zaznamenat náhradní platbu</button>
        </form></section> : null}
      {d.reason==="payment_failure"&&d.originalOutcome==="review_required"?<section className="artales-member-panel">
        <h2>Zákaznická nabídka vypořádání</h2>
        {offer===undefined?<p role="alert">Stav nabídky není dostupný.</p>:offer?<p>Verze {offer.version} · {offer.status} · volba: {offer.choice??"zatím bez odpovědi"} · čerpaná hodnota {offer.consumed} AT · navržená náhradní platba {offer.replacementMinor===null?"k posouzení":`${offer.replacementMinor/100} ${offer.currency}`}</p>:<p>Nabídka dosud nebyla vytvořena.</p>}
        {lossReview?.status==="not_applicable"&&offer!==undefined&&(!offer||offer.status==="stale")&&d.provenance==="allocated"&&(!d.resolution||(d.unsettledAtCredit??0)>0)?<form action={publishOfferAction} className="artales-member-inline-form">
          <input type="hidden" name="case_id" value={d.caseId}/>
          <label>Reference doloženého selhání platby<input name="review_ref" minLength={8} maxLength={100} required autoComplete="off"/></label>
          <label><input type="checkbox" name="confirmed" value="yes" required/> Potvrzuji doložené selhání platby. Vytvoří se konkrétní nabídka a zpráva v Inboxu, bez odečtu či odeslání e-mailu.</label>
          <button type="submit" className="artales-button-secondary">Zveřejnit nabídku vypořádání</button>
        </form>:null}
        {offer?.creditFollowup?<p>Vypořádáno {offer.creditFollowup.settledAtCredit} jinými AT · nově odečtený nepoužitý zbytek {offer.creditFollowup.removedAt} AT · záznam {offer.creditFollowup.id}.</p>:null}
        {offer?.status==="recorded"&&offer.choice==="alternative_at"&&offer.alternativeSupported&&offer.alternativeAvailable>=offer.consumed?<form action={confirmReconciliationCreditAction} className="artales-member-inline-form">
          <h3>Použít {offer.consumed} jiných AT</h3><p>V jedné transakci se použijí jiné doložené AT a odečte nepoužitý zbytek původních AT ({offer.held}). Nákupy a členství zůstávají beze změny.</p>
          <input type="hidden" name="case_id" value={d.caseId}/><input type="hidden" name="offer_id" value={offer.id}/>
          <label>Interní reference posouzení<input name="review_ref" minLength={8} maxLength={100} required autoComplete="off"/></label>
          <label><input type="checkbox" name="confirmed" value="yes" required/> Potvrzuji provedení přesně odsouhlaseného vypořádání.</label>
          <button type="submit" className="artales-button-secondary">Potvrdit použití AT</button>
        </form>:null}
        {offer?.status==="recorded"&&offer.choice==="alternative_at"&&(!offer.alternativeSupported||offer.alternativeAvailable<offer.consumed)?<p role="status">Jiná doložená AT nyní nestačí nebo je nutné individuální posouzení. Nic nebylo odečteno.</p>:null}
        {offer?.paymentFollowup?<p>Potvrzený doplatek: {offer.paymentFollowup.amountMinor/100} {offer.paymentFollowup.currency} · {offer.paymentFollowup.settledAtCredit} AT · záznam {offer.paymentFollowup.id} · {offer.paymentFollowup.recordedAt}. Bez nové emise.</p>:null}
        {offer?.status==="recorded"&&offer.choice==="replacement_payment"&&offer.reversed>0&&offer.replacementMinor!==null&&d.resolution==="remaining_reversed"?<form action={confirmReconciliationPaymentAction} className="artales-member-inline-form">
          <h3>Potvrdit přijatý doplatek {offer.replacementMinor/100} {offer.currency}</h3>
          <input type="hidden" name="case_id" value={d.caseId}/><input type="hidden" name="offer_id" value={offer.id}/>
          <label>Interní reference posouzení<input name="review_ref" minLength={8} maxLength={100} required autoComplete="off"/></label>
          <label>Identifikátor nové bankovní transakce<input name="bank_transaction_id" maxLength={200} required autoComplete="off"/></label>
          <label>Skutečně přijatá částka<input name="received_amount" inputMode="decimal" required/></label>
          <label>Měna<select name="received_currency" defaultValue={offer.currency} required><option value="EUR">EUR</option><option value="CZK">CZK</option></select></label>
          <label><input type="checkbox" name="confirmed" value="yes" required/> Potvrzuji ověřenou příchozí transakci odpovídající aktuální nabídce a souhlasu zákazníka.</label>
          <button type="submit" className="artales-button-secondary">Potvrdit doplatek</button>
        </form>:null}
        {offer?.membershipUnwind?<p>Zrušeno {offer.membershipUnwind.membershipCount} období, {offer.membershipUnwind.bookCount} knižních nákupů a {offer.membershipUnwind.removedUnlocks} nevyužitých členských odemčení · vráceno {offer.membershipUnwind.returnedAt} AT z jiných zdrojů · nově odečteno {offer.membershipUnwind.removedAt} AT · záznam {offer.membershipUnwind.id}.</p>:null}
        {offer?.bookUnwind?<p>Zrušeno {offer.bookUnwind.bookCount} knižních nákupů · nově odečteno {offer.bookUnwind.removedAt} AT · záznam {offer.bookUnwind.id}.</p>:null}
        {offer?.status==="recorded"&&offer.choice==="unwind_review"?offer.bookUnwindEligible?<form action={confirmBookUnwindAction} className="artales-member-inline-form">
          <h3>Zrušit {offer.books} přímo financovaných knižních nákupů</h3>
          <p>Odečte se i zbývajících {offer.held} AT z dotčené platby. Ostatní nákupy, účet a historie zůstávají beze změny. Bez peněžní refundace.</p>
          <input type="hidden" name="case_id" value={d.caseId}/><input type="hidden" name="offer_id" value={offer.id}/>
          <label>Interní reference posouzení<input name="review_ref" minLength={8} maxLength={100} required autoComplete="off"/></label>
          <label><input type="checkbox" name="confirmed" value="yes" required/> Potvrzuji oprávněnost zrušení podle aktuálního rozhodnutí zákazníka a prověřených podmínek.</label>
          <button type="submit" className="artales-button-secondary">Potvrdit zrušení knih</button>
        </form>:offer.membershipUnwindEligible?<form action={confirmMembershipUnwindAction} className="artales-member-inline-form">
          <h3>Zrušit {offer.memberships} období členství a {offer.books+offer.memberBooks} knižních nákupů</h3>
          <p>Odečtou se pouze příslušná nevyužitá členská odemčení a zbývající {offer.held} AT z dotčené platby. Ostatní období, nákupy a historie zůstávají. Bez peněžní refundace. Vrátí se {offer.membershipReturnAt??"?"} AT z jiných doložených zdrojů.</p>
          <input type="hidden" name="case_id" value={d.caseId}/><input type="hidden" name="offer_id" value={offer.id}/>
          <label>Interní reference posouzení<input name="review_ref" minLength={8} maxLength={100} required autoComplete="off"/></label>
          <label><input type="checkbox" name="confirmed" value="yes" required/> Potvrzuji oprávněnost zrušení podle aktuálního rozhodnutí zákazníka a prověřených podmínek.</label>
          <button type="submit" className="artales-button-secondary">Potvrdit zrušení členství a nákupů</button>
        </form>:<p role="status">Smíšené či změněné nároky vyžadují samostatné posouzení. Žádný automatický zásah.</p>:null}
        {!offer?.paymentFollowup&&!offer?.creditFollowup&&!offer?.bookUnwind&&!offer?.membershipUnwind?<p>Volba zákazníka je podklad pro další ověřený krok, nikoli již provedené vypořádání.</p>:null}
      </section>:null}
      {d.canReverse ? <section className="artales-member-panel">
        <h2>Odečíst prokazatelně zbývající sporné AT</h2>
        <p>Odečet se týká pouze {d.heldAt} blokovaných AT. Již čerpaná hodnota zůstává k posouzení, ostatní nároky se nemění.</p>
        <form action={settleCorrectionAction} className="artales-member-inline-form">
          <input type="hidden" name="case_id" value={d.caseId}/><input type="hidden" name="decision" value="remaining_reversed"/>
          <label>Interní reference rozhodnutí<input name="review_reference" minLength={8} maxLength={100} required autoComplete="off"/></label>
          <label><input type="checkbox" name="settlement_attested" value="yes" required/> Potvrzuji oprávněnost korekce a u selhání platby doloženou volbu zákazníka. Nejde o vrácení peněz ani odnětí již čerpaných benefitů.</label>
          <button type="submit" className="artales-button-secondary">Zaznamenat interní odečet</button>
        </form></section> : null}
      {!offer?.paymentFollowup&&!offer?.creditFollowup&&!offer?.bookUnwind&&!offer?.membershipUnwind&&((d.originalOutcome==="review_required" && !d.resolution) || (d.unsettledAtCredit??0)>0) ? <p>Odstoupení, nevratné či sporné již čerpané benefity a další peněžní vypořádání vyžadují samostatné posouzení.</p> : null}
    </>}
  </main>;
}
