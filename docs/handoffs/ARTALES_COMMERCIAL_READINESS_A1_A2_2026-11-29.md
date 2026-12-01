# ARTales — handoff komerční připravenosti A1/A2 (2026-11-29)

Stav: **A1, A2.1, A2.2 produkčně nasazeny; automatizované a nezávislé technické ověření dokončeno v níže uvedeném rozsahu. Autentizovaný browser E2E otevřený. A2 jako celek NEUZAVŘENO.** Tento zápis je evidence a pracovní návaznost, nikoliv nová autorizace či změna governance. Pozorování k 29. 11. 2026; při navázání ověřit čerstvý stav, nevyvozovat ho z tohoto dokumentu.

## Rozsah a pravidla

Repozitář ARTalesAdmin/ARTales; práce přímo v ARTales, bez Nexu. Závazné AGENTS.md, docs/WORKFLOW.md, docs/RELEASE_POLICY.md, docs/protocols/ARTALES_PRODUCTION_MIGRATIONS.md; výchozí doporučený backlog docs/ARTALES_COMMERCIAL_READINESS_RECOMMENDED_V1.md. A2.2 implementační kontrakt docs/security/ARTALES_A2_IDENTITY_LIFECYCLE_V1.md je historický návrh s tehdejšími nálezy; skutečné provedení a stav určuje tento handoff a nasazený zdroj, nikoli jeho původní status PROPOSED.

Práce v izolované větvi z čerstvého main, PR proti main. Žádný přímý push main, žádný merge develop. Přesný HEAD + CI a výslovná autorizace merge/release; SQL source merge, PLAN/APPLY, Storage, Env oddělené brány. Zákaz destruktivních DB operací, tichých eskalací, změn env, replay/repair historie, plošných grantů, improvizovaných náhradních executorů. Používat kanonické existující mechanismy. Nepředstírat práci, testy nebo nasazení; oddělovat ověřené od otevřeného. Dispatch redesign/zjednodušení byl pouze tématem konzultace, NENÍ autorizován; neměnit stávající dispatch ani jeho schvalovací proces. Reader, typografie, parser, develop reconciliation a publikační automatizace jsou mimo rozsah. Preferovat delší souvislé bloky až k reálné bráně či blokátoru, bez zbytečných dílčích potvrzení.

## Aktuální produkce

