import { activeMerchantProfile as merchant } from "@/lib/merchantProfile";

export default function MerchantDetails({ isCs }: { isCs: boolean }) {
  const heading = isCs ? "Prodávající" : "Seller";

  return (
    <section aria-label={heading}>
      <h2>{heading}</h2>
      <p>
        <strong>{merchant.legalName}</strong>
        <br />
        {isCs ? "IČO" : "Business ID (IČO)"}: {merchant.registrationNumber}
        <br />
        {merchant.street}
        <br />
        {merchant.postalCode} {merchant.city}
        <br />
        {isCs ? "Česko" : "Czech Republic"}
      </p>
      <p>
        {isCs ? "E-mail" : "Email"}: <a href={`mailto:${merchant.email}`}>{merchant.email}</a>
        <br />
        {isCs ? "Telefon" : "Phone"}: <a href={`tel:${merchant.phone.replace(/\s/g, "")}`}>{merchant.phone}</a>
      </p>
    </section>
  );
}
