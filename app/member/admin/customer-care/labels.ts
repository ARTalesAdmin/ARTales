import type {CareState} from "@/lib/customerCareContract";
export const careLabels:Record<CareState,string>={
  contact_required:"Kontaktovat zákazníka",prepared:"E-mail připraven",sent_attested:"Odeslání evidováno – čeká na potvrzení kontaktu",
  delivery_attested:"Čeká na zákazníka",contact_failed:"Kontakt selhal – prověřit",reply_received:"Zpracovat odpověď",
  review_extended:"Termín posouzení prodloužen",review_completed:"Administrativně uzavřeno",
};
export function careDate(value:string|null){return value?new Intl.DateTimeFormat("cs-CZ",{dateStyle:"medium",timeStyle:"short",timeZone:"UTC"}).format(new Date(value))+" UTC":"—";}
