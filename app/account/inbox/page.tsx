import Link from "next/link";
import { requireAccountProfile } from "@/lib/account";
import { getCookieLocale,resolveProfileLocale } from "@/lib/i18n/server";
import { isProfileComplete } from "@/lib/profileValidation";
import { normalizeRole } from "@/lib/permissions";
import { getWelcomeUnlockStatus } from "@/lib/entitlements";
import { parseInboxCursor, type InboxMessage } from "@/lib/inboxContract";
import { getInboxUnreadCount, readInbox } from "@/lib/inboxServer";
import { markInboxReadAction } from "./actions";

export const dynamic="force-dynamic";
const categoryLabels={
  cs:{welcome:"Uvítání",information:"Informace",transaction:"Transakce",action_required:"Vyžaduje pozornost",support:"Podpora",reward:"Odměna",system:"Systém"},
  en:{welcome:"Welcome",information:"Information",transaction:"Transaction",action_required:"Action required",support:"Support",reward:"Reward",system:"System"},
};
const links={
  library:{href:"/account/library",cs:"Otevřít knihovnu",en:"Open library"},
  gallery:{href:"/gallery",cs:"Prohlédnout galerii",en:"Browse gallery"},
  credits:{href:"/account/credits",cs:"AT kredity",en:"AT Credits"},
  membership:{href:"/account/membership",cs:"Členství",en:"Membership"},
};
function Message({message,locale,welcomeAvailable}:{message:InboxMessage;locale:"cs"|"en";welcomeAvailable:boolean}){
  const cs=locale==="cs";
  const dest=message.destination?links[message.destination]:null;
  return <article className={`artales-account-card artales-inbox-message${message.readAt?"":" artales-inbox-message--unread"}`}>
    <div className="artales-inbox-message__meta">
      <span className="artales-account-card__label">{categoryLabels[locale][message.category]}</span>
      <time dateTime={message.createdAt} className="artales-account-muted">{new Intl.DateTimeFormat(cs?"cs-CZ":"en-GB",{dateStyle:"medium",timeStyle:"short",timeZone:"Europe/Prague"}).format(new Date(message.createdAt))}</time>
      {!message.readAt?<span className="artales-account-card__label">{cs?"Nepřečteno":"Unread"}</span>:null}
    </div>
    <h2>{cs?message.subjectCs:message.subjectEn}</h2>
    <p className="artales-inbox-message__body">{cs?message.bodyCs:message.bodyEn}</p>
    {message.actionRequired?<p role="status">{cs?"Tato zpráva vyžaduje pozornost i po přečtení.":"This message requires attention even after it has been read."}</p>:null}
    {message.category==="welcome"&&welcomeAvailable?<p>{cs?"Tvé uvítací odemčení je nyní k dispozici v knihovně.":"Your welcome unlock is currently available in your library."}</p>:null}
    <div className="artales-account-actions artales-account-actions--inline">
      {dest?<Link className="artales-button-secondary" href={dest.href}>{dest[locale]}</Link>:null}
      {message.category==="welcome"?<Link className="artales-button-secondary" href="/account/membership">{cs?"Jak funguje členství":"How membership works"}</Link>:null}
      {!message.readAt?<form action={markInboxReadAction}>
        <input type="hidden" name="message_id" value={message.id}/>
        <button className="artales-button-secondary" type="submit">{cs?"Označit jako přečtené":"Mark as read"}</button>
      </form>:null}
    </div>
  </article>;
}
export default async function InboxPage({searchParams}:{searchParams?:Promise<Record<string,string|string[]|undefined>>}){
  const profile=await requireAccountProfile();
  const params=(await searchParams)??{};
  const locale=resolveProfileLocale(profile,await getCookieLocale());
  const cs=locale==="cs";
  const cursor=parseInboxCursor(params.before,params.id);
  let page:Awaited<ReturnType<typeof readInbox>>|null=null;
  try{page=await readInbox(cursor);}catch{ /* no false empty state */ }
  const unread=await getInboxUnreadCount();
  const welcomeAvailable=page?.messages.some(m=>m.category==="welcome")&&normalizeRole(profile.role)==="reader"&&isProfileComplete(profile)
    ?(await getWelcomeUnlockStatus(profile.id)).available:false;
  return <section className="artales-account-page">
    <p className="artales-account-kicker">{cs?"Můj účet":"My account"}</p>
    <h1>{cs ? "Zprávy" : "Inbox"}</h1>
    <p className="artales-account-lede">{cs?"Zprávy od ARTales, informace o tvém účtu a důležitá upozornění.":"Messages from ARTales, account information and important notices."}</p>
    <aside className="artales-account-card artales-inbox-help"><h2>{cs ? "Potřebuješ odpovědět?" : "Need to reply?"}</h2><p>{cs ? "Z tohoto přehledu zatím nelze odpovědět přímo. Napiš nám e-mailem a uveď předmět zprávy nebo ID případu, pokud je uvedené." : "Direct replies are not available here yet. Email us with the message subject or case ID, if shown."}</p><div className="artales-account-actions artales-account-actions--inline"><Link className="artales-button-secondary" href="/legal/contact">{cs ? "Kontakt ARTales" : "Contact ARTales"}</Link><Link className="artales-button-secondary" href="/account/settings">{cs ? "Nastavení komunikace" : "Contact preferences"}</Link></div></aside>
    {unread===null?<p className="artales-account-muted">{cs?"Počet nepřečtených zpráv není dostupný.":"Unread count is unavailable."}</p>:<p>{cs?`Nepřečtené zprávy: ${unread}`:`Unread messages: ${unread}`}</p>}
    {params.error?<p role="alert">{cs?"Zprávu se nepodařilo označit jako přečtenou. Zkontroluj její aktuální stav.":"The message could not be marked as read. Please check its current status."}</p>:null}
    {!page?<p role="alert">{cs?"Zprávy nyní nelze načíst. Zkus to prosím znovu.":"Messages could not be loaded. Please try again."}</p>:
      <div className="artales-inbox-list">
        {page.messages.length===0?<p>{cs?"Zatím tu nejsou žádné zprávy.":"There are no messages here yet."}</p>:page.messages.map(message=><Message key={message.id} message={message} locale={locale} welcomeAvailable={welcomeAvailable}/>)}
        <div className="artales-account-actions artales-account-actions--inline">
          {cursor?<Link className="artales-button-secondary" href="/account/inbox">{cs?"Nejnovější zprávy":"Latest messages"}</Link>:null}
          {page.next?<Link className="artales-button-secondary" href={`/account/inbox?${new URLSearchParams({before:page.next.createdAt,id:page.next.id})}`}>{cs?"Starší zprávy":"Older messages"}</Link>:null}
        </div>
      </div>}
  </section>;
}

