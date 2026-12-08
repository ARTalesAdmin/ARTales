import Link from "next/link";
import { requireAdmin } from "@/lib/guards";
import { readCorrectionDossier } from "@/lib/correctionEconomicServer";
import type { CorrectionDossier } from "@/lib/correctionEconomicContract";
import { dismissCorrectionAction } from "./actions";
export const dynamic="force-dynamic";
export default async function CorrectionDetailPage({params,searchParams}:{
  params:Promise<{caseId:string}>;searchParams?:Promise<Record<string,string|string[]|undefined>>;
}){
  const actor=await requireAdmin();
  const {caseId}=await params;
  const notice=(await searchParams)??{};
  let d:CorrectionDossier|null=null;
  try { d=await readCorrectionDossier(caseId,actor.id); } catch { /* fail closed */ }
  return <main className="artales-admin-dashboard">
    <div className="artales-admin-dashboard__header"><div><h1>Posouzení ekonomického případu</h1>
      <p>Historické alokace a doložená blokace původní emise. Nejde o automatickou refundaci ani odnímání přístupu.</p></div>
      <Link href="/member/admin/payments?status=all" className="artales-button-secondary">Zpět na platby</Link>
    </div>
    {!d ? <p role="alert">Důkazní stav není dostupný nebo konzistentní. Žádné rozhodnutí nelze potvrdit.</p> : <>
      {notice.error ? <p role="alert">Výsledek rozhodnutí nebyl potvrzen. Zkontroluj aktuální stav před opakováním stejného rozhodnutí.</p> : null}
      {notice.success==="dismissed" && d.resolution==="dismissed_after_review" ? <p role="status">Rozhodnutí je zaznamenáno. Uvolněno {d.heldAtReleased} AT, bez změny účetního zůstatku či platby.</p> : null}
      <section className="artales-member-panel">
        <h2>Případ {d.caseId}</h2>
        <p>Objednávka: {d.orderId} · důvod: {d.reason}</p>
        <p>Stav: {d.resolution ? "Uzavřen jako neopodstatněný po posouzení" : d.originalOutcome==="internal_corrected" ? "Interní korekce" : "K posouzení"}</p>
        <p>Emise: {d.emissionId??"Nedoložená"} · vydáno {d.issuedAt??"?"} AT · zbývá {d.remainingAt??"?"} AT · blokováno {d.heldAt} AT</p>
        {d.provenance!=="allocated" ? <p>Historická alokace není prokázána. Nelze z ní odvodit odebrání hodnoty ani nároků.</p> : null}
        {d.resolution ? <p>Rozhodnutí: {d.resolutionId} · reference {d.reviewReference} · uvolněno {d.heldAtReleased} AT · {d.resolvedAt}</p> : null}
      </section>
      <section className="artales-member-panel"><h2>Doložené historické čerpání</h2>
        <p>Vazba na nárok neprokazuje, že jej dnes lze odejmout. Čerpání může být financováno i z jiné emise.</p>
        {d.allocations.length===0 ? <p>Žádné doložené alokace.</p> : d.allocations.map(a=><article key={a.debitId} className="artales-member-panel">
          <h3>{a.kind??a.source}: {a.allocatedAt} z {a.debitAt} AT</h3>
          <p>Debit: {a.debitId}</p>
          {a.entitlementId ? <p>Historické oprávnění: {a.entitlementId}</p> : null}
          {a.allowanceId ? <p>Členský příděl: {a.allowanceId}</p> : null}
          {a.memberClaims.map(m=><p key={m.debitId}>Čerpání přídělu: {m.quantity} · debit {m.debitId} · nárok {m.entitlementId??"Nedoložen"}</p>)}
        </article>)}
      </section>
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
      {d.originalOutcome==="review_required" && !d.resolution ? <p>Jiné případy (náhradní platba, navrácení již čerpané hodnoty, odstoupení) nejsou touto operací uzavírány.</p> : null}
    </>}
  </main>;
}
