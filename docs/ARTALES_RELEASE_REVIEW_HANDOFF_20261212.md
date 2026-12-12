# ARTales — handoff: revize a postupné nasazování
Datum: 2026-12-12. Rozhodnutí vlastníka na konci ARTales Upgrades 6. Tento dokument supersedes dosavadní pořadí dalších kroků, nikoli schválená obchodní pravidla nebo release policy. Nejde o schválení merge, migrace ani produkčního zásahu.

## Cíl a změna způsobu práce
Původní cíl podle ARTALES_COMMERCIAL_READINESS_RECOMMENDED_V1.md (2026-11-26): zachovat fungující ARTales, bezpečně monetizovat, chránit data a získávat zákazníky. Vlastník nyní výslovně žádá postupnou revizi částí proti původnímu plánu a postupné nasazování pro reálnou použitelnost. Pokud je konkrétní blok příliš složitý, neúplný nebo špatně integrovatelný, vytěžit použitelnou část, dokončit potřebné minimum, ověřit, nasadit po schválení a pokračovat. Neobhajovat celý PR jen proto, že už vznikl. Nevyvíjet další nadbytečné vrstvy, nové subsystémy ani dokonalé řešení hypotetických situací. Udržovat běžné výjimky manuálně tam, kde to neporušuje povinnosti, bezpečnost a schválená pravidla.
Pracovat přímo v ARTales, bez Nexu. Nepřenášet do ARTales problémy ani nové governance mechanismy jiného projektu. Používat vlastní stávající AGENTS.md, WORKFLOW.md a RELEASE_POLICY.md.

## Ověřený výchozí stav
- Repo ARTalesAdmin/ARTales; draft PR #394, branch commercial/economic-integrity-c1-c2.
- Poslední ověřený implementační HEAD ad2a757d4f355ec5e0090535f2cbd580a3847c7e. Main 8cfc303bc07f0cdbb28dceb9d49b429adf158799; compare ahead 75, behind 0; GitHub mergeable=true, což znamená pouze absenci hlášeného gitového konfliktu.
- Exact-head CI: economic 49000992664 PASS, identity 49000992603 PASS, editorial 49000992587 PASS, Vercel success. Před tím 150c17b selhal pouze v nové SQL testovací syntaxi; opraveno ad2a757.
- 75 commitů, 255 souborů, +24732/-1280 řádků podle PR před tímto dokumentačním handoffem. 37 SQL Candidate souborů v tests/db; žádná nová kanonická migrace. Integrační CI aplikuje kandidáty v konkrétní posloupnosti s fixtures, nikoli na aktuální produkční kopii. Není prokázána kompatibilita s živým schématem, skutečné zákaznické cesty nebo celková release readiness. PR body je zastaralé (původní C1a); není spolehlivým aktuálním soupisem.
- A/B dříve nasazené části; v tomto handoffu neověřováno znovu proti produkci. Produkční nákupy dle dosavadního checkpointu zavřené. Žádné produkční změny z PR #394.
- Zachovat původní implementační HEAD jako zdroj. Handoff commit je pouze dokumentace; jeho případné CI odlišit od ověřeného implementačního HEAD.

## Stav vůči plánu (orientační, nikoli další implementační backlog)
| Oblast | Stav | Nejbližší praktický účel |
|---|---|---|
| A/B | dřívější nasazené zabezpečení a ochrana obsahu; ostatní podbody neověřeny | zachovat fungující produkci |
| C1 | kandidát ověřené platby, atomický checkout a fulfillment, idempotence | jedna skutečná platba = jedno vyřízení, bezpečný QR bootstrap |
| C2 | kandidát nezáporných AT, provenance, korekcí, členství a nároků; rozsáhlý | použitelné férové korekce; ověřit minimální nutné závislosti a zbytek odložit, pokud je to bezpečné |
| C3a | kandidát dvojjazyčných podmínek/objednávek/dokladů, TXT a tisk | skutečný prodejce a platné podmínky, přesné potvrzení, splnění povinností před dodáním |
| C3b | nedokončené odstoupení, reklamace, refundace, retence a klasifikace | použít existující zákaznickou péči a korekce, minimum pro skutečný placený provoz |
| C4 / D1 | kandidát Inbox, zákaznická péče, doklady, Resend a evidence doručení; scope freeze | integrovat bez dalšího rozšiřování; e-mail zatím vypnutý |
| C6 | kandidát agregace a CSV | skutečné příjmy/výdaje/refundace a praktický export, ne vydávání AT za fiat |
| C5 | odloženo vědomě | QR nyní; brána a párování později, stejná ekonomika |
| D4 | consent analytika kandidát, některé původní KPI ztratily pokrytí | ověřit a zachovat užitečnou aktivitu a konverze; neprohlašovat jako dokončené |
| D5 a další D | mimo PR #394 nebo nedokončeno | ověřit samostatně vůči původnímu plánu, později růst, SEO a marketing |

