import "../care.css";
import Link from "next/link";
import { requireAdmin } from "@/lib/guards";
import { getCookieLocale, resolveProfileLocale } from "@/lib/i18n/server";
import { adminMailRows, automaticMailAvailable, manualMailAvailable } from "@/lib/transactionalMailServer";
import { isMailId, isMailKind, prepareMail, subjectFor, type MailKind } from "@/lib/transactionalMail";
import { documentMailAction } from "./actions";

export const dynamic="force-dynamic";
export default async function DocumentMailPage({searchParams}:{searchParams:Promise<{page?:string;reference?:string;kind?:string;result?:string}>}){
  const admin=await requireAdmin();
  const cs=resolveProfileLocale(admin,await getCookieLocale())==="cs";
  const t=(cz:string,en:string)=>cs?cz:en;
  const p=await searchParams;
  const detail=isMailId(p.reference)&&isMailKind(p.kind);
  const page=detail?1:Math.min(100000,Math.max(1,Number.parseInt(p.page??"1",10)||1));
  const rows=await adminMailRows(page,detail?p.reference:undefined,detail?p.kind as MailKind:undefined);
  const base="/member/admin/customers/mail";
  const href=(reference:string,kind:MailKind)=>base+"?"+new URLSearchParams({reference,kind});
  const auto=automaticMailAvailable(),manual=manualMailAvailable();
  const statuses:Record<string,string>={
    started:t("Pokus zahájen – ověřte výsledek","Attempt started – check outcome"),
    unknown:t("Nejistý výsledek","Unknown outcome"),
    not_sent:t("Neodesláno","Not sent"),
    provider_accepted:t("Přijato poskytovatelem, nikoli doručeno","Accepted by provider, not proof of delivery"),
    "email.sent":t("Poskytovatel odeslal","Provider sent"),
    "email.delivered":t("Doručeno dle Resend (nikoli přečteno)","Delivered per Resend (not read)"),
    "email.delivery_delayed":t("Doručení zpožděno","Delivery delayed"),
    "email.bounced":t("Nedoručitelné","Bounced"),
    "email.failed":t("Selhalo","Failed"),
    "email.suppressed":t("Potlačeno","Suppressed"),
    "email.complained":t("Stížnost","Complaint"),
  };
  return <main className="artales-admin-dashboard artales-care care-directory" lang={cs?"cs":"en"}>
    <div className="artales-admin-dashboard__header"><div><h1>{t("Obchodní e-maily","Transactional email")}</h1>
      <p>{t("Doručování originálních dokladů. Stav nikdy nemění objednávku, kredity ani odstoupení.","Delivery of original documents. Status never changes an order, credits or withdrawal.")}</p></div>
      <Link className="artales-button-secondary" href={detail?base:"/member/admin/customers"}>{t("Zpět","Back")}</Link>
    </div>
    {!auto&&<p role="status">{t("Automatické odesílání není povoleno nebo nakonfigurováno.","Automatic sending is disabled or not configured.")}</p>}
    {!manual&&<p>{t("Mimo produkci je stránka pouze pro čtení.","Outside production this page is read-only.")}</p>}
    {p.result&&<p role="status">{t("Stav po akci je uveden níže. Při nejistém výsledku neopakujte odeslání.","See the durable status below. Do not repeat a send with an unknown outcome.")}</p>}
    {!rows?<p role="alert">{t("Evidence není dostupná.","Evidence unavailable.")}</p>:rows.length===0?<p>{t("Žádné doklady.","No documents.")}</p>:rows.slice(0,25).map(r=>{
      const subject=subjectFor(r.kind,r.locale,r.reference);
      const draft=r.content&&r.recipient?prepareMail({...r,attempt_id:r.reference,subject},r.reference,r.kind):null;
      const hidden=<><input type="hidden" name="reference" value={r.reference}/><input type="hidden" name="kind" value={r.kind}/></>;
      const delivered=r.events.some(e=>e.type==="email.delivered"||e.type==="email.complained");
      const failed=r.events.some(e=>["email.bounced","email.failed","email.suppressed"].includes(e.type));
      const canReserve=manual&&!r.reserved_at&&!!draft&&!delivered&&(!r.outcome||
        (!!r.started_at&&Date.now()-Date.parse(r.started_at)>300000&&(r.outcome!=="provider_accepted"||failed)));
      return <section className="artales-member-panel" key={r.reference+":"+r.kind}>
        <h2>{detail?subject:<Link href={href(r.reference,r.kind)}>{subject}</Link>}</h2>
        <p>{r.issued_at} · {r.recipient??t("Kontakt vyžaduje kontrolu","Contact needs review")}</p>
        <p>{r.outcome?statuses[r.outcome]??r.outcome:t("Čeká na odeslání","Pending dispatch")}</p>
        {r.events.length>0&&<ul>{r.events.map((e,i)=><li key={i}>{statuses[e.type]??e.type} · {e.at}</li>)}</ul>}
        {r.reserved_at&&<p>{r.sent_at?t("Ruční odeslání potvrzeno operátorem (bez důkazu doručení)","Manual send attested by operator (not proof of delivery)"):t("Ruční odeslání rezervováno","Manual send reserved")} · {r.manual_sender} · {r.sent_at??r.reserved_at}</p>}
        {r.external_reference&&<p>{t("Externí reference","External reference")}: {r.external_reference}</p>}
        {detail&&<>
          {r.provider_id&&<p>Resend ID: {r.provider_id}</p>}
          <p>SHA-256: <code style={{overflowWrap:"anywhere"}}>{r.sha256}</code></p>
          {draft&&<><p>{t("Text zprávy","Email text")}:</p><pre style={{whiteSpace:"pre-wrap"}}>{draft.body.text}</pre></>}
          <Link className="artales-button-secondary" href={base+"/download?"+new URLSearchParams({reference:r.reference,kind:r.kind})}>{t("Stáhnout původní TXT","Download original TXT")}</Link>
          {auto&&r.can_attempt&&<form action={documentMailAction}>{hidden}<button className="artales-button-primary" name="action" value="send">{t("Odeslat přes Resend","Send via Resend")}</button></form>}
          {canReserve&&<form className="artales-member-inline-form" action={documentMailAction}>{hidden}
            <label>{t("Skutečný odesílatel","Actual sender")} <select name="sender" defaultValue="info@artales.net"><option>info@artales.net</option><option>payments@artales.net</option><option>support@artales.net</option></select></label>
            <label><input type="checkbox" name="reviewed" value="yes" required/> {t("Ověřil/a jsem příjemce a Resend; zpráva nebyla doručena ani není na cestě.","I verified the recipient and Resend; the message has not been delivered and is not in flight.")}</label>
            <button className="artales-button-secondary" name="action" value="reserve">{t("Rezervovat ruční odeslání","Reserve manual send")}</button>
          </form>}
          {manual&&r.reserved_at&&!r.sent_at&&r.reserved_by===admin.id&&<form className="artales-member-inline-form" action={documentMailAction}>{hidden}
            <p>{t("Po ověření aktuálních událostí odešlete v Zoho na uvedenou adresu z rezervovaného odesílatele, s přesným předmětem a originální přílohou. Poté potvrďte skutečné odeslání.","After checking current events, send in Zoho to the shown address using the reserved sender, exact subject and original attachment. Then record the actual send.")}</p>
            {delivered&&<p role="alert">{t("Pozor: mezitím přišla událost doručení/stížnosti. Neodesílejte znovu.","Warning: a delivery/complaint event has arrived. Do not send again.")}</p>}
            <label>{t("ID odeslané zprávy / reference","Sent message ID / reference")} <input name="external_reference" required minLength={3} maxLength={254}/></label>
            <label><input type="checkbox" name="sent" value="yes" required/> {t("Skutečně odesláno mimo ARTales","Actually sent outside ARTales")}</label>
            <button className="artales-button-primary" name="action" value="confirm">{t("Evidovat odeslání","Record send")}</button>
          </form>}
        </>}
      </section>;
    })}
    {!detail&&<nav>{page>1&&<Link href={base+"?page="+(page-1)}>{t("Předchozí","Previous")}</Link>} {" "}{(rows?.length??0)>25&&<Link href={base+"?page="+(page+1)}>{t("Další","Next")}</Link>}</nav>}
  </main>;
}
