import { productionIndexing } from "./catalogue";
export function canIndexRequest(request: Request) {
  return productionIndexing(request.headers.get("host"), process.env.VERCEL_ENV);
}
export function xmlResponse(body: string, status = 200) {
  return new Response(body,{status,headers:{"Content-Type":"application/xml; charset=utf-8","Cache-Control":"no-store"}});
}
export function unavailableSitemap(status: number) {
  return new Response(status===503?"Sitemap temporarily unavailable":"Not found",{status,headers:{"Cache-Control":"no-store","X-Robots-Tag":"noindex, nofollow"}});
}
