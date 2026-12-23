import "./care.css";
import Link from "next/link";
import { requireAdmin } from "@/lib/guards";
import { listCustomers, safePage, pageSize, displayDate } from "@/lib/adminCustomerCare";

export const dynamic = "force-dynamic";
export default async function CustomersPage({
  searchParams,
}: {
  searchParams: Promise<{ q?: string; status?: string; page?: string }>;
}) {
  await requireAdmin();
  const params = await searchParams;
  const q = typeof params.q === "string" ? params.q.trim() : "";
  const status = params.status === "active" || params.status === "inactive" ? params.status : "all";
  const page = safePage(params.page);
  const result = await listCustomers(q, status, page);
  const href = (n: number) =>
    "/member/admin/customers?" + new URLSearchParams({ q, status, page: String(n) });
  return (
    <main className="artales-admin-dashboard artales-care care-directory">
      <div className="artales-admin-dashboard__header">
        <div>
          <span className="care-kicker">Zákaznická péče</span>
          <h1>Zákazníci</h1>
          <p>Účty, přístupy, platby a ruční zákaznická péče.</p>
        </div>
        <Link className="artales-button-secondary" href="/member/admin/customers/cases">
          Nevyřešené případy
        </Link>
      </div>
      <section className="artales-member-panel">
        <div className="care-tools">
          <form className="artales-member-inline-form" method="get">
            <label>
              Jméno, e-mail, handle nebo ID <input name="q" defaultValue={q} maxLength={100} />
            </label>
            <label>
              Stav{" "}
              <select name="status" defaultValue={status}>
                <option value="all">Všechny</option>
                <option value="active">Aktivní</option>
                <option value="inactive">Neaktivní</option>
              </select>
            </label>
            <button className="artales-button-primary">Vyhledat</button>
          </form>
        </div>
        {result.error ? (
          <p role="alert">{result.error}</p>
        ) : (
          <>
            <p>Výsledků: {result.count}</p>
            {result.data?.length === 0 ? (
              <p className="care-empty">Pro tento výběr nejsou žádné výsledky.</p>
            ) : (
              <div className="artales-admin-table-wrap">
                <table className="artales-admin-table">
                  <thead>
                    <tr>
                      <th>Účet</th>
                      <th>Stav / role</th>
                      <th>Kontakt</th>
                      <th>Založen</th>
                    </tr>
                  </thead>
                  <tbody>
                    {result.data?.map((row) => (
                      <tr key={row.id}>
                        <td data-label="Účet">
                          <Link href={"/member/admin/customers/" + row.id}>
                            {row.display_name || row.handle || row.email || row.id}
                          </Link>
                          <br />
                          {row.email}
                        </td>
                        <td data-label="Stav / role">
                          <span className="care-state" data-state={row.is_active ? "active" : "inactive"}>
                            {row.is_active ? "Aktivní" : "Neaktivní"}
                          </span>{" "}
                          · {row.role}
                        </td>
                        <td data-label="Kontakt">
                          {row.preferred_contact_channel === "inbox"
                            ? "Inbox"
                            : row.preferred_contact_channel === "email"
                              ? "E-mail"
                              : "E-mail (výchozí)"}
                        </td>
                        <td data-label="Založen">{displayDate(row.created_at)}</td>
                      </tr>
                    ))}
                  </tbody>
                </table>
              </div>
            )}
            {result.data?.length === 0 && <p>Žádný účet na této stránce.</p>}
            <nav className="artales-admin-pagination">
              {page > 1 ? <Link href={href(page - 1)}>Předchozí</Link> : <span />}
              <span>Strana {page}</span>
              {(result.count ?? 0) > page * pageSize ? <Link href={href(page + 1)}>Další</Link> : <span />}
            </nav>
          </>
        )}
      </section>
    </main>
  );
}
