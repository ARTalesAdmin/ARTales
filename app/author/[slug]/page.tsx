import { cache } from "react";
import { publicMetadata, noIndex, seoContext } from "@/lib/seo/metadata.server";
import { catalogueDetailPath, languageUrl, localCatalogueHref, validSlug } from "@/lib/seo/catalogue";
import { breadcrumb, catalogueSchema, publicImageUrl } from "@/lib/seo/structured";
import CatalogueJsonLd from "@/components/seo/CatalogueJsonLd";
import { notFound } from "next/navigation";
import { getCatalogueStorageImageUrl } from "@/lib/storageImages";
import Link from "next/link"
import { getAuthorBySlug } from "@/lib/dbAuthors"
import { getLocalizedLanguageLabel, getLocalizedLanguageLabels } from "@/lib/dictionaries/language"
import { getCountryLabel } from "@/lib/dictionaries/country"
import PublicHeader from "@/components/public/PublicHeader"
import StorageImageDisplay from "@/components/media/StorageImageDisplay"
import WorkCoverImage from "@/components/work/WorkCoverImage"
import { getPublicDictionary } from "@/lib/i18n/public"
import { getCookieLocale } from "@/lib/i18n/server"
import { getCurrentProfile } from "@/lib/auth"
import { isAuthorFollowedByUser } from "@/lib/community"
import AuthorFollowPanel from "@/components/community/AuthorFollowPanel"
import { pickLocalizedText } from "@/lib/localizedContent"

type PageProps = {
  params: Promise<{ slug: string }>
  searchParams?: Promise<{ follow?: string }>
}

const loadAuthor = cache(getAuthorBySlug);
function seoFields(author: NonNullable<Awaited<ReturnType<typeof getAuthorBySlug>>>, locale: "cs"|"en") {
  return {
    path: catalogueDetailPath("authors",author.slug),
    title: pickLocalizedText(locale,{cs:author.name_cs,en:author.name_en,fallback:author.name}) ?? author.name,
    description: pickLocalizedText(locale,{cs:author.bio_cs,en:author.bio_en,fallback:author.bio}) ?? "",
    image: getCatalogueStorageImageUrl(author.portrait_image_path),
  };
}

export async function generateMetadata({params}:PageProps) {
  const {slug} = await params;
  if (!validSlug(slug)) return noIndex;
  const [author,context] = await Promise.all([loadAuthor(slug),seoContext()]);
  return author ? publicMetadata({...context,...seoFields(author,context.locale)}) : noIndex;
}

function getAuthorTypeLabel(authorType: string, t: ReturnType<typeof getPublicDictionary>["public"]) {

  switch (authorType) {
    case "person":
      return t.authorTypePerson
    case "collective":
      return t.authorTypeCollective
    case "unknown":
      return t.authorTypeUnknown
    default:
      return t.author
  }
}

