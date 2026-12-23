import Link from "next/link";
import { requireAdmin } from "@/lib/guards";
import {
  listCases,
  caseStates,
  caseCategory,
  caseState,
  displayDate,
  safePage,
  pageSize,
} from "@/lib/adminCustomerCare";

export const dynamic = "force-dynamic";
export default async function CasesPage({
  searchParams,
}: {
  searchParams: Promise<{ status?: string; page?: string }>;
}) {
  await requireAdmin();
  const params = await searchParams;
  const status =
    typeof params.status === "string" && (Object.hasOwn(caseStates, params.status) || params.status === "all")
      ? params.status
      : "unresolved";
  const page = safePage(params.page);
  const result = await listCases(status, page);
  const href = (n: number) =>
    "/member/admin/customers/cases?" + new URLSearchParams({ status, page: String(n) });
  return (
    <main className="artales-admin-dashboard">
      <div className="artales-admin-dashboard__header">
        <div>
          <h1>Případy zákazníků</h1>
          <p>Ruční evidence; stav případu není stav platby nebo refundace.</p>
        </div>
        <Link className="artales-button-secondary" href="/member/admin/customers">
          Zákazníci
        </Link>
      </div>
      <section className="artales-member-panel">
        <form method="get" className="artales-member-inline-form">
          <label>
            Stav{" "}
            <select name="status" defaultValue={status}>
              <option value="unresolved">Všechny neuzavřené</option>
              <option value="all">Všechny</option>
              {Object.entries(caseStates).map(([v, label]) => (
                <option key={v} value={v}>
                  {label}
                </option>
              ))}
            </select>
          </label>
          <button className="artales-button-primary">Filtrovat</button>
        </form>
        {result.error ? (
          <p role="alert">Evidence případů není dostupná. Neznamená to, že nejsou otevřené případy.</p>
        ) : (
          <>
            <p>Výsledků: {result.count}</p>
            <div className="artales-admin-table-wrap">
              <table className="artales-admin-table">
                <thead>
                  <tr>
                    <th>Zákazník / případ</th>
                    <th>Stav</th>
                    <th>Aktualizováno</th>
                  </tr>
                </thead>
                <tbody>
                  {result.data?.map((row) => (
                    <tr key={row.id}>
                      <td>
                        <Link href={`/member/admin/customers/${row.user_id}/cases/${row.id}`}>
                          {caseCategory(row.category)} · {row.description.slice(0, 120)}
                        </Link>
                        <br />
                        {(Array.isArray(row.profiles) ? row.profiles[0] : row.profiles)?.display_name ||
                          (Array.isArray(row.profiles) ? row.profiles[0] : row.profiles)?.email ||
                          row.user_id}
                      </td>
                      <td>{caseState(row.status)}</td>
                      <td>{displayDate(row.updated_at)}</td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
            {result.data?.length === 0 ? <p>Žádný případ v tomto filtru.</p> : null}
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