- main: f2dc533013ab1a072208e55df1d9472470f2fdb1; tree 1ddae021d08f76dfb6884984d0e66b4bf6708a62.
- Supabase Production ref: nmhdwmszbwgrgfbmlguu. PostgreSQL 17. Poslední nezávislý readback: 35 migrací, poslední 20261129091549, přesně jeden záznam A2.2. Žádná čekající migrace z dokončených balíčků. Před další prací znovu ověřit celý ledger a schéma.
- Vercel team artalesadmins-projects, projekt prj_f6b0RFGFChqZ1FYziB1gt1UF2abS (ar-tales). Deployment dpl_Fc194KRBJDufvsXMMzTYJRS2yT1m, target production, READY, Git commit f2dc533013ab1a072208e55df1d9472470f2fdb1, obě domény artales.net a www.artales.net při nezávislém readback přiřazeny k tomuto deploymentu. [Vercel evidence](https://vercel.com/artalesadmins-projects/ar-tales/Fc194KRBJDufvsXMMzTYJRS2yT1m).
- Vercel runtime logy error/fatal v kontrolovaném okně: žádné záznamy; agregované runtime errors od nasazení: žádné. Rozšířená telemetrie a drain inventura nedostupná (404), nelze potvrdit pokrytí všech requestů ani monitoring. Přímý živý web/prohlížečový smoke test neověřen; webový index není live evidence. Nezaměňovat READY nebo absenci logů za E2E. Nebyly zakládány testovací účty ani měněny skutečné profily.
- A2.2 před/po DB rollout: 21 auth users, 21 profiles, bez chybějících profilů, bez neaktivních profilů a čekajících platných pozvánek v pozorovaném okamžiku. Žádná migrace nepřepisovala historické profily. Tato agregovaná pozorování nejsou průkaz funkcí na všech účtech.
- Human evidence před merge #385 (29. 11.): uživatel potvrdil nezměněné nastavení Supabase GitHub integrace (bez auto-deploy SQL) a dostupnou zálohu. Konektor nepotvrdil ani jedno přímo. Pro další migrační merge znovu získat čerstvé potvrzení/provider evidence; neodvozovat z tohoto zápisu trvalé povolení.

## Provedené balíčky a důkazy

| PR | Účel | Merge SHA |
| --- | --- | --- |
| [#381](https://github.com/ARTalesAdmin/ARTales/pull/381) | Chráněný kanonický PLAN/APPLY runner a checkpoint | 508fc74d15bb801f5490edb33d8d0fe5f3d1f30d |
| [#382](https://github.com/ARTalesAdmin/ARTales/pull/382) | A1 DB-first ekonomické RPC | bee8718d48ad1cc805cb7996d416f933fef92430 |
| [#380](https://github.com/ARTalesAdmin/ARTales/pull/380) | A1 aplikační integrace | dc2c09b71942e2c1eb35d8001703a9072ee5c82d |
| [#383](https://github.com/ARTalesAdmin/ARTales/pull/383) | A2.1 server-side pozvánkový lookup | 7daa056b01ce3a9922f4fd7e29b9a2fea3fe8b36 |
| [#384](https://github.com/ARTalesAdmin/ARTales/pull/384) | A2.1 DB access boundary | f18e237c31ba664413d893c37aa52326a6fe8334 |
| [#385](https://github.com/ARTalesAdmin/ARTales/pull/385) | A2.2 transakční identita | 6cb7b02b573daaffed4467fb0dfd55bda1aa2e62 |
| [#386](https://github.com/ARTalesAdmin/ARTales/pull/386) | A2.2 aplikační cutover | f2dc533013ab1a072208e55df1d9472470f2fdb1 |

Všechny výše uvedené PR jsou skutečně merged. Žádný z nich nevyžaduje opakované APPLY, merge ani deploy. Staré nesouvisející otevřené PR nejsou aktivní prací tohoto auditu.

### A1 — ekonomická hranice
Ledger 31 -> 32 -> 33; aplikační integrace až po DB readback. Všech šest dotčených ekonomických RPC service-only, kanonická serverová autorita, integrita a idempotence; nové invoker RPC, unikátní idempotency index, welcome marker a dva triggery. Regresní testy a nezávislé ACL/ledger kontroly PASS. Authenticated E2E platby/ekonomiky zůstává otevřené; C1/C2 nejsou tímto uzavřeny. A1 release deployment dpl_H9cCuBeeYRS3pmhaiyujQXGKy9rQ (historický, nahrazen novějšími deployi).

### A2.1 — pozvánky
App-first: #383 zavádí server-only lookup hashované, pending, neexpirované pozvánky s minimální projekcí, odděluje manager list přes session-scoped přístup. #384 odstranila veřejnou read policy, zpřesnila manager INSERT, ponechala revoke-only UPDATE a minimální sloupcové granty; hash není klientsky čitelný, interní email helper pouze service_role. Izolované role a negativní testy, nezávislý katalog/ACL/ledger PASS. Ledger 33 -> 34, 11 příkazů přesně odpovídalo zdroji. Authenticated invite E2E otevřené.

### A2.2 — životní cyklus identity
DB-first #385, následně app #386. Kanonická interní artales_private.sync_identity_v1(uuid), SECURITY INVOKER, postgres owner, search_path=pg_catalog, bez přímého EXECUTE pro PUBLIC/anon/authenticated/service_role; stávající self-scoped public.artales_ensure_profile_after_login_v082() a public.artales_complete_onboarding_v082(text,text) pouze authenticated, owner postgres, pevný search_path. Trigger public.artales_sync_profile_from_auth_user_v081() bez přímého klientského EXECUTE, původní auth.users trigger zachován. A2.1 email helper nadále service-only.
- Zamyká auth identitu/profil a kandidátní pozvánku; přijetí, role a acceptance audit v jedné transakci. Ověřený email z auth.users; žádná role z mutable metadata. Deaktivované profily zůstávají neaktivní, bez automatického přijetí pozvánky. Nový nepotvrzený účet reader, neprivilegovaný; již existující účty bez retroaktivního přepisování rolí. Více současně platných pozvánek na normalizovaný e-mail: fail-closed nová role, pozvánky zůstanou pending, původní role funguje. Konzervativní pravidlo bylo předloženo spolu s přesným kandidátem #385 k autorizaci a nasazeno.
- Zachování registračního auditu (regresní oprava před nasazením). Onboarding přes existující RPC; validace handle, completion marker, kontrola aktivity. App lib/profileSync.ts již nepoužívá service-role zápis; ověřuje session a čte vlastní profil přes RLS. Login, onboarding, reader signup, invite signup a auth callback přepojeny; sessionless signup bez sync, recovery cesta zachována. Stará paralelní aplikace je nahrazena v aktuálním produkčním deploymentu. Neznamená to, že veškeré ostatní operace už respektují is_active.
- DB exact reviewed HEAD 83aef9a671180bcecf846a3d44747449c5a03bf4: všech pět workflow PASS (46247434652 identity, 46247434651 economy, 46247434611 admission, 46247434603 source history, 46247434615 runner). Včetně izolovaného PG17 s reálnými syntetickými rolemi, souběhem login/revoke, inactive, audit, confirmation a ambiguity.
- App exact final HEAD 99742fecc12d8a9965078070764ec9ad199ed405 (merge main do izolované větve bez force, 9 původních blobs zachovány, společný CI workflow). [CI 46250933997](https://github.com/ARTalesAdmin/ARTales/actions/runs/46250933997): 2/2 jobs PASS, TypeScript, lint, 4/4 pozvánkové testy + 9/9 identity adapter/call-site, DB regrese A2.1/A2.2. Vercel preview PASS. První aplikační CI falešně zahrnulo historické SQL mezi aplikační volající; opraven pouze test inventury, nikoli historický SQL nebo produkční implementace. Testy používají syntetická data. Authenticated browser E2E otevřené.
- Production APPLY [46250609127](https://github.com/ARTalesAdmin/ARTales/actions/runs/46250609127) success; nezávisle 12 ledger SQL statements pokrývají přesně zdroj, všechna čtyři těla funkcí souhlasí. Ledger hash 96b39286b04b2ab9df0d829c60d5b6cb1aebeaa6b9806b0750c4eb8fda876933. Blob 94b23d6275383d364d0f551856b2f010f7c3cf80. ACL/readback potvrzeny. Dva autentizované SECURITY DEFINER wrappers zůstávají úmyslně volatelné přihlášeným uživatelem; jejich existenci nelze bez další analýzy pokládat za selhání nebo bezmyšlenkovitě revokovat.

## Migrační evidence a zavedený postup

Zmrazený historický checkpoint: supabase/history/production-checkpoint-20261126.json (31 položek). Neměnit historické migrační soubory ani ledger; zdrojová inventura a přesná coverage nových položek jsou zásadní. Pinned CLI 2.122.0. Níže identifikátory již provedených migrací, nikoli instrukce ke spuštění.

| Migrace | SQL SHA-256 | PLAN run | APPLY run |
| --- | --- | --- | --- |
| 20261126125926_artales_economic_rpc_authority_v1.sql | e5a9e172a6c6efe3c2da0f57ea8d1fc80b4b48f0201b40f3cf9bfe8e813bf02b | 46126240275 | 46126566706 |
| 20261126131030_artales_economic_rpc_integrity_v1.sql | bde121567b73d0c9faf2746779ffde143bc17307fdd41fd194fac8f46f5e550c | 46126983454 | 46127446296 |
| 20261128094513_artales_invite_access_boundary_v1.sql | 7a9d1c73444ae6fefa390d6c259be723c6379cca039af50f43d377c61696d1a9 | 46133384878 | 46133594225 |
| 20261129091549_artales_identity_lifecycle_v1.sql | 5830e88a5400723e0998dca26d0092145021b9b7e934b493e7035841122bdf7c | 46249877527 | 46250609127 |

A2.2 PLAN artifact 15305940695 (ZIP digest becffd1af9c0d5fb5cad74bc87723200c29a1f2f81b340e963850dd08d3124f9); APPLY artifact 15306415522 (ZIP digest 7fd92d5848c6fc8d1b8e297646b65431603886f8d43f68448a25949412520371). Úspěšný APPLY a nezávislý ledger/catalog jsou autoritativní evidence; artifact ZIP digest není PLAN proof digest.

Při nové SQL změně: čerstvý main + read-only audit; vytvořit migration filename skutečným pinned CLI (help/version, migration new v izolaci; v minulosti CI v mktemp bez provider secrets), nepřepisovat historii. Testy na disposable PG17 se skutečnými omezenými rolemi. Před source-only merge vyžádat výslovnou exact-head autorizaci + aktuální důkaz nepřítomnosti Supabase GitHub auto-deploy a zálohy. Kanonický PLAN workflow .github/workflows/artales-production-readonly-plan.yml, main only, mode one-migration, main_sha, migration_filename, migration_sha256, chráněný env artales-production-plan; read-only role artales_prod_plan_ro. Ověřit skutečný run, artifact, receipt a nezávislý ledger. Kanonický APPLY .github/workflows/artales-production-one-migration-apply.yml, main_sha, migration_filename, migration_sha256, plan_run_id, plan_proof_digest, chráněný env artales-production-migrations, samostatné schválení člověkem. Přesná jedna migrace; revalidate before write. Při nejasném výsledku STOP a nezávislý readback, žádný retry naslepo. Poté ledger/source/ACL/policy/advisors a nasazení kompatibilní app s vlastním schválením. Standardní Vercel Git integration; žádný ruční alternativní deploy. Konektor GitHub dispatch nepodporoval, uživatel proto spouštěl workflow v UI. Neměnit to bez nového zadání.

## Další práce — A2.3 (pracovní označení, ne nový schválený release)

Cíl: obecná hranice oprávnění a respektování aktivity účtu v existujících uživatelských/redakčních/administrativních tocích; poté audit integrity activity_log. Neopravovat slepě advisories ani nepřidávat nový paralelní systém. Nejprve ověřit live schema a skutečné volající; sestavit matici povolených operací podle rolí (anon, reader/member, editor/admin, inactive variant, service role), zvolit nejmenší koherentní balíček.

1. Rehydrate AGENTS, release policy, roadmap, tento handoff, aktuální main/PR/production ledger. Ověřit zda už uživatel provedl ruční login smoke; případné zjištěné potíže jsou priorita. Při možnosti skutečně izolovaného testovacího prostředí provést chybějící E2E; žádné testovací mutace zákaznické produkce bez zvláštního souhlasu.
2. Read-only inventura efektivních grants PUBLIC/anon/authenticated/service_role, table/column/sequence/function ACL, RLS policy, vlastníci, security definer/invoker, search_path, views, storage. Rozlišit legitimate self-scoped RPC od neomezené autority. Zmapovat active-state napříč role helpery, app guards/server actions, přímým Data API a redakčními operacemi. Konkrétní neopravené slabiny nepublikovat v tomto veřejném repo zápisu. Výsledek potvrdit na skutečném zdroji/live katalogu a syntetických rolích; dřívější počty jsou pouze časové snapshoty.
3. Prostudovat lib/guards.ts, lib/auth.ts, lib/permissions.ts, lib/activityLog.ts a relevantní SQL policies/helpers, nikoli se spoléhat na názvy. Zkontrolovat auditní autoritu, identitu aktéra, scope události a neměnnost auditních dat podle skutečných legitimních volajících. Je-li potřebná změna, zachovat pozitivní toky, žádné plošné revokace. GitHub code search dříve vracelo prázdné výsledky i pro známé symboly; použít úplný strom, přesné fetch_file a git grep v existujícím izolovaném CI.
4. Izolované pozitivní/negativní testy rolí včetně inactive, transakční integrita, zachování manager/redakce/admin. Bez skutečných uživatelských mutací. Aktualizovat přesné PR metadata a testy; požadovat schválení až u reálné produkční brány.
5. Následně B1/B2 hranice chráněného plného obsahu a interních draftů v DB/API/Storage (nikoli Reader přepis), C1/C2 atomické ověřené platby/fulfillment, D5 SEO dle roadmap. C3 podmínka ostrého placeného provozu; Wave II+ zatím backlog. A2, A3 a Wave I nejsou kompletně uzavřeny.

## Handoff princip

Nové vlákno může navázat přímo na krok A2.3 read-only audit. Předchozí autorizace #385, #386 a APPLY jsou spotřebované pro uvedené přesné akce; nepřenášet na nový HEAD, další migraci, dispatch nebo nový release. Handoff je dokumentační změna v samostatném PR, nikoli změna produkce. Ověřené artefakty se odkazují na skutečné provider IDs; nezapisovat klíče, JWT, DB URL, osobní údaje ani podepsané download URL.
