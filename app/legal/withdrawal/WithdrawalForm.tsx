"use client";
import { useActionState, useState } from "react";
import { submitWithdrawal } from "./actions";
import type { WithdrawalState } from "@/lib/withdrawalContract";
export default function WithdrawalForm({ requestId, locale, name, email, contract }: { requestId: string; locale: "cs" | "en"; name: string; email: string; contract: string }) {
  const cs = locale === "cs";
  const [submittedName,setName]=useState(name), [submittedEmail,setEmail]=useState(email), [submittedContract,setContract]=useState(contract);
  const [state, action, pending] = useActionState<WithdrawalState, FormData>(submitWithdrawal, {status:"idle"});
  if (state.status === "received") {
    const receipt = state.receipt;
    return <section className="artales-info-note"><h2>{cs ? "Prohlášení přijato" : "Notice received"}</h2><p>{cs ? "Přijetí prohlášení je evidováno. Nejde o potvrzení refundace." : "Receipt of your notice has been recorded. This does not confirm a refund."}</p><pre style={{whiteSpace:"pre-wrap",overflowWrap:"anywhere"}}>{receipt.acknowledgement}</pre><button type="button" className="artales-info-action" onClick={() => {
      const url=URL.createObjectURL(new Blob([receipt.acknowledgement],{type:"text/plain;charset=utf-8"})); const a=document.createElement("a"); a.href=url; a.download=`ARTales-withdrawal-${receipt.id}.txt`; a.click(); setTimeout(()=>URL.revokeObjectURL(url),1000);
    }}>{cs ? "Stáhnout potvrzení (.txt)" : "Download acknowledgement (.txt)"}</button></section>;
  }
  return <form action={action} className="artales-info-note" style={{display:"grid",gap:"1rem"}}>
    <input type="hidden" name="request_id" value={requestId}/><input type="hidden" name="locale" value={locale}/>
    <label>{cs ? "Jméno" : "Name"}<input name="name" value={submittedName} onChange={event=>setName(event.target.value)} required maxLength={200} autoComplete="name" style={{display:"block",width:"100%"}}/></label>
    <label>{cs ? "ID objednávky nebo jiné údaje o smlouvě" : "Order ID or other details identifying the contract"}<textarea name="contract" value={submittedContract} onChange={event=>setContract(event.target.value)} required maxLength={1200} rows={3} style={{display:"block",width:"100%"}}/></label>
    <label>{cs ? "E-mail pro zaslání potvrzení" : "Email for acknowledgement"}<input name="email" type="email" value={submittedEmail} onChange={event=>setEmail(event.target.value)} required maxLength={254} autoComplete="email" style={{display:"block",width:"100%"}}/></label>
    <p>{cs ? "Oznamuji, že odstupuji od uvedené smlouvy." : "I hereby give notice that I withdraw from the stated contract."}</p>
    {state.status !== "idle" && <p role="alert">{state.status === "invalid" ? (cs ? "Zkontrolujte vyplněné údaje." : "Check your details.") : (cs ? "Přijetí nelze potvrdit. Zkuste znovu stejné údaje nebo nám napište e-mailem." : "Receipt could not be confirmed. Retry with the same details or contact us by email.")}</p>}
    <button className="artales-info-action" type="submit" disabled={pending}>{cs ? "Potvrdit odstoupení od smlouvy" : "Confirm withdrawal"}</button>
  </form>;
}
