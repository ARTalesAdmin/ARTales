import Link from "next/link";
import { notFound } from "next/navigation";
import { requireAdmin } from "@/lib/guards";
import { createAdminClient } from "@/lib/supabase/admin";
import { getReaderMembershipStatus } from "@/lib/readerMembership";

export const dynamic = "force-dynamic";

export default async function CustomerPage({params}: {params: Promise<{id:string}>}) {
  await requireAdmin();
  const {id} = await params;
  if (!/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(id)) notFound();
  const db = createAdminClient();
  const profile = await db.from("profiles").select("id,email,handle,display_name,role,is_active,preferred_locale,profile_completed_at").eq("id",id).maybeSingle();
  if (profile.error) return <p role="alert">Profil není dostupný.</p>;
  if (!profile.data) notFound();
  const p = profile.data;
  const [wallet, entitlements, ledger, orders] = await Promise.all([
    getReaderMembershipStatus(id).catch(() => null),
    db.from("reader_entitlements").select("id,work_id,entitlement_type,source,is_active,starts_at,expires_at,works(title)").eq("user_id",id).order("created_at",{ascending:false}).limit(100),
    db.from("reader_credit_ledger").select("id,credit_type,amount,created_at").eq("user_id",id).order("created_at",{ascending:false}).limit(100),
    db.from("orders").select("id,status,payment_status,fulfillment_status,created_at").eq("user_id",id).order("created_at",{ascending:false}).limit(100)
  ]);
  return <main className="artales-admin-dashboard">
    <Link href="/member/admin/customers">Zákazníci</Link>
    <h1>{p.display_name || p.handle || p.email || p.id}</h1>
    <p>{p.email} · {p.is_active ? "Aktivní" : "Neaktivní"} · {p.role} · {p.preferred_locale}</p>
    <p>ID: {id}</p>
    {p.email && <a href={`mailto:${p.email}`}>Napsat e-mail</a>}
    <section className="artales-member-panel">
      <h2>AT a členství</h2>
      {wallet ? <><p>Zůstatek: {wallet.creditBalance} AT</p><p>Členství: {wallet.activeTierName ?? "Bez aktivního členství"} · {wallet.activeExpiresAt ?? "—"}</p><p>Zbývající členská odemčení: {wallet.memberUnlockBalance}</p></> : <p role="alert">Zůstatek a členství nelze ověřit.</p>}
      <h3>Historie kreditu (nejvýše 100 posledních záznamů)</h3>
      {ledger.error ? <p role="alert">Historie není dostupná.</p> : <ul>{ledger.data.map(row => <li key={row.id}>{row.created_at} · {row.credit_type} · {row.amount}</li>)}</ul>}
    </section>
    <section className="artales-member-panel">
      <h2>Nároky (nejvýše 100 posledních záznamů)</h2>
      {entitlements.error ? <p role="alert">Nároky nejsou dostupné.</p> : <ul>{entitlements.data.map(row => <li key={row.id}>{JSON.stringify(row.works) || row.work_id} · {row.entitlement_type} · {row.source} · {row.is_active ? "Povolený" : "Neaktivní"} · {row.starts_at} – {row.expires_at ?? "bez expirace"}</li>)}</ul>}
    </section>
    <section className="artales-member-panel">
      <h2>Objednávky (nejvýše 100 posledních záznamů)</h2>
      <Link href="/member/admin/payments?status=all">Správa QR plateb</Link>
      {orders.error ? <p role="alert">Objednávky nejsou dostupné.</p> : <ul>{orders.data.map(row => <li key={row.id}>{row.id} · {row.created_at} · {row.status} · {row.payment_status} · {row.fulfillment_status}</li>)}</ul>}
    </section>
  </main>;
}
