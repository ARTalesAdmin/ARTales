import Link from "next/link";
import {requireAdmin} from "@/lib/guards";
import {listCustomerCare} from "@/lib/customerCareServer";
import {careLabels,careDate} from "./labels";
export const dynamic="force-dynamic";
export default async function CustomerCarePage({searchParams}:{searchParams?:Promise<Record<string,string|string[]|undefined>>}){
  const actor=await requireAdmin();
  const params=(await searchParams)??{};
  const offset=typeof params.offset==="string"&&/^\d+$/.test(params.offset)?Math.min(1000000,Number(params.offset)):0;
  let queue:Awaited<ReturnType<typeof listCustomerCare>>|null=null;
  try{queue=await listCustomerCare(actor.id,offset);}catch{/* unknown is not an empty queue */}
  return <main className="artales-admin-dashboard">
    <div className="artales-admin-dashboard__header"><div><h1>Zákaznická péče</h1><p>Ruční kontakt, doložené odpovědi a termíny posouzení. Žádné automatické odesílání ani ekonomické zásahy.</p></div>
      <Link className="artales-button-secondary" href="/member/admin/dashboard">Dashboard</Link></div>
    {!queue?<p role="alert">Úkoly se nepodařilo načíst. Počty nejsou dostupné.</p>:<>
      <section className="artales-member-panel"><p>Otevřeno: <strong>{queue.open}</strong> · Čeká na kontakt/odpověď: <strong>{queue.waiting}</strong> · Po termínu posouzení: <strong>{queue.overdue}</strong></p></section>
      {queue.tasks.length===0?<p>Na této stránce nejsou otevřené úkoly.</p>:queue.tasks.map(task=><article key={task.id} className="artales-member-panel">
        <h2>{careLabels[task.state]}</h2><p>{task.reason} · případ {task.caseId}</p>
        <p>Termín posouzení: {careDate(task.dueAt)}{task.dueAt&&Date.parse(task.dueAt)<=Date.now()?" · Po termínu – prověřit":""}</p>
        <Link className="artales-button-secondary" href={`/member/admin/customer-care/${task.id}`}>Otevřít úkol</Link>
      </article>)}
      <div className="artales-account-actions artales-account-actions--inline">
        {offset>0?<Link href={`/member/admin/customer-care?offset=${Math.max(0,offset-40)}`}>Předchozí</Link>:null}
        {offset+40<queue.open?<Link href={`/member/admin/customer-care?offset=${offset+40}`}>Další</Link>:null}
      </div>
    </>}
  </main>;
}
