AVN-SYSTEME-2026 — KOREKSYON SENKRONIZASYON MILTI-KONT

Sa pake sa a gen:
- index.html: aplikasyon AVN ak senkronizasyon pataje twa-fason (three-way merge).
- api/avn-users.js ak api/avn-cloud.js: API ki te deja nan pwojè a, konsève san chanjman.
- vercel.json, manifest ak logo yo: konsève.
- supabase/avn_shared_sync.sql: nouvo fonksyon Supabase ki nesesè pou fizyon sekirize a.

ENPÒTAN — PA DEPLOYE INDEX.HTML LA ANVAN MIGRASYON SUPABASE LA:
1. Fè yon backup AVN/Supabase anvan nenpòt chanjman.
2. Louvri Supabase > SQL Editor.
3. Louvri fichye supabase/avn_shared_sync.sql, kopye tout SQL la epi egzekite li yon sèl fwa.
4. Verifye pa gen okenn erè. Migrasyon an kreye fonksyon ak yon ti tablo journal; li pa efase ni modifye done lekòl ki deja la.
5. Apre SQL la reyisi, ranplase fichye pwojè a sou menm GitHub repo a ak kontni ZIP sa a epi deplwaye sou menm pwojè Vercel la. Pa kreye nouvo pwojè.

KONPÒTMAN SEKIRIZE:
- Chanjman sou dosye diferan ka fizyone otomatikman.
- Efasman dosye ki gen ID konsève kòm efasman, pa kòm done ki manke.
- Si de kont modifye menm dosye/menm seksyon san baz komen, operasyon an bloke olye li ranplase done.
- Aparèy ki gen done lokal ak Cloud men ki poko gen baz konparezon ap rete bloke; chaje kopi Cloud la sèlman apre backup ak verifikasyon.
- Senkronizasyon otomatik lanse apre koneksyon epi chak 20 segonn pandan sesyon an aktif.

LIMIT TÈS:
Kòd JavaScript la pase tès sentaks lokal. Migrasyon SQL la dwe egzekite epi verifye sou pwojè Supabase reyèl la anvan yo ka konfime tès entegrasyon milti-kont. Pake sa a poko deplwaye.
