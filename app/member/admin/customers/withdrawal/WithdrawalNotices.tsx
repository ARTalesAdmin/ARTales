import Link from "next/link";
import { listAdminWithdrawals, type AdminWithdrawal } from "@/lib/withdrawalServer";
import { displayDate } from "@/lib/adminCustomerCare";
import { attachWithdrawalAction } from "../actions";
export default async function WithdrawalNotices({caseId=null,page=1,error,path,result:preloaded}:{caseId?:string|null;page?:number;error?:string;path?:string;result?:{total:number;items:AdminWithdrawal[]}|null}) {
  const result=preloaded === undefined ? await listAdminWithdrawals(caseId,page) : preloaded;
  const pageHref=(n:number)=>path ? path+"?noticepage="+n+"#withdrawals" : "/member/admin/customers/cases?withdrawal=1&noticepage="+n+"#withdrawals";
  return <section className="artales-member-panel" id="withdrawals">
    <h2>{caseId ? "Prohlášení o odstoupení" : "Nepřiřazená prohlášení o odstoupení"}</h2>
    {!caseId && <p>Identitu a smlouvu nejprve prověřte. Samotné nepřiřazené prohlášení nemění žádný účet ani platbu.</p>}
    {error && <p role="alert">Přiřazení není potvrzeno. Ověřte údaje a stav případu; neopakujte žádnou externí operaci.</p>}
    {!result ? <p role="status">Evidence prohlášení není dostupná.</p> : result.items.length===0 ? <p>Žádné prohlášení.</p> : <>
      {result.items.map(n=><article key={n.id} className="artales-member-panel">
        <p><strong>{n.customer_name}</strong> · {displayDate(n.submitted_at)}</p>
        <p>ID: {n.id} · {n.link_method === "owned_order" ? "Přiřazeno podle vlastnictví objednávky" : n.link_method === "admin_review" ? "Ručně přiřazeno" : "Dosud nepřiřazeno"}</p>
        <pre style={{whiteSpace:"pre-wrap",overflowWrap:"anywhere"}}>{n.acknowledgement}</pre>
        <p>Potvrzení je vystaveno jako text; tato evidence sama nedokládá jeho odeslání ani výsledek refundace.</p>
        {!caseId && n.link_method && <p role="alert">Původní případ již není dostupný. Historické přiřazení zůstává zachováno; nutné individuální vypořádání.</p>}
        {!caseId && !n.link_method && <form action={attachWithdrawalAction} className="artales-member-inline-form">
          <input type="hidden" name="notice_id" value={n.id}/>
          <label>ID ověřeného zákazníka<input name="user_id" defaultValue={n.submitted_by??""} required maxLength={36}/></label>
          <label>ID ověřené objednávky (pokud existuje)<input name="order_id" maxLength={36}/></label>
          <label>ID existujícího otevřeného případu (volitelné)<input name="case_id" maxLength={36}/></label>
          <label><input type="checkbox" required name="attested" value="yes"/> Ověřil/a jsem příslušnost zákazníka a smlouvy. Přiřazení není schválením refundace.</label>
          <button type="submit" className="artales-button-primary">Přiřadit k případu</button>
          <Link href="/member/admin/customers">Vyhledat zákazníka</Link>
        </form>}
      </article>)}
      <nav className="artales-admin-pagination"><span>{result.total} prohlášení</span>{page>1&&<Link href={pageHref(page-1)}>Předchozí</Link>}{result.total>page*25&&<Link href={pageHref(page+1)}>Další</Link>}</nav>
    </>}
  </section>;
}
