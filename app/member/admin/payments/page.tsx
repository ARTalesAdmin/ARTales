import "../customers/care.css";
import { getCookieLocale, resolveProfileLocale } from "@/lib/i18n/server";
import { careTranslator, careDate, type CareTranslate } from "@/lib/i18n/customerCare";
import Link from "next/link";
import { isInboxId } from "@/lib/inboxContract";
import { requireAdmin } from "@/lib/guards";
import { listManualQrAdminOrders, countPendingQrPayments } from "@/lib/manualQrAdmin";
import { correctionReasons, type CorrectionReason } from "@/lib/manualQrEconomicContract";
import {
  cancelManualQrPaymentAction,
  fulfillManualQrPaymentAction,
  openManualQrCorrectionAction,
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

function normalizeStatus(value: string | string[] | undefined): "active" | "cancelled" | "all" | "pending" {
  const status = firstParam(value);
  if (status === "cancelled" || status === "all" || status === "pending") return status;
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
function getNotice(t: CareTranslate, searchParams: Record<string, string | string[] | undefined>) {
  const success = firstParam(searchParams.success);
  const error = firstParam(searchParams.error);

  if (success === "fulfilled") return { type: "success", text: t("Potvrzená platba je vyřízená. Opakování stejného důkazu nevytvoří další kredit.") };
  if (success === "internal_corrected") return { type:"success",text:t("Interní korekce AT byla zaznamenána. Peněžní refundace nebyla provedena.") };
  if (success === "review_required") return { type:"success",text:t("Případ byl založen k individuálnímu posouzení. AT ani peníze nebyly odečteny nebo vráceny.") };
  if (success === "cancelled") return { type: "success", text: t("Nezaplacená objednávka byla zrušena. Žádné peníze ani kredity nebyly vráceny.") };
  if (error === "invalid_correction_reason") return {type:"error",text:t("Vyber důvod ekonomické korekce.")};
  if (error === "withdrawal_case_exists" || error === "withdrawal_case_required") return {type:"error",text:t("Odstoupení od smlouvy se řeší v zákaznickém případu typu Refundace. Původní ekonomickou korekci zde nezakládej; otevři kartu zákazníka u objednávky.")};
  if (error === "correction_reason_conflict") return {type:"error",text:t("Případ již existuje s jiným důvodem. Neměň jeho historii; vyžaduje samostatné posouzení.")};
  if (error === "missing_order") return { type: "error", text: t("Chybí objednávka.") };
  if (error === "invalid_payment_evidence") return { type: "error", text: t("Zadej skutečný identifikátor bankovní transakce (nikoli VS nebo číslo objednávky), přijatou částku a měnu a potvrď kontrolu.") };
  if (error === "payment_terms_mismatch") return { type: "error", text: t("Částka, měna nebo poskytovatel nesouhlasí s objednávkou. Nevyřízeno.") };
  if (error === "payment_identity_conflict") return { type: "error", text: t("Tento platební důkaz je již spojen s jinou transakcí nebo objednávkou.") };
  if (error === "reconciliation_required" || error === "invalid_order_state" || error === "not_pending") return { type: "error", text: t("Stav vyžaduje individuální kontrolu. Nelze potvrdit ani stornovat neplatným přechodem.") };
  if (error === "unknown_result") return { type: "error", text: t("Výsledek není ověřen. Načti aktuální stav; opakuj pouze stejný důkaz nebo stejný důvod korekce.") };
  if (error) return { type: "error", text: t("Operace byla odmítnuta. Zkontroluj stav a oprávnění.") };

  return null;
}

function getPaymentRailLabel(paymentRail: string | null) {
  if (paymentRail === "cz_domestic_qr") return "CZ QR / CZK";
  if (paymentRail === "sepa_qr") return "SEPA QR / EUR";
  return "QR";
}

function getKindLabel(t: CareTranslate, kind: string) {
  if (kind === "credit_topup") return t("Dobití kreditu");
  if (kind === "support") return t("Podpora ARTales");
  return kind || t("QR platba");
}

function getStatusLabel(t: CareTranslate, status: string, paymentStatus: string, fulfillmentStatus: string | null) {
  if (status === "cancelled") return t("Storno");
  if (status === "refunded") return t("Stornováno / korekce");
  if (status === "fulfilled" || fulfillmentStatus === "fulfilled") return t("Vyřízeno");
  if (paymentStatus === "paid") return t("Zaplaceno · čeká fulfillment");
  return t("Čeká na platbu");
}

function statusHref(status: "active" | "cancelled" | "all" | "pending") {
  return `/member/admin/payments?status=${status}`;
}

export default async function ManualQrPaymentsAdminPage({ searchParams }: PageProps) {
  const admin = await requireAdmin();
  const uiLocale = resolveProfileLocale(admin, await getCookieLocale());
  const t = careTranslator(uiLocale);
  const formatDate = (value: string) => careDate(value, uiLocale);
  const resolvedSearchParams = (await searchParams) ?? {};
  const notice = getNotice(t, resolvedSearchParams);
  const page = normalizePage(resolvedSearchParams.page);
  const status = normalizeStatus(resolvedSearchParams.status);
  const pageSize = 25;
  const orderFilter = firstParam(resolvedSearchParams.order);
  const orderId = isInboxId(orderFilter) ? orderFilter : undefined;
  const [{ orders, total, available }, pendingCount] = await Promise.all([listManualQrAdminOrders({ page, pageSize, status, orderId }),countPendingQrPayments()]);
  const totalPages = Math.max(Math.ceil(total / pageSize), 1);
  const fulfillmentCount = orders.filter((order) => order.paymentStatus === "paid" && order.fulfillmentStatus !== "fulfilled" && order.status !== "fulfilled" && order.status !== "refunded").length;

  return (
    <main className="artales-admin-dashboard artales-care care-payments" lang={uiLocale}>
      <div className="artales-admin-dashboard__header">
        <div>
          <p className="artales-admin-dashboard__eyebrow">{t("Admin · ruční QR platby")}</p>
          <h1>{t("Platby a fulfillment")}</h1>
          <p>{t("Spáruj příchozí bankovní platbu podle VS, ověř skutečný identifikátor transakce, částku a měnu. Potvrzení i připsání proběhnou společně. Nepotvrzená objednávka sama o sobě neznamená, že platba dorazila.")}{" "}</p>
        </div>
        <div className="artales-admin-dashboard__actions">
          <Link className="artales-button-secondary" href="/member/admin/dashboard">Dashboard</Link>
          <Link className="artales-button-secondary" href="/member/admin/customers/cases">{t("Případy zákazníků")}</Link>
        </div>
      </div>

      {notice ? (
        <div className={`artales-member-notice artales-member-notice--${notice.type}`}>
          {notice.text}
        </div>
      ) : null}

      {!available ? <p role="alert" className="artales-member-notice artales-member-notice--error">{t("Platební a korekční evidence není úplně dostupná nebo se mezitím změnila. Načti stránku znovu; operace jsou do ověření vypnuté.")}</p> : null}
      {available ? <section className="artales-admin-stat-grid" aria-label={t("Platební stav")}>
        <article className="artales-admin-stat-card">
          <p>{t("Čeká na potvrzení platby")}</p>
          <strong>{pendingCount ?? "—"}</strong>
          <span>{pendingCount === null ? t("počet nedostupný") : t("všechny nepotvrzené QR objednávky")}</span>
        </article>
        <article className="artales-admin-stat-card">
          <p>{t("Čeká fulfillment")}</p>
          <strong>{fulfillmentCount}</strong>
          <span>{t("zaplaceno, ale ještě nepřipsáno")}</span>
        </article>
        <article className="artales-admin-stat-card">
          <p>{t("Záznamů ve filtru")}</p>
          <strong>{total}</strong>
          <span>{t("stránkováno po")}{" "}{pageSize}</span>
        </article>
      </section> : null}

      <section className="artales-member-panel artales-admin-dashboard__panel artales-admin-dashboard__wide-panel">
        <div className="artales-admin-dashboard__section-header artales-admin-payments-header">
          <div>
            <h2>{t("Ruční QR platby")}</h2>
            <p>{t("Zrušení nezaplacené objednávky, interní korekce AT a skutečná peněžní refundace jsou oddělené. Založení případu může odečíst prokazatelně nečerpanou emisi; sporné případy vyžadují posouzení.")}{" "}</p>
          </div>
          <div className="artales-admin-payments-tabs" aria-label={t("Filtr plateb")}>
            {orderId ? <p>{t("Vybraná objednávka:")}{" "}{orderId} · <Link href="/member/admin/payments?status=all">{t("Zrušit filtr")}</Link></p> : null}
            <Link className={status === "pending" ? "is-active" : ""} href={statusHref("pending")}>{t("Nepotvrzené")}{pendingCount!==null ? ` (${pendingCount})` : ""}</Link>
            <Link className={status === "active" ? "is-active" : ""} href={statusHref("active")}>{t("Aktivní")}</Link>
            <Link className={status === "cancelled" ? "is-active" : ""} href={statusHref("cancelled")}>{t("Storna")}</Link>
            <Link className={status === "all" ? "is-active" : ""} href={statusHref("all")}>{t("Vše")}</Link>
          </div>
        </div>

        {!available ? (
          <p>{t("Neověřená data nelze bezpečně použít k platbám nebo korekcím.")}</p>
        ) : orders.length === 0 ? (
          <p>{t("Zatím tu nejsou žádné QR objednávky pro vybraný filtr.")}</p>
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
                ? t("Zaplaceno + přijmout podporu")
                : t("Zaplaceno + připsat kredit");

              return (
                <article className={`artales-admin-payment-card${isCancelled ? " artales-admin-payment-card--cancelled" : ""}`} key={order.id}>
                  <div className="artales-admin-payment-card__main">
                    <div>
                      <p className="artales-member-card-label">{getKindLabel(t, order.checkoutKind)}</p>
                      <h3>{order.formattedAmount}</h3>
                      <p className="artales-member-muted">
                        {formatDate(order.createdAt)} · {order.billingCountry ?? "—"} · {getPaymentRailLabel(order.paymentRail)}
                      </p>
                    </div>
                    <div>
                      <p className="artales-member-card-label">{t("Čtenář")}</p>
                      <strong>{order.userName ?? order.userEmail ?? t("Neznámý účet")}</strong>
                      {order.userHandle ? <span>@{order.userHandle}</span> : null}
                      {order.userEmail ? <span>{order.userEmail}</span> : null}
                      {order.userId ? <Link href={`/member/admin/customers/${order.userId}?order=${order.id}#cases`}>{t("Karta zákazníka / odstoupení a jiné případy")}</Link> : null}
                    </div>
                    <div>
                      <p className="artales-member-card-label">{t("Párování")}</p>
                      <strong>VS {order.variableSymbol ?? "—"}</strong>
                      {order.paymentMessage ? <span>{order.paymentMessage}</span> : null}
                    </div>
                    <div>
                      <p className="artales-member-card-label">{t("Stav")}</p>
                      <strong>{getStatusLabel(t, order.status, order.paymentStatus, order.fulfillmentStatus)}</strong>
                      {order.creditAmount ? <span>{order.creditAmount}{" "}{t("kreditů")}</span> : null}
                      {order.creditReversedAt ? <span className="artales-admin-payment-card__flag">{t("Historická korekce kreditu")}</span> : null}
                      {order.correction ? <span className="artales-admin-payment-card__flag">{order.correction.outcome==="internal_corrected" ? `${t("Interní korekce −")}${order.correction.reversedAt} AT` : t("Případ k posouzení")}</span> : null}
                    </div>
                  </div>

                  {order.correction ? <section className="artales-member-panel">
                    <h4>{t("Ekonomická korekce")}</h4>
                    <p>{t(reasonLabels[order.correction.reason])} · {formatDate(order.correction.createdAt)}</p>
                    <p>{t("ID případu:")}{" "}{order.correction.caseId}</p>
                    {order.correction.emissionId ? <p>{t("Emise:")}{" "}{order.correction.emissionId}</p> : null}
                    {order.correction.reversalId ? <p>{t("Kompenzační záznam:")}{" "}{order.correction.reversalId}</p> : null}
                    <p>{order.correction.reviewReason ? t(reviewLabels[order.correction.reviewReason]) : t("Interní odečet zaznamenán.")}</p>
                    <p>{t("Peněžní refundace nebyla touto operací provedena. Případ nelze přepsat.")}</p>
                  </section> : null}
                  <div className="artales-admin-payment-card__actions">
                    {canFulfill ? (
                      <form action={fulfillManualQrPaymentAction} className="artales-member-inline-form">
                        <input type="hidden" name="order_id" value={order.id} />
                        <label>{t("Identifikátor bankovní transakce")}{" "}<input name="bank_transaction_id" autoComplete="off" maxLength={200} required /></label>
                        <label>{t("Skutečně přijatá částka")}{" "}<input name="received_amount" inputMode="decimal" placeholder={t("např. 125,00")} required /></label>
                        <label>{t("Měna")}{" "}<select name="received_currency" defaultValue="" required><option value="" disabled>{t("Vyber skutečnou měnu")}</option><option value="CZK">CZK</option><option value="EUR">EUR</option></select></label>
                        <label><input type="checkbox" name="verified" value="yes" required />{" "}{t("Ověřil/a jsem příchozí bankovní transakci, VS, částku a měnu. Identifikátor není VS ani číslo objednávky.")}</label>
                        <button className="artales-button-primary" type="submit">{fulfillLabel}</button>
                      </form>
                    ) : null}
                    {canCancel ? (
                      <form action={cancelManualQrPaymentAction} className="artales-member-inline-form">
                        <input type="hidden" name="order_id" value={order.id} />
                        <label><input type="checkbox" name="unpaid_confirmed" value="yes" required />{" "}{t("Potvrzuji, že objednávka není zaplacena.")}</label>
                        <button className="artales-button-secondary artales-button-secondary--danger" type="submit">{t("Zrušit nezaplacenou objednávku")}</button>
                      </form>
                    ) : null}
                    {canCorrect ? <form action={openManualQrCorrectionAction} className="artales-member-inline-form">
                      <input type="hidden" name="order_id" value={order.id} />
                      <label>{t("Důvod korekce")}{" "}<select name="correction_reason" required defaultValue="">
                        <option value="" disabled>{t("Vyber důvod")}</option>
                        {correctionReasons.filter(reason=>reason!=="customer_withdrawal").map(reason=><option key={reason} value={reason}>{t(reasonLabels[reason])}</option>)}
                      </select></label>
                      <label><input type="checkbox" name="correction_confirmed" value="yes" required />{" "}{t("Potvrzuji založení případu a případný odečet původní prokazatelně nevyčerpané emise. Nejde o vrácení peněz.")}</label>
                      <button className="artales-button-secondary artales-button-secondary--danger" type="submit">{t("Založit ekonomickou korekci")}</button>
                    </form> : null}
                    {!canFulfill && !canCancel && !canCorrect ? <span className="artales-member-muted">{order.correction ? t("Případ již evidován") : t("Bez dostupného stavového přechodu")}</span> : null}
                  </div>
                </article>
              );
            })}
          </div>
        )}

        <nav className="artales-admin-pagination" aria-label={t("Stránkování plateb")}>
          {page > 1 ? (
            <Link className="artales-button-secondary" href={`/member/admin/payments?status=${status}&page=${page - 1}`}>{t("Předchozí")}</Link>
          ) : <span />}
          <span>{t("Strana")}{" "}{page} / {totalPages}</span>
          {page < totalPages ? (
            <Link className="artales-button-secondary" href={`/member/admin/payments?status=${status}&page=${page + 1}`}>{t("Další")}</Link>
          ) : <span />}
        </nav>
      </section>
    </main>
  );
}

