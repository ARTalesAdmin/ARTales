import { getCookieLocale, resolveProfileLocale } from "@/lib/i18n/server";
import { careTranslator, careDate } from "@/lib/i18n/customerCare";
import "../care.css";
import { isInboxId } from "@/lib/inboxContract";
import Link from "next/link";
import WithdrawalNotices from "../withdrawal/WithdrawalNotices";
import { listAdminWithdrawals } from "@/lib/withdrawalServer";
import { requireAdmin } from "@/lib/guards";
import {
  listCases,
  caseStates,
  caseCategory,
  caseState,
  safePage,
  pageSize,
} from "@/lib/adminCustomerCare";

export const dynamic = "force-dynamic";
export default async function CasesPage({
  searchParams,
}: {
  searchParams: Promise<{ status?: string; page?: string; lookup?: string; withdrawal?: string; noticepage?: string; error?: string }>;
}) {
  const admin = await requireAdmin();
  const uiLocale = resolveProfileLocale(admin, await getCookieLocale());
  const t = careTranslator(uiLocale);
  const displayDate = (value: string | null | undefined) => careDate(value, uiLocale);
  const params = await searchParams;
  const lookup = typeof params.lookup === "string" ? params.lookup.trim() : "";
  const invalid = !!lookup && !isInboxId(lookup);
  const status = lookup
    ? "all"
    : typeof params.status === "string" &&
        (Object.hasOwn(caseStates, params.status) || params.status === "all")
      ? params.status
      : "unresolved";
  const page = lookup ? 1 : safePage(params.page);
  const noticePage = params.withdrawal === "1" ? safePage(params.noticepage) : 1;
  const [result, notices] = await Promise.all([invalid ? null : listCases(status, page, lookup),listAdminWithdrawals(null,noticePage)]);
  const href = (n: number) =>
    "/member/admin/customers/cases?" + new URLSearchParams({ status, page: String(n) });
  return (
    <main className="artales-admin-dashboard artales-care care-directory" lang={uiLocale}>
      <div className="artales-admin-dashboard__header">
        <div>
          <span className="care-kicker">{t("Zákaznická péče")}</span>
          <h1>{t("Případy zákazníků")}</h1>
          <p>{t("Ruční evidence; stav případu není stav platby nebo refundace.")}</p>
        </div>
        <Link className="artales-button-secondary" href="/member/admin/customers/cases?withdrawal=1#withdrawals">{t("Odstoupení – nepřiřazená (")}{notices?.total ?? "?"})</Link>
        <Link className="artales-button-secondary" href="/member/admin/customers">{t("Zákazníci")}{" "}</Link>
      </div>
      {params.withdrawal === "1" && <WithdrawalNotices locale={uiLocale} page={noticePage} error={params.error} result={notices} />}
      <section className="artales-member-panel">
        <div className="care-tools">
          <form method="get" className="artales-member-inline-form">
            <label>{t("Stav")}{" "}
              <select name="status" defaultValue={status}>
                <option value="unresolved">{t("Všechny neuzavřené")}</option>
                <option value="all">{t("Všechny")}</option>
                {Object.entries(caseStates).map(([v, label]) => (
                  <option key={v} value={v}>
                    {t(label)}
                  </option>
                ))}
              </select>
            </label>
            <button className="artales-button-primary">{t("Filtrovat")}</button>
          </form>
          <form method="get" className="artales-member-inline-form">
            <label>{t("ID případu ze zprávy")}{" "}<input name="lookup" required defaultValue={lookup} maxLength={36} />
            </label>
            <button className="artales-button-secondary">{t("Vyhledat i v uzavřených")}</button>
          </form>
        </div>
        {!result ? (
          <p role="alert">{t("Zadejte celé ID případu.")}</p>
        ) : result.error ? (
          <p role="alert">{t("Evidence případů není dostupná. Neznamená to, že nejsou otevřené případy.")}</p>
        ) : (
          <>
            <p>{t("Výsledků:")}{" "}{result.count}</p>
            {result.data?.length === 0 ? (
              <p className="care-empty">{t("Pro tento výběr nejsou žádné výsledky.")}</p>
            ) : (
              <div className="artales-admin-table-wrap">
                <table className="artales-admin-table">
                  <thead>
                    <tr>
                      <th>{t("Zákazník / případ")}</th>
                      <th>{t("Stav")}</th>
                      <th>{t("Aktualizováno")}</th>
                    </tr>
                  </thead>
                  <tbody>
                    {result.data?.map((row) => (
                      <tr key={row.id}>
                        <td data-label={t("Zákazník / případ")}>
                          <Link href={`/member/admin/customers/${row.user_id}/cases/${row.id}`}>
                            {t(caseCategory(row.category))} · {row.description.slice(0, 120)}
                          </Link>
                          <br />
                          {(Array.isArray(row.profiles) ? row.profiles[0] : row.profiles)?.display_name ||
                            (Array.isArray(row.profiles) ? row.profiles[0] : row.profiles)?.email ||
                            row.user_id}
                        </td>
                        <td data-label={t("Stav")}>
                          <span className="care-state" data-state={row.status}>
                            {t(caseState(row.status))}
                          </span>
                        </td>
                        <td data-label={t("Aktualizováno")}>{displayDate(row.updated_at)}</td>
                      </tr>
                    ))}
                  </tbody>
                </table>
              </div>
            )}
            {result.data?.length === 0 ? <p>{t("Žádný případ v tomto filtru.")}</p> : null}
            <nav className="artales-admin-pagination">
              {page > 1 ? <Link href={href(page - 1)}>{t("Předchozí")}</Link> : <span />}
              <span>{t("Strana")}{" "}{page}</span>
              {(result.count ?? 0) > page * pageSize ? <Link href={href(page + 1)}>{t("Další")}</Link> : <span />}
            </nav>
          </>
        )}
      </section>
    </main>
  );
}
