import Link from "next/link";
import styles from "./marketing.module.css";
import { requireAdmin } from "@/lib/guards";
import { getCookieLocale, resolveProfileLocale } from "@/lib/i18n/server";
import { continuationPercent, parseMarketingPeriod, periodQuery, pragueDay, ReportReadError, type MarketingReport, type SourceCode } from "@/lib/marketingReporting";
import { getMarketingReport } from "@/lib/marketingReportingServer";

export const dynamic = "force-dynamic";
type PageProps={searchParams?:Promise<{from?:string|string[];to?:string|string[]}>};
const base="/member/admin/marketing";
const sourceNames:Record<SourceCode,[string,string]>={
  google:["Google","Google"],seznam:["Seznam","Seznam"],bing:["Bing","Bing"],duckduckgo:["DuckDuckGo","DuckDuckGo"],yahoo:["Yahoo","Yahoo"],
  other_search:["Jiný vyhledávač","Other search provider"],facebook:["Facebook","Facebook"],instagram:["Instagram","Instagram"],pinterest:["Pinterest","Pinterest"],reddit:["Reddit","Reddit"],linkedin:["LinkedIn","LinkedIn"],x:["X / Twitter","X / Twitter"],youtube:["YouTube","YouTube"],other_social:["Jiná sociální síť","Other social network"],
  chatgpt:["ChatGPT","ChatGPT"],perplexity:["Perplexity","Perplexity"],claude:["Claude","Claude"],gemini:["Gemini","Gemini"],copilot:["Copilot","Copilot"],other_external:["Jiný externí web","Other external site"],internal:["ARTales","ARTales"],direct_unknown:["Přímý / neznámý","Direct / unknown"]
};
function Stat({label,value,note}:{label:string;value:string;note?:string}){
  return <article className="artales-admin-stat-card"><p>{label}</p><strong>{value}</strong>{note&&<span>{note}</span>}</article>;
}