export default async function AuthorDetail({ params, searchParams }: PageProps) {
  const { slug } = await params
  const { follow } = searchParams ? await searchParams : {}
  const author = await loadAuthor(slug)
  const [profile, locale] = await Promise.all([getCurrentProfile(), getCookieLocale()])
  const { common, public: t } = getPublicDictionary(locale)

  if (!author || !validSlug(author.slug)) notFound();

  const isFollowing = await isAuthorFollowedByUser(profile?.id, author.id)

  const authorName = pickLocalizedText(locale, {
    cs: author.name_cs,
    en: author.name_en,
    fallback: author.name,
  }) ?? author.name
  const authorBio = pickLocalizedText(locale, {
    cs: author.bio_cs,
    en: author.bio_en,
    fallback: author.bio,
  })
  const countryLabel = getCountryLabel(author.country, locale)
  const primaryLanguageLabel = getLocalizedLanguageLabel(author.primary_language, locale)
  const writingLanguageLabels = getLocalizedLanguageLabels(author.writing_languages, locale)

  const years =
    author.birth_year || author.death_year
      ? `${author.birth_year ?? "?"}–${author.death_year ?? "?"}`
      : null

  const seo = seoFields(author,locale);
  const schema = catalogueSchema({
    "@type":author.author_type==="person"?"Person":"Thing",name:seo.title,description:seo.description||undefined,
    url:languageUrl(seo.path,locale),image:publicImageUrl(seo.image),
  },breadcrumb(seo.path,seo.title,"/authors",locale==="cs"?"Autoři":"Authors",locale));
  return (
    <div className="artales-public-shell">
      <CatalogueJsonLd value={schema}/>
      <PublicHeader active="author" />

      <main className="artales-public-main artales-author-detail-main">
        <p style={{ margin: "0 0 22px" }}>
          <Link href={localCatalogueHref("/gallery",locale)} style={{ color: "#5f5247" }}>
            {"<- "}{t.backToGallery}
          </Link>
        </p>

        <section
          className="artales-author-detail-card"
          style={{
            background: "rgba(255, 255, 255, 0.58)",
            border: "1px solid rgba(13, 21, 40, 0.1)",
            borderRadius: "32px",
            boxShadow: "0 24px 70px rgba(13, 21, 40, 0.08)",
            marginBottom: "38px",
            padding: "clamp(28px, 5vw, 52px)",
          }}
        >
          <div className="artales-author-hero">
            <div>
              <p
                style={{
              color: "#8a6a2d",
              fontSize: "13px",
              fontWeight: 800,
              letterSpacing: "0.16em",
              margin: "0 0 12px",
              textTransform: "uppercase",
            }}
          >
            {getAuthorTypeLabel(author.author_type, t)}
          </p>

          <h1
            style={{
              fontFamily: "Georgia, 'Times New Roman', serif",
              fontSize: "clamp(44px, 7vw, 82px)",
              letterSpacing: "-0.05em",
              lineHeight: 1,
              margin: "0 0 18px",
            }}
          >
            {authorName}
          </h1>

          <div
            style={{
              color: "#5f5247",
              display: "flex",
              flexWrap: "wrap",
              gap: "10px 18px",
              marginBottom: "22px",
            }}
          >
            {years ? (
              <span><strong>{t.years}:</strong> {years}</span>
            ) : null}
            {countryLabel ? (
              <span><strong>{t.country}:</strong> {countryLabel}</span>
            ) : null}
            {primaryLanguageLabel ? (
              <span><strong>{t.primaryLanguage}:</strong> {primaryLanguageLabel}</span>
            ) : null}
            {writingLanguageLabels.length > 0 ? (
              <span><strong>{common.language}:</strong> {writingLanguageLabels.join(", ")}</span>
            ) : null}
          </div>

          <p
            style={{
              color: "#3f362f",
              fontSize: "18px",
              margin: 0,
              maxWidth: "820px",
            }}
          >
            {authorBio ?? t.authorBioMissing}
          </p>

          {follow === "ok" ? (
            <p className="artales-account-success" style={{ marginTop: "18px" }}>
              {t.authorFollowSaved}
            </p>
          ) : null}
          {follow === "removed" ? (
            <p className="artales-account-success" style={{ marginTop: "18px" }}>
              {t.authorFollowRemoved}
            </p>
          ) : null}
          {follow === "error" ? (
            <p className="artales-account-alert" style={{ marginTop: "18px" }}>
              {t.authorFollowError}
            </p>
          ) : null}

          <div style={{ marginTop: "24px" }}>
            <AuthorFollowPanel
              authorId={author.id}
              slug={author.slug}
              isSignedIn={Boolean(profile)}
              isFollowing={isFollowing}
              labels={t}
            />
          </div>
            </div>

            <aside>
              <StorageImageDisplay
                title={authorName}
                imagePath={author.portrait_image_path}
                alt={author.portrait_image_alt}
                caption={author.portrait_image_caption}
                variant="author-portrait"
              />
            </aside>
          </div>
        </section>

        <section>
          <h2
            style={{
              fontFamily: "Georgia, 'Times New Roman', serif",
              fontSize: "clamp(32px, 5vw, 52px)",
              letterSpacing: "-0.035em",
              lineHeight: 1.06,
              margin: "0 0 22px",
            }}
          >
            {t.publishedWorks}
          </h2>

          {author.works.length === 0 ? (
            <p style={{ color: "#5f5247" }}>{t.authorNoWorks}</p>
          ) : (
            <div className="artales-related-work-grid artales-author-work-grid">
              {author.works.map((work) => {
                const title = pickLocalizedText(locale, {
                  cs: work.title_cs,
                  en: work.title_en,
                  fallback: work.title,
                }) ?? work.title;
                const subtitle = pickLocalizedText(locale, {
                  cs: work.subtitle_cs,
                  en: work.subtitle_en,
                  fallback: work.subtitle,
                });
                const summary = pickLocalizedText(locale, {
                  cs: work.summary_cs,
                  en: work.summary_en,
                  fallback: work.summary,
                }) ?? work.summary;
                const baseCollections = (work.collections ?? []).filter(
                  (collection): collection is NonNullable<typeof collection> =>
                    collection !== null
                );
                const primaryCollection = work.collection;
                const displayCollections =
                  primaryCollection &&
                  !baseCollections.some(
                    (collection) => collection.id === primaryCollection.id
                  )
                    ? [...baseCollections, primaryCollection]
                    : baseCollections;

                return (
                <article key={work.id} className="artales-gallery-card artales-author-work-card">
                  <Link className="artales-author-work-card__cover" href={localCatalogueHref(`/work/${work.slug}`,locale)} aria-label={`${t.openDetail}: ${title}`}>
                    <WorkCoverImage
                      title={title}
                      imagePath={work.cover_image_path}
                      alt={work.cover_image_alt}
                      caption={work.cover_image_caption}
                      variant="card"
                    />
                  </Link>

                  <div className="artales-gallery-card__body artales-author-work-card__body">
                    <h2>
                      <Link href={localCatalogueHref(`/work/${work.slug}`,locale)}>
                        {title}
                      </Link>
                    </h2>

                    {subtitle ? (
                      <p className="artales-gallery-card__subtitle">
                        {subtitle}
                      </p>
                    ) : null}

                    {displayCollections.length > 0 ? (
                      <p className="artales-gallery-card__meta artales-author-work-card__meta">
                        <span>{common.collection}: </span>
                        {displayCollections.slice(0, 3).map((collection, index) => {
                          const collectionTitle =
                            pickLocalizedText(locale, {
                              cs: collection.title_cs,
                              en: collection.title_en,
                              fallback: collection.title,
                            }) ?? collection.title;

                          return (
                            <span key={collection.id}>
                              {index > 0 ? ", " : ""}
                              <Link href={localCatalogueHref(`/collections/${collection.slug}`,locale)}>
                                {collectionTitle}
                              </Link>
                            </span>
                          );
                        })}
                      </p>
                    ) : null}

                    <p className="artales-gallery-card__summary artales-author-work-card__summary">
                      {summary}
                    </p>

                    <div className="artales-gallery-card__actions artales-author-work-card__actions">
                      <Link className="artales-button-secondary" href={localCatalogueHref(`/work/${work.slug}`,locale)}>
                        {t.openDetail}
                      </Link>
                    </div>
                  </div>
                </article>
                );
              })}
            </div>
          )}
        </section>
      </main>
    </div>
  )
}
