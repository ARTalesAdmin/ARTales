import "../care.css";
import Link from "next/link";
import { notFound } from "next/navigation";
import { randomUUID } from "node:crypto";
import { requireAdmin } from "@/lib/guards";
import {
  readCustomerDetails,
  readSelectedOrder,
  displayDate,
  caseCategories,
  caseCategory,
  caseState,
  safePage,
  type HistoryPages,
} from "@/lib/adminCustomerCare";
import { createCaseAction } from "../actions";

export const dynamic = "force-dynamic";
const Section = ({ title, children }: { title: string; children: React.ReactNode }) => (
  <section className="artales-member-panel artales-admin-dashboard__panel">
    <h2>{title}</h2>
    {children}
  </section>
);
const Unavailable = () => <p role="alert">Data nejsou dostupná. Nejde o prázdnou evidenci.</p>;
function Count({ count, shown }: { count: number | null; shown: number }) {
  return (
    <p>
      Zobrazeno {shown} z {count ?? "neznámého počtu"}.
    </p>
  );
}

function Pager({
  section,
  count,
  id,
  pages,
  order,
}: {
  id: string;
  pages: HistoryPages;
  order?: string;
  section: keyof HistoryPages;
  count: number | null;
}) {
  const page = pages[section];
  const href = (n: number) =>
    "/member/admin/customers/" +
    id +
    "?" +
    new URLSearchParams(
      Object.fromEntries(
        Object.entries({ ...pages, ...(order !== undefined ? { order } : {}), [section]: n }).map(
          ([k, v]) => [k, String(v)],
        ),
      ),
    ) +
    "#" +
    section;
  return (
    <nav className="artales-admin-pagination">
      {page > 1 ? <Link href={href(page - 1)}>Předchozí</Link> : <span />}
      <span>Strana {page}</span>
      {(count ?? 0) > page * 50 ? <Link href={href(page + 1)}>Další</Link> : <span />}
    </nav>
  );
}

