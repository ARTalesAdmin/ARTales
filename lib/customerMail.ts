export const senders = {
  info: "info@artales.net",
  support: "support@artales.net",
  payments: "payments@artales.net",
  editorial: "editorial@artales.net",
};

export function recommendedSender(category: string) {
  switch (category) {
    case "payment":
    case "refund":
      return senders.payments;
    case "credit":
    case "technical":
    case "account":
      return senders.support;
    case "content":
      return senders.editorial;
    default:
      return senders.info;
  }
}

export function validSender(address: string) {
  const local = address.split("@")[0];
  return local.length <= 64 && /^[a-z0-9_-]+(?:\.[a-z0-9_-]+)*@artales\.net$/.test(address);
}

export function caseEmail(id: string, recipient: string | null) {
  const subject = "[ARTales #" + id + "]";
  const href =
    recipient && /^[^\s@,;<>]+@[^\s@,;<>]+$/.test(recipient)
      ? "mailto:" +
        encodeURIComponent(recipient).replace("%40", "@") +
        "?subject=" +
        encodeURIComponent(subject)
      : null;
  return { subject, href };
}

/** Editable reference copy only: never sent or persisted by this helper. */
export function caseReplyDrafts(locale: "cs" | "en") {
  return locale === "cs"
    ? [
        { title: "Přijetí dotazu", body: "Dobrý den,\n\nděkujeme za zprávu. Váš dotaz jsme obdrželi a prověříme jej. Jakmile budeme mít další informace, ozveme se.\n\nTým ARTales" },
        { title: "Prověření platby", body: "Dobrý den,\n\nprověřujeme Vaši platbu. O potvrzení platby a dalším postupu Vás budeme informovat, jakmile budeme mít ověřené údaje.\n\nTým ARTales" },
        { title: "Doplnění informací", body: "Dobrý den,\n\nabychom mohli pokračovat v řešení, prosíme o doplnění: [doplňte nezbytné informace]. Neposílejte nám hesla ani údaje k platební kartě.\n\nDěkujeme, tým ARTales" },
      ]
    : [
        { title: "Enquiry received", body: "Hello,\n\nthank you for your message. We have received your enquiry and will look into it. We will be in touch when we have further information.\n\nThe ARTales team" },
        { title: "Payment check", body: "Hello,\n\nwe are checking your payment. We will let you know about payment confirmation and the next steps once we have verified the details.\n\nThe ARTales team" },
        { title: "More information needed", body: "Hello,\n\nto continue assisting you, please provide: [add the necessary information]. Please do not send passwords or card details.\n\nThank you, the ARTales team" },
      ];
}
