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
