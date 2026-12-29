import Link from "next/link";
import { requireAdmin } from "@/lib/guards";
import { getCookieLocale, resolveProfileLocale } from "@/lib/i18n/server";
import { getEconomicReport } from "@/lib/economicReportingServer";
import { economicPeriodQuery, formatReportMoney, parseEconomicPeriod, totalsByCurrency, type EconomicReport } from "@/lib/economicReporting";

export const dynamic = "force-dynamic";
type Props = { searchParams?: Promise<{ year?: string | string[]; month?: string | string[] }> };

export default async function EconomicsPage({ searchParams }: Props) {
  const admin = await requireAdmin();
  const locale = resolveProfileLocale(admin, await getCookieLocale());
  const t = (cs: string, en: string) => locale === "cs" ? cs : en;
  const money = (minor: string, currency: string) => formatReportMoney(minor, currency, locale);
  const fmtDate = (s: string) => new Intl.DateTimeFormat(t("cs-CZ","en-GB"), { timeZone: "Europe/Prague", dateStyle: "medium", timeStyle: "short" }).format(new Date(s));
  const evidenceLabels = { recorded_confirmation: t("Ručně ověřené platby","Manually verified payments"), legacy_assertion: t("Neověřené historické platby","Unverified historical payments") };
  const qualityLabels = {
    legacy_payment_assertions_all_time: t("Historická tvrzení o platbě","Historical payment assertions"),
    legacy_missing_payment_date_all_time: t("Historické platby bez data","Historical payments without a date"),
    legacy_invalid_amount_all_time: t("Historické platby s neplatnou částkou","Historical payments with an invalid amount"),
    legacy_invalid_currency_all_time: t("Historické platby s neplatnou měnou","Historical payments with an invalid currency"),
    pending_qr_all_time: t("QR objednávky čekající na potvrzení platby","QR orders awaiting payment confirmation"),
    refund_markers_all_time: t("Objednávky se stavem refundace (nikoli převody)","Orders marked refunded (not transfers)"),
    negative_wallets_at_cutoff: t("Záporné peněženky k datu řezu","Negative wallets at cutoff"),
    unclassified_seller_or_environment_all_time: t("Potvrzení bez rozlišení subjektu a test/produkce","Confirmations without seller and test/live classification"),
  };
  const labels: Record<string,string> = {
    manual_qr: t("Ruční QR","Manual QR"), credit_topup: t("Dobití AT","AT top-up"), support: t("Podpora","Support"),
    unknown: t("Neurčeno","Unknown"), internal_corrected: t("Interně opraveno","Internally corrected"), review_required: t("Nutná revize","Review required"),
    fraud: t("Podvod","Fraud"), customer_withdrawal: t("Odstoupení","Withdrawal"), payment_failure: t("Selhání platby","Payment failure"), admin_error: t("Chyba správce","Admin error"),
    purchase: t("Nákup","Purchase"), credit_spend: t("Čerpání","Spending"), admin_adjustment: t("Korekce správce","Admin adjustment"), contribution: t("Příspěvek","Contribution"),
  };
  const display = (code: string) => labels[code] ?? code;
  const params = await searchParams;
  const period = parseEconomicPeriod(params?.year, params?.month);
  let report: EconomicReport | null = null;
  if (period) {
    try { report = await getEconomicReport(admin.id, period); }
    catch { /* No fabricated fallback amounts or raw error details. */ }
  }
  const selection = period ?? parseEconomicPeriod(undefined, undefined)!;
  return (
    <main className="artales-admin-dashboard" lang={locale}>
      <div className="artales-admin-dashboard__header">
        <div>
          <h1>{t("Finance","Finance")}</h1>
          <p>{t("Přehled plateb, refundací a interních AT. Podklad pro účetnictví, nikoli výpis banky nebo daňové přiznání.","Payments, refunds and internal AT. Supporting records, not a bank statement or tax return.")}</p>
        </div>
        <div className="artales-admin-dashboard__actions">
          <Link className="artales-button-secondary" href="/member/admin/dashboard">{t("Admin přehled","Overview")}</Link>
          <Link className="artales-button-secondary" href="/member/admin/payments">{t("QR platby","QR payments")}</Link>
          {report ? <Link className="artales-button" href={`/member/admin/economics/export?${economicPeriodQuery(selection)}`}>{t("Stáhnout CSV","Download CSV")}</Link> : null}
        </div>
      </div>
      <section className="artales-member-panel artales-admin-dashboard__panel">
        <form method="get" className="artales-member-inline-form">
          <label>{t("Rok","Year")} <input type="number" name="year" min={2000} max={2100} required defaultValue={selection.year} /></label>
          <label>{t("Měsíc","Month")} <select name="month" defaultValue={selection.month === null ? "all" : String(selection.month)}>
            <option value="all">{t("Celý rok","Full year")}</option>
            {Array.from({ length: 12 }, (_, i) => <option key={i+1} value={i+1}>{new Intl.DateTimeFormat(t("cs-CZ","en-GB"), { month:"long", timeZone:"UTC" }).format(new Date(Date.UTC(2020,i,1)))}</option>)}
          </select></label>
          <button type="submit" className="artales-button-primary">{t("Zobrazit","Show")}</button>
        </form>
        {!report ? <p role="alert">{period ? t("Přehled není dostupný nebo období ještě nezačalo.","Report unavailable or period has not started.") : t("Neplatné období.","Invalid period.")}</p> : null}
      </section>
      {report ? <>
        <div className="artales-admin-dashboard__range">
          <strong>{fmtDate(report.period_start)} – {fmtDate(report.cutoff_exclusive)} {t("(konec nezahrnut)","(end excluded)")}</strong>
          <span>Europe/Prague</span>
        </div>
        <section className="artales-member-panel artales-admin-dashboard__panel">
          <h2>{t("Příjmy podle měny a důkazu","Receipts by currency and evidence")}</h2>
          <p>{t("Ručně ověřené platby jsou zařazeny podle okamžiku potvrzení, nikoli bankovního inkasa. Historické záznamy, včetně možných testů, jsou oddělené. Subjekt a test/produkce nejsou spolehlivě rozlišeny.","Manually verified payments use the time of confirmation, not bank settlement. Historical records, including possible tests, are separate. Seller and test/live classification are not reliable.")}</p>
          {report.money.length === 0 ? <p>{t("Žádné datované platby v období.","No dated payments in this period.")}</p> :
          <dl className="artales-admin-metric-list">{totalsByCurrency(report).map(row =>
            <div key={JSON.stringify([row.evidence, row.currency])}><dt>{evidenceLabels[row.evidence]} · {row.orders} {t("obj.","orders")}</dt><dd>{money(row.amount_minor,row.currency)}</dd></div>
          )}</dl>}
          {report.money.length > 0 ? <div className="artales-admin-table-wrap">
            <table className="artales-admin-table"><thead><tr><th>{t("Důkaz","Evidence")}</th><th>{t("Měna","Currency")}</th><th>{t("Poskytovatel","Provider")}</th><th>{t("Země","Country")}</th><th>{t("Druh","Type")}</th><th>{t("Počet","Count")}</th><th>{t("Částka","Amount")}</th></tr></thead>
            <tbody>{report.money.map((row,i) => <tr key={i}><td>{evidenceLabels[row.evidence]}</td><td>{row.currency}</td><td>{display(row.provider)}</td><td>{display(row.billing_country)}</td><td>{display(row.kind)}</td><td>{row.orders}</td><td>{money(row.amount_minor,row.currency)}</td></tr>)}</tbody></table>
          </div> : null}
        </section>
        <section className="artales-member-panel artales-admin-dashboard__panel">
          <h2>{t("Ručně doložené refundace","Manually attested refunds")}</h2>
          <p>{t("Podle deklarovaného data převodu z evidence zákaznické péče, nikoli nezávislé bankovní kontroly. Nesčítá se s interními korekcemi. Zpětně zaevidovaná refundace se promítne do příslušného období.","By declared transfer date in customer care records, not independent bank reconciliation. Separate from internal corrections. Backdated entries appear in the relevant period.")}</p>
          {report.refunds.length === 0 ? <p>{t("Žádná evidovaná refundace v období.","No recorded refunds in this period.")}</p> :
            <dl className="artales-admin-metric-list">{report.refunds.map(row => <div key={row.currency}><dt>{row.currency} · {row.events} {t("záznamů","records")}</dt><dd>{money(row.amount_minor,row.currency)}</dd></div>)}</dl>}
          <Link href="/member/admin/customers/cases">{t("Případy zákazníků","Customer cases")}</Link>
        </section>
        <section className="artales-admin-stat-grid" aria-label={t("Interní AT","Internal AT")}>
          {([[t("Počáteční stav","Opening balance"),report.wallet.opening_at],[t("Přírůstky","Increases"),report.wallet.positive_at],[t("Úbytky","Decreases"),report.wallet.negative_at],[t("Konečný stav","Closing balance"),report.wallet.closing_at]]).map(([label,value]) =>
            <article key={label} className="artales-admin-stat-card"><p>{label}</p><strong>{value} AT</strong></article>)}
        </section>
        <section className="artales-admin-dashboard__columns">
          <article className="artales-member-panel artales-admin-dashboard__panel">
            <h2>{t("AT podle zdroje","AT by source")}</h2><p>{t("Celý ledger včetně historie; nejde o disponibilní zůstatek po rezervacích ani peněžní inkaso.","Full ledger including historical entries; not available balance after holds or cash receipts.")}</p>
            {report.at_by_source.length === 0 ? <p>{t("Bez pohybů v období.","No movements in this period.")}</p> : <dl className="artales-admin-metric-list">{report.at_by_source.map(row => <div key={row.source}><dt>{display(row.source)} · {row.entries} {t("záznamů","entries")}</dt><dd>+{row.positive_at} / −{row.negative_at} AT</dd></div>)}</dl>}
          </article>
          <article className="artales-member-panel artales-admin-dashboard__panel">
            <h2>{t("Interní ekonomické korekce","Internal economic corrections")}</h2>
            <p>{t("Korekční případy podle záznamu; odebrané AT již zahrnuje ledger. Neprokazují refundaci peněz.","Correction cases by time recorded; reversed AT is already included in the ledger. Not evidence of a cash refund.")}</p>
            {report.corrections.length === 0 ? <p>{t("Bez korekčních případů v období.","No correction cases in this period.")}</p> : <dl className="artales-admin-metric-list">{report.corrections.map(row => <div key={JSON.stringify([row.reason,row.outcome])}><dt>{display(row.reason)} · {display(row.outcome)} · {row.cases} {t("případů","cases")}</dt><dd>{row.reversed_at} AT</dd></div>)}</dl>}
          </article>
          <article className="artales-member-panel artales-admin-dashboard__panel">
            <h2>{t("Kontrola kvality","Data quality")}</h2>
            <p>{t("Celkový aktuální stav, nikoli pohyb za zvolené období (kromě záporných peněženek k datu řezu).","Current all-time status, not activity in the selected period (except negative wallets at cutoff).")}</p>
            <dl className="artales-admin-metric-list">{Object.entries(report.quality).map(([key,value]) => <div key={key}><dt>{qualityLabels[key as keyof typeof qualityLabels]}</dt><dd>{value}</dd></div>)}</dl>
          </article>
        </section>
        <section className="artales-member-panel artales-admin-dashboard__panel">
          <h2>{t("Náklady a další nedoložené údaje","Costs and other unavailable values")}</h2>
          <p>{t("Náklady, poplatky, výplaty, skutečné bankovní inkaso/refundace, čistý příjem a daň: nedostupné. Nepovažují se za nulu.","Costs, fees, payouts, bank-reconciled receipts/refunds, net income and tax: unavailable. They are not zero.")}</p>
          <Link href="/member/admin/ai-usage">{t("Samostatná evidence spotřeby AI","Separate AI usage records")}</Link>
        </section>
      </> : null}
    </main>
  );
}
