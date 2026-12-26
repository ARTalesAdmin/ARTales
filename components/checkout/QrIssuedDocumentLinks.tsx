import type { QrDocumentKind } from "@/lib/qrIssuedDocuments";
export default function QrIssuedDocumentLinks({orderId,kinds,locale}:{orderId:string;kinds:QrDocumentKind[]|undefined;locale:string}) {
  if (!kinds?.length) return null;
  const cs=locale==="cs";
  return <div className="artales-account-actions artales-credit-document-links">
    {kinds.map(kind=><a key={kind} className="artales-button-secondary"
      href={`/api/payments/documents/${encodeURIComponent(orderId)}/${kind}`}>
      {kind==="contract_confirmation"?(cs?"Potvrzení smlouvy":"Contract confirmation"):(cs?"Doklad o platbě":"Payment receipt")}
      {" (.txt)"}
    </a>)}
  </div>;
}
