import Link from "next/link";
import { requireAdmin } from "@/lib/guards";
import { createAdminClient } from "@/lib/supabase/admin";

export const dynamic = "force-dynamic";

export default async function CustomersPage({searchParams}: {
  searchParams: Promise<{q?: string; page?: string}>;
}) {
  await requireAdmin();
  const params = await searchParams;
  const q = typeof params.q === "string" ? params.q.trim().slice(0, 100) : "";
  const page = Math.min(10000, Math.max(1, Number.parseInt(params.page ?? "1", 10) || 1));
  const size = 25;
  const db = createAdminClient();
  let query = db.from("profiles").select("id,email,handle,display_name,role,is_active,preferred_locale", {count:"exact"});
  // Avoid injecting PostgREST filter grammar through free-text search.
  const safe = q.replace(/[^\p{L}\p{N}@.+_ -]/gu, "");
  const invalid = q !== safe;
  if (safe && !invalid) {
    if (/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(safe)) query = query.eq("id",safe);
    else query = query.or(`email.ilike.%${safe}%,handle.ilike.%${safe}%,display_name.ilike.%${safe}%`);
  }
  const result = invalid ? null : await query.order("id").range((page-1)*size,page*size-1);
  const href = (p:number) => `?q=${encodeURIComponent(q)}&page=${p}`;
  return <main className="artales-admin-dashboard">
    <h1>Zákazníci</h1>
    <Link href="/member/admin/dashboard">Dashboard</Link>
    <form method="get">
      <label htmlFor="customer-search">Jméno, e-mail nebo ID</label>
      <input id="customer-search" name="q" defaultValue={q} maxLength={100}/>
      <button type="submit">Vyhledat</button>
    </form>
    {invalid ? <p role="alert">Vyhledávání obsahuje nepodporované znaky.</p> :
      !result || result.error ? <p role="alert">Evidence zákazníků není dostupná.</p> :
      <section className="artales-member-panel">
        <p>Celkem: {result.count ?? "neznámý počet"}</p>
        <ul>{(result.data ?? []).map(customer => <li key={customer.id}>
          <Link href={`/member/admin/customers/${customer.id}`}>{customer.display_name || customer.handle || customer.email || customer.id}</Link>
          {" · "}{customer.email}{" · "}{customer.is_active ? "Aktivní" : "Neaktivní"}{" · "}{customer.role}
        </li>)}</ul>
        {page > 1 && <Link href={href(page-1)}>Předchozí</Link>}
        {" "}
        {(result.count ?? 0) > page*size && <Link href={href(page+1)}>Další</Link>}
      </section>}
  </main>;
}