export default async function CustomerPage({
  params,
  searchParams,
}: {
  params: Promise<{ id: string }>;
  searchParams: Promise<{
    error?: string;
    order?: string;
    ledger?: string;
    entitlements?: string;
    orders?: string;
    messages?: string;
    cases?: string;
  }>;
}) {
  await requireAdmin();
  const { id } = await params;
  const query = await searchParams;
  const pages: HistoryPages = {
    ledger: safePage(query.ledger),
    entitlements: safePage(query.entitlements),
    orders: safePage(query.orders),
    messages: safePage(query.messages),
    cases: safePage(query.cases),
  };
  const d = await readCustomerDetails(id, pages);
  if (!d) notFound();
  const options = [...(d.orders.data ?? [])];
  const selected =
    query.order === undefined
      ? null
      : (options.find((o) => o.id === query.order) ?? (await readSelectedOrder(id, query.order)));
  const caseOrders =
    selected && !options.some((o) => o.id === selected.id) ? [selected, ...options] : options;
  const p = d.profile;
  const preferred =
    p.preferred_contact_channel === "inbox"
      ? "Inbox"
      : p.preferred_contact_channel === "email"
        ? "E-mail"
        : "E-mail (výchozí)";
  const locale = p.preferred_locale === "en" ? "EN" : p.preferred_locale === "cs" ? "CS" : "Neuveden";
  const wallet = d.wallet;
  const receipts = new Map(d.receipts.data?.map((r) => [r.message_id, r.read_at]));
  const verified = new Map<string, number>();
  for (const order of d.orders.data ?? []) {
    const ev = order.metadata?.economic_payment_v1;
    if (
      ev?.order_id === order.id &&
      ev?.provider === order.provider &&
      ev?.verification_method === "admin_attestation" &&
      ev?.currency === order.currency &&
      ev?.amount_minor === order.total_amount_cents &&
      order.provider_payment_id &&
      Number.isSafeInteger(ev.amount_minor) &&
      ev.amount_minor > 0
    ) {
      verified.set(order.currency, (verified.get(order.currency) ?? 0) + ev.amount_minor);
    }
  }
  const qrById = new Map(d.qr.orders.map((o) => [o.id, o]));
  return (
    <main className="artales-admin-dashboard artales-care">
      <div className="artales-admin-dashboard__header">
        <div>
          <span className="care-kicker">Karta zákazníka</span>
          <p>
            <Link href="/member/admin/customers">Zákazníci</Link>
          </p>
          <h1>{p.display_name || p.handle || p.email || p.id}</h1>
          <p>
            {p.email} · {p.is_active ? "Aktivní" : "Neaktivní"} · {p.role}
          </p>
        </div>
        <Link className="artales-button-secondary" href="/member/admin/customers/cases">
          Nevyřešené případy
        </Link>
      </div>
      {query.error ? (
        <p role="alert">
          {query.error === "order_case_exists"
            ? "Pro tuto objednávku a typ již existuje neuzavřený případ. Otevřete jej a doplňte poznámku."
            : "Případ nebyl potvrzen. Zkontrolujte historii a případně opakujte stejný požadavek."}
        </p>
      ) : null}
      <nav className="care-jumps" aria-label="Oddíly karty">
        <a href="#cases">Případy a kontakt</a>
        <a href="#orders">Platby</a>
        <a href="#ledger">Historie AT</a>
        <a href="#entitlements">Knihy</a>
        <a href="#messages">Inbox</a>
      </nav>
      <Section title="Profil">
        <dl className="artales-admin-metric-list">
          <div>
            <dt>ID</dt>
            <dd>{id}</dd>
          </div>
          <div>
            <dt>Handle</dt>
            <dd>{p.handle || "—"}</dd>
          </div>
          <div>
            <dt>Jazyk</dt>
            <dd>{locale}</dd>
          </div>
          <div>
            <dt>Preferovaný kontakt</dt>
            <dd>{preferred}</dd>
          </div>
          <div>
            <dt>Založen</dt>
            <dd>{displayDate(p.created_at)}</dd>
          </div>
          <div>
            <dt>Dokončení profilu</dt>
            <dd>{displayDate(p.profile_completed_at)}</dd>
          </div>
        </dl>
      </Section>
      <Section title="AT a členství">
        {!wallet ? (
          <p role="alert">
            {p.is_active
              ? "Autoritativní zůstatky nejsou dostupné."
              : "Autoritativní wallet RPC není určen pro neaktivní účty."}
          </p>
        ) : (
          <dl className="artales-admin-metric-list">
            <div>
              <dt>AT</dt>
              <dd>{wallet.creditBalance}</dd>
            </div>
            <div>
              <dt>Členská odemčení</dt>
              <dd>{wallet.memberUnlockBalance}</dd>
            </div>
            <div>
              <dt>Členství</dt>
              <dd>
                {wallet.membership
                  ? String(wallet.membership.metadata?.plan ?? "Neznámý plán")
                  : "Bez aktivního členství"}
              </dd>
            </div>
            <div>
              <dt>Platnost</dt>
              <dd>
                {wallet.membership
                  ? `${displayDate(wallet.membership.starts_at)} – ${displayDate(wallet.membership.expires_at)}`
                  : "—"}
              </dd>
            </div>
          </dl>
        )}
        <h3 id="ledger">Historie AT (50 záznamů na stránku)</h3>
        {d.ledger.error ? (
          <Unavailable />
        ) : (
          <>
            <Count count={d.ledger.count} shown={d.ledger.data.length} />
            <div className="artales-admin-table-wrap">
              <table className="artales-admin-table">
                <thead>
                  <tr>
                    <th>Datum</th>
                    <th>Typ</th>
                    <th>Změna</th>
                    <th>Zdroj / poznámka</th>
                  </tr>
                </thead>
                <tbody>
                  {d.ledger.data.map((r) => (
                    <tr key={r.id}>
                      <td>{displayDate(r.created_at)}</td>
                      <td>{r.credit_type}</td>
                      <td>
                        {r.amount > 0 ? "+" : ""}
                        {r.amount}
                      </td>
                      <td>
                        {r.source} · {r.note || "—"}
                      </td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
            <Pager order={query.order} id={id} pages={pages} section="ledger" count={d.ledger.count} />
          </>
        )}
      </Section>
      <div id="entitlements">
        <Section title="Nároky a knihy">
          <p>
            Trvalý přístup má aktivní online_read bez expirace, s již nastalým začátkem. Časové členství není
            trvalé odemčení.
          </p>
          {d.entitlements.error ? (
            <Unavailable />
          ) : (
            <>
              <Count count={d.entitlements.count} shown={d.entitlements.data.length} />
              <div className="artales-admin-table-wrap">
                <table className="artales-admin-table">
                  <thead>
                    <tr>
                      <th>Dílo</th>
                      <th>Typ / zdroj</th>
                      <th>Stav</th>
                      <th>Platnost</th>
                    </tr>
                  </thead>
                  <tbody>
                    {d.entitlements.data.map((r) => {
                      const current =
                        r.is_active &&
                        Date.parse(r.starts_at) <= d.asOf &&
                        (!r.expires_at || Date.parse(r.expires_at) > d.asOf);
                      const work = Array.isArray(r.works) ? r.works[0] : r.works;
                      return (
                        <tr key={r.id}>
                          <td>{work?.title || r.work_id || "—"}</td>
                          <td>
                            {r.entitlement_type} · {r.source}
                          </td>
                          <td>
                            {current
                              ? r.entitlement_type === "online_read" && !r.expires_at
                                ? "Trvalý přístup"
                                : "Aktivní"
                              : "Neaktivní / mimo platnost"}
                          </td>
                          <td>
                            {displayDate(r.starts_at)} – {displayDate(r.expires_at)}
                          </td>
                        </tr>
                      );
                    })}
                  </tbody>
                </table>
              </div>
              <Pager
                order={query.order}
                id={id}
                pages={pages}
                section="entitlements"
                count={d.entitlements.count}
              />
            </>
          )}
          <Link className="artales-button-secondary" href="/member/entitlements">
            Existující správa nároků
          </Link>
        </Section>
      </div>
      <div id="orders">
        <Section title="Objednávky a platby">
          <p>
            Částky objednávek jsou uvedeny v původní měně. Nejde o potvrzení skutečného přijetí ani účetní
            součet.
          </p>
          {!d.orders.error ? (
            <p>
              Ruční potvrzení plateb podle kanonického důkazu na této stránce (hrubé, bez odečtu refundací):{" "}
              {verified.size
                ? [...verified]
                    .map(([currency, minor]) => (minor / 100).toFixed(2) + " " + currency)
                    .join(" · ")
                : "Žádný doložený C1 záznam na této stránce"}
            </p>
          ) : null}
          {d.orders.error ? (
            <Unavailable />
          ) : (
            <>
              <Count count={d.orders.count} shown={d.orders.data.length} />
              <div className="artales-admin-table-wrap">
                <table className="artales-admin-table">
                  <thead>
                    <tr>
                      <th>Objednávka</th>
                      <th>Částka</th>
                      <th>Stav</th>
                      <th>Párování / korekce</th>
                    </tr>
                  </thead>
                  <tbody>
                    {d.orders.data.map((r) => {
                      const qr = qrById.get(r.id);
                      return (
                        <tr key={r.id}>
                          <td>
                            {displayDate(r.created_at)} · {r.provider}
                            <br />
                            <small>{r.id}</small>
                          </td>
                          <td>
                            {r.total_amount_cents == null ? "—" : (r.total_amount_cents / 100).toFixed(2)}{" "}
                            {r.currency}
                          </td>
                          <td>
                            {r.status} · {r.payment_status}
                            <br />
                            Zaplaceno: {displayDate(r.paid_at)}
                          </td>
                          <td>
                            {r.provider === "manual_qr" ? (
                              <>
                                <Link href={`/member/admin/payments?status=all&order=${r.id}`}>
                                  QR operace
                                </Link>
                                <br />
                                {!d.qr.available
                                  ? "Korekční evidence nedostupná"
                                  : qr?.correction
                                    ? `${qr.correction.caseId} · ${qr.correction.outcome}`
                                    : qr
                                      ? `VS ${qr.variableSymbol || "—"}`
                                      : "Detail mimo načtený rozsah"}
                              </>
                            ) : (
                              "Bez dostupné operace"
                            )}
                          </td>
                        </tr>
                      );
                    })}
                  </tbody>
                </table>
              </div>
              <Pager order={query.order} id={id} pages={pages} section="orders" count={d.orders.count} />
            </>
          )}
        </Section>
      </div>
      <div id="cases">
        <Section title="Případy a kontakt">
          {d.cases.error ? (
            <Unavailable />
          ) : (
            <>
              <Count count={d.cases.count} shown={d.cases.data.length} />
              <ul>
                {d.cases.data.map((c) => (
                  <li key={c.id}>
                    <Link href={`/member/admin/customers/${id}/cases/${c.id}`}>
                      {caseCategory(c.category)} · {c.description.slice(0, 140)}
                    </Link>{" "}
                    —{" "}
                    <span className="care-state" data-state={c.status}>
                      {caseState(c.status)}
                    </span>
                  </li>
                ))}
              </ul>
              <Pager order={query.order} id={id} pages={pages} section="cases" count={d.cases.count} />
              <h3>Založit případ / napsat zákazníkovi</h3>
              {query.order !== undefined && !selected ? (
                <p role="alert">
                  Vybranou objednávku nelze ověřit u tohoto zákazníka.{" "}
                  <Link href={`/member/admin/customers/${id}#cases`}>Zrušit výběr</Link>
                </p>
              ) : (
                <form action={createCaseAction} className="artales-member-inline-form">
                  <input type="hidden" name="user_id" value={id} />
                  <input type="hidden" name="request_id" value={randomUUID()} />
                  <label>
                    Typ{" "}
                    <select name="category" required>
                      {Object.entries(caseCategories).map(([v, l]) => (
                        <option key={v} value={v}>
                          {l}
                        </option>
                      ))}
                    </select>
                  </label>
                  <label>
                    Objednávka (nepovinná){" "}
                    <select name="order_id" defaultValue={selected?.id ?? ""}>
                      <option value="">Bez vazby</option>
                      {caseOrders.map((o) => (
                        <option key={o.id} value={o.id}>
                          {displayDate(o.created_at)} · {o.currency} {(o.total_amount_cents / 100).toFixed(2)}{" "}
                          · {o.id}
                        </option>
                      ))}
                    </select>
                  </label>
                  <label>
                    Popis / důvod kontaktu <textarea name="description" rows={3} required maxLength={2000} />
                  </label>
                  <button className="artales-button-primary">Založit a otevřít případ</button>
                </form>
              )}
            </>
          )}
        </Section>
      </div>
      <div id="messages">
        <Section title="Inbox zákazníka (50 zpráv na stránku)">
          {d.messages.error ? (
            <Unavailable />
          ) : (
            <>
              <Count count={d.messages.count} shown={d.messages.data.length} />
              {d.messages.data.map((m) => (
                <details key={m.id}>
                  <summary>
                    {displayDate(m.created_at)} · {p.preferred_locale === "en" ? m.subject_en : m.subject_cs}{" "}
                    ·{" "}
                    {d.receipts.error
                      ? "Přečtení neověřeno"
                      : receipts.has(m.id)
                        ? "Přečteno " + displayDate(receipts.get(m.id))
                        : "Bez záznamu o přečtení"}
                  </summary>
                  <p style={{ whiteSpace: "pre-wrap" }}>
                    {p.preferred_locale === "en" ? m.body_en : m.body_cs}
                  </p>
                  <small>{m.id}</small>
                </details>
              ))}
              <Pager order={query.order} id={id} pages={pages} section="messages" count={d.messages.count} />
            </>
          )}
        </Section>
      </div>
    </main>
  );
}
