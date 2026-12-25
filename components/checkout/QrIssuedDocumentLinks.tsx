import type { QrDocumentKind } from "@/lib/qrIssuedDocuments";
export default function QrIssuedDocumentLinks({orderId,kinds,locale}:{orderId:string;kinds:QrDocumentKind[]|undefined;locale:string}) {
  if (!kinds?.length) return null;
  const cs=locale==="cs";
  return <div className="artales-account-actions">
    {kinds.map(kind=><a key={kind} className="artales-button-secondary"
      href={`/api/payments/documents/${encodeURIComponent(orderId)}/${kind}`}>
      {kind==="contract_confirmation"?(cs?"Stáhnout potvrzení smlouvy":"Download contract confirmation"):(cs?"Stáhnout doklad o platbě":"Download payment receipt")}
      {" (.txt)"}
    </a>)}
  </div>;
}
