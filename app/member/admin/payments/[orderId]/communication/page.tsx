import Link from "next/link";
import {requireAdmin} from "@/lib/guards";
import {readQrOrderCommunication} from "@/lib/qrCommunicationAdminServer";
import {qrReviewKinds,qrReviewLabels} from "@/lib/qrCommunicationAdmin";
import {isQrEmailOperational} from "@/lib/qrCommunicationEmailDispatchServer";
import {recordEmailReviewAction,processEmailOrderAction} from "./actions";
export const dynamic="force-dynamic";
export default async function CommunicationPage({params,searchParams}:{params:Promise<{orderId:string}>;searchParams?:Promise<Record<string,string|string[]|undefined>>}){
 const actor=await requireAdmin();
 const {orderId}=await params;const notice=(await searchParams)??{};
 let items:Awaited<ReturnType<typeof readQrOrderCommunication>>|null=null;
 try{items=await readQrOrderCommunication(actor.id,orderId);}catch{/* unknown is not empty */}
 return <main className="artales-admin-dashboard">
 <div className="artales-admin-dashboard__header"><div><h1>Komunikace objednávky</h1><p>{orderId}</p></div><Link href="/member/admin/payments?status=all">Zpět na platby</Link></div>
 {notice.review==="recorded"?<p role="status">Ruční posouzení zaznamenáno. Nejde o potvrzení doručení.</p>:notice.review==="unconfirmed"?<p role="alert">Záznam nepotvrzen. Ověř aktuální historii.</p>:null}
 {notice.email==="disabled"?<p role="status">Odesílání není aktivní.</p>:notice.email==="deferred"?<p role="alert">Některé zásilky vyžadují kontrolu.</p>:notice.email==="checked"?<p role="status">Čekající zásilky zpracovány; stav doručení je uveden níže.</p>:null}
 {isQrEmailOperational()&&items?.some(item=>item.jobReady&&!item.attemptOutcome)?<form action={processEmailOrderAction}><input type="hidden" name="order_id" value={orderId}/><button type="submit" className="artales-button-secondary">Zpracovat čekající e-maily</button></form>:null}
 {items===null?<p role="alert">Evidence komunikace není dostupná.</p>:items.length===0?<p>Žádné zdrojové události dokumentů pro tuto objednávku.</p>:items.map(item=><section className="artales-member-panel" key={item.queueId}>
 <h2>{item.kind==="seller_acceptance"?"Potvrzení přijetí objednávky":"Potvrzení ověřené platby"} · {item.locale.toUpperCase()}</h2>
 <p>Dokument: {item.documentReady?"uložen":"čeká"} · E-mail: {item.jobReady?"ve frontě":"bez požadavku"} · Zásilka: {item.pinnedAt?"připravena":"nepřipravena"}</p>
 <p>Pokus: {item.attemptOutcome==="provider_accepted"?"přijat poskytovatelem":item.attemptOutcome==="unknown"||item.attemptOutcome==="unconfirmed"?"nejasný výsledek – neopakovat":item.attemptOutcome==="not_sent"?"neodesláno":"dosud nezahájen"}</p>
 {item.providerId?<p>Resend ID: <code>{item.providerId}</code></p>:null}
 {item.delivery?<p>Odeslání doloženo: {item.delivery.sent?"ano":"ne"} · Přijetí serverem příjemce: {item.delivery.delivered?"ano":"nedoloženo"} · Zpoždění: {item.delivery.delayed?"pozorováno":"nedoloženo"} · Komplikace: {item.delivery.adverse?"pozorována":"nedoložena"}</p>:null}
 <h3>Ruční posouzení ({item.reviewCount})</h3>
 {item.reviews.map(v=><p key={v.id}>{qrReviewLabels[v.kind]} · {v.reference} · {v.recordedAt} · {v.actorId}</p>)}
 {item.reviewCount>10?<p>Zobrazeno posledních deset záznamů.</p>:null}
 {item.jobReady?<form action={recordEmailReviewAction} className="artales-member-inline-form">
 <input type="hidden" name="order_id" value={orderId}/><input type="hidden" name="queue_id" value={item.queueId}/>
 <label>Výsledek posouzení <select name="kind" required defaultValue=""><option value="" disabled>Vyber</option>{qrReviewKinds.map(k=><option key={k} value={k}>{qrReviewLabels[k]}</option>)}</select></label>
 <label>Interní reference bez osobních údajů <input name="reference" maxLength={120} required autoComplete="off"/></label>
 <label><input type="checkbox" name="attested" value="yes" required/> Potvrzuji skutečně provedený krok nebo zjištěnou potřebu kontaktu.</label>
 <button type="submit" className="artales-button-secondary">Zaznamenat posouzení</button>
 </form>:null}
 </section>)}
 <p>Ruční posouzení nemění platbu, kredity ani důkazy poskytovatele a neumožňuje opětovné odeslání.</p>
 </main>;
}
