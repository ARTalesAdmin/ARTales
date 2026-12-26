import { getCookieLocale, resolveProfileLocale } from "@/lib/i18n/server";
import { careTranslator, careDate, careCode, type CareTranslate } from "@/lib/i18n/customerCare";
import "../../../care.css";
import WithdrawalEconomicsPanel from "../../../withdrawal/WithdrawalEconomics";
import WithdrawalNotices from "../../../withdrawal/WithdrawalNotices";
import { senders, recommendedSender, caseEmail, caseReplyDrafts } from "@/lib/customerMail";
import Link from "next/link";
import { notFound } from "next/navigation";
import { randomUUID } from "node:crypto";
import { requireAdmin } from "@/lib/guards";
import {
  readCase,
  caseCategory,
  caseState,
  caseStates,
  safePage,
} from "@/lib/adminCustomerCare";
import { appendCaseEventAction } from "../../../actions";

export const dynamic = "force-dynamic";
const errors: Record<string, string> = {
  stale_case: "Případ mezitím někdo změnil. Před dalším krokem zkontrolujte aktuální historii.",
  case_closed: "Případ je uzavřený. Nejdříve ho znovu otevřete.",
  withdrawal_hold_pending: "Před uzavřením je třeba vypořádat rezervované AT.",
  economic_review_pending: "Navázaná ekonomická korekce stále vyžaduje posouzení. Případ zůstává otevřený.",
  recipient_unavailable: "Inbox příjemce není dostupný.",
  inbox_duplicate:
    "Zpráva se stejným předmětem a textem už v případu existuje. Do Inboxu se znovu neodeslala.",
  duplicate:
    "Tento identifikátor už byl zaznamenán. Před dalším krokem zkontrolujte historii; neopakujte externí platbu ani odeslání.",
  invalid_sender: "Zadejte použitou adresu na doméně artales.net.",
  invalid: "Zkontrolujte povinná pole a potvrzení.",
  unconfirmed: "Výsledek není potvrzen. Zkontrolujte historii před jakýmkoli opakováním externího kroku.",
};
const eventLabels: Record<string, string> = {
  status: "Stav",
  note: "Interní poznámka",
  email: "E-mail – ruční záznam",
  bank: "Kontrola banky – ruční záznam",
  refund: "Refundace – ruční doklad",
  inbox: "Inbox",
};

function Hidden({
  kind,
  id,
  caseId,
  revision,
}: {
  kind: string;
  id: string;
  caseId: string;
  revision: number;
}) {
  return (
    <>
      <input type="hidden" name="user_id" value={id} />
      <input type="hidden" name="case_id" value={caseId} />
      <input type="hidden" name="revision" value={revision} />
      <input type="hidden" name="request_id" value={randomUUID()} />
      <input type="hidden" name="kind" value={kind} />
    </>
  );
}
function Attest({ label }: { label: string }) {
  return (
    <label>
      <input type="checkbox" name="attested" value="yes" required /> {label}
    </label>
  );
}
function ExternalFields({t}:{t:CareTranslate}) {
  return (
    <>
      <label>{t("Skutečný identifikátor / odkaz na doklad")}{" "}<input name="reference" maxLength={200} required />
      </label>
      <label>{t("Datum skutečného kroku")}{" "}<input name="occurred_on" type="date" required />
      </label>
    </>
  );
}

