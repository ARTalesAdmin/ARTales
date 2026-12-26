import { getCookieLocale, resolveProfileLocale } from "@/lib/i18n/server";
import { pickLocalizedText } from "@/lib/localizedContent";
import Link from "next/link";
import { notFound, redirect } from "next/navigation";
import { requireCompletedAccountProfile } from "@/lib/account";
import { getWorkBySlug } from "@/lib/dbWorks";
import { canOpenFullReader, getWelcomeUnlockStatus } from "@/lib/entitlements";
import { normalizeRole } from "@/lib/permissions";
import { useWelcomeUnlock } from "./actions";

export const dynamic = "force-dynamic";

type PageProps = {
  params: Promise<{ slug: string }>;
  searchParams?: Promise<Record<string, string | string[] | undefined>>;
};

function firstParam(value: string | string[] | undefined) {
  return Array.isArray(value) ? value[0] : value;
}

export default async function WelcomeUnlockPage({ params, searchParams }: PageProps) {
  const { slug } = await params;
  const resolvedSearchParams = (await searchParams) ?? {};
  const profile = await requireCompletedAccountProfile(`/account/unlock/${slug}`);
  const work = await getWorkBySlug(slug);

  if (!work) notFound();

  const locale = resolveProfileLocale(profile, await getCookieLocale());
  const cs = locale === "cs";
  const title = pickLocalizedText(locale, {cs:work.title_cs,en:work.title_en,fallback:work.title}) ?? work.title;
  const summary = pickLocalizedText(locale, {cs:work.summary_cs,en:work.summary_en,fallback:work.summary});
  const author = work.author && pickLocalizedText(locale,{cs:work.author.name_cs ?? null,en:work.author.name_en ?? null,fallback:work.author.name});
  const role = normalizeRole(profile.role);
  const canReadFull = await canOpenFullReader(profile, work.id);

  if (canReadFull) {
    redirect(`/reader/${work.slug}?mode=full`);
  }

  const welcomeUnlock = await getWelcomeUnlockStatus(profile.id);
  const error = firstParam(resolvedSearchParams.error);

  return (
    <section className="artales-account-page">
      <p className="artales-account-kicker">{cs ? "Uvítací odemčení" : "Welcome unlock"}</p>
      <h1>{cs ? "Chceš využít uvítací odemčení?" : "Use your welcome unlock?"}</h1>
      <p className="artales-account-lede">
        {cs ? "Tvůj čtenářský účet zahrnuje jedno uvítací odemčení. Trvale přidá vybraný titul do tvé knihovny ARTales pro online čtení." : "Your Free Reader account includes one welcome unlock. It permanently adds one title to your ARTales library for online reading."}
      </p>

      {error ? (
        <div className="artales-account-notice artales-account-notice--error">
          {cs ? "Uvítací odemčení se nepodařilo využít. Možná už bylo použito nebo vypršelo přihlášení." : "The welcome unlock could not be used. It may already have been used, or your session expired."}
        </div>
      ) : null}

      <section className="artales-account-panel">
        <p className="artales-account-card__label">{cs ? "Vybraný titul" : "Selected title"}</p>
        <h2>{title}</h2>
        <p>{author ?? (cs ? "Neznámý autor" : "Unknown author")}</p>
        {summary ? <p>{summary}</p> : null}
      </section>

      {role !== "reader" ? (
        <section className="artales-account-panel">
          <h2>{cs ? "Interní účet" : "Internal account"}</h2>
          <p>
            {cs ? "Interní role mají pracovní přístup k plným verzím čtečky. Uvítací odemčení je určeno pro čtenářské účty." : "Internal roles have working access to full readers. Welcome unlocks are reserved for reader accounts."}
          </p>
          <Link className="artales-button" href={`/reader/${work.slug}?mode=full`}>
            {cs ? "Otevřít čtečku" : "Open full reader"}
          </Link>
        </section>
      ) : welcomeUnlock.available ? (
        <section className="artales-account-panel artales-account-panel--decision">
          <h2>{cs ? "Jednorázové odemčení" : "This is a one-time action"}</h2>
          <p>
            {cs ? "Po potvrzení se titul přidá do tvé online knihovny a uvítací odemčení se označí jako využité. Pokud se vrátíš zpět, nic se nezmění." : "After confirmation, this title will be added to your online library and your welcome unlock will be marked as used. Going back will not change anything."}
          </p>
          <form action={useWelcomeUnlock} className="artales-account-actions">
            <input type="hidden" name="slug" value={work.slug} />
            <input type="hidden" name="work_id" value={work.id} />
            <button className="artales-button" type="submit">
              {cs ? "Využít odemčení" : "Use unlock"}
            </button>
            <Link className="artales-button-secondary" href={`/work/${work.slug}`}>
              {cs ? "Zpět" : "Go back"}
            </Link>
          </form>
        </section>
      ) : (
        <section className="artales-account-panel">
          <h2>{cs ? "Uvítací odemčení už bylo využito" : "Welcome unlock already used"}</h2>
          <p>
            {cs ? "Tento účet již využil své jednorázové uvítací odemčení. Další tituly můžeš získat prostřednictvím členství, nákupu, AT kreditů nebo přiděleného přístupu." : "This account has already used its one-time welcome unlock. Future access will come from membership, purchases, AT Credits or admin grants."}
          </p>
          <div className="artales-account-actions">
            <Link className="artales-button" href="/account/library">
              {cs ? "Otevřít knihovnu" : "Open my library"}
            </Link>
            <Link className="artales-button-secondary" href="/account/membership">
              {cs ? "Prohlédnout členství" : "View membership"}
            </Link>
          </div>
        </section>
      )}
    </section>
  );
}
