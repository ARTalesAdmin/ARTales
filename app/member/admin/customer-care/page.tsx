import Link from "next/link";
import {requireAdmin} from "@/lib/guards";
import {listCustomerCare} from "@/lib/customerCareServer";
import {careLabels,careDate} from "./labels";
export const dynamic="force-dynamic";
export default async function CustomerCarePage({searchParams}:{searchParams?:Promise<Record<string,string|string[]|undefined>>}){
  const actor=await requireAdmin();
  const params=(await searchParams)??{};
  const offset=typeof params.offset==="string"&&/^\d+$/.test(params.offset)?Math.min(1000000,Number(params.offset)):0;
  const closed=params.status==="closed";
  const pageHref=(value:number)=>`/member/admin/customer-care?status=${closed?"closed":"open"}&offset=${value}`;
  let queue:Awaited<ReturnType<typeof listCustomerCare>>|null=null;
  try{queue=await listCustomerCare(actor.id,offset,closed);}catch{/* unknown is not an empty queue */}
  return <main className="artales-admin-dashboard">
    <div className="artales-admin-dashboard__header"><div><h1>Zákaznická péče</h1><p>Ruční kontakt, doložené odpovědi a termíny posouzení. Žádné automatické odesílání ani ekonomické zásahy.</p></div>
      <Link className="artales-button-secondary" href="/member/admin/dashboard">Dashboard</Link></div>
    {!queue?<p role="alert">Úkoly se nepodařilo načíst. Počty nejsou dostupné.</p>:<>
      <section className="artales-member-panel"><p>Otevřeno: <strong>{queue.open}</strong> · Čeká na kontakt/odpověď: <strong>{queue.waiting}</strong> · Po termínu posouzení: <strong>{queue.overdue}</strong> · Uzavřeno: <strong>{queue.closed}</strong></p>
        <p>Čeká na obnovení členství: <strong>{queue.membershipRestore}</strong></p>
        <p>Bez zprávy v Inboxu: {queue.missingNotice} · Nedostupný kontakt: {queue.unavailableContact}</p>
        {queue.missingTask>0?<p role="alert">Ekonomické případy bez úkolu: {queue.missingTask}. Vyžadují kontrolu.</p>:null}
        <div className="artales-account-actions artales-account-actions--inline">
          <Link className="artales-button-secondary" href="/member/admin/customer-care?status=open">Otevřené</Link>
          <Link className="artales-button-secondary" href="/member/admin/customer-care?status=closed">Uzavřené</Link>
        </div></section>
      {queue.tasks.length===0?<p>Na této stránce nejsou {closed?"uzavřené":"otevřené"} úkoly.</p>:queue.tasks.map(task=><article key={task.id} className="artales-member-panel">
        <h2>{task.membershipReadyToRestore&&!closed?"Obnovit členství":task.customerChoice&&!closed?"Zpracovat zákaznické rozhodnutí":careLabels[task.state]}</h2><p>{task.reason} · případ {task.caseId}</p>
        <p>Termín posouzení: {careDate(task.dueAt)}{task.overdue?" · Po termínu – prověřit":""}</p>
        {!closed&&!task.noticeExists?<p>Inbox oznámení zatím nevytvořeno.</p>:null}
        {!closed&&!task.contactAvailable?<p>Kontakt nedostupný – individuální posouzení.</p>:null}
        <Link className="artales-button-secondary" href={`/member/admin/customer-care/${task.id}`}>Otevřít úkol</Link>
      </article>)}
      <div className="artales-account-actions artales-account-actions--inline">
        {offset>0?<Link href={pageHref(Math.max(0,offset-40))}>Předchozí</Link>:null}
        {offset+40<(closed?queue.closed:queue.open)?<Link href={pageHref(offset+40)}>Další</Link>:null}
      </div>
    </>}
  </main>;
}