## Navázání v dalším vlákně
1. Ověřit aktuální main, PR #394, exact head/CI a stávající pravidla repozitáře. Načíst původní plán a tento handoff, poté jen podklady konkrétního právě řešeného bloku. Neprovádět kompletní opakovaný audit všech 255 souborů.
2. Začít C1: porovnat původní akceptaci (jedna platba = jedno vyřízení, atomický rollback, bezpečný replay/souběh, účetní dohledatelnost) se skutečnou implementací, writer/reader call sites a minimálními závislostmi C2. Nepředpokládat automaticky nutnost celého C2/C4; závislosti doložit. C1 lze vytěžit a dokončit samostatně, pokud lze prokázat bezpečný celek. Nezbytnou korekci a nezáporný wallet neobětovat jen kvůli menšímu PR.
3. Vybrat nejmenší funkční celek proti čerstvému main, využít existující commity/kód a testy, oddělit nepoužité části. PR #394 zachovat jako zdroj, nemaž, nemerguj celý automaticky. Vytvořit samostatnou review větev/PR pro konkrétní celek, pokud to usnadní skutečný release; žádné hromadné backporty develop.
4. Připravit konkrétní release postup, ověřit aktuální schema/ledger read-only, přechod staré/nové aplikace, reálné závislosti a potřebné migrace. Kanonické migrace jen na výslovné zadání, izolovaná zkouška, existující PLAN/APPLY, schválení konkrétního merge/DB/deploy a bezpečná kontrola po nasazení. Žádný destruktivní rollback nebo historie přepsaná kvůli integraci. Samotné schválení kódu ani tento handoff není produkční autorizace.
5. Ověřit použitelný výsledek na schváleném prostředí. Zapsat co skutečně běží a co zůstává mimo release. Přesunout se k dalšímu bloku, nevracet se k již hotovému bez doloženého důvodu. Pokud problém brání integraci, řešit jej přímo nebo vytěžit menší celek; nevytvářet další univerzální framework. Nákupy zůstanou uzavřené do splnění C3/release podmínek a samostatného schválení.

## Zachované závazné produktové hranice
- AT a stávající ledger zůstávají autoritativní; nezáporné zůstatky, žádné odebrání nezávislých nároků, zachování ceny a nabídky. Důvod korekce, podvod samostatně, běžná chyba nabídka nápravy. Po dokončeném členství při běžné ex-post chybě zachovat již přidělené used/unused unlocky. Nepředstírat hotovostní refundaci na základě AT korekce. Nepřidávat bankovní API nyní.
- Inbox centrální, dokumenty CZ/EN podle původní transakční lokalizace, e-mail Resend po ověření skutečného odesílatele, reply-to, klíče a webhooku. Jeden automatický pokus, ruční řešení nejasností; bez nového scheduleru či automatické rekonciliace pro bootstrap. C4 kandidát uzavřen, žádná aktivace zatím. Přímé serverové PDF nehotové; stávající TXT/tisk posoudit proti skutečným potřebám.
- Skutečný prodávající, zveřejněné podmínky, práva zákazníků, dodání digitálního produktu, refundace a retence před ostrým placeným provozem; aktuální právní povinnosti ověřit v okamžiku řešení. Historický testovací nákup nefalšovat.
- Bez produkčního merge, deploy, migrace nebo změny Env/Storage bez oddělené explicitní autorizace. Při reportování uvést konkrétní výsledky, neověřené kroky, rozhodnutí a blokery. Neslibovat budoucí práci bez skutečného vykonání.

## Podklady
AGENTS.md; docs/WORKFLOW.md; docs/RELEASE_POLICY.md; docs/ARTALES_COMMERCIAL_READINESS_RECOMMENDED_V1.md; docs/ARTALES_ECONOMIC_INTEGRITY_C1_C2_DESIGN.md; docs/ARTALES_ECONOMIC_RECONCILIATION_MATRIX_20261209.md; docs/ARTALES_C1_C2_CONTINUATION_20261208.md (historie rozhodnutí a konkrétní kandidáti); docs/ARTALES_C3_HANDOFF_20261210.md (starší detaily); docs/ARTALES_C3_CUSTOMER_POLICY_AND_LEGAL_REQUIREMENTS_20261209.md; docs/ARTALES_FINANCIAL_REPORTING_FOUNDATION.md; .github/workflows/artales-economic-rpc-authority.yml (skutečné pořadí SQL testů).
Předchozí pokyny pokračovat v rozšiřování C4/C3b bez revize se tímto handoffem nahrazují. Cílem je postupné skutečné nasazení, ne nový dlouhý vývojový oblouk.