export default async function CustomerCasePage({
  params,
  searchParams,
}: {
  params: Promise<{ id: string; caseId: string }>;
  searchParams: Promise<{ error?: string; saved?: string; page?: string; noticepage?: string; economic?: string }>;
}) {
  const admin = await requireAdmin();
  const uiLocale = resolveProfileLocale(admin, await getCookieLocale());
  const t = careTranslator(uiLocale);
  const displayDate = (value: string | null | undefined) => careDate(value, uiLocale);
  const { id, caseId } = await params;
  const query = await searchParams;
  const eventPage = safePage(query.page);
  const d = await readCase(id, caseId, eventPage);
  if (!d) notFound();
  const { profile: p, item: c, events, qr } = d;
  const canWrite = !events.error;
  const closed = c.status === "closed";
  const mail = caseEmail(c.id, p.email);
  const path = "/member/admin/customers/" + id;
  return (
    <main className="artales-admin-dashboard artales-care" lang={uiLocale}>
      <div className="artales-admin-dashboard__header">
        <div>
          <span className="care-kicker">{t("Detail případu")}</span>
          <p>
            <Link href="/member/admin/customers/cases">{t("Případy")}</Link> ·{" "}
            <Link href={path}>{p.display_name || p.email || p.id}</Link>
          </p>
          <h1>{t(caseCategory(c.category))}</h1>
          <p>
            <span className="care-state" data-state={c.status}>
              {t(caseState(c.status))}
            </span>{" "}
            · {displayDate(c.updated_at)}
          </p>
        </div>
      </div>
      {query.error ? (
        <p role="alert">{t(Object.hasOwn(errors, query.error) ? errors[query.error] : errors.unconfirmed)}</p>
      ) : null}
      {query.saved && events.data?.some((e) => e.id === query.saved) ? (
        <p role="status">{t("Záznam je v historii případu.")}</p>
      ) : null}
      <nav className="care-jumps" aria-label={t("Oddíly případu")}>
        <a href="#history">{t("Historie")}</a>
        {canWrite && <a href="#step">{closed ? t("Znovu otevřít") : t("Další krok")}</a>}
        {canWrite && !closed && (
          <>
            <a href="#contact">{t("Komunikace")}</a>
            <a href="#bank">{t("Banka")}</a>
            <a href="#refund">{t("Refundace")}</a>
            <a href="#note">{t("Poznámka")}</a>
          </>
        )}
      </nav>
      {c.category === "refund" && <WithdrawalEconomicsPanel locale={uiLocale} user={id} caseId={c.id} revision={c.revision} closed={closed||!canWrite} feedback={query.economic}/> }
      {c.category === "refund" && <WithdrawalNotices locale={uiLocale} caseId={c.id} page={safePage(query.noticepage)} path={path+"/cases/"+c.id}/>}
      <section className="artales-member-panel">
        <h2>{t("Situace")}</h2>
        <p style={{ whiteSpace: "pre-wrap" }}>{c.description}</p>
        <small>
          ID: {c.id}{" "}{t("· založil")}{" "}{c.created_by} · {displayDate(c.created_at)}
        </small>
        <p>
          {t("Kontakt:")} {p.preferred_contact_channel === "inbox" ? careCode("inbox", uiLocale) : "E-mail"} · {p.email} · {t("jazyk")}{" "}
          {p.preferred_locale || t("neuveden")}
        </p>
        {c.order_id ? (
          <>
            <p>{t("Objednávka:")}{" "}{c.order_id}</p>
            {qr?.available && qr.orders[0] ? (
              <Link
                className="artales-button-secondary"
                href={`/member/admin/payments?status=all&order=${c.order_id}`}
              >{t("Otevřít existující QR operace")}{" "}</Link>
            ) : null}
            {qr?.available && qr.orders[0] ? (
              <p>
                {qr.orders[0].formattedAmount} · {careCode(qr.orders[0].status, uiLocale)} · {careCode(qr.orders[0].paymentStatus, uiLocale)}
                {qr.orders[0].correction
                  ? ` · ${t("Ekonomická korekce")} ${qr.orders[0].correction.caseId} (${careCode(qr.orders[0].correction.outcome, uiLocale)})`
                  : ""}
              </p>
            ) : (
              <p>{t("QR detail není dostupný nebo nejde o QR objednávku.")}</p>
            )}
          </>
        ) : null}
        <p>{t("Uzavření evidence samo neupravuje AT, přístup, objednávku ani peníze.")}</p>
      </section>
      <section className="artales-member-panel">
        <h2 id="history">{t("Historie")}</h2>
        {events.error ? (
          <p role="alert">{t("Historie není dostupná. Akce jsou vypnuté do opětovného načtení.")}</p>
        ) : (
          <>
            <p>{t("Zobrazeno")}{" "}{events.data.length}{" "}{t("z")}{" "}{events.count ?? "?"}{" "}{t("(strana")}{" "}{eventPage}).
            </p>
            {events.data.length === 0 ? (
              <p>{t("Zatím bez dalších kroků.")}</p>
            ) : (
              events.data.map((e) => (
                <article key={e.id} className="artales-member-panel">
                  <h3>
                    {t(eventLabels[e.kind] || e.kind)}
                    {e.new_status ? " · " + t(caseState(e.new_status)) : ""}
                  </h3>
                  <p>
                    {displayDate(e.created_at)} · {e.actor_id}
                  </p>
                  {e.kind === "email" ? <p>{t("Odesláno z adresy")}{" "}{e.sender_alias}</p> : null}
                  {e.subject ? <strong>{e.subject}</strong> : null}
                  <p style={{ whiteSpace: "pre-wrap" }}>{e.note}</p>
                  {e.external_ref ? (
                    <p>{t("Doklad:")}{" "}{e.external_ref} · {e.occurred_on}
                    </p>
                  ) : null}
                  {e.amount_minor ? (
                    <p>{t("Evidovaná částka:")}{" "}{(e.amount_minor / 100).toFixed(2)} {e.currency}
                    </p>
                  ) : null}
                  {e.message_id ? (
                    <p>
                      Inbox ·{" "}
                      {!d.readAt
                        ? t("Přečtení nelze ověřit")
                        : d.readAt.has(e.message_id)
                          ? t("Označeno jako přečtené") + displayDate(d.readAt.get(e.message_id))
                          : t("Bez potvrzení přečtení")}{" "}{t("· Přečtení není souhlas.")}{" "}</p>
                  ) : null}
                </article>
              ))
            )}
            <nav className="artales-admin-pagination">
              {eventPage > 1 ? <Link href={`?page=${eventPage - 1}`}>{t("Předchozí")}</Link> : <span />}
              <span>{t("Strana")}{" "}{eventPage}</span>
              {(events.count ?? 0) > eventPage * 100 ? (
                <Link href={`?page=${eventPage + 1}`}>{t("Další")}</Link>
              ) : (
                <span />
              )}
            </nav>
          </>
        )}
      </section>
      {canWrite ? (
        <section className="artales-member-panel">
          <h2 id="step">{closed ? t("Znovu otevřít") : t("Další krok / uzavření")}</h2>
          <form action={appendCaseEventAction} className="artales-member-inline-form">
            <Hidden id={id} caseId={caseId} revision={c.revision} kind="status" />
            <label>{t("Stav")}{" "}
              <select name="status" required defaultValue="">
                <option value="" disabled>{t("Vyberte stav")}{" "}</option>
                {Object.entries(caseStates)
                  .filter(([v]) => (closed ? v === "open" : v !== c.status))
                  .map(([v, l]) => (
                    <option key={v} value={v}>
                      {t(l)}
                    </option>
                  ))}
              </select>
            </label>
            <label>{t("Výsledek nebo důvod čekání")}{" "}<textarea name="note" maxLength={6000} required rows={3} />
            </label>
            <Attest label={t("Potvrzuji uvedený stav. Pokud případ uzavírám, nečeká na další potřebnou akci; finanční operace musí mít vlastní doložený výsledek.")} />
            <button className="artales-button-primary">
              {closed ? t("Znovu otevřít případ") : t("Uložit stav případu")}
            </button>
          </form>
        </section>
      ) : null}
      {canWrite && !closed ? (
        <section className="artales-member-panel">
          <h2>{uiLocale === "cs" ? "Komunikace se zákazníkem" : "Customer communication"}</h2>
          <details className="care-message-drafts">
            <summary>{uiLocale === "cs" ? "Texty pro ruční odpověď" : "Manual reply drafts"}</summary>
            <p>{uiLocale === "cs" ? "Vyberte jazyk zákazníka, upravte text podle skutečného stavu a zkopírujte ho do zprávy nebo e-mailu. Výběr nic neodesílá ani nezaznamenává." : "Choose the customer's language, edit the text to reflect the actual situation, and copy it into a message or email. Selecting a draft does not send or record anything."}</p>
            {(["cs","en"] as const).filter(l => !["cs","en"].includes(p.preferred_locale ?? "") || l === p.preferred_locale).map(l => (
              <div key={l} lang={l}>
                <h3>{l === "cs" ? "Čeština" : "English"}</h3>
                {caseReplyDrafts(l).map(draft => <details key={draft.title}><summary>{draft.title}</summary><p className="care-draft-body">{draft.body}</p></details>)}
              </div>
            ))}
          </details>
        </section>
      ) : null}
      {canWrite && !closed ? (
        <div className="artales-admin-dashboard__columns">
          <section className="artales-member-panel">
            <h2 id="contact">{t("Odeslat do Inboxu")}</h2>
            <p>{t("Napište zprávu v jazyce zákazníka (")}{p.preferred_locale || t("ověřte jazyk")}{t("). Neukládá se překlad; stejný text se zobrazí v obou jazykových verzích. Inbox neodesílá e-mail. Do zprávy se připojí ID případu.")}{" "}</p>
            {p.is_active ? (
              <form action={appendCaseEventAction} className="artales-member-inline-form">
                <Hidden id={id} caseId={caseId} revision={c.revision} kind="inbox" />
                <label>{t("Předmět")}{" "}<input name="subject" required maxLength={200} />
                </label>
                <label>{t("Zpráva")}{" "}<textarea name="note" required maxLength={5900} rows={6} />
                </label>
                <Attest
                  label={
                    p.preferred_contact_channel === "inbox"
                      ? t("Potvrzuji odeslání zákazníkovi do Inboxu.")
                      : t("Zákazník nepreferuje Inbox. Přesto potvrzuji tento kanál.")
                  }
                />
                <button className="artales-button-primary">{t("Odeslat do Inboxu")}</button>
              </form>
            ) : (
              <p>{t("Neaktivní účet – odesílání zakázáno.")}</p>
            )}
          </section>
          <section className="artales-member-panel">
            <h2>{t("E-mail mimo ARTales")}</h2>
            <p>{t("V Zoho vyberte v poli Od doporučenou adresu")}{" "}<strong>{recommendedSender(c.category)}</strong>{" "}{t("nebo jiný vhodný alias.")}{" "}</p>
            <p>{t("Předmět pro ruční vložení")}{" "}<code>{mail.subject}</code>
            </p>
            {mail.href ? (
              <a className="artales-button-secondary" href={mail.href}>{t("Otevřít e-mail s ID případu")}{" "}</a>
            ) : null}
            <p>{t("Po odeslání zkontrolujte adresu v odeslané poště a zapište ji sem.")}</p>
            <form action={appendCaseEventAction} className="artales-member-inline-form">
              <Hidden id={id} caseId={caseId} revision={c.revision} kind="email" />
              <label>{t("Skutečná adresa odesílatele")}{" "}<input
                  type="email"
                  name="sender_alias"
                  list="case-senders"
                  autoComplete="off"
                  required
                  maxLength={76}
                  placeholder="alias@artales.net"
                />
              </label>
              <datalist id="case-senders">
                {Object.values(senders).map((address) => (
                  <option key={address} value={address} />
                ))}
              </datalist>
              <ExternalFields t={t} />
              <label>{t("Obsah / shrnutí skutečného kontaktu")}{" "}<textarea name="note" required maxLength={6000} />
              </label>
              <Attest label={t("Potvrzuji, že kontakt již skutečně proběhl a doklad odpovídá tomuto případu.")} />
              <button className="artales-button-primary">{t("Zaznamenat e-mail")}</button>
            </form>
          </section>
          <section className="artales-member-panel">
            <h2 id="bank">{t("Ruční kontrola banky")}</h2>
            <p>{t("Neprovede změnu platby. Pro skutečné potvrzení QR použijte existující QR operaci.")}</p>
            <form action={appendCaseEventAction} className="artales-member-inline-form">
              <Hidden id={id} caseId={caseId} revision={c.revision} kind="bank" />
              <ExternalFields t={t} />
              <label>{t("Výsledek kontroly (včetně částky a měny, pokud nalezena)")}{" "}
                <textarea name="note" required maxLength={6000} />
              </label>
              <Attest label={t("Kontrolu jsem skutečně provedl/a.")} />
              <button className="artales-button-primary">{t("Zaznamenat kontrolu")}</button>
            </form>
          </section>
          <section className="artales-member-panel">
            <h2 id="refund">{t("Skutečná externí refundace")}</h2>
            <p>{t("Jen ruční evidence již vrácených peněz. Nevrací peníze, nemění objednávku ani AT.")}</p>
            <form action={appendCaseEventAction} className="artales-member-inline-form">
              <Hidden id={id} caseId={caseId} revision={c.revision} kind="refund" />
              <ExternalFields t={t} />
              <label>{t("Vrácená částka")}{" "}<input name="amount" inputMode="decimal" required />
              </label>
              <label>{t("Měna")}{" "}
                <select name="currency" required>
                  <option value="CZK">CZK</option>
                  <option value="EUR">EUR</option>
                </select>
              </label>
              <label>{t("Důvod a výsledek")}{" "}<textarea name="note" required maxLength={6000} />
              </label>
              <Attest label={t("Vrácení peněz skutečně proběhlo; doklad a částka byly ověřeny.")} />
              <button className="artales-button-primary">{t("Zaznamenat vrácení peněz")}</button>
            </form>
          </section>
          <section className="artales-member-panel">
            <h2 id="note">{t("Interní poznámka")}</h2>
            <form action={appendCaseEventAction} className="artales-member-inline-form">
              <Hidden id={id} caseId={caseId} revision={c.revision} kind="note" />
              <label>{t("Poznámka")}{" "}<textarea name="note" required maxLength={6000} />
              </label>
              <Attest label={t("Uložit jako interní záznam, nikoli zprávu zákazníkovi.")} />
              <button className="artales-button-primary">{t("Uložit poznámku")}</button>
            </form>
          </section>
        </div>
      ) : null}
    </main>
  );
}
