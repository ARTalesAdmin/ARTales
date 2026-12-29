import { serializeJsonLd } from "@/lib/seo/structured";
export default function CatalogueJsonLd({value}:{value:unknown}) {
  return <script type="application/ld+json" dangerouslySetInnerHTML={{__html:serializeJsonLd(value)}} />;
}
