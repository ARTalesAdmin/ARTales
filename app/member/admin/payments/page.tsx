import Link from "next/link";
import { requireAdmin } from "@/lib/guards";
import { listManualQrAdminOrders } from "@/lib/manualQrAdmin";
import { correctionReasons, type CorrectionReason } from "@/lib/manualQrEconomicContract";
import {
  cancelManualQrPaymentAction,
  fulfillManualQrPaymentAction,
  openManualQrCorrectionAction,
  retryQrOrderDocumentsAction,
} from "./actions";

export const dynamic = "force-dynamic";

type PageProps = {
  searchParams?: Promise<Record<string, string | string[] | undefined>>;
};

function firstParam(value: string | string[] | undefined) {
  return Array.isArray(value) ? value[0] : value;
}

function normalizePage(value: string | string[] | undefined) {
  const page = Number.parseInt(firstParam(value) ?? "1", 10);
  return Number.isFinite(page) && page > 0 ? page : 1;
}

function normalizeStatus(value: string | string[] | undefined): "active" | "cancelled" | "all" {
  const status = firstParam(value);
  if (status === "cancelled" || status === "all") return status;
  return "active";
}

const reasonLabels:Record<CorrectionReason,string>={
  fraud:"Podvod",customer_withdrawal:"Odstoupení zákazníka",payment_failure:"Selhání platby",admin_error:"Administrativní chyba",
};
const reviewLabels:Record<string,string>={
  withdrawal_policy_review:"Vyhodnotit odstoupení a zákonné podmínky",
  replacement_payment_or_unwind_review:"Vyřešit náhradní platbu nebo navrácení hodnoty",
  unproven_payment_or_fulfillment:"Nedoložená platba nebo vyřízení",
  no_at_emission_to_reverse:"Bez emise AT k odečtení",
  unproven_emission:"Nedoložená emise AT",
  allocation_or_consumption_review:"Prověřit čerpání původní emise",
};
function getNotice(searchParams: Record<string, string | string[] | undefined>) {
  const success = firstParam(searchParams.success);
  const error = firstParam(searchParams.error);

  const documents=firstParam(searchParams.documents);
  if (success === "fulfilled") return { type: "success", text: "Potvrzená platba je vyřízená. Opakování stejného důkazu nevytvoří další kredit."+(documents==="deferred"?" Zpracování dokladů není potvrzené; lze je zopakovat samostatně.":"") };
  if (documents==="deferred") return {type:"error",text:"Zpracování čekajících dokumentů není potvrzené. Platby ani kredity se touto operací nemění."};
  if (documents==="checked") return {type:"success",text:"Kontrola a zpracování čekajících dokumentů pro objednávku dokončeno. Starší objednávky bez původních podkladů nevytvářejí nové doklady."};
  if (success === "internal_corrected") return { type:"success",text:"Interní korekce AT byla zaznamenána. Peněžní refundace nebyla provedena." };
  if (success === "review_required") return { type:"success",text:"Případ byl založen k individuálnímu posouzení. Doložený nevyčerpaný zbytek sporné emise může být dočasně blokován. Peníze nebyly vráceny." };
  if (success === "cancelled") return { type: "success", text: "Nezaplacená objednávka byla zrušena. Žádné peníze ani kredity nebyly vráceny." };
  if (error === "invalid_correction_reason") return {type:"error",text:"Vyber důvod ekonomické korekce."};
  if (error === "correction_reason_conflict") return {type:"error",text:"Případ již existuje s jiným důvodem. Neměň jeho historii; vyžaduje samostatné posouzení."};
  if (error === "missing_order") return { type: "error", text: "Chybí objednávka." };
  if (error === "invalid_payment_evidence") return { type: "error", text: "Zadej skutečný identifikátor bankovní transakce (nikoli VS nebo číslo objednávky), přijatou částku a měnu a potvrď kontrolu." };
  if (error === "payment_terms_mismatch") return { type: "error", text: "Částka, měna nebo poskytovatel nesouhlasí s objednávkou. Nevyřízeno." };
  if (error === "payment_identity_conflict") return { type: "error", text: "Tento platební důkaz je již spojen s jinou transakcí nebo objednávkou." };
  if (error === "reconciliation_required" || error === "invalid_order_state" || error === "not_pending") return { type: "error", text: "Stav vyžaduje individuální kontrolu. Nelze potvrdit ani stornovat neplatným přechodem." };
  if (error === "unknown_result") return { type: "error", text: "Výsledek není ověřen. Načti aktuální stav; opakuj pouze stejný důkaz nebo stejný důvod korekce." };
  if (error) return { type: "error", text: "Operace byla odmítnuta. Zkontroluj stav a oprávnění." };

  return null;
}

