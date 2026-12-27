import { getCookieLocale, resolveProfileLocale } from "@/lib/i18n/server";
import { careTranslator, careDate, careCode } from "@/lib/i18n/customerCare";
import "./care.css";
import Link from "next/link";
import { requireAdmin } from "@/lib/guards";
import { listCustomers, safePage, pageSize } from "@/lib/adminCustomerCare";

export const dynamic = "force-dynamic";
export default async function CustomersPage({
  searchParams,
}: {
  searchParams: Promise<{ q?: string; status?: string; page?: string }>;
}) {
  const admin = await requireAdmin();
  const uiLocale = resolveProfileLocale(admin, await getCookieLocale());
  const t = careTranslator(uiLocale);
  const displayDate = (value: string | null | undefined) => careDate(value, uiLocale);
  const params = await searchParams;
  const q = typeof params.q === "string" ? params.q.trim() : "";
  const status = params.status === "active" || params.status === "inactive" ? params.status : "all";
  const page = safePage(params.page);
  const result = await listCustomers(q, status, page);
  const href = (n: number) =>
    "/member/admin/customers?" + new URLSearchParams({ q, status, page: String(n) });
  return (
    <main className="artales-admin-dashboard artales-care care-directory" lang={uiLocale}>
      <div className="artales-admin-dashboard__header">
        <div>
          <span className="care-kicker">{t("Zákaznická péče")}</span>
          <h1>{t("Zákazníci")}</h1>
          <p>{t("Účty, přístupy, platby a ruční zákaznická péče.")}</p>
        </div>
        <div><Link className="artales-button-secondary" href="/member/admin/customers/cases">{t("Případy zákazníků")}{" "}</Link>{" "}
        <Link className="artales-button-secondary" href="/member/admin/customers/mail">{uiLocale==="cs"?"Obchodní e-maily":"Transactional email"}</Link></div>
      </div>
      <section className="artales-member-panel">
        <div className="care-tools">
          <form className="artales-member-inline-form" method="get">
            <label>{t("Jméno, e-mail, handle nebo ID")}{" "}<input name="q" defaultValue={q} maxLength={100} />
            </label>
            <label>{t("Stav")}{" "}
              <select name="status" defaultValue={status}>
                <option value="all">{t("Všechny")}</option>
                <option value="active">{t("Aktivní")}</option>
                <option value="inactive">{t("Neaktivní")}</option>
              </select>
            </label>
            <button className="artales-button-primary">{t("Vyhledat")}</button>
          </form>
        </div>
        {result.error ? (
          <p role="alert">{t(result.error)}</p>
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
                      <th>{t("Účet")}</th>
                      <th>{t("Stav / role")}</th>
                      <th>{t("Kontakt")}</th>
                      <th>{t("Založen")}</th>
                    </tr>
                  </thead>
                  <tbody>
                    {result.data?.map((row) => (
                      <tr key={row.id}>
                        <td data-label={t("Účet")}>
                          <Link href={"/member/admin/customers/" + row.id}>
                            {row.display_name || row.handle || row.email || row.id}
                          </Link>
                          <br />
                          {row.email}
                        </td>
                        <td data-label={t("Stav / role")}>
                          <span className="care-state" data-state={row.is_active ? "active" : "inactive"}>
                            {row.is_active ? t("Aktivní") : t("Neaktivní")}
                          </span>{" "}
                          · {careCode(row.role, uiLocale)}
                        </td>
                        <td data-label={t("Kontakt")}>
                          {row.preferred_contact_channel === "inbox"
                            ? careCode("inbox", uiLocale)
                            : row.preferred_contact_channel === "email"
                              ? "E-mail"
                              : t("E-mail (výchozí)")}
                        </td>
                        <td data-label={t("Založen")}>{displayDate(row.created_at)}</td>
                      </tr>
                    ))}
                  </tbody>
                </table>
              </div>
            )}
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
