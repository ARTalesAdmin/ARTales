import { cache } from "react";
import { publicMetadata, noIndex, seoContext } from "@/lib/seo/metadata.server";
import { catalogueDetailPath, languageUrl, validSlug } from "@/lib/seo/catalogue";
import { breadcrumb, catalogueSchema, publicImageUrl } from "@/lib/seo/structured";
import CatalogueJsonLd from "@/components/seo/CatalogueJsonLd";
import { notFound } from "next/navigation";
import { pickLocalizedText } from "@/lib/localizedContent";
import { getCatalogueStorageImageUrl } from "@/lib/storageImages";
import { getWorkBySlug } from "@/lib/dbWorks";
import WorkDetailClient from "@/components/work/WorkDetailClient";
import { getLocalizedLanguageLabel } from "@/lib/dictionaries/language";
import { getStatusLabel } from "@/lib/dictionaries/status";
import { getCurrentProfile } from "@/lib/auth";
import { canOpenFullReader, getWelcomeUnlockStatus, isWorkSavedForUser } from "@/lib/entitlements";
import { getWorkProductOffers } from "@/lib/products";
import { getCookieLocale, getExplicitCatalogueLocale, resolveProfileLocale } from "@/lib/i18n/server";
import { getPublicDictionary } from "@/lib/i18n/public";

type PageProps = {
  params: Promise<{ slug: string }>;
  searchParams?: Promise<{ feedback?: string }>;
};

const loadWork = cache(getWorkBySlug);
function seoFields(work: NonNullable<Awaited<ReturnType<typeof getWorkBySlug>>>, locale: "cs"|"en") {
  return {
    path: catalogueDetailPath("works",work.slug),
    title: pickLocalizedText(locale,{cs:work.title_cs,en:work.title_en,fallback:work.title}) ?? work.title,
    description: pickLocalizedText(locale,{cs:work.summary_cs,en:work.summary_en,fallback:work.summary}) ?? "",
    image: getCatalogueStorageImageUrl(work.cover_image_path),
  };
}

export async function generateMetadata({params}:PageProps) {
  const {slug} = await params;
  if (!validSlug(slug)) return noIndex;
  const [work,context] = await Promise.all([loadWork(slug),seoContext()]);
  return work ? publicMetadata({...context,...seoFields(work,context.locale)}) : noIndex;
}

function getOriginLabel(originType: string, labels: ReturnType<typeof getPublicDictionary>["public"]) {
  switch (originType) {
    case "public_domain":
      return labels.publicDomain;
    case "original":
      return labels.original;
    case "translation":
      return labels.translation;
    case "other":
      return labels.otherLayer;
    default:
      return labels.literaryWork;
  }
}

function getSourceLabel(sourceLabel: string, labels: ReturnType<typeof getPublicDictionary>["public"]) {
  switch (sourceLabel) {
    case "gutenberg":
      return "Project Gutenberg";
    case "web":
      return labels.sourceWeb;
    case "manual":
      return labels.sourceManual;
    case "original":
      return labels.sourceOriginal;
    default:
      return sourceLabel;
  }
}

export default async function WorkDetail({ params, searchParams }: PageProps) {
  const { slug } = await params;
  const { feedback } = searchParams ? await searchParams : {};
  const [work, profile, cookieLocale] = await Promise.all([
    loadWork(slug),
    getCurrentProfile(),
    getCookieLocale(),
  ]);
  const locale = await getExplicitCatalogueLocale() ?? resolveProfileLocale(profile, cookieLocale);
  const { public: publicLabels } = getPublicDictionary(locale);

  if (!work || !validSlug(work.slug)) notFound();

  const languageLabel =
    getLocalizedLanguageLabel(work.canonical_language, locale) ??
    work.canonical_language;
  const statusLabel = getStatusLabel(work.status, "public") ?? work.status;
  const canOpenFull = await canOpenFullReader(profile, work.id);
  const welcomeUnlock = profile && profile.role === "reader" ? await getWelcomeUnlockStatus(profile.id) : { available: false, used: false };
  const [isSaved, products] = await Promise.all([
    profile ? isWorkSavedForUser(profile.id, work.id) : Promise.resolve(false),
    getWorkProductOffers(work.id),
  ]);

  const seo = seoFields(work,locale);
  const schema = catalogueSchema({
    "@type":"Book",name:seo.title,description:seo.description||undefined,url:languageUrl(seo.path,locale),
    inLanguage:work.edition_language||work.canonical_language||undefined,
    author:work.author?{"@type":"Thing",name:pickLocalizedText(locale,{cs:work.author.name_cs,en:work.author.name_en,fallback:work.author.name})??work.author.name}:undefined,
    image:publicImageUrl(seo.image),
  },breadcrumb(seo.path,seo.title,"/gallery",locale==="cs"?"Galerie":"Gallery",locale));
  return (
    <>
    <CatalogueJsonLd value={schema}/>
    <WorkDetailClient
      work={work}
      languageLabel={languageLabel}
      statusLabel={statusLabel}
      originLabel={getOriginLabel(work.origin_type, publicLabels)}
      sourceLabel={getSourceLabel(work.source_label, publicLabels)}
      canReadFull={canOpenFull}
      workId={work.id}
      isSignedIn={Boolean(profile)}
      isSaved={isSaved}
      welcomeUnlockAvailable={!canOpenFull && welcomeUnlock.available}
      products={products}
      viewerRole={profile?.role ?? null}
      feedbackStatus={feedback ?? null}
      locale={locale}
    />
    </>
  );
}