function formatDate(value: string) {
  try {
    return new Intl.DateTimeFormat("cs-CZ", {
      dateStyle: "medium",
      timeStyle: "short",
    }).format(new Date(value));
  } catch {
    return value;
  }
}

function getPaymentRailLabel(paymentRail: string | null) {
  if (paymentRail === "cz_domestic_qr") return "CZ QR / CZK";
  if (paymentRail === "sepa_qr") return "SEPA QR / EUR";
  return "QR";
}

function getKindLabel(kind: string) {
  if (kind === "credit_topup") return "Dobití kreditu";
  if (kind === "support") return "Podpora ARTales";
  return kind || "QR platba";
}

function getStatusLabel(status: string, paymentStatus: string, fulfillmentStatus: string | null) {
  if (status === "cancelled") return "Storno";
  if (status === "refunded") return "Stornováno / korekce";
  if (status === "fulfilled" || fulfillmentStatus === "fulfilled") return "Vyřízeno";
  if (paymentStatus === "paid") return "Zaplaceno · čeká fulfillment";
  return "Čeká na platbu";
}

function statusHref(status: "active" | "cancelled" | "all") {
  return `/member/admin/payments?status=${status}`;
}

export default async function ManualQrPaymentsAdminPage({ searchParams }: PageProps) {
  await requireAdmin();
  const resolvedSearchParams = (await searchParams) ?? {};
  const notice = getNotice(resolvedSearchParams);
  const page = normalizePage(resolvedSearchParams.page);
  const status = normalizeStatus(resolvedSearchParams.status);
  const pageSize = 25;
  const { orders, total, available } = await listManualQrAdminOrders({ page, pageSize, status });
  const totalPages = Math.max(Math.ceil(total / pageSize), 1);
  const pendingCount = orders.filter((order) => order.paymentStatus !== "paid" && order.status !== "fulfilled" && order.status !== "cancelled" && order.status !== "refunded").length;
  const fulfillmentCount = orders.filter((order) => order.paymentStatus === "paid" && order.fulfillmentStatus !== "fulfilled" && order.status !== "fulfilled" && order.status !== "refunded").length;

  return (
    <main className="artales-admin-dashboard">
      <div className="artales-admin-dashboard__header">
        <div>
          <p className="artales-admin-dashboard__eyebrow">Admin · ruční QR platby</p>
          <h1>Platby a fulfillment</h1>
          <p>
            Spáruj příchozí bankovní platbu podle VS, ověř skutečný identifikátor transakce, částku a měnu. Potvrzení i připsání proběhnou společně.
          </p>
        </div>
        <div className="artales-admin-dashboard__actions">
          <Link className="artales-button-secondary" href="/member/admin/dashboard">Dashboard</Link>
          <Link className="artales-button-secondary" href="/member/admin/economics">Ekonomika a účetní podklady</Link>
          <Link className="artales-button-secondary" href="/member/admin/customer-care">Zákaznická péče</Link>
          <Link className="artales-button-secondary" href="/checkout/credits">Dobití kreditu</Link>
        </div>
      </div>

      {notice ? (
        <div className={`artales-member-notice artales-member-notice--${notice.type}`}>
          {notice.text}
        </div>
      ) : null}

      {!available ? <p role="alert" className="artales-member-notice artales-member-notice--error">Platební a korekční evidence není úplně dostupná nebo se mezitím změnila. Načti stránku znovu; operace jsou do ověření vypnuté.</p> : null}
      {available ? <section className="artales-admin-stat-grid" aria-label="Platební stav">
        <article className="artales-admin-stat-card">
          <p>Čeká na platbu</p>
          <strong>{pendingCount}</strong>
          <span>na této stránce</span>
        </article>
        <article className="artales-admin-stat-card">
          <p>Čeká fulfillment</p>
          <strong>{fulfillmentCount}</strong>
          <span>zaplaceno, ale ještě nepřipsáno</span>
        </article>
        <article className="artales-admin-stat-card">
          <p>Záznamů ve filtru</p>
          <strong>{total}</strong>
          <span>stránkováno po {pageSize}</span>
        </article>
      </section> : null}

      <section className="artales-member-panel artales-admin-dashboard__panel artales-admin-dashboard__wide-panel">
        <div className="artales-admin-dashboard__section-header artales-admin-payments-header">
          <div>
            <h2>Ruční QR platby</h2>
            <p>
              Zrušení nezaplacené objednávky, interní korekce AT a skutečná peněžní refundace jsou oddělené. Založení případu může odečíst prokazatelně nečerpanou emisi; sporné případy vyžadují posouzení.
            </p>
          </div>
          <div className="artales-admin-payments-tabs" aria-label="Filtr plateb">
            <Link className={status === "active" ? "is-active" : ""} href={statusHref("active")}>Aktivní</Link>
            <Link className={status === "cancelled" ? "is-active" : ""} href={statusHref("cancelled")}>Storna</Link>
            <Link className={status === "all" ? "is-active" : ""} href={statusHref("all")}>Vše</Link>
          </div>
        </div>

        {!available ? (
          <p>Neověřená data nelze bezpečně použít k platbám nebo korekcím.</p>
        ) : orders.length === 0 ? (
          <p>Zatím tu nejsou žádné QR objednávky pro vybraný filtr.</p>
        ) : (
          <div className="artales-admin-payment-list">
            {orders.map((order) => {
              const isCancelled = order.status === "cancelled" || order.status === "refunded" || Boolean(order.manualCancelledAt || order.userCancelledAt);
              const isFulfilled = order.status === "fulfilled" || order.fulfillmentStatus === "fulfilled";
              const isPaid = order.paymentStatus === "paid" || isFulfilled;
              const canFulfill = !order.correction && !isFulfilled && !isCancelled && ((order.status === "pending_payment" && order.paymentStatus === "pending") || (order.status === "paid" && order.paymentStatus === "paid"));
              const canCancel = !order.correction && !isPaid && !isCancelled && order.status === "pending_payment" && order.paymentStatus === "pending";
              const canCorrect = !order.correction && ["paid","fulfilled","refunded"].includes(order.status) && ["paid","refunded","partially_refunded"].includes(order.paymentStatus);
              const fulfillLabel = order.checkoutKind === "support"
                ? "Zaplaceno + přijmout podporu"
                : "Zaplaceno + připsat kredit";

              return (
                <article className={`artales-admin-payment-card${isCancelled ? " artales-admin-payment-card--cancelled" : ""}`} key={order.id}>
                  <div className="artales-admin-payment-card__main">
                    <div>
                      <p className="artales-member-card-label">{getKindLabel(order.checkoutKind)}</p>
                      <h3>{order.formattedAmount}</h3>
                      <p className="artales-member-muted">
                        {formatDate(order.createdAt)} · {order.billingCountry ?? "—"} · {getPaymentRailLabel(order.paymentRail)}
                      </p>
                    </div>
                    <div>
                      <p className="artales-member-card-label">Čtenář</p>
                      <strong>{order.userName ?? order.userEmail ?? "Neznámý účet"}</strong>
                      {order.userHandle ? <span>@{order.userHandle}</span> : null}
                      {order.userEmail ? <span>{order.userEmail}</span> : null}
                    </div>
                    <div>
                      <p className="artales-member-card-label">Párování</p>
                      <strong>VS {order.variableSymbol ?? "—"}</strong>
                      {order.paymentMessage ? <span>{order.paymentMessage}</span> : null}
                      {order.userReportedPaidAt ? <span className="artales-admin-payment-card__flag">Uživatel označil jako zaplaceno</span> : null}
                    </div>
                    <div>
                      <p className="artales-member-card-label">Stav</p>
                      <strong>{getStatusLabel(order.status, order.paymentStatus, order.fulfillmentStatus)}</strong>
                      {order.creditAmount ? <span>{order.creditAmount} kreditů</span> : null}
                      {order.creditReversedAt ? <span className="artales-admin-payment-card__flag">Historická korekce kreditu</span> : null}
                      {order.correction ? <span className="artales-admin-payment-card__flag">{order.correction.outcome==="internal_corrected" ? `Interní korekce −${order.correction.reversedAt} AT` : "Případ k posouzení"}</span> : null}
                    </div>
                  </div>

                  {order.correction ? <section className="artales-member-panel">
                    <h4>Ekonomická korekce</h4>
                    <p>{reasonLabels[order.correction.reason]} · {formatDate(order.correction.createdAt)}</p>
                    <p>ID případu: {order.correction.caseId}</p>
                    {order.correction.emissionId ? <p>Emise: {order.correction.emissionId}</p> : null}
                    {order.correction.reversalId ? <p>Kompenzační záznam: {order.correction.reversalId}</p> : null}
                    <p>{order.correction.reviewReason ? reviewLabels[order.correction.reviewReason] : "Interní odečet zaznamenán."}</p>
                    <p>Peněžní refundace nebyla touto operací provedena. Případ nelze přepsat.</p>
                    <Link className="artales-button-secondary" href={`/member/admin/payments/corrections/${order.correction.caseId}`}>Detail provenience a posouzení</Link>
                  </section> : null}
                  <div className="artales-admin-payment-card__actions">
                    <Link className="artales-button-secondary" href={`/member/admin/payments/${order.id}/communication`}>Komunikace objednávky</Link>
                    <form action={retryQrOrderDocumentsAction}>
                      <input type="hidden" name="order_id" value={order.id}/>
                      <button className="artales-button-secondary" type="submit">Zpracovat čekající doklady</button>
                    </form>
                    {canFulfill ? (
                      <form action={fulfillManualQrPaymentAction} className="artales-member-inline-form">
                        <input type="hidden" name="order_id" value={order.id} />
                        <label>Identifikátor bankovní transakce <input name="bank_transaction_id" autoComplete="off" maxLength={200} required /></label>
                        <label>Skutečně přijatá částka <input name="received_amount" inputMode="decimal" placeholder="např. 125,00" required /></label>
                        <label>Měna <select name="received_currency" defaultValue="" required><option value="" disabled>Vyber skutečnou měnu</option><option value="CZK">CZK</option><option value="EUR">EUR</option></select></label>
                        <label><input type="checkbox" name="verified" value="yes" required /> Ověřil/a jsem příchozí bankovní transakci, VS, částku a měnu. Identifikátor není VS ani číslo objednávky.</label>
                        <button className="artales-button-primary" type="submit">{fulfillLabel}</button>
                      </form>
                    ) : null}
                    {canCancel ? (
                      <form action={cancelManualQrPaymentAction} className="artales-member-inline-form">
                        <input type="hidden" name="order_id" value={order.id} />
                        <label><input type="checkbox" name="unpaid_confirmed" value="yes" required /> Potvrzuji, že objednávka není zaplacena.</label>
                        <button className="artales-button-secondary artales-button-secondary--danger" type="submit">Zrušit nezaplacenou objednávku</button>
                      </form>
                    ) : null}
                    {canCorrect ? <form action={openManualQrCorrectionAction} className="artales-member-inline-form">
                      <input type="hidden" name="order_id" value={order.id} />
                      <label>Důvod korekce <select name="correction_reason" required defaultValue="">
                        <option value="" disabled>Vyber důvod</option>
                        {correctionReasons.map(reason=><option key={reason} value={reason}>{reasonLabels[reason]}</option>)}
                      </select></label>
                      <label><input type="checkbox" name="correction_confirmed" value="yes" required /> Potvrzuji založení případu, případný odečet celé prokazatelně nevyčerpané emise nebo dočasnou blokaci jejího doloženého zbytku. Nejde o vrácení peněz.</label>
                      <button className="artales-button-secondary artales-button-secondary--danger" type="submit">Založit ekonomickou korekci</button>
                    </form> : null}
                    {!canFulfill && !canCancel && !canCorrect ? <span className="artales-member-muted">{order.correction ? "Případ již evidován" : "Bez dostupného stavového přechodu"}</span> : null}
                  </div>
                </article>
              );
            })}
          </div>
        )}

        <nav className="artales-admin-pagination" aria-label="Stránkování plateb">
          {page > 1 ? (
            <Link className="artales-button-secondary" href={`/member/admin/payments?status=${status}&page=${page - 1}`}>Předchozí</Link>
          ) : <span />}
          <span>Strana {page} / {totalPages}</span>
          {page < totalPages ? (
            <Link className="artales-button-secondary" href={`/member/admin/payments?status=${status}&page=${page + 1}`}>Další</Link>
          ) : <span />}
        </nav>
      </section>
    </main>
  );
}
