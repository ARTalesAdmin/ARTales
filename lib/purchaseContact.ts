// Opening a mail draft neither sends a message nor creates a case.
// Only the public contact address and a validated order identifier enter the mail link.
import { isQrOrderId } from "./manualQrEconomicContract";
import { activeMerchantProfile } from "./merchantProfile";

export const PURCHASE_SUPPORT_EMAIL = activeMerchantProfile.email;

export function purchaseContactHref(orderId: unknown, locale: string) {
  const subject =
    locale === "cs" ? "Dotaz k objednávce ARTales" : "ARTales order enquiry";
  if (!isQrOrderId(orderId)) return `mailto:${PURCHASE_SUPPORT_EMAIL}`;
  return `mailto:${PURCHASE_SUPPORT_EMAIL}?subject=${encodeURIComponent(subject + " [" + orderId.toLowerCase() + "]")}`;
}

export function withdrawalNoticeHref(locale: string) {
  const isCs = locale === "cs";
  const withdrawalSubject = isCs
    ? "Oznámení o odstoupení od smlouvy"
    : "Notice of withdrawal";
  const withdrawalBody = isCs
    ? "Oznamuji, že odstupuji od smlouvy týkající se:\r\nÚčet (e-mail):\r\nNákup / ID objednávky:\r\nDatum uzavření smlouvy (pokud je známo):\r\nJméno:\r\n"
    : "I hereby give notice that I withdraw from the contract concerning:\r\nAccount (email):\r\nPurchase / order ID:\r\nDate of contract conclusion (if known):\r\nName:\r\n";
  return `mailto:${PURCHASE_SUPPORT_EMAIL}?subject=${encodeURIComponent(withdrawalSubject)}&body=${encodeURIComponent(withdrawalBody)}`;
}
