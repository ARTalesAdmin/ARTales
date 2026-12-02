/** The URL is a locator, not an access token. Each request is authorized anew. */
export type MediaScope = "catalogue" | "editor" | "reader";
export type ReaderMediaMode = "preview" | "full";
export type MediaRequest =
  | { scope: "catalogue"; path: string }
  | { scope: "editor"; path: string }
  | { scope: "reader"; path: string; slug: string; mode: ReaderMediaMode };

/** Accept exact object keys, including safe historical filenames with spaces.
 * URLSearchParams has already decoded the request once. Do not normalize aliases,
 * accept external URLs, or permit percent-encoded traversal in a storage key.
 */
export function isImageObjectPath(path: string): boolean {
  if (!path || path.length > 512 || !/\.(jpe?g|png|webp)$/i.test(path)) return false;
  const parts = path.split("/");
  if (parts.length < 3 || parts.length > 8 || !["works","authors","collections"].includes(parts[0])) return false;
  return parts.every(part => part.length > 0 && part !== "." && part !== ".." &&
    part === part.trim() && /^[A-Za-z0-9._ -]+$/.test(part));
}

export function parseMediaRequest(params: URLSearchParams): MediaRequest | null {
  const keys = Array.from(params.keys());
  if (new Set(keys).size !== keys.length) return null;
  const path = params.get("path") ?? "";
  const scope = params.get("scope");
  if (!isImageObjectPath(path)) return null;
  if (scope === "catalogue" || scope === "editor") {
    if (keys.length !== 2 || keys.some(k => k !== "scope" && k !== "path")) return null;
    return scope==="catalogue"?{scope:"catalogue",path}:{scope:"editor",path};
  }
  if (scope !== "reader" || keys.length !== 4 ||
      keys.some(k => !["scope","path","slug","mode"].includes(k))) return null;
  const slug = params.get("slug") ?? "";
  const mode = params.get("mode");
  if (!/^[a-zA-Z0-9][a-zA-Z0-9_-]{0,255}$/.test(slug) ||
      (mode !== "preview" && mode !== "full")) return null;
  return { scope, path, slug, mode };
}

/** The optimizer is allowed to request only this separate public endpoint. */
export function parseCatalogueMediaRequest(params:URLSearchParams):MediaRequest | null {
  const keys=Array.from(params.keys());
  const path=params.get("path")??"";
  return keys.length===1 && keys[0]==="path" && isImageObjectPath(path)
    ? {scope:"catalogue",path}:null;
}

export function buildGuardedMediaUrl(request: MediaRequest): string | null {
  if (request.scope==="catalogue") {
    const params=new URLSearchParams({path:request.path});
    return parseCatalogueMediaRequest(params)?"/api/media/catalogue?"+params.toString():null;
  }
  const params = new URLSearchParams({scope:request.scope,path:request.path});
  if (request.scope === "reader") {
    params.set("slug",request.slug);
    params.set("mode",request.mode);
  }
  if (!parseMediaRequest(params)) return null;
  return "/api/media/image?" + params.toString();
}

export type MediaAccessDependencies = {
  isPublicCatalogueAsset: (path:string) => Promise<boolean>;
  hasActiveEditorialRole: () => Promise<boolean>;
  findPublishedWork: (slug:string) => Promise<string | null>;
  canReadFullWork: (workId:string) => Promise<boolean>;
  isDeliveredReaderAsset: (workId:string,path:string,mode:ReaderMediaMode) => Promise<boolean>;
};

/** Fail closed; do not fall back from one scope to another. In particular a
 * denied full-reader request must not load a source or switch to editorial.
 */
export async function authorizeMediaRequest(request:MediaRequest,deps:MediaAccessDependencies):Promise<boolean> {
  if (!isImageObjectPath(request.path)) return false;
  if (request.scope === "catalogue") return deps.isPublicCatalogueAsset(request.path);
  if (request.scope === "editor") return deps.hasActiveEditorialRole();
  const id = await deps.findPublishedWork(request.slug);
  if (!id) return false;
  if (request.mode === "full" && !await deps.canReadFullWork(id)) return false;
  return deps.isDeliveredReaderAsset(id,request.path,request.mode);
}

// Public catalogue only. A requested short TTL is not revocation of
// previously cached public copies.
export const MEDIA_PUBLIC_HEADERS = {
  "Cache-Control":"public, max-age=60, s-maxage=60, must-revalidate",
  "X-Content-Type-Options":"nosniff",
} as const;

export const MEDIA_NO_STORE_HEADERS = {
  "Cache-Control":"private, no-store, max-age=0",
  "Vary":"Cookie, Authorization",
  "X-Content-Type-Options":"nosniff",
} as const;

/** Validate a supported raster file signature and its extension before delivery.
 * This is a type/size boundary, not a full decoder or malware scanner.
 */
export function imageContentType(path:string,bytes:Uint8Array):string | null {
  if (!isImageObjectPath(path) || bytes.length < 12 || bytes.length > 5*1024*1024) return null;
  const match = (offset:number,signature:readonly number[]) => signature.every((v,i)=>bytes[offset+i]===v);
  if (/\.png$/i.test(path) && match(0,[137,80,78,71,13,10,26,10])) return "image/png";
  if (/\.jpe?g$/i.test(path) && match(0,[255,216]) && match(bytes.length-2,[255,217])) return "image/jpeg";
  if (/\.webp$/i.test(path) && match(0,[82,73,70,70]) && match(8,[87,69,66,80])) return "image/webp";
  return null;
}