export default async function MarketingPage({searchParams}:PageProps){
  const profile=await requireAdmin();
  const cs=resolveProfileLocale(profile,await getCookieLocale())==="cs";
  const t=(cz:string,en:string)=>cs?cz:en;
  const params=await searchParams;
  const now=new Date();
  const selected=parseMarketingPeriod(params?.from,params?.to,now);
  const formPeriod=selected??parseMarketingPeriod(undefined,undefined,now)!;
  let report:MarketingReport|null=null;
  let failure="";
  if(selected){
    try{report=await getMarketingReport(selected);}
    catch(error){failure=error instanceof ReportReadError&&error.code==="too_large"
      ?t("Období překračuje bezpečný limit dat. Zkraťte rozsah.","This period exceeds the safe data limit. Choose a shorter range.")
      :t("Data nyní nelze spolehlivě načíst. Zkuste to znovu.","Report data is currently unavailable. Try again later.");}
  }else failure=t("Zvolte platné období do dneška, nejvýše 90 dní.","Choose a valid period ending no later than today, up to 90 days.");
  const number=new Intl.NumberFormat(cs?"cs-CZ":"en-GB");
  const n=(v:number)=>number.format(v);
  const pct=(r:{progressedTabs:number;detailTabs:number})=>{const p=continuationPercent(r);return p===null?"—":number.format(p)+" %";};
  const covered=Boolean(report?.period.telemetryStart);
  const stage=(v:number)=>covered?n(v):"—";
  return <main className={`artales-admin-dashboard ${styles.marketing}`} data-marketing-report>
    <div className={`artales-admin-dashboard__header ${styles.header}`}>
      <div>
        <h1>{t("Marketingová analytika","Marketing analytics")}</h1>
        <p>{t("Dosah veřejného katalogu, zájem o díla a pokračování ke čtení.","Public catalogue reach, interest in works and progression to reading.")}</p>
      </div>
      <div className={`artales-admin-dashboard__actions ${styles.actions}`}>
        <Link className="artales-button-secondary" href="/member/admin/dashboard">{t("Admin přehled","Overview")}</Link>
        {report&&<Link className="artales-button-primary" href={base+"/export?"+periodQuery(report.period)}>{t("Stáhnout CSV","Download CSV")}</Link>}
      </div>
    </div>
    <section className={`artales-member-panel ${styles.panel}`} aria-labelledby="marketing-period">
      <h2 id="marketing-period">{t("Období reportu","Report period")}</h2>
      <form method="get" action={base} className={styles.filters} data-marketing-filters>
        <label>{t("Od","From")} <input type="date" name="from" min="2000-01-01" max={pragueDay(now)} defaultValue={formPeriod.from} required/></label>
        <label>{t("Do (včetně)","To (inclusive)")} <input type="date" name="to" min="2000-01-01" max={pragueDay(now)} defaultValue={formPeriod.to} required/></label>
        <div className={styles.filterActions}>
          <button type="submit" className="artales-button-primary">{t("Zobrazit","Apply")}</button>
          <Link className="artales-button-secondary" href={base}>{t("Posledních 30 dní","Last 30 days")}</Link>
        </div>
      </form>
      <p className={styles.note}>{t("Časové pásmo Praha · nejvýše 90 dní. Dnešek je neúplný.","Prague time zone · maximum 90 days. Today is partial.")}</p>
      {failure&&<p className={styles.alert} role="alert">{failure}</p>}
    </section>
    {report&&<>
      <section className={`artales-member-panel ${styles.panel}`} aria-labelledby="marketing-observed">
        <h2 id="marketing-observed">{t("Pozorované relace","Observed tabs")}</h2>
        <p className={styles.coverage}>{covered
          ?t("Telemetrie od ","Telemetry from ")+pragueDay(new Date(report.period.telemetryStart!))+t(". Relace znamená kartu prohlížeče, nikoli unikátního člověka. Měření je dobrovolné; starší data bez doloženého režimu souhlasu nejsou zahrnuta.",". A session represents a browser tab, not a unique person. Analytics is optional; older data without the documented consent regime is excluded.")
          :t("V tomto období není telemetrie s doloženým režimem souhlasu dostupná.","Telemetry with the documented consent regime is unavailable for this period.")}</p>
        <div className={`artales-admin-stat-grid ${styles.metrics}`} data-marketing-metrics>
          <Stat label={t("Pozorované relace","Observed tabs")} value={stage(report.total.tabs)}/>
          <Stat label={t("Detail díla","Work detail")} value={stage(report.total.detailTabs)}/>
          <Stat label={t("Otevření čtečky","Reader open")} value={stage(report.total.readerTabs)}/>
          <Stat label={t("Z detailu do čtečky","Detail to reader")} value={covered?pct(report.total):"—"} note={covered?n(report.total.progressedTabs)+t(" relací se stejným dílem"," tabs with the same work"):undefined}/>
          <Stat label={t("Návštěva registrace","Registration page")} value={stage(report.total.registerPageTabs)}/>
          <Stat label={t("Návštěva checkoutu","Checkout page")} value={stage(report.total.checkoutTabs)}/>
        </div>
        <p className={styles.note}>{t("Pokračování = detail a následně čtečka stejného aktuálně publikovaného díla ve stejné relaci. Návštěvy registrace a checkoutu nejsou dokončené registrace ani nákupy. Relace se zaznamenanou členskou/admin návštěvou jsou vyřazeny; ne všechny interní či automatické návštěvy lze poznat.","Progression = a detail followed by the reader of the same currently published work in the same tab. Registration and checkout page views are not completed registrations or purchases. Tabs with recorded member/admin activity are excluded; not all staff or automated traffic can be identified.")}</p>
      </section>
      <section className={`artales-member-panel ${styles.panel}`} aria-labelledby="marketing-business">
        <h2 id="marketing-business">{t("Samostatné obchodní ukazatele","Independent business counts")}</h2>
        <div className={`artales-admin-stat-grid ${styles.metrics}`} data-marketing-metrics>
          <Stat label={t("Nové čtenářské profily","New reader profiles")} value={n(report.business.profiles)} note={t("Dle vytvoření profilu a aktuální role","By creation time and current role")}/>
          <Stat label={t("Nákupní záměry","Purchase intents")} value={n(report.business.intents)} note={t("Záznamy, nikoli osoby nebo nákupy","Records, not people or sales")}/>
          <Stat label={t("Doložená QR potvrzení","Recorded QR confirmations")} value={n(report.business.confirmations)} note={t("Historická potvrzení administrátorem","Historical admin attestations")}/>
        </div>
        <p className={styles.note}>{t("Za celé vybrané období, nezávisle na souhlasu s analytikou. Nejsou přiřazena ke zdroji návštěvy ani relaci. QR potvrzení není bankovní rekonciliace, čistý prodej ani počet definitivně nestornovaných objednávek.","For the entire selected period, independently of analytics consent. Not attributed to a source or tab. QR confirmations are not bank reconciliation, net sales or a count of orders never reversed.")}</p>
      </section>
      <section className={`artales-member-panel ${styles.panel}`} aria-labelledby="marketing-sources">
        <h2 id="marketing-sources">{t("Zdroje návštěv","Referral sources")}</h2>
        <p>{t("Zdroj první pozorované veřejné události v relaci za období; nelze rozlišit placenou a organickou návštěvnost. Přímý a neznámý zdroj se slučují.","Referrer of the first observed public event per tab in the selected period, not acquisition attribution; paid and organic traffic cannot be distinguished. Direct and unknown are grouped.")}</p>
        {report.sources.length? <div className={styles.tableArea}>
          <p className={styles.scrollHint}>{t("Na menší obrazovce posunujte tabulku vodorovně.","On a smaller screen, scroll the table horizontally.")}</p>
          <div className={`artales-admin-table-wrap ${styles.tableScroll}`} role="region" aria-labelledby="marketing-sources" tabIndex={0} data-marketing-table="sources"><table className={`artales-admin-table ${styles.table}`}>
          <thead><tr>{[t("Zdroj","Source"),t("Relace","Tabs"),t("Detail","Detail"),t("Čtečka","Reader"),t("Detail → čtečka","Detail → reader"),t("Registrace (str.)","Registration page"),t("Checkout (str.)","Checkout page")].map(x=><th key={x} scope="col">{x}</th>)}</tr></thead>
          <tbody>{report.sources.map(s=><tr key={s.source}><th scope="row">{sourceNames[s.source][cs?0:1]}</th><td>{n(s.tabs)}</td><td>{n(s.detailTabs)}</td><td>{n(s.readerTabs)}</td><td>{pct(s)} ({n(s.progressedTabs)})</td><td>{n(s.registerPageTabs)}</td><td>{n(s.checkoutTabs)}</td></tr>)}</tbody>
        </table></div></div>:<p className={styles.empty}>{covered?t("Žádné pozorované relace.","No observed tabs."):t("Data nedostupná.","Data unavailable.")}</p>}
      </section>
      <section className={`artales-member-panel ${styles.panel}`} aria-labelledby="marketing-works">
        <h2 id="marketing-works">{t("Zájem o díla","Interest by work")}</h2>
        <p>{t("Až 20 nejnavštěvovanějších aktuálně publikovaných děl; kompletní seznam v CSV. Jedna relace může číst více děl.","Up to 20 most observed currently published works; full list in CSV. One tab may read several works.")}</p>
        {report.works.length?<div className={styles.tableArea}>
          <p className={styles.scrollHint}>{t("Na menší obrazovce posunujte tabulku vodorovně.","On a smaller screen, scroll the table horizontally.")}</p>
          <div className={`artales-admin-table-wrap ${styles.tableScroll}`} role="region" aria-labelledby="marketing-works" tabIndex={0} data-marketing-table="works"><table className={`artales-admin-table ${styles.table} ${styles.workTable}`}>
          <thead><tr>{[t("Dílo","Work"),t("Relace","Tabs"),t("Detail","Detail"),t("Čtečka","Reader"),t("Detail → čtečka","Detail → reader")].map(x=><th scope="col" key={x}>{x}</th>)}</tr></thead>
          <tbody>{report.works.slice(0,20).map(w=><tr key={w.slug}><th scope="row"><Link href={"/work/"+w.slug}>{(cs?w.title_cs:w.title_en)||w.title}</Link></th><td>{n(w.tabs)}</td><td>{n(w.detailTabs)}</td><td>{n(w.readerTabs)}</td><td>{pct(w)} ({n(w.progressedTabs)})</td></tr>)}</tbody>
        </table></div></div>:<p className={styles.empty}>{covered?t("Žádné pozorované návštěvy děl.","No observed work visits."):t("Data nedostupná.","Data unavailable.")}</p>}
      </section>
      <section className={`artales-member-panel ${styles.panel}`} aria-labelledby="marketing-daily">
        <h2 id="marketing-daily">{t("Vývoj po dnech","Daily trend")}</h2>
        <p>{t("Denní relace se přes dny mohou opakovat; jejich součet není celkový počet relací.","Tabs may recur across days; daily totals do not sum to period-unique tabs.")}</p>
        <div className={styles.tableArea}>
          <p className={styles.scrollHint}>{t("Na menší obrazovce posunujte tabulku vodorovně.","On a smaller screen, scroll the table horizontally.")}</p>
          <div className={`artales-admin-table-wrap ${styles.tableScroll} ${styles.dailyScroll}`} role="region" aria-labelledby="marketing-daily" tabIndex={0} data-marketing-table="daily"><table className={`artales-admin-table ${styles.table}`}>
          <thead><tr>{[t("Datum","Date"),t("Relace","Tabs"),t("Detail","Detail"),t("Čtečka","Reader"),t("Profily","Profiles"),t("Záměry","Intents"),t("QR potvrzení","QR confirmations")].map(x=><th scope="col" key={x}>{x}</th>)}</tr></thead>
          <tbody>{[...report.daily].reverse().map(d=><tr key={d.day}><th scope="row">{d.day}</th><td>{d.telemetry?n(d.tabs):"—"}</td><td>{d.telemetry?n(d.detailTabs):"—"}</td><td>{d.telemetry?n(d.readerTabs):"—"}</td><td>{n(d.profiles)}</td><td>{n(d.intents)}</td><td>{n(d.confirmations)}</td></tr>)}</tbody>
        </table></div></div>
      </section>
      <section className={`artales-member-panel ${styles.panel}`} aria-labelledby="marketing-quality">
        <h2 id="marketing-quality">{t("Kvalita dat","Data quality")}</h2>
        <dl className={styles.quality}>
          <div><dt>{t("Veřejné události bez platného ID relace","Public events without valid tab ID")}</dt><dd>{stage(report.quality.unkeyedPublicEvents)}</dd></div>
          <div><dt>{t("Vyřazené interní relace","Excluded internal tabs")}</dt><dd>{stage(report.quality.internalTabsExcluded)}</dd></div>
          <div><dt>{t("Události bez aktuálně publikovaného díla","Events without a currently published work")}</dt><dd>{stage(report.quality.unknownWorkEvents)}</dd></div>
          <div><dt>{t("QR kandidáti bez kanonického důkazu","QR candidates without canonical evidence")}</dt><dd>{n(report.quality.unclassifiedConfirmationCandidates)}</dd></div>
        </dl>
        <p className={styles.note}>{t("Report využívá stávající dobrovolné měření, nikoliv důkaz souhlasu každého řádku. Nezobrazuje identifikátory relací, uživatelů, objednávek ani původní referrery.","Uses existing optional analytics, not per-row consent evidence. Does not expose tab, user or order identifiers or original referrers.")}</p>
      </section>
    </>}
  </main>;
}
