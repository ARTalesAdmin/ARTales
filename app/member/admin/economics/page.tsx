import Link from "next/link";
import { requireAdmin } from "@/lib/guards";
import { getEconomicReport } from "@/lib/economicReportingServer";
import { economicPeriodQuery, formatReportMoney, parseEconomicPeriod, totalsByCurrency } from "@/lib/economicReporting";

export const dynamic = "force-dynamic";
type Props = { searchParams?: Promise<{ year?: string | string[]; month?: string | string[] }> };

const evidenceLabels = { recorded_confirmation: "Zaznamenané potvrzení", legacy_assertion: "Historické tvrzení o platbě" };
const qualityLabels = {
  legacy_payment_assertions_all_time: "Historická tvrzení o platbě (celkem)",
  legacy_missing_payment_date_all_time: "Historické platby bez data (celkem)",
  refund_markers_all_time: "Stavy označené jako refundace (celkem, nikoli skutečné převody)",
  negative_wallets_at_cutoff: "Záporné peněženky k datu řezu",
  unclassified_seller_or_environment_all_time: "Potvrzení bez klasifikace subjektu či prostředí (celkem)",
};
const fmtDate = (s: string) => new Intl.DateTimeFormat("cs-CZ", { timeZone: "Europe/Prague", dateStyle: "medium", timeStyle: "short" }).format(new Date(s));
export default async function EconomicsPage({ searchParams }: Props) {
  const admin = await requireAdmin();
  const params = await searchParams;
  const period = parseEconomicPeriod(params?.year, params?.month);
  let report = null;
  if (period) {
    try { report = await getEconomicReport(admin.id, period); }
    catch { /* No fabricated fallback amounts or raw error details. */ }
  }
  const selection = period ?? parseEconomicPeriod(undefined, undefined)!;
  return (
    <main className="artales-admin-dashboard">
      <div className="artales-admin-dashboard__header">
        <div>
          <p className="artales-admin-dashboard__eyebrow">Admin · finance</p>
          <h1>Ekonomika a účetní podklady</h1>
          <p>Evidence interních AT a zaznamenaných plateb. Nejde o vyúčtování banky ani hotové daňové přiznání.</p>
        </div>
        <div className="artales-admin-dashboard__actions">
          <Link className="artales-button-secondary" href="/member/admin/dashboard">Dashboard</Link>
          <Link className="artales-button-secondary" href="/member/admin/payments">QR platby</Link>
          {report ? <Link className="artales-button" href={`/member/admin/economics/export?${economicPeriodQuery(selection)}`}>Stáhnout agregované CSV</Link> : null}
        </div>
      </div>
      <section className="artales-member-panel artales-admin-dashboard__panel">
        <form method="get" className="artales-member-inline-form">
          <label>Rok <input type="number" name="year" min={2000} max={2100} required defaultValue={selection.year} /></label>
          <label>Měsíc <select name="month" defaultValue={selection.month === null ? "all" : String(selection.month)}>
            <option value="all">Celý rok</option>
            {Array.from({ length: 12 }, (_, i) => <option key={i+1} value={i+1}>{i+1}</option>)}
          </select></label>
          <button type="submit" className="artales-button-primary">Zobrazit</button>
        </form>
        {!report ? <p role="alert">{period ? "Účetní přehled není dostupný. Data ani nulové hodnoty nelze bezpečně zobrazit." : "Neplatné období."}</p> : null}
      </section>
      {report ? <>
        <div className="artales-admin-dashboard__range">
          <strong>{fmtDate(report.period_start)} – {fmtDate(report.cutoff_exclusive)} (konec nezahrnut)</strong>
          <span>Europe/Prague · období podle potvrzení, nikoli data bankovního inkasa.</span>
        </div>
        <section className="artales-member-panel artales-admin-dashboard__panel">
          <h2>Platby podle měny a důkazu</h2>
          <p>Historické záznamy, včetně testovacích, jsou oddělené. Subjekt a test/live zatím nejsou ověřeny ani u nových potvrzení; nejde o komerční výnos.</p>
          {report.money.length === 0 ? <p>V tomto období nejsou zachyceny žádné datované platby.</p> :
          <dl className="artales-admin-metric-list">{totalsByCurrency(report).map(row =>
            <div key={JSON.stringify([row.evidence, row.currency])}><dt>{evidenceLabels[row.evidence]} · {row.orders} objednávek</dt><dd>{formatReportMoney(row.amount_minor,row.currency)}</dd></div>
          )}</dl>}
          {report.money.length > 0 ? <div style={{ overflowX: "auto" }}>
            <table><thead><tr><th>Důkaz</th><th>Měna</th><th>Poskytovatel</th><th>Země fakturace</th><th>Druh</th><th>Počet</th><th>Částka</th></tr></thead>
            <tbody>{report.money.map((row,i) => <tr key={i}><td>{evidenceLabels[row.evidence]}</td><td>{row.currency}</td><td>{row.provider}</td><td>{row.billing_country}</td><td>{row.kind}</td><td>{row.orders}</td><td>{formatReportMoney(row.amount_minor,row.currency)}</td></tr>)}</tbody></table>
          </div> : null}
        </section>
        <section className="artales-admin-stat-grid" aria-label="Interní AT">
          {([["Počáteční stav",report.wallet.opening_at],["Přírůstky",report.wallet.positive_at],["Úbytky",report.wallet.negative_at],["Konečný stav",report.wallet.closing_at]]).map(([label,value]) =>
            <article key={label} className="artales-admin-stat-card"><p>{label}</p><strong>{value} AT</strong></article>)}
        </section>
        <section className="artales-admin-dashboard__columns">
          <article className="artales-member-panel artales-admin-dashboard__panel">
            <h2>AT podle zdroje</h2><p>Včetně historického ledgeru; přírůstek nemusí být nová emise. AT nejsou měnovým inkasem.</p>
            <dl className="artales-admin-metric-list">{report.at_by_source.map(row => <div key={row.source}><dt>{row.source} · {row.entries} záznamů</dt><dd>+{row.positive_at} / −{row.negative_at} AT</dd></div>)}</dl>
          </article>
          <article className="artales-member-panel artales-admin-dashboard__panel">
            <h2>Kontrola kvality</h2>
            <dl className="artales-admin-metric-list">{Object.entries(report.quality).map(([key,value]) => <div key={key}><dt>{qualityLabels[key as keyof typeof qualityLabels]}</dt><dd>{value}</dd></div>)}</dl>
          </article>
        </section>
        <section className="artales-member-panel artales-admin-dashboard__panel">
          <h2>Dosud nedoložené finanční údaje</h2>
          <p>Skutečné refundace, poplatky, výplaty, čisté inkaso a daň: nedostupné. Stav storna sám o sobě neprokazuje převod peněz.</p>
          <p>CSV obsahuje agregované podklady, nikoli jednotlivé doklady nebo přiznání. Účetní klasifikaci je nutné prověřit před ostrým provozem.</p>
        </section>
      </> : null}
    </main>
  );
}
