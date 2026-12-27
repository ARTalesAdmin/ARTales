# C4c/D1 – transakční doručování obchodních dokladů

Rozsah #414: původní neměnné TXT (C3a.3/C3b), nikoli nový účetní dokument,
platební automatizace, newsletter, auth nebo nový helpdesk. #394 je zdroj vzoru
pro deterministickou přílohu, jednorázový claim a Svix ověřování; jeho historická
QR queue/materializace ani ekonomické RPC nebyly převzaty.

## Tok
- Po potvrzeném checkoutu, kanonickém ověření QR platby nebo přijetí
  odstoupení zkusí server odeslat existující doklad. Stav obchodní operace
  se doručováním nemění. Historické doklady nevytváříme ani hromadně neodesíláme.
- Zdroj je privátní view nad skutečně vystaveným dokladem. Žádný nový
  dokument pro legacy platbu nebo nedokončenou objednávku. QR kontakt musí být
  aktuálně potvrzený v Auth, souhlasit s profilem a patřit účtu objednávky.
  U odstoupení se použije pouze adresa z uloženého prohlášení. Doklad a locale
  se nikdy neodvozují z aktuálních obchodních podmínek.
- Neúspěšná/zakázaná dispatch před claimem zůstává v administraci jako pending.
  Jedna atomická DB rezervace pro dvojici druh/reference, jeden pokus,
  deterministický Idempotency-Key a krátká čerstvost claimu. Nikdy automaticky
  neopakovat HTTP po timeoutu/nejasném výsledku, ani po vypršení idempotence
  poskytovatele. Pokud nelze potvrdit záznam pokusu, zůstane started.
- API úspěch znamená jen provider_accepted. Podepsaný webhook
  /api/webhooks/resend zaznamená události podle provider ID, adresy a subjectu,
  s deduplikací ID/payload hash a časem. Doručeno znamená doručení na server
  příjemce, nikoli přečtení. Neznámý provider ID (např. ztracené API potvrzení)
  není automaticky připojen: zkontrolovat dashboard a korelační subject.
- V Admin → Zákazníci → Obchodní e-maily je přehled a detail každého dokladu,
  původní soubor a stav, včetně dokladů bez pokusu. Admin může spustit Resend
  pouze pro dosud neclaimovaný doklad s platným kontaktem. Při chybě nebo
  vypnutém Resend lze po ověření kontaktu a provider stavu rezervovat odeslání
  v Zoho; použít uvedenou adresu, subject, stažený TXT, alias a text. Poté
  zaznamenat skutečný externí identifikátor; evidence je attestation, nikoli
  důkaz doručení. Po zahájení automatického pokusu čekat alespoň pět minut a
  kontrolovat Resend; při potvrzeném/neukončeném doručení neopakovat.
  Přijde-li po rezervaci pozdní event, znovu prověřit před skutečným ručním
  odesláním. Rezervace je výhradní, neodvolává se automaticky; nejasný výsledek
  Zoho řešit ručně, nikoli druhým klikem. Pokud kontakt nelze ověřit, neodeslat
  a řešit individuálně v existující zákaznické péči.
- Žádný background cron, automatické retry už provedeného pokusu, ani AI.
  Nové pokusy, které dosud nebyly claimnuté, lze spustit ručně; není-li odezva
  po claimu, jde o konzervativní ruční reconciliation.

## Konfigurace a provozní brány
Repo dokumentuje Resend jako SMTP pouze pro Supabase Auth (no-reply@artales.net).
Read-only seznam Vercel Env klíčů 27. 12. 2026 neobsahoval Resend API klíč,
webhook secret ani přepínač pro obchodní zprávy. Žádné hodnoty nebyly načteny
ani měněny. C4c potřebuje budoucí vlastníkovo schválení:
- RESEND_API_KEY: oddělený server-only send-only klíč, omezení doménou
  artales.net pokud je dostupné. Neukládat do preview, Git, chat nebo log.
- ARTALES_RESEND_WEBHOOK_SECRET: samostatný klíč webhooku s ověřením podpisu.
  Webhook Resend pro email.sent/delivered/delivery_delayed/bounced/failed/
  suppressed/complained; produkční URL https://artales.net/api/webhooks/resend.
- ARTALES_TRANSACTIONAL_EMAIL_ENABLED: explicitní aktivace hodnotou true;
  do té doby není dispatch možný. VERCEL_ENV musí být production.
- From ARTales <notifications@artales.net> (návrh převzatý z kandidáta),
  Reply-To info@artales.net. Před aktivací potvrdit oprávněnost odesílatele a
  odpovědi v Zoho. Bez reálného testu domény/senderu nelze tvrdit doručení.
- Auth SMTP, marketing a newsletter nejsou změněné. Žádné tracking eventy
  otevření/klik, v Resend ověřit vypnutí tracking před aktivací.

## Release / rollback
DB: yes (additive, jedna atomická migrace, návaznost na C3c; tabulky bez
historických insertů, žádný zásah do ekonomického schématu). Env: yes
(budoucí konfigurace, v této práci NEPROVEDENA). Risk high.
Před merge a samostatným production PLAN/APPLY zkontrolovat exact HEAD CI,
ledger, role/ACL, ochranu dat, zásady retence, backup a skutečný test pouze
na izolované adrese v izolovaném prostředí. Po případném nasazení kódu před
migrací/konfigurací nelze odeslat: default-off gate a chybějící claim RPC.
Při incidentu vypnout dispatch gate a nechat webhook sbírat evidenci;
neprovádět automatický resend. Při revertu kódu zachovat additive schéma
a historii pokusů/událostí; již doručenou zprávu nelze vrátit. Neprovádět
destruktivní rollback. Všechny produkční kroky vyžadují zvláštní schválení.

Stávající QR a webové odstoupení zůstávají zavřené. Zákon č. 159/2026 Sb.
od 1. 1. 2027 zavádí § 1830a pro distanční smlouvy přes online rozhraní,
pokud existuje právo spotřebitele odstoupit. Pouhé doručování emailu
nenahrazuje dostupné online odstoupení. Před otevřením je třeba samostatně
ověřit zákonné požadavky, release admission, abuse/rate-limit, skutečné
doručení a dostupnost potvrzení bez zbytečného odkladu. Viz
https://e-sbirka.gov.cz/sb/2026/159 a https://coi.gov.cz/tlacitko-usnadni-odstoupeni-od-smlouvy/.
Provider kontrakty: https://resend.com/docs/api-reference/emails/send-email,
https://resend.com/docs/webhooks/verify-webhooks-requests,
https://resend.com/docs/webhooks/emails/delivered a https://resend.com/changelog/idempotency-keys.
