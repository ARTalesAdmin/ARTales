"use client";
import {useActionState,useState} from "react";
import {confirmContactPreference} from "@/app/account/settings/contactActions";

export default function ContactPreferencePanel({locale}:{locale:"cs"|"en"}){
  const cs=locale==="cs";
  const [expanded,setExpanded]=useState(false);
  const [channel,setChannel]=useState("");
  const [state,action,pending]=useActionState(confirmContactPreference,{saved:false,failed:false});
  if(state.saved)return null;
  return <aside className="artales-contact-panel" aria-label={cs?"Preference komunikace":"Contact preference"}>
    <div className="artales-contact-panel__heading">
      <strong>{cs?"Jak s vámi máme komunikovat?":"How should we contact you?"}</strong>
      <button type="button" className="artales-button-secondary" aria-expanded={expanded} aria-controls="artales-contact-options" onClick={()=>setExpanded(!expanded)}>
        {expanded?(cs?"Sbalit":"Collapse"):(cs?"Nastavit komunikaci":"Set contact preference")}
      </button>
    </div>
    {expanded?<form id="artales-contact-options" action={action}>
      <fieldset disabled={pending}>
        <legend>{cs?"Preferovaný komunikační kanál":"Preferred contact channel"}</legend>
        <label><input type="radio" name="preferred_contact_channel" value="email" checked={channel==="email"} onChange={()=>setChannel("email")} required /> E-mail</label>
        <label><input type="radio" name="preferred_contact_channel" value="inbox" checked={channel==="inbox"} onChange={()=>setChannel("inbox")} required /> {cs?"Inbox – zprávy v účtu ARTales":"Inbox – messages in your ARTales account"}</label>
      </fieldset>
      <p>{cs?"Volbu můžete kdykoliv změnit v nastavení účtu. Potvrzení plateb a důležitá bezpečnostní oznámení mohou přijít i e-mailem. Nejde o marketingový souhlas.":"You can change your choice anytime in account settings. Payment confirmations and important security notices may also arrive by email. This is not marketing consent."}</p>
      {state.failed?<p role="alert">{cs?"Volbu se nepodařilo uložit. Zkuste to znovu.":"Your choice could not be saved. Please try again."}</p>:null}
      <button className="artales-button-primary" type="submit" disabled={!channel||pending}>{pending?(cs?"Ukládám…":"Saving…"):(cs?"Potvrdit":"Confirm")}</button>
    </form>:null}
  </aside>;
}
