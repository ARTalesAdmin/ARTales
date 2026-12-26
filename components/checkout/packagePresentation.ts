import type { SupportedLocale } from "@/lib/i18n/config";

const en: Record<string, { title: string; description: string }> = {
  credit_5: { title: "Starter credit", description: "For your first online unlocks." },
  credit_10: { title: "Reader credit", description: "A balance for several titles or membership." },
  credit_20: { title: "Extended credit", description: "More room for regular reading." },
  credit_50: { title: "Larger credit balance", description: "A larger balance to use over time." },
  support_5: { title: "Small contribution", description: "Help with editorial work and library operations." },
  support_10: { title: "Support ARTales", description: "A one-time contribution to an independent literary library." },
  support_25: { title: "Generous contribution", description: "Help support editions, design and development." },
  support_50: { title: "Substantial contribution", description: "Support the long-term development of the library." },
};
const cs: Record<string, { title: string; description: string }> = {
  credit_5: { title: "Startovací kredit", description: "Pro první online odemčení." },
  credit_10: { title: "Čtenářský kredit", description: "Kredit na několik titulů nebo členství." },
  credit_20: { title: "Rozšířený kredit", description: "Více prostoru pro pravidelné čtení." },
  credit_50: { title: "Větší kredit", description: "Větší zůstatek pro postupné využití." },
  support_5: { title: "Malý příspěvek", description: "Pomoc s ediční prací a provozem knihovny." },
  support_10: { title: "Podpora ARTales", description: "Jednorázová podpora nezávislé literární knihovny." },
  support_25: { title: "Štědrý příspěvek", description: "Podpora edic, vizuálu a vývoje." },
  support_50: { title: "Výrazný příspěvek", description: "Podpora dlouhodobého rozvoje knihovny." },
};

// Presentation only: canonical package codes, amounts and offer documents remain unchanged.
export function packagePresentation(item: { code: string; title: string; description: string }, locale: SupportedLocale) {
  return (locale === "cs" ? cs : en)[item.code] ?? { title: item.title, description: item.description };
}
