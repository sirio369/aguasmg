# AcquaHub — Referência granular por módulo

> Documento de **referência profunda** para o Claude do colaborador. O [`CLAUDE.md`](../CLAUDE.md)
> é o ponto de entrada (onboarding, arquitetura, regras). **Este arquivo detalha módulo a módulo**
> para evitar erros ao editar. Leia a seção do módulo que você vai mexer **antes** de tocar no código.
>
> Tudo vive em **um único** `public/index.html` (`<script type="module">`). Os módulos são separados
> por comentários `// ---------- NOME ----------`. Os números de linha abaixo são **aproximados**
> (mudam a cada edição) — use-os como ponto de partida e confirme com busca pelo cabeçalho.

---

## 0. Invariantes que NUNCA podem ser quebrados

1. **`main` = produção.** Push no `main` → deploy automático no Cloudflare. Trabalhe em branch, abra PR.
2. **Toda mudança em `index.html`/`sw.js` exige subir `const CACHE = 'coleta-vN'` em `sw.js`.**
   **Cheque a versão viva antes** (`curl -s https://campo.aguas-mg.workers.dev/sw.js | grep -o 'coleta-v[0-9]*'`)
   e suba para um número **acima** dela. Docs (`.md`) NÃO são servidos pelo Worker → não precisam de bump.
3. **`node --check` no bloco de script e no `sw.js`** antes de commitar (não há build que pegue erro).
4. **Backend:** DDL via `apply_migration`; teste RPC com **rollback E2E** antes de expor; `grant execute`
   a `authenticated`, `revoke` de `anon`/`public`; `notify pgrst, 'reload schema'`.
   Função nova em `public` nasce executável por **PUBLIC** (logo pelo `anon`); `create or replace` **mantém** os
   grants que já existiam, então esquecer o `revoke` na criação deixa a função aberta para sempre. Também vale
   para helper interno (`revoke ... from public, anon, authenticated`). Auditoria só leitura:
   `qa/auditoria_funcoes_anon.sql` (19/12/2026: só `bi_dados` aberta de propósito; reforço em
   `docs/migracao_rpc_anon_reforco.sql`).
5. **Nada de segredos no frontend** (`service_role`, `vapid_private`). RLS + RPCs `SECURITY DEFINER`.
6. **PostgREST e overload de RPC:** adicionar/retirar um parâmetro de uma RPC **cria outra função**
   (overload) — o PostgREST fica ambíguo. Para alterar assinatura: **`drop function ...(assinatura antiga)`
   + `create`** (e re-`grant`). Só use `create or replace` quando a assinatura é idêntica.
7. **`execute_sql` (MCP) retorna só o resultado da ÚLTIMA instrução** → combine com `jsonb_build_object`.
8. **Geometria PostGIS = SRID 31983** (UTM, metros). Para o mapa/lat-lon, `ST_Transform(...,4326)`.
   Distância em metros direto com `ST_Distance` (não converta para `geography`).
9. **Aprovação/notificação: um único mecanismo para o app inteiro.** `perfil.aprovador_uuid` /
   `aprovador2_uuid` (configurados em Administração › Colaboradores, §5.6) + `"9 - suprimentos".sup_aprovadores_de(uid)`
   (fallback: todo `aprovador`/`admin` ativo) — que define **quem é avisado E quem pode aprovar** (fila/aprovar/rejeitar
   checam `"9 - suprimentos".sup_e_aprovador_de(aprovador, solicitante)`, §5.0) + `"9 - suprimentos".sup_notificar(...)` **disparado por
   trigger** `AFTER INSERT/UPDATE` na tabela de negócio — nunca inline na RPC. Regra de ouro:
   notificação **pessoal** (ao próprio interessado) nunca leva `p_exceto`; notificação de **grupo**
   sempre leva `p_exceto = auth.uid()` (ator). **Módulo novo que precisa de aprovação/notificação →
   reaproveite isso, não crie hierarquia paralela.** Ver §5.6 (origem) e §6.4 (segundo uso, Frotas).
10. **Schema = audiência (reorg 2026-09).** Schemas **geo-facing** (`1`–`5`, `7`, `8`) o time de GIS
    conecta o QGIS. Schemas **app-only** (`9`, `10`, `11 - perdas_nrw`, `12 - retaguarda`) **nunca**
    recebem `GRANT USAGE` a papéis `gis_*` — acesso só via RPC `SECURITY DEFINER`. Dado com PII (CPF,
    fotos de documento) ou config/cálculo interno **não** vai pra schema geo. Tabela nova = escolha
    explícita do lado no PR. `"6 - analises"` foi aposentado (`logger_pressao`→`8`, `dmc`→`7`, NRW→`11`).
    **Exceção pontual:** uma tabela *pode* morar num schema geo (ex.: `8`) e ainda assim ser app-only —
    não é o schema que decide sozinho, é ter **RLS habilitada sem policy pra `gis_*`** (ex.:
    `programacao_pesquisa`, `pp_config`, `rede_pp_segmento`/`_fonte`, §4.3): artefato interno do app que
    convive no mesmo schema da rede por conveniência de FK/trigger, mas não é cadastro curado — quem
    precisa ver isso no QGIS usa a vitrine (`vw_gis_programacao_pesquisa`), nunca a tabela crua.
11. **Consórcio de um registro de campo não vem do `localStorage 'consorcio'`** — esse valor só é gravado
    pela tela de Pressão (quem nunca lançou pressão manda `null`). Resolva **no servidor**: ZA do ponto
    (`"1 - suporte_geografico".limite_za`) → valor do app → `perfil.consorcio` (ex.: `app_pav_registrar`, §2.6;
    `app_abertura_servico_registrar`, §3.2; `app_ocorrencia_registrar`, §2.3). O perfil fica por último: a mesma
    pessoa atende as duas ZAs. Pior que `null` é o valor **errado**: na ocorrência da pesquisa 8/19 estavam na ZA
    oposta ao ponto (o aparelho tinha o consórcio da última Pressão).
12. **Foto/documento com dado pessoal vai no bucket PRIVADO `fotos-privadas` (LGPD, 2026-11-06, sw v331,
    `docs/migracao_fotos_privadas.sql`).** O `fotos-campo` é **público** (link abre sem login — exportações de
    pavimento e outras usam isso), então só recebe foto operacional. Pastas privadas: `cnh/`, `pessoas/`, `epi/`
    (foto do colaborador e assinaturas, inclusive `termo_frota`), `seg/` (APR/PT/PET) e `sst/` (QSMS campo) — regex
    `PRIV_RE` no `index.html`. **Upload:** sempre `sb.storage.from(fotosBucket(path)).upload(path,…)` (escolhe pelo
    prefixo; o caminho gravado no banco não muda). **Exibição:** continue montando `SBASE+caminho`/`fotoURL()`: um
    `MutationObserver` global troca em `<img>/<a>/<iframe>` o link dessas pastas por URL assinada de 1 h
    (`privAssinar`, cache 50 min); `window.open` e `window.print` foram embrulhados para esperar a assinatura (e as
    imagens do `#relatorio`). Sem a assinatura (offline, sem permissão, arquivo ainda não movido) cai no link público.
    **Quem lê** = `public.fotos_priv_pode_ler(name, owner)` na policy `fotos_priv_select`: CNH → dono do upload, o
    próprio condutor (`frota_condutor`/`_cnh_historico`), `frota_responsaveis()` e admin; `pessoas/` → admin;
    `epi/`/`seg/`/`sst/` → qualquer logado. **Pasta nova com dado pessoal:** acrescente no `PRIV_RE`, no `case` da
    função e no `with check` de `fotos_priv_insert`. Arquivos antigos: `scripts/storage/mover_fotos_privadas.ps1`
    (Storage API `object/move`, service_role digitada na hora; idempotente — rode de novo p/ pegar envio de app antigo).

---

## 1. Fundações compartilhadas (todo módulo depende disso)

### Navegação — `// navegação` (~L751)

**Tela inicial (2026-12-16, sw v632; ordem e nomes da v634):** sem título no topo (só a ⚙️ admin). Blocos: **Execução** na ordem
Cadastro técnico › Loggers › Mapeamento de pressão › Projetos › VRPs › Pesquisa › Ramal de intervenções › Gestão de
Pavimento › Entrevistadores › Segurança do Trabalho · **Suporte** na ordem Gestão Interna › Almoxarifado › Frota › RH
(› Meus colaboradores; a **Estrutura Organizacional** fica dentro do RH desde a v665) › QSMS › Biblioteca (ordem da v681) · **Em desenvolvimento** (inclui **Ensaio de reaterro**, gate `ME.qualidade` mantido) ·
**Rótulos (v634):** o Auxiliar de Programação (`auxiliar_programacao`, `aux_acesso`, `ap*`) é exibido como **Gestão Interna** em
todo o app (card, título, voltar, engrenagem); desde a **v665** há uma pesquisa só, **Pesquisa** (`pesquisa`, pelo
rastreador, §4.3.10): o traçado manual saiu do app e a tela `pesquisa_rt` passou a usar o id `pesquisa`. Ids de tela, colunas e RPCs não mudaram; a doc segue usando os nomes antigos
como nome técnico dos módulos.
**Administração** (Administração só admin; **Vitrine** com gate `dev_acesso` — o bloco aparece para admin ou `dev_acesso`) ·
Fiscalização. O **QSMS campo** saiu da home: fica no hub QSMS, categoria **Formulários** (`#qsCampo`); o card QSMS aparece para
`ME.qsms` **ou** `ME.qsms_campo`, e quem só tem o campo vê só a categoria Formulários (`#qsGestao` escondido). Terceiro: o
Cadastro técnico do bloco Execução só aparece com `terceiro-cad`; do Suporte sobra só o Almoxarifado (`terceiro-almox`).
- `const SCREENS=[...]` lista os `id` de cada `<main>`. **Adicionou tela nova? Inclua o id aqui**,
  senão `irPara` não a exibe/esconde.
- `irPara(id)` esconde todas as telas menos `id`, marca o nav e chama o `init` do módulo
  (`if(id==='loggers') carregarLoggers();` etc.). **Registrou tela nova com init? Adicione o `if`.**
- Botões: `data-go="tela"` navega; `data-back` volta pra `home`. Botões de voltar próprios
  (`#pgBack`, `#mtBack`, `#rlBack`, ...) têm wiring explícito no fim do respectivo módulo.
- **Gates de papel** rodam em `irPara`/no load do `ME`: `homeGate()` (botão Auxiliar de Programação),
  `entInit()` (subdivisões do Entrevistadores). **Cuidado:** a `home` aparece no boot **sem** passar
  por `irPara`, e `ME` carrega assíncrono — por isso o gate também é chamado quando `app_me` resolve
  (ver §Auth). Botão gated novo → siga esse padrão (nasce `hidden`, revela no gate).
- **Botões da home menores (2026-09):** override `#home .grid`/`#home .mod`/`#home .mod .ic`/
  `#home .mod .nm` (gap 6px, padding 8px 6px, ícone 19px, rótulo 10,5px) — **só na home**, não mexe em
  `.mod`/`.grid` globais (Frota, área de Almoxarifado etc. continuam do tamanho normal). Motivo: com
  12 cards em grid 2 colunas, o tamanho antigo não cabia numa tela sem rolar (medido 375×667: ~264px
  de sobra). Testado com harness fora do app (mede `getBoundingClientRect` real, sem o `min-height:100%`
  do `.wrap` mascarar a medida) — estes valores dão ~36px de folga no mesmo 375×667.

### Login — tela `#login` (redesenho 2026-10-27)
- Ilustração de fundo escolhida pelo tamanho da tela (CSS, sem JS): **celular/estreito** = `public/login/login-celular.webp`
  (vertical; `background-size:100% auto` ancorada embaixo + `background-attachment:local`; `.lg-box` reserva
  `margin-bottom:calc(100vw*.78)` p/ os personagens nunca ficarem atrás do formulário — em tela baixa a página rola);
  **notebook** (`min-width:860px` **e** `min-aspect-ratio:4/3`) = `login-notebook.webp` (cover), formulário à esquerda.
  No notebook o recuo da esquerda é `padding-left` do `#login` (não da `.lg-box`, que antes perdia a largura e cortava o
  e-mail) e a `.lg-box` tem 320px com `zoom:1.25` → bloco de ~400px na tela, tudo ampliado na mesma proporção (2026-10-28).
- Campos com ícone (e-mail/cadeado) e botão 👁 `#lgOlho` (mostrar/ocultar senha). IDs `#email/#senha/#entrar/#loginErr` mantidos.
- Login continua sempre em tema claro.

### Perfil / papéis — objeto `ME`
- Carregado por `sb.rpc('app_me')` → `ME = {id,nome,email,cargo,funcao,is_admin,is_almoxarife,pode_aprovar,equipes[]}`.
- `funcao ∈ {admin, campo, aprovador, almoxarife, frotas, qsms}`. `pode_aprovar` = aprovador **ou**
  admin. `is_almoxarife` = almoxarife **ou** admin. `frotas` libera o CRUD completo de veículos e a
  seção "Equipe administrativa" em **Frotas** (§6). `qsms` **não libera mais nada** (2026-09 — a tela
  que abria foi removida por completo, §6.3); o valor continua existindo só por compatibilidade de
  quem já tinha esse acesso configurado.
- `ME.qsms` (2026-10-28) = acesso à gestão **QSMS · Segurança do Trabalho** (§18): admin, engrenagem
  `perfil.qsms_acesso` ou cargo de QSMS (`"16 - qsms".qsms_pode`). Não tem relação com `funcao='qsms'`.
- `supGetMe()` (~L2412) carrega sob demanda e faz fallback `campo` se falhar. No login (§Auth) o `ME`
  é carregado globalmente e dispara os gates.
- **Cuidado:** `ME` pode ser `null` no início. Sempre teste `!!(ME&&ME.pode_aprovar)`.

### Envio online/offline — `// envio` (~L533) + `// IndexedDB` (~L527)
- `enviarOuEnfileirar(item, msgOk)`: se online tenta `enviar(item)`; se falhar/offline, grava na fila
  IndexedDB (`store 'fila'`) e sincroniza depois (`sincronizar()`).
- `enviar(item)`: para cada `item.fotos[param]` (Blob) faz upload em
  `storage.from('fotos-campo').upload('<item.pasta>/<item.id>_<param>.jpg')` e seta
  `fields[param] = path`; depois chama `sb.rpc(item.rpc, fields)`.
  - **Regra de ouro das fotos:** a **chave** de `item.fotos` tem que ser **exatamente o nome do
    parâmetro** da RPC (ex.: `p_foto_hd`). Blobs falsy são pulados (foto opcional = ok).
  - `item = {id, tipo, rpc, pasta, fotos:{p_x:Blob}, fields:{...}}`. Se algum `p_x` é **array**
    (`text[]`) em vez de path escalar, acrescente `fotosArray:['p_x', ...]` — `enviar()` envolve o path
    resultante em `[path]` só para esses params (ver Frotas §6.1, primeiro uso).
  - **Número variável de arquivos** (assinaturas): `item.anexos={chave:Blob}` + `anexosParam` (default
    `p_anexos`) → cada Blob sobe como `<pasta>/<id>_<chave>.jpg` e a RPC recebe **um jsonb** `{chave: path}`
    (Segurança do Trabalho §18, primeiro uso). Canvas de assinatura → JPEG com fundo branco antes (`segSigJpeg`).
- `sincronizar()`: erros com `code` SQLSTATE (5 chars) = rejeição de negócio → descarta o item;
  erro de rede → mantém e tenta depois.
- `comprimir(file)` (~L598): reduz p/ ~1600px/JPEG 0.7 antes do upload. **HEIC/HEIF (2026-11-13, sw v385):** a foto
  "alta eficiência" da câmera (Samsung/iPhone) não abre no Chrome do Android e o bucket `fotos-campo` só aceita
  jpeg/png/webp/pdf ("mime type image/heic is not supported") → `comprimir` converte no aparelho com **heic2any**
  (cdnjs 0.0.4, carregado só quando aparece um HEIC, `heicLib`/`heicParaJpeg`) e **nunca devolve HEIC cru**, mesmo
  que o JPEG fique maior. Offline sem a lib em cache → toast pedindo conexão ou foto em JPG. Toda foto nova que vai
  ao Storage deve passar por `comprimir` (o avanço de Projetos subia o arquivo cru; corrigido no mesmo PR).

### GPS — `// GPS` (~L579)
- `iniciarGPS()` faz `watchPosition` e atualiza `gps={lat,lon,acc,alt,ts}`; chama os `*OnGps()` de
  cada módulo (`lgOnGps`, `pqOnGps`, `capOnGps`, `asOnGps`, `cadOnGps`). **Módulo com mapa "Você"
  ou validação por GPS → exponha um `xOnGps()` e some na lista.**
- `PRECISAO_MAX` = tolerância; botões de salvar ficam `disabled` até `gps.acc<=PRECISAO_MAX`.

### Fotos e Storage
- Bucket público **`fotos-campo`**; `fotoURL(path)` monta a URL pública (`SBASE + path`).
- Pastas por módulo (`pasta` do item): `pressao`, `logger`, `abertura`, `captacao`, `ocorrencia`,
  `vrp` (upload direto via `vrpUpload`), `epi` (`epiUpload`). Bucket `biblioteca` é separado (PDFs).

### Relatórios PDF — `REL_CSS` / overlay `#relatorio`
- Padrão: monta HTML num overlay `#relatorio` e chama `window.print()` (CSS `@media print`).
  Usado por loggers (§Loggers), VRP, comprovantes de suprimentos, relatório de veículo (§6.2) e relatório diário
  da pesquisa (§4.3.9).
- **Mapa estático no PDF:** `relMapaCanvas(pts,W,H,desenhar,opt)` (tiles OSM num canvas → `<img>`; `desenhar(ctx,xy)`
  pinta linhas/pontos por cima). Use-o em vez de mapa Leaflet no relatório (Leaflet não imprime bem). Opções em §4.3.9.
- **Logo do consórcio no cabeçalho** (2026-11-24, sw v456): `relLogoHtml(...cons)` devolve `<span class="relLogos">` com
  `logo-aguas-integradas.png` (texto com "Águas"/`CAI`/`ZA1004`) e/ou `logo-eficiencia-hidrica.png` ("Efici"/`CEH`/`ZA0200`);
  sem consórcio reconhecido, nada. `relComLogo(html,...cons)` insere antes do primeiro `<div class="relBadge"` do `.relTop`.
  Com logo: consolidado da intervenção (`iv.cons`), logger (`p.consorcio`), visita VRP e visita primária, OS de manutenção de
  VRP (`app_vrp_os_ver.consorcio`), relatório diário da pesquisa (`consorcios`, uma ou as duas), veículo e atividades QSMS
  (APR/PT/PET — sem consórcio cai no texto "Águas Integradas & Eficiência Hídrica" → as duas logos). Sem logo (não têm
  consórcio): termos de equipamento/condução, comprovante de EPI e relatório do condutor.

### Mapas — camada base rua/satélite (2026-09, novo) — `mapAddCamadaBase(map,tileOpts,ctlPos)`
- **Todo mapa Leaflet do app** (9 instâncias: Estanqueidade `estMap`, Loggers `lgMap`, VRP `vrpMap`,
  Cadastro técnico `cadMap`, Pesquisa `pqMap`, Produtividade `prodMap`,
  Programação de pesquisa `ppMap`, Produtividade de pressão `prpMap`) passou a chamar essa função em
  vez de montar seu próprio `L.tileLayer(...).addTo(map)` — antes só existia OpenStreetMap, sem opção
  de satélite. A função cria as duas camadas (`rua` = OpenStreetMap, `sat` = Esri World Imagery,
  `https://server.arcgisonline.com/.../World_Imagery/...`, grátis, sem chave/custo) e adiciona um
  **botão pequeno** (`L.Control` customizado, mesmo padrão do botão "📍" de `pqMap`) que alterna entre
  as duas com um toque só (`🛰️`↔`🗺️`) — **decisão deliberada**: cogitou-se usar o `L.control.layers`
  nativo do Leaflet (painel expansível com nomes), mas um botão de toque único é mais rápido em campo
  (uma mão, sem abrir painel primeiro).
- **Assinatura:** `tileOpts` (opcional) repassa opções extras pras DUAS camadas — hoje só usado por
  `ppMap`, que já dimia o OSM (`opacity:.55`, pro traçado de rede colorido por cima se destacar) e
  precisa da mesma opacidade no satélite. `ctlPos` (opcional, default `'topright'`) posiciona o botão —
  só `ppMap` passa `'topleft'`, porque `'topright'` já tem a barra de desenho (`L.Control.Draw`) daquele
  módulo; **cuidado ao adicionar controle novo num mapa existente:** confira que posição já está
  ocupada antes de deixar no default.
- **Mapa novo no futuro → sempre chame esta função**, nunca `L.tileLayer(...).addTo(map)` direto — é
  assim que o toggle satélite continua valendo pra tudo sem precisar lembrar módulo por módulo.

### Mapas — contorno das ZAs (2026-09-15) — `mapAddLimiteZA(map)`
- Desenha o **limite das ZAs** (contorno tracejado, não-interativo, sob os dados) pra ajudar a delimitar
  as áreas de cada consórcio. Chamado logo após `mapAddCamadaBase` nos mapas de **Pesquisa** (`pqMap`),
  **Produtividade** (`prodMap`), **Acompanhamento** (`paMap`) e **Programação** (`ppMap`).
- Fonte: RPC `app_limite_za(p_consorcio default null)` → `"1 - suporte_geografico".limite_za` (2 polígonos:
  ZA0200 Betim / ZA1004 Contagem), simplificado (`st_simplifypreservetopology(geom,15)`) → ~19 KB. **Sem
  gate de papel** (o geofonista também vê). O resultado é cacheado em `_limiteZaData` e reusado nos 4
  mapas (1 fetch por sessão).

---

## 2. Coleta de campo (schema `"8 - coleta_campo"`)

### 2.1 Mapeamento de pressão — `// MAPEAMENTO DE PRESSÃO — tela inicial em mapa` · telas `pressao` (mapa) + `pressao_reg` (formulário)
- **Tela inicial = mapa (2026-11-17, sw v407):** `pressao` abre o mapa da região (`prMap`, `prMapInit`) com **limites das ZAs**
  (`app_limites_zas`, chip liga/desliga), os **DMCs oficiais** (`"7 - setorizacao".dmc` vigentes, RPC **`app_pressao_dmcs()`**, chip
  liga/desliga) e a **rede de água** (chip "Rede", ligado por padrão, a partir do zoom 14, azul com opacidade 0,45 e sem clique — pane
  `prRede` entre DMCs e pontos; reaproveita `cadReq`/`cadData` do Cadastro técnico = mesma RPC e cache por área no IndexedDB, sw v408).
  **Filtros ZA + DMC** (2026-11-17, sw v408; dois `select` `#prFZa`/`#prFDmc`, substituíram o painel de chips por DMC): ZA = Todas/ZA1004/
  ZA0200; DMC = Todos ou **um só** DMC (lista da ZA escolhida). Recortam limites, DMCs e pontos, ajustam a frase de contagem e
  enquadram o mapa na seleção; guardados no aparelho em `localStorage.pr_filtro`. Ponto entra no filtro de DMC pelo `dmc`+`consorcio`
  que a RPC devolve,
  ponto **"Você"** (GPS + círculo de precisão, pane próprio por cima; `prMapOnGps` é chamado pelo `iniciarGPS`; botão 📍 centraliza)
  e as **pressões aferidas nas últimas 36 h por qualquer usuário** (RPC **`app_pressao_recentes(p_horas default 36)`**, máx. 168 h,
  devolve pressão/cota/consórcio/DMC pelo ponto/HD/foto/coletor (nome do `perfil`)/data). Cor = escala fixa 10–50 mca (`prPCor`),
  rótulo com o valor e popup com o detalhe + foto. Recarrega ao abrir a tela, no ⟳, a cada 2 min com a tela aberta e quando a fila
  offline sincroniza. Caches no aparelho: `pr_limites_za`, `pr_dmcs`, `pr_recentes`. Botões: **➕ Registrar pressão** (→ `pressao_reg`)
  e **📊 Produtividade** (→ `pr_prod`). Migração: `docs/migracao_pressao_mapa.sql`.
- **Pontos sugeridos p/ teste de estanqueidade do DMC (2026-11-17, sw v409):** com um DMC escolhido no filtro aparece o chip
  **Estanqueidade** (ligado por padrão) + lista de pares abaixo do botão de registrar. RPC **`app_pressao_estanq_pontos(p_dmc cod_za)`**
  (`docs/migracao_pressao_estanq_pontos.sql`): cada trecho de `"2 - infra_agua".rede` com uma ponta dentro e outra fora do DMC é um
  cruzamento; cruzamentos a ≤30 m viram 1 **par** (numerado no sentido do azimute a partir do centro). Cada par = ponto **D** (dentro) +
  **F** (fora): ligação ativa (`situacao='R'`) do próprio trecho que cruza (`ligacoes.nu_trecho`, ≤250 m) ou de outro trecho a ≤60 m,
  sempre ≥5 m do limite; sem ligação → **ponto na rede** a ≥10 m do limite e ≤120 m do cruzamento (medir em hidrante/registro). Traz
  também a válvula de manobra mais próxima do cruzamento (≤40 m), DN/material, matrícula e endereço. Lado vazio = sem ligação nem rede
  cadastrada (borda da ZA). **Medido** = pressão das últimas 36 h (qualquer usuário) a ≤30 m do ponto (cliente, `prEstMedida`) → o
  popup mostra o valor e a lista o **Δ dentro − fora**. **No mapa só aparece o losango preto da fronteira** (cruzamento da rede
  com o limite, `divIcon` 14 px girado 45°, borda branca — símbolo diferente das bolinhas de pressão aferida, sw v433) — os chips D/F
  e as linhas tracejadas saíram em 2026-11-19 (sw v432); tocar o losango abre o popup do par (dentro/fora, navegar até o cruzamento, registrar pressão). Pane `prEst` (z 440) abaixo das pressões. Cache por DMC em memória +
  `localStorage.pr_est_<cod_za>`; leva até ~2 s nos DMCs grandes de Betim (05/06, ~85 pares). Substitui a antiga tabela fixa
  `ponto_estanqueidade` (calculada sobre outra camada de DMC).
- **Formulário** (`pressao_reg`, "‹ Mapa" volta): o mesmo de antes; ao salvar volta ao mapa (`prAposSalvar`).
- Leitura de manômetro + foto + GPS. Salva via `app_registrar_pressao` (fila).
- **Duas fotos (2026-09):** **Foto do manômetro** (obrigatória, `fotoBlob`→`p_foto`) e **Foto do número HD**
  (opcional, `fotoHdBlob`→`p_foto_hd`, inputs `.fFotoHd`/preview `#fotoHdPrev`). Ambas vão no `item.fotos`
  (`enviar` faz upload por param e seta o path). Coluna nova `"8 - coleta_campo".mapeamento_pressao.foto_hd`
  + param `p_foto_hd` na RPC (recriada com `drop`+`create` p/ não gerar overload — regra §0.6; grant só `authenticated`).
- **Unidade de medida (2026-09):** ao lado do valor há `#pressao_un` (**MCA/BAR/KPA**, default MCA). O valor é
  **convertido p/ mca no cliente** antes de enviar (`vmca`: kpa÷9,80665; bar×10,1971621; mca as-is) — a coluna
  do banco (`p_pressao_mca`) continua sempre em **mca**, sem mudança de backend.
- **Teste de estanqueidade — REMOVIDO (2026-11-17):** a tela `estanqueidade` (pontos sugeridos, alvo `prAlvo`) saiu do app.
  Ficam só os resultados: as leituras feitas nela seguem em `mapeamento_pressao` (coluna `ponto_estanqueidade_id`); a tabela
  `ponto_estanqueidade` e as RPCs `app_estanqueidade_listar`/`app_estanq_poligonos` seguem no banco sem uso (app em cache ≤ v406).
- Subtela **Produtividade de pressão** (`pr_prod`,
  `// PRODUTIVIDADE DE PRESSÃO` ~L4093, RPCs `app_pressao_filtros`/`app_pressao_produtividade`).
  No mapa da produtividade, o **popup de cada ponto** traz pressão/**cota**/**cota+pressão**/HD/data/coletor +
  **link "📷 Ver foto do manômetro"** (`SBASE+pr.foto`, aba nova) quando há foto. **Chips de métrica**
  (`#prpMetric`/`PR_MET`/`prpSetMetric`, 2026-09-24) alternam a visualização entre **Pressão** (mca, escala de
  cor fixa 10–50), **Cota** e **Cota + Pressão** (m, escala de cor **automática** por min/máx dos pontos) —
  muda a cor + o rótulo do marcador e recalcula os cards (média/mín/máx) no cliente a partir de `prpData`.
  `app_pressao_produtividade` devolve `foto` **e `cota`** (=`cota_m`) nas `properties` dos pontos.

### 2.1.1 Resultados de pressão e estanqueidade — tela `press_res` (2026-11-30, sw v495) · `docs/migracao_pressao_resultados.sql`
- **Onde:** Auxiliar de Programação › 🛠️ Serviços técnicos › 📐 Setorização. Gate `aux_acesso`/admin (front `prrInit`, banco
  `sigos_pode_ver`). Funções `prr*`. Só leitura: nada é gravado. Objetivo: apoiar o relatório de setorização de cada DMC.
- **Dados:** RPC `app_pressao_resultados()` devolve todas as aferições (hora de Brasília) com `za` (pelo ponto, não pelo aparelho),
  `dmc` que contém o ponto, `d_lim`, `prox` (outros DMCs a até 200 m → "fora"), logradouro mais próximo e o par programado antigo
  (`ponto_estanqueidade`). Filtros ZA/DMC/período/posição no cliente. Sem DMC escolhido: resumo por DMC.
- **Teste de estanqueidade (com DMC):** (1) **cruzamentos atuais** (`app_pressao_estanq_pontos`): D = aferição dentro do DMC e F = fora,
  a até 30/60/100 m do ponto sugerido (padrão 30 m, igual ao campo), sem limite de 36 h; (2) **pares programados antes de 17/11/2026**,
  pelo vínculo gravado. Dupla escolhida: a mais recente com até 24 h entre os lados; senão a última de cada lado (sinalizada).
- **Não há veredito de estanque:** a coleta não registra se o limite estava fechado. A coluna "Conferir" aponta lado faltando, dias
  diferentes, lado trocado em relação ao limite atual, medição a mais de 100 m do ponto programado e pressão > 100 mca.
- **Extração:** tudo sai de `prrPts()`, com a mesma numeração P01, P02… (por data, dentro dos filtros; desmarcar um ponto renumera).
  **Pacote .zip** (JSZip do cdnjs: fotos originais `P01_DENTRO_2026-10-06_08h47_42mca_manometro.jpg`/`_hd.jpg`, Excel com link para a
  foto do pacote, KML e GeoJSON; foto que falhar vai para `FOTOS_NAO_BAIXADAS.txt`), **Excel** (Resumo, Pontos aferidos, Teste de
  estanqueidade), **KML** e **Relatório fotográfico** (folha `#relatorio`: mapa geral + detalhe por grupo de pontos, pares, pontos e fotos).
- **Cuidados:** a cota é altitude do GPS; um ponto na divisa aparece em dois DMCs (dentro de um, fora do outro); a numeração só vale
  para o mesmo filtro, então gere todos os arquivos de um relatório de uma vez.

### 2.2 Loggers — `// MÓDULO LOGGERS` (~L782) · telas `loggers_hub` / `loggers` / `logger_det`
- **Card "Loggers"** (home, antes "Loggers temporários") → **hub `loggers_hub`** com 2 botões:
  **⏱️ Temporários** e **📌 Fixos**. Os dois abrem a **mesma tela `loggers`**; o modo (`lgModo`
  ∈ `temp|fixo`, global) **filtra a lista** e **define a flag** de qualquer logger criado ali.
- **Flag `instalacao_logger_calibracao.logger_temporario`** (boolean, default **false**): `true`=temporário,
  `false`=fixo. Marcada `true` nos **97** remanescentes da limpeza de 2026-10-17 (ver abaixo). A listagem
  (`app_loggers_listar`) devolve a coluna; o front filtra por `lgModo` (temp = flag true). Criação
  (`app_logger_criar`, **param novo `p_temporario boolean default true`**) grava conforme o botão
  (`lgModo==='temp'`). A tela `loggers` volta pro `loggers_hub` (botão `#lgVoltarHub`), não pra home.
- **Limpeza 2026-10-17:** removidos todos os `pendente`, `dados pendentes` (removido) e `concluído`
  **sem dados de pressão** (135 loggers + 62k linhas de `logger_pressao` via FK CASCADE); backup em
  `"8 - coleta_campo"._bkp_loggers_del_20261017`/`_bkp_logger_pressao_del_20261017`. Restaram **97**
  concluídos com pressão, todos `logger_temporario=true`.
- **Ciclo (situação DERIVADA, não há coluna):** temporário = `pendente → instalado → removido ("dados pendentes")
  → concluido`. **Não existe mais** promoção automática após 7 dias.
  **Fixo (2026-11-11, sw v366): o ciclo termina em `instalado`** — não há remoção nem extração de dados.
  Filtros do fixo = Todos/Pendente/Instalado; o detalhe de um fixo instalado é `resumoFixo(p)` (dados + fotos
  da instalação, sem formulário de remoção); `app_logger_remover` **recusa** logger fixo; o PDF do fixo não tem
  as seções Remoção/Finalização (Pressão vira a seção 3).
- **OS SIGOS (2026-11-11, sw v366, `docs/migracao_logger_os_sigos.sql`)** — 1 OS por logger (`os_sigos`), nos dois modos:
  - Campo **OS SIGOS obrigatório** na instalação e na criação avulsa (`#di_os` → `p_os_sigos` em
    `app_logger_instalar`/`app_logger_criar`, param novo com default null): o botão só libera com o nº no padrão
    (`lgOsOk`/`vmSigOk` no front, `sigos_os_base` no banco). **Fase 2 pendente:** no banco o `p_os_sigos` ainda é
    opcional (app antigo em cache / fila offline); depois do PR em produção, aplicar o bloco do fim da migração.
  - No detalhe (todas as etapas pós-instalação, exceto "dados pendentes", que já tem o campo `#fzOs` preenchido):
    linha "OS SIGOS: nº + selo + Editar/＋ Adicionar" (`lgSigRow`/`lgLigarSig`) → **`app_logger_set_os_sigos(p_id,
    p_os_sigos)`** (qualquer autenticado, online; não aceita apagar). `app_logger_finalizar` não apaga mais a OS
    quando o campo vem vazio.
  - Lista: `OS nº` + selo `sgxS` em cada linha e chips **"SIGOS:"** (`#lgSig`, `renderSigFiltros`/`lgMatchSig`, mesmos
    rótulos de `VM_SIG` da Gestão de VRPs): sem OS / pendente / executada / encerrada sem execução / não aparece /
    fora do padrão / **⚠️ encerrado no app (temp: removido ou concluído · fixo: instalado) e não executado no SIGOS**.
    Situação vem do `sgxGet` (1 RPC em lote); chips somem offline. O PDF mostra a OS SIGOS no cabeçalho.
  - Inputs `#di_os`, `#fzOs`, `#lgSigIn` estão em `SGX_INPUTS` (aviso da situação ao digitar).
- **Tabela base:** `"8 - coleta_campo".instalacao_logger_calibracao`. **View:** `vw_loggers`
  calcula `situacao_atual` a partir das datas (`data_instalacao`, `data_remocao`, `data_finalizacao`)
  e `dias_instalado`. **Não crie coluna `situacao`** — mexa no CASE da view.
- **RPCs:** `app_loggers_listar()` (retorna a lista já achatada), `app_logger_criar` (avulso, já
  instalado), `app_logger_instalar`, `app_logger_remover`, `app_logger_finalizar` (anexa .json +
  OS SIGOS), `app_logger_editar(p_id, p_campos jsonb, p_foto_* ...)`, `logger_pressao_importar`,
  `logger_pressao_stats`, `app_logger_set_multiplicador`, `app_logger_set_converter_mca`.
- **Fotos:** instalação = HD, leitura, numeração, cavalete, fachada + **extra** (opcional);
  remoção = HD + cavalete. Params: `p_foto_hd`, `p_foto_leitura_hd`, `p_foto_numeracao_hd`,
  `p_foto_cavalete`, `p_foto_fachada`, `p_foto_extra`. Colunas: `foto_hd_instalacao`,
  `foto_leitura_hd_instalacao`, `foto_numeracao_hd_instalacao`, `foto_cavalete_instalacao`,
  `foto_fachada`, `foto_extra`, `foto_hd_remocao`, `foto_cavalete_remocao`.
- **OS COPASA:** `os_copasa_instalacao/remocao/social` (texto) — editáveis só pelo **lápis**
  (`formEditarLogger`/`salvarEdicaoLogger`), via `p_campos`. `os_sigos` tem campo próprio (ver OS SIGOS acima).
- **Lápis** (`editarLogger`, gate `pode_aprovar && !p.novo`): edita campos digitados **e** todas as
  fotos (miniatura atual + substituir/adicionar), inclusive as que faltavam em loggers antigos.
  Salva pela fila (`app_logger_editar` com `p_campos` + `p_foto_*` = paths; `coalesce` mantém o que
  não veio).
- **Estado:** `loggersData`, `lgFiltro`, `lgCons`, `detPonto`, `detFotos`, `lgEnviando`, `lgView`,
  `lgMap`, `lgMarkers`. `LG_SIT` (labels/cores por situação), `LG_CONS` (ZA1004/ZA0200).
- **Pressão / ancoragem:** o relógio do logger é **irreal** (arranca na configuração de bancada; só o
  horário/intervalo relativo vale). Regra: `ts_real = ts + (data_instalacao − 1ª leitura com pressão>0)`,
  coluna **`ts_real`** em `"8 - coleta_campo".logger_pressao` (mantém `ts` bruto p/ auditoria). Janela válida
  = **[data_instalacao, data_remocao]** → descarta o zerado de bancada (início) e o pós-remoção (fim).
  A ancoragem roda **no servidor**, dentro do `logger_pressao_importar` (idempotente; há também
  `logger_pressao_reanchor(id)` para reprocessar). `logger_pressao_stats` e a view **`vw_logger_pressao`**
  (BI, tem coluna `codigo`=label ex. J-4285) usam `ts_real` + janela. `volume`/`intervalo_volume_d`
  **não** dependem disso (vêm das leituras de HD + datas).
- **Pressão no corpo do app (não só no PDF):** `logger_pressao_stats` devolve, além dos agregados
  (mín/média/mediana/máx mca+kpa, série), os **contadores de pulso** (`pulsos_total`, `pulsos_com_pressao`,
  `pulsos_sem_pressao`, `intervalo_min` — esperado 15). `lgPressaoBox(stats)`/`lgCarregarPressao(p,elId,cb)`
  renderizam cards + gráfico (`relPressaoSVG`) + nota de pulsos, com estilo inline (não dependem do REL_CSS).
  Usado: (1) na **finalização** (`fzResumo`) — o botão **Concluir só habilita** quando os dados carregam
  (`pulsos_total>0`); (2) no **logger concluído** (`resumo` → `lgResumoPressao`). Logger sem pressão
  (`pulsos_com_pressao=0`) mostra alerta ⚠️.
- **Multiplicador de pressão (2026-09, só no logger concluído):** card **antes do card "Mínima"**
  (`lgMultCardHtml`), input + botão pequeno **💾 Salvar** — editável só para quem já vê o lápis
  (`ME.pode_aprovar`; demais colaboradores veem o valor aplicado, somente leitura). Padrão **1**.
  Coluna `instalacao_logger_calibracao.multiplicador_pressao` (numeric, `check > 0`), gravada por
  `app_logger_set_multiplicador(p_id, p_multiplicador)` (mesmo gate do lápis: `sup_funcao in
  ('admin','aprovador')`). **O multiplicador entra dentro do próprio cálculo kPa→mca — nunca mexe no
  kPa bruto:** `mca = round(kpa * multiplicador / 9.80665, 4)`. Aplicado em **todo lugar que deriva
  mca a partir do kPa cru**, então salvar atualiza tudo junto, sem passo manual extra:
  `logger_pressao_stats` (cards + gráfico do app + PDF, e devolve o valor atual em `multiplicador`)
  e a view **`vw_logger_pressao`** (CSV `app_logger_pressao_export` e qualquer BI que leia a view —
  ela também expõe a coluna crua `multiplicador_pressao` p/ auditoria). `vw_loggers`/`app_loggers_listar`
  também repassam `multiplicador_pressao`. Salvar recarrega `lgCarregarPressao(...,true)` na hora —
  cards, gráfico e o próprio card do multiplicador atualizam juntos. **Não aparece no PDF** (removido
  2026-09 — o multiplicador é detalhe operacional do app/CSV, não precisa poluir o relatório impresso;
  o número que importa pro relatório, já corrigido, continua nos 4 cards Mínima/Média/Mediana/Máxima).
- **Seletor "Necessário conversão para MCA?" (2026-09-16, na tela de conclusão + no logger concluído):**
  card `lgMcaCardHtml`/`lgMcaWire` (segmento **Sim / Não**) **acima** do multiplicador, mesma permissão
  (`ME.pode_aprovar`; só-leitura pros demais, e escondido quando é o padrão "Sim"). Coluna
  `instalacao_logger_calibracao.converter_mca` (boolean, **default true**), gravada por
  `app_logger_set_converter_mca(p_id,p_converter)` (gate `sup_funcao in ('admin','aprovador')`).
  **Semântica:** entra no MESMO cálculo, mudando só o divisor — `mca = round(kpa * multiplicador / DIV, 4)`,
  `DIV = 9,80665` quando `converter_mca=true` (kPa→mca, como sempre) **ou `1` quando `false`** (assume que
  os dados **já estão em MCA** — não converte, só aplica o multiplicador). Espelhado em
  `logger_pressao_stats` (devolve `converter_mca`) e na view `vw_logger_pressao` (nova coluna
  `converter_mca` no fim; CSV/BI saem coerentes). O **multiplicador permanece** editável e persistente do
  mesmo jeito. Ambos os controles agora aparecem também na **tela de conclusão** (`fzResumo`, chamada de
  `lgCarregarPressao(...,true)`), não só no logger já concluído.
- **Card "📐 Modelo (previsto)" (2026-09):** card extra logo acima do grid Mínima/Média/Mediana/Máxima
  (`lgCardModelo`, borda tracejada p/ não confundir com dado medido), com o valor de projeto/simulação
  (`instalacao_logger_calibracao.pressao`, já vinha em `p.pressao_modelo` via `app_loggers_listar` —
  não precisou de RPC/coluna nova). Só aparece quando o ponto tem valor de modelo **e** há amostra de
  pressão (`d.n>0`). Em `lgPressaoBox(d, pressaoModelo)`, usado tanto no **logger concluído**
  (`lgResumoPressao`) quanto no **preview de finalização** (`fzResumo`) — comparação lado a lado entre
  previsto e medido nos dois lugares onde a caixa de pressão aparece. **No PDF** (`relPressaoHtml`)
  mora no **tópico 5 · Pressão**, junto dos cards medidos — **saiu do tópico 1 · Localização**
  (2026-09) onde ficava sozinho, sem nada pra comparar do lado.
- **Exportar CSV** (logger concluído): botão `lgExportarCsv(p)` → RPC `app_logger_pressao_export(id)`
  (espelha `vw_logger_pressao`, janela válida, `ts_real` local) → CSV `;`-separado, decimais com vírgula,
  BOM UTF-8 (abre no Excel PT-BR). Arquivo `logger_<codigo>.csv`.
- **Colunas sem unidade no nome + unidade em coluna própria (2026-09-16) — reestruturação da view
  `vw_logger_pressao` e do CSV.** Tirou-se a unidade do nome das colunas; a unidade da **pressão** virou
  coluna à parte (temperatura/bateria ficaram sem unidade, a pedido). Fluxo por linha:
  `Pressao_Inicial` + **`Unidade_Inicial`** → `Multiplicador` → `Pressao_Ajustada` (=inicial×multiplicador)
  → `Pressao_Final` + **`Unidade_Final`** (sempre `mca`) → **`Converteu_MCA`** (Sim/Não) → `Temperatura` →
  `Bateria`. **`Unidade_Inicial` é dinâmica pelo seletor:** `kPa` quando converte (Sim) — a inicial é o
  bruto do sensor e só a final vira mca; **`mca` quando NÃO converte** (Não) — o dado já vem em mca e só
  recebe o multiplicador. `Pressao_Final = pressao_inicial*mult/DIV` (`DIV=9,80665` no Sim, `1` no Não).
  **Colunas antigas renomeadas na view:** `pressao_kpa`→`pressao_inicial`, `pressao_final_kpa`→
  `pressao_ajustada`, `pressao_mca`→`pressao_final`, `multiplicador_pressao`→`multiplicador`; novas
  `unidade_inicial`/`unidade_final`/`converteu_mca`. Como `create or replace view` não renomeia coluna,
  a view foi **`drop`+`create`** (junto com a dependente **`0 - vitrine_gis.vw_gis_logger_pressao`**). A
  **vitrine também foi renomeada** (a pedido, 2026-09-16): passou a expor `pressao_inicial`/`unidade_inicial`/
  `pressao_final`/`unidade_final`/`converteu_mca` (saíram `pressao_kpa`/`pressao_mca`); `grant select` a
  `gis_visualizacao` refeito. ⚠️ **Repontar a camada no projeto QGIS** — os campos `pressao_kpa`/`pressao_mca`
  deixaram de existir na vitrine. `app_logger_pressao_export` e `lgExportarCsv` seguem os novos nomes.
  **Cota + rótulo na vitrine (2026-09-24):** a base `vw_logger_pressao` passou a expor **`cota`** (= `i.elev`
  do ponto do logger); a vitrine **`vw_gis_logger_pressao`** ganhou **`cota`**, **`cota_mais_pressao`**
  (= `cota + pressao_final`, a linha piezométrica) e **`rotulo`** no formato **`XX mca | XX m - XX m`**
  (pressão | cota – cota+pressão, arredondados; só pressão quando não há cota). `grant select` a
  `gis_visualizacao` mantido — usar `rotulo` como campo de rótulo no QGIS.
- **Filtro "concluído" segrega dados:** `app_loggers_listar` devolve `tem_pressao` (bool); o sub-filtro
  `#lgSub` (`lgSub`/`renderSubFiltros`/`lgMatchSub`) aparece só no filtro **concluído** com
  **✅ Com dados de pressão** / **⚠️ Sem dados** (+contagens) — torna visível a quantidade de loggers
  com problema. A lista marca "⚠️ sem dados de pressão" nesses.
- **PDF:** `emitirRelatorio(p)` / `relDocHtml(p)` (`// Relatório do ponto` ~L1039) — seções
  Localização (mapa sugerido×instalado), Instalação, Remoção, Finalização, Pressão (SVG de
  `logger_pressao_stats`) + bloco **OS COPASA** sempre visível.
- **Cuidado:** ao adicionar param de foto/campo a `criar`/`instalar`/`editar`, respeite a regra do
  **drop+create** (invariante §0.6) e re-`grant`. E a chave em `item.fotos` = nome do param.

### 2.3 Pesquisa — `// MÓDULO PESQUISA` (~L2067) · telas `pesquisa` / `ocorrencia` / `produtividade`
- Trechos retos (GPS início→fim) + **ocorrências** + produtividade.
- **Ocorrência** (`ocRegistrar`): `app_ocorrencia_registrar` (fila, pasta `ocorrencia`), tabela
  `"8 - coleta_campo".ocorrencia` (campos `tipo`, `local_ref`, `observacao`, `foto`, `lat/lon`,
  `consorcio`, `usuario` texto, `pesquisa_id`, `origem`). Foto obrigatória. É **dado geo**
  (movida de `"12 - retaguarda"` em 2026-09): visível no QGIS via `0 - vitrine_gis.vw_gis_ocorrencia`
  (curada — sem `foto`/`usuario`/gps cru).
- **Tipos (`#ocTipo`, 2026-10-27):** dois grupos — **Vazamento** (visível · não visível (ruído) · extravasamento ·
  cavalete/hidrômetro) e **Fraude** (`Fraude - Derivação de ramal` · `- Ligação clandestina` · `- Rompimento de
  lacre` · `- Corte violado` · `- Hidrômetro violado`). **`Outro` saiu** do dropdown (3 registros antigos seguem
  valendo). O texto do option é o valor gravado em `tipo`. **Regra única: vazamento = tipo que não começa com
  `Fraude`** — front `ocEhFraude()` (+ `OC_TIPOS_VAZ`/`OC_TIPOS_FRAUDE`/`OC_ROT` rótulos curtos, junto da Abertura
  de serviços) e SQL `tipo not ilike 'fraude%'` no `app_pp_acompanhamento`. Tipo novo de fraude: começar com
  `Fraude - ` e incluir em `OC_TIPOS_FRAUDE`.
- **Consórcio (2026-10-27):** `app_ocorrencia_registrar` grava a ZA do ponto (§0.11) — antes gravava o
  `localStorage`, e 8/19 estavam na ZA errada; backfill feito (backup das chaves em
  `"8 - coleta_campo"._bkp_ocorrencia_consorcio_20261027`, `docs/migracao_pesquisa_ocorrencias_fraude.sql`).
- **Importante:** as ocorrências alimentam a **fila de Abertura de serviços** (§Auxiliar de
  Programação) via `app_ocorrencia_fila`/`app_ocorrencia_os` (colunas `os_numero/os_criada_em/os_por`).
- **Produtividade** (`// MÓDULO PRODUTIVIDADE` ~L2200): RPCs `app_pesquisa_filtros`,
  `app_pesquisa_produtividade` (mapa com ocorrências).

### 2.4 VRPs (levantamento de visita) — `// MÓDULO VRP` (~L1552) · telas `vrp` / `vrp_det`
- Baseado em `"2 - infra_agua".vrps`. Situações: `pendente` / `localizada` / `nao_localizada`.
- **Identificador exibido (2026-11-25, sw v457):** `vrpIdLabel()` troca o `label` vindo de `app_vrp_listar` pelo `cd_no_agua`
  na carga (online e cache); o `num_vrp` aparece como nome secundário (`vrpSub`) na lista, tooltip, busca e PDF; no Excel,
  colunas "VRP (nó)" + "Nome". Ver §15.
  Formulário dinâmico `VRP_FORM` com condicionais (`show(a)`); ao visitar, ponto visitado abre o
  **resumo read-only + PDF** (`vrpResumo`/`vrpRelatorio`), não novo formulário.
- **RPCs:** `app_vrp_listar`, `app_vrp_visita_registrar`, `app_vrp_visita_ver`. Tabela `vrp_visita`.
  Upload de fotos via `vrpUpload(blob,suf)` (pasta `vrp`).
- **Filtros:** situação, consórcio, busca (nome/código → mapa), e **"Filtro João"** (`VRP_JOAO`,
  conjunto fixo de 57 códigos; `vrpMatchJ`).
- **Estado:** `vrpData, vrpFiltro, vrpCons, vrpView, vrpMap, vrpMarkers, vrpAtual, vrpAns, vrpFotos,
  vrpUltima, vrpEnviando, vrpBuscaTermo, vrpJoao`.
- **Export Excel (2026-10, só `pode_aprovar`):** botão **⬇ Excel** (`#vrpXls`, revelado por `vrpXlsGate()` em
  `vrpCarregar`) → `vrpExportarXlsx()` exporta a **lista filtrada** (situação/consórcio/busca/Filtro João): cadastro
  (consórcio, VRP, nó, diâmetro + colunas extras de `VRP_XLS_EXTRA` que vierem preenchidas em `app_vrp_listar`,
  observação, lat/lon), situação, quem/quando vistoriou e **todas as respostas da última vistoria** (`VRP_FORM`
  sem fotos; fotos só a contagem). As respostas vêm de `app_vrp_visita_ver` (1 chamada por VRP não pendente,
  6 em paralelo) — **sem RPC nova nem mudança de banco**. Gate só no front (como o export TXT do Roteiro):
  as RPCs usadas já são abertas a `authenticated`.
- **`cd_no_agua` visível para o usuário** (não só na busca): na lista (`vrpRenderLista`) aparece ao
  lado do nome da VRP; no mapa (`vrpRenderMapa`) entra no `bindTooltip` (hover). Já vem de
  `app_vrp_listar` — não precisou mudar RPC.

### 2.5 Cadastro técnico — `// CADASTRO TÉCNICO` (~L1821) · tela `cadastro`
- Camadas PostGIS no mapa por bbox: **limite das ZAs**, reservatório, booster/bomba, elevatória, poço, macromedição,
  **VRPs**, **Válvulas de manobra**, **Hidrantes**, rede, ligações, **rede de gás** (`CAD_DEF`). Camadas `whole:true` baixam a ZA inteira 1x; pesadas usam
  `step` (célula de cache).
  - **Rede de gás (2026-09, `CAD_VER v5→v6`):** camada **`rede_gas`** (GASMIG, `"4 - redes_terceiros".rede_gas`,
    1.271 linhas MULTILINESTRING, âmbar `#f9a825`, `whole:true`, começa desligada). Só leitura/visualização;
    branch `rede_gas` na RPC `app_cadastro_geojson` (props id/material/diametro/municipio) — popup genérico.
  - **Hidrantes (2026-10-05):** camada **`hidrantes`** — view **`"2 - infra_agua".unidades_hidrantes`**
    (hidrantes = `nos_agua` com `cd_no_agua LIKE 'HDT%'`, 80 pts, indigo `#3949ab`, `whole:true`, começa ligada).
    Espelha o padrão de `unidades_macromedicao` (view no schema `"2 - infra_agua"`, carregável direto no QGIS como
    camada PostGIS key=`id`/srid 31983). Branch `hidrantes` na RPC `app_cadastro_geojson`
    (props cd_no_agua/nome/funcao/cota/referencia) — popup genérico. `CAD_VER` inalterado (a chave de cache da
    camada nova já é distinta; camadas existentes não mudaram de dado).
  - **Válvulas de manobra (2026-11-09, sw v336 — refeita):** camada **`valvulas_manobra`** — view
    **`"2 - infra_agua".unidades_valvulas_manobra`** = `nos_agua` com prefixo **REG, RGF, ALM ou VBO** (2.405 nós: ZA0200 1.304,
    ZA1004 1.101). Mesmo padrão dos hidrantes: acompanha sozinha a carga diária de nós (`10_sync_nos.py`), sem tabela própria.
    Blue-grey `#455a64`, `whole:true` (`p_limit` 5000), **começa desligada**. Branch `valvulas_manobra` da RPC
    `app_cadastro_geojson` → props cd_no_agua/**tipo** (prefixo)/**situacao** (`estado` A→Aberta, F→Fechada; 396 fechadas)/
    diametro/material/cota/referencia — popup genérico. Migração `docs/migracao_valvulas_manobra.sql` (aplicada 09/11/2026).
    **Antes** (2026-10-15, sw v249) a camada lia `"2 - infra_agua".caixas_manobra` = 448 **polígonos de caixa** (tipo_co
    12201/12202, só ZA1004), que não casam com nenhum nó — mostrava as caixas, não as válvulas. A tabela e o branch
    `caixas_manobra` da RPC **continuam** (app em cache ≤ v335 ainda pede); podem sair depois. Chave de cache nova →
    `CAD_VER` inalterado. Exclui VRP (tabela própria `vrps`, chip próprio).
  - **Busca "Válvula · código" (2026-11-09, sw v337):** opção `valvulas_manobra` no `#cadBuscaCamada` → branch
    `valvulas_manobra` da `app_cadastro_buscar`: procura em `unidades_valvulas_manobra` por `cd_no_agua` (aceita só o número,
    ex. `1249821`, ou o prefixo, ex. `VBO`) ou `referencia`, 25 resultados, rótulo "Válvula RGF… · DN 75 · Aberta".
    `cadIrPara` liga o chip da camada sozinho (`cadOn[layer]=true`). Migração `docs/migracao_busca_valvula.sql` (aplicada).
  - **Isolamento de trecho (2026-11-09, sw v340):** "vazamento no trecho X → quais válvulas fechar". No popup de um
    trecho da camada **Rede** (e no popup da busca "Rede · trecho", sem ponto → parte de todos os pedaços do trecho) há o botão **🚱 Isolar este trecho** → `isoRodar(trecho, ponto tocado, falhas)` chama
    **`app_isolamento_trecho(p_nu_trecho, p_lat, p_lon, p_falhas text[])`** (authenticated = todo mundo) e mostra no mapa
    (`isoLayer`) a **área que fica sem água** (laranja), as **válvulas numeradas** (vermelho = fechar; cinza = já F no
    cadastro → "confirmar em campo"), **pontas soltas** (amarelo) e válvulas fora do grafo (cinza claro); painel `#isoPainel`
    abaixo do mapa com a lista (🧭 navegar, **Não opera** → recalcula tratando a válvula como tubo, "desfazer"), avisos e
    **📤 Compartilhar** (Web Share ou WhatsApp, com link do Maps de cada válvula). Só online.
    **Banco** (`docs/migracao_isolamento_valvulas.sql`, aplicada 09/11/2026): grafo próprio, derivado — não altera `rede`:
    `"2 - infra_agua".isolamento_valvula` (como cada válvula foi encaixada) + `isolamento_aresta` (trechos, pedaços de trecho,
    pontes), refeitos por **`"2 - infra_agua".isolamento_recalcular()`** (só postgres; ~segundos). Válvulas: **REG, ALM, RGF, VBO,
    RGA, RGD** (fora VRP e DSC); trechos `situacao='D'` (desativados) fora, `C` (em construção) dentro. Encaixe: REG/ALM já são
    nós dos trechos (`no`); RGF/RGA/RGD/VBO quase nunca são — ~1.070 ficam no **vão entre duas pontas de rede** não ligadas
    (`ponte`: a válvula é a única ligação entre os lados), ~130 sobre um trecho (`corte`: o trecho vira pedaços a–válvula–b; o
    ponto tocado escolhe o pedaço), 127 sem rede a ≤3 m (`fora`, ignoradas). A RPC é uma busca em largura (CTE recursiva) a
    partir das pontas do trecho que para em toda válvula: as alcançadas são as que fecham. 10–160 ms; mediana 2 válvulas / 1,4 km.
    0 válvula = rede sem ligação cadastrada com o resto (ex.: rede em construção) → aviso na tela.
    ⚠️ **Rodar `select "2 - infra_agua".isolamento_recalcular();` depois de toda carga de rede/nós** (`10_sync_nos.py` e
    recarga da rede) — senão o isolamento usa o grafo velho. Não calcula quem fica sem água além da área (fora do escopo).
  - **Limite das ZAs (2026-10-29, sw v301):** camada **`limite_za`** (1º chip, **começa ligada**) — os 2 polígonos de
    **`"1 - suporte_geografico".limite_za`** (ZA0200 Betim, ZA1004 Contagem) desenhados só como **contorno tracejado roxo**
    `#8e24aa` (`fill:false`, `dashArray 6,4`, mesmo visual do mapa da Estanqueidade), **sem clique** (`interactive:false`) e
    jogado para trás (`bringToBack`) para não atrapalhar o toque nas redes/unidades. Não passa pela `app_cadastro_geojson`: a
    entrada do `CAD_DEF` tem **`rpc:'app_limites_zas'`** (RPC já existente, sem parâmetros, simplificada a 5 m) e
    **`contorno:true`**; `cadReq` devolve `{rpc,params:{}}` e `cadData(key,params,rpc)` chama essa RPC no lugar da padrão.
    Cache igual às demais `whole` (chave `CAD_VER+'limite_za|all'`). `CAD_VER` inalterado (chave nova). ⚠️ **Se o
    `limite_za` for recarregado** (`app_limite_za_set` / `12_sync_bairros_limite.py`), **suba `CAD_VER`** — senão o app
    continua mostrando o limite antigo que está no IndexedDB.
  - **Máscara fora das ZAs (2026-10-29, sw v303):** junto com o contorno, `cadMascara(gj)` desenha um polígono do
    **mundo inteiro com todos os anéis das ZAs como furos** (`fillRule` evenodd do Leaflet → buraco de ilha dentro da ZA
    volta a escurecer), cinza `#1f2937` a **45%**, sem borda e sem clique, no pane próprio **`cadMascaraPane`** (zIndex 250:
    acima do `tilePane` 200, abaixo do `overlayPane` 400; `pointer-events:none`) → escurece **só o mapa de fundo** (rua e
    satélite) fora das ZAs; redes/unidades/VRPs ficam com a cor cheia mesmo fora. A máscara é adicionada **ao mesmo grupo**
    do contorno (`cadCamadas.limite_za.addLayer(...)`), então o chip "Limite das ZAs" liga/desliga os dois juntos. Mesmo
    dado/cache do contorno (sem RPC nova, `CAD_VER` inalterado).
- **Camadas num dropdown (2026-12-18, sw v646):** os chips de camada viraram um dropdown de seleção múltipla
  (`.msdd` escopado em `#cadastro`; botão `#cadCamBtn` "Camadas: N selecionadas", painel `#cadFiltros` com checkbox + bolinha
  da cor de cada camada) na mesma linha do formato + **Exportar** — uma linha só, no celular e no desktop. `cadFiltrosRender`
  monta a lista; marcar/desmarcar só atualiza o rótulo (`cadCamRotulo`) e o mapa, sem re-renderizar (o checkbox clicado sairia do
  DOM e o clique-fora fecharia o painel). "chip ligado" nas notas abaixo = camada marcada no dropdown.
- **Exportar (2026-12-18, sw v645):** na linha das camadas, select **XLSX / Shapefile** (`#cadExpFmt`) + botão **Exportar**
  (`cadExportar`). Exporta o que está filtrado: **camadas com o chip ligado** (menos o Limite das ZAs) **× área visível do
  mapa** — inclusive camada ligada abaixo do zoom mínimo (Rede/Ligações), que não aparece mas entra no arquivo. Busca direto
  na `app_cadastro_geojson` com o bbox da tela (não usa o cache por célula, que cobre área maior). **Sem teto por camada
  (2026-12-18, sw v647):** busca em páginas de 20.000 (`CAD_EXP_PAG`); pedaço que volta cheio é dividido em 4 e rebuscado
  (`cadExpBuscar`, até 14 níveis), juntando por `id` (linha na divisa vem nos dois pedaços). Antes cortava em 50.000 e a
  ZA1004 (~76 mil ligações) saía incompleta. Ligações das 2 ZAs (~135 mil) ≈ 20 consultas de ~1 s; cada uma fica longe do
  limite de 8 s da API. Só online. **XLSX** (SheetJS, `getXLSX`): 1 aba por
  camada com as mesmas colunas do popup + latitude/longitude (pontos) ou `geometria_wkt` (linhas). **Shapefile**: zip
  (`jszipLib`) com `.shp/.shx/.dbf/.prj/.cpg` por camada (nome do arquivo = chave do `CAD_DEF`), **escrito no navegador**
  sem biblioteca (`cadShpGerar` = Point/PolyLine, geometria ausente vira Null shape; `cadDbfGerar` = dBase III em UTF-8,
  nome de campo ≤10 caracteres sem acento — `amarração`→`amarracao`, repetidos ganham número —, coluna só numérica vira N,
  resto C até 254 bytes); coordenadas em **WGS 84 (EPSG:4326)**, como vêm da RPC. Sem RPC nova, `CAD_VER` inalterado.
- **Marcador "Você" sempre por cima (2026-10-29, sw v302):** `cadVoce` (`cadOnGps`) vive num pane próprio
  **`cadVocePane`** (zIndex 640: acima do `overlayPane` 400, abaixo de tooltip 650/popup 700), criado no `cadInit`. Antes
  ficava no `overlayPane` junto com as camadas e era criado **antes** delas (o `cadOnGps()` do `cadInit` roda enquanto o
  `cadAtualizar` ainda espera os dados) → qualquer VRP/unidade/hidrante/rede desenhada depois no mesmo ponto **cobria a
  bolinha** (reproduzido com uma VRP na posição do GPS). ⚠️ Marcador/destaque novo que precise ficar visível sobre as
  camadas → use um pane próprio, não a ordem de inserção.
- **RPCs:** `app_cadastro_geojson` (bbox→GeoJSON, param `p_layer`), `app_cadastro_buscar`,
  `app_limites_zas`. Cache em **IndexedDB** (`cadcache`) versionado por **`CAD_VER`** (`'vN|'`) —
  **mudou dado/camada do cadastro? Suba `CAD_VER` também**, senão o usuário fica com cache velho.
- **Popup genérico:** `onEachFeature` do `cadAtualizar` não tem template por camada — só faz
  `Object.keys(properties).join('<br>')`. Ou seja, **pra aparecer no popup basta a RPC incluir a
  coluna no `jsonb_build_object` das `properties`**; nada a mexer no frontend. Ex.: `cd_no_agua` das
  unidades operacionais (reservatório/booster+bomba/elevatória/poço/macromedição) foi adicionado só na
  RPC (a coluna já existia em `"2 - infra_agua".unidades_operacionais`, só não estava no `SELECT`).
  - **Amarração do trecho (2026-09-22, `CAD_VER v4→v5`):** mesma técnica — a **rede** agora traz no popup
    `trecho` (`nu_trecho`) e **`amarração`** (`no_agua_ini → no_agua_fim`, composta na RPC; 100% preenchida,
    17.350 trechos); a **ligação** traz `trecho` (`nu_trecho`, amarração da ligação ao trecho de rede;
    100% preenchida). Colunas já existiam em `"2 - infra_agua".rede` / `"3 - comercial".ligacoes`, só não
    estavam no `jsonb_build_object`. A rede também traz **`observação`** (`rede.observacao`, ~8% preenchida) —
    incluída **só quando não-vazia** (concatenando `|| case when ... jsonb_build_object('observação',...) else '{}' end`),
    pra não poluir o popup dos 92% sem observação com uma linha `—`. **VRPs e unidades já expõem `cd_no_agua`**
    (o nó de amarração delas) — nada a fazer. Só a RPC mudou; frontend inalterado além do bump de `CAD_VER`.
  - **VRP com pressão de projeto (2026-10-29, `CAD_VER` v7):** no popup/busca da VRP (`app_cadastro_geojson` e
    `app_cadastro_buscar`, camada `vrps`) a chave crua `pres_saida` virou **`setpoint jusante (mca)`** e entrou
    **`montante de projeto (mca)`** (`pres_max`) — rótulos legíveis porque o popup imprime as chaves como vêm. `CAD_VER`
    subiu p/ `v7` porque a camada `vrps` é `whole:true` (cache eterno no IndexedDB) e os valores de Betim mudaram.
- Marcador **"Você"** (GPS): `cadOnGps()` cria/atualiza `cadVoce` (não é apagado nos redraws de
  `cadAtualizar`, que só mexe em `cadCamadas`).
- **Estado:** `cadMap, cadCamadas, cadOn (visibilidade por camada), cadRendered, cadMem, cadVoce`.

### 2.6 Gestão de Pavimento — `// ---------- GESTÃO DE PAVIMENTO ----------` · tela `pavimento` (2026-10-21)
- **Objetivo:** registrar em campo o **pavimento a recompor** depois de um serviço (vazamento, ramal, VRP, rede, DMC etc.), com fotos e georreferência, para o time de programação programar a recomposição.
- **Formulário (`pavInit`/`pavRenderTipos`/`pavRenderBlocos`/`pavValidar`):**
  - **Serviço de origem** (select, `PAV_ORIGEM`): vazamento · ramal · fiscalização · vrp · rede_vca · rede_hdd · dmc.
  - **OS SIGOS** de origem (texto, opcional).
  - **Coordenada travada no GPS** (`pavOnGps`): mostra lat/lon ao vivo, **sem edição**; banner "Fique próximo ao local para salvar a coordenada" até `gps.acc ≤ PRECISAO_MAX` (15 m) — mesma trava anti-lançamento-remoto da pressão/loggers.
  - **Tipos de pavimento = multi-seleção** (chips `PAV_TIPOS`: grama/asfalto/concreto/bloquete/paralelepípedo/pedra portuguesa/piso especial/piso tátil/meio-fio/sarjeta). Cada tipo selecionado **abre um bloco** com **dimensão** + **2 fotos obrigatórias** (câmera **e galeria**, `comprimir` 1600px). Estado em `pavState={tipo:{dimensao,f1,f2}}`.
  - **Salvar:** gera um `grupo` uuid e envia **1 item por tipo** pela **fila offline** (`enviarOuEnfileirar`, `rpc:'app_pav_registrar'`, `pasta:'pavimento'`, fotos `p_foto1`/`p_foto2`). "Meus últimos registros" via `app_pav_minhas` (agrupado por grupo).
- **Backend:** tabela **`"8 - coleta_campo".pav_recomposicao`** (1 linha por **tipo**, colunas `grupo`/`servico_origem`/`os_sigos`/`tipo_pavimento`/`dimensao`/`foto1`/`foto2`/`lat`/`lon`/`gps_precisao`/`geom`(Point 4326)/`consorcio`/`usuario_*`; RLS **deny-all**, acesso só via RPC definer). RPCs: `app_pav_registrar(...)` (gate authenticated — qualquer usuário de campo; grava `usuario_uuid`/email/nome de `auth`; **`consorcio` = ZA cujo `"1 - suporte_geografico".limite_za` contém o ponto → senão `p_consorcio` → senão `perfil.consorcio`** — 2026-10-27, `docs/migracao_pav_consorcio.sql`; antes vinha só do `localStorage 'consorcio'`, que **só a tela de Pressão grava**, e 22/23 registros ficaram sem consórcio — backfill feito, backup `"8 - coleta_campo"._bkp_pav_consorcio_20261027`), `app_pav_minhas()` (do próprio usuário), `app_pav_listar(p_consorcio,p_servico_origem)` (gate **admin|aux_acesso**, agrupa por grupo → `itens[]`, cada item com `id` + a sua OS da recomposição — §4.4). Fotos no bucket **público** `fotos-campo` (pasta `pavimento/`). sw **v261**.

### 2.7 Ensaio de reaterro (Qualidade) — `// --- Qualidade: ensaio de compactação do reaterro` · telas `pavqual` / `pavqual_ens` / `pavqual_acesso` (2026-11-02, sw v314)
- **Objetivo:** a equipe de Qualidade faz em campo o **ensaio de compactação do reaterro** dos pavimentos que o programador marcou "Sim" na Gestão de Pavimento (§4.4) e anexa o laudo; o resultado libera a OS da recomposição ou devolve o reaterro para ser refeito.
- **Acesso:** card 🧪 **Ensaio de reaterro** em Home › 🛠️ Execução, visível só com **`ME.qualidade`** = `"8 - coleta_campo".pav_qualidade_pode(uid)` = admin **ou** engrenagem **`perfil.qualidade_acesso`** **ou** cargo **Técnico de Qualidade / Coordenador de QSMSS** (por nome do cargo, como o QSMS). ⚙️ no topo da tela (admin) → `pavqual_acesso` (`pqlAc*`, RPCs `app_pav_qual_acesso_listar`/`_set`, espelham o `qsms_acesso`).
- **Fila `pavqual`** (`pavQualInit`/`pavQualRender`/`pavQualCard`): pontos com tipo **aguardando ensaio** (`app_pav_qual_listar(p_consorcio)`, só esses tipos; desde a v320 pela `app_qual_reaterro_fila`, que junta os **blocos de obra dos Projetos** — §8 PR 4), visão **Lista/Mapa** (Leaflet, cor pela faixa de prazo), filtro de consórcio e **chips de prazo** na mesma linha (`pavPrazoChips`; `PAV_SLA_ETAPA.ensaio` = 2 dias, contados de `reaterro_status_em` = pedido ou "refeito"; há mais tempo na fila primeiro). Cada tipo mostra quem pediu, há quanto tempo, fotos do pavimento, "📍 Como chegar" e, se for 2º ensaio em diante, o motivo da reprovação anterior + data do refeito. Offline: mostra a última lista carregada.
  **Origem do pedido (2026-11-11, sw v363, `docs/migracao_qual_reaterro_origem.sql`):** cada tipo/bloco tem um quadro *Origem do pedido* com as fotos e um atalho para a informação base. **Pavimento:** "registro de campo de X em data" + as 2 fotos do tipo + **🧱 Abrir na Gestão de Pavimento** (só `aux_acesso`/admin — a `pavprog` é do Auxiliar) → `pavQualOrigem` abre a `pavprog` com **foco no ponto** (`pavpFoco`, etapa "Todas", faixa "Mostrando só o ponto… · ver todos"; o "‹" volta à `pavqual` via `pavpVolta`; o foco só vale na entrada que veio da fila — `pavpFocoNovo`). **Projeto:** a `app_qual_reaterro_fila` devolve em cada pedido `origem` = até 10 lançamentos de **Reaterro** do bloco em `"13 - projetos_obra".intervencao_avanco` (caminho começa com `<rotulo> › Reaterro`; raiz da VCA = `Reaterro…`), com data, valor, autor, obs e fotos (até 6 miniaturas no card) + **📐 Abrir a intervenção** → `pjOpen(iv,'pavqual')` (carrega `PJ_IVS` se preciso; o "‹" do `projeto_det` volta à fila — `pjDetVolta`).
- **Formulário `pavqual_ens`** (`pqe*`, estado `pqe={g,it,id,res,laudo,f1,f2}`): **GPS travado** (≤ `PRECISAO_MAX`, `pqeOnGps` na cadeia do `iniciarGPS`, mostra a distância até o ponto do pavimento) · **Resultado** Aprovado/Reprovado · **Método** (frasco de areia, cilindro de cravação, densímetro nuclear, penetrômetro DCP, outro) · **GC medido / mínimo exigido (%)** opcionais (0–200) · **Observação** (obrigatória na reprovação) · **Laudo** obrigatório (PDF ≤ 10 MB ou foto) · **fotos** (1ª obrigatória, 2ª opcional). Salva pela **fila offline** (`enviarOuEnfileirar`, `rpc:'app_pav_reaterro_ensaio'`, `pasta:'pavimento-ensaio'`, fotos `p_laudo`/`p_foto1`/`p_foto2`, `id` gerado no app).
- **Backend:** **`app_pav_reaterro_ensaio(p_id,p_pav_id,p_resultado,p_metodo,p_gc_medido,p_gc_exigido,p_obs,p_laudo,p_foto1,p_foto2,p_lat,p_lon,p_precisao,p_dispositivo)`** (gate `pav_qualidade_pode`; **idempotente por `p_id`**; exige tipo `aguardando` e sem OS; recusa GPS > 15 m; grava `tentativa` = anterior + 1 e `dist_ponto_m`; muda `reaterro_status` p/ o resultado). Tabelas/avisos/trava em §4.4.
- **Cuidados:** a fila `enviar` agora sobe **PDF** quando o blob é `application/pdf` (extensão `.pdf` + contentType); o resto continua `.jpg`. Ensaio rejeitado pelo servidor (ex.: o programador tirou da fila antes de sincronizar) é descartado da fila como qualquer erro de negócio.

---

## 3. Entrevistadores — tela `entrevistadores`

Reúne funções de campo + a subdivisão **🛟 Suporte**. (A antiga "Retaguarda" foi movida para o
**Auxiliar de Programação**, §4.)

### 3.1 Captação de clientes — `// MÓDULO CAPTAÇÃO` (~L2266) · tela `captacao`
- Questionário schema-driven no array **`CAP_Q`** (`{s:'seção'}` ou `{c:código,l:rótulo,t:tipo,if:cond}`;
  tipos `txt`/`num`/`sn`/`date`/`time`/`sel:Op1|Op2`). Respostas viram jsonb **keyed pelo `c`** via
  `capCollect`. Salva via `app_captacao_registrar` (fila, pasta `captacao`; fotos
  termo/fachada/doc/comprovante). **Obrigatórios** (em `capValidar`): GPS + `_80` (nome) + `906` (CPF/CNPJ).
- **Reformulado (mais enxuto):** removidos hidrômetro (numeração/capacidade/ano/marca/sequencial/dígitos/
  lacrado/leitura/lacres), imóvel localizado, imóvel esq/dir, localização do padrão, situação/classificação
  de água e esgoto (e seus motivos condicionais), ligação tamponada, esgota na rede/PL/coletivo. Categoria
  virou **dois selects** `CAT_AGUA`/`CAT_ESG` (Res|Pub|Ind|Com); Ramo de atividade consolidado num só (`569`);
  "Há suspeita de irregularidades?" (`998`) substituído por `CONX_AGUA` (Cliente conectado água?) e
  `CONX_ESG` (Cliente conectado esgoto?). Economias (`115`–`122`) mantidas.
- **Tabela base:** `"12 - retaguarda".captacao_cliente` (schema *app-only*, contém PII: CPF, fotos de
  documento — **nunca** exposto a GIS; movido de `"8 - coleta_campo"` na reorg de 2026-09).
- ⚠️ **`vw_captacao`** (view achatada p/ BI, agora em `"12 - retaguarda"`) extrai códigos
  específicos do jsonb → **ajustar a view faz parte de qualquer mudança no `CAP_Q`** (senão os códigos
  removidos ficam como colunas mortas e os novos não aparecem). Recriada na migração
  `vw_captacao_ajuste_perguntas` (`569` → `ramo_atividade`; `+categoria_agua/_esgoto` de `CAT_AGUA`/`CAT_ESG`;
  `+cliente_conectado_agua/_esgoto` de `CONX_AGUA`/`CONX_ESG`). Como remove/renomeia colunas, é
  **DROP+CREATE**. Não conceder a `gis_*` (schema 12 não tem `USAGE` pra GIS).

### 3.2 Solicitação de serviços (campo) — `// ABERTURA DE SERVIÇOS` (~L1394) · tela `abertura_servicos`
- Entrevistador pede abertura de OS (tipo, matrícula, HD, foto do HD, GPS). Tipos (`#as_tipo`): 106000,
  1480000, 1490000, 1177900 (117 79 00 — Substituição de Hidrômetro, incluído em 2026-10), FAT0900, 3020000;
  o rótulo gravado em `tipo_label` vem do `case` dentro da RPC (código novo → atualizar o `case` também; o do 1177900 está em `docs/migracao_abertura_servico_1177900.sql`). RPC
  `app_abertura_servico_registrar` (fila, pasta `abertura`). "Minhas solicitações":
  `app_abertura_servico_minhas`. Tabela `"12 - retaguarda".abertura_servico` (movida de
  `"8 - coleta_campo"` na reorg de 2026-09; *app-only*, não exposta a GIS).
- **Consórcio (2026-10-27):** a RPC grava `consorcio` = ZA do `limite_za` que contém o ponto → `p_consorcio` →
  `perfil.consorcio` (`docs/migracao_abertura_servico_consorcio.sql`). Antes vinha só do `localStorage` (§0.11) e
  7/7 estavam sem consórcio — backfill feito (backup `"12 - retaguarda"._bkp_abertura_consorcio_20261027`). O perfil
  **não** serve de fonte principal: entrevistadores atendem as duas ZAs (4/7 divergiam); o ponto bateu com o
  consórcio da matrícula em `"3 - comercial".ligacoes` em 7/7.

### 3.3 Roteiro de leitura — ⛔ **tela removida do app em 2026-11-09 (sw v338)**
> A tela `roteiro` (card no Auxiliar › Serviços comerciais) e todo o código `rl*` saíram do `index.html` a pedido do usuário.
> **O banco ficou como estava:** as RPCs `app_roteiro_*` (agora sem uso no app) e as views `vw_roteiro_leitura`/`_linha`
> (usadas no QGIS) não foram apagadas. Abaixo, o registro de como a tela era.

- Mapa por **percurso/trecho** sobre `"8 - coleta_campo".vw_roteiro_leitura` (pontos, 133k) e
  `vw_roteiro_leitura_linha` (linhas). Carrega **1 percurso por vez** (nunca os 133k).
- **RPCs:** `app_roteiro_percursos()` (585, p/ dropdown), `app_roteiro_pontos(p_percurso,p_trecho)`
  (GeoJSON 4326, com `tipo`/`marco`/`trecho`), `app_roteiro_linhas(p_percurso,p_trecho)` (sem
  `matriculas_csv`), `app_roteiro_matricula(p_matricula)` (percurso+coord p/ zoom).
- Pontos por `tipo`: início/fim do percurso (bolinha grande), início/fim de trecho (média), meio
  (pequena). Filtros: percurso, trecho (com contagem de pontos), matrícula. **Export TXT** das
  matrículas filtradas — **só `pode_aprovar`** (`rlExportarTxt`).
- **Estado:** `rlMap, rlPercursos, rlPerc, rlTrecho, rlData, rlOn, rlDestaque`.

### 3.4 Registro de ocorrência — `// REGISTRO DE OCORRÊNCIA (Entrevistadores)` · telas `ent_ocorrencia` / `ent_oc_gestao`
- **Registro (qualquer entrevistador):** matrícula do imóvel (digitada) + **uma** ocorrência:
  `cliente_nao_informado` (1) Cliente não informado · `resistencia` (2) Resistência do cliente em passar
  informações · `ligou_copasa` (3) Cliente ligou para a COPASA? → **Sim/Não**; se **Sim**, "O que a COPASA
  orientou?" é obrigatório · `policia` (4) Polícia acionada. + **Detalhamento** (texto livre, opcional).
  GPS é gravado **se houver**, mas **não bloqueia** o envio (diferente da Solicitação de serviços).
  Sem foto. Vai pela fila offline (`enviarOuEnfileirar`, sem `pasta`). O entrevistador **não** vê lista.
- **Gestão (`ent_oc_gestao`, só `pode_aprovar`):** botão no bloco **📋 Gestores** da tela
  Entrevistadores (`#entOcGest`, liberado em `entInit()`); filtro De/Até (padrão: mês corrente) +
  consórcio (client-side) + **⬇ Excel** (`exportarXlsx`).
- **RPCs:** `app_entrevista_ocorrencia_registrar(p_id,p_matricula,p_tipo,p_ligou_copasa,p_orientacao_copasa,
  p_detalhamento,p_lat,p_lon,p_precisao,p_consorcio,p_dispositivo)` (valida tipo e a regra do item 3) e
  `app_entrevista_ocorrencia_listar(p_de,p_ate)` (datas inclusivas no fuso de SP; devolve `[]` se não for
  aprovador/admin).
- **Tabela:** `"12 - retaguarda".entrevista_ocorrencia` (*app-only*: matrícula + relato do cliente;
  RLS ligada sem policy, acesso só via RPC). `check` garante que `ligou_copasa`/`orientacao_copasa` só
  existem no tipo 3. Migração: `docs/migracao_entrevista_ocorrencia.sql`.
- **Estado:** `eoLigou` (null/true/false), `egUltimo` (última lista carregada, base do export).

---

## 4. Auxiliar de Programação — tela `auxiliar_programacao`

- **Onde:** Home › 🧰 Suporte. **Gate:** só `pode_aprovar`/admin — botão `#homeAuxProg` nasce
  `hidden`, revelado por `homeGate()` (em `irPara('home')` **e** quando `app_me` resolve).
- Hub com dois botões (retaguarda):
- **📅 Planejamento** (2026-11-18, sw v431; 2026-11-19, sw v438): última categoria do hub. Tem um botão **📊 BI**
  (tela `gi`) com todos os BIs do app (Gestão de Suprimentos, Frotas, Pessoas; Financeira "Em breve"). **Quem acessa o
  Auxiliar vê todos os BIs** (`sup_bi_pode`/`frota_bi_pode`/`pes_bi_pode` aceitam `aux_acesso`); os acessos próprios de cada
  BI continuam valendo para **carregar** arquivos. A distribuição definitiva (o que fica onde) ainda vai ser revista.
  **Carga separada (2026-11-19, sw v439):** como a Carga SIGOS, as cargas saíram de dentro dos BIs e ganharam o card
  **📥 Carga dos BIs** (tela `bi_carga`, `bcInit`) no mesmo Planejamento → Suprimentos (SIENGE) `sup_carga` · Frotas
  `frota_carga` · Pessoas `pessoas_carga` (voltar → `bi_carga`). O card e cada sub-card só aparecem para quem tem o
  `*_carga_acesso` daquele BI (`biCargaAcessos()`); as telas de BI ficam só de leitura (sem botão de carga).

### 4.1 Criação de matrículas — `// CRIAÇÃO DE MATRÍCULAS` (~L1504) · tela `matriculas`
- Fila de captações aguardando matrícula. RPCs `app_captacao_fila(p_filtro)` (pendente/criada/todas)
  e `app_captacao_matricula(p_id,p_matricula)`. Back → `auxiliar_programacao`.
- **Exibe TODOS os campos da captação:** `app_captacao_fila` devolve o `respostas` (jsonb) e o card
  renderiza tudo via `mtDetalhe(resp)`, que **percorre o `CAP_Q`** (rótulos + seções) — então segue o
  formulário automaticamente (mudou o `CAP_Q` → o card acompanha, sem lista hardcoded). Não referencie
  campos por código fixo aqui; itere o `CAP_Q`. (A RPC deixou de devolver `imovel_esquerda/direita`.)

### 4.2 Abertura de serviços — `// PROGRAMAÇÃO DE SERVIÇOS` (~L1439) · tela `programacao_servicos`
- Retaguarda lança o **nº da OS criada na COPASA**. **Duas seções**, mesmos filtros
  (pendente=sem OS / criada=com OS / todas):
  1. **Solicitações de serviço** (`#pgLista`): `app_abertura_fila(p_filtro)` +
     `app_abertura_os(p_id,p_os)` → tabela `abertura_servico`.
  2. **Ocorrências — pesquisa de vazamentos** (`#pgOcLista`): `app_ocorrencia_fila(p_filtro)` +
     `app_ocorrencia_os(p_id,p_os)` → tabela `ocorrencia`.
- Ambas gated a `aprovador/admin` **no backend** (a RPC retorna `[]` p/ quem não é).
- **Estado:** `pgFiltro`. Funções: `pgInit` (carrega as duas listas), `pgCarregar`/`pgSalvarOs`,
  `pgCarregarOc`/`pgSalvarOcOs`.
- **Ocorrências: referência geográfica + Lista/Mapa (2026-09-15).** O card de ocorrência mostra, além
  do link `📍 Mapa`: o **par de coordenadas** (`lat,lon` já vinham na RPC, só passaram a ser exibidos,
  selecionáveis) e um **endereço/nº** best-effort via **reverse-geocode Nominatim/OSM** — client-side,
  `revGeo(lat,lon)` (cache em `_revGeoCache`, serializado + delay 1,1 s pra respeitar o rate-limit do
  Nominatim; preenche o `<span class="pgOcEnd">` de forma assíncrona via `pgOcFillEnderecos`). Sem CSP
  e o SW não intercepta cross-origin, então a chamada vai direto à rede; se falhar, o card mostra
  "endereço indisponível" e segue. O card é gerado por `pgOcCard(s,popup)` — **reusado** na lista e no
  popup do mapa. **Toggle 📋 Lista / 🗺️ Mapa** (`#pgOcTabs`, estado `pgOcMode`, `pgOcRenderTabs`/
  `pgOcAplicarView`): o mapa (`#pgOcMapa`, `pgOcCarregarMapa`, `mapAddCamadaBase` + `layerGroup`)
  plota um `circleMarker` por ocorrência (vermelho=sem OS, verde=com OS) sobre **os mesmos dados
  filtrados** (`pgOcData`, recarregado a cada troca de filtro pendente/criada/todas); clicar no ponto
  abre um **popup com o mesmo card** (inclui input+Salvar da OS, fiado no `popupopen`). Salvar fecha o
  popup e recarrega. `pgInit` chama `pgOcRenderTabs`.
- **Ocorrências: filtros + card compacto + deep-link (2026-10-27).** Três selects lado a lado acima do Lista/Mapa
  (no celular o consórcio desce): **tipo** (`#pgOcFTipo` — "Todos os vazamentos"/`@vaz`, "Todas as fraudes"/`@fraude`
  ou o tipo exato, com **contagem** em cada opção; tipo antigo fora da lista, ex. `Outro`, aparece se houver),
  **local** (`#pgOcFLocal`, sw v278 — o **combinado tipo × local** dá o porte da equipe, ex. vazamento não visível na
  rede; contagens de cada dropdown respeitam os outros dois filtros) e **consórcio** (`#pgOcFCons`). Filtro **no cliente** sobre `pgOcData` (`pgOcFiltrado`), vale p/ lista e mapa; estado
  `pgOcFTipo`/`pgOcFCons` sobrevive ao Salvar OS e à troca de aba. `pgCarregarOc` só busca; quem desenha é
  `pgOcRender`. **Card (`.occ`, CSS global):** grid de 2 colunas — esquerda: tipo (⚠️ vazamento / 🚩 fraude) +
  tags local/consórcio, endereço, 👤 nome (`usuario_nome`, do perfil) · 📌 coordenada, 💬 obs; direita (sob a data):
  📷 Foto/📍 Mapa, ✓ OS e o campo de OS. ≤600px e no popup (`.occ.pop`) a coluna da direita desce. Não usar
  `.sub` dentro do card (margem inferior de 16px — era o que deixava o card alto). **Deep-link:**
  `pgOcAbrir(id,temOs)` (chamado pelo popup do Acompanhamento, §4.3.8) abre em modo pesquisa, na aba certa
  (pendente/OS criada), limpa os filtros, rola até o card (`data-occ`) e o destaca (`.occ.foco`); o "‹ voltar"
  segue `pgBackTo` (volta ao Acompanhamento nesse caso). `app_ocorrencia_fila` passou a devolver `usuario_nome`.
- **Ocorrências: ciclo da OS × SIGOS (2026-11-11, sw v365, só front).** No modo pesquisa as abas Pendentes/OS
  criada/Todas (`#pgFiltros`, `pgFiltro`) **somem**. No lugar delas entra `#pgOcCiclo`, com as abas do ciclo
  (`OC_ETAPAS`, estado `pgOcEtapa`, padrão `criar`):
  - **📝 Pendente de criação** = sem OS;
  - **⏳ OS em aberto** = OS lançada que ainda não aparece no SIGOS, ou com nº fora do padrão, ou na carteira;
  - **🏁 OS encerrada** = executada ou encerrada sem execução;
  - **Todas**.

  Cada aba mostra sua contagem, e a contagem respeita tipo/local/consórcio. Dentro das abas de OS aparecem os chips
  **"Situação no SIGOS"** (`pgOcSig`):
  - 🔎 Não aparece no SIGOS;
  - ❌ Nº fora do padrão;
  - um chip por **status da carteira** (`st:<status>`: Não programada, Programada, Fora atendimento, Agendamento
    vencido…);
  - ✅ Executada;
  - ⛔ Encerrada sem execução.

  A situação vem do mesmo selo do Vínculo SIGOS (§21.2, `sgxGet` → `app_sigos_os_status`), num lote único.
  `pgCarregarOc` passou a buscar sempre `p_filtro='todas'` e grava a situação em `o._sg`. Tudo é filtrado no
  navegador (`ocSit`/`ocEtapa`/`ocSigKey`, dentro de `pgOcFiltrado`).

  O card (`pgOcCicloHtml`) mostra:
  - o trilho **Registro › OS criada › No SIGOS › Encerrada**, com o passo atual em âmbar;
  - sem OS: há quantos dias a ocorrência espera a OS;
  - com OS: o selo, o nº e quando/por quem foi lançada, o serviço do SIGOS e a data de abertura;
  - OS encerrada: data, status e resultado, e o **ciclo em dias** (registro → encerramento);
  - OS em aberto: há quantos dias está aberta.

  O mapa pinta por etapa: vermelho = sem OS, âmbar = em aberto, verde = executada, cinza = encerrada sem
  execução. `pgOcAbrir(id,temOs)` abre em "Pendente de criação" quando a ocorrência não tem OS e em "Todas" quando
  tem; `pgOcAbrirFiltro` abre em "Todas". O banco não mudou. ⚠️ A classificação segue o `vw_os_situacao`, então
  OS **CANCELADA(CA)** ainda na carteira conta como "em aberto".

### 4.3 Programação de pesquisa de vazamento — `// MÓDULO PROGRAMAÇÃO DE PESQUISA` (~L2438) · tela `programacao_pesquisa` (dentro de Auxiliar de Programação)

Time interno (aprovador/admin) desenha polígonos de seleção no mapa (estilo QGIS/leaflet-draw) sobre
a rede cadastral e vincula os trechos selecionados a um colaborador de campo. O geofonista vê "sua"
programação na tela **Pesquisa** e ela some conforme ele registra trechos reais; **Produtividade**
cruza cadastro-programado × cadastro-executado × reporte de campo. Rollback point completo (nuke total,
inclui apagar dados reais — não usar como "desfazer última mudança") em
`docs/rollback_fase_a_programacao_pesquisa.sql`; rollback incremental só da Fase E (segmentação, abaixo)
em `docs/rollback_fase_e_segmentacao_pp.sql`.

#### 4.3.1 Segmentação de rede (Fase E, 2026-09-11) — a unidade de trabalho NÃO é a rede cadastral

O cadastro (`"2 - infra_agua".rede`) tem trechos digitalizados de qualquer tamanho — do típico ramal de
poucos metros a **linhas de até 4 km** (17.350 redes; 8.812 com mais de 40 m; mediana das longas ~289 m).
Cruzar "% do trecho coberto pelo trace GPS" contra uma rede de 400 m é ruim pra dois lados: o geofonista
pode ter andado metade da rua e o sistema mostra **tudo pendente** (a agregação não passa do corte), e um
trace real (curva de rua, deslocamento de calçada) tem mais chance de sair do buffer de tolerância ao
longo de um trecho longo.

**Fix:** toda rede é recortada em pedaços de até `pp_config.seg_max_len_m` (padrão **40 m**) — a
Programação de Pesquisa passou a rodar inteiramente sobre esses pedaços, não mais sobre `rede` direto.
"Andei a rua toda" agora fecha pedaço por pedaço conforme o trace avança, em vez de precisar cobrir 50–60%
de uma linha de centenas de metros de uma vez.

- **Tabela `"8 - coleta_campo".rede_pp_segmento`** — `id` (PK), `rede_id` (FK `rede`, **on delete
  cascade**), `seq` (ordem dentro da rede, 0-based), `geom` (`LineString`, pedaço de `rede.geom`),
  `comprimento_m` (generated, `st_length(geom)`), `no_agua_ini`/`no_agua_fim` — só preenchidos no
  **primeiro**/**último** pedaço de cada rede (as pontas reais da rede na topologia; pedaços internos não
  têm nó real). **~46.260 linhas** (backfill de toda `rede`, não só o que está programado hoje).
- **Tabela `"8 - coleta_campo".rede_pp_segmento_fonte`** — 1 linha por `rede_id` já segmentada:
  `geom_hash` (`md5(st_asewkb(rede.geom))` no momento do corte) + `n_segmentos` + `atualizado_em`. É o
  controle de mudança (ver 4.3.2).
- **Ambas as tabelas** têm RLS habilitada **sem policies** (mesmo padrão de `programacao_pesquisa`/
  `pp_config`) — só acessíveis via função `SECURITY DEFINER` (dono); **não são expostas** a
  `gis_visualizacao`/`gis_editor` nem à vitrine GIS (são artefato interno de matching, não cadastro
  curado — a geometria "de verdade" já está em `rede`/`vitrine_gis`).
- **`pp_config.seg_max_len_m`** (default 40) — muda o tamanho do corte; mudar exige rodar
  `"8 - coleta_campo".pp_segmentar_todas(p_forcar:=true)` pra recortar tudo de novo (ver 4.3.2).

#### 4.3.2 Resiliente a reimportação da base de rede — "mantido e rearranjado"

Requisito explícito: se a base de `rede` for trocada (reimport do cadastro COPASA), o trabalho de
recorte **deve se manter** para redes que não mudaram e **se rearranjar sozinho** para as que mudaram —
sem intervenção manual.

- **`"8 - coleta_campo".pp_segmentar_um(p_rede_id, p_forcar default false)`** — a função central,
  **idempotente por hash de geometria**: compara `md5(st_asewkb(rede.geom))` contra o que está gravado em
  `rede_pp_segmento_fonte`; se bate (e `p_forcar=false`), **não faz nada** — preserva os pedaços, suas
  atribuições (`programacao_pesquisa`) e progresso (`coberto_m`/`status`) intactos. Se mudou (ou a rede é
  nova), **apaga** os pedaços antigos daquela rede (o `on delete cascade` de `programacao_pesquisa
  .segmento_id → rede_pp_segmento.id` **derruba junto** qualquer atribuição/progresso amarrado aos
  pedaços antigos — a programação daquela rede específica precisa ser refeita) e recorta de novo com
  `st_linesubstring` em frações iguais (`st_dump`/`st_geometryn` primeiro, pro caso — hoje inexistente —
  de `rede.geom` ter mais de uma parte).
- **Trigger `trg_rede_pp_segmentar`** (`AFTER INSERT OR UPDATE OF geom ON "2 - infra_agua".rede FOR EACH
  ROW`) chama `pp_segmentar_um(new.id)` automaticamente — reimportação (bulk insert/update) ou edição
  manual pelo `gis_editor` disparam o recorte sozinhas, linha a linha, sem esperar um job.
  **`DELETE` não precisa de trigger:** o `on delete cascade` de `rede_pp_segmento.rede_id → rede.id`
  já limpa os pedaços (e cascade novamente sobre `programacao_pesquisa`) quando uma rede é removida.
- **`"8 - coleta_campo".pp_segmentar_todas(p_forcar default false)`** — varre `rede` inteira chamando
  `pp_segmentar_um` pra cada uma; usado no backfill inicial e pra re-sync manual/forçado (ex.: mudou
  `seg_max_len_m`). Testado: mudar a geometria de 1 rede troca só os `id`s dela (novos, sequenciais) e
  não toca em nenhuma outra; deletar uma rede limpa `rede_pp_segmento`+`_fonte` dela via cascade,
  isolado.
- Nenhuma dessas 3 funções está em `public` (não são RPC do PostgREST) — só chamadas via trigger ou
  manutenção direta (MCP/psql). Se algum dia precisar de um botão de "ressincronizar" no app, criar um
  wrapper `public.app_pp_*` fino com gate de admin, igual `app_pp_recruzar` faz pro cruzamento.

#### 4.3.3 Programador — tela `programacao_pesquisa`

- Mapa leaflet-draw (polígono/retângulo) sobre `rede_pp_segmento` (via `app_rede_bbox`, candidatos por
  bbox, **até 10.000** features — subiu de 4.000 porque a mesma área agora tem ~2,7× mais feições curtas
  em vez de menos feições longas) ou seleção livre por polígono (`app_pp_rede_no_poligono`, **até 8.000**,
  idem). Camada de seleção dedicada (`ppSelLayer`) sempre visível por cima, independente de filtro de
  colaborador/data — ver "cuidado" abaixo.
- **Bug corrigido (2026-09-11, mesmo dia da Fase E):** o `limit` de ambas as RPCs vinha **depois** de um
  `jsonb_agg(...)` sem `group by` — nesse formato o SELECT já colapsa pra 1 linha (o agregado), então
  `limit N` só limitava o nº de linhas de *saída* (sempre 1), **não** a quantidade de feições dentro do
  array. Passou despercebido antes da Fase E porque uma área típica tinha poucas centenas/milhares de
  redes inteiras; com a segmentação (~2,7× mais feições pela mesma área), um zoom "de bairro" chegou a
  devolver **12.622 feições numa chamada só** — o mapa do programador travava/não carregava. Fix: `limit`
  movido pra dentro de uma subconsulta, **antes** do agregado (testado: mesma área agora retorna
  exatamente 10.000, não mais ilimitado).
- Vincula (`app_pp_atribuir(p_rede_ids bigint[], p_colaborador, p_sobrescrever)`) / desvincula
  (`app_pp_desatribuir(p_rede_ids bigint[])`) — **`p_rede_ids` continua com esse nome** (zero mudança no
  frontend), mas **os valores agora são `rede_pp_segmento.id`**, não mais `rede.id`. Desvincular
  **deleta** a linha. Reprogramar (`sobrescrever=true`, o que o frontend sempre manda) **apaga+recria**
  a linha (id novo, `programado_em=agora`) — **sem trava, mesmo se já `executado`**: reprogramar/
  re-pesquisar o mesmo trecho é comum e tem que continuar livre (o TR exige **5 passadas** de toda a
  rede ao longo do contrato). Isso é **seguro** porque `programacao_pesquisa` é só a **atribuição atual
  (a passada corrente)** — o fato permanente "isso foi pesquisado em tal data, na Nª passada" mora no
  histórico, ver **4.3.6**. **Por que apaga+recria e não `UPDATE` no lugar (Fase 1, 2026-09-14):** cada
  passada precisa de um `programacao_pesquisa.id` **novo**, senão o dedup do histórico (que é por
  `programacao_id`, 4.3.6) **bloquearia** o lançamento da 2ª passada. Apagar a linha antiga não perde
  nada — a passada concluída já está salva em `pp_execucao` (o `on delete set null` do backlink só
  desliga o vínculo). (Uma trava de imutabilidade foi tentada e revertida antes disso — bloqueava
  reprogramar trecho já executado, o que quebrava a re-pesquisa legítima.)
- Lista de colaboradores clicável (`app_pp_colaboradores`, inclui o próprio usuário logado) filtra o mapa
  pra "só a programação dele" (`app_pp_por_colaborador`). Botão "✕ Limpar seleção", filtro "não pesquisado
  desde X" (`p_nao_pesquisado_desde` em `app_rede_bbox`).
- **Legenda-filtro por nº de passadas (2026-09-14, substituiu status por cor):** a rede é colorida por
  **quantas vezes cada trecho já foi pesquisado** — `Programado` (roxo, atribuído pendente, é overlay pra
  não reatribuir) + `0×` (**vermelho** `#dc2626`) / `1×` / `2×` / `3×` / `4×` / `5+×` (escala teal, =
  `pp_execucao` count). **As 3 RPCs que alimentam o mapa** expõem `n_passada` por segmento: `app_rede_bbox`
  (toda a rede), `app_pp_rede_no_poligono` (seleção por polígono) e **`app_pp_por_colaborador`** (modo
  geofonista — **fix 2026-09-15: faltava o `n_passada` aqui, então o executado do colaborador aparecia
  `0×` vermelho em vez de `1×` teal**). Categoria de cor: `ppCat(p)` = `'programado'` se
  `pp_status='pendente'`, senão `'p'+min(n_passada,5)`. (As antigas "livre / sem pesquisa recente /
  pesquisado" saíram.)
- **Filtro isola por categoria (2026-09-15):** a legenda-filtro (`ppFiltro`, Set) passou de *toggle*
  (cada faixa liga/desliga, default tudo ligado) pra **isolar** — igual ao mapa do Acompanhamento:
  clicar `0×` mostra **só** `0×` (esconde o resto); clicar mais faixas soma; nada selecionado = mostra
  tudo. Antes o clique só *desligava* a faixa, o que confundia ("cliquei em 0× e o 1× não sumiu").
- **Cuidado de performance (fix 2026-09-15 — `statement_timeout=8s` do papel `authenticated` estourava
  em cache frio):** `app_rede_bbox` agora **enriquece só depois do LIMIT** — um CTE `cand` faz só o bbox
  + `limit 10000` (barato, índice GiST), e as subconsultas caras (`ultima_pesquisa` espacial, `n_passada`,
  `programado_para`, `pp_status`) rodam só nesses ≤10000, não mais pra *todos* os segmentos do bbox antes
  de limitar (num zoom largo/cold podiam ser ~46k subconsultas espaciais). O `p_nao_pesquisado_desde`
  passou a filtrar **depois** do enrich (mudança de semântica só no caso raro de >10000 no viewport).
  E o `progresso_passadas` do `app_pp_acompanhamento` usa `comprimento_m` (coluna, 100% populada) em vez
  de `st_length(geom)`, pra não desserializar 46k geometrias no cold. Warm ~1s; a mudança é pro cold.
- **Resumo** (`app_pp_resumo`) — km programado/executado/% por colaborador (agrega em subquery — `jsonb_agg`
  direto sobre `count(*)` aninhado dá erro de agregado aninhado).
- **Cuidado (histórico, ainda vale):** nunca re-renderize a camada de seleção a partir de uma camada
  base filtrada (por colaborador/data) — se os trechos recém-selecionados não estiverem nessa camada
  filtrada, a seleção "some" visualmente. A seleção vive em `ppSelFeat`/`ppSelLayer`, desenhada direto,
  nunca via re-fetch.

#### 4.3.4 Cruzamento previsto × realizado — `pp_cruzar_trecho()` (trigger) + `pp_recompute()`

- **Trigger `trg_pp_cruzar`** em `INSERT` de `"8 - coleta_campo".pesquisa_trecho` → `pp_cruzar_trecho()`
  acha os `segmento_id` de `rede_pp_segmento` a até `tol_m + 60` do trecho novo e chama
  `pp_recompute(v_ids)` só pra eles (não recalcula a tabela inteira a cada trecho registrado).
- **`pp_recompute(p_segmento_ids bigint[] default null)`** (null = recalcula tudo — usado por
  `app_pp_recruzar` ao mudar config, e pelo backfill/migração da Fase E):
  1. Zera `coberto_m`/`status='pendente'` dos segmentos alvo.
  2. Pra cada `(segmento, trecho)` a até `tol_m` um do outro **e com o trecho posterior à programação
     do segmento** (`t.inicio_ts >= programado_em at time zone 'America/Sao_Paulo'` — **filtro da Fase 1,
     2026-09-14**; ver "Por que o filtro de tempo" abaixo): `st_dump(st_linemerge(st_intersection(
     st_buffer(trecho, tol_m), segmento.geom)))` — dumpa em pedacinhos, filtra só os **paralelos**
     (diferença de azimute entre o pedacinho e o trecho ≤ `max_ang_deg`, módulo π via
     `a - pi()*floor(a/pi())` — `mod()` não aceita `double precision`), soma o comprimento
     (`st_union` pra não contar sobreposição de 2+ trechos) → `coberto_m`.
  3. Flip pra `executado`: `coberto_m/comprimento_m >= cov_pct` (padrão **0,5**) — ou **`min_len_m`**
     (padrão 12 m: pedaço **menor** que isso precisa **0,90** de cobertura direta, não `cov_pct`, porque
     em comprimentos bem curtos qualquer imprecisão de buffer derruba a razão).
  4. **Herança por vizinho topológico** (só entre pedaços **na ponta real** de redes diferentes,
     via `no_agua_ini`/`no_agua_fim` — pedaços internos não têm nó real, então não entram aqui): coto
     `< min_len_m` sem cobertura direta, mas com vizinho já `executado` compartilhando nó, também vira
     `executado`. Loop de até 5 passadas (propagação em cadeia).
- **Calibração** (Fase D, 2026-09-10, e ajuste de Fase E após dados reais 2026-09-11): comparar o *trecho
  inteiro* (start→end) contra o *segmento inteiro* falha em segmento comprido/curvo — por isso o dump é
  por **sub-parte** da interseção, não do segmento cru. `app_pp_recruzar(p_tol_m, p_cov_pct,
  p_max_ang_deg, p_min_len_m)` (admin, atualiza `pp_config` + chama `pp_recompute(null)`) é a única forma
  suportada de retunar — **não edite `pp_config` direto por fora dela** fora de manutenção excepcional
  (o `NULL` de cada parâmetro preserva o valor atual). **Valores vigentes (2026-09-11, com dados reais de
  campo; `tol_m` subiu de 12→15 no mesmo dia após revisão visual na Produtividade — pedaço pendente
  correndo paralelo a um executado, mesma rua):** `tol_m=15, cov_pct=0.5, max_ang_deg=35, min_len_m=12,
  seg_max_len_m=40`. Diagnóstico que levou
  a esses valores: pedaços "da mesma rua" que ficavam abaixo do corte por pouco (`ratio` 0,30–0,58 com
  `tol_m=8/cov_pct=0,6`) sobem de forma saudável até uns 12–15 m de tolerância; pedaços de rua/ramal
  **diferente** continuam em `ratio` ≈0 mesmo em `tol_m=20` (o filtro de azimute segura) — não tem
  "vazamento" pra rua errada ao afrouxar dentro dessa faixa. Pedaços muito compridos que só foram
  parcialmente andados **plateauam abaixo do corte mesmo em tolerância larga** — isso é o sistema
  reportando a verdade (ainda falta andar), não um bug; a segmentação (4.3.1) já reduz bastante esse
  efeito ao encurtar o denominador da razão.
- **Tabela `pp_config`** (1 linha, `id=1`): `tol_m`, `cov_pct`, `max_ang_deg`, `min_len_m`,
  `seg_max_len_m`, `atualizado_em`. **RLS habilitada sem policies** (corrigido em 2026-09-11 — estava
  com RLS **desligada**, exposta a leitura/escrita direta por `anon`/`authenticated`; nenhum client-side
  do app lê essa tabela direto, só via `app_pp_recruzar`/`pp_recompute`, então a trava não quebra nada).

#### 4.3.5 Tela Pesquisa (geofonista) e Produtividade (análise)

> **v665 (2026-12-28): o traçado manual (`pq*`: iniciar/finalizar/confirmar trecho reto) foi removido do app.** A tela `pesquisa`
> é agora a do rastreador (`prt*`, §4.3.10), com a mesma camada roxa e a mesma trava "sem programação ativa", e é por ela que se
> abre a Minha produtividade (`#prtProd`). O que este item e a Fase 5 (§4.3.7) dizem sobre `pqInit`/`pqCarregarProg`/`pqIniciar` é
> histórico. Os trechos já gravados não mudaram, e `app_pesquisa_trecho_registrar` **continua no banco**: é por ela que sobem os
> trechos ainda parados na fila offline dos aparelhos. Restaram no front só os helpers `pqNavegar`/`pqHav`/`pqFmtDur`.

- **Pesquisa** (`pqInit`/`pqCarregarProg`) — camada roxa da programação do próprio usuário
  (`app_pp_minhas`, enquadra o mapa nela na 1ª carga); popup "🧭 Navegar até aqui" (Google Maps); botão
  📍 recentraliza na posição GPS. **Sumiço instantâneo do executado (Fase 2, 2026-09-14):** ao confirmar
  um trecho **online**, o `pqCarregarProg` é re-disparado **quando o envio resolve** (encadeado no
  `.then` do `enviarOuEnfileirar`), não mais num `setTimeout` chutado — o cruzamento roda **síncrono**
  dentro do `INSERT` do trecho (`trg_pp_cruzar`→`pp_recompute`), então ao voltar o await o segmento já
  está `executado` e some da camada roxa na hora. **Offline:** fica pra `sincronizar()`, que também
  re-carrega a camada roxa se a tela Pesquisa estiver aberta quando a fila sobe.
- **Minha produtividade (geofonista) — simplificada na Fase 3 (2026-09-14):** era uma tela de análise
  (dropdown "Todos os coletores", cards de km andado/velocidade/vaz-km, toggle "Cruzar com a
  programação" com 4 camadas). Virou **consulta pessoal** do geofonista: **sempre o usuário logado**
  (`auth.uid()`, sem dropdown), 3 camadas fixas — 🟣 **pendente** da programação dele (ATEMPORAL — é a
  lista de tarefas, o filtro de data **não** a afeta) · 🟢 **pesquisado** no período · 🔴 **reporte de
  campo** no período — e 3 cards (km pendente · km de rede pesquisado · km andado). A análise profunda
  (dois km, vaz/km por km de rede, cruzamento, histórico entre passadas, comparação entre coletores)
  migrou pro **Acompanhamento** do time interno (Fase 4, ver 4.3.7).
  - **RPC nova `app_pesquisa_minha(p_data_ini, p_data_fim)`** (`SECURITY DEFINER`, baseada em
    `auth.uid()` — nada de nome/uuid vindo do cliente). Chaves `pendente`/`executado`/`reporte`, cada uma
    FeatureCollection + `n` + `km`. `pendente` vem de `programacao_pesquisa` (status pendente, sem filtro
    de data); `executado` de `pp_execucao` (filtrado por `executado_em`); `reporte` de `pesquisa_trecho`.
  - **Pegadinha do casamento traço↔usuário:** `pesquisa_trecho.usuario` grava
    `full_name` do JWT **ou** o e-mail como fallback (visto: gravou e-mail, enquanto `perfil.nome` é o
    nome de exibição). Então o `reporte` casa por **`usuario in (nome, email)`** do próprio `auth.uid()`,
    não só por nome — senão os traços dele não apareceriam.
  - **RPCs `app_pesquisa_produtividade`/`app_pesquisa_filtros` ficaram órfãs** do frontend (a tela não
    as usa mais); deixadas no banco por ora (a Fase 4 terá sua própria RPC de análise).
- **RPCs `app_pp_minhas`/`app_pp_mapa`:** propriedade `segmento_id` no GeoJSON (renomeada de `rede_id`
  na Fase E — nenhum código do frontend lia esse campo por nome, só exibia via popup genérico).
  `app_pp_mapa` (com a camada `historico_execucoes`, 4.3.6) passa a servir a tela de **Acompanhamento**
  (Fase 4), não mais a produtividade do geofonista.

#### 4.3.6 Histórico permanente de execuções — `pp_execucao` (2026-09-14, novo)

**Por quê:** `programacao_pesquisa` é o **ciclo de atribuição atual** de um segmento — livremente
desvinculável/reprogramável (4.3.3), inclusive depois de `executado`. Isso é necessário (pesquisar o
mesmo trecho de novo é legítimo — filtro "não pesquisado desde X"), mas sozinho tem um problema: a
**única** cópia do fato "isso já foi pesquisado, em tal data" vivia ali (`rede_pp_segmento` não tem
coluna de status própria — 4.3.1), então desvincular ou reprogramar um trecho já executado apagava
esse fato **sem deixar rastro** — o "pesquisado (cadastro)" simplesmente sumia. Uma trava de
imutabilidade (bloquear desvincular/reprogramar se `status='executado'`) foi tentada e revertida no
mesmo dia: ela resolvia isso mas também travava o trecho **pra sempre**, impedindo até a re-pesquisa
legítima.

**Solução:** tabela nova **insert-only** (nunca editada/apagada pelo app — mesmo espírito de
`pesquisa_trecho`, o "reporte de campo"), que registra **um lançamento permanente** toda vez que um
segmento vira `executado` de verdade. `programacao_pesquisa` continua podendo ser resetada/apagada à
vontade — o histórico já está salvo em outro lugar.

- **`"8 - coleta_campo".pp_execucao`** — `segmento_id` (FK `rede_pp_segmento`, `ON DELETE SET NULL` —
  não trava nem cai junto se a rede for re-segmentada, 4.3.1), `rede_id` (estável, não muda com
  resegmentação), `geom` (**snapshot** da geometria no momento — não depende do segmento ainda existir),
  `comprimento_m`/`coberto_m`/`colaborador_uuid`/`programado_por`/`programado_em`/`executado_em`/
  `primeiro_trecho_id` (cópia do estado de `programacao_pesquisa` no instante do flip), `origem`
  (`cobertura_direta` | `heranca_vizinho` | `desconhecido`), **`n_passada`** (Fase 1 — a Nª vez que
  **esse segmento** foi pesquisado: `1 + count(*)` de linhas já existentes em `pp_execucao` pro mesmo
  `segmento_id` no instante do insert; meta do TR = 5), **`programacao_id`** (FK
  `programacao_pesquisa.id`, `ON DELETE SET NULL`, **`UNIQUE`** — é a chave de deduplicação, ver
  abaixo). RLS ligada, **sem policy** — mesmo padrão de `programacao_pesquisa`/`pp_config` (só acessível
  via função `SECURITY DEFINER`, dona da tabela bypassa RLS por não ter `FORCE ROW LEVEL SECURITY`).
- **Trigger `trg_pp_log_execucao`** (`AFTER UPDATE OF status ON programacao_pesquisa ... WHEN (NEW.status
  = 'executado' AND OLD.status <> 'executado')` → `pp_log_execucao()`) — loga automaticamente em
  **qualquer** transição pendente→executado, não importa o caminho de escrita (hoje só `pp_recompute`
  escreve `status`, mas o trigger não depende disso).
  - `pp_recompute` marca a **origem** do flip com `perform set_config('pp.origem_flip', '...', true)`
    logo antes de cada um dos dois `UPDATE`s que viram status (cobertura direta / herança de vizinho) —
    o trigger lê `current_setting('pp.origem_flip', true)`. É só sinalização, não muda a lógica de
    cálculo do `pp_recompute` em nada.
  - **Pegadinha achada e corrigida no mesmo dia — dedup é por `programacao_id`, não por
    `segmento_id`/status:** `pp_recompute` **sempre** reseta pra `pendente` e recalcula do zero, mesmo
    quando só está reconfirmando um trecho que já estava `executado` (ex.: qualquer trecho novo
    pesquisado a até `tol_m+60` de um segmento já pronto reprocessa ele via `trg_pp_cruzar`) — cada
    recompute desses geraria uma transição `pendente→executado` **de novo** e o trigger logaria um
    lançamento duplicado a cada recompute de vizinhança, não um por evento real. Fix: `pp_execucao.
  programacao_id` é `UNIQUE`, e o insert do trigger usa `ON CONFLICT (programacao_id) DO NOTHING` — como
  o `id` de uma linha de `programacao_pesquisa` fica estável durante toda a vida daquele ciclo de
  atribuição (só muda quando desvincula+re-atribui = ciclo novo), isso deduplica corretamente:
  **N recomputes do mesmo ciclo → 1 lançamento**; **desvincular + atribuir de novo (ciclo novo, `id`
  novo) → lançamento novo**, mesmo no mesmo `segmento_id`. Testado (rollback E2E): 4 flips seguidos do
  mesmo ciclo → 1 linha em `pp_execucao`; ciclo novo depois → 2ª linha, `id`s distintos.
- **`app_pp_mapa`** ganhou a chave `historico_execucoes` (FeatureCollection + `n`) — mesmos filtros
  `p_colaborador/p_usuario/p_consorcio/p_data_ini/p_data_fim` das outras chaves, junta com `rede`
  (consórcio/`nu_trecho`) e `perfil` (nome). Frontend: 4º `fchip` ("Histórico de execuções", cor
  `#0891b2`, **`prodFilt.H` começa `false`** — as outras 3 camadas começam ligadas, essa é opt-in por
  ser potencialmente densa/sobreposta), renderizado tracejado (`dashArray:'2,6'`) pra não se confundir
  com a camada sólida "pesquisado (cadastro)"; tooltip mostra colaborador/data/comprimento e "herdado do
  vizinho" quando `origem='heranca_vizinho'`.
- **Ainda lendo estado ao vivo:** `app_pp_resumo`/`app_pp_por_colaborador`/`app_pp_minhas`/KPIs de
  `app_pp_mapa` leem o estado **ao vivo** de `programacao_pesquisa` (passada corrente). A tela de
  Acompanhamento (Fase 4, ver 4.3.7) é que vai somar/analisar histórico entre passadas via `pp_execucao`.

#### 4.3.7 Motor de passadas e redesenho do módulo (Fases 1-5 feitas 2026-09-14)

**Contexto:** o TR exige pesquisar **toda a rede 5 vezes** ao longo do contrato. Isso tornou o conceito
de "passada" (Nª pesquisa de cada trecho) de primeira classe, e motivou um redesenho do módulo separado
por **público**: o geofonista (campo) só executa + consulta o simples; o time interno (encarregado)
programa + analisa o profundo.

**Fase 1 — motor de passadas (backend, feito, em produção):**
- **Ordem obrigatória "programa → pesquisa".** `pp_recompute` só conta um trecho de campo se ele for
  **posterior** à programação do segmento (`t.inicio_ts >= programado_em`, 4.3.4). Trecho órfão (sem
  programação) ou anterior à programação **não** vira execução. Isso é o que garante, no banco, o
  princípio "sem programação não há execução" — sem precisar de trava agressiva na inserção do trecho.
- **Cada passada = uma linha nova.** Reprogramar um segmento (`app_pp_atribuir` com `sobrescrever`, 4.3.3)
  **apaga+recria** a linha → `id` novo, `programado_em=agora`. Com isso, um trecho já executado numa
  passada **não reacende sozinho** na passada seguinte (o trecho antigo agora é anterior ao novo
  `programado_em`); a passada N+1 exige **traço novo**. E como o `id` é novo, o dedup do histórico (por
  `programacao_id`, 4.3.6) deixa passar o lançamento da passada nova. `pp_execucao.n_passada` guarda o nº.
- **Testado (rollback E2E):** trecho anterior à programação é ignorado; posterior executa e loga
  `n_passada=1`; reprogramar abre passada 2 (não reaproveita o traço antigo, exige novo); ruído de
  recompute na mesma passada não duplica; `sobrescrever=false` não mexe em atribuição existente.

**Fase 2 — Pesquisa do geofonista (feita):** sumiço instantâneo do executado — ver 4.3.5.
**Fase 3 — "Minha produtividade" do geofonista, simplificada (feita):** ver 4.3.5.
**Fase 4 — tela de Acompanhamento do time interno (feita):** ver **4.3.8** abaixo.
**Fase 5 — trava de UX no campo (feita):** na tela Pesquisa, "▶ Iniciar trajeto" fica **desabilitado**
quando o geofonista não tem programação ativa (`app_pp_minhas` retorna 0), com aviso "sem programação
ativa — a pesquisa só conta dentro da sua programação". Flag `pqTemProg`/`pqAtualizarIniBtn` +
guarda em `pqIniciar`. **Permissivo offline:** só bloqueia quando sabemos (online, `app_pp_minhas` ok)
que não há programação — em erro/offline mantém liberado (pode ter programação, só sem sinal agora), pra
não travar campo sem rede. O banco já garante a regra (Fase 1); isto é a camada de clareza na UX.

#### 4.3.8 Tela Acompanhamento da pesquisa (Fase 4, 2026-09-14) — `pp_acomp` (Auxiliar de Programação)

Dashboard do **time interno** (aprovador/admin — herda o gate do Auxiliar de Programação), ao lado da
tela Programar. Módulo JS `pa*` (`paInit`/`paAtualizar`/…), reaproveita `prodHojeStr`/`prodMesIniStr`.
Cinco blocos: **filtros** (consórcio · colaborador · período) → **KPIs** → **progresso do TR** →
**mapa** → **resumo por colaborador**.
- **Dois km distintos (decisão de produto):** `km_andado` = soma dos `pesquisa_trecho` (o quanto a
  pessoa **andou**, com repetição de rua) · `km_rede_pesquisado` = soma dos segmentos que viraram
  execução no período via `pp_execucao` (o quanto de **rede** foi coberto). O indicador **`vaz/km` usa o
  km de rede**, não o km andado (densidade de vazamento por rede inspecionada). Velocidade média = km
  andado / tempo.
- **Progresso do TR (as 5 passadas):** barra empilhada mostrando quanto da rede já foi pesquisada 0/1/…/
  5+ vezes (cinza → teal escuro). É **cumulativo da rede inteira** (por consórcio) — **não** filtra por
  data/colaborador (o TR é um total, não um recorte de período).
- **Mapa de resultado — passadas + ocorrências + reporte (revisado 2026-09-14):** é uma tela de
  **análise de resultado**, então saiu o "programado" e a "cobertura de programação" (isso é da tela
  Programar, não daqui). O mapa é o **heatmap por nº de passadas** (base, `0×` **vermelho** `#dc2626`
  = nunca pesquisado → `5+×` teal escuro; `PA_PASS_COL`, mudou de cinza pra vermelho em 2026-09-15 porque
  o cinza sumia no mapa; usado também na legenda-filtro da Programação), por viewport via
  `app_pp_passadas_bbox`, recarrega no `moveend` — 46k segmentos, inviável de uma vez) +
  duas camadas **ativáveis** (chips acima do mapa): **Ocorrências** (pontos de vazamento, ligado por
  padrão) e **Reporte de campo** (trajeto real início→fim do colaborador — pedido do usuário pra comparar
  "o que andou" com o nº de passadas, desligado por padrão). O heatmap tem um **filtro-legenda dentro do
  mapa** (canto inf. dir., **exatamente igual ao da tela Programar** — 2026-09-15): clicar num bucket
  `0×`..`5+×` **isola** aquela faixa (multi-seleção; vazio = todas), `paPassSel` (Set). **Só re-renderiza
  o viewport atual filtrado, SEM dar zoom no clique** — o `fitBounds`-no-clique foi removido porque, como
  `0×` é ~99% da rede (a rede quase toda ainda não pesquisada), clicar `0×` dava zoom-out e enchia a tela
  de vermelho, parecendo que não filtrava. **Bug de camada órfã corrigido (2026-09-15):** o mapa
  rastreava o heatmap numa variável (`paHeat`) e removia só ela — mas `moveend` (pan/zoom) dispara vários
  `paCarregarMapa` **concorrentes** sobre `sb.rpc` async, e as chamadas antigas deixavam heatmaps
  **órfãos** (vermelho) no mapa; ao filtrar, só a rastreada saía, os órfãos vermelhos ficavam. Fix: um
  **`layerGroup` único** (`paLayerGrp`) com `clearLayers()` + **guarda de geração** (`paGen` — só a
  chamada mais nova, após o `await`, limpa e desenha). É o mesmo padrão da Programação (que usa
  `ppRedeLayer` layerGroup, por isso nunca teve órfã). **Não** tem mais o toggle de modo nem as camadas
  "pesquisado"/"histórico" — eram redundantes: o heatmap de passadas **é** derivado do histórico
  (`pp_execucao`). ("Pesquisado (cadastro)" era o estado ao-vivo do ciclo atual; "histórico" é o log
  permanente — pra análise só o histórico importa, e ele já vira o heatmap.)
- **KPIs (6, 2026-10-27):** km de rede pesquisado · km andado · vazamentos · **fraudes** · **ocorrências / km de
  rede** (`ocorr_km` = (vazamentos + fraudes) ÷ km de rede — substituiu o vaz/km na tela; a RPC ainda devolve
  `vaz_km`) · velocidade média. **Vazamentos não contam fraude** (§2.3).
- **Popup da ocorrência no mapa (2026-10-27):** clicar no ponto abre tipo, data de envio (`data_hora` = hora em
  que chegou ao servidor), nome de quem enviou, OS (se houver), 📷 foto, 🧭 Navegar (Google Maps) e **"Abrir na
  abertura de serviços ›"** → `pgOcAbrir` (§4.2). `paOcPopup`; é um `L.popup().openOn(paMap)` **avulso**, não
  `bindPopup`: o autoPan do popup dispara `moveend` → `paCarregarMapa` → `clearLayers`, que fecharia um popup
  preso ao marcador. `app_pp_passadas_bbox` devolve `foto`, `local`, `usuario_nome` nas ocorrências.
- **Abaixo do mapa, 2 blocos (2026-10-27, sw v278 — substituíram "Vazamentos por colaborador", "Ocorrências
  reportadas por colaborador" e "Resumo por colaborador", que se repetiam):**
  - **Produtividade por colaborador** (`paResumo`, colunas `PA_RES_COLS`): km andado · km de rede (com barra) ·
    vazamentos · fraudes · ocorr./km · km/h. **Cabeçalho ordena** (`paResSort`, padrão km de rede ↓); rodapé
    **Equipe** = os KPIs. Universo (`resumo`) = quem teve **rede executada, trecho andado ou ocorrência** no
    filtro (antes: só quem tinha rede programada/executada em qualquer data — quem só andou/reportou sumia e quem
    só foi programado aparecia zerado). Quem reporta sem lançar trecho aparece com km 0 e ocorr./km 0.
  - **Ocorrências por tipo e local** (`paMatriz`, `app_pp_acompanhamento.matriz` = `[{tipo,local,n,com_os}]`):
    linhas = tipos agrupados Vazamento / Fraude (todos os da lista, + antigos que aparecerem; subtotal no
    cabeçalho do grupo), colunas = locais (`OC_LOCAIS`/`OC_LOC_ROT`), total por linha e coluna, célula colorida pela
    intensidade (tooltip com com/sem OS). **Tocar na célula** → `pgOcAbrirFiltro(tipo,local,consórcio)` abre a
    Abertura de serviços na aba **Todas** já filtrada (§4.2). Período/colaborador do Acompanhamento **não** viajam
    (a Abertura não tem esses filtros), então lá pode haver mais cards que a célula.
  - `app_pp_acompanhamento.ocorrencias` (nome × tipo) ficou só p/ a v277 — pode sair da RPC depois do deploy da
    v278 (`docs/migracao_pesquisa_produtividade_matriz.sql`).
- **RPCs (SECURITY DEFINER, gate aprovador/admin):** `app_pp_acompanhamento(p_consorcio, p_colaborador,
  p_data_ini, p_data_fim)` → `kpis` + `progresso_passadas` (6 buckets 0..5) + `resumo` (km
  rede/andado/vaz/fraudes/ocorr-km/vaz-km/velocidade por colaborador) + `matriz` (tipo × local); `app_pp_passadas_bbox(xmin,ymin,xmax,ymax,
  p_consorcio, p_colaborador, p_data_ini, p_data_fim)` → `passadas` (heatmap) + `reportes` + `ocorrencias`
  (as duas últimas filtradas por consórcio/colaborador/data; casamento traço↔usuário por **nome OU
  email**, mesma pegadinha da 4.3.5). O dropdown "Todos os coletores" de análise vive **aqui** (tela do
  time interno). `app_pp_mapa` deixou de ser usado por esta tela.
- **Fora de escopo (registrado):** integração de um relatório do **SIGOS/COPASA** pra trazer a execução
  do vazamento (localizado ou não) — fica pra outro momento (decisão do usuário, 2026-09-14).
- **Ideia registrada p/ a tela Programar (interno):** filtro por nº de passadas (0 / 1 / 2 / …) sobre os
  segmentos candidatos — pro programador puxar "tudo em 0 passadas" (1ª rodada) ou "tudo em 2" (hora da
  3ª). Precisa `app_rede_bbox`/`app_pp_rede_no_poligono` exporem a contagem de passadas por segmento
  (join com `pp_execucao`).
- **Decisões do produto (2026-09-14):** passada contada **por segmento** (não rodada global
  sincronizada — "fechar rodada 1 antes da 2" é meta de rastreio, **sem trava**); próxima passada aberta
  **manual** pelo programador (nada de reabertura automática por prazo, por ora).

#### 4.3.9 Relatório diário da pesquisa + OS SIGOS do dia (2026-10-30) — `pp_diario` (Auxiliar de Programação)

Botão **🗓️ Relatório diário** em Auxiliar › 🎧 Pesquisa de Vazamentos. A tela é uma **lista de blocos dia × colaborador ×
consórcio** (espelha a Gestão de Pavimento, §4.4): o campo pesquisa e reporta ocorrências; cada dia de trabalho de cada
colaborador em cada consórcio vira um bloco (cada consórcio é um contrato → OS própria); o **backoffice lança a OS SIGOS do dia** no bloco e ele passa de **Pendente de OS → OS criada** — rastreio
do que de fato virou OS por dia de trabalho. Cada bloco abre a **folha do dia** p/ imprimir/PDF. Módulo JS `pd*`
(`pdInit`/`pdCarregar`/`pdRender`/`pdCard`/`pdSalvarOS`/`pdGerar`/`pdDocHtml`/`pdDesenharMapa`), logo depois do
Acompanhamento.
- **Lista (`app_pp_diario_lista()`):** um bloco por (colaborador, dia, consórcio) com **qualquer** atividade — trecho,
  rede pesquisada (`pp_execucao`) ou ocorrência (vazamento ou fraude) —, com `consorcio`, km pesquisado, km andado,
  duração/nº de trechos, vazamentos, fraudes e a OS do dia (`os_sigos`, `os_em`, `os_por` = nome). Tudo de uma vez;
  filtros no front. **O front descarta o bloco sem trajeto** (`n_trechos`=0 e `km_rede`=0 — só ocorrência solta, ex.:
  14/09, 21/09, 07/10; 11/11/2026, sw v366): a lista mostra só dia de pesquisa de fato. A RPC ainda devolve esses blocos.
- **Cabeçalho (igual ao `pavprog`):** abas `.seg` **Pendente de OS [default] / OS criada / Todos** (`#pdStatusSeg`) ·
  filtros de **consórcio** (`#pdCons`: Todos / Betim / Contagem), **colaborador** (montado dos próprios blocos) e **dia**
  (date + ✕ = todos os dias) — tudo no front; os chips contam dentro dos filtros · **chips de prazo**
  (`#pdResumo`, `.pavchip` via `pavCss()`): dias desde o **dia trabalhado** (`pdDias`, datas locais) com o mesmo
  `PAV_SLA`/`pavBucket` da pavimentação — 🟢 0–3 no prazo · 🟡 4–5 atenção · 🔴 >5 atrasado; o relógio conta só sem OS;
  clicar num chip filtra e força a aba Pendente. Ordem: pendentes do mais antigo p/ o mais novo; demais, mais novos primeiro.
- **Card do bloco:** "📅 dia da semana, data" + badge (faixa de prazo · há N dias, ou ✓ OS criada) + borda colorida ·
  colaborador · consórcio · métricas do trajeto (km pesquisado · km andado · km/h) · **campo "nº da OS SIGOS do dia" + Criar OS** (pendente) ou "✓ OS … · lançada
  por … em …" + **✏️ alterar** (reabre o campo; apagar o número e salvar devolve o dia a pendente, com confirmação) ·
  **📄 Relatório do dia ›**.
- **OS (`app_pp_diario_os(p_colaborador, p_data, p_consorcio, p_os)`):** grava/troca em
  `"12 - retaguarda".pesquisa_dia_os` (PK colaborador+dia+consórcio; `os_sigos` 1–40 chars, `os_em`, `os_por`); vazio
  apaga a linha. Recusa bloco que não existe (sem pesquisa desse colaborador nesse dia e consórcio). **Tabela app-only no schema 12** (backoffice, sem geometria; RLS ligada sem policy, revogada de
  anon/authenticated — acesso só pelas RPCs; GIS não enxerga o schema 12). A OS do dia é **independente** da OS COPASA de
  cada ocorrência (Abertura de serviços, §4.2) — a folha mostra as duas.
- **Folha (`app_pp_relatorio_diario(p_colaborador, p_data, p_consorcio)`):** só o que é do consórcio do bloco
  (`p_consorcio` null = o dia inteiro, sem OS única). Cabeçalho (consórcio, data + dia da semana,
  colaborador, período em pesquisa = 1º início → último fim dos trechos, **OS SIGOS do dia** ou "Pendente" — `os_dia`) →
  **1 · Produção do dia** (3 cards: km pesquisado, km andado [+ nº de trechos], velocidade [+ tempo em pesquisa]) →
  **2 · Mapa da pesquisa** (rede pesquisada em verde, trajeto andado tracejado rosa). **Desde 11/11/2026 (sw v364) a folha
  traz só o trajeto percorrido/pesquisado:** não mostra vazamentos nem fraudes (nem contagem, vaz/km, pinos no mapa ou
  detalhe com foto) — decisão do usuário. A RPC continua devolvendo `vazamentos`/`fraudes`/`kpis.vaz_km`, mas a folha os
  ignora. O **card da lista de blocos** também mostra só km pesquisado · km andado · km/h (sem contagem de ocorrências).
- **Mesmas definições do Acompanhamento (§4.3.8):** km pesquisado = `pp_execucao` (rede) · km andado =
  `pesquisa_trecho` · vaz/km = vazamentos ÷ km de rede · velocidade = km andado ÷ soma de `duracao_s`. **Fraude
  aparece à parte e não entra no vaz/km** (vazamento = tipo que não começa com "Fraude", §2.3); a RPC devolve as listas
  `vazamentos` e `fraudes` + `kpis.fraudes`. Dia em que o traço não cruzou rede programada sai com km pesquisado 0 e
  vaz/km 0 (o km andado aparece).
- **Dia (fuso):** `inicio_ts`/`data_hora` (timestamp sem tz) já são Brasília → `::date`; `pp_execucao.executado_em`
  (timestamptz) → `at time zone 'America/Sao_Paulo'` (o Acompanhamento ainda usa `executado_em::date` em UTC — rede
  pesquisada depois das 21h cai no dia seguinte lá). Casamento traço/ocorrência ↔ usuário por **nome OU e-mail** (§4.3.5).
- **Consórcio de cada coisa:** rede = `rede.consorcio` · ocorrência = `ocorrencia.consorcio` (pelo ponto desde 2026-10-27,
  §2.3) · **trecho = pela geometria** (`pp_trecho_consorcio(geom, gravado)`: ZA do `limite_za` que contém
  `st_pointonsurface` do trecho; o gravado só se cair fora das ZAs). ⚠️ `pesquisa_trecho.consorcio` vem do
  `localStorage` do aparelho (`app_pesquisa_trecho_registrar`) e está **errado ou vazio em 190 de 299 trechos** (ex.: Marcos,
  Betim, gravado ZA1004 → todo dia dele aparecia nos dois consórcios). Não confie nessa coluna; o Acompanhamento ainda filtra
  km andado por ela.
- **Mapa estático:** `relMapaCanvas(pts,W,H,desenhar,{tolerante,justo})` — o compositor OSM em canvas da ficha do
  logger virou genérico (o `relComporMapa` do logger chama ele sem opções, comportamento igual). `justo` = zoom
  fracionário (tiles do nível seguinte encolhidos) p/ a área encher o quadro; `tolerante` = tile que falha fica
  cinza em vez de derrubar o mapa. A impressão só libera depois de mapa e fotos carregarem (ou 8 s).
- **Compatibilidade com a v310:** o PR #259 entrou em produção **sem** a segregação por consórcio (v310: bloco dia ×
  colaborador). O banco já estava segregado, então ficaram de pé, só para a v310: `app_pp_diario_os(p_colaborador,
  p_data, p_os)` (sem consórcio → usa o consórcio do bloco do dia quando é um só; com dois, pede p/ atualizar o app),
  `'consorcios'` (array) na lista e a OS do dia na folha chamada sem `p_consorcio`. Podem sair depois que a v311+ estiver
  em todos os aparelhos.
- **Gate:** tela por `aux_acesso`/admin (como o `pavprog`); as 3 RPCs aceitam admin, aprovador ou `aux_acesso`
  (`pp_trecho_consorcio` é interna, sem execute p/ authenticated). SQL em
  `docs/migracao_pesquisa_relatorio_diario.sql`.

#### 4.3.10 Pesquisa (pelo rastreador) — tela `pesquisa` (2026-12-07, sw v561; pulso de 2 s + filtro em 2026-12-15, sw v631; única pesquisa e aberta a todos em 2026-12-28, sw v665) — `docs/migracao_pesquisa_trajeto_rastreador.sql` + `docs/migracao_pesquisa_rota_2s_filtro.sql` + `docs/migracao_pesquisa_rastreador_liberada.sql`

Card 🎧 **Pesquisa** na Home › Execução, sem gate (terceiro inclusive). Até a v662 era a "Pesquisa - Rastreador", em 🚧 Em
desenvolvimento e com `dev_acesso`; na v665 substituiu o traçado manual. A trava das RPCs `app_pesquisa_rota_iniciar`/`_atual` saiu
com `docs/migracao_pesquisa_rastreador_liberada.sql` (aplicada em produção em 27/12/2026). **Cuidado:** sem o app AcquaHub Suporte
vinculado, ou sem internet no Iniciar/Finalizar, não há como registrar pesquisa (o traçado manual, que funcionava offline em
qualquer celular, não existe mais); a ocorrência continua funcionando offline. Quem tem
**celular rastreado com o app AcquaHub Suporte** vinculado (`"22 - rastreio".aparelho.perfil_id = auth.uid()` e
`app_versao` preenchido) toca em **▶ Iniciar trajeto**, pesquisa e toca em **⏹ Finalizar trajeto**.

- **Tela `pesquisa`** (funções `prt*`): faixa do rastreador (aparelho, versão do app, visto há; avisa app < 1.3 = pulso
  no tempo do aparelho, e rastreador calado > 15 min; sem rastreador vinculado = aviso e Iniciar bloqueado), programação
  roxa (`app_pp_minhas`, mesma trava "sem programação ativa" da Fase 5), mapa com o trajeto aberto em laranja (pontos,
  atualizado a cada 10 s com a tela aberta, `prtTick`; enquadra na 1ª vez) e os trechos gerados hoje em verde.
  **Ocorrência liberada durante o trajeto**: reaproveita a tela `ocorrencia` (`ocPesquisaId` — volta para a
  Pesquisa e grava `pesquisa_id` = id do trajeto). Iniciar e finalizar precisam de internet (o rastreador continua marcando
  sem ela). O trajeto mora no servidor: sair da tela ou fechar o app não para nada.
- **Tabelas** (schema `8`, app-only, RLS sem policy, revogadas dos `gis_*` — é o rastro da pessoa):
  `pesquisa_rota` (1 por trajeto; `status` em_andamento/finalizada, `inicio_ts`/`fim_ts`, `encerrada` usuario/automatico
  + motivo, `n_pontos`, `n_trechos`, `km_andado` = percurso inteiro, `km_pesquisa` = soma dos trechos, `geom` do percurso;
  índice único = **um trajeto aberto por pessoa**) e `pesquisa_rota_ponto` (cópia **permanente** das posições do
  rastreador na janela do trajeto — a `posicao` só guarda 48 h — + o ponto do GPS do navegador no iniciar/finalizar,
  `origem='app'`). `pesquisa_trecho.rota_id` liga os trechos gerados ao trajeto.
- **Pulso de 2 s (desde 2026-12-15, sw v631):** `rastreio_app_sync` devolve `intervalo_s = 2` enquanto o celular tem trajeto
  aberto (e `pesquisa: true`) se o app é **1.6+**; app 1.3–1.5 recebe **10 s** (não aceita menos); ao finalizar volta ao tempo
  do aparelho (`aparelho.intervalo_s` **não é alterado**). O app troca o ritmo na hora; o 1.2 recusa < 15 s e segue no tempo
  dele (o trajeto sai mais espaçado). A 1.6 envia as posições de 2 s em lotes a cada 10 s (§34). A troca
  só chega ao celular no próximo envio, então os primeiros segundos seguem no tempo normal do aparelho (30 s hoje).
- **Filtro dos pulsos (estilo Strava, 2026-12-15)** — `"8 - coleta_campo".pesquisa_rota_limpa(rota, ini, fim)` (sem grant),
  usado pelo mapa ao vivo (`app_pesquisa_rota_atual`) e pela geração dos trechos: (a) precisão ≤ 30 m; (b) **pico** — ponto que
  salta > 8 m mais rápido que 2,8 m/s e volta no seguinte sai; (c) **suavização** — média ponderada por 1/precisão² dos pontos
  a ±6 s (a 2 s ≈ 7 pontos; com pulso ≥ 10 s cada ponto fica sozinho, nada muda); (d) **carro** — sai o ponto com velocidade do
  GPS (média a ±6 s) acima de 12 km/h; (e) **pausa automática** — sai o ponto parado (velocidade do GPS < 1 km/h; ponto sem
  velocidade fica). Na geração, o próximo ponto só entra depois de **andar 5 m** e a velocidade entre pontos é medida com base
  mínima de 6 s. Teste sintético (ruído de 4 m, 25 picos, 5 + 8 min parado, 2 min de carro; 1.080 m a pé): `km_pesquisa`
  1.073 m a 2 s (187 → 10 trechos; antes 10,2 km "andados" só de ruído), 1.072 m a 10 s e 1.038 m a 30 s. `n_pontos` passa a
  contar só os pontos aceitos. `km_andado` inclui a reta do deslocamento de carro (como antes).
- **Geração dos trechos** (`pesquisa_rota_gerar`, também ao refazer): copia as posições (`pesquisa_rota_copiar`), apaga
  os trechos anteriores do trajeto e percorre os pontos limpos em ordem (fora também posição marcada
  `posicao_antiga`); **quebra o percurso** onde a velocidade passa de 2,8 m/s (~10 km/h, deslocamento de carro) ou há mais
  de 5 min sem posição. Cada pedaço contínuo é simplificado (Douglas-Peucker 4 m) e **cada par de vértices vira um
  `pesquisa_trecho` reto** (horários do ponto original, `dispositivo = 'rastreio <aparelho>'`, `pesquisa_id` = id do
  trajeto). Por isso o cruzamento com a programação (`trg_pp_cruzar`→`pp_recompute`, que mede o azimute do trecho
  inteiro), passadas, Acompanhamento, Relatório diário, RDO e BI funcionam sem mudança. Testado: andar sobre um trecho
  programado o vira `executado` e lança em `pp_execucao`.
- **Posição atrasada** (celular sem internet): se chega depois do finalizar, com `ts` dentro da janela de um trajeto
  finalizado há ≤ 48 h, o próximo `rastreio_app_sync` refaz os trechos daquele trajeto.
- **Trajeto esquecido:** job `pesquisa_rota_auto_fechar` (pg_cron, a cada 10 min) fecha com `encerrada='automatico'`:
  aberto há mais de 10 h; sem posição há 3 h; ou **parado** (tudo dos últimos 45 min a menos de 40 m) — o fim fica na
  hora em que parou.
- **RPCs** (authenticated): `app_pesquisa_rota_iniciar(p_id,p_lat,p_lon,p_precisao)` (erro `sem_rastreador`; se já há
  trajeto aberto devolve ele com `ja_aberto`), `app_pesquisa_rota_finalizar(p_id,p_lat,p_lon,p_precisao)` →
  `{n_pontos,n_trechos,km_andado,km_pesquisa}`, `app_pesquisa_rota_atual()`. Iniciar/finalizar gravam os eventos
  `pesquisa_iniciada`/`pesquisa_finalizada` no histórico do celular (§34, origem `acquahub`).
- **Cuidados:** o cruzamento roda trecho a trecho dentro do finalizar (pode levar alguns segundos num trajeto longo).
  `pesquisa_trecho` ganha muitas linhas curtas por trajeto (contagem de "trechos" não é medida de esforço; use km).
  Trajeto de quem anda de carro com o trajeto aberto: os pedaços rápidos ficam só em `km_andado`, não viram trecho.

### 4.4 Gestão de Pavimento — `// --- Auxiliar de Programação: Gestão de Pavimento` · tela `pavprog` (2026-10-21)
- Categoria **🧱 Gestão de Pavimento** no hub do Auxiliar → card `data-go="pavprog"` (gate `aux_acesso`). Espelha a "abertura de serviços" da pesquisa: lista os registros do módulo de campo (`pavimento`, §2.6) **agrupados por ponto** (grupo), miniaturas das fotos (URL pública `fotos-campo`) e link de mapa. RPC `app_pav_listar` (gate admin|aux_acesso). *(2026-10-21c: botão Exportar removido; `pavpCons` select enxuto + `#pavpOrigDd` lado a lado, mesma pegada visual `.pavddsel`/`.msdd-btn`.)*
- **Cabeçalho espelhado na "abertura de serviços — ocorrências" (2026-10-21b):** **tabs de status** `.seg` (`#pavpStatusSeg`: ~~Pendentes / OS criada~~ → desde 2026-10-28 **Pendente de criação [default] / Pendente de execução / Executada / Todas**, ver "Etapa de execução" abaixo; **desde 2026-11-02 virou a esteira `#pavpEsteira`** — ver "Ensaio de compactação do reaterro" abaixo) + **alternância de visão** `.seg` (`#pavpViewSeg`: 📋 Lista / 🗺️ Mapa, `pavProgSetView`). **Mapa** (`#pavpMapa`, `pavProgMapa`): Leaflet (`L.map`+`mapAddCamadaBase`) com `circleMarker` colorido por faixa de prazo (pendentes) / teal (com OS), popup e `fitBounds`.
- **Filtros (client-side exceto consórcio):** consórcio (select, server-side — `app_pav_listar` filtra `consorcio = p_consorcio`, por isso o registro **precisa** ter consórcio; ver §2.6) · **serviço de origem = dropdown multi-seleção** (`.msdd`/`#pavpOrigDd` — botão + painel de checkboxes, `pavpRenderOrigDd`; fecha ao clicar fora) · **prazo = chips clicáveis com contagem** no `#pavpResumo` (🟢 no prazo / 🟡 atenção / 🔴 atrasado — cada chip mostra o nº e filtra; clicar força status=Pendentes). Removidos o select de prazo e o de ordenação (ordem fixa = mais antigos primeiro).
- **Controle de prazo (a partir da data de solicitação `created_at`):** `pavDias`/`pavBucket` (`PAV_SLA=[3,5]` → **0–3 no prazo · 4–5 atenção · >5 atrasado**) → badge colorido "faixa · há N dias" + borda esquerda; **o relógio conta só enquanto NÃO há OS** de recomposição.
- **Distinção OS criada × pendente (espelha a ocorrência da pesquisa):** o programador **lança a OS SIGOS da recomposição** no card pendente. Colunas na tabela `pav_recomposicao`: `os_recomposicao`/`os_recomp_em`/`os_recomp_por`. (⚠️ `os_sigos` = OS **de origem**, preenchida no campo, 1 por registro; `os_recomposicao` = OS **da recomposição**, preenchida aqui, **1 por tipo**.) sw v264.
- **OS da recomposição POR TIPO (2026-10-28, sw v282, `docs/migracao_pav_os_por_tipo.sql`):** antes havia 1 campo por grupo (`app_pav_os` gravava a mesma OS em todas as linhas) e a equipe digitava "OS1, OS2" no campo único. Agora **cada tipo pendente tem o seu campo** no card (`.pavosinp`, `data-id` = id da linha, placeholder "nº da OS SIGOS · <tipo>") + "Criar OS" → `pavProgCriarOS` grava **todos os campos preenchidos do ponto** numa chamada à RPC **`app_pav_os_itens(p_itens jsonb [{id,os}])`** (gate admin|aux_acesso; grava `os_recomposicao`/`os_recomp_em`/`os_recomp_por` **só na linha do tipo**; `os` vazio → limpa). Vírgula/ponto-e-vírgula no campo é bloqueada ("uma OS por tipo"). **Pendente = algum tipo sem OS** (`pavEhPend` olha `itens[]` → o relógio de prazo segue enquanto faltar OS em algum tipo). Tipo com OS mostra "✓ OS <nº> · lançada por X em dd/mm"; badge do card "✓ OS <nº>" (1 OS) ou "✓ OS criadas" (várias); popup do mapa lista "Tipo: OS" (`pavOsResumo`). `pavProgExport` (sem botão desde 21/10c) exporta status/OS **por tipo**.
  - **`app_pav_listar`**: cada item traz `id`/`os_recomposicao`/`os_recomp_em`/`os_recomp_por`; o `os_recomposicao` do grupo continua só p/ app em cache (1 OS → ela; várias → "A, B" na ordem do card).
  - **Legado `app_pav_os(p_grupo,p_os)`** (app em cache ≤ v281): se vier "A, B" só com números e nº de partes = nº de tipos, distribui **na ordem do card** (`order by tipo_pavimento`); senão grava igual em todas (como antes).
  - **Ordem do card = alfabética pela chave do tipo** (`app_pav_listar … order by tipo_pavimento`), não a ordem dos chips nem a de criação. Era a ordem que o programador via ao digitar "OS1, OS2" — critério usado na conversão dos dados antigos.
  - **Conversão dos dados antigos (2026-10-28, aprovada pelo usuário via planilha):** 5 grupos "OS1, OS2" → 1 OS por tipo na ordem do card (10 linhas; `os_recomp_em`/`os_recomp_por` intactos). Backup `"8 - coleta_campo"._bkp_pav_os_tipo_20261028` (12 linhas/6 grupos; reverter = `update … set os_recomposicao=b.os_recomposicao from _bkp… b where r.id=b.id`). **Pendente:** grupo `fed92e6c` (concreto + piso especial) ficou **AVALIAR** e segue com o texto antigo — a 2ª parte é a nota "não contem opção de recomposição de piso no SICOM", não uma OS. Planilha, snapshot e SQL em `COPASA/scripts/pav_os_por_tipo/` (fora do repo).
- **Etapa de execução (2026-10-28, sw v282, `docs/migracao_pav_execucao.sql`):** o rastro não para na OS. Fluxo **por tipo**: **pendente de criação** (sem OS) → **pendente de execução** (OS lançada) → **executada** (`pavEtapaItem`). O **ponto** fica na etapa **mais atrasada** dos seus tipos (`pavEtapa`) — é ela que define a aba, a cor da borda/badge (prazo / teal `⏳ Pendente de execução` / cinza `🏁 Executada`, `PAV_ETAPA_COR`) e a cor do marcador no mapa. O **prazo** (chips + relógio) continua medindo só a **criação** da OS (`pavEhPend` = etapa criação).
  - **(2026-11-09, sw v342) "Marcar executado" REMOVIDO da tela:** a execução vem só do SIGOS (`sigos_pav_auto`, §21.2); o card mostra "⏳ Aguardando execução no SIGOS". `app_pav_executar` continua no banco, sem uso na tela. Texto original abaixo, para histórico.
  - **Card:** tipo com OS e sem execução mostra **"Executado em [data]" + "Marcar executado"** (`.pavexdt` `type=date`, padrão = hoje, `max` = hoje, `min` = dia do registro) → `pavProgExecutar` pede `confirm()` e grava **só aquele tipo** (diferente do "Criar OS", que grava todos os campos preenchidos). Executado → "🏁 Executado em dd/mm/aaaa · marcado por X" (`pavFmtDia` formata `AAAA-MM-DD` sem passar por `Date`, p/ não voltar 1 dia no fuso). Sem botão de desfazer na tela (a RPC aceita `p_data null`).
  - **Banco:** colunas novas em `pav_recomposicao`: `execucao_data` (date, dia informado) / `execucao_em` (timestamptz, quando marcou) / `execucao_por`. RPC **`app_pav_executar(p_id uuid, p_data date)`** (gate admin|aux_acesso; exige OS; recusa data no futuro ou anterior ao registro; `null` desfaz). `app_pav_os_itens` com `os` vazio também limpa a execução. `app_pav_listar` devolve `execucao_*` em cada item.
  - **Export** (`pavProgExport`): coluna **Status** = etapa do tipo + **Executado em** / **Execução marcada por**. *(2026-11-02: abas, "ponto na etapa mais atrasada" e prazo só da criação foram substituídos pela esteira — ver abaixo.)*
- **Ensaio de compactação do reaterro (2026-11-02, sw v314, `docs/migracao_pav_reaterro.sql` + `docs/migracao_pav_reaterro_trava.sql`):** antes da OS da recomposição, o programador responde **por tipo** "Necessita ensaio de compactação do reaterro?". **Não** → criação da OS (como antes). **Sim** → o tipo vai para a fila da **Qualidade** (tela `pavqual`, §2.7) e a OS fica travada. **Aprovado** → libera a OS. **Reprovado** → *Refazer reaterro*: o programador marca **"Reaterro refeito em [data]"** (sem OS própria) → volta para a fila como novo ensaio. Ensaios e eventos ficam todos no histórico (nada se apaga).
  - **Etapas por tipo** (`pavEtapaItem`): `analise` (sem resposta, sem OS) → `ensaio` (aguardando) ⇄ `refazer` (reprovado) → `criacao` (Não ou aprovado) → `execucao` → `executada`. Registros antigos que já tinham OS seguem em execução/executada sem resposta (não aparecem na análise).
  - **Esteira** `#pavpEsteira` (substitui as abas `.seg`): chips Análise › Ensaio de reaterro › Refazer reaterro › Criação de OS › Execução › Executada + Todas, cada um com a **contagem de pontos**; **o ponto aparece em toda etapa em que tiver algum tipo** (`pavTemEtapa`); em Todas e no mapa vale a etapa mais atrasada (`pavEtapa`). Default = **Análise**. Cada tipo do card mostra a sua etapa (`.pavetq`). Os chips da esteira **esticam para ocupar a linha toda** (`flex:1 1 auto`, texto centralizado; setas fixas) — 2026-11-02, sw v316.
  - **Relógio e prazo por etapa** (`pavEtapaDesde`, `PAV_SLA_ETAPA`): análise e criação **sem** ensaio contam do registro (`created_at`, como antes — responder "Não" não zera o relógio); ensaio, refazer e criação **depois da aprovação** contam de `reaterro_status_em` (última mudança). Prazos: análise/refazer/criação `PAV_SLA` (0–3/4–5/>5) · **ensaio `[1,2]` = 2 dias no total** (0–1 no prazo · 2 atenção · >2 atrasado) · execução sem prazo. Chips de prazo (`#pavpResumo`) valem para a etapa aberta (`pavDiasEtapa` = tipo mais antigo do ponto na etapa) e somem nas etapas sem prazo. **Layout (2026-11-02, sw v315):** os chips ficam **na mesma linha dos filtros** (`.pavfiltros`, chips à direita via `.pavresumo`; no celular ≤ 640 px descem para a linha de baixo, alinhados à esquerda) e cada chip traz a **faixa de dias** (`até 3d` / `4–5d` / `>5d`, `.pavfx`) — a legenda de baixo saiu (vira `title`). Helper único `pavPrazoChips(cnt,sla,sel,dica)`, usado também na fila da Qualidade. O selo do card mostra o nome da etapa **só em Todas** (na etapa aberta é redundante) e o cabeçalho do card quebra linha (`flex-wrap`) — antes o selo vazava do card no celular. `pavBucket(d,sla)` ganhou o 2º parâmetro (sem ele = `PAV_SLA`, que o Relatório diário da pesquisa usa).
  - **Card (`pavReatHtml`):** análise → botões **Sim/Não** (`pavProgDecidir`, Sim pede `confirm`); ensaio → "🧪 Aguardando ensaio · pedido por X" + link **"não precisa mais"** (tira da fila, só sem ensaio feito); refazer → último resultado + laudo + **"Refeito em [data]" + "Reaterro refeito"** (`pavProgRefeito`); criação/execução → resumo (✅ aprovado + laudo, ou "Sem ensaio · respondido por X" com link **"pedir ensaio"** enquanto não há OS). **Histórico do reaterro** recolhido (`<details>`, `pavReatHistHtml`): cada ensaio (resultado, método, GC, distância até o ponto, obs, laudo, fotos) e cada "refeito". Campo de OS só aparece em tipo na etapa **criação**.
  - **Banco:** colunas em `pav_recomposicao`: `reaterro_necessario` (null = sem resposta) / `reaterro_resp_em` / `reaterro_resp_por` / **`reaterro_resp_uuid`** (quem pediu = quem recebe o aviso do resultado) / `reaterro_status` (`aguardando`|`reprovado`|`aprovado`, check `pav_reaterro_status_ck`) / `reaterro_status_em`. Tabelas novas (schema 8, RLS deny-all, **append-only** por trigger `pav_reaterro_sem_alterar`): **`pav_reaterro_ensaio`** (id do app p/ idempotência, `tentativa`, `resultado`, `metodo`, `gc_medido`/`gc_exigido`, `obs`, `laudo`, `foto1`/`foto2`, GPS + `geom` + `dist_ponto_m`, usuário) e **`pav_reaterro_evento`** (`sim`/`nao`/`refeito` + `data`). RPCs: **`app_pav_reaterro_decidir(p_id,p_necessario)`** (admin|aux_acesso; só sem OS e sem ensaio feito; mesmo valor = no-op), **`app_pav_reaterro_refeito(p_id,p_data)`** (admin|aux_acesso; só reprovado; data nem futura nem antes do ensaio), `app_pav_listar` devolve `reaterro_*` + `reaterro_hist` (helper `"8 - coleta_campo".pav_reaterro_hist`) em cada item.
  - **Trava (`migracao_pav_reaterro_trava.sql`, aplicar só depois do front v314 no ar):** `app_pav_os_itens` e o legado `app_pav_os` recusam OS em tipo **sem OS** que não tenha resposta ou cujo ensaio pedido não esteja aprovado. Trocar/limpar OS de tipo que já tem OS continua livre.
  - **Avisos (trigger, `sup_notificar`, tipo `pavimento`):** `reaterro_status` vira `aguardando` (Sim ou refeito) → **equipe da Qualidade** (`pav_qualidade_uuids` = engrenagem `qualidade_acesso` ou cargo Técnico de Qualidade/Coordenador de QSMSS; admin só se tiver um dos dois; exceto o ator), link `pavqual`; ensaio inserido → **só quem pediu** (`reaterro_resp_uuid`), link `pavprog_criacao` (aprovado) / `pavprog_refazer` (reprovado, com a obs) — `supGoAct` abre a pavprog já na etapa.
  - **Export** (`pavProgExport`, sem botão): Etapa · Dias na etapa · Faixa de prazo · Ensaio de reaterro (Sim/Não) · Situação do reaterro · Ensaios feitos · Último laudo + colunas de antes.


### 4.5 Carga SIGOS — `// ---------- CARGA SIGOS` · tela `sigos_carga` (2026-11-06, sw v332; 2 campos na v368)

Card **📥 Carga SIGOS** na seção **📥 Relatórios SIGOS** do hub (gate da tela = o do Auxiliar, `aux_acesso`/admin; o banco
usa `sigos_pode_carregar`, hoje qualquer logado). Backend, regras e tabelas em **§21**.
- **2 campos** desde 11/11/2026, sw v368 (`SGC_SLOTS`: Relação / Encerradas; 1 coluna no celular) — antes eram 4 (tipo × ZA).
  Cada campo aceita **vários arquivos** (seletor `multiple` ou arrastar e soltar) e mostra a fila desta sessão (cada arquivo com
  status, resumo, ZA(s) e unidades detectadas) e o **"No banco agora"** de `app_sigos_painel`: Relação = carteira por **unidade** ×
  ZA × OS abertas × "carteira de"; Encerradas = OS por gerência × ZA + período de execução.
- `sgcEnfileirar(tipo, files)` → `sgcEnviar(item, tipo)` **um arquivo de cada vez**: só online e `.csv` ≤ 20 MB → upload em
  `sigos-relatorios/<tipo>/geral/<AAAA-MM-DD>/<uuid>_<nome>` → `app_sigos_registrar` (`p_slot_za: null`) → `sgcProcessar(id)` =
  `sb.functions.invoke('sigos-ingest', {arquivo_id})`; no fim, toast "N de M carregados" e recarrega. Lista **Últimas cargas** =
  `app_sigos_cargas_listar(40)` (tipo · ZA(s) · unidades), com **↻ Reprocessar** em cada carga que não ficou `ok`.
- Prefixo `sgc*`/`SGC_*` (o `sg*` já é da Segurança do Trabalho).

---

## 5. Almoxarifado — `// MÓDULO SUPRIMENTOS` (~L2403) · tela `suprimentos` (schema `"9 - suprimentos"`)

**Nome exibido é "Almoxarifado"** (card da home, título, back-button, cabeçalhos de PDF) — mudou de
"Suprimentos" em 2026-09 (só o rótulo; screen id `suprimentos`, funções `sup_*` e o schema
`"9 - suprimentos"` continuam com o nome antigo, não vale a pena renomear isso).

Home própria (`supHome`) com duas seções: **📦 Áreas** (**Insumos**, **Equipamentos**,
**EPI/Uniforme**, **Ferramentas** — os cards sempre visíveis) e, separada, **📋 Conferência**
(**Baixas/Conferência** — visualmente apartada das 4 áreas porque não é "mais uma área", é a etapa de
conferência que consolida as outras) e **🔎 Controle** (**Itens em posse por colaborador**, §5.5.1). `SUP_ACTS` mapeia act→função; `supBlocks*` montam os menus por
papel (`ME`). Navegação interna por `supArea`/`supHome`/`supGoAct`; back inteligente em `#supBack`.
Helpers de papel no banco: `sup_funcao(uuid)`, `sup_e_almox(uuid)`, `sup_pode_aprovar(uuid)`.

**Acesso às categorias Almoxarifado/Conferência por engrenagem (2026-09-16, estilo Frota §6.0).** A
categoria **Almoxarifado** de cada área (Insumos/Equipamentos/EPI/Ferramentas) e a **Conferência**
(Baixas) **deixaram de ser gated por `is_almoxarife`** e passaram a ser controladas por **5 engrenagens
independentes** (⚙️ no cabeçalho de cada seção, **só admin**), uma por "área":
`baixas`/`insumo`/`equip`/`epi`/`ferramenta`. Tabela **`"9 - suprimentos".sup_acesso_area(colaborador_uuid,
area)`**; RPCs admin-only `app_sup_area_listar(p_area)`/`app_sup_area_set(p_area,p_uuid,p_on)`;
`app_me` devolve o mapa **`ME.sup_areas`** (`{baixas,insumo,equip,epi,ferramenta}`→bool; admin=todas).
Front: `supAreaAcesso(key)` (= `is_admin || sup_areas[key]`) gateia os blocos Almoxarifado (`supBlocks*`)
e a Conferência; `supCatArea(cat)` mapeia cat→área; `supAreaGate(areaKey,backFn)`/`supAreaGateRender`
são a tela da engrenagem (multi-seleção com busca, admin travado "acesso sempre"). **Seed:** os
almoxarifes atuais entraram nas 5 áreas (mantêm a visibilidade, agora removível). **Backend:**
`sup_e_almox(uid)` virou **aditivo** — `admin/almoxarife OU qualquer área concedida` — então as ~41 RPCs
que já gateavam por ele destravam automaticamente pra quem for concedido, **sem editar cada uma**
(superset → nada perde acesso). ⚠️ *Contrapartida:* o backend é **coarse** — quem tem QUALQUER área
concedida passa em `sup_e_almox` em todas as telas de almoxarife (a visibilidade fina é no front, por
área). Trava dura por área no backend fica pra uma 2ª rodada se necessário.

### 5.0 Aprovação = Aprovador 1/2 do solicitante (2026-10)
- **Insumos, Ferramentas, EPI e Troca de EPI** seguem a engrenagem **Aprovador 1/2** do perfil
  (`perfil.aprovador_uuid`/`aprovador2_uuid`, Administração › Colaboradores, §5.6): a **fila** só mostra — e
  **aprovar/rejeitar** só aceitam — pedidos de quem tem o usuário logado como Aprovador 1 ou 2.
  Regra única no banco: **`"9 - suprimentos".sup_e_aprovador_de(aprovador, solicitante)`**
  (= `aprovador = any(sup_aprovadores_de(solicitante))`, então herda o **fallback**: solicitante sem
  aprovador configurado → qualquer `aprovador`/`admin` ativo). **Admin** (são 2) vê e aprova pedidos de **todos, menos os próprios** — os admins se aprovam entre si.
- RPCs que usam a regra: `sup_fila_aprovacao`, `sup_aprovar`, `sup_rejeitar`,
  `sup_ferramenta_fila_aprovacao` (ferramenta aprova/rejeita pelas mesmas `sup_aprovar`/`sup_rejeitar`),
  `sup_epi_fila_aprovacao`, `sup_epi_aprovar`, `sup_epi_rejeitar`, `sup_epi_troca_fila_aprovacao`,
  `sup_epi_troca_aprovar`, `sup_epi_troca_rejeitar`. Migração: `docs/migracao_aprovacao_por_aprovador.sql`.
- **Antes** qualquer aprovador/admin (e, no EPI, qualquer `sup_epi_gestor`, que inclui Téc. Segurança/
  Téc. Qualidade/Coord. QSMSS por cargo) via e aprovava pedido de qualquer pessoa — auditoria de
  2026-10-01 achou aprovações cruzadas entre áreas. **Admin vê/aprova todos, menos o próprio pedido**. `sup_epi_gestor` continua existindo só para **liberar o menu**
  de EPI no front (`ME.epi_gestor`); não dá mais poder de aprovação.
- **Autoaprovação bloqueada (aplicado em produção 2026-10-01, `docs/migracao_bloqueia_autoaprovacao.sql`):**
  ninguém aprova o próprio pedido — nem admin — em `sup_aprovar`, `sup_epi_aprovar`, `sup_epi_troca_aprovar`,
  `app_frota_manutencao_aprovar` (reportado_por) e `app_condutor_aprovar` (própria CNH); as 4 filas de aprovação
  não listam o próprio pedido. `sup_e_aprovador_de` também exige `aprovador <> solicitante`. Auditoria que
  motivou: 7 autoaprovações (EPI #22/#32/#37/#99, Insumos #1061/#1158, Manutenção de frota #1).
- ⚠️ **Cuidado:** fila/aprovação nova em Suprimentos → use `sup_e_aprovador_de`, nunca
  `sup_pode_aprovar`/`sup_epi_gestor` (esses só dizem "é aprovador de alguém", não "de quem").
- **Aviso "já retirou este item" (2026-11-26, sw v479, `docs/migracao_sup_aprov_ja_retirou.sql`):** nas 3 telas
  de aprovação (Insumos `supVAprovar`, Ferramentas `supVFerramentaAprovar`, EPI `supVEpiAprovar`) cada item mostra,
  abaixo de "solicitado", quando o colaborador já retirou o **mesmo item** antes (`supAntAviso`): **⚠️ amarelo** se
  ainda está com ele ("Já possui este item: retirou em DD/MM/AAAA · qtd — ainda com ele: N", + troca prevista no EPI)
  e **ℹ️ neutro** se já retirou mas não tem mais. Só informa — não bloqueia a aprovação. Vem do campo novo
  **`anterior`** em cada item das filas `sup_fila_aprovacao`/`sup_ferramenta_fila_aprovacao`/`sup_epi_fila_aprovacao`
  (null = nunca retirou), montado pelos helpers internos (sem grant) `"9 - suprimentos".sup_ja_retirou_material(uid,
  material, sol_atual)` — última `sup_solicitacao` **entregue** com `qt_entregue>0` (`em`=`entregue_em`, `qt`, `sol`) +
  `posse` = saldo do kardex `sup_movimento` — e `sup_ja_retirou_epi(uid, epi, sol_atual)` — última `sup_epi_entrega`
  tipo entrega/substituição (`em`, `qt`, `tamanho`) + `posse`/`vence_em` dos itens sem `substituido_em`/`devolvido_em`.
  A comparação é por **material/EPI** (EPI ignora o tamanho; o tamanho anterior aparece no aviso).

- **Modo demonstração (2026-12-28, temporário, `docs/migracao_almox_modo_demonstracao.sql`, só banco):** quem está em
  `"9 - suprimentos".sup_demo` (com prazo `ate`, no máximo 15 dias) faz sozinho o fluxo de Insumos/Ferramentas: aprova o
  próprio pedido e recebe todos os avisos dele (aprovador, almoxarife e solicitante). Os avisos desses pedidos **não** vão
  para os aprovadores nem para o almoxarife, mas o pedido aparece nas filas deles. Para os demais nada muda. Sem tela nem
  RPC: liga por `insert` e desliga por `delete` na tabela. `docs/migracao_almox_modo_demonstracao_todos.sql` estende os avisos a
  EPI/uniforme (pedido, troca, devolução), devolução de ferramenta e Equipamentos. `docs/migracao_almox_modo_demonstracao_reverter.sql` remove tudo.
  ⚠️ A exceção fica em `sup_e_aprovador_de`, então enquanto ligada também libera a autoaprovação de EPI dessa pessoa.
- ⚠️ **Admin em produção (lido em 2026-12-28):** `sup_e_aprovador_de` **não** tem a cláusula de admin que está em
  `migracao_aprovacao_por_aprovador.sql`; admin só vê e aprova pedido de quem o tem como Aprovador 1/2.

### 5.1 Insumos
- Fluxo: **solicitar → aprovar (aprovador pode editar qtd/cancelar item) → segregar (almoxarife:
  existe/parcial/falta, gera código) → retirar (código) → consumir na OS**.
- **Separar × Entregar em 2 botões (2026-11-26, sw v480), como no EPI:** o bloco Almoxarifado de Insumos tem
  **🏷️ Separar insumo** (act `almox` — mantido p/ o link da notificação "a separar" continuar abrindo a tela
  certa; status aprovada/em_separacao) e **📤 Entregar insumo (retirada)** (act novo `almox_entregar`; status
  segregada, pede o código). As duas são `supVAlmox(modo)` sobre a mesma RPC `sup_fila_almoxarife`,
  filtrada no front por status (sem mudança no banco). **Ferramentas igual** (§5.4): 🏷️ Separar ferramenta (`ferramenta_almox`) ×
  📤 Entregar ferramenta (retirada) (`ferramenta_entregar`), `supVFerramentaAlmox(modo)` sobre `sup_ferramenta_fila_almoxarife`.
- **Cabeçalho das telas de separação do almoxarife (2026-10-13):** todos os cards de separação
  (Insumos/Ferramentas via `supAlmoxCard`, EPI via `supEpiSegCard`) mostram agora, via o helper
  compartilhado **`supSolicHead(s)`**: **nº · badge do consórcio de origem** (`supConsBadge` →
  `CONSORCIO_NOME`: ZA1004 "Águas Integradas" teal / ZA0200 "Eficiência Hídrica" roxo) + **👤
  solicitante** + **🗓️ data/hora da solicitação** (`supData(criado_em)`). Assim o almoxarife sabe
  de qual almoxarifado segregar. As RPCs `sup_fila_almoxarife` / `sup_ferramenta_fila_almoxarife` /
  `sup_epi_fila_segregar` passaram a retornar **`consorcio`** (= `perfil.consorcio` do solicitante).
  (De passagem, removido o `${s.equipe}` do head antigo do `supAlmoxCard`, que vinha `undefined`.)
- **Aprovador + entrega de EPI (2026-10-13):** o `supSolicHead` passou a mostrar também **✅ aprovado
  por X** (quem aprovou a solicitação). As 4 RPCs de fila do almoxarife (`sup_fila_almoxarife`,
  `sup_ferramenta_fila_almoxarife`, `sup_epi_fila_segregar`, `sup_epi_fila_entrega`) agora devolvem
  **`aprovador`** (= `perfil.nome` por `aprovador_uuid`) — ver `docs/migracao_almox_aprovador_consorcio.sql`.
  Além disso, a **entrega de EPI** (lista `epiEntregaLista` + detalhe `epiEntregaDetalhe`) passou a
  exibir **consórcio + data da solicitação + aprovador** (a `sup_epi_fila_entrega` ganhou `consorcio`);
  o detalhe usa o próprio `supSolicHead`. Mudança só aditiva nas RPCs.
- RPCs: `sup_materiais_listar` (catálogo, **exclui** categoria EPI/EPC **e itens `ferramenta`**),
  `sup_minhas_solicitacoes`, `sup_fila_aprovacao`, `sup_fila_almoxarife`, `sup_segregar`,
  `sup_meu_estoque`, `sup_meus_equipamentos`(equip), `sup_painel_multi` (Painel das equipes:
  multi-seleção → estoque agregado + por equipe + movimentações). Tabelas `sup_solicitacao`/`_item`,
  `sup_material`, `sup_movimento`; **`sup_saldo` é VIEW** (derivada de `sup_movimento` — não dá DELETE).
- **Painel das equipes com drill-down (2026-09):** na tabela de estoque agregado, tocar num item
  abre/fecha (um de cada vez) um painel "Quem tem" logo abaixo, listando colaborador+saldo — cruza o
  `agregado` clicado contra o `por_equipe[].estoque` que a própria RPC já retorna (sem round-trip
  extra). Implementado em `supEstTableDrill(cont,agg,porArr)`, chamado por `supVPainel` no lugar do
  antigo `supEstTable` — **compartilhado com o Painel de Ferramentas** (§5.4), não existe em EPI.
- **Materiais `ferramenta=true` não aparecem aqui** (ver §5.4) — `sup_material` ganhou a coluna
  `ferramenta boolean` (2026-09): 274 itens reclassificados (trena, alicate, cone, escada, talha,
  cadeira/banqueta etc. — cadeira de rodas e fita zebrada ficaram de fora, são insumo/EPC normal).
  `sup_consumir` **bloqueia** consumo de item `ferramenta` com erro explícito ("ferramenta não se
  consome, use a devolução ao almoxarifado"). Outros 38 itens (blindado, biodigestor, EE compacta,
  pórtico, detector de gás, cilindro de calibração, compressores, geradores, marteletes etc.) foram
  **desativados** (`ativo=false`) do catálogo de Insumos para virar `sup_equipamento` cadastrado à mão
  (não migrados automaticamente).

### 5.2 Equipamentos
- Rastreio por pessoa via **termo de responsabilidade** (fica **vermelho até aceitar, verde depois**,
  botão dentro do próprio termo). Devolução por código; com defeito → manutenção corretiva.
  Preventiva por tipo (dias). Painel por responsável **destaca quebra/defeito**.
- **Equipamentos cadastrados** (`eq_inventario`, categoria **Almoxarifado**, só almoxarife — 2026-09-15):
  inventário do acervo pro almoxarife ter gestão do que cadastrou. `supVEqInventario()` lê o mesmo
  `sup_equip_listar` (sem RPC nova) e monta filtros no topo — **busca** (nome ou nº de série),
  **tipo** (`select` com os tipos presentes) e **situação** em chips: Todos / Em estoque / Em uso /
  Manutenção (a chip Manutenção só aparece se houver algum). A **situação** é derivada por
  `eqInvSituacao(e)`: `manutencao_aberta||status='manutencao'` → *manutenção*; senão
  `status='em_uso'` → *em uso*; senão *em estoque* (`status='disponivel'`). A lista vem **agrupada por
  tipo** (`🧰 <tipo> (n)`; `tipo` nulo → "Sem tipo"), com resumo de contagens no topo; cada card mostra
  nº de série, chip de status (`eqStatusChip`), responsável (se em uso) e badges de manutenção/
  devolução solicitada/preventiva vencida. Estado em `eqInvData/eqInvTipo/eqInvBusca/eqInvSit`;
  filtros redesenham só `#eqInvLista` (a busca não perde foco).
- **Consórcio no equipamento (2026-10-22, sw v266):** coluna `sup_equipamento.consorcio` (ZA1004=**Águas Integradas**/Contagem · ZA0200=**Eficiência Hídrica**/Betim). **Cadastrar equipamentos**: dropdown de consórcio **obrigatório** (`sup_equip_cadastrar` ganhou `p_consorcio` — §0.6: 4→5 args). **Equipamentos cadastrados** (`eq_inventario`): passou a **permitir edição** — chip de consórcio no card + botão **✏️** que abre form inline (nome/consórcio/série/obs) → nova RPC **`sup_equip_editar(p_id,p_nome,p_consorcio,p_num_serie,p_obs)`** (almox) p/ adicionar consórcio nos já existentes; ganhou **filtro de consórcio** (`#eqInvCons`, inclui "— sem consórcio —"). **Solicitar equipamento** (`supVEqSolicitar`): **filtro de consórcio** (`#eqSolCons`) que filtra o dropdown de equipamentos (`supEqSolRenderOpts`). `sup_equip_listar`/`_disponiveis` devolvem `consorcio`; helpers `SUP_CONS`/`supConsLbl`/`SUP_CONS_OPTS`.
- RPCs: `sup_equip_cadastrar`, `sup_equip_tipo_cadastrar`, `sup_equip_tipos_listar`,
  `sup_equip_listar` (usada tb. pelo inventário acima — já traz tipo/status/responsável/
  manutencao_aberta/devolucao_solicitada/preventiva_*), `sup_equip_disponiveis`,
  `sup_equip_solicitacoes_pendentes`, `sup_equip_historico`, `sup_termo_ver`, `sup_termo_aceitar`,
  `sup_minhas_solic_equip`.
  Tabelas `sup_equipamento`, `sup_equip_tipo`, `sup_termo`, `sup_manutencao`, `sup_equip_solicitacao`.

### 5.3 EPI / Uniforme
- Espelha insumo: **solicitar → aprovar (edita/cancela qtd) → separar (almox, gera código, avisa) →
  retirar (código + foto do colaborador com os EPIs + assinatura)**. Devolução/troca por código, com
  fotos. **Tamanho** por escala: `letra` (P/M/G/GG/EXG) ou `numero` (33–48). EPIs saem do catálogo de
  insumos.
- **Rascunho anti-reload na retirada (2026-10-13):** no Android, abrir a câmera (`capture`) pode fazer
  o SO descartar a Activity da webview; ao voltar, o PWA recarrega do zero e perdia foto/código/CAs/
  assinatura. Correção: `epiEntregaDetalhe` mantém um **rascunho em `localStorage`** (`epi_entrega_rascunho`,
  helpers `epiDraftWrite`/`epiDraftClear`/`epiDraftColetar`) — salvo a cada digitação, **antes de abrir a
  câmera** (click no input) e quando a foto/assinatura chegam. No boot (`mostrar`→`app_me`→
  `epiEntregaTentarRestaurar`, 1×/carregamento, janela de 30 min, ignorado se há deep-link `?ntf=`),
  `epiEntregaRestaurar` reabre a entrega já preenchida (gate `supAreaAcesso('epi')`; se a solicitação já
  saiu da fila, descarta e mostra a lista). O canvas de assinatura ganhou `cv._restore(dataURL)` e um
  hook `cv._onend`. Rascunho é limpo ao **confirmar** a retirada ou tocar **‹ Voltar**.
- RPCs: `sup_epi_catalogo`, `sup_epi_minhas_solicitacoes`, `sup_epi_fila_aprovacao`,
  `sup_epi_troca_fila_aprovacao`, `sup_epi_fila_segregar`, `sup_epi_segregar`, `sup_epi_fila_entrega`,
  `sup_epi_meus`, `sup_epi_devolver`, `sup_epi_substituir`, `sup_epi_gestao_colaborador(es)`,
  `sup_epi_ficha` (ficha consolidada). Fotos via `epiUpload` (pasta `epi`).
- **Gestão de EPI liberada também por CARGO (2026-09), não só por acesso (`funcao`).** Os cards
  **Aprovar EPI** (`epi_aprovar`) e **EPIs por colaborador** (`epi_painel`; a mesma tela também abre no QSMS › EPI —
  `supVEpiPainel(root,pre)` desenha no container recebido, §18) são liberados pra
  aprovador/admin **ou** para quem tem o `perfil.cargo_id` de **Técnico de Segurança do Trabalho**,
  **Técnico de Qualidade** ou **Coordenador de QSMSS** — mesmo com `funcao='campo'`. Função
  `"9 - suprimentos".sup_epi_gestor(uid)` (`sup_pode_aprovar(uid) OR cargo em (...)`, casado por
  **nome** do cargo, não por id — resiliente a recriação de `sup_cargo`) é o gate único, usado por
  `app_me()` (campo `epi_gestor`, refletido em `supBlocksEpi()` no front) e por **todas** as RPCs de
  gestão de EPI (`sup_epi_fila_aprovacao`, `sup_epi_aprovar`, `sup_epi_rejeitar`,
  `sup_epi_troca_fila_aprovacao`, `sup_epi_troca_aprovar`, `sup_epi_troca_rejeitar`,
  `sup_epi_gestao_colaborador(es)`) — trocou o antigo `sup_pode_aprovar(uid)` só nelas. **Escopo é só
  EPI:** `sup_pode_aprovar` continua intocado pra Insumos/Equipamentos (Encarregado normal), não vira
  cargo-based ali.

### 5.4 Ferramentas (2026-09) — `// ===== FERRAMENTAS =====`
- **4ª área da home, estrutura própria** (Campo/Gestão/Almoxarifado — igual Insumos, não é uma aba
  dentro de Insumos): item reusável (trena, alicate, cone, escada, cadeira/banqueta, talha, cinto de
  segurança etc., ver §5.1) que se **empresta e devolve**, nunca se consome. `supBlocksFerramenta()`
  monta os 3 blocos; ids `ferramenta_*` em `SUP_ACTS`; estado `ferCat`/`ferCartS`.
  - **Campo:** `ferramenta_solicitar` (`supVFerramentaSolicitar`, catálogo `sup_ferramenta_catalogo` +
    `sup_ferramenta_solicitar`) e `ferramenta_pedidos` (`supVFerramentaPedidos` — 3 blocos na mesma
    tela: **estoque atual** com o colaborador via `sup_ferramenta_meu_estoque` + checkbox/qtd por item
    e botão **"Solicitar devolução"**; **devoluções em andamento** com o código de 4 dígitos
    (`sup_ferramenta_minhas_devolucoes`) e opção de cancelar; **histórico de solicitações**
    (`sup_ferramenta_minhas_solicitacoes`), com código de retirada quando `segregada`).
  - **Gestão:** `ferramenta_aprovar` (`supVFerramentaAprovar`, fila `sup_ferramenta_fila_aprovacao` +
    RPCs **compartilhadas** `sup_aprovar`/`sup_rejeitar` — mesma UI de ajuste de qtd/cancelamento de
    Insumos) e `ferramenta_painel` (reaproveita `supVPainel('sup_ferramenta_painel_multi')` — mesma
    função parametrizada do Painel de Insumos, incluindo o drill-down "quem tem" do §5.1).
  - **Almoxarifado:** `ferramenta_almox` = **Separar ferramenta** e `ferramenta_entregar` = **Entregar ferramenta
    (retirada)** (2026-11-26, sw v480; ambos `supVFerramentaAlmox(modo)`, fila `sup_ferramenta_fila_almoxarife` filtrada por status
    + `supAlmoxCard`/`supAlmoxWire` **reaproveitados como estão** — chamam `sup_segregar`/`sup_entregar`,
    que são agnósticas de material) e **`ferramenta_recebimento`** (`supVFerramentaRecebimento`, tela
    nova sem equivalente em Insumos: lista `sup_ferramenta_devolucao_fila_recebimento`, almoxarife
    digita o **código de 4 dígitos que o colaborador informa de viva voz** e confirma via
    `sup_ferramenta_devolucao_confirmar` — o código nunca é mostrado nessa tela, só na tela do
    colaborador, pra servir de prova de handoff físico).
- **Dois códigos, dois fluxos simétricos:** retirada usa `codigo_retirada` (padrão já existente de
  Insumos/EPI); devolução usa um `codigo` novo gerado por `sup_ferramenta_devolucao_solicitar` — em
  ambos os casos quem *recebe* fisicamente é quem digita o código pra confirmar (almoxarife entrega
  pedindo o código de retirada; almoxarife recebe pedindo o código de devolução).
- Tabelas novas: `sup_ferramenta_devolucao` (status `solicitada`/`confirmada`/`cancelada`, `codigo`,
  `colaborador_uuid`, `recebido_por`) e `sup_ferramenta_devolucao_item` (`material_id`, `quantidade`).
  Confirmar devolução grava um `sup_movimento` tipo **`devolucao`** negativo (zera o saldo do
  colaborador) — esse valor do enum existia desde sempre mas estava sem uso até este módulo.
- Notificações (`sup_trg_ferramenta_devolucao`, trigger AFTER INSERT/UPDATE em
  `sup_ferramenta_devolucao`): solicitar devolução avisa `almoxarife`+`admin`
  (`link='ferramenta_recebimento'`); confirmar avisa o colaborador (`link='ferramenta_pedidos'`).
- **Avisos da solicitação de ferramenta (corrigido 2026-11-26, `docs/migracao_sup_notif_ferramenta.sql`, só banco):**
  ferramenta usa a mesma `sup_solicitacao`, e o `sup_trg_solicitacao` mandava tudo como insumo ("Material a separar"
  p/ a área **insumo**, links `aprovar`/`almox`/`pedidos`). Agora, se a solicitação tem item `ferramenta`, os textos
  são de ferramenta, "Ferramenta a separar" vai p/ `sup_uuids_por_area('ferramenta')` e os links são
  `ferramenta_aprovar` / `ferramenta_almox` (= Separar ferramenta) / `ferramenta_pedidos`. ⚠️ O trigger virou
  **CONSTRAINT TRIGGER DEFERRABLE INITIALLY DEFERRED** (roda no fim da transação): o cabeçalho entra antes dos itens,
  então só no commit dá pra saber o tipo. Em teste E2E com rollback, use `set constraints all immediate` antes de
  conferir as `sup_notificacao` geradas.
- RPCs novas (todas `SECURITY DEFINER`, grants revisados — funções novas nascem com EXECUTE liberado
  pra `PUBLIC` por padrão do Postgres, teve que revogar+regrant `authenticated` explicitamente):
  `sup_ferramenta_catalogo`, `sup_ferramenta_solicitar`, `sup_ferramenta_minhas_solicitacoes`,
  `sup_ferramenta_meu_estoque`, `sup_ferramenta_devolucao_solicitar`, `sup_ferramenta_minhas_devolucoes`,
  `sup_ferramenta_devolucao_cancelar`, `sup_ferramenta_fila_aprovacao`, `sup_ferramenta_fila_almoxarife`,
  `sup_ferramenta_painel_multi`, `sup_ferramenta_devolucao_fila_recebimento`,
  `sup_ferramenta_devolucao_confirmar`.
- **Correção de navegação (2026-09-15) — Ferramentas reusa código de Insumos que assumia o contexto de
  Insumos:** (1) `supAlmoxWire` (fiação de segregar/entregar, compartilhada) recarregava fixo em
  `supVAlmox` (fila de **Insumos**) — na tela **Ferramentas › Separação e entrega** (hoje Separar/Entregar ferramenta), concluir uma
  segregação ou entrega **pulava pra fila de Insumos**. Agora `supAlmoxWire(refreshFn)` recebe a função
  de refresh (default `supVAlmox`; `supVFerramentaAlmox` passa a si mesma). (2) `supGoAct` (deep-link de
  notificação) setava `supAreaId='insumos'` pra qualquer act não-`eq_`/`epi_` — os acts `ferramenta_*`
  (devolução: `ferramenta_recebimento` p/ almoxarife, `ferramenta_pedidos` p/ colaborador) abriam a tela
  certa mas na **área Insumos** (botão voltar "‹ Insumos", voltava pra Insumos). Corrigido o prefixo
  `ferramenta_`→`'ferramenta'`. **Regra:** ao reusar `supAlmoxWire`/`supAcao` numa área nova (não-Insumos),
  passe sempre o refresh da própria área; e todo prefixo de act novo precisa entrar no mapeamento de
  `supAreaId` do `supGoAct`.

### 5.5 Baixas / Conferência (almoxarife)
- Consolida entregas por período p/ baixa no **SIENGE**, **por consórcio** (do perfil de quem retirou).
  RPCs: `sup_baixas_relatorio` (5 args, com `p_consorcio`), `sup_baixas_marcar`,
  `sup_epi_baixa_fila`/`_solicitar`/`_cancelar`, `sup_epi_minhas_baixas`.
- **Ferramentas passaram a entrar na baixa (2026-09-16, a pedido do usuário — reverte o fix anterior
  que as excluía).** `sup_baixas_relatorio` agora tem 3 CTEs: `ins` (`not m.ferramenta`), `fer`
  (`m.ferramenta`, `tipo='ferramenta'`, mesmo caminho `sup_solicitacao_item`) e `epi`; o filtro `bxTipo`
  ganhou a opção **"Só ferramentas"** e o "todos" virou "Insumos, ferramentas e EPIs". `sup_baixas_marcar`
  aceita `p_tipo='ferramenta'` (roteia pro mesmo `update sup_solicitacao_item` do insumo). Cada linha
  mostra um **pill de tipo** (📦/🔧/🦺).
- **Export XLSX (2026-09-16):** botão **⬇ XLSX** exporta a lista filtrada (o `bxUltimo` corrente) via
  helper genérico `exportarXlsx(nome,aba,aoa)` — carrega **SheetJS sob demanda** por `import()` do CDN
  oficial (`cdn.sheetjs.com/xlsx-0.20.3/package/xlsx.mjs`, cacheado em `_xlsxLib`); colunas
  Consórcio/Tipo/Código/Descrição/Tamanho/Unidade/Quantidade/Nº entregas/Status. Reutilizável por
  outras telas.

### 5.5.1 Controle › Itens em posse por colaborador (2026-11-11) — `// --- Controle › Itens em posse`
- 3ª seção da home do Almoxarifado, **🔎 Controle**, abaixo da Conferência. Card **"Itens em posse por
  colaborador"** (`supVControle`/`ctlRenderLista`/`ctlDetalhe`, `supCurrent='area'` → back volta p/ `supHome`).
  Objetivo: no **desligamento**, ver tudo que está com a pessoa e cobrar a devolução. **Só leitura.**
- Gate: área nova **`controle`** na mesma engrenagem (`sup_acesso_area`, ⚙️ admin no cabeçalho da seção,
  `ME.sup_areas.controle`). ⚠️ **`controle` NÃO entra em `sup_e_almox`** (a função passou a ignorar essa área),
  senão quem só pode consultar ganharia as ações de almoxarife (§5 "contrapartida").
- Lista: todos os perfis (inclui **inativos/desligados**, com data de `perfil.demissao`) + contagem por categoria;
  filtro "Só quem tem itens em posse" (padrão) / "Desligados com itens em posse" / "Todos" + busca.
- Detalhe (4 blocos): **Equipamentos** (`sup_termo` pendente/ativo — chip "Termo não aceito"/"Devolução
  solicitada"), **Ferramentas** e **Insumos** (`sup_saldo>0`, separados por `sup_material.ferramenta`; última
  retirada = último movimento positivo; ferramenta mostra devolução pendente de `sup_ferramenta_devolucao`),
  **EPI/Uniforme** (`sup_epi_entrega_item` sem `substituido_em`/`devolvido_em`; chip se há `sup_epi_baixa_pedido`
  solicitada/aguardando). Botão **⬇ Exportar lista (XLSX)** (`exportarXlsx`).
- RPCs (definer, gate `sup_tem_area(uid,'controle')` = admin ou área concedida): `app_sup_controle_colaboradores()`,
  `app_sup_controle_posse(p_uuid)`. Migração `docs/migracao_sup_controle_posse.sql` (também atualiza
  `app_sup_area_listar/_set`, `app_me` e `sup_e_almox`).

### 5.6 Cargos e cesta de EPI (admin) — `// --- tela: Cargos e cesta de EPI`
- ⚙️ **dentro de EPI / Uniforme** (`#supCfg` da barra, revelado em `supArea('epi')` p/ `ME.is_admin`) → `supAbrirConfig()`
  desenha `supCestaEm(#supView)`: cestas por cargo (`sup_cesta_*`, `sup_cargos_*`). Voltar → `supArea('epi')`. A mesma
  `supCestaEm` serve o QSMS › EPI › Cesta de EPI.
- **Removidos em 2026-12-27 (sw v667):** a ⚙️ da home (`#homeCfg`, era só um atalho para Administração › Colaboradores), a tela
  "Usuários" que ela abria antes e o código morto de equipes/membros. Acesso, cargo, aprovadores 1 e 2 e consórcio são
  editados só em **Administração › Colaboradores** (§29). As RPCs `sup_admin_usuarios`,
  `sup_admin_set_*`, `sup_admin_equipe_*` e `sup_admin_membro_*` seguem no banco, sem uso no app.
- Notificações de aprovação vão só aos aprovadores diretos (`sup_aprovadores_de`) — e, desde 2026-10,
  **só eles aprovam** (fila + aprovar/rejeitar, §5.0).

---

## 6. Frota — schema `"10 - Frotas"` · tela-hub `frota` (+ telas internas `condutor` / `frotas`)

Um público entra por **um só card** na home (🧰 Suporte › **🚗 Frota**, `data-go="frota"`). Fluxo
**(reformulado 2026-09, 3ª rodada)**: **Frotas** (`funcao='frotas'`/admin) cadastra a CNH do
colaborador → colaborador é avisado e **assina o termo de responsabilidade de condução** (assinatura
eletrônica, igual EPI) → ativo → colaborador **se vincula a um veículo disponível sozinho**
(self-service, tela **Veículos** do próprio Colaborador — não é mais o gestor quem faz isso).
Colaborador faz **checklist diário** (com botão de reportar problema embutido) e usa as
telas próprias de **Lavagem** e **Manutenção** — cada uma é histórico + ação, não só um formulário
avulso (ver §6.1). **Abastecimento foi removido por completo em 2026-10-14 (ver §6.5).** Frotas **agenda** a lavagem (data/horário/local) e o colaborador confirma a
execução depois. Problema reportado vira **solicitação de manutenção**: colaborador solicita →
gestor aprova → Frotas agenda (só a **data** — o custo não entra mais aqui) → **o colaborador (ou,
como reforço, a Frotas) dá baixa** quando busca o veículo no mecânico, informando o **custo final**
nesse momento (**5ª rodada, 2026-09** — antes só Frotas concluía, e o custo entrava errado na
agenda, antes de se saber o valor real). **Ao terminar de usar o veículo, o colaborador se
desvincula sozinho, liberando-o pra outra pessoa** — **não existe mais empréstimo como mecanismo
separado**: "emprestar" é simplesmente desvincular + a outra pessoa vincular (ver §6.1). Equipes,
ocorrência genérica, aluguel com histórico de reajuste e a etapa de treinamento de direção defensiva
(QSMS) **já haviam sido removidos por completo** numa rodada anterior (ver §6.3/§6.4 e "Tabelas"
abaixo). **Navegação (5ª rodada):** cada subtela mostra **um único botão de voltar** — a barra fixa
do topo (`#condBar`/`#frotasBar`, "‹ Frota") só aparece na tela-raiz de cada módulo; qualquer subtela
usa o próprio "‹ Voltar" contextual (ver §6.0).

### 6.0 Hub `frota` — `// ----- HUB da Frota` (~L4856)
- Estilo Suprimentos/Insumos: `frotaInit` → `frotaHome` renderiza **seções → botões**; `frotaBlocks()`
  monta as seções e o gate de cada uma (seção sem acesso **não aparece**, diferente do `supArea` que
  mostra bloqueada). `frotaInit` também busca `app_frota_meu_veiculo()` (→ `frotaMeuVeiculo`) **antes**
  de renderizar, pra decidir quais botões ficam habilitados:
  - **👤 Colaborador** (`on:true`, todo usuário): Minha CNH (só dados de CNH — não lista mais
    veículos nem lavagens, ver §6.1) · **Veículos** (vincular/desvincular a si mesmo, self-service,
    §6.1) · Checklist diário · **Manutenção** · **Lavagem** — **estes últimos 3
    ficam desabilitados** (`disabled`, opacidade reduzida) **enquanto `frotaMeuVeiculo` é `null`**
    (colaborador sem veículo vinculado não tem o que fazer neles). **Checklist diário
    também desabilita (6ª rodada) se `frotaMeuVeiculo.status==='manutencao'`** — flag
    `bloqueiaManutencao:true` no item; Manutenção e Lavagem continuam liberados nesse caso (ver §6.1
    "Cuidados" sobre o gate real ficar na RPC, não só aqui). Os botões de Manutenção/Lavagem
    **renomeados na 5ª rodada** (eram "Registrar problema (manutenção)"/"Solicitar lavagem" —
    ficaram genéricos porque agora abrem uma tela de histórico + ação, não só um formulário avulso,
    ver §6.1). **"Emprestar" não existe mais como ação própria.**
  - **🖊️ Gestor** (`ME.pode_aprovar||is_admin`): **Aprovar manutenções** (tela própria). *(O **Relatório**
    saiu daqui em 2026-09-15 → foi pra Equipe administrativa, pra ser controlado pela engrenagem.)*
  - **🏢 Equipe administrativa** (`is_admin || frota_admin` — **só admin + engrenagem**, 2026-09-16):
    Veículos · Condutores · Lavagens · Manutenções a agendar · **Relatório** (histórico/custos de
    acompanhamento, §6.2 — movido de Gestor em 2026-09-15 pra que quem for liberado na engrenagem veja).
    **O cargo `funcao='frotas'` NÃO é usado (não existe ninguém com ele) e foi tirado dos gates** `adm`
    (`frotaBlocks`) e `full` (`frotasRenderHome`), a pedido do usuário — o acesso à categoria inteira,
    incluindo o Relatório, vem **exclusivamente da engrenagem (+ admin)**.
    - **Engrenagem ⚙️ (2026-09-15, admin-only) — quem vê a Equipe administrativa:** no cabeçalho da seção
      (só pra `is_admin`), abre `frotaAdminGate()` (sub-view de `#frotaView`, back → `frotaHome`): lista os
      usuários ativos com busca e um checkbox por pessoa (`app_frota_admin_listar`/`app_frota_admin_set`,
      admin-only). Marca o flag **`perfil.frota_admin`** (exposto no `ME` pelo `app_me`). **Só o admin
      aparece travado** ("acesso pelo cargo" = `funcao='admin'`); todos os outros têm checkbox
      **destravável** — inclusive quem já é `frota_admin` (antes `acesso_pelo_cargo` incluía `frotas` e o
      próprio `frota_admin`, o que travava a concessão e impedia revogar; corrigido 2026-09-16). **O backend
      acompanha:** as RPCs `app_frota_*` gateadas incluem `or coalesce(frota_admin,false)` (o `funcao='frotas'`
      segue tolerado no SQL por ser inócuo, mas não concede nada na prática). **Regra:** RPC nova de Equipe
      administrativa deve incluir `frota_admin` no gate.
- **`frotaOpen(id)` é um roteador** — não duplica render. Seta um alvo e chama `irPara`:
  - ações de Colaborador → `condTarget={sub,act}` + `irPara('condutor')`; `condInit` consome o alvo
    depois do load (`condGoTarget`). Ação que precisa de veículo (`situacao`/
    `manutencao`/`lavagem`) sem `condMeuVeiculo` → `toast` (segunda trava, além do botão desabilitado
    no hub). `veiculos_meu`→`condSub='veiculos'` (tela self-service, §6.1); "Minha CNH" sempre cai na
    home do condutor. **`manutencao` (5ª rodada, renomeado de `ocorrencia` — nome antigo remontava a
    um conceito já removido) → `condSub='manutencao'`** (a tela de histórico, não mais direto no
    formulário de reportar problema).
  - Gestor/Admin → `frotasTarget` (`'condutores'|'painel'|'lavagem_fila'|'manutencao_fila'|
    'manutencao_aprovar'`) + `irPara('frotas')`; `frotasInit` consome. **"Histórico" não é mais um
    alvo direto** — só se chega lá de dentro de Relatório ou do Detalhe de um veículo (§6.2).
- **Uma barra, um botão de voltar por tela (5ª rodada):** cada subtela de `condutor`/`frotas` já
  renderizava seu próprio "‹ Voltar" contextual (ex.: de Vínculo volta pro Detalhe do veículo, não
  pro hub) — mas a barra fixa do topo (`#condBar`/`#frotasBar`, "‹ Frota") **também** ficava visível
  o tempo todo, então toda subtela mostrava **dois** jeitos de voltar (um pro hub, sempre; outro
  contextual). `condSetBar()`/`frotasSetBar()` (chamadas no topo de `condRender`/`frotasRender`)
  escondem a barra fixa sempre que `condSub`/`frotasSub !== 'home'` — só a tela-raiz de cada módulo
  (onde não há "‹ Voltar" próprio) continua mostrando "‹ Frota". Deep-links de notificação
  (`supGoAct`, §7) apontam pra `condutor`/`frotas` com o alvo certo já setado (ex.:
  `frota_lavagem_agendar` → `frotasTarget='lavagem_fila'`; **`frota_minhas_lavagens`/
  `frota_manutencao` (5ª rodada) → `condTarget={sub:'lavagem'|'manutencao',...}`, antes caíam sem
  alvo na home do condutor (CNH), não na tela relevante**).

### 6.1 Condutor — `// condutor/frotas` (~L4275) · tela `condutor`
- **Ciclo de status (reformulado 2026-09)** (`frota_condutor.status`): o **gestor de frota cadastra
  a CNH** (não é mais autocadastro) → `termo_pendente` → colaborador **assina o termo de
  responsabilidade** → `ativo`. Os status `pendente`/`apto`/`reprovado` continuam **válidos no
  `CHECK`** só por compatibilidade com histórico — nenhuma RPC nova os produz. Os 5 condutores reais
  que existiam antes desta mudança (2 `apto`, 3 `ativo`) foram migrados uma vez pra `termo_pendente`
  e notificados a assinar — **nenhum condutor jamais tinha assinado nada antes**, o termo é documento
  novo (decisão registrada aqui: se a intenção era só cobrir daqui pra frente, os 3 que já eram
  `ativo` precisam ser revertidos manualmente).
- **Cadastro pelo gestor:** tela **Frotas › Condutores** (`frotasRenderCondutores`, §6.2) lista
  **todos os colaboradores** (`app_frota_usuarios_completo()`, não só quem já tem CNH) com busca e
  filtros (Todos/Sem CNH/Termo pendente/Ativo/Isento). Clicar abre `frotasRenderCondutorCadastro` →
  `app_frota_condutor_cadastrar(p_uid, p_cnh_numero, p_cnh_categoria, p_cnh_validade, p_cnh_foto)`
  (`funcao in ('frotas','admin')`) — cadastra **ou atualiza** a CNH de qualquer colaborador, sempre
  deixando `status='termo_pendente'` e emitindo um **termo novo** (cancela qualquer termo pendente
  anterior primeiro, pra não acumular). **Isento:** tick `perfil.frota_isento` (`app_frota_isentar`,
  mesmo gate) — marca quem nunca vai dirigir, some da contagem "Sem CNH" sem precisar de linha em
  `frota_condutor`. Foto continua opcional, via `uploadFoto2(...,'cnh')` → bucket `fotos-campo`
  (**mesmo bucket público das fotos de campo** — sem storage dedicado/privado para CNH).
  **Anexo aceita PDF além de foto (2026-09-17):** os dois pickers de CNH (gestor `frcFoto` e
  colaborador `condfFoto`) usam `fotoPickHtml(...,{pdf:true})` — ganham um 3º botão **📄 PDF**
  (`accept="application/pdf"`) ao lado de Câmera/Galeria. O `fotoPickHtml`/`wireFotoPick`/`uploadFoto2`
  passaram a ser genéricos: PDF **não** é comprimido (imagem segue via `comprimirGeral`), mostra
  "📄 PDF anexado" no lugar do preview `<img>`, e sobe como `.pdf`/`application/pdf` (helper
  `foto2EhPdf`); a exibição já era **link** ("Ver foto da CNH"), então abre PDF ou imagem igual. O
  bucket `fotos-campo` teve `application/pdf` **adicionado ao `allowed_mime_types`** (antes só
  jpeg/png/webp). `opts.pdf` é opcional → todos os outros forms que usam `fotoPickHtml` seguem só-imagem.
- **Autoatualização (colaborador):** `condRenderCadastro`/`condSalvarCnh` agora só serve pra
  **atualizar** CNH já cadastrada (ex.: renovou) — `app_condutor_atualizar_cnh`, mesma assinatura de
  antes. Também reabre o termo (novo `termo_pendente` + termo novo) — qualquer mudança de CNH exige
  reassinar. **Não existe mais autocadastro inicial** (`app_condutor_solicitar` continua definida no
  banco, mas nada no frontend chama — o ponto de entrada agora é sempre o gestor).
- **Histórico da CNH:** as duas RPCs acima **também** inserem uma linha em
  `frota_condutor_cnh_historico` a cada chamada (1ª vez ou atualização) — tabela **append-only**,
  nunca `UPDATE`, mesmo padrão do histórico de aluguel (§6.2). Ganhou a coluna **`atualizado_por`**
  (2026-09) — antes só o próprio colaborador escrevia aqui, agora pode ser o gestor de frota; sem essa
  coluna não dava pra saber quem de fato registrou aquela versão. `app_condutor_cnh_historico()`
  devolve o histórico do próprio condutor (`condRenderCnhHistorico`, botão "Histórico" ao lado de
  "Atualizar CNH"). Condutores que já existiam antes desta RPC existir foram **migrados uma vez** (uma
  linha inicial com os dados atuais de `frota_condutor` no momento da migração) — não há como
  reconstruir atualizações anteriores a isso.
- **Termo de responsabilidade de condução** (tabela nova `frota_termo`, 1 linha por
  cadastro/atualização de CNH — nunca `UPDATE` de conteúdo, só de `status`): PDF via o mesmo overlay
  `#relatorio`/`REL_CSS` dos loggers/equipamento (`frotaTermoVer`/`frotaTermoHtml`), com **assinatura
  eletrônica em canvas** (não é só clique como o termo de equipamento, §5.2) — reaproveita
  `epiSigInit`/`epiCanvasBlob`/`epiUpload` da retirada de EPI **como estão**, sem duplicar a lógica de
  captura. Vermelho/verde igual ao termo de equipamento (`TERMO_CSS`, compartilhado). **Conteúdo do
  termo (2026-09-15):** além da declaração geral (a)-(e), a seção "Termo" lista as **17 normas de
  utilização de veículos** da empresa (`FROTA_TERMO_NORMAS`, const no frontend — texto legal, não vem do
  banco) + uma linha de "declaro ter lido e concordo". Os itens 14 e 16 da lista original do usuário eram
  idênticos → mantido só uma vez. `condIrTermo`
  (banner "Minha CNH") abre pra assinar; `condIrTermoVer`/`frCondVerTermo` abrem read-only
  (`canSign=false`) — condutor já ativo, ou gestor conferindo. `app_frota_termo_ver(p_termo_id)` gate:
  o próprio condutor, ou `funcao in ('frotas','admin','aprovador')`. `app_frota_termo_assinar(p_termo_id,
  p_assinatura)`: só o próprio condutor, só termo `pendente` — grava `assinatura_path`, `assinado_em`,
  e **atualiza `frota_condutor.status='ativo'`** (é essa `UPDATE` que dispara a notificação "está
  ATIVO", via trigger — mesma mecânica de antes, só a causa mudou de "treinamento confirmado" pra
  "termo assinado"). Reaproveita a coluna `treinamento_confirmado_em` pra guardar o timestamp da
  assinatura — nome ficou desatualizado (era específico de treinamento), não valeu a pena renomear
  só por isso.
  **27/11/2026:** saiu a frase do Manual de Instruções. Termos assinados antes continuam imprimindo a frase (`frotaTermoNormas`: sem "_termo_frota_v2" no arquivo da assinatura).
- **Ver a foto/PDF da CNH:** `condRenderHome` mostra link "Ver foto da CNH" (`SBASE+cnh_foto`) pro
  próprio condutor quando `condData.cnh_foto` existe. **Do lado do gestor (2026-09-23):**
  `frotasRenderCondutorCadastro` ganhou o mesmo link ("ver CNH", ao lado de "ver termo") — antes
  `app_frota_usuarios_completo()` não devolvia `cnh_foto`, então o gestor só via número/categoria/
  validade em texto e não conseguia conferir o arquivo anexado sem entrar como o próprio condutor;
  a RPC agora devolve `cnh_foto` também. Mesmo helper `fotoURL(p)` (=`SBASE+p`) dos dois lados.
- **Alerta de vencimento:** `app_condutor_meu` retorna `cnh_vencendo` (validade ≤ hoje+30) **e**
  `cnh_dias_para_vencer` (`cnh_validade - current_date`, pode ser negativo se já venceu). Exibido
  como banner (com a contagem de dias) em `condRenderHome` quando `status==='ativo'`, e como
  texto ao lado da validade sempre que a CNH existe.
- **Checklist diário, problema (manutenção), lavagem — todos no ÚNICO veículo
  vinculado ao colaborador (reformulado 2026-09, 3ª rodada; abastecimento removido 2026-10-14):** `condMeuVeiculo` =
  `app_frota_meu_veiculo()` (objeto único ou `null` — **substitui** o antigo `condVeiculos`/lista;
  desde que um vínculo só pode existir por vez por pessoa, não faz mais sentido escolher entre
  vários). Mesmo formato de antes (`id,placa,modelo,tipo,km_atual,status,consorcio,
  ultima_lavagem_em,lavagem_atrasada`), só que **um objeto, não array** — todas as 4 telas abaixo
  usam esse veículo direto, **sem seletor de placa** (não existe mais `condRenderPick`/
  `condVeiculoSel` — ficaram sem sentido com 1 veículo só por pessoa).
  - **Checklist** (`condRenderSituacao`/`condSalvarSituacao` → `app_frota_situacao_salvar`, tabela
    `frota_checklist_situacao`, itens do checklist em linhas label+checkbox alinhadas dentro de um
    cartão único; campo "Observações" vai pro mesmo `p_avarias` da RPC) ganhou um botão **"🔧
    Encontrou um problema? Registrar"** que leva direto pra `condSub='ocorrencia'` (o formulário de
    manutenção, ver abaixo) — checklist e problema são passos separados, mas o segundo é um atalho
    de dentro do primeiro. **Itens começam desmarcados (5ª rodada)** — antes vinham todos pré-`checked`,
    então "tudo OK" era o estado inicial mesmo sem o colaborador de fato ter olhado cada item; agora
    é preciso marcar item por item pra registrar `p_status='ok'` de verdade. **Até 6 fotos opcionais
    (2026-09-28)** — antes só `sitfFoto1`; `app_frota_situacao_salvar` ganhou `p_foto2..p_foto6 text
    default null` **no fim da assinatura** (aditivo — não removeu/renomeou `p_fotos text[]`
    existente) e monta o array final com `coalesce(p_fotos,'{}') || array_remove(array[p_foto2..6],
    null)`. Mesmo assim, como Postgres/PostgREST tratam qualquer mudança na lista de parâmetros
    como um **overload novo** mesmo só acrescentando opcionais no fim (não é um "replace" de
    verdade), foi preciso **dropar explicitamente a assinatura antiga de 14 parâmetros** depois de
    criar a nova de 19 — confirmado ao vivo que não sobrou overload ambíguo e que chamadas no
    formato antigo (14 params) continuam resolvendo normal contra a função nova.
  - **Checklist por faces + supervisão + manutenção automática (2026-10-15, sw v250):** o checklist ganhou
    robustez. Mantém os **itens de segurança** (6 toggles) e acrescenta uma seção **"Faces do veículo"** com
    **9 faces** (`FR_FACES`: capô, dianteira, lat. esq./dir. dianteira, lat. esq./dir. traseira, teto, traseira,
    **motor**) — cada face com **foto obrigatória** + toggle **"Tem ocorrência?"** + descrição (obrigatória quando há
    ocorrência). Nova coluna **`frota_checklist_situacao.faces jsonb`** (array `{face,label,foto,ocorrencia,descricao}`).
    `app_frota_situacao_salvar` recriado (⚠️ §0.6: assinatura de 20 params **dropada**; nova com **`p_faces jsonb`**)
    e agora, se houver ≥1 face com ocorrência, **insere UMA `frota_manutencao`** (status `pendente`, `tipo_problema='checklist'`
    — valor **adicionado ao CHECK** `frota_manutencao_tipo_problema_check`) com `servico_solicitado` juntando as faces +
    descrições e `fotos_antes` = fotos das ocorrências → cai na fila do responsável de frotas. ⚠️ **O checklist deixou de ser
    offline-first** (`condSalvarSituacao` agora é **online**: sobe as 9 fotos, monta `p_faces` com os paths e chama a RPC;
    falha pede conexão) — o peso de 9 fotos + tecer paths no jsonb não cabia na fila offline. O botão/atalho "Registrar
    problema" de dentro do checklist saiu (as ocorrências por face o substituem). As 6 fotos genéricas também saíram (as faces
    cobrem).
  - **Supervisão de checklists da equipe (2026-10-15):** novo card **📋 "Checklists da equipe"** no hub (bloco **Gestor**,
    visível a **aprovador OU admin OU responsável de frotas** — `frotaBlocks` ganhou `on` por ação + bloco `on=gestor||adm`;
    `frotaOpen`→`frotasTarget='chk_equipe'`). Tela `chk_equipe` (`frotasRenderChkEquipe`): **matriz veículo × últimos N dias**
    (7/15/30) com ✓ feito · ⚠ feito com ocorrência · ✕ não fez; toque numa célula abre o **detalhe** (`chk_detalhe`/
    `frotasRenderChkDetalhe` — itens, observações e faces com foto/descrição). **Escopo:** RPC `app_frota_checklist_supervisao(p_dias)`
    — admin/`frota_admin` veem **todos** os veículos com vínculo ativo; o **aprovador** vê só os veículos cujo condutor atual o
    tem como `aprovador_uuid`/`aprovador2_uuid`. Detalhe por `app_frota_checklist_detalhe(p_id)` (gated: admin/frotas, aprovador
    do autor, ou o próprio). Ambas definer, `authenticated`. Validado E2E (admin 11 linhas, aprovador 2, detalhe ok).
  - **Manutenção** (`condRenderManutencao`, `condSub='manutencao'`, **tela própria desde a 5ª
    rodada** — antes o botão do hub ia direto pro formulário de reportar problema, sem nenhum
    histórico visível): lista tudo que o colaborador já reportou (`app_frota_minhas_manutencoes()`,
    nova — não existia forma alguma do colaborador ver suas próprias manutenções antes disso) com
    status (`pendente→aprovado/reprovado→agendado→concluido`) e um botão **"🔧 Reportar problema"**
    que abre o formulário (`condRenderOcorrencia`, sem mudança de conteúdo): tipo do problema
    (`TIPO_PROBLEMA`: pneu furado/freio/motor/elétrica/suspensão/bateria/ar-condicionado/
    vidro-retrovisor/outro), detalhamento + **foto obrigatória**, **sem campo de valor** (o custo só
    entra na conclusão, não na solicitação nem no agendamento — ver abaixo) →
    `app_frota_manutencao_solicitar(p_veiculo_id,p_tipo_problema,p_servico_solicitado,
    p_fotos_antes[])`, grava com `status='pendente'`; ao salvar volta pra `condSub='manutencao'`
    (a lista), não mais pra "Minha CNH". **Dar baixa (`condSub='manutencao_concluir'`, 5ª rodada —
    faltava por completo antes): quando a manutenção está `agendado`**, a lista mostra "Registrar
    conclusão" → data de liberação + **custo final** (opcional) + foto opcional →
    `app_frota_manutencao_concluir(p_id,p_data_liberacao,p_fotos_conclusao,p_orcamento_valor)`.
    **É o próprio colaborador quem dá baixa agora** (foi ele quem foi buscar o carro no mecânico) —
    a RPC aceita `v_id=reportado_por` **ou** `funcao in ('frotas','admin')` (Frotas mantém um
    caminho de reforço em Painel › Manutenções, ver §6.2). Ao concluir, `frota_veiculo.status`
    volta de `manutencao` pra `em_uso` (se ainda tiver vínculo aberto) ou `disponivel`.
  - **Lavagem** (`condRenderLavagem`, `condSub='lavagem'`, **tela própria desde a 5ª rodada** —
    mesmo motivo da Manutenção acima): lista o histórico completo (`app_frota_minhas_lavagens()`)
    com status (`solicitada→agendada→realizada|cancelada`) e um botão **"Solicitar lavagem"**
    (`app_frota_lavagem_solicitar(p_veiculo_id)`, sem formulário) — **escondido se já existir uma
    solicitação em aberto** (`solicitada` ou `agendada`), pra evitar solicitação duplicada por
    engano. Frotas agenda (data/horário/local, ver §6.2) e notifica; o item `agendada` na lista
    ganha um botão **"Já levei — confirmar lavagem"** (`condRenderLavagemRealizar` →
    `app_frota_lavagem_realizar(p_id,p_valor,p_foto)`, valor/foto opcionais) que fecha o ciclo e
    volta pra `condSub='lavagem'` (antes voltava pra "Minha CNH", que também mostrava essa lista
    embutida — **removida de lá na 5ª rodada**, CNH agora só mostra dados de CNH). Tabela
    `frota_lavagem` tem `solicitado_em/agendado_por/data_agendada/horario_agendado/local_agendado/
    realizado_em` — as colunas `data`/`valor`/`foto` significam "da execução", só preenchidas no
    fim do ciclo.
  - **`p_consorcio` não é escolhido na tela** — vem direto de `v.consorcio` (o veículo,
    obrigatoriamente vinculado a um consórcio desde o cadastro em Frotas, §6.2).
  - **Abastecimento removido (2026-10-14):** a tela de abastecimento do colaborador (`condRenderAbastecimento`/
    `condSalvarAbastecimento`), a lista fixa `COMBUSTIVEIS` (Etanol/Diesel/Arla) e a tabela/RPC do
    banco saíram por completo (ver §6.5). `situacao` segue como ação offline que precisa de veículo.
  - **Online-only (2026-10-15):** checklist/situação **deixou de ser offline-first** quando ganhou as faces
    (9 fotos + `p_faces` jsonb com os paths — não cabia na fila). `condSalvarSituacao` agora sobe as fotos e chama a
    RPC direto. **Problema/manutenção e lavagem** sempre foram online-only. (Histórico: antes `condSalvarSituacao` usava
    `enviarOuEnfileirar` com `fotosArray:['p_fotos']`.)
  - **Alerta de lavagem atrasada** (`v.lavagem_atrasada`, banner no card do veículo): calculado **na
    leitura**, sem job/cron — última lavagem `realizada` (ou a data de início do vínculo, se nunca
    lavou) ≤ hoje − 30 dias. Mesmo padrão de `cnh_vencendo` em `app_condutor_meu`.
  - **Quem pode agir num veículo agora** é decidido por `"10 - Frotas".condutor_tem_veiculo(uid,
    veiculo_id)` (reaproveitada em `app_frota_meu_veiculo`,
    `app_frota_manutencao_solicitar` e `app_frota_lavagem_solicitar`) — **simplificada nesta rodada**
    pra checar só **vínculo aberto** (`frota_veiculo_vinculo`, `desvinculado_em is null`); a
    cláusula de empréstimo-ativo foi removida (empréstimo não existe mais como mecanismo separado,
    ver "Vincular/desvincular" abaixo). Checklist continua **sem checagem de vínculo** no backend (só
    o frontend já auto-seleciona `condMeuVeiculo`). `app_frota_manutencao_solicitar`/
    `app_frota_lavagem_solicitar` também aceitam `funcao in ('frotas','admin')` **sem** precisar de
    vínculo (Frotas solicita em qualquer um). **Checklist passou a recusar se
    `frota_veiculo.status='manutencao'` (6ª rodada)** — o veículo não está fisicamente com o
    colaborador nesse estado; o hub também desabilita o botão nesse caso (ver §6.0), mas quem
    garante de verdade é a RPC (deep-link de notificação passa por cima do botão desabilitado).
- **Vincular/desvincular — self-service, substitui empréstimo (reformulado 2026-09, 3ª rodada):**
  tela **Veículos** do Colaborador (`condRenderVeiculos`, `condSub='veiculos'`). **Um veículo só
  pode ter um vínculo aberto por vez, e uma pessoa só pode estar vinculada a um veículo por vez**
  (2 índices únicos parciais em `frota_veiculo_vinculo` — `where desvinculado_em is null` — impedem
  o contrário no banco, não só na RPC). Sem vínculo: `app_frota_veiculos_disponiveis()` lista os
  veículos com `status='disponivel'`; **"Vincular"** chama `app_frota_veiculo_vincular_me(p_veiculo_id)`
  (recusa se o colaborador não estiver `ativo`, ou se o veículo não estiver `disponivel`) — sem
  aprovação, é **imediato**. Com vínculo: mostra o veículo + **"Desvincular"**
  (`app_frota_veiculo_desvincular_me()`) — some o vínculo e o veículo volta a `disponivel`. **Ambas
  as RPCs também fazem o `UPDATE` de `frota_veiculo.status`** (`disponivel⇄em_uso`) como efeito
  colateral do vínculo — não é um campo escolhido à parte. **"Emprestar" não existe mais como ação
  própria** — pra passar o veículo adiante, a pessoa A se desvincula e a pessoa B se vincula; é o
  mesmo mecanismo, só que em dois passos de duas pessoas diferentes, o que também simplificou
  bastante a superfície (nada de status `ativo`/aguardando devolução paralelo ao vínculo). A tabela
  `frota_emprestimo` (1 linha real, histórica) **foi mantida, só ficou sem interface** — ver
  "Tabelas" abaixo.
- **Estado:** `condSub, condMeuVeiculo, condData, condMinhasLavagens, condLavagemSel,
  condManutencoes, condManutencaoSel`. **`condMinhasLavagens`/`condManutencoes` viraram lazy (5ª
  rodada)** — antes `condMinhasLavagens` era buscado junto com `condMeuVeiculo` em **todo** load do
  Condutor (mesmo em telas que não usavam); agora só `condRenderLavagem`/`condRenderManutencao`
  buscam, no momento em que a tela abre — uma chamada a menos em cada navegação que não precisa
  desse dado.

### 6.2 Frotas — `// condutor/frotas` (~L4446) · tela `frotas`
- **`app_frota_veiculos_listar()` virou admin-only nesta rodada** (`frotas`/admin — antes um
  colaborador comum também conseguia chamar e recebia uma lista enxuta "designada a ele"; isso saiu
  de cena com o self-service de vínculo, §6.1). Quem cai na tela `frotas` sem ser `full`
  (`ME.funcao==='frotas'||ME.is_admin` — ex.: clicando num link de notificação antigo) vê uma
  mensagem genérica encaminhando pra Colaborador/Gestor; `frotasRender` busca o veículo-lista com
  `try/catch` silencioso (`frotasVeiculos=[]` em caso de erro de permissão) pra não quebrar a tela
  nesse caso.
- **Veículos, com filtro no topo e card enxuto (redesenhado 2026-09, 3ª rodada):** a lista
  (`frotasRenderHome`) ganhou filtro por **tipo** (`select` de `TIPOS_VEICULO`) e por **nome do
  condutor vinculado** (busca livre, `_matNorm`, client-side sobre `frotasVeiculos` já carregado —
  sem RPC nova). O card do veículo foi enxugado (placa, status em badge colorido — ver
  `STATUS_VEICULO_LABEL` —, modelo/ano/km, tipo, vinculado/lavagem) e ganhou **um único botão "Ver
  detalhes"** — Editar, Vincular/desvincular, Histórico, Relatório e Devolver à locadora, que antes
  eram 5 botões espremidos no card, **agora moram dentro do Detalhe** (ver abaixo). **Removidas as 3
  seções-atalho abaixo da lista (5ª rodada)** — "Condutores"/"Lavagens a agendar"/"Manutenções a
  agendar" apareciam aqui *e* como botões próprios no hub (§6.0); mesma ação, dois caminhos —
  ficaram só no hub, essa tela agora é só a lista de veículos + cadastro.
- **Veículo, radicalmente simplificado (2026-09):** `frotasRenderVeiculoEdit`/`frotasSalvarVeiculo`
  → `app_frota_veiculo_salvar` (18 params — **caiu de 23**: fora `uso_tipo`/`equipe_id`/
  `condutor_exclusivo_id`/`p_valor_aluguel`). **Foco só em cadastro/lista** — vínculo com pessoa
  virou tela própria (ver "Vincular/desvincular" abaixo), "Equipes" e "Painel"/"Condutores" saíram
  do submenu de Veículos.
  - **`tipo` agora é uma lista fechada de 9 categorias reais de obra** (`TIPOS_VEICULO`, `CHECK`
    `frota_veiculo_tipo_check` no banco): administrativo, basculante tipo toco c/ cabine
    suplementar, retroescavadeira 4x4 c/ concha de 45cm, caminhão pipa, caminhão vácuo, utilitário
    pick-up especial, utilitário pick-up simples, van 10 passageiros, caminhão carroceria 3/4 ou VUC
    c/ cabine suplementar — **substitui** a lista genérica antiga (picape/hatch/sedã/SUV/...). O
    único veículo real (`picape`) foi migrado pra `pickup_simples` na troca.
  - **`centro_custo` é um `select` fechado** (`CENTROS_CUSTO_FROTA`, `[código Nível 4, descrição Nível 3]`
    — ex. `['01.001.007.002','GESTÃO DO PROJETO']`). **A regra é usar o código completo do item
    "Equipamentos" (Nível 4), mas mostrar a descrição do pai (Nível 3)** — o Nível 4 quase sempre se chama
    só "EQUIPAMENTOS", não identifica nada sozinho. Lista fixa no frontend, sem `CHECK` no banco (mudar a
    lista de centros de custo não exige migração). **Reduzida de 33 → 16 opções pelo usuário (2026-09-15)**
    — subconjunto das frentes que de fato usam veículo; um veículo com `centro_custo` fora da lista nova só
    exibe o código cru (`labelOf` degrada graciosamente), sem quebrar. O único veículo real teve o
    `centro_custo` antigo (texto livre "4.2.8", formato incompatível) **zerado** na migração — precisa ser
    reaberto e salvo de novo com o valor certo do dropdown.
  - **`tipo_combustivel` (dropdown `#fvfCombustivel`, `COMBUSTIVEIS_VEICULO`):** lista atualizada para
    **Etanol / Diesel / Outros** (2026-09-16) — **substitui** Flex/Gasolina/Diesel/Outros. Sem `CHECK` no
    banco; veículo com valor antigo (`flex`/`gasolina`) só exibe o código cru via `labelOf` até ser
    reaberto e salvo.
  - **`consorcio` (dropdown `#fvfConsorcio`, obrigatório):** mostra os **nomes** dos consórcios —
    **Águas Integradas** (valor `ZA1004`) e **Eficiência Hídrica** (valor `ZA0200`) — 2026-09-15. O
    **valor gravado continua o código `ZA1004`/`ZA0200`** (todo o resto do app filtra por ZA), só o rótulo
    do dropdown mudou. O relatório do veículo ainda exibe o código cru em `Consórcio` (não pedido mudar).
  - **Aluguel removido, só sobra o campo `contrato_numero`** (já existia) — pra vincular ao contrato
    de locação existente. **`app_frota_veiculo_aluguel_reajustar`/`_historico` foram apagados** (a
    tabela `frota_veiculo_aluguel_historico`, com 1 linha real de reajuste, **foi mantida** — só
    ficou desconectada da UI, não tinha por que apagar dado financeiro real).
  - `consorcio` continua **obrigatório** (`ZA1004`/`ZA0200`, validado na RPC e no banco).
  - **`p_fotos` (até 3, `fvfFoto1/2/3` + `wireFotoPick`) e `p_km_inicial`** — sem mudança: `fotos` é
    `coalesce`ado na edição (substitui todas se enviar algo novo); `km_inicial` só gravado na
    criação. **Devolução à locadora virou tela própria** (`frotasRenderVeiculoDevolver`,
    `frotasSub='veiculo_devolver'`, 6ª rodada — antes era `confirm()`+`prompt()` nativos); RPC
    `app_frota_veiculo_devolver` sem mudança.
- **Detalhe do veículo** (`frotasRenderVeiculoDetalhe`, `frotasSub='veiculo_detalhe'`, **novo
  2026-09, 3ª rodada** — abre a partir do botão "Ver detalhes" da lista): identificação/locação/km +
  seção **Vínculo** (mostra quem está vinculado, se alguém, com botão pra gerenciar) + botões
  **Editar** (`veiculo_edit`, mesma tela de sempre), **Histórico** (pré-preenchido com este veículo,
  `frHistBackTo='veiculo_detalhe'` pra o "‹ Voltar" saber pra onde retornar), **Relatório** (mesmo
  overlay de sempre) e **Devolver à locadora** (se ainda não devolvido — tela própria desde a 6ª
  rodada, ver abaixo). É o único lugar de onde se
  chega em "Vincular/desvincular" agora — não tem mais atalho direto no card da lista.
- **Vincular/desvincular — visão admin** (`frotasRenderVinculo`, alcançável só pelo Detalhe do
  veículo acima): **desde o self-service de §6.1, é principalmente um mecanismo de exceção** (o
  colaborador normalmente se vincula/desvincula sozinho) — mas continua existindo pra Frotas
  corrigir situações (colaborador esqueceu de se desvincular, precisa reatribuir manualmente etc.).
  Mostra quem está vinculado com botão **Desvincular** (`app_frota_veiculo_desvincular(p_vinculo_id)`)
  — só aparece o formulário de **Vincular** (4ª rodada: **dropdown de colaboradores `ativo`**,
  `frotasCarregarColaboradores()`/`app_frota_usuarios_completo` — não mais campo de e-mail livre;
  manda o `id` do `<option>` direto como `p_condutor_id`, sem round-trip por `app_perfil_por_email`)
  quando o veículo **não** tem ninguém vinculado (desde a 3ª rodada, só dá pra ter **um** vínculo
  aberto por vez, não mais vários — ver §6.1; as duas RPCs também recusam com mensagem clara se o
  veículo já estiver ocupado ou a pessoa já vinculada em outro lugar, e fazem o mesmo `UPDATE` de
  `status` que a versão self-service). **Fotos na entrega (2026-09-28, opcional, até 3):**
  `frota_veiculo_vinculo` ganhou coluna nova `fotos text[]`; `app_frota_veiculo_vincular` ganhou
  `p_fotos text[] default null` **no fim** da assinatura (mesmo cuidado do checklist acima — a
  assinatura antiga de 2 parâmetros foi dropada explicitamente depois de criar a de 3, pra não
  sobrar overload ambíguo). Fotos sobem via `uploadFoto2`/`Promise.all` antes de chamar a RPC (não
  passa pela fila offline — essa tela já é admin/online-only).
- **Histórico** (`frotasRenderHistorico`, alcançável pelo Detalhe do veículo **ou** de dentro de
  Relatório, ver abaixo — `frHistBackTo` guarda de onde veio pro "‹ Voltar" certo): busca por
  **veículo** (dropdown) ou por **colaborador** (4ª rodada: **dropdown de todos os colaboradores**,
  sem filtro de status — histórico pode envolver gente já inativa/reprovada; antes era campo de
  e-mail livre + `app_perfil_por_email`), com filtro de período —
  `app_frota_historico_veiculo(p_veiculo_id,p_data_ini,p_data_fim)` /
  `app_frota_historico_condutor(p_condutor_id,p_data_ini,p_data_fim)`. Cada uma junta, numa timeline
  só ordenada por data: vínculo/desvínculo, checklist (com status/km/avarias) e manutenção
  solicitada — **mais empréstimo/devolução histórico**, se o veículo tiver algum registro de antes
  da remoção do mecanismo (§6.1) — é a tela que responde "quem estava com esse veículo em tal data"
  ou "por quais veículos essa pessoa já passou", útil pra investigar sinistro (ver também "Registro
  de checklist" abaixo).
- **Registro de checklist / linha do tempo pra sinistro:** não é uma tela separada — é o próprio
  **Histórico** acima, filtrado por veículo: cada checklist (`frota_checklist_situacao`) aparece na
  timeline com status (`ok`/`com_pendencia`), km e avarias, ao lado de vínculos/empréstimos/
  manutenções do mesmo período — dá pra reconstruir "quem estava com o carro, em que km, com que
  problema reportado" num intervalo de datas.
- **Lavagens** (ex-"Lavagens a agendar", `frotasRenderLavagemFila` → `app_frota_lavagem_fila_agendar()`, lista
  `status='solicitada'`) → **Agendar** (`frotasRenderLavagemAgendar` → `app_frota_lavagem_agendar(
  p_id,p_data,p_horario,p_local)`, data e local obrigatórios) — dispara notificação pro colaborador
  (`link='frota_minhas_lavagens'`) com data/horário/local pra ele ir até o ponto de lavagem.
  Desde 2026-12-27 (sw v680) a mesma tela mostra as **agendadas** (com **Reagendar** → `app_frota_lavagem_reagendar(p_id,p_data,
  p_horario,p_local)` e **Cancelar** → `app_frota_lavagem_cancelar(p_id)`, que também serve para pedido ainda sem data) e o
  **histórico** das concluídas e canceladas (`app_frota_lavagem_historico()`, 300 últimas, agendadas sempre primeiro). As três RPCs
  são só da equipe de frotas (`funcao` frotas/admin ou `frota_admin`).
  SQL: `docs/migracao_frota_lavagem_agenda.sql` (aplicar antes do merge; troca o CHECK de status se ele não aceitar `cancelada`).
- **Aprovar manutenções** (`frotasRenderManutencaoAprovar`, `frotasSub='manutencao_aprovar'`, tela
  própria do **Gestor** — **corrigido 2026-09, 3ª rodada**: o botão do hub e o link de notificação
  `frota_manutencao_aprovar` caíam os dois, por bug, na tela de Veículos, sem fila de aprovação
  nenhuma visível) → `app_frota_manutencao_pendentes()` (já existia, só não tinha tela própria
  ligada) lista `status='pendente'`, aprovar direto ou **reprovar via tela própria**
  (`frotasRenderManutencaoReprovar`, `frotasSub='manutencao_reprovar'`, 6ª rodada — antes o motivo
  vinha de `prompt()` nativo) → `app_frota_manutencao_aprovar(p_id,p_aprovado,p_motivo)` (RPC sem
  mudança).
- **Manutenções a agendar** (`frotasRenderManutencaoFila` → `app_frota_manutencoes_agendar_fila()`,
  lista `status='aprovado'`) → **Agendar** (`frotasRenderManutencaoAgendar` →
  `app_frota_manutencao_agendar(p_id,p_data_agendada)`, **só data — sem custo (5ª rodada)**: o
  formulário pedia "custo estimado" aqui, antes de o veículo sequer ir pro mecânico, o que não fazia
  sentido — o valor real só se sabe na volta. A assinatura **encolheu de 3 pra 2 parâmetros**
  (precisou `DROP FUNCTION` primeiro — Postgres não deixa remover parâmetro via `CREATE OR REPLACE`).
  Ao agendar, `frota_veiculo.status` vira **`manutencao`** (novo efeito colateral — antes o veículo
  ficava marcado `em_uso`/`disponivel` o tempo todo mesmo estando no mecânico; o rótulo "Em
  manutenção" já existia em `STATUS_VEICULO_LABEL` só que nunca era escrito por nenhuma RPC).
  **Concluir agora é principalmente o colaborador** (ver §6.1 "dar baixa") — `frotasSub='painel_
  manutencoes'` mantém um botão "Marcar como concluída" como **reforço/exceção pra Frotas**
  (`data-mancluir` → tela própria `frotasRenderManutencaoConcluirAdmin`, `frotasSub='manutencao_
  concluir_admin'`, 6ª rodada — antes eram 2 `prompt()` sequenciais, data e custo — chamando a mesma
  `app_frota_manutencao_concluir` com `p_orcamento_valor`). `app_frota_manutencao_concluir` ganhou
  esse 4º parâmetro (`p_orcamento_valor numeric default null`) e a permissão foi ampliada pra aceitar
  `v_id=reportado_por` **além de** `funcao in ('frotas','admin')`. Ao concluir, restaura
  `frota_veiculo.status` (`em_uso` se ainda tiver vínculo aberto, senão `disponivel`).
- **Condutores (reformulado 2026-09)** (`frotasRenderCondutores`/`frotasRenderCondutorCadastro` →
  `app_frota_usuarios_completo()`, `frotas`/admin): lista **todo mundo** (`perfil` LEFT JOIN
  `frota_condutor` LEFT JOIN termo mais recente), não só quem já tem CNH — busca por nome/e-mail +
  filtro (Todos/Sem CNH/Termo pendente/Ativo/Isento). Clicar num colaborador abre a mesma tela pra
  cadastrar/atualizar CNH (se ainda não tem) ou ver status + link pro termo (se já tem) — **esta lista
  agora É o ponto de entrada do fluxo**, não só visibilidade (ver §6.1). `app_frota_condutores_listar`
  (a RPC antiga, só condutores já existentes) continua definida no banco mas nada mais chama.
- **Gate de condutor ativo em toda vinculação a veículo:** `app_perfil_por_email` retorna
  `condutor_status` — usado no frontend (`frotasRenderVinculo`, visão admin acima) pra barrar quem
  não está `ativo` **antes** de chamar a RPC. **A validação de verdade é no backend**
  (`app_frota_veiculo_vincular`/`app_frota_veiculo_vincular_me`) — o frontend é só UX.
- **Relatório, com filtros (renomeado + redesenhado 2026-09, 3ª rodada — era "Painel e custos",
  ficava em Equipe administrativa)** (`frotasRenderPainel` → grid de 4 submódulos, estilo `.mod`/
  `.grid` igual o hub — antes era uma lista solta de links de texto: `lavagens`,
  `manutencoes`, `custos`, e **`historico`** — que agora é um item **dentro** de Relatório em vez de
  botão próprio no hub, ver §6.0). **`agora mora na categoria Gestor`**, não mais em Equipe
  administrativa — é uma tela de acompanhamento/auditoria, não de operação do cadastro.
  **"Movimentações (empréstimos)" foi removida da lista** — não sobrava o que mostrar sem o
  mecanismo de empréstimo ativo (§6.1); `app_frota_movimentacoes_listar` (as duas sobrecargas, a
  antiga sem filtro e a com filtro de pp13) foram **apagadas**. **Abastecimentos também saiu da lista
  em 2026-10-14** (removido por completo, §6.5). Os submódulos com filtro
  (lavagens/manutenções) têm filtro de **veículo** (dropdown) e **período**
  (`p_data_ini`/`p_data_fim`) numa rodada anterior; o filtro de **colaborador** virou **dropdown de
  todos os colaboradores** na 4ª rodada (`frotasCarregarColaboradores()`, manda o `id` direto como
  `p_condutor_id` — antes era campo de e-mail livre + `app_perfil_por_email`). `PAINEL_CFG` (const)
  só descreve `{rpc,titulo,row}` por tipo; `frotasRenderPainelLista` monta o formulário de filtro +
  chama `carregar()`.
  **"Tempo real" aqui significa só "sempre atualizado quando busca"** — sem Supabase Realtime.
- **Custos por veículo** (`app_frota_custos_por_veiculo()`/`app_frota_veiculo_relatorio()`, **sem
  filtro** — visão agregada por veículo, dentro de Relatório): soma
  `frota_lavagem` **só `status='realizada'`** (lavagem), `frota_manutencao` **só
  `status='concluido'`** (**simplificado na 5ª rodada** — antes incluía `agendado` também, mas
  `orcamento_valor` nunca é preenchido nesse estágio desde que o custo virou parte da conclusão, ver
  acima; manter `agendado` no filtro não somava nada a mais, só confundia) + `valor_devolucao` do
  próprio veículo. `custo_total` é a soma de tudo. Read-only. **Galerias de fotos (2026-09-28):**
  além da seção 5 já existente (`v.fotos`, fotos do cadastro do veículo), o relatório ganhou seção 6
  "Fotos de vinculação" (`vinculos_fotos` — uma galeria por vínculo que teve foto, com nome do
  condutor e período) e seção 7 "Fotos de checklists" (`checklists_fotos` — uma galeria por
  checklist que teve foto, com data/km/status). Mesma assinatura de `app_frota_veiculo_relatorio`
  (só `p_veiculo_id`), só o retorno cresceu — sem risco de overload.
- **Relatório do condutor (novo, 2026-09-28):** não existia — só a tela de cadastro/CNH mostrava a
  foto da CNH sozinha. Botão "📄 Relatório do condutor" em `frotasRenderCondutorCadastro` (só quando
  `c.tem_condutor`) → `frotasRelatorioCondutor(condutorId)` → RPC nova `app_frota_condutor_relatorio
  (p_condutor_id)`, mesmo overlay `#relatorio`/`REL_CSS` do relatório de veículo. Mostra CNH (com
  foto), termo de responsabilidade, veículos vinculados (com fotos de entrega, se houver) e galerias
  de fotos de cada checklist que esse condutor registrou.
- **Estado:** `frotasSub, frotasVeiculoSel, frVeicFiltroTipo, frVeicFiltroCond, frHistVeiculoSel,
  frHistCondutorSel, frHistBackTo, frLavagemSel, frManutSel, frManutRepSel, frManutCluirSel,
  frotasCondutores, frCondBusca, frCondFiltro, frCondSel, frotasPainelCache, frPnlFiltro`.
  **`frManutRepSel`/`frManutCluirSel` são novos (6ª rodada)** — guardam o id da manutenção entre a
  lista e a tela de Reprovar/Marcar-como-concluída, mesmo papel que `frLavagemSel`/`frManutSel` já
  faziam pra Agendar. **`frotasCondutores` virou compartilhado
  entre 4 telas (4ª rodada)** — Condutores (busca/cadastro, uso original), Vincular/desvincular,
  Histórico e Relatório (filtro por colaborador) todas chamam `frotasCarregarColaboradores()`
  (wrapper de `app_frota_usuarios_completo`) pra popular a mesma variável antes de montar seu
  dropdown — `frotasColaboradoresOrdenados()` devolve a lista por ordem de nome (a ordem "sem CNH
  primeiro" do `app_frota_usuarios_completo` só faz sentido na tela Condutores).

### 6.3 QSMS / treinamento de direção defensiva — **REMOVIDO por completo em 2026-09**
A pedido explícito do usuário ("não deverá haver processo de treinamento de direção defensiva... será
construído em outro momento") — a etapa que existia entre `apto` e `ativo` foi substituída pela
assinatura do termo de responsabilidade (§6.1). **Ao contrário da 1ª rodada da reformulação (que só
tinha desconectado a tela), esta 2ª rodada apagou de fato**: tela (`<main id="qsms">`), todas as
funções `qsms*` do frontend, as 4 RPCs `app_qsms_*`, o trigger `trg_frota_treinamento_condutor` e as
tabelas `frota_treinamento`/`frota_treinamento_condutor` (as 4 linhas de dado real que existiam já
tinham sido substituídas pelo termo assinado retroativo na 1ª rodada — não sobrava nada a preservar).
O link de notificação `qsms_treinamento` (de avisos bem antigos) e o próprio `funcao='qsms'` como
valor de acesso **continuam existindo** no banco (não valia quebrar histórico de notificação por
causa disso), só não abrem mais nada — `supGoAct` não tem mais um `case` pra esse link.
**Se/quando reconstruir:** vai precisar recriar tela, RPCs e tabelas do zero; não reaproveita nada
desta remoção.

### 6.4 Notificação/aprovação — reaproveita Suprimentos (não é hierarquia própria)
Frotas **não tem** tabela de aprovadores/setor própria — usa exatamente o mecanismo do invariante
§0.9. Todo disparo é por **trigger**, nunca inline nas RPCs `app_*` (que só gravam):
- `"10 - Frotas".trg_frota_condutor()` (`AFTER INSERT/UPDATE` em `frota_condutor`): `termo_pendente`
  → pessoal ao condutor ("assine o termo", `link='condutor_termo'`); `reprovado` → pessoal (legado,
  não produzido por nenhuma RPC ativa); `ativo` → pessoal ao condutor + grupo `frotas`/admin.
  **Cuidado que já mordeu uma vez:** a condição precisa cobrir **INSERT e UPDATE** — `termo_pendente`
  é atingido tanto por `INSERT` (1º cadastro, feito pelo gestor) quanto por `UPDATE` (recadastro); um
  trigger que só olha `TG_OP='UPDATE'` deixa o 1º cadastro **sem notificar ninguém** (pego no teste
  E2E antes de ir pra produção).
- `"10 - Frotas".trg_frota_manutencao()` (`frota_manutencao`, INSERT/UPDATE, **reformulado 2026-09**):
  INSERT → grupo `sup_aprovadores_de(reportado_por)` (não depende mais de condutor exclusivo do
  veículo — não existe mais); UPDATE de status → pessoal a `reportado_por` em **`aprovado`**,
  **`reprovado`** (com motivo), **`agendado`** (novo — com a data) e **`concluido`** (novo).
- `"10 - Frotas".trg_frota_lavagem()` (`frota_lavagem`, INSERT/UPDATE): INSERT →
  grupo `frotas`/admin ("lavagem solicitada", `link='frota_lavagem_agendar'`); UPDATE→`agendada` →
  pessoal ao colaborador que solicitou, com data/horário/local (`link='frota_minhas_lavagens'`); UPDATE→`realizada` → equipe de
  frotas; UPDATE→`cancelada` ou mudança de data/horário/local de uma agendada → pessoal ao colaborador.
- `"10 - Frotas".lavagem_lembretes_run()` (job `frota-lavagem-lembretes`, dias úteis 08h): lembra quem tem lavagem agendada, da
  véspera até confirmar (na sexta, também as de sábado a segunda), e a equipe de frotas enquanto houver pedido sem data.
  ⚠️ **Só lembra quem ainda está vinculado ao veículo**: sem vínculo a pessoa não consegue abrir a tela de Lavagem para confirmar,
  e o lembrete nunca pararia; essas a equipe de frotas cancela.
- **Removidos:** `trg_frota_ocorrencia` (tabela apagada), `trg_frota_treinamento_condutor` (tabela
  apagada, §6.3) e, **nesta rodada (2026-09, 3ª)**, `trg_frota_emprestimo` (junto com a função que ele
  chamava) — a tabela `frota_emprestimo` continua existindo (1 linha histórica), só não recebe mais
  `INSERT`/`UPDATE` de nenhuma RPC ativa, então o trigger nunca mais dispararia mesmo que existisse.
- **Quem aprova o quê:** definido por `perfil.aprovador_uuid`/`aprovador2_uuid` de **cada pessoa**
  (tela de Suprimentos ⚙️ Configurações — não existe tela própria em Frotas). Sem aprovador configurado
  → cai pra todo `aprovador`/`admin` ativo (`sup_aprovadores_de`, fallback).
- **Cuidado ao mexer:** qualquer RPC nova de escrita em Frotas **não deve chamar `sup_notificar`
  diretamente** — crie/edite o trigger da tabela correspondente. Testado via rollback E2E
  (`set_config('request.jwt.claims',...)` trocando de ator no meio da transação).

### 6.5 Equipamentos (novo, 2026-09-28; abastecimento removido 2026-10-14)
**Não é o mesmo conceito de `sup_equipamento`** (schema `9 - suprimentos` — bombas/geradores
emprestados por termo de responsabilidade). Isso aqui é um cadastro de acervo de equipamentos
(gerador, compressor, motobomba etc.) dentro de `"10 - Frotas"`, **sem vínculo pessoa↔equipamento**
(não existe "meu equipamento" — qualquer um da Equipe administrativa vê/gerencia todos).
- **Abastecimento removido por completo (2026-10-14):** a pedido do usuário, todo o controle de
  combustível saiu do módulo de Frotas — **veículo e equipamento**, e todos os relatórios de
  abastecimento. A tabela `frota_equipamento_abastecimento` e as RPCs `app_frota_equipamento_
  abastecimento_salvar`/`app_frota_equipamento_abastecimentos_listar` foram **dropadas** (backup em
  `"_bkp_frota_abastec_20261013"`), junto com a tela `frotasRenderEquipamentoAbastecimento` e o
  botão/histórico de abastecimento no detalhe do equipamento. Sobrou só o cadastro de equipamento.
- **Tabela:** `frota_equipamento` (nome, tipo, identificação/nº série, status,
  ativo, obs, consorcio, fotos array). O campo `tipo_combustivel` segue na tabela (sem uso na UI).
- **Acesso:** hub Frota → "Equipe administrativa" → **Equipamentos** (`frotaOpen('equipamentos')` →
  `frotasTarget='equipamentos'` → `irPara('frotas')`), mesmo gate de sempre em Frotas (`funcao in
  ('frotas','admin') or frota_admin`) — cadastro, edição e inativação são admin/frotas-only.
- **RPCs:** `app_frota_equipamentos_listar()`, `app_frota_equipamento_salvar(p_id,...)` (cria ou
  atualiza — `p_id null` cria; fotos são opcionais, `coalesce(p_fotos, fotos)` no update preserva as
  antigas se não mandar novas, mesmo padrão de `frotasSalvarVeiculo`), `app_frota_equipamento_
  ativo_set(p_id,p_ativo)` (inativar/reativar — zera pra `status='inativo'`/`'disponivel'`).
- **Frontend:** `frotasRenderEquipamentos` (lista + ➕ Novo) → `frotasRenderEquipamentoEdit`
  (cadastro/edição, até 3 fotos, reaproveitando `COMBUSTIVEIS_VEICULO` e o mesmo par de opções de
  consórcio usado em `frotasRenderVeiculoEdit`) → `frotasRenderEquipamentoDetalhe` (fotos, botão
  Editar). Tudo direto via `sb.rpc(...)`, sem fila offline (tela admin/online-only).

### 6.6 Fluxos pedidos pela Amanda (2026-10-16, sw v269) — migração `docs/migracao_frota_fluxos_2026-10.sql`
- **Equipe de frotas = `"10 - Frotas".frota_responsaveis()`** (ativo e `frota_admin` OU `funcao in ('frotas','admin')`).
  ⚠️ Antes o aviso "lavagem solicitada" usava `sup_uuids_por_funcao(['frotas','admin'])` e **não chegava a quem só tem a
  engrenagem** (o responsável de frotas, Lucas, é `funcao='campo'` + `frota_admin`). Avisos pra "a equipe de frotas" devem
  usar `frota_responsaveis()`.
- **Gestor direto = `"10 - Frotas".frota_gestores_de(uid)`** (aprovador 1/2 do perfil, **sem** o fallback "todos os
  aprovadores" do `sup_aprovadores_de`) — usado onde o pedido é avisar **só** o gestor da pessoa.
- **Multas, ocorrências e avarias** — tabela `frota_registro` (tipo `multa|ocorrencia|avaria`, veículo, colaborador,
  data do fato, local, nº do auto, valor, descrição, anexos; RLS ligada, só RPC). Cadastro **só pela equipe de frotas**
  (`app_frota_registro_salvar`); `app_frota_condutor_na_data(veiculo,data)` sugere quem estava com o veículo no dia.
  Trigger `trg_frota_registro` avisa **apenas** o colaborador + `frota_gestores_de` (link `frota_registros`).
  Tela `registros` (`frotasRenderRegistros`/`frotasRenderRegistroNovo`) é a mesma pra todos: `app_frota_registros_listar`
  devolve `{adm, rows}` com escopo (frotas/admin = tudo; gestor = equipe pelo aprovador 1/2; colaborador = os próprios).
  Botões: Colaborador › "Multas e ocorrências" e Equipe administrativa › "Multas, ocorrências e avarias".
  O **fluxo externo** (termo de compromisso por e-mail etc.) ainda não foi definido — fora do app por ora.
- **Manutenção preventiva** — `tipo_problema='preventiva'` (adicionado ao CHECK). `app_frota_preventiva_agendar(veiculo,
  data,descricao)` (frotas/admin) grava já `agendado`, `aprovado_por`=quem agendou e **`reportado_por`= colaborador vinculado
  hoje** (assim aparece em "Manutenção" dele e ele mesmo dá baixa com o custo; sem vínculo fica no nome de quem agendou).
  **Não** muda `frota_veiculo.status` (a data pode ser futura e travaria o checklist). INSERT preventiva → aviso ao
  colaborador + `frota_gestores_de` com a data (`frota_manutencao`). Tela `preventiva` (`frotasRenderPreventiva`, Equipe
  administrativa › "Manutenção preventiva") com o formulário + lista das preventivas.
  **Horário/local/obs (2026-10-23, `docs/migracao_frota_preventiva_local.sql`):** igual ao agendamento de lavagem — colunas
  `frota_manutencao.horario_agendado`/`local_agendado`/`obs_agendamento`; `app_frota_preventiva_agendar` ganhou
  `p_horario,p_local,p_obs` (assinatura antiga **dropada**, §0.6; local obrigatório só na tela). O aviso da preventiva leva
  data/horário/local/serviço/obs; `app_frota_manutencoes_listar`/`app_frota_minhas_manutencoes` devolvem os 3 campos
  (`frManutAgendaInfo` mostra na lista da Frotas e na Manutenção do colaborador).
- **Checklist** — INSERT de `frota_manutencao` com `tipo_problema='checklist'` agora avisa também `frota_responsaveis()`
  (link `frota_chk_equipe` → tela Checklists da equipe), além do gestor. **Corretiva aprovada** pelo gestor avisa
  `frota_responsaveis()` que há manutenção a agendar (link `frota_manutencao_fila`).
- Rótulos: `TIPO_PROBLEMA_ALL` (= `TIPO_PROBLEMA` + checklist/preventiva) é o usado em `labelOf` p/ exibir; o formulário
  do colaborador continua com `TIPO_PROBLEMA` (ele não escolhe preventiva/checklist).

### 6.7 Vínculo só p/ quem tem CNH e está sem carro + filtros da lista (2026-10-30, sw v312) — só frontend
- **Colaborador › Veículos:** sem CNH cadastrada (`condData.cnh_numero`) não mostra os disponíveis (aviso p/ cadastrar). A lista de
  disponíveis passa por `frVeicVinculavel` (ativo, não baixado, não devolvido).
- **Gestor › Vincular colaborador:** só `condutor_status='ativo'` **com `cnh_numero`** e **sem carro** em nenhum veículo (cruza
  `frotasVeiculos[].vinculados` por `condutor_id`, fallback nome). Veículo inativo/baixado não oferece vínculo (detalhe e tela de vínculo).
- **Lista de veículos (gestor):** filtro placa/modelo (`frVeicFiltroTxt`) e situação (`frVeicFiltroSit`: ativos [padrão], disponíveis, em uso,
  manutenção, baixados, inativos, todos — `frVeicSitOk`) + chips de **quantitativo** por situação (respeitam os demais filtros) e total exibido.

### 6.8 Checklist sempre no veículo vinculado agora (2026-10-30, sw v313) — migração `docs/migracao_frota_checklist_vinculo.sql`
- `app_frota_situacao_salvar` recusa (`VEICULO_TROCADO`) se quem envia não tem vínculo aberto com `p_veiculo_id`.
- `condSalvarSituacao` consulta `app_frota_meu_veiculo` antes de subir as fotos; se o carro mudou com a tela aberta, pergunta se registra
  no carro atual (as fotos costumam ser dele) ou recarrega. Caso real: Roberto 30/10, checklist gravado no TZW8B57 com fotos do UVU2H21.

### Tabelas (`"10 - Frotas"`)
`frota_veiculo` (cadastro/combustível/consórcio/contrato — §6.2; **`uso_tipo`/`equipe_id`/
`condutor_exclusivo_id` ficaram sem uso**, ninguém mais escreve neles, não foram dropados; **`status`
é escrito automaticamente por 4 RPCs**: `app_frota_veiculo_vincular(_me)`/`app_frota_veiculo_
desvincular(_me)` fazem `disponivel⇄em_uso` (3ª rodada); `app_frota_manutencao_agendar`/`_concluir`
fazem `disponivel|em_uso→manutencao→(em_uso|disponivel)` (**5ª rodada** — o rótulo `manutencao` já
existia em `STATUS_VEICULO_LABEL` desde muito antes, mas nenhuma RPC realmente escrevia esse valor
até agora; `baixado` continua só manual, via `app_frota_veiculo_devolver`),
`frota_veiculo_aluguel_historico` (**sem interface própria desde 2026-09** — 1 linha real de reajuste
preservada, não apagada), `frota_veiculo_vinculo` (**nova 2026-09, regra apertada na 3ª rodada:
2 índices únicos parciais (`where desvinculado_em is null`) garantem no máximo 1 vínculo aberto por
veículo E no máximo 1 por pessoa** — antes permitia vários simultâneos por veículo; nenhuma linha
existente violava a regra nova, então a migração foi direta, sem necessidade de fechar vínculos
manualmente), `frota_condutor` (PK = `perfil.id`, status/CNH), `frota_condutor_cnh_historico`
(append-only, + `atualizado_por` desde 2026-09 — §6.1), `frota_termo` (1 linha por termo emitido,
`status` pendente/assinado/cancelado, `assinatura_path` — §6.1), `frota_checklist_situacao`,
`frota_lavagem` (ganhou `status`/`solicitado_em`/`agendado_por`/`data_agendada`/`horario_agendado`/
`local_agendado`/`realizado_em` — §6.1/§6.2), `frota_emprestimo` (**sem interface própria desde
2026-09, 3ª rodada** — mesmo tratamento do histórico de aluguel: RPCs e trigger apagados, 1 linha
real preservada, virou só leitura via Histórico, §6.2), `frota_manutencao` (ganhou
`tipo_problema`/`data_agendada`, ciclo `pendente→aprovado/reprovado→agendado→concluido` — §6.1/§6.2).
`frota_equipamento` (**nova, 2026-09-28** — §6.5, cadastro de equipamento; `tipo_combustivel` sem uso
na UI desde 2026-10-14).
`public.perfil` ganhou `frota_isento` (não é tabela de Frotas mas é usada só por ela).
**Apagadas** (estavam vazias ou já totalmente substituídas, sem dado real a perder):
`frota_equipe`/`frota_equipe_membro` (substituída por `frota_veiculo_vinculo`), `frota_ocorrencia`
(substituída por `frota_manutencao` direto), `frota_treinamento`/`frota_treinamento_condutor`
(substituída pelo termo assinado, §6.3). **Dropadas em 2026-10-14** (backup em
`"_bkp_frota_abastec_20261013"`): `frota_checklist_abastecimento`, `frota_equipamento_abastecimento`.

### Cuidados
- **`consorcio` de `frota_veiculo` é `NULL`-ável no banco** (não dá pra travar `NOT NULL` — o veículo
  real já cadastrado antes dessa trave ficou sem valor num momento) mas **obrigatório na RPC**
  `app_frota_veiculo_salvar` pra qualquer criação/edição a partir de agora.
- **`centro_custo` do único veículo real foi zerado na migração de 2026-09** (formato antigo "4.2.8"
  incompatível com os códigos novos de 4 níveis) — precisa reabrir e salvar de novo escolhendo do
  dropdown.
- **`funcao='qsms'` não abre mais nada no app** (2026-09) — a tela que ela liberava foi removida
  (§6.3). Quem tiver esse acesso configurado não perde nada de errado, só não tem mais nenhum botão
  extra por causa dele.
- **`"10 - Frotas".condutor_tem_veiculo` estava com `EXECUTE` de `PUBLIC` por padrão do Postgres**
  (função nunca tinha grants explícitos geridos, ao contrário de toda RPC `app_*`) — **sem risco
  real** (função interna, fora do schema `public`, PostgREST não expõe; só chamada de dentro de
  outras `SECURITY DEFINER` que já rodam como `postgres`), mas revogado de `PUBLIC` e concedido só a
  `postgres` nesta rodada por higiene — encontrado na varredura de grants de rotina após mexer na
  função (§0, invariante de grants).
- Foto de CNH e assinatura do termo vão pro bucket público `fotos-campo` (mesmo de fotos de campo) —
  não há bucket privado dedicado a documento de identificação.
- **Overload órfão de RPC — a regra já estava certa em §0.6, mas foi violada duas vezes neste
  módulo antes de alguém notar (2026-09, 5ª rodada):** §0.6 já dizia "adicionar/retirar parâmetro
  cria outra função (overload) — use `drop function` + `create`, só use `create or replace` quando a
  assinatura é idêntica". Mesmo assim, ao adicionar filtros nas RPCs do Painel (rodada anterior) e ao
  adicionar `p_orcamento_valor` em `app_frota_manutencao_concluir` (esta rodada), o parâmetro foi
  acrescentado via `create or replace` direto — o Postgres aceita sem erro, só que o resultado é uma
  função **nova** em paralelo, não uma substituição: a versão antiga (sem o parâmetro, com a lógica
  velha) **continua existindo e chamável**. No caso de `app_frota_manutencao_concluir` isso era um
  risco real, não só estético — a versão de 3 parâmetros tinha a permissão antiga (só `frotas`/admin,
  sem o colaborador que reportou) e nenhum dos efeitos novos (custo, restaurar status do veículo).
  Achado numa auditoria de overloads (`select proname, count(*) from pg_proc ... group by proname
  having count(*)>1`) que também achou o mesmo problema, já esquecido, em
  `app_frota_abastecimentos_listar`/`_lavagens_listar`/`_manutencoes_listar` — os 3 overloads de
  0-parâmetro (sem chamador no frontend) foram dropados nesta rodada. **A lição não é uma regra
  nova, é rodar essa auditoria de overloads sempre que uma assinatura mudar** — a regra escrita já
  bastava, só não estava sendo checada na prática.
- **Mensagens de notificação/erro sem acentuação corrigidas (2026-09, 4ª rodada):** todo texto das
  triggers (`trg_frota_condutor`/`trg_frota_lavagem`/`trg_frota_manutencao`) e todo `raise exception`
  das RPCs `app_frota_*`/`app_condutor_*` (~45 funções) foi reescrito com acentuação correta — texto
  vinha sem acento desde que foi escrito (ex.: "Voce esta ATIVO para direcao" → "Você está ATIVO para
  direção", "nao autenticado" → "não autenticado"). Puramente textual — nenhuma lógica/assinatura
  mudou. **Cuidado ao adicionar mensagem nova:** escrever com acentuação correta desde o início (não
  repetir o problema).
- **`.relBadge` (badge de status nos relatórios em PDF/overlay, `REL_CSS`) não tinha `color` próprio
  — herdava branco de `.relTop` e ficava branco-em-branco (2026-09, 6ª rodada):** achado no Relatório
  do Veículo (§6.2), mas o mesmo `.relBadge` é reaproveitado por Loggers, VRP e pelos termos de
  responsabilidade — a badge só ficava legível quando algo mais dava um `color` explícito (inline nos
  reports de Logger/Suprimentos, ou via `.termoWrap.pend .relBadge{color:...}` nos termos, só pro
  estado "pendente"). Faltava um **default**: qualquer badge sem override específico (Relatório do
  Veículo, Relatório de Visita · VRP, e o termo no estado "assinado/ok") ficava invisível. Corrigido
  com `color:#0a7d5e` na regra base de `.relBadge` — os overrides existentes continuam funcionando
  (maior especificidade/inline sempre vence). **Junto veio outro bug**: o badge do Relatório do
  Veículo mostrava `r.status` cru ("em_uso") — agora passa por `STATUS_VEICULO_LABEL` como em toda
  outra tela.
- **Rótulos amigáveis centralizados (2026-09, 6ª rodada)** — `labelOf(lista, valor)` substitui a
  repetição de `(LISTA.find(t=>t[0]===v)||[,v])[1]||'—'` em ~10 pontos (`TIPOS_VEICULO`,
  `TIPO_PROBLEMA`, `COMBUSTIVEIS_VEICULO`, `CENTROS_CUSTO_FROTA`); `statusBadge(mapa, status)` gera
  o mesmo pill colorido do card de veículo (`background/color: var(--xx-bg)/var(--xx)`) a partir de
  `MANUT_STATUS_LABEL`/`LAVAGEM_STATUS_LABEL` (agora no formato `{l,bg,fg}`, igual
  `STATUS_VEICULO_LABEL`/`FRCOND_STATUS_LABEL` — antes eram mapas `status→string`, sem cor). Isso
  corrigiu dois bugs reais: o Histórico (`frotasRenderHistorico`) e a lista de Manutenções do
  Relatório mostravam `tipo_problema`/`status` **crus** do banco ("motor", "concluido") porque a
  descrição ali nunca tinha passado por lookup nenhum — não era só falta de cor, faltava o rótulo.
  **Cuidado ao adicionar um novo tipo/status em Frota:** se não usar `labelOf`/`statusBadge`, o bug
  volta a se espalhar.
- **`prompt()`/`confirm()` nativos trocados por tela própria em 3 fluxos (2026-09, 6ª rodada):**
  Reprovar manutenção (`frotasRenderManutencaoReprovar`, motivo em textarea),
  Devolver à locadora (`frotasRenderVeiculoDevolver`, valor em input) e "Marcar como concluída" do
  admin em Relatório › Manutenções (`frotasRenderManutencaoConcluirAdmin`, data+custo em inputs).
  Motivo duplo: diálogo nativo destoa do resto do app **e** não dá pra automatizar em teste de
  navegador (`window.prompt` levanta "not supported" em ambiente de automação — foi assim que a
  limitação foi descoberta, numa rodada de QA manual). Outros `confirm()` simples de Frota
  (desvincular veículo/colaborador) **não** foram trocados — só os 3 fluxos que pediam texto/número
  livre, que são os que a automação não conseguia completar.
- **Checklist recusado com o veículo em `manutencao` (2026-09, 6ª rodada; abastecimento removido 2026-10-14):**
  `app_frota_situacao_salvar` checa
  `frota_veiculo.status` antes de gravar — se `='manutencao'`, recusa (o veículo não está fisicamente
  com o colaborador). O hub (`frotaBlocks`/`frotaHome`) também desabilita o botão nesse caso
  (`bloqueiaManutencao:true` nos itens do array) — front é só UX, quem garante é a RPC. **Lavagem e
  Manutenção continuam liberados** mesmo com o veículo em manutenção (reportar um 2º problema, ou
  acompanhar/solicitar lavagem, fazem sentido independente de onde o veículo está fisicamente).
- **`qa/smoke_test_frota.sql` (novo, 6ª rodada):** 6 blocos `do $$ ... end $$` com rollback garantido
  (sempre termina em `raise exception 'ROLLBACK_OK...'`), cobrindo overloads órfãos, grants, vínculo/
  desvínculo (+ status do veículo), ciclo completo de manutenção (com o teste de permissão do
  reportante × terceiro), o bloqueio de checklist em manutenção, e o ciclo completo de
  lavagem. Rode depois de qualquer mudança nas RPCs de Frota. **Roda contra produção**, não contra
  uma branch isolada — tentei criar uma branch de teste no Supabase (`create_branch`), mas a
  ferramenta exige um `confirm_cost_id` de uma chamada `confirm_cost` que não está disponível nas
  ferramentas desta sessão (branch tem custo real, exige confirmação própria). É seguro rodar contra
  produção só porque cada bloco é 100% rollback — não é o ideal a longo prazo; se um dia branch
  virar viável, apontar o script pra lá em vez de produção.
- **9 botões "‹ Voltar" levando pra tela errada (2026-09, 7ª rodada) — exposto pela própria correção
  da 5ª rodada:** esconder a barra fixa `#condBar`/`#frotasBar` fora da home (5ª rodada, acima) tirou
  o "atalho" que mascarava um problema mais antigo: várias subtelas são abertas **direto** a partir do
  hub (`frotaOpen`→`condGoTarget`/`frotasInit` pulando a home), mas o "‹ Voltar" delas estava
  hardcoded pra `condSub='home'`/`frotasSub='home'` — uma tela **diferente** de onde o usuário veio
  (ex.: Checklist diário, aberto direto do hub, voltava pra "Minha CNH" em vez do hub). Com a barra
  fixa sempre visível isso não incomodava (dava pra voltar ao hub por ela); sem a barra, virou "botão
  de voltar quebrado". Corrigidos os 9 casos reais (`condRenderVeiculos`/`Situacao`/
  `Lavagem`/`Manutencao` e `frotasRenderCondutores`/`LavagemFila`/`ManutencaoFila` → `irPara('frota')`
  direto; ver §6.0 pra essa função). **Caso especial — "Registrar problema" tem 2 entradas**
  (Checklist › "Encontrou um problema?" **e** Manutenção › "Reportar problema"): não dava pra
  hardcodar um destino só, então ganhou uma variável de contexto nova, **`condOcorrenciaBackTo`**
  (`'situacao'`|`'manutencao'`, setada por quem abre a tela), igual ao padrão já existente de
  `frHistBackTo` pro Histórico (§6.2). **Detalhe deliberado:** só o botão "‹ Voltar" (desistir) respeita
  `condOcorrenciaBackTo` — depois de **salvar com sucesso** um problema, a tela sempre manda pra
  Manutenção (pra ver a ocorrência nova na lista), não importa se a entrada foi pelo Checklist.
  **Cuidado ao adicionar uma nova subtela aberta direto do hub:** o "‹ Voltar" dela deve chamar
  `irPara('frota')`, nunca `condSub`/`frotasSub='home'` — "home" (Minha CNH / lista de Veículos) só é
  o destino certo pra telas que só se abrem **de dentro** da home de cada módulo.

## 7. Biblioteca — `// MÓDULO BIBLIOTECA` (~L3996) · tela `biblioteca`
- Documentos de referência (PDF) por categoria. Bucket Storage **`biblioteca`** (público; só admin
  sobe). RPCs `biblioteca_listar`, `biblioteca_admin_listar`, `biblioteca_salvar`, `biblioteca_excluir`.

## 8. Avisos / Notificações + Web Push — `// NOTIFICAÇÕES` (~L4212) e `// WEB PUSH` (~L491)
- **Inbox+badge:** `"9 - suprimentos".sup_notificacao`; RPCs `app_notif_contador`/`app_notif_listar`/
  `app_notif_marcar_lidas`; `ntfBadge`/`ntfInit`; `link` é um "act" → `supGoAct(act)` abre a tela.
- **Disparo:** `sup_notificar(destinos[],tipo,titulo,texto,link,exceto)`. Pessoais **sem** `exceto`;
  de grupo **com** `exceto` (exclui o ator).
- **Web Push:** `public.push_subscription` + `public.push_config` (VAPID; privada só `service_role`);
  RPCs `app_push_inscrever`/`app_push_desinscrever`; Edge Function **`push-send`** (header
  `x-push-secret`); trigger em `sup_notificacao` → `pg_net` → `push-send`. **iOS só com PWA instalado.**
  Chave **pública** VAPID no `index.html` (`VAPID_PUBLIC`); privada **nunca** no front. SW v60+.

## 9. Auth — `// auth` (~L4172)
- `sb.auth.getSession()` / `onAuthStateChange` → `mostrar(session)`: mostra o app, `iniciarGPS()`,
  `ntfBadge()`, `pushAutoSync()`, carrega `ME` (`app_me`) e **dispara `homeGate()`**. Logout limpa `ME`.
- **Cuidado:** a `home` é exibida aqui sem `irPara` e `ME` é assíncrono → gates de botão precisam ser
  chamados no `.then` do `app_me` (não só no `irPara`).

---

## 10. Catálogo rápido de RPCs (as efetivamente usadas pelo app)

**Núcleo:** `app_me`, `app_limites_zas`.
**Pressão:** `app_pressao_dmcs`, `app_pressao_recentes` (mapa inicial, 36 h), `app_pressao_estanq_pontos` (pares D/F do DMC), `app_pressao_filtros`, `app_pressao_produtividade`. (`app_estanqueidade_listar`/`app_estanq_poligonos` sem uso desde 2026-11-17.)
**Loggers:** `app_loggers_listar`, `app_logger_criar/instalar/remover/finalizar/editar`,
`logger_pressao_importar/stats`.
**Pesquisa/Ocorrência:** `app_pesquisa_filtros`, `app_pesquisa_produtividade`,
`app_ocorrencia_fila`, `app_ocorrencia_os` (registro via `app_ocorrencia_registrar`).
**VRP:** `app_vrp_listar`, `app_vrp_visita_registrar`, `app_vrp_visita_ver`.
**Cadastro:** `app_cadastro_geojson`, `app_cadastro_buscar`.
**Roteiro:** `app_roteiro_percursos/pontos/linhas/matricula` (sem uso no app desde 2026-11-09 — tela removida).
**Entrevistadores/Retaguarda:** `app_abertura_fila`, `app_abertura_os`,
`app_abertura_servico_minhas`, `app_captacao_fila`, `app_captacao_matricula`
(registro via `app_abertura_servico_registrar`, `app_captacao_registrar`),
`app_entrevista_ocorrencia_registrar`, `app_entrevista_ocorrencia_listar`.
**Suprimentos:** prefixo `sup_*` (ver §5).
**Condutor/Frotas (ver §6, reformulado 2026-09 — self-service de vínculo substitui empréstimo):**
`app_condutor_meu/atualizar_cnh/cnh_historico`,
`app_frota_usuarios_completo`, `app_frota_condutor_cadastrar`, `app_frota_isentar`,
`app_frota_termo_ver/assinar` (termo de responsabilidade, substitui aprovação+treinamento),
`app_frota_veiculos_listar/veiculo_salvar/veiculo_devolver/veiculo_relatorio` (`veiculos_listar`
**admin-only** desde a 3ª rodada — veículo simplificado, sem uso/equipe/exclusivo/aluguel,
`tipo`/`centro_custo` viraram lista fechada, §6.2),
`app_frota_meu_veiculo`, `app_frota_veiculos_disponiveis`, `app_frota_veiculo_vincular_me`,
`app_frota_veiculo_desvincular_me` (self-service — colaborador vincula/desvincula a si mesmo, sem
aprovação, **novas 2026-09 3ª rodada**, §6.1),
`app_frota_veiculo_vincular/desvincular` (mesmo vínculo pessoa↔veículo, visão **admin** de exceção —
só quando o veículo já não está ocupado por ninguém, §6.2),
`app_frota_historico_veiculo/historico_condutor` (timeline p/ investigação de sinistro, §6.2),
`app_frota_lavagens_listar`, `app_frota_manutencoes_listar` (com
filtro de veículo/condutor/data), `app_frota_custos_por_veiculo` (Relatório, §6.2),
`app_frota_situacao_salvar`,
`app_frota_lavagem_solicitar/fila_agendar/agendar/realizar`, `app_frota_minhas_lavagens` (ciclo
solicitar→agendar→confirmar, §6.1/§6.2),
`app_frota_manutencao_solicitar/pendentes/aprovar/agendar(p_id,p_data_agendada)/concluir(p_id,
p_data_liberacao,p_fotos_conclusao,p_orcamento_valor)`, `app_frota_manutencoes_agendar_fila`,
`app_frota_minhas_manutencoes` (**nova 5ª rodada** — histórico próprio do colaborador; sem ela não
havia como ver as próprias manutenções fora do papel frotas/admin) — ciclo
solicitar→aprovar→agendar(**sem custo**)→**concluir com custo, pelo próprio colaborador ou por
Frotas** (substitui "ocorrência" pra qualquer problema mecânico, §6.1/§6.2),
`app_perfil_por_email` (helper genérico: busca `perfil` por e-mail — **desde a 4ª rodada de 2026-09,
Frota não chama mais essa RPC em lugar nenhum**, todo campo de "e-mail do colaborador" virou dropdown
de nome; a função continua no banco pra qualquer outro módulo que precise resolver destinatário por
e-mail, mas hoje não tem chamador em nenhum lugar do frontend).
**Removidas por completo** (não há mais linha no banco): `app_frota_veiculo_aluguel_
reajustar/aluguel_historico`, `app_frota_equipes_listar/equipe_salvar`, `app_frota_ocorrencia_
reportar/pendentes/aprovar`, `app_frota_ocorrencias_listar`, `app_qsms_*` (condutores_aptos,
treinamento_agendar/baixar, treinamentos_listar), e, **nesta rodada (2026-09, 3ª)**:
`app_frota_emprestimo_criar/devolver/solicitar_devolucao`, `app_frota_meus_emprestimos`,
`app_frota_movimentacoes_listar` (as duas sobrecargas). **Legado, ainda no banco mas sem chamador no
frontend:** `app_condutor_solicitar/pendentes/aprovar`, `app_frota_condutores_listar` (substituídas
pelo fluxo de cadastro-pelo-gestor).
**Biblioteca:** `biblioteca_*`. **Notificações/Push:** `app_notif_*`, `app_push_*`.
**Segurança do Trabalho / QSMS (§18):** `app_seg_registrar`, `app_seg_local`, `app_seg_minhas`, `app_seg_ver`,
`app_seg_pessoas`, `app_qsms_listar`, `app_qsms_atividade_ver`, `app_qsms_verificar`, `app_qsms_acesso_listar/_set`, `app_qsms_epi_painel`.

> Assinaturas completas: `select proname, pg_get_function_identity_arguments(oid) from pg_proc p
> join pg_namespace n on n.oid=p.pronamespace where n.nspname='public' order by 1;` (via MCP).

---

## 11. Perdas / NRW — cockpit em **página dedicada** `public/perdas.html`

> **Menu do cockpit (2026-12-08, sw v569):** a execução comercial — **Priorização de troca de HD** (`hdpri`),
> **Fiscalização de irregularidades** (`fraudepri`) e **Situação dos Imóveis** (`situacao`) — **saiu do `#nav`** e
> fica só no **Auxiliar de Programação › Serviços comerciais**. Pelo `?s=` essas três abrem **sempre** em
> `body.aux-solo` (constante `COMERCIAL` no gate), inclusive para quem tem `dev_acesso`. Grupos do menu sem
> numeração (Visão / Dados e diagnóstico / Configuração), itens sem ícone, rodapé "15 DMCs" removido, e o
> "Voltar ao AcquaHub" virou o link `‹ AcquaHub` (classe `.back`), sem 🏠. Isso substitui o que as notas abaixo
> dizem sobre esses itens no menu.

> **Menu do cockpit (2026-10-22):** `#nav` voltou a exibir **Análise do micromedido** (`mm`) e **Análise de
> macromedição** (`macro`) em *2 · Dados & diagnóstico*, e **Priorização de troca de HD** (`hdpri`) +
> **Fiscalização de irregularidades** em *4 · Execução — comercial* (os deep-links `?s=` e o Auxiliar seguem
> funcionando). **Removidos do menu:** Painel de Perdas, Componentes IWA, Gestão de OS/reparos, Parque de
> hidrômetros, Recuperação de faturamento, Grandes consumidores e Performance contratual (as `<section>`s
> continuam no arquivo, só sem entrada). Tela inicial = `resultado` (`go('resultado')` no fim do script principal).
> Botão "Componentes IWA →" do Balanço removido. Isso substitui o que a nota de reorg abaixo diz sobre `hdpri`/`mm`
> estarem fora do menu.

> **Reorg 2026-10:** **Priorização de troca de HD** (`s-hdpri`) e **Análise do micromedido** (`s-mm`) foram
> **removidas do menu `#nav`** do cockpit e agora são acessadas pelo **Auxiliar de Programação** (cards que
> abrem `perdas.html?s=hdpri` / `?s=mm`). O gate do `perdas.html` (script module no fim) passou a liberar essas
> duas para **aprovador/admin mesmo sem `dev_acesso`**, e nesse caso adiciona **`body.aux-solo`** (CSS
> `body.aux-solo #nav{display:none}`) → o usuário vê só a ferramenta + "Voltar ao AcquaHub". Deep-link lido de
> `?s=` e roteado por `window.go(s)`. As telas/RPCs (`app_nrw_hd_*`/`app_nrw_mm_*`) **não mudaram** — só a porta.

Cockpit de acompanhamento de perdas (NRW) por DMC. **Não é uma tela `<main>` do `index.html`** — é
uma **página HTML separada** (`public/perdas.html`, autocontida: CSS/JS próprios, SVG nativo, sem
Leaflet). Por isso **não entra no `SCREENS`** nem no `irPara`. Acesso pelo card do hub que faz
`location.href='perdas.html'`.

- **Entrada (hub):** card `#cardPerdas` ("Perdas (NRW)") na categoria **🚧 Em desenvolvimento** do `#home`
  (junto do `#cardProj`). Nasce `class="mod soon"` (opaco). O gate roda em **`homeGate()`** (§1): libera por
  **`ME.dev_acesso`** (tira `soon`/🔒 e liga `onclick`); quem não tem fica opaco e o clique dá `toast('Acesso
  restrito')`. **Controle de acesso (2026-09):** engrenagem ⚙️ `#homeDevAcesso` na categoria (só admin) → tela
  `dev_acesso` (`devAcessoInit`/`devAcessoRender`, espelha `supAreaGate`) que lista usuários com toggle; backend
  `perfil.dev_acesso` + RPCs `app_dev_acesso_listar`/`app_dev_acesso_set` (admin-only) + `app_me` repassa
  `dev_acesso` (admin sempre). Substituiu o gate por e-mail hardcoded. A mesma engrenagem governa a **Vitrine (TV)**
  (`#homeVitrine`, §17).
- **Guarda na própria página:** ao final de `perdas.html`, um `<script type="module">` cria um cliente
  supabase-js (mesma `SB_URL`/anon key do app; exposto em **`window.sbg`** p/ o script principal usar nos RPCs),
  lê `auth.getSession()` e, **se `app_me().dev_acesso` for falso** (ou sem sessão), mantém o overlay `#nrwGate`
  (🔒). **Gate unificado por `dev_acesso`** (2026-09, mesmo controle "Em desenvolvimento" da home — antes era
  e-mail do Sander hardcoded). Funciona offline (sessão do `localStorage` do mesmo domínio). O enforcement real
  é **server-side** nas RPCs (checam `dev_acesso`/admin).
- **Análise do micromedido (2026-09, tela REAL — `s-mm`/nav "Análise do micromedido"):** dados de verdade da
  `"5 - info_copasa".micromedicao_historico`. Motor: tabela **`"11 - perdas_nrw".mm_matricula_stats`** (1 linha
  por matrícula, 134.879, recomputada pela função `app_nrw_mm_stats_rebuild` — ver "Recompor" abaixo):
  média/mediana/mín/máx/desvio/**CV**, **slope** (regr sobre índice de mês uniforme), n_zeros, **classificação**
  (fraude_potencial/estável/nulo_recorrente/pico_isolado/queda_continua/crescimento_continuo/instável) e
  **`score_anomalia` 0–100** (Índice de Anomalia = 3·pico + 2·tendência + 2·CV + 1·zeros + **3·fraude**; denom 11).
  RPCs `app_nrw_mm_resumo`/`_ranking`/`_serie` (definer, admin **ou** `dev_acesso`; anon revogado).
  - **Recompor (dinâmico, 2026-10-13):** função **`public.app_nrw_mm_stats_rebuild(p_consorcio text default null)`**
    (definer; gate admin/dev p/ chamador autenticado — serviço/cron com `auth.uid()` nulo passa) recomputa **do
    zero** `mm_mensal` + `mm_matricula_stats` a partir do histórico — rodar **todo mês após inserir micromedição**.
    Como o motor ad-hoc original (buckets `mod(nu_matricu,4)`) **se perdeu** (não havia função/migração que
    populasse), o Índice de Anomalia foi **canonizado** aqui, validado contra o ZA0200 (inalterado): determinísticas
    **idênticas** (100%), `fraude_potencial` **idêntica** (regra `meses_irregular≥2`), classificação **~93%** e
    `score_anomalia` **Pearson ~0,77** (motor antigo não reproduzível exatamente). Fórmula canônica:
    `score = max(5,5 ; min(100 ; (3·pico + 2·tend + 2·CV + 1·zeros + 3·fraude)/11))` com sub-scores 0–100
    (pico = nº meses > média+3σ ×25 · tend = |slope|·n_meses/média·100 · CV = CV·100 · zeros = % meses zerados ·
    fraude = meses_irregular×50); classes por precedência fraude→factível→nulo_recorrente(zeros≥40%)→
    crescimento/queda(slope_rel ≷ ±0,05)→pico_isolado(≥1 pico 3σ)→instável(CV≥0,6)→estável. `ultimo_vol`/`n_picos`
    seguem **nulos** (como no original). ⚠️ Pesada (~2,4M linhas, ~15 min) — o `statement_timeout` do pooler/MCP a
    mata; rodar por **`pg_cron`** (background, sem timeout) ou fatiando por consórcio/faixa de matrícula. Carga
    histórica completada 2026-10-13: **ZA1004 202503** (74.715) que faltava no banco.
  - **Reforma da tela (2026-09-24):** removidos os KPIs técnicos (score elevado/CV médio/score médio). Nova
    disposição em 4 painéis: **(1) Indicador do mês** — **só micromedição, o volume faturado não entra**
    (redesenhado 2026-09-28). **Seletor de competência** (default = **último mês**) + **6 cards uniformes** (`.mmcard`; o 6º, **Factível**, desde 2026-10-07 — ver nota abaixo),
    cada um com o valor no topo e **MoM/YoY no rodapé em letras menores** (calculados sobre o próprio indicador do card):
    **L/lig·dia** (= volume micromedido total ÷ nº ligações ÷ **30 dias** × 1000; destacado em accent), **Volume
    micromedido (total)** = `volume_total`, **(lido)** = `volume_medido`, **(estimado)** = `volume_naomedido`,
    **(factível)** = `volume_factivel` (2026-10-07) e **Ligações** = `n_faturadas`. Removidos o card "Volume faturado",
    o "% não medido", o "Fraude potencial" e os cards
    isolados de MoM/YoY (agora embutidos). Tudo client-side sobre o `mmMensal`; popup ⓘ explica o cálculo.
    **(2) Sazonalidade & tendência** — default **sobre L/lig·dia** (empata as variáveis): **heatmap** ano×mês +
    linha "Sazonal" (desvio de cada mês-calendário vs média) e **gráfico** com o último ano em linha + faixa mín–máx
    dos anos anteriores como **sombra** (hover por mês corrigido — antes o tooltip não batia com a data).
    **Chips de composição (2026-09-28):** o painel inteiro (heatmap + célula + tooltip + gráfico + eixo) alterna entre
    **L/lig·dia · Vol. micromedido (total) · Vol. lido (medido) · Vol. estimado (não medido) · Vol. factível (2026-10-07) · Ligações** —
    decompor ajuda a achar *o que* causa uma flutuação (caiu o lido? subiu o estimado? só entraram mais ligações?). Tudo
    client-side sobre o `mmMensal` já carregado (o `_mensal` já traz `volume_medido`/`volume_naomedido`, sem RPC nova).
    Estado `mmSeasMet` (`MM_SEAS_MET`/`MM_SEAS_ORDER`); `mmSeasNum` escreve os **volumes por extenso, sem k/M**
    (2026-09-28, a pedido) e `mmSeasFmt` os tooltips; a linha "Sazonal" é sempre **desvio %** (dimensão-livre).
    **Alinhamento do gráfico (fix 2026-09-28):** o eixo-Y saiu para uma coluna própria de **58px** (= largura do rótulo
    do heatmap) e o plot ocupa exatamente a faixa dos 12 meses (`X(m)=((m-0.5)/12)·W`), então a linha inferior casa
    coluna a coluna com o heatmap. **Fix 2026-09-28:** os chips de composição (`.mmchip`+`data-seas`) não clicavam
    porque o handler das chips de comportamento (`.mmchip`) sobrescrevia o `onclick` de todas; escopado a
    `.mmchip[data-cls]`. **(3) DMCs mais sensíveis** — L/lig·dia por DMC (último mês) + MoM/YoY + % estimado + suspeita
    de fraude. **Ordenação livre por coluna (2026-09-28):** `MM_DMC_COLS` + estado `mmDmcSort{k,dir}`, clique no
    cabeçalho ordena/inverte (▲▼). Removidos a **cor de fundo do L/lig·dia** e a coluna **Score**; renomeados
    "Lig. fat."→**Ligações**, "% não med."→**% estimado**, "Fraude"→**Suspeita de fraude**. **(4) Análise por
    matrícula** — **relayout 2026-09-28** em 3 blocos com borda (`.mmblock`, grid-areas `faixas`/`lista`/`detalhe`):
    **faixas** no topo-esquerdo, **ranking** ocupando a coluna direita inteira, **detalhe** no rodapé-esquerdo (fluxo:
    ver cards → escolher na lista → visualizar embaixo). Removido o parágrafo explicativo; detalhe com `.mmstats` em 2
    colunas. Detalhe da matrícula mantém série 18m + meses irregulares em
    vermelho. RPCs novas **`app_nrw_mm_mensal`** (série mensal enriquecida) e **`app_nrw_mm_dmc`** (sensibilidade por
    DMC). `app_nrw_mm_sazonalidade` **aposentada** (sazonalidade agora sai do `_mensal`).
  - **Filtros SÓ no cabeçalho (barra do topo) — 2026-09-28:** removido o painel-cabeçalho duplicado dentro do card
    (`mmHeadPanel`); os filtros do micromedido vivem só na **barra do topo** (à direita de "Análise do micromedido"):
    **consórcio = `#zaseg`** (global, já existente), **mês = `#mes`** e **DMC = `#mesDmc`** (novo). `mmSyncHeader()`
    (chamado no fim do `mmRenderAll`) popula `#mes`/`#mesDmc` com os meses reais e os DMCs (`mmDmcList()`) e liga
    `onchange`→`mmSetMes`/`mmSetDmc`; `mmHeaderReset()` (no `go()` p/ telas ≠ mm) esconde o `#mesDmc` e restaura o `#mes`
    mock. Estado `mmDmcSel={cons,num}`. **Filtro de mês** → Indicador + Abertura por DMC (recarrega `app_nrw_mm_dmc` com
    `p_competencia`, via `mmReloadDmc`). **Filtro de DMC** → Indicador + Sazonalidade + Análise por matrícula
    (recarrega resumo/ranking/mensal com `p_dmc`; consórcio efetivo = o do DMC). As 4 RPCs ganharam parâmetro:
    `app_nrw_mm_mensal(p_consorcio,p_dmc)` (usa `mm_dmc_mensal` quando filtrado, `mm_mensal` p/ total exato),
    `app_nrw_mm_resumo(p_consorcio,p_dmc)` e `app_nrw_mm_ranking(...,p_dmc)` (filtram matrículas via `mm_dmc_map`),
    `app_nrw_mm_dmc(p_consorcio,p_competencia)` (+ colunas `volume_total/medido/naomedido`). **DROP+CREATE** (assinatura
    nova). Removidos os textos "Prévia…", "Composição da micromedição…", "Exibindo Vol…" e o parágrafo da análise.
    **Indicador do mês** só micromedição, cards com rótulo **"Vol."** em 1 linha (`.mmcard .lab` nowrap+ellipsis).
    **Sazonalidade:** volumes por extenso; heatmap com **fundo sólido claro→azul** (`mmHeat` deixou de usar alpha) +
    **texto escuro** (`#0d1418`) — corrige branco-em-azul-claro no valor baixo. **Abertura por DMC** (ex-"DMCs mais
    sensíveis"): sem coluna Cons., **+ Micro total/lido/estimado**, sem Score, ordenação livre. **Análise por
    matrícula:** removida a busca por matrícula.
  - **⚠️ Tela reformulada — Indicadores de micromedição (2026-10-26, sw v274):** saíram da tela `s-mm` os blocos **Abertura por DMC** e **Análise por matrícula** (distribuição por comportamento, ranking, detalhe da matrícula, export CSV do ranking — `mmDmcPanel`/`mmAnalysisPanel`/`mmDetail*`/`mmExport`/`MM_CLASS`/`MM_SIT` removidos do front; as RPCs `app_nrw_mm_resumo/_ranking/_serie/_dmc` e `mm_matricula_stats` **continuam** no banco — alimentam Fiscalização e HD). A tela agora tem **Indicador do mês** + **Sazonalidade** + novo bloco **Indicadores de micromedição** (`mmIndPanel`), que espelha o item 7.2 e o Anexo E do **relatório de linha de base** (ZA1004/ZA0200 R01): quadro-resumo (colunas **Média LB** × mês selecionado, por ZA; base = ligações, ativas, volume total/lido/estimado/factível, mais os indicadores) + **detalhamento mensal** por ZA só com os indicadores (= **Anexo E.1** do relatório; janela da LB destacada, 05/2025 como lacuna "sem dado") + **⭳ Exportar CSV** (`mmIndExport`). Indicadores (numeração **final do relatório, I1–I10**): **I1** ativas com leitura estimada, **I2** volume estimado, **I3** volume medido, **I4** ativas com volume zero, **I5** ligações não ativas, **I6** consumo por ligação (L/lig·dia), **I7** consumo por economia ativa (m³/economia/mês = (volume total − volume das não ativas) ÷ economias ativas), **I8** não ativas com volume lido/estimado, **I9** volume factível (I2 + I3 + I9 = 100%), **I10** não ativas com volume factível (definições no ⓘ). Critério = do módulo (volume total = lido + estimado + factível; faturada = volume>0 ou factível>0; estimado = `qt_volume_` das linhas com `qt_vol_est>0`). **Sempre ZA inteira** (não responde ao filtro de DMC). Backend: tabela **`"11 - perdas_nrw".mm_indicadores`** (consorcio, competencia, contagens/volumes; RLS deny-all; **202505 excluído**) refeita por `app_nrw_mm_indicadores_rebuild(p_consorcio)` — **chamada automaticamente no fim de `app_nrw_mm_stats_rebuild`** — e lida por **`app_nrw_mm_indicadores(p_consorcio)`** (definer, admin|`dev_acesso`) que devolve `{serie, janela}`; a janela de cada ZA vem do `linha_base` (`fonte='previa'`: ZA1004 03/2025–03/2026, ZA0200 04/2025–04/2026, sem 05/2025). Médias da janela = média dos valores mensais (bate com o relatório: ZA1004 I1 18,6% / I2 15,8% / L/lig·dia 628; ZA0200 14,1% / 10,3% / 493). DDL em `docs/migracao_mm_indicadores_2026-10.sql`. Cortados pelo usuário e **não implementados**: ligações faturadas, faixa 1–10 m³, taxa de faturamento, zero persistente e estimativa persistente. Tabela `mm_indicadores` também guarda `n_economias_ativas` e `volume_nao_ativas` (p/ o I7).
  - **Cruzamento matrícula→DMC (2026-09-24):** `"11 - perdas_nrw".mm_dmc_map` (spatial join `ligacoes.geom` ×
    `"7 - setorizacao".dmc.geom` vigente, `distinct on` p/ dedup de borda; 134.867 lig, ZA0200 6 DMCs / ZA1004 9) +
    `"11 - perdas_nrw".mm_dmc_mensal` (por DMC×mês: n_faturadas/volume_total/medido/não medido, populada em loop por
    competência p/ não estourar o timeout; 261 linhas). **Reconcilia 100% com `mm_mensal`.** Recompor = recriar
    `mm_dmc_map` (após editar limites de DMC) + repopular `mm_dmc_mensal`.
  - **Dimensão de fraude (2026-09-24):** colunas **`situacao_atual`** (`cd_situaca` da última competência: R=Ativa,
    I=Inativa/cortada, F=Factível, P=Potencial) e **`meses_irregular`** (nº de meses com a ligação em I/F/P **porém
    faturando volume** `qt_volume_>0` — "cortado mas com água") em `mm_matricula_stats`. Classe **`fraude_potencial`**
    (precedência máxima) quando `meses_irregular >= 2`; **2.485** matrículas (score médio 67,3). Detecta religação
    clandestina / by-pass. `_serie` devolve `sit_lig`+`irregular` por mês; `_ranking` devolve `situacao_atual`+
    `meses_irregular`; `_resumo` tem KPI `n_fraude`. Recomputar a dimensão = re-rodar o UPDATE de `meses_irregular`
    (buckets `mod(nu_matricu,4)`, `count(*) filter (where cd_situaca in ('I','F','P') and coalesce(qt_volume_,0)>0)`)
    + `situacao_atual` (join `competencia=ultimo_competencia`) antes do UPDATE de classificação/score.
  - **Base mensal:** tabela leve **`"11 - perdas_nrw".mm_mensal`** (agregado por consórcio×competência, 35 linhas —
    1 INSERT simples, sem bucket): n_faturadas, volume_total/medido/não medido, media_matricula. É a base do painel
    de **Indicador do mês** e da **Sazonalidade** (ambos hoje sobre **L/lig·dia**, não mais o consumo médio por
    matrícula — a reforma de 2026-09-24 acima substituiu essa métrica). ⚠️ Base = 18 meses (2025‑03→2026‑08), então
    a sombra/YoY hoje refletem só 2025 e alguns meses ainda sem sobreposição. Recomputar = re-rodar o INSERT do
    `mm_mensal`.
  - **⚠️ Semântica de volume — só micromedição, faturado FORA (2026-09-30):** `mm_mensal` e `mm_dmc_mensal` foram
    repopuladas para refletir **apenas o micromedido** (o que foi de fato lido + o que foi estimado). O `qt_vol_fac`
    (faturado mínimo — tarifa de consumo zero, aditivo quando `qt_volume_=0`) **saiu de tudo**:
    `volume_total = Σ qt_volume_`; `volume_medido = Σ qt_volume_ where qt_vol_est=0` (leitura real);
    `volume_naomedido = Σ qt_volume_ where qt_vol_est>0` (imputado) — agora `medido + estimado = total` exato.
    `n_faturadas = count(distinct nu_matricu) where qt_volume_>0` (ligações com micromedição; deixa de contar as
    só‑mínimo). As RPCs `app_nrw_mm_*` **não mudaram** (leem esses campos e derivam L/lig·dia e % na hora). O
    `qt_vol_fac` continua **só** na `consumo_dmc` (balanço NRW, onde o faturado é o consumo autorizado). Repopular =
    os dois `INSERT ... SELECT` diretos de `"5 - info_copasa".micromedicao_historico` (o do DMC via join `mm_dmc_map`),
    sem termo de `qt_vol_fac`.
  - **⚠️ FACTÍVEL — `qt_vol_fac` reinterpretado e REINCLUÍDO (2026-10-07, SUPERA a nota 2026-09-30 acima):** a coluna
    `qt_vol_fac` **não é** "faturado mínimo / tarifa de consumo zero" (interpretação anterior, errada) — é o **volume
    FACTÍVEL**: consumo de água **lido** em imóvel **sem situação ativa** (`cd_situaca <> 'R'` — inativo/cortado),
    forte **indício de fraude/religação clandestina**. Por decisão do usuário, o **micromedido total passa a ser
    `lido + estimado + factível`**. Repopulação de `mm_mensal` e `mm_dmc_mensal`: nova coluna **`volume_factivel =
    Σ qt_vol_fac`**; `volume_total = volume_medido + volume_naomedido + volume_factivel`; `n_faturadas =
    count(distinct nu_matricu) where qt_volume_>0 OR qt_vol_fac>0`. RPCs atualizadas (migração
    `app_nrw_mm_rpcs_factivel`): `app_nrw_mm_mensal` devolve `volume_factivel`; `app_nrw_mm_serie` devolve
    `factivel`(=qt_vol_fac) + `is_factivel`(=`cd_situaca<>'R' and qt_vol_fac>0`) por mês; `app_nrw_mm_resumo` ganha
    `n_factivel`. **Impacto no resultado/IRVP:** `app_nrw_resultado` lê `VC = Σ volume_total`, então o factível já
    entra como consumo e **baixa o VP em ~20–25 mil m³/mês** (ZA1004 202608: VP 759.976→**736.037**); as baselines
    **prévia** foram recalculadas (ZA1004 VPBL **1.008.719**/meta 244.110; ZA0200 **830.781**/meta 203.541 —
    contratual intacta). O `qt_vol_fac` **continua fora da `consumo_dmc`** (lá o consumo autorizado é só o faturado).
  - **Classe `factivel` na análise por matrícula (2026-10-07):** coluna **`meses_factivel`** em `mm_matricula_stats`
    (`count(*) filter (where qt_vol_fac>0 and cd_situaca<>'R')`) + classe **`factivel`** (precedência logo após
    `fraude_potencial`: `UPDATE classificacao='factivel' where meses_factivel>0 and classificacao<>'fraude_potencial'`,
    com bump de `score_anomalia`). **5.458** matrículas `factivel` / 1.219 mantidas `fraude_potencial`. Diferença:
    `fraude_potencial` usa o **volume medido** (ligação I/F/P faturando `qt_volume_>0`); `factivel` pega o caso em que
    o volume medido é **zero** mas há leitura no **campo factível** (`qt_vol_fac`). `app_nrw_mm_ranking` devolve
    `meses_factivel` (selo "N× factível" roxo `#b5179e`); `mmDetailRender` marca os meses factíveis em magenta +
    stat "Meses factível" + nota. `MM_CLASS.factivel` / `MM_SEAS_MET.volume_factivel`. Recomputar = re-rodar o UPDATE
    de `meses_factivel` (filtrando `qt_vol_fac>0 and cd_situaca<>'R'` p/ não estourar timeout) + o UPDATE de classe.
- **Análise de macromedição (2026-10-05, tela REAL — `s-macro`/nav "Análise de macromedição"):** espelha a
  do micromedido, sobre os volumes mensais dos macromedidores do **fechamento de volume da ZA** (fonte **GMOA**,
  planilhas por ZA). Carga em **`"11 - perdas_nrw".macro_mensal`** (493 linhas = 27 macros × 17 meses, abr/2025–
  ago/2026; por `competencia` YYYYMM, `funcao` entrada/saída, `sentido` N/I, vazão média + volume medido/estimado/
  total m³; único por consórcio+cd_no_agua+competência+sentido). Cadastro dos macros em **`"2 - infra_agua".macro_fechamento`**
  (cd_no_agua pk, consorcio, funcao, sistema — ex. ELDORADO CONTAGEM/CENTRO BETIM). RPCs `app_nrw_macro_mensal`
  (série por ZA: entrada/saída/**disponibilizado**=entrada−saída + L/lig·dia) / `app_nrw_macro_macros` (abertura por
  medidor no mês, MoM/YoY) / `app_nrw_macro_serie` (série+stats de 1 medidor) — definer, admin **ou** `dev_acesso`.
  **L/lig·dia = disponibilizado ÷ ligações ÷ 30 × 1000, MESMA premissa do micromedido** (reusa o denominador
  `"11 - perdas_nrw".mm_mensal.n_faturadas` por consórcio×competência) → disponibilizado − consumido(micro) ≈ perda
  por ligação. 4 painéis (Indicador do mês · Sazonalidade/tendência heatmap+linha · Abertura por macromedidor ·
  Detalhe do medidor), reaproveitando CSS/helpers do `mm` (`mmcard`/`mmheat`/`mmHeat`/`mmDiv`/`br1`/`mmCmp`...).
  Recarregar = refazer o INSERT em `macro_mensal` a partir das planilhas GMOA.
  - **Medido × estimado na Abertura por macromedidor (2026-10-28):** a tabela mostra o volume **segregado** como o
    GMOA informa — **Medido** + **Estimado** (laranja, com % do total do macro) = **Total** — e o cabeçalho soma o
    estimado do mês ("estimado X m³ em N macros"). `app_nrw_macro_macros` passou a devolver `volume_medido` e
    `volume_estimado` (`coalesce(...,0)`; com fator, só o medido é multiplicado e o estimado vem como está — ver
    "Fator só na parcela medida", 2026-11-03). No GMOA medido + estimado = total (1 linha difere 0,22 m³ por arredondamento da
    fonte); `volume_estimado` vem **vazio** nos macros de telemetria e **0** nos de leitura — os dois contam como 0.
    Demais painéis e o resultado seguem lendo só o total. Na tela de macromedição o conteúdo ocupa a largura toda
    (`body:has(#s-macro.on) .wrap{max-width:none}`, como HD/Fiscalização); a barra lateral do cockpit passou de
    224 → **248 px** (nome "Análise de macromedição" numa linha; no celular a barra fechada fica inteira fora da tela).
  - **Bloco "Macromedidores × meses" + nova ordem (2026-10-28):** ordem dos blocos = Indicador do mês · Abertura por
    macromedidor · Sazonalidade & tendência · **Macromedidores × meses** · Fator de correção. O bloco novo é uma matriz
    **macro (linha) × competência (coluna)** com todos os meses e todos os macros que já apareceram no GMOA da ZA
    (total em mil m³; cor = medido / medido+estimado / só estimado / zerado / sem registro no arquivo do mês). Coluna
    **Situação** vs o último mês da ZA: *Medindo* · *Parou* (já mediu; no último mês saiu do GMOA, veio só estimado ou
    zerado — mostra o último mês medido) · *Nunca medido* (só estimado); "entrou em MM/AAAA" p/ quem começou depois do
    início da série. Filtros: Todos / Deixaram de medir / Com estimado / Entraram depois. Agrupado por ZA+função, os que
    pararam primeiro; clique na linha abre a série no detalhe da Abertura; em tela estreita abre rolado nos meses
    recentes (coluna do macro fixa). RPC **`app_nrw_macro_matriz(p_consorcio, p_com_fator)`** (definer, admin|`dev_acesso`,
    execute só `authenticated`): 1 linha por consórcio×macro×competência com `vm`/`ve`/`vt` (soma dos sentidos; com
    fator, mesmo multiplicador). Status calculado no front (`macroMatModel`). Ex. (09/2026): 4 saídas da ZA1004
    (EMM0000383/0556535/0556538/0559170) saem do GMOA após 07/2026 e a EMM0000131 entra em 08/2026 com volume ≈ soma
    delas; EMM0613252 (ZA0200) sai após 07/2026; EMM1697373 nunca medido.
  - **Camada `unidades_macromedicao` (view, schema 2):** ganhou 3 colunas via left join com `macro_fechamento` —
    **`fechamento_za`** (bool), **`funcao_medicao`** (entrada/saída) e **`sistema_macro`**. Marca 24 dos 37 macros
    da camada; **3 macros do fechamento não têm ponto no cadastro** (`EMM0000131`/`EMM1689916` ZA1004, `EMM1697373`
    ZA0200) — estão em `macro_fechamento`/`macro_mensal` mas não aparecem na camada até serem inseridos em
    `unidades_operacionais`. No QGIS, recarregar a fonte da camada para ver os campos novos.
- **Acompanhamento do resultado / IRVP (2026-10-06, tela REAL — `s-resultado`/nav "Acompanhamento do resultado"):**
  fecha a conta de perdas com macro+micro. **VP = VD (macromedido disponibilizado = entrada − saída) − VC
  (micromedido)**; **IRVP = (VPBL − VP) ÷ meta** (% de atingimento; só volume). Baselines **congeladas** em
  `"11 - perdas_nrw".linha_base` (`indicador='VP_BL'`, 4 linhas = 2 ZAs × fonte): **contratual** (TR 8.3 — ZA1004
  VPBL 977.337 / meta 236.516 · 24,2%; ZA0200 829.385 / 203.199 · 24,5%) e **prévia** (média de VP nos 12 meses
  pré-assinatura dos nossos dados, **já com factível no VC desde 2026-10-07**: ZA1004 1.008.719; ZA0200 830.781 —
  ~0–3% da contratual, validação). Janelas:
  ZA1004 mar/25–mar/26, ZA0200 abr/25–abr/26 (ambas exceto mai/25). RPC **`app_nrw_resultado(p_consorcio)`** (definer, admin|dev_acesso):
  devolve `baselines{contratual,previa}` + `serie` mensal (VD/VC/VP/IP%/L·lig·dia); "Ambos" (p_consorcio null)
  soma as 2 ZAs. **O IRVP é calculado no front** (`resIRVP`). A tela usa só a VPBL dos **dados existentes** (`previa`) — o
  toggle Contratual×Prévia foi **removido** em 2026-10-15 (ver abaixo); o `contratual` ainda vem na RPC, mas o front ignora.
  Painéis: linha de base · VP × baseline × meta (gráfico com corredor baseline→VP alvo) · tabela mês a mês. ⚠️ **bruto, sem
  fator sazonal** (FS é pleito, não aplicado — ver [[copasa-irvp-metodo]]). Está em `NRW_REAL` (destaque, não opaca).
  Recarregar baseline = re-rodar o INSERT em `linha_base` (prévia recalcula de `macro_mensal` − `mm_mensal`).
  - **Refino (2026-10-06):** RPC devolve `janela_de`/`janela_ate` nas baselines. Linha de base enxugada (3 cards:
    VPBL/Meta/VP alvo, com subtítulo explicativo; **removidos IP_BL e VD_BL**) + **colapsável `<details>`**
    (estado `resDerivOpen`) que mostra os 12 meses da janela (VD/VC/VP) → média = VPBL → VP alvo, para contratual e
    prévia. **Toggle contratual↔prévia replicado nos 3 blocos** (`resToggle`). Tabela: colunas Competência · VD · VC ·
    VP · **VP meta · Δ (VP−meta)** · IRVP (removidos IP%/L·lig·dia/Status). **Sem seletor de mês** (`#mes` escondido
    na tela; KPI usa o último mês). Popups (`RES_INFO`) robustos (siglas VD/VC/VP/VPBL + fórmula + gatilhos ≥50%/≥75%).
  - **Refino 2 (2026-10-06):** **"Indicador do mês" removido** (redundante com o mês a mês — `resKpiPanel` apagado).
    **VP alvo segregado em 100% e 120%** (VPBL − meta / VPBL − 1,2×meta, o teto do IRVP pois VC = RB×1,2): 4º card na
    linha de base, 2 linhas de referência no gráfico (verde 100% / azul 120%) e 2 colunas na tabela (VP meta 100%/120%,
    substituindo o Δ; célula pinta quando o VP do mês atinge o alvo). **Detalhamento colapsável agora é anchor-aware**
    (`resDerivHtml` usa `resB()`) — reage ao toggle (antes mostrava os dois fixos). `resStatus` ganhou faixa **≥120% (teto)**.
  - **Janela da VPBL ajustável + rebuild dinâmico (2026-10-13):** a **prévia** VP_BL passou a excluir **202505** e
    estender 1 mês pra trás, por consórcio (**ZA0200** abr/25–abr/26; **ZA1004** mar/25–mar/26) — guardado em
    `premissas` (`janela_de/ate` + **`excluir:[202505]`**). Função dinâmica **`public.app_nrw_baseline_rebuild(p_consorcio?)`**
    (definer, admin/dev; serviço/cron passa) recomputa a prévia (VP_BL/VD_BL/nlig/meta_m3/ip_bl) sobre a janela menos os
    excluídos, usando só meses com macro, e marca **`incompleto`/`meses_faltando`/`meses_no_calculo`** quando falta macro.
    **ZA1004 está provisória** (VP_BL 995.858, 11/12 — falta o **macro 202503**); re-rodar quando o dado entrar fecha os
    12 sozinho. **Contratual intocada** (número do TR). `app_nrw_resultado` agora expõe `excluir`/`incompleto`/
    `meses_faltando`/`meses_no_calculo`/`meses_esperados` (união correta no modo "Ambos"). **Front:** `resDerivHtml`
    tira os meses excluídos da **média** (bate com a VPBL do backend), pinta o 202505 e os meses sem macro de **vermelho**
    com selo "não entra"/"sem macro", e o painel da linha de base mostra **aviso de VPBL provisória** quando incompleto.
    A exclusão do 202505 é **só na VPBL** — a série ao vivo e o IRVP seguem mostrando o mês.
  - **Visibilidade do mês excluído (2026-10-14):** o vermelho só aparecia dentro do accordion "Como o VP alvo é
    calculado", que nascia **fechado**, na âncora **prévia** e com **uma** ZA — por isso passava despercebido na
    visão que abre por padrão (Ambos + Contratual + fechado). Agora o accordion **abre por padrão** (`resDerivOpen=true`)
    e o **painel da Linha de base exibe um aviso vermelho no topo** (`⛔ <meses> não entra(m) no cálculo da VPBL`)
    sempre que a âncora atual tiver meses em `excluir` (ou seja, na prévia) — fora do accordion, sem precisar expandir.
    A marcação segue sendo conceito da **prévia**; na **contratual** (VPBL = número do TR) nenhum mês é excluído, então
    o aviso não aparece (comportamento correto).
  - **Macro 202503 inserida + VPBL único, sem contratual×prévia (2026-10-15):** carregada a macromedição GMOA de
    **202503** (ZA1004 e ZA0200) em `macro_mensal` — os meses sobrepostos (202504→202608) já batiam com o banco, então só
    **202503** era novo (29 linhas). `app_nrw_baseline_rebuild(null)` fechou a janela: **ZA1004 VPBL = 1.003.269 m³/mês**
    (meta 242.791; era provisória 11/12, agora 12/12) e **ZA0200 = 836.312** (inalterada — 202503 fora da janela 202504→202604);
    ambas excluem 202505. **Front simplificado:** removido o toggle **Contratual (TR) × Prévia** — a tela usa só a VPBL dos
    **dados existentes** (fonte `previa`, relabelada apenas "VPBL"); `resAnchor` virou constante interna `'previa'`, `resToggle`/
    `resSetAnchor`/`data-anchor` removidos. Em lugar do toggle, o painel da Linha de base mostra **uma nota de aferição**
    (`resAferNote`): *VPBL preliminar — falta aferir os macromedidores para achar o fator de correção por macro e chegar ao
    VPBL final*. A linha `contratual` do `linha_base` continua no banco (referência do TR), apenas não é mais exibida.
  - **Coluna de Remuneração por Performance na tabela "Mês a mês" (2026-10-15):** removido o banner vermelho redundante
    "⛔ 05/2025 não entra…" do painel da Linha de base (o selo "não entra" na linha + o aviso no accordion bastam). Nova
    coluna **Remuneração** na `resTablePanel` com a **fórmula do TR §8.5**: `RP = (IRVP/120) × (1/42) × (%Perf × Valor do
    Contrato)` (%Perf = **59% ZA0200 / 54% ZA1004**, ver correção 2026-12-02 abaixo), paga só com **IRVP ≥ gatilho da fase** (≥50% nos 18 meses de implantação, ≥75% nos 42 de apuração, contados
    da **OS 06/2026**; abaixo = R$ 0) e **IRVP limitado a 120%**. Os 46% restantes do VC são a Remuneração Mínima do Ativo
    (por obra executada, fora do IRVP). Helpers `RES_VC`/`resVCtot`/`resGatilho`/`resRemun`; VC assinado ZA0200
    R$ 101.044.138 / ZA1004 R$ 101.248.034. Fica **vazio** (—) nos meses anteriores ao início do contrato (OS 06/2026, `RES_CONTRATO_INI`). Fonte da
    fórmula: `_extracted/TR ZA1004.txt` §8.5 (idem ZA0200). Meta de redução confirmada: **24,5% (ZA0200) / 24,2% (ZA1004)**.
  - **Correção 2026-12-02 — mês 1 = 07/2026:** as OS foram assinadas em 19/06/2026, mas o **mês 1 do contrato é jul/2026**
    (ago = mês 2). `RES_CONTRATO_INI` passou a 202607 (jun/26 fica vazio na coluna) e `resGatilho` conta 07/2026 como mês 1:
    Fase 1 (≥50%) = 07/2026–12/2027; Fase 2 (≥75%) a partir de 01/2028 (antes começava em 12/2027).
  - **Correção 2026-12-02 — % de performance por ZA:** o TR da ZA0200 (§8.5, pp. 59–60) usa **59%** do VC (41% de
    Remuneração Mínima); o da ZA1004 (pp. 60–61) usa **54%** (46%). A coluna aplicava 54% às duas. Agora `RES_PCT_PERF`
    + `resPctPerf()` (Ambos = média ponderada pelo VC de cada ZA) alimentam `resRemun`.
  - **Fator de correção por macromedidor + toggle com/sem fator (2026-10-15):** multiplicador por macro (aferição) que corrige a
    volumetria. Tabela **`"11 - perdas_nrw".fator_correcao_macro`** (consorcio, cd_no_agua, **competencia_vigencia**, fator) — versionada
    por vigência com **carry-forward** (o fator vale do mês lançado em diante até o próximo lançamento). Função `"11 - perdas_nrw".nrw_fator(cons,cd,comp)`
    = LOCF (último lançamento ≤ comp, senão 1,0). **Todos os RPCs de macro e o resultado ganharam `p_com_fator`** (default false):
    `app_nrw_resultado(text,bool)` recomputa **a prévia inteira** (VD → VPBL → meta → IRVP → remuneração) com o fator; `app_nrw_macro_mensal/_macros/_serie(...,bool)`
    aplicam na volumetria (⚠️ **foram dropados os overloads antigos** sem o bool — §0.6). Novos RPCs **`app_nrw_fatores(text)`** (ler: macros `distinct on (cd)`,
    competências, lançamentos, `pode_editar`=admin) e **`app_nrw_fatores_salvar(jsonb)`** (upsert em lote, admin-only). **Front:** toggle **Sem/Com fator**
    no painel da Linha de base (resultado, `resComFator`→refetch) com nota que troca de cor; e na *Análise do macromedido* um toggle **Volume sem/com fator**
    + painel **editor "Fator de correção (aferição)"** (`macroFatorPanel`): seletor de vigência + tabela de macros com fator efetivo e input por macro,
    "Salvar fatores" (admin). `sem fator` = idêntico ao anterior (validado: ZA1004 1.003.269 / ZA0200 836.312). Sistema do 202503 normalizado (rtrim).
  - **Fatores da aferição lançados + fator só na parcela medida (2026-11-03, só banco + nota do editor):** 18 lançamentos em
    `fator_correcao_macro` com **vigência 202503** (1ª competência dos dados → valem na janela da linha de base e em tudo depois):
    ZA1004 11 macros, ZA0200 7, F = 1/(1 + erro%) do certificado mais recente de cada TAG (Anexo B.3 dos relatórios de Linha de
    Base R01); os 9 macros sem certificado seguem com 1,0. **Regra do relatório (cap. 10.2):** o fator corrige **só o volume
    medido**; o estimado entra sem correção. Helper novo `"11 - perdas_nrw".nrw_vol_corr(cons,cd,comp,medido,total)` = total +
    medido × (F − 1), usado por `app_nrw_macro_mensal/_macros/_matriz/_serie` e `app_nrw_resultado` (assinaturas iguais); nas
    parcelas, `volume_medido` × F e `volume_estimado` sem fator; vazão média acompanha a correção do volume do macro. Antes o
    fator multiplicava o total — na ZA1004 isso dava 7.551 m³/mês a menos de VPBL por causa do estimado da EMM0784128 na janela.
    Com fator: **VPBL ZA1004 1.088.796 (meta 263.489) · ZA0200 890.882 (meta 218.266)** = relatório; sem fator, saídas idênticas
    às de antes (md5 conferido nos 5 RPCs).
  - **Engrenagem de Premissas → Valor do Contrato mês a mês (2026-10-15, tela `config` "Parâmetros & Metas"):** a tela `s-config` (antes mock)
    virou real. Tabela **`"11 - perdas_nrw".premissa_contrato`** (consorcio, **competencia_vigencia**, valor_contrato) versionada por vigência com
    **carry-forward** (p/ reajustes), seed 202606 = VC assinado. Função `"11 - perdas_nrw".nrw_vc(cons,comp)` = LOCF (último lançamento ≤ comp,
    senão o VC assinado). `app_nrw_resultado` passou a devolver **`vcontrato`** por competência na série (soma por ZA no "Ambos"); `resRemun(irvp,comp,vc)`
    usa o VC do mês (fallback na constante `RES_VC`). RPCs novos **`app_nrw_premissas`** (ler; default_vc, competências, lançamentos, pode_editar) e
    **`app_nrw_premissa_vc_salvar(jsonb)`** (upsert lote, admin-only). **Front:** `cfgInit`/`cfgRender` no `#cfgBody` — seletor de vigência (60 meses do
    contrato), VC por ZA (efetivo + input), "Salvar VC" (admin), linha do tempo dos lançamentos, + painel "Outras premissas (referência)" (metas 24,5/24,2%,
    gatilhos 50/75%). `go('config')` chama `cfgInit`. Validado: reajuste vig. 202701 propaga via LOCF.
  - **Ajustes 2026-10-15:** `config` entrou em **`NRW_REAL`** → sai a opacidade/selo "exemplo" da sidebar e o banner "Em construção" (só nessa tela; as demais seguem exemplo). **VC corrigido** p/ os valores sem centavos definidos pelo usuário: **ZA1004 101.248.033 / ZA0200 101.044.138** (seed + fallback `nrw_vc` + `default_vc` + `RES_VC`). **Bloco do VC** deixou de estourar: o `.formrow` é grid com coluna de 90px; escopei `#cfgcss` (`#cfgBody .formrow{grid-template-columns:1fr minmax(160px,210px)}` + inputs `width:100%;box-sizing`) e removi o `width:160px` inline. **IRVP% (resStatus):** removidas as cores laranja/vermelho/rosa dos tiers abaixo de 75% (viram `var(--muted)`) — ficam só **azul** (≥120 teto, ≥75 Fase 2) e **verde** (≥100 meta).
- **Histórico fechado por ZA (2026-10-29, tela REAL — `s-historico`/nav "Histórico por ZA" em 1·Visão, sw v304):**
  comportamento sazonal de **macro (VD), micro (VC), volume perdido (VP), índice de perdas (IP = VP ÷ VD) e IRVP**
  numa série única **dez/2023 → último mês do sistema**. **Dados:** tabela nova **`"11 - perdas_nrw".historico_za`**
  (consorcio, competencia, vd, vc, fonte; PK consorcio+competencia; RLS ligada, sem policy — app-only) com o **fechamento
  da COPASA de dez/2023 a fev/2025** (30 linhas, planilha "dados volume.xlsx" do usuário = aba "Macro e Micro" da
  `Dados Indices de Perdas.xlsx`). RPC **`app_nrw_historico(p_consorcio)`** (definer; chama `app_nrw_resultado(p_consorcio,false)`
  internamente, então herda o gate admin|`dev_acesso`, as `baselines` e a série do sistema) junta `historico_za` + série do
  sistema, cada mês com `fonte` = `historico`|`sistema`; **o mês que existe no `macro_mensal` prevalece** sobre o histórico;
  "Ambos" (null) soma as 2 ZAs e só usa mês histórico presente nas duas. Meses novos de fechamento COPASA **antes de mar/2025**
  entram por INSERT em `historico_za`; de mar/2025 em diante a tela já lê o sistema (rotina mensal, sem passo extra).
  **Front** (`hist*`): controles numa linha — **Visão** (Linha do tempo × **Sazonal jan–dez**, um traço/tom por ano + chips
  de ano), **Gráfico** (Linha × Coluna) e **chips de variável** liga/desliga (VD/VC/VP em m³, IP/IRVP em %). **Volumes e
  percentuais ficam em 2 gráficos empilhados com o mesmo eixo x** (nunca 2 escalas no mesmo gráfico); cada um só aparece se
  houver variável dele ligada. Hover/toque mostra os valores do mês (sazonal: por ano). Referências: **VPBL** tracejada no de
  volumes (com VP ligado) e **IRVP 100% (meta)** no de %. Na linha do tempo, linha pontilhada na **troca de fonte**
  (fechamento COPASA → sistema; o VC do sistema não é idêntico ao da COPASA, pode haver degrau) e **mai/2025 apagado**
  (fora de tudo, via `baselines.previa.excluir`). IRVP = (VPBL − VP) ÷ meta com a **VPBL preliminar sem fator** (mesma conta
  do resultado, aplicada a todos os meses). Tabela **Mês a mês** (fonte por mês) + **⭳ Exportar .xlsx**. O SVG é desenhado na
  largura real do contêiner e redesenha no `resize`. Sem toggle de fator de correção (o histórico não tem dado por macro).
  - **Zoom no eixo Y (2026-10-29, sw v305):** controle **Eixo Y** — *A partir do zero* (padrão) × *Ajustado (zoom)* (`histEixo`): no ajustado cada gráfico ajusta o eixo ao mín–máx das variáveis ligadas **+ as referências visíveis** (VPBL / IRVP 100%), com 6% de folga, e o título ganha "eixo não começa em zero". Ligar só uma variável (ex.: só VP) dá o maior zoom. **Só vale no gráfico de linha:** em coluna o botão fica desabilitado e o eixo volta ao zero (cortar o eixo distorce o tamanho das barras); a escolha fica guardada e volta ao trocar para linha. Rótulos do eixo com casas decimais quando o passo pede (`histYLab`: 2,5% / 25 mil / 0,25 mi).
  - **Previsão de 12 meses (2026-11-03; sw v326 com 24 meses, reduzida a 12 + visão Sazonal no sw v327 a pedido do usuário) — botão "📈 Adicionar previsão"** (grupo *Previsão* nos controles; vira "✕ Remover previsão"). **Calculada no navegador a partir da própria série da tela** (`histFcBuild(histSerie, histBase)`, refeita a cada `histInit`) → **sem tabela nem RPC nova**: quando o mês fecha (macro + micro carregados pela rotina mensal) a previsão se refaz sozinha, sempre **12 meses** depois do último mês (`HIST_FC_H`; o mesmo horizonte do backtest, então a faixa vale para todo o período previsto). **Método** (escolhido por backtest com os dados reais em 03/11/2026 — errou menos que Holt-Winters e que tendência linear): decomposição sazonal **aditiva sem tendência**, VD e VC separados — previsão(mês) = **nível** (média dessazonalizada das 12 competências até o último mês completo) + **índice sazonal** do mês (média do mês em toda a série − média das 12 médias; mai/25 fora). VP = VD − VC, IP = VP ÷ VD, IRVP = (VPBL − VP) ÷ meta (VPBL preliminar sem fator, como o resto da tela). **Faixa de 80%** só no VP/IRVP = VP ± 1,2816 × σ, σ = RMSE do VP num backtest automático (ajusta com os meses até 12 antes do último, prevê os 12 seguintes); sem histórico p/ o backtest a faixa some. Precisa de todos os meses jan–dez com macro e micro, senão o botão fica desabilitado. **Inercial** (sem efeito das ações do contrato) e, sem tendência, a média dos 12 meses previstos = média dos últimos 12 meses. **Nas duas visões:** na **Linha do tempo**, linha **tracejada** a partir do último mês real, faixa sombreada, fundo tingido + divisória "previsão →"; na **Sazonal**, **1 linha a mais no eixo jan–dez** (tracejada com pontos vazados, cada mês previsto no seu mês do calendário — `s.comp` guarda o mês/ano real p/ o tooltip "Previsão · out/26") + faixa + item "Previsão out/26–set/27" na legenda dos anos (só legenda; liga/desliga é o botão). Em coluna, mês previsto = barra clara com contorno tracejado (as 2 visões). O eixo inclui a faixa. Tooltip do mês previsto com a faixa; nota-resumo embaixo do gráfico (médias do horizonte, janela do nível, erro do teste) + ⓘ `HIST_INFO.prev`. Tabela **Mês a mês** ganha as linhas "Previsão" no topo (faixa embaixo do VP/IRVP) e o **.xlsx** as linhas no fim + 4 colunas de faixa (arquivo `_com_previsao`). Mês só com macro (micro ainda não carregado): **fica fora do cálculo** e a previsão começa depois dele (o `histPrep` passou a manter `null` em vez de 0). Os 12 meses são os mesmos 12 primeiros da planilha de 24 meses `COPASA\Perdas_IRVP\Previsao_NRW_24m_out26-set28.xlsx` (out/26 ZA1004: VP 479.847, IRVP 215,6%). O σ da faixa difere pouco: a tela tira a sazonalidade também do nível do teste (ZA1004 183.449 / ZA0200 68.615 m³ × 177.217 / 68.827 na 1ª versão da planilha).
  - **Zoom por arraste no eixo Y (2026-10-29, sw v306), estilo Power BI:** cada gráfico (volumes e %) tem uma **barra de zoom à direita** — trilho + janela destacada + 2 alças. Arrastar a alça de cima/baixo aproxima ou afasta o topo/a base do eixo; arrastar a faixa do meio move a janela. Estado `histYwin={vol:[f0,f1],pct:[f0,f1]}` = fração do eixo cheio (0 = base, 1 = topo; mínimo 4%); o eixo cheio continua vindo do modo *A partir do zero*/*Ajustado*, e o arraste recorta dentro dele (marcas por `histTicks`, sem arredondar p/ fora; o que sai da janela é cortado por `clipPath`; referência fora da janela some). Eventos de arraste ficam na `window` (`histZoomDown/Move/Up`, redesenho por `requestAnimationFrame`) porque o SVG é refeito a cada passo; alças com `touch-action:none` (arrasta no celular sem rolar a página). **↺ Restaurar zoom** (aparece só com zoom) e **duplo clique** no gráfico voltam ao eixo cheio; trocar variável, ano, visão ou modo do eixo também restaura. **Só no eixo Y** (decisão do usuário: no X não) e **só no gráfico de linha** (em coluna a barra some e o eixo parte do zero; o zoom volta ao trocar para linha).
- **Priorização de troca de HD (2026-10-08, tela REAL — `s-hdpri`/nav "Priorização de troca de HD" na seção 4·Execução-comercial):**
  ferramenta que gera a **lista operacional priorizada de substituição de hidrômetros**, seguindo o estudo (metodologia multifator,
  NÃO "medidor velho = troca"). Funções `hd*` em `perdas.html` (bloco clássico); em `NRW_REAL` (destaque, não opaca).
  - **Schema `"11 - perdas_nrw"` (app-only, RLS deny-all, acesso só via RPC definer):** `hd_calibre` (dimensão CAP→Q3/Q4/DN/
    aplicação/**código_servico SIENGE**/in_contrato/faixa típica de consumo), `hd_cadastro` (medidor por matrícula: num_hidr,
    cap, modelo_fam, ano_cod, idade_medidor, interno_externo — ETL dos xlsx), `hd_modelo` (dimensão fabricante/classe, preenchível),
    `hd_config` (singleton: pesos IPS, classe default, limiares idade/faixas P1–P5), `hd_priorizacao` (saída 1/matrícula, padrão
    `mm_matricula_stats`).
  - **Decodificação do nº do hidrômetro (validada em 247.749 nºs):** 1º char = **CAP = calibre** → vazão nominal + **código de
    serviço SIENGE** (Y=0,75→117 79 00 · A=1,5→117 78 00 · B=2,5→117 48 00 · C=3,5→117 49 00 · D=5→117 58 00 · E=6→117 59 00 ·
    F=10→117 68 00 · G=15→117 69 00; J–M macro/industrial = fora do contrato). 2 dígitos = ano fab; letras seguintes = família modelo.
  - **Motor `app_nrw_hd_rebuild()`** (definer, admin|dev; TRUNCATE+INSERT, reusa `mm_matricula_stats` + `micromedicao_historico`):
    Bloco A perfil (percentis P10–P90, faixa predominante, meses zero/baixo/alto), B mudança (média 1ºs×últimos 6m + migração de
    faixa + slope), C idade×utilização (volume registrado no período vs capacidade do calibre), D dimensionamento (perfil vs Q3/faixa
    típica → adequado/sub/super/mudança/indeterminado). **IPS** = média ponderada de sub-scores (pesos em `hd_config`, **editáveis na tela ⚙️ Premissas** — atuais: anomalia 15 · idade 21 · mudança 21 · utilização 22 · dimensionamento 21 · modelo 0; dimensões indeterminadas redistribuem o peso). Categoria
    **P1–P5** por faixa de IPS; `motivos[]` + `justificativa`; `codigo_servico` do calibre; **`remanejamento_sugerido`** = interno + ativa.
    **Interno/externo e situação da ligação são FILTROS, não entram no score** (decisão do usuário).
  - **⚠️ Rebuild mensal (teto de 120s do ambiente, 2026-10-13):** `app_nrw_hd_rebuild()` é **monolítico (~15 min / 132k)** e
    **NÃO passa** no `statement_timeout` de **120s** imposto pelo pooler/MCP **e também pelo pg_cron** deste ambiente (nem
    `SET` na sessão nem `SET statement_timeout=0` no corpo da função levantam — testado; o cron fica relançando e falhando a
    cada 2 min). **Para rodar o rebuild completo use o chunking:** função **`app_nrw_hd_rebuild_chunk(p_mod int, p_k int)`**
    (mesma lógica, **sem truncate**, filtra `matricula % p_mod = p_k`). Receita: `truncate "11 - perdas_nrw".hd_priorizacao;`
    e então rodar **`select app_nrw_hd_rebuild_chunk(20, k)`** para `k = 0..19` (chunks de ~6k matrículas cabem bem em 120s;
    2 chunks por chamada no MCP é seguro, 3 estoura). Alternativa definitiva (não feita): reescrever como **procedure** com
    `COMMIT` entre chunks pra rodar via cron. O gate permite `auth.uid()` nulo (serviço/cron). Reusa `mm_matricula_stats` +
    `micromedicao_historico` — então **rode o `app_nrw_mm_stats_rebuild` ANTES** (ver §micromedido) para o HD refletir o mês novo.
  - **RPCs de leitura** (definer, gate admin|dev_acesso): `app_nrw_hd_resumo(p_consorcio,p_situacao,p_interno)` ·
    `app_nrw_hd_ranking(...filtros...,p_limit,p_offset)` · `app_nrw_hd_mapa(...)` (GeoJSON lon/lat 4326 via join `ligacoes.geom`, top por IPS) ·
    `app_nrw_hd_detalhe(p_matricula)` (blocos + série 18m + calibre). Filtro de situação default **só ativa (R)**.
  - **⚠️ Situação da ligação pela micromedição atual (2026-10-22):** o `situacao_lig` (filtro ativa/inativa + `remanejamento_sugerido`=interno+ativa) **deixou de vir do cadastro estático `"3 - comercial".ligacoes.situacao_lig`** e passa a vir de **`"0 - vitrine_gis".vw_gis_micromedicao_atual.situacao_ligacao`** (R/I/F/P do **último mês da micromedição**; `ligacoes` fica só de fallback via `coalesce`). Motivo: o cadastro estava **desatualizado em 28.660 matrículas (22%)** — 19.806 "ativas" no cadastro estavam **inativas** no último mês faturado. `app_nrw_hd_rebuild`/`_rebuild_chunk` patcheados (CTE `lig`→view + `ligcad` fallback); dados atuais atualizados in-place (UPDATE `situacao_lig`+`remanejamento_sugerido` a partir da view). A view atualiza junto com cada carga mensal de micromedição → sempre a última situação.
  - **Frontend:** 4 painéis — **Resumo** (cards P1–P5 + remanejamentos + IPS médio + barras de motivos e de códigos SIENGE),
    **Lista operacional** (filtros categoria/motivo/calibre/situação/interno/busca + tabela ordenável + **export .xlsx**), **Mapa
    logístico** (Leaflet + markercluster, pontos coloridos por prioridade) e **Detalhe** por matrícula (stats + mini-gráfico + justificativa +
    ação/código). Novas libs via cdnjs `<script>`/`<link>` no `<head>`: **Leaflet 1.9.4 + Leaflet.markercluster 1.5.3 + SheetJS (xlsx) 0.18.5**.
  - **⚠️ Carga de dados:** o `hd_cadastro` foi populado só com uma **AMOSTRA (~700 matrículas)** para validar o motor/tela
    (carga completa via MCP é inviável — limite de leitura; e a rota via service key foi bloqueada pelo classificador). A **carga
    completa (132k)** é feita por um **script Python local** (`importar_hd_cadastro.py`, psycopg2 + `DATABASE_URL`) que o usuário
    roda com a credencial de banco → UPSERT em `hd_cadastro` + `app_nrw_hd_rebuild()`.
  - **⚠️ Calibrar:** faixas típicas de consumo por calibre (`hd_calibre.cons_tip_*`), classe metrológica default (`hd_config.classe_default='B'`)
    e pesos/limiares são **defaults iniciais** — refinar com ensaios/histórico de trocas. Tabela de vazão E/F adotada = a completa do usuário
    (E=6, F=10, G=15; divergia da 1ª tabela de designação em E=10/F=15). Bloco E (modelo) fica neutro até haver histórico de substituições.
  - **Refino (2026-10-08):** **filtros movidos para o cabeçalho** (categoria/motivo/calibre/situação/posição do padrão, junto do município — `.hdhf` + `hdSyncHeader`/`hdHeaderReset`). **Calibre recomendado** por consumo: função `"11 - perdas_nrw".hd_cal_recomendado(ref)` (menor calibre **in_contrato** cuja faixa cobre o consumo; J–M = fora do contrato) → colunas `cal_recomendado`/`q3_recomendado`/`codigo_recomendado`/`desc_recomendado` + `media_m3h`; o **código de serviço aberto = o do calibre RECOMENDADO** (o que será instalado), com atual→recomendado explícito. `hd_calibre.descricao_servico` (texto SIENGE). **Justificativa virou narrativa** (frase composta) — distinta da lista de `motivos` (tags). **Layout p/ uso diário:** KPIs compactos (P1–P5 clicáveis) + lista à esquerda + painel com **abas Detalhe / Mapa / Visão geral** (`hdTab`/`hdSetTab`); lista de códigos SIENGE com contexto calibre+vazão. `.xlsx` inclui atual+recomendado+código+descrição.
  - **Redesenho (2026-10-08b):** layout reformulado p/ operação — **sem cards de KPI no topo**; **3 distribuições no topo** (Serviço a abrir · Motivos · Adequação) que são **cross-filter** (clicar numa barra filtra a tela inteira em série — `hdF.codigo`/`motivo`/`adequacao`); **mapa + lista embaixo**; **detalhe da matrícula virou POPUP** (modal `mmModal`) ao clicar na linha/ponto, com **visualização da faixa de consumo** (`hdBandViz`: barras do calibre atual × recomendado + marcador do consumo → mostra por que sub/superdimensionado, já que m³/h médio confunde). **Mapa sem cluster** (`L.layerGroup`, pontos individuais) + **seleção por polígono** (desenho manual de vértices → GeoJSON) que filtra espacialmente lista/mapa/distribuições. RPCs de leitura ganharam `p_adequacao`/`p_codigo`/`p_poligono` (filtro espacial `st_contains` sobre `ligacoes.geom`); `app_nrw_hd_detalhe` retorna `calibre_rec` (faixa do recomendado).
  - **Ajustes de layout (2026-10-09):** **4 distribuições no topo** (Serviço a abrir · **Prioridades** P1–P5 · Motivos · Adequação; `hdDistCat`, `hdBars` com `keepOrder`); `.wrap` sem `max-width` na tela de HD (`body:has(#s-hdpri.on) .wrap{max-width:none}` — preenche a lateral); distribuições sem rolagem (`hddistwrap` 340px); mapa e lista do mesmo tamanho (`hdbottom` 1fr 1fr); **popup branco** — `--card` passou a ser definido (#fff claro / #152a31 escuro; antes caía no fallback navy #0f1a1f). sw v220.
  - **Premissas editáveis (2026-10-09b):** **tela escondida de premissas internas** acessível pelo botão **⚙️ Premissas** no cabeçalho (ao lado de Ambos/Betim/Contagem; `#hdPrem`, `.hdhf`, só na tela de HD). Abre em **popup** (`mmModal`) com **visualização OU edição** (`hdPremissas`/`hdPremRender`/`hdPremSave`): pesos do IPS, cortes P1–P4, idade-alta/classe default e as **faixas de consumo por calibre** (`cons_tip_min/max`) — cada premissa com uma **descrição de onde entra no cálculo** da substituição, soma dos pesos ao vivo. Backend: RPCs `app_nrw_hd_premissas()` (lê config+calibre, gate admin|dev) e `app_nrw_hd_premissas_salvar(p_config jsonb,p_calibre jsonb)` (grava e **chama `app_nrw_hd_rebuild()`** → o ranking/tela recalcula na hora; `hdReload()` + invalida `hdDetCache`). **Pesos revisados pelo gestor:** anomalia 15 · idade 21 · mudança 21 · utilização 22 · dimensionamento 21 · modelo 0 (antes 26/21/16/16/16/5). DN alinhados à referência Qn/Inmetro 246 (D=DN30/40 etc.; `dn_rec` é só exibição). sw v221.
  - **Segurança das RPCs de HD (2026-11-06, diagnóstico LGPD, só banco — `docs/migracao_hd_rpc_anon.sql`):** `app_nrw_hd_premissas`/`_premissas_salvar`/`_recompute_derive`/`_rebuild_chunk` estavam executáveis por **`anon`** (grant do PUBLIC padrão), e o gate `v_id is not null and not exists(...)` **deixa passar quem não tem login** (`auth.uid()` nulo). Agora: premissas/salvar só `authenticated` (logado sempre tem uid → o gate admin|dev vale); `recompute_derive`/`rebuild_chunk` **ninguém da API** (internas: chamadas por `premissas_salvar`, que roda como postgres, e pelo rebuild manual no SQL editor). **Cuidado:** função nova no `public` herda `execute` do PUBLIC — sempre `revoke ... from public, anon` (regra §9.4 do CLAUDE.md); e o padrão `v_id is not null and ...` só é seguro se o anon não executa.
  - **Códigos SIGOS editáveis (2026-10-09c):** no modo edição das Premissas, a tabela de calibres também edita **`codigo_servico`**, **`descricao_servico`** e a marca **`in_contrato`** por calibre — permite adicionar/alterar códigos de serviço SIGOS quando são criados/mudados (ex.: trazer J–M pro contrato). `app_nrw_hd_premissas_salvar` grava esses campos (`r ? 'codigo_servico'` → `nullif(btrim(...),'')`, `in_contrato::boolean`) e o rebuild/`hd_cal_recomendado` passam a considerá-los. O rótulo do gráfico **"Serviço a abrir"** usa um **mapa código→CAP dinâmico** (`hdCodMap`, carregado em `hdLoadCodMap` no `hdInit` e atualizado ao salvar) em vez do `HD_COD2CAL` fixo, então não fica "fora" quando um código novo é cadastrado. Popup alargado p/ 720px. sw v222.
  - **Metodologia + cabeçalho enxuto (2026-10-09d):** novo botão **📘 Metodologia** no cabeçalho (`#hdMetodo`, `.hdhf`) → popup `hdMetodologia()` explicando **como a nota IPS é calculada** (passo a passo + os 6 componentes detalhados com fórmula/cortes + exemplo real da matrícula 2212803). **Filtros de calibre/categoria/motivo removidos do cabeçalho** (`hdfCap`/`hdfCat`/`hdfMot`) — o cross-filter por categoria/motivo continua pelos gráficos; restam situação da ligação (`hdfSit`) e situação do padrão (`hdfInt`, antes "posição do padrão"). **Ordem no cabeçalho (tela HD):** Metodologia · Premissas · Ambos/Betim/Contagem (`#zaseg`) · Situação da ligação · Situação do padrão · busca (os 2 botões vêm **antes** do `zaseg` no DOM, escondidos nas demais telas). `#mes`/`#mesDmc` já ficam ocultos no HD. sw v223.
  - **Metodologia dinâmica + exemplo congelado (2026-10-09e):** no popup `hdMetodologia`/`hdRenderMetodologia`, os **pesos** dos componentes, o rótulo **"(maior peso)"**, os **cortes P1–P4** e o **limiar de idade alta** passaram a ser lidos **ao vivo de `hd_config`** (via `hdPremData`, carregado no `hdInit`/`hdLoadCodMap`; se faltar, o popup busca `app_nrw_hd_premissas` antes de renderizar). O **exemplo** (matrícula 2212803) virou um **snapshot congelado** (`const HD_EXEMPLO`) — fixo, com selo "❄ Snapshot fixo" e os pesos de referência que usou; **não muda** se as premissas forem alteradas (evita número incoerente). sw v224.
  - **Seleção do mapa por leaflet-draw + endereço no export (2026-10-15, sw v245):** o **seletor de área do mapa** deixou de ser o desenho manual de vértices (clique-a-clique) e passou a usar o **controle padrão `L.Control.Draw`** (polígono **e** retângulo), **igual ao da programação de pesquisa de vazamento** (`index.html` `ppInit`). Libs novas no `<head>` do perdas.html: **Leaflet.draw 1.0.4** (CSS+JS). As ferramentas moram no canto superior direito do mapa; `L.Draw.Event.CREATED` → `hdSelecionarGeom(geom)` (seta `hdF.poligono` com o GeoJSON cru do shape e `hdReload()`); botão **✕ Limpar seleção** (`hdDrawReset`) zera a área. Saíram `hdDrawClick`/`hdDrawAdd` e o estado `hdDraw`; entraram `hdDrawnLayer`/`hdDrawCtl`. **Export .xlsx** da priorização ganhou **Bairro** e **Endereço** (logo após a Matrícula) — **só no arquivo**, não na lista operacional: `app_nrw_hd_ranking` recebeu `p_incluir_endereco boolean default false` (⚠️ §0.6: a assinatura de 12 args foi **dropada** antes de recriar a de 13) que faz um `left join lateral` em `"0 - vitrine_gis".vw_gis_cadastro_comercial` (por `matricula`+`consorcio`) só quando `true`; `hdExport` chama com `p_incluir_endereco:true`, as telas (lista/mapa) chamam sem o flag → sem custo do join. ⚠️ **rua 99,99% em Contagem/0% em Betim** (a `logradouros` só tem Contagem) — em Betim o `endereco` traz só o número; `bairro` cobre as duas ZAs.
  - **Export CSV do ranking de matrículas (micromedido, 2026-10-15, sw v245):** a **Análise por matrícula** (tela `mm`) ganhou botão **⭳ Exportar CSV** no cabeçalho do bloco "Ranking de matrículas" (`#mmExport`, `mmExport`) — espelha o export da priorização de HD, exporta a **lista filtrada** (consórcio/DMC via `mmDmcSel`, classificação `mmClass`, busca `mmBusca`) paginando `app_nrw_mm_ranking` (`p_limit:500`). CSV com BOM UTF-8, separador `;` e decimais com vírgula (Excel-PT); colunas: Matrícula, Consórcio, Comportamento, Situação, Score, Meses, Média, Mediana, CV, Tendência (slope), Nº zeros, Mín, Máx, Meses irregular, Meses factível. Sem RPC nova.
  - **⚠️ Recomendação por p90+média-4m e filtro "troca efetiva" (2026-10-20d — só DB, sem sw):** corrige o caso em que o motor recomendava **trocar o HD por um calibre IGUAL** (ex.: Y→Y) — descoberto na matrícula 113902859. Eram **84,3k/132k (64%)** recomendando o mesmo calibre, **77,5k deles em medidor novo** (<10 anos) = "trocas fantasma" sem motivo (nem calibre, nem idade); já causaram trocas desnecessárias em campo.
    - **Nova referência de dimensionamento** `ref_dim = greatest(mediana, least(p90, média_4m))` usada em `adequacao` (a `utilizacao` e os demais sub-scores seguem na `ref`=mediana). O `least(p90, média_4m)` **exige que o p90 E a média dos últimos 4 meses concordem** para escalar → **robusto a pico isolado** (1 mês alto não move o p90). Nova coluna `"11 - perdas_nrw".hd_priorizacao.media_4m` (a antiga `media_3m` foi dropada).
    - **⚠️ Recomendação só com margem:** `cal_recomendado` **só muda de calibre quando `adequacao in ('subdimensionado','superdimensionado')`** — i.e. consumo **> 1,5× o máx da faixa** (subdim) ou **< mín** (superdim). **Migração de faixa que ainda cabe no calibre atual (`mudanca`) → mantém o calibre** (não é troca). Antes, qualquer migração marginal gerava upsize. Ex.: 113902859 tem `ref_dim=15`, Y cobre até 10 (1,5×=15) → `15 > 15` é falso → **permanece Y**.
    - **Coluna/flag `troca_efetiva`** = `(cal_recomendado ≠ cap) OU (idade ≥ idade_alta)`. **Os 3 RPCs de leitura filtram por `troca_efetiva` por padrão** (`app_nrw_hd_resumo`/`_mapa` sempre; `app_nrw_hd_ranking` ganhou `p_incluir_sem_troca boolean default false` — ⚠️ §0.6: assinatura de 13 args dropada e recriada com 14) → **saem do radar de quem programa**; o ranking devolve `media_4m`/`p90`/`troca_efetiva` nas linhas. Swaps por idade (mesmo calibre, HD velho) **continuam** no radar.
    - **Efeito:** radar caiu de 132k → **35,9k** itens efetivos (27%); só **28,5k trocas de calibre reais** (24,2k subdim + 4,3k superdim) + 7,4k por idade; **30,8k "mudança de faixa que cabe no calibre"** não geram mais troca. 113902859 → **Y→Y, `troca_efetiva=false`** (fora do radar). **Patches:** `app_nrw_hd_rebuild` e `app_nrw_hd_rebuild_chunk` (computam `media_4m`, `ref_dim`, cal_rec com margem, `troca_efetiva`); dados atuais recomputados por UPDATE in-place + `justificativa` regenerada. **Nenhuma mudança de frontend** (filtro server-side).
  - **Filtro por idade do medidor + "Todo o parque" (2026-10-29, sw v300):** novo painel **Idade do medidor** (largura total, entre as 4 distribuições e o mapa/lista) = **histograma por idade** (colunas 0…29 anos, **30+** e **s/ idade**; `hdIdadeHtml`/`hdWireIdade`/`hdIdadeSum`) com **dois modos exclusivos**: (1) **clique nas colunas = seleção múltipla** (`hdF.idades`, toggle) e (2) **intervalo "De __ até __ anos"** (`hdF.idMin`/`idMax`; só "até 5" = 0–5 anos; Enter ou **Aplicar**). Usar um modo limpa o outro; **✕ Limpar idade** zera. O filtro vale para a tela inteira (distribuições, mapa, lista e export .xlsx). O histograma é calculado **sem o próprio filtro de idade** (as colunas não somem ao selecionar → dá pra somar idades). Resumo no cabeçalho do painel: nº de HDs + **idade média**. Novo select no cabeçalho **`#hdfUni`** (`hdF.uni`): **"Só com troca recomendada"** (padrão = radar `troca_efetiva`, como antes) × **"Todo o parque de HDs"** (inclui os sem troca recomendada → filtrar por idade o parque inteiro). A lista mostra "N HD(s) no parque" nesse modo; o popup do mapa mostra a idade. **Export:** segue limitado a 60 mil linhas (maior IPS) — agora avisa no rodapé do mapa quando corta.
    - **RPCs** (⚠️ §0.6: drop+create, migração `docs/migracao_hd_filtro_idade.sql`): `app_nrw_hd_resumo`/`_ranking`/`_mapa` ganharam **`p_idades int[]`** (faixas: 0..29 = idade exata, **30 = 30+**, **-1 = sem idade**), **`p_idade_min`/`p_idade_max`** (idade crua, inclusivo; sem idade fica de fora) e — `_resumo`/`_mapa` — **`p_incluir_sem_troca`** (o `_ranking` já tinha). `_resumo` devolve também **`por_idade`** (contagem por faixa, sem o filtro de idade) e **`idade_media`**; `_mapa` devolve `idade_medidor`. Todos com default → app em cache (≤ v298) segue funcionando.
  - **Vínculo SIGOS (2026-11-09, só banco — migração `docs/migracao_hd_sigos.sql`, aplicada como `hd_sigos`; tela no PR seguinte):** cruza cada matrícula da priorização com as **OS de troca de HD** do SIGOS (`"17 - sigos".os_aberta` = carteira da última Relação + `os_encerrada` acumulada). **OS de troca** = código da `hd_calibre.codigo_servico` sem espaços (`'117 79 00'`→`'1177900'`) **ou** `desc_servico ilike 'SUBST.HIDROMETRO%'` (pega o 1178000 "embaçado CAP Y").
    - **Helper interno `hd_sigos_situacao()`** (plpgsql de propósito — SQL seria inlinado e rodaria por linha: 8,5 s → 0,64 s; sem grant): 1 linha por matrícula com OS de troca. **`sit`** = `trocado` (Encerrada EXECUTADA, carteira `(E)`, ou motivo **S89 "hidr. já substituído"** — decisão do usuário) › código da OS mais recente da carteira `NP/PR/RE/PE/AV/BL/N` (outro → `OUT`; **BL = bloqueada pela COPASA, status próprio**) › `nao_exec` (só Encerradas sem execução, motivo em `oc`); sem OS = `sem`. **`oculto`** = trocado **depois** da carga do cadastro de HD (`hd_cadastro.importado_em`) → o cadastro ainda mostra o HD velho, então sai da lista por padrão; na próxima carga do cadastro volta a `false` e o motor decide. Também `os/st/cod/srv/eq/resp/ab/lim/vis/n_os/trocado_em` + `hist` (todas as OS). `hd_sigos_col(resp,eq)` = colaborador (resp › 'Equipe <eq>' › `'__sem'`).
    - **`app_nrw_hd_resumo`/`_mapa`/`_ranking`** (⚠️ §0.6 drop+create): + **`p_sigos text[]`** (situações, `'sem'` incluso), **`p_sigos_col text`**, **`p_mostrar_trocados boolean default false`** — **o front atual já passa a esconder os trocados** (128 em 09/11). `_resumo` + `por_sigos` (sem o próprio filtro, com os ocultos), `n_trocados_ocultos`, `sigos_por_categoria` (P1–P5: total/trocado/carteira/nao_exec/sem), `por_sigos_col`; `_mapa` + `sit`, `sig_os`; `_ranking` + `sit, sig_oculto, sig_os, sig_st, sig_cod, sig_srv, sig_eq, sig_resp, sig_ab, sig_lim, sig_oc, sig_vis, sig_n, sig_trocado_em`. `app_nrw_hd_detalhe` + `sigos {sit,oculto,trocado_em,vis,n_os,hist}` e `cadastro_hd_em`.
    - **Novo `app_nrw_hd_sigos_diverg(p_consorcio)`**: OS de troca em carteira (≠ `(E)`) que não batem com a lista — `fora_cadastro` (matrícula fora da priorização) · `sem_troca_recomendada` (`troca_efetiva=false`) · `calibre_diferente` (código da OS ≠ `codigo_recomendado`). Devolve `por_tipo` + `rows`. Em 09/11: 162 · 70 · 30.
    - ~~Gate admin|dev_acesso~~ → **liberado p/ `aux_acesso` em 2026-11-09** (ver abaixo).
    - **Tela (2026-11-09, sw v341):** painel **Situação no SIGOS** (largura total, entre *Idade do medidor* e mapa/lista; `hdSigosHtml`/`hdWireSigos`): barras por situação (`HD_SG`/`HD_SG_ORDER`, **seleção múltipla** → `hdF.sigos`/`p_sigos`; **BL = "Bloqueada pela COPASA" é status próprio**), checkbox **Mostrar já trocados** (`hdF.trocados`; clicar na barra *Trocado* liga sozinho), select de **colaborador** (`por_sigos_col` → `hdF.sigCol`/`p_sigos_col`; `__sem` = "OS sem equipe") e tabela **P1–P5** (`sigos_por_categoria`: total · trocado · em carteira · encerr. s/ exec. · sem OS · % trocado + barra empilhada). Resumo no cabeçalho do painel (`hdSigosSum`): com OS de troca / total, trocados e quantos estão fora da lista. Botão **⚠️ Divergências (N)** abre modal (`hdDivergencias`, cache `hdDivCache` por consórcio) com filtro por tipo e **export .xlsx**. **Mapa:** select **Cor: prioridade × situação SIGOS** (`hdF.cor`; "sem OS" desenhado por baixo) + legenda `#hdMapLg`; popup com a situação/OS. **Lista:** coluna **SIGOS** logo após a matrícula (`hdSigCell`: etiqueta curta + data da troca ou colaborador; tooltip com status/OS/motivo). **Detalhe:** bloco *OS de troca no SIGOS* (`hdDetSigos`) com aviso "trocado depois da carga do cadastro" e tabela com todas as OS. **Export:** +13 colunas (situação, OS, status, código, serviço, equipe, responsável, abertura, limite, motivo, visitas, nº de OS, trocado em).
  - **Acesso do Auxiliar de Programação (2026-11-09, só banco — `docs/migracao_hd_acesso_aux.sql`, aplicada como `hd_acesso_aux`):** a tela abre pelo Auxiliar (`perdas.html?s=hdpri`, aux-solo), mas as RPCs só liberavam admin|dev_acesso → quem tinha só `aux_acesso` via "sem permissão". Gate das RPCs de **leitura** (`app_nrw_hd_resumo/_mapa/_ranking/_detalhe/_sigos_diverg/_premissas`) passou a **admin | dev_acesso | aux_acesso** — igual a `_nrw_fraude_gate`. `app_nrw_hd_premissas_salvar` e `_rebuild*` seguem admin|dev (o aux vê ⚙️ Premissas, mas salvar dá "sem permissão").
- **Fiscalização de irregularidades / fraudes (2026-10-20, tela REAL — `s-fraudepri`, sw v257):** tela operacional p/ o **time de programação** montar a **rota de fiscalização** (export p/ o SIGOS), modelada na Priorização de troca de HD. **Dois caminhos de acesso:** (1) item de menu no **cockpit NRW** — seção "4 · Execução — comercial", `data-s="fraudepri"` (dev_acesso); (2) **Auxiliar de Programação › Serviços comerciais** (`#apFraudePri` em `index.html` → `perdas.html?s=fraudepri`, aux-solo p/ aux_acesso/aprovador/admin). Em `AUX_TOOLS` e `NRW_REAL`. **2026-10-20c (sw v259):** esta tela **substituiu no menu os dois mocks** "Indicativo de fraude" (`fraude`/`s-fraude`) e "Fiscalização de fraudes" (`nrw_fiscalizacao`/`s-nrw_fiscalizacao`) — os dois `<section>` foram **removidos** e o card "Consumo não-autorizado" do mapa de ação (Componentes IWA) repontado p/ `go:"fraudepri"` (as funções mortas `fraude()`/`fiscalizacaoTool()` ficam inacessíveis — `go()` dá no-op em tela inexistente).
  - **Sem motor novo** — reaproveita a classificação de anomalia já pronta em **`"11 - perdas_nrw".mm_matricula_stats`** (score_anomalia/classificação/slope/cv/n_zeros/meses_irregular/meses_factivel). **Universo de suspeitos** = classes `fraude_potencial`, `queda_continua`, `nulo_recorrente`, `factivel`, `instavel` (≈41,4k; exclui estável/crescimento). DMC por matrícula via `mm_dmc_map.codigo_dmc` (join por matrícula **+ consórcio**).
  - **Lentes operacionais** (recortes de priorização, selecionáveis no painel ou no cabeçalho): **grandes consumidores** (média ≥ 50 m³/mês), **consumo com ligação irregular** (`meses_irregular` ≥ 3 = meses faturando volume com a **situação da ligação** `cd_situaca` em Inativo/Factível/Potencial — "cortado mas com água"), **leitura estimada recorrente** (`meses_estimada` ≥ 3 = meses com `qt_vol_est>0`, sem leitura real do hidrômetro), **abaixo da vizinhança** (média < 40% da **mediana do próprio DMC** — CTE `percentile_cont(0.5)` por DMC×consórcio). A coluna **% vizinhança** no ranking = média÷mediana_DMC×100.
  - **⚠️ Correção 2026-10-20b (sw v258):** o `cd_situaca` (R/I/F/P) e o `cd_situa_3` (AA/IA/FA/PA) são a **SITUAÇÃO DA LIGAÇÃO de água** (Real/Inativo/Factível/Potencial — conforme os slides comerciais da COPASA), **não** a situação da leitura. A 1ª versão rotulava `meses_irregular` como "leituras impedidas/estimadas" — **errado**: ele conta consumo em ligação não-Real (sinal de fraude, renomeado p/ "consumo com ligação irregular"). A **leitura estimada** de verdade = `qt_vol_est>0`; criei a coluna **`"11 - perdas_nrw".mm_matricula_stats.meses_estimada`** (backfill em buckets `nu_matricu%4`; **`app_nrw_mm_stats_rebuild` patcheado** p/ computá-la: `count(*) filter (where qt_vol_est>0)`). Duas lentes/colunas distintas agora: **Lig.irreg** e **Estim.**. FR_SIT corrigido (R=Real/Ativa, I=Inativo, F=Factível, P=Potencial). Assinatura: pontos ● coloridos = situação da ligação (I/F/P), ◯ azul = mês com leitura estimada.
  - **RPCs** (definer, gate **admin | dev_acesso | aux_acesso** via helper `_nrw_fraude_gate()` — mais permissivo que o HD p/ cobrir o acesso pelo Auxiliar): `app_nrw_fraude_resumo(...,p_poligono,p_est_min)` (total + por_classe + por_consorcio + contagens grandes/ligirreg/estimada/vizinhança) · `app_nrw_fraude_ranking(...,p_poligono,p_incluir_endereco,p_est_min)` (bairro/endereço via `left join lateral vw_gis_cadastro_comercial` só no export) · `app_nrw_fraude_mapa(...,p_limit,p_est_min)` (lon/lat 4326 via `ligacoes.geom`, top por score, máx 8.000) · `app_nrw_fraude_detalhe(p_matricula)` (stats + **série de 18m da micromedição com `cd_situaca` e flag `est`=`qt_vol_est>0`** + endereço/perfil). Filtro espacial = `st_contains` sobre `ligacoes.geom` (31983), mesmo padrão do HD.
  - **⚠️ Situação da ligação pela micromedição atual (2026-10-22):** a **"situação atual" exibida** (ranking + detalhe) passou a vir de **`"0 - vitrine_gis".vw_gis_micromedicao_atual.situacao_ligacao`** (último mês) via `coalesce(mv.situacao_ligacao, s.situacao_atual)` — ancorando na view a fonte canônica. Na prática **0 divergências** hoje (o `mm_matricula_stats.situacao_atual` já era o cd_situaca do último mês), mas garante robustez se a última competência da matrícula for < o mês global da base. (O mesmo ajuste foi feito, com impacto real, no HD — ver §1 troca de HD.)
  - **Frontend** (`fr*` em `perdas.html`, bloco clássico): 3 distribuições no topo (**Classes de suspeita** · **Lentes** · **Por consórcio**), cross-filter por clique; **mapa Leaflet + L.Control.Draw** (polígono/retângulo, cor #d6336c) que filtra espacialmente a **fila operacional** e o mapa; **export .xlsx** p/ SIGOS (matrícula, consórcio, bairro, endereço, DMC, classe, score, média, último vol, slope, zeros, meses s/ ligação ativa, meses leitura estimada, % vizinhança, situação da ligação). **Assinatura de fraude** no popup (`frDetailHtml`): sparkline de 18m com ● por situação da ligação (I/F/P) e ◯ nos meses de leitura estimada + bloco de estatísticas. Reusa libs já carregadas (Leaflet/Leaflet.draw/SheetJS). **Não há** priorização por DMC nem estimativa de recuperação de volume (fora de escopo por decisão do usuário).
  - **Gate do `perdas.html` alinhado:** a liberação das ferramentas aux (`AUX_TOOLS`) passou a aceitar também **`me.aux_acesso`** (além de `is_admin`/`pode_aprovar`) — consistente com o controle de acesso do próprio Auxiliar de Programação (a ⚙️ geral).
- **Situação dos Imóveis (2026-10-30, tela REAL — `s-situacao`, sw v308):** carteira de fiscalização por **situação da ligação** e por **desde quando** ela está nessa situação — objetivo do usuário: enxergar **onde estão as ligações cortadas e há quanto tempo**, p/ fiscalizar quem foi cortado recentemente e não se religou (provável rompimento do corte). **Dois caminhos de acesso** (igual à Fiscalização): menu do cockpit NRW (*4 · Execução — comercial*, `data-s="situacao"`, dev_acesso) e **Auxiliar de Programação › Serviços comerciais** (`#apSitImoveis` em `index.html` → `perdas.html?s=situacao`, aux-solo p/ aux_acesso/aprovador/admin). Em `AUX_TOOLS` e `NRW_REAL`.
  - **Fonte única:** `"3 - comercial".ligacoes` — `situacao` (CD_SITUACA: R=Real/Ativa, I=Inativa/cortada, F=Factível, P=Potencial) e `situacao_desde` (DT_SITUACA), vindas da carga do cadastro COPASA (`9_sync_ligacoes.py`). **Sem micromedição e sem OS** (decisão do usuário: só situação + data). Universo = todas as ligações (135 mil); as 488 que só existem no banco não têm data (faixa "sem data"). **Dias** = hoje (America/Sao_Paulo) − `situacao_desde`. ⚠️ O dado vale até a última carga: quem foi religado depois ainda aparece cortado — a tela mostra "situações registradas até dd/mm" (`max(situacao_desde)`). Nas ativas (R) a data costuma ser a da última movimentação, não o início da situação.
  - **RPCs** (definer, gate `_nrw_fraude_gate()` = admin|dev_acesso|aux_acesso; migração `sit_imoveis_rpcs`): filtros comuns `p_consorcio`, `p_situacoes text[]` (null/vazio = todas), `p_desde_ini`/`p_desde_fim` (date, inclusivo), `p_sem_data` (só sem data), `p_poligono` (GeoJSON 4326 → `st_contains` em `ligacoes.geom` 31983), `p_busca` (prefixo da matrícula). `app_sit_imoveis_resumo` → `total`, `por_situacao` (ignora o filtro de situação), `por_faixa` (ignora o filtro de data; faixas `0-7`, `8-15`, `16-30`, `31-60`, `61-90`, `91-180`, `181-365`, `1-2a`, `2-5a`, `5a+`, `sem` — helper `_sit_imoveis_faixa(dias)`), `por_consorcio`, `hoje`, `ultima_data`. `app_sit_imoveis_lista(..., p_limit≤2000, p_offset, p_ordem recente|antigo|matricula)` → `{total, rows:[matricula, consorcio, situacao, situacao_desde, dias, bairro, endereco]}` (bairro/endereço via lateral em `vw_gis_cadastro_comercial`). `app_sit_imoveis_mapa(..., p_limit≤150000)` → **array compacto** `[matricula, lat, lon, situacao, dias]` (todas as ligações ≈ 6 MB, ~0,7 s). Helper interno `_sit_imoveis_base(...)` (sem execute p/ anon/authenticated). Tempos medidos: resumo ~1,6 s (4 varreduras), lista ~0,5 s.
  - **Frontend — v2 enxuta (2026-10-30, sw v309, pedido do usuário: "o foco tem que ser no mapa")** (`si*` em `perdas.html`, bloco clássico): **uma barra de filtros** em dropdowns (`<details class="sidd">`, fecham ao clicar fora) acima de um **mapa em largura total** (`height:calc(100vh - 200px)`). **Situação** = caixas de seleção com a contagem de cada situação (`por_situacao`) + "Só cortadas"/"Todas" (padrão `['I']`). **Dias na situação** = "Nessa situação há [X] a [Y] dias" (qualquer um vazio = sem limite; ex.: 5 a 30) + atalhos por faixa com contagem (`por_faixa`) + "sem data"; o front converte dias em datas (`siArgs`: X → `p_desde_fim = hoje−X`, Y → `p_desde_ini = hoje−Y`), **sem mudança nas RPCs**. Busca por matrícula (1 resultado → centraliza e abre o popup), seletor de cor (automática/situação/dias), ⓘ e **um só botão "⭳ Exportar N matrículas"** (N = `total` do resumo; "da área" com polígono). **Sem lista na tela** — `app_sit_imoveis_lista` só é usada pelo export (páginas de 2.000). Pelo Auxiliar (`body.aux-solo`) a coluna lateral some nesta tela e o "‹ AcquaHub" vai para a barra. Mapa: limite das ZAs (`app_limites_zas`, contorno + máscara), mapa/satélite, **L.Control.Draw** (polígono/retângulo filtra tudo), **camada canvas própria** (`siCanvasLayer`, aguenta as 135 mil; redesenho ~350 ms com tudo na tela). Cor automática: 1 situação → por dias na situação; várias → pela situação; cortadas/mais recentes por cima. Clique no ponto = popup (matrícula, situação, há N dias, desde). **Export .xlsx** (`siExport`): Matrícula, Consórcio, Situação da ligação, Situação desde, Dias na situação, Bairro, Endereço.
  - **Cuidado:** `#siMapDiv` tem `position:relative;z-index:0` para os panes do Leaflet (400+) não passarem por cima do cabeçalho fixo `.top` (z-index 5) ao rolar a página — o HD e a Fiscalização ainda têm esse defeito.
- **Balanço hídrico — rastreio dos dados (2026-10-22, tela REAL — `s-nrw_balanco`, sw v270):** a antiga folha mock (proxy do cadastro, `balancoSheet()` removida) virou o **checklist dinâmico de dados do Balanço Hídrico IWA**, escopo **ZA inteira** (sem DMC, sem benchmarking, sem valor/cenários — decisão do usuário). Plano completo: Artifact "Balanço Hídrico IWA" + memória `copasa-nrw-balanco-iwa-plano`.
  - **Tabelas** (`"11 - perdas_nrw"`, RLS sem policy, app-only): `bh_checklist_item` (34 itens A1–F1: grupo, item, `componentes text[]` = células IWA que alimenta, fase, fornecedor, necessidade, **origem** (tabela de origem), **tela** do cockpit, `status_base`/`nota_base` de partida, `status_manual`/`nota`/`atualizado_por`/`atualizado_em` do ajuste) + `bh_checklist_log` (histórico append-only de ajustes). Helpers `"11 - perdas_nrw".bh_fmt(numeric)` (número BR) e `bh_comp(int)` (AAAAMM→MM/AAAA).
  - **RPCs:** `app_nrw_checklist()` (definer, gate admin|dev_acesso) **verifica cada item ao vivo** na tabela de origem (macro_mensal, macro_fechamento, fator_correcao_macro, mm_mensal, hd_cadastro, hd_modelo, mm_matricula_stats, rede, ligacoes, vrps, vw_loggers, mapeamento_pressao, curvas_nivel, ordens_servico [148xxxx/149xxxx], ocorrencia, pesquisa_trecho, linha_base, premissa_contrato) e devolve `status_auto` + `evidencia` (+ `frescor`) por item; **status final = ajuste manual > verificação automática > status de partida**. `app_nrw_checklist_salvar(p_id,p_status,p_nota)` (admin; `p_status null` = volta ao automático; **nota obrigatória**; grava no log). Para incluir verificação automática num item novo: acrescente o bloco no `app_nrw_checklist` e semeie o item.
  - **Frontend** (`bh*` em `perdas.html`): KPIs (temos/em parte/não temos) + "Verificar de novo"; **quadro IWA clicável** (`BH_CELLS`: folhas + células calculadas em tracejado; `BH_EXTRA`: Infraestrutura/UARL e Contrato) colorido pelo agregado dos itens; clicar uma célula abre o **rastreio** (de quais folhas depende) e filtra o checklist; cada item expande com necessidade, fornecedor, origem no banco, botão **"Abrir <tela de origem>"** (`go(it.tela)`), verificação automática, contexto, situação final (com aviso se o ajuste manual difere do automático), formulário de ajuste (admin) e histórico do item. `#zaseg` e `#mes` ficam ocultos nesta tela. Em `NRW_REAL`.
- **Desativação visual do que não é real (2026-10-05):** só **`mm`** (micromedido) e **`macro`** (macromedição)
  têm dados ao vivo via RPC. As outras **11 telas** restantes (após a remoção abaixo) ficam **opacas + selo "exemplo"** no menu
  (`.navi.mock`) e com **banner "🚧 dados de exemplo"** no topo da tela (`.mockbanner`) — **nada apagado, só
  sinalizado/rastreável**. Controle num só ponto: `const NRW_REAL=new Set(['mm','macro','resultado','historico','hdpri','fraudepri','situacao','config','nrw_balanco'])` + `nrwMarkMocks()`
  (marca o menu no load) + `nrwMockBanner(s)` (injeta o banner por tela dentro do `go()`). **Para promover uma
  tela a "real", adicione o `data-s` dela ao `NRW_REAL`** (sai da opacidade e perde o banner automaticamente).
- **Dados (resto):** ainda **snapshot estático** embutido no HTML (15 DMCs, VRPs projetadas, OS por causa,
  auditoria cadastral, reincidência de ramais — extraídos de `"7 - setorizacao".dmc`).
  Indicadores de perda (IPD/%NRW/ILI/MNF) ficam "aguardando Qin/faturamento".
  **Próximo passo:** trocar o snapshot por RPCs `app_nrw_*` (a criar) sobre `"7 - setorizacao"` (geometria/
  cadastro DMC) e `"11 - perdas_nrw"` (`parametros_nrw`, `linha_base`, `medicao_entrada`, `consumo_dmc`).
  Reorg de 2026-09: `dmc` foi de `"6 - analises"` (aposentado) → `"7 - setorizacao"`; as tabelas de
  cálculo/config → `"11 - perdas_nrw"` (*app-only*, sem `USAGE` pra GIS).
- **Estrutura (2026-10-05, enxugada p/ 13 itens; +Acompanhamento do resultado em 2026-10-06 = 14):** 1 Visão (Painel, **Acompanhamento do resultado**, **Histórico por ZA** — 2026-10-29) · 2 Dados & diagnóstico (Análise do
  micromedido, Análise de macromedição, Balanço) · 3 Ação (Componentes IWA, Fraude) · 4 Execução (OS;
  Parque, Fiscalização, Recuperação, Grandes) · 5 Gestão & decisão (Contrato) · 6 Configuração (Parâmetros).
  **21 telas removidas de vez** (não só opacas): DMCs, Ficha, Medições, Consumo, Vazão mínima noturna,
  Eventos, Plano por DMC, HD, Auditoria, Rede, Ramais, Pressão, Renovação, VRPs, Reservatórios, Setorização,
  Leitura, Simulador, ELL, Indicadores, Governança — botões + seções + dispatch do `go()` + entradas de
  `TITLES`/`COMPET` apagados; `go()` ganhou guarda `if(!document.getElementById('s-'+s))return` p/ links órfãos;
  limpos o wiring top-level do simulador (`sp/sh/sk`) e as refs à `dmcs` em `indToggles`/`renderMaps`. As
  **funções de render** das telas removidas ficaram como código morto (não referenciado) — poda futura.
  (removido o subgrupo "Execução — campo & suporte": Pesquisa ativa, Campanhas & step test, Frota de
  loggers, Modelo hidráulico, Balanço energético, Programação de equipes — esses temas já são cobertos
  pelos módulos de campo do próprio AcquaHub, fora do cockpit.)
- **Voltar ao app:** botão fixo `🏠 Voltar ao AcquaHub` no topo da sidebar (fora da `<nav>`, sem
  `data-s` — não entra na lógica de `go()`/`.navi.on`), `onclick="location.href='index.html'"`.
- **Mini-mapas por submódulo:** `miniChoropleth(svgId,legId,tipId,valueFn,label,height)` reaproveita
  `proj`/`pathd`/`centroid`/`scope` do mapa principal — um SVG pequeno por tela, colorido por um valor
  numérico à escolha, com legenda (mín/máx ou "sem dado/plano" quando todo o escopo dá o mesmo valor) e
  clique no setor → `go('ficha')`. Hoje plugado em 6 telas, todas com **dado real já existente** (nada
  fabricado): `rede` (OS/km — `d.osKm`), `pressao_vrp` (redução FAVAD — `VRPMAP`), `auditoria`
  (irregularidades totais — `AUDITMAP`), `ramais` (reincidência agregada por DMC — `RAMBYDMC`, derivado
  de `RAMCAND`), `nrw_os` (OS de vazamento — `d.os`), `nrw_vrp_gestao` (VRPs exist.+proj. — `d.vrpE+d.vrpP`).
  Serve de base pronta para as RPCs `app_nrw_*`: quando o dado virar persistente, só trocar o `valueFn`
  pelo valor vindo do banco — o desenho/legenda/tooltip/clique não mudam.
- **Cuidados:**
  - **`sw.js`:** `perdas.html` está em `ASSETS` e o handler `fetch` trata HTML **por página** (chave
    `./perdas.html` própria — não sobrescreve o cache do `index.html`). Mexeu em `perdas.html`? Suba o
    `coleta-vN` como em qualquer asset.
  - Gate do card ≠ segurança real: qualquer um com a URL abre a página; o overlay + (futuramente) a RLS
    é que restringem. Não colocar segredo no `perdas.html`.
  - Editar o cockpit: o fonte "de trabalho" é o mesmo arquivo; só cuidar do `<head>` próprio
    (doctype+charset) e do overlay `#nrwGate` + guarda no fim ao regerar a partir do mockup.

---

## 8. Projetos · Intervenções — `// MÓDULO PROJETOS / INTERVENÇÕES` · telas `projetos`(hub) / `projeto_campo` / `projeto_det` / `projeto_sup` / `projeto_cfg` / `projeto_acesso` / `projeto_resumo` / `projeto_rel` / `projeto_import` / `projeto_ctrl` / `projeto_qual` / `projeto_pend` / `projeto_mob` / `projeto_crono` (§35)

- **Hub (2026-12-16, sw v632):** o bloco Obras ficou com Intervenções, Cronograma, Ramais, Pendências e Resumo de execução;
  os cards **Plano de ataque** e **Indicadores** (painel externo) saíram do hub, e os subtítulos (`.pjhint`) abaixo de Obras,
  Engenharia e Qualidade foram removidos. As telas `projeto_plano`/`projeto_plano_v` continuam no app, sem entrada pelo hub.

Acompanhamento diário de obra das intervenções (macromedidores, VRPs, redes VCA/HDD, **válvulas**).

- **🧭 Pendências (2026-11-20, sw v440, `docs/migracao_proj_pendencias.sql`):** card no bloco 🏗️ Obras do hub → tela
  **`projeto_pend`** (`pjPendInit`/`pjPendRender`, sem gate — todos consultam). Por intervenção, cada etapa das 5 fases com
  situação **✅ ok · ⏳ em andamento · ⭕ pendente · ➖ fora do escopo** (`pjPdSit`): fases 1/2/3/5 = itens do `proj_calc`
  (doc enviado aguardando aprovação e aprovação aguardando = em andamento; em correção e reprovado = pendente; `nao_aplica` = ok);
  fase 4 = etapas de topo da árvore (`pjPct`: 100% ok, >0 em andamento, 0 pendente).
  **⏸️ Aguardando etapa anterior (2026-11-25, sw v462, `pjPdEsp`):** as travas de fase saíram em 18/11, mas a tela lê o
  pipeline **como se ainda fosse sequencial**, para não cobrar de uma área o que depende de outra. Vira `esp` (aguardando):
  aprovação sem documento (ou com o documento reprovado) — quem deve é quem anexa; item de fase **acima** da alcançada
  (`iv.pipe.fase`) que ninguém mexeu (não `acionavel` e não `enviado`); etapa da Execução com 0% enquanto o pipeline não
  chegou na fase 4. `esp` **fica escondido por padrão** (só aparece em "Ver todas as etapas", esmaecido) e **não conta**:
  fora dos gaps, dos KPIs, do "com pendência" e do filtro "pendência com"; o KPI mostra só "⏸️ N aguardando" (com dica);
  na faixa das 5 fases, fase só com itens aguardando fica cinza. Legado (`pend_legado`) segue com o toggle de sempre.
  Card: faixa das 5 fases (ok/total, Execução em %), lista do que está em aberto por fase (ator, dias e faixa do prazo,
  motivo da reprovação), "Ver todas as etapas" e "Abrir intervenção ›" (`pjOpen(id,'projeto_pend')`, volta "‹ Pendências").
  Filtros (2026-11-25, sw v459): consórcio, tipo, **status com seleção múltipla** (dropdown `.msdd` escopado, `pjPdStWire`,
  `pjPdF.st` = Set; vazio = todos; sw v461: o checkbox fica dentro de `.pjfilt`, então a regra `#projeto_pend .pjfilt .msdd-opt input` anula o flex/padding dos inputs da barra — sem ela o checkbox estica e o texto quebra centralizado), **pendência com** (ator — filtra as intervenções, os gaps, os KPIs **e** a lista de cada
  card: só etapas daquele ator), busca, contar legado (`pend_legado`). Saíram "Pendência em" (fase) e "Ordenar": a lista é
  **sempre pela fase do pipeline** (depois mais pendências, depois código). Cada card tem o botão **Ver/Esconder detalhes**
  (`.pdtog`, chevron) — fechado por padrão (`pjPdF.abre`), a faixa das 5 fases fica sempre visível. Painel **📉 Onde estão
  os gaps** em **ordem do pipeline** (fase → ordem da etapa no modelo); tocar num gap mostra só as intervenções com aquela
  etapa em aberto, cada card **já aberto** e listando **só aquela etapa** (fechar à mão = `pjPdF.fech`; "Ver todas as etapas"
  continua disponível); tocar de novo ou "✕ limpar" volta ao normal.
  Banco: **`app_proj_pendencias()`** (só leitura, `authenticated`) = `proj_calc` de todas as intervenções numa chamada, com os
  campos enxutos (~0,5 s, 69 iv / 1.289 itens em 20/11/2026). **Plano B no front:** se a RPC falhar, chama `app_proj_pipeline`
  uma a uma (6 por vez) — ordem SQL/merge tanto faz. Ensaio de reaterro (natureza `ensaio`) não entra na lista.

- **🔁 Pipeline Engenharia → Qualidade → Obras — BANCO (2026-11-02, `docs/migracao_proj_pipeline.sql`, APLICADA em produção
  em 02/11/2026 — migrações `proj_pipeline` + `proj_pipeline_search_path`; o front vem nos PRs seguintes).** Cada intervenção passa por 5 fases, e cada uma só abre quando a anterior fecha:
  **1 Projeto** (Engenharia insere, liga/desliga etapas, anexa Projeto Executivo/Mapeamento/[HDD] Plano de furo **com
  folha A0–A4** e **Libera**) → **2 Aprovação** (Qualidade aprova/reprova cada documento; reprovação exige comentário,
  volta o documento para quem anexou e avisa essa pessoa) → **3 Pré-obra** (Obras: vistoria cautelar = **link do
  SharePoint** aprovado pela Qualidade, Liberação TransCon/Transbetim [ex-Liberação prefeitura / Autorização de Intervenção
  de Via], GASMIG, Licença ambiental, OS SIGOS — desde 2026-11-11 **só a OS SIGOS trava a Execução** e os demais têm "Não se aplica") → **4 Execução** (a árvore de avanço de sempre) → **5 Encerramento** (relatórios de Obras
  e As built, **todos aprovados pela Qualidade**, + Relatório de Qualidade da Pavimentação anexado pela Qualidade; abre
  com a execução em 100%). Tipos do pipeline (`vw_iv.tipo`): linha `HDD`→`hdd`, outras linhas→`vca`, ponto
  `VRP`→`vrp`, `Valvula`/`Registro`→`registro`, `Macromedidor`→`macro`.
  - **Atores:** Engenharia = admin/`proj_sup_acesso` (`proj_eng_pode`) · Qualidade = `pav_qualidade_pode` (a mesma do
    ensaio de reaterro) · **Obras = admin ou cargo Supervisor de Produção / Coordenador de Serviços / Gestor de Obras / Assistente de Engenharia** (este último desde 12/11/2026, sw v373, migração `proj_obras_cargos_assistente_eng`)
    (`proj_obras_pode`, `app_me.proj_obras`). Quem não é ator só consulta.
  - **Tabelas novas (schema 13, RLS deny-all):** `etapa_modelo` (etapas por tipo: fase, ator, natureza
    doc|aprovacao|link|os|avanco|ensaio, `aprova`, `pede_folha`, `padrao_ativo`, **`prazo_aten`/`prazo_atraso`** em
    dias corridos — ≤aten no prazo, ≤atraso atenção, > atrasado; `aliases` = rótulos antigos do avanço) +
    `etapa_modelo_log` (histórico de prazo) · `intervencao_etapa` (estado atual por etapa: `ativo` = "No escopo?",
    status pendente|enviado|correcao|aguardando|aprovado|reprovado, valor, folha, justificativa, comentário,
    `enviado_por`) · `intervencao_etapa_evento` (append-only: liberado/reaberto/enviado/aprovado/reprovado/removido/
    escopo/legado/fase). Colunas novas: `intervencao_estado.legado`/`liberado_em`/`fase3_em`/`fase4_em`/`fase5_em`/
    `concluida_em`/**`exec_pct`** (gravado por trigger quando a árvore é salva; metro limitado a 100%, documento fora),
    `intervencao_documento.folha`, `intervencao_avanco.etapa` (chave estável da etapa de topo, preenchida por trigger
    a partir do rótulo — renomear rótulo não quebra mais o vínculo).
  - **Tudo derivado na leitura** por `"13 - projetos_obra".proj_calc(kind,gid)`: status geral (`configuracao` ·
    `aprovacao` · `preobra` · `exec_nao_iniciada` · `exec_andamento` · `encerramento` · `concluida`), fases abertas,
    itens acionáveis, **com quem está** (+ pior prazo por ator), progresso da fase, documentos desligados.
    `proj_fase_sync` marca a fase que acabou de abrir (1 vez só) e gera o evento `fase` → aviso.
  - **RPCs novas:** `app_proj_modelo` · `app_proj_pipeline(kind,gid)` (+ histórico) · `app_proj_pipeline_resumo`
    (lista/mapa, sem itens) · `app_proj_fila(ator, legado)` · `app_proj_eventos(de,ate)` (Resumo) ·
    `app_proj_etapa_escopo` (Engenharia, só em configuração; desligar documento que tem aprovação **exige justificativa**,
    que aparece para a Qualidade; etapa com histórico não sai) · `app_proj_liberar(kind,gid,on,arv)` (Engenharia; exige os
    documentos ativos da fase 1 com folha) · `app_proj_etapa_enviar` (documento/link/OS; confere ator e fase) ·
    `app_proj_etapa_avaliar` (Qualidade) · `app_proj_prazo_set`/`app_proj_prazo_log` (admin/Engenharia).
  - **Avisos (trigger em `intervencao_etapa_evento`, tipo `projetos`):** documento com aprovação enviado / projeto
    liberado → Qualidade (`projeto_qual`); reprovado → só quem enviou (`pj:<kind>:<gid>`); Pré-obra e Execução abertas →
    responsáveis de obras (`proj_obras_uuids`); Encerramento aberto → Engenharia (`proj_eng_uuids`).
  - **Mudou para o app em cache (mesma assinatura):** `app_proj_avanco_registrar` exige **responsável de obras** e
    Execução aberta · `app_proj_estado_set` exige Engenharia ou Obras e **só a Engenharia mexe no cadeado** (liberar pela
    árvore segue a regra do Liberar) · `app_proj_doc_set` (tipos de campo: Obras ou Engenharia) registra o envio quando o
    tipo é etapa · `app_proj_doc_remover` recusa documento já aprovado · `app_proj_intervencao_excluir` recusa se a
    Qualidade já avaliou algo · **`app_proj_intervencao_importar` aceita pontos** (`POINT` → `intervencoes_pontuais`, tipo
    obrigatório VRP/Macromedidor/Registro; linha HDD/VCA) e não troca o tipo de intervenção já liberada; devolve
    `erros`/`tipo_mantido` · **`situacao_atual` saiu** das duas tabelas do schema 7 (sem uso; backup
    `"13 - projetos_obra"._bkp_proj_situacao_atual_20261102`) e da `app_proj_intervencoes`.
  - **Legado:** as 47 intervenções que estavam liberadas viraram `legado=true` — pulam os portões de antes da obra
    (fases 2 e 3); o Encerramento abre em 100% como para todas. Documentos já anexados e a OS SIGOS da árvore viraram
    etapas enviadas (evento `legado`). O que faltou antes da obra fica como **pendência do legado** (`pend_legado`): aparece
    na intervenção, mas fica fora das filas e do "com quem está" (`app_proj_fila(…, true)` lista). Sem relógio no legado.
    Backups `_bkp_proj_estado|documento|avanco_20261102`.
  - **Testado com rollback (02/11/2026):** contagens intactas (estado 51, avanço 161, documento 55, 19+42 geometrias),
    status 14 configuração / 18 em andamento / 29 não iniciadas, ciclo completo num ponto novo (recusas de ator, folha,
    justificativa, escopo travado, reprovação+aviso, reenvio, aprovação, fases 3/4/5 com avisos, OS só dígitos),
    importação de ponto e de linha, prazos.
- **🚧 Pré-obra: TransCon/Transbetim, "Não se aplica" e só a OS SIGOS trava (2026-11-11, sw v367,
  `docs/migracao_proj_preobra_nao_aplica.sql`).**
  - **Liberação prefeitura = Liberação Transcon** → ficou uma etapa só, a `alvara` (que já tinha histórico); a `lib_transcon`
    saiu do `etapa_modelo` (nenhuma intervenção tinha dado nela). O **nome segue a região** da intervenção pela função
    `"13 - projetos_obra".proj_etapa_nome(chave,nome,consorcio,cidade)`: ZA1004/Contagem = **Liberação TransCon**, ZA0200/Betim =
    **Liberação Transbetim** (sem consórcio nem cidade: "Liberação TransCon / Transbetim", que é o nome gravado no modelo).
    Usada em `proj_calc` e `app_proj_eventos` (Resumo).
  - **"Não se aplica"** (Obras, botão 🚫 em cada item doc/link da pré-obra — vistoria, liberações, licença — **menos a OS SIGOS**):
    `app_proj_etapa_nao_aplica(kind,gid,chave,p_nao_aplica)`; status novo **`nao_aplica`** (conta como feito, sai da fila e do
    "com quem está") e eventos `nao_aplica`/`aplica`. Na vistoria a **aprovação da Qualidade some junto** (fica inativa).
    Só em item pendente/em correção; **↩ Desfazer** volta a pendente.
  - **Só a OS SIGOS trava a Execução:** em `proj_calc`, `f3` passou a olhar só o item `natureza='os'` da fase 3. Os demais
    documentos da pré-obra continuam abertos com Obras (fila + prazo contado de `fase3_em`) mesmo com a obra em andamento.
    Status `preobra` agora = falta a OS SIGOS.
  - Testado com rollback (11/11/2026, linha 47 / ZA0200): nome "Liberação Transbetim", vistoria "não se aplica" com a aprovação
    inativa, OS SIGOS recusa "não se aplica", lançar a OS abriu a Execução com GASMIG ainda pendente/acionável, desfazer ok.
- **🎛️ Controlador de VRP — tipo novo (2026-12-18, sw v650, `docs/migracao_proj_ctrl_vrp.sql`).**
  - **Sempre ligado a uma VRP que já existe:** do cadastro (`"2 - infra_agua".vrps`, pelo `cd_no_agua`) ou de uma intervenção
    "Instalação de VRP" ainda fora do cadastro (sem VRP do cadastro a até 10 m; pelo `gid`). Colunas novas em
    `"7 - setorizacao".intervencoes_pontuais`: `vrp_cd_no_agua` / `vrp_iv_gid`, cada uma com índice único parcial → **no máximo 1
    controlador por VRP**. `tipo` = `'Controlador de VRP'`; no pipeline `vw_iv.tipo = 'ctrl_vrp'` (caso novo antes de `vrp`, que
    pegava tudo o que não era registro/macro); no front `ctrl_vrp` (`PJ_TIPOS`, cor `#d9480f`).
  - **Nasce só pela tela `projeto_ctrl`** (card "Novo controlador de VRP" em **Gestão Interna › Serviços técnicos › Gestão de VRPs**,
    `#apVrpGrid`; volta para `‹ Gestão Interna`; gate = Gestão de VRPs (`ME.vrp_gestao` / `vrp_pode_gestao()`, inclui `aux_acesso`)
    **ou** Engenharia (`pjPodeEng` / `proj_eng_pode`) — não fica no hub de Projetos):
    lista + mapa das VRPs do consórcio (livre / já tem controlador / selecionada), busca por nome, `cd_no_agua` ou DMC, ficha da
    VRP (origem, DMC, DN, pressões, atuação) e **Vincular** → `app_proj_ctrl_criar(p_cd_no_agua | p_vrp_iv)` cria a intervenção no
    ponto da VRP (código `CTRL-<cd_no_agua>` ou `CTRL-<id da intervenção de VRP>`, cidade/DMC/DN da VRP) e abre a Configuração
    (`pjOpenCfg`) para a Engenharia, que ajusta o escopo e libera; quem é só da Gestão de VRPs cai no detalhe (`pjOpen(id,'projeto_ctrl')`)
    e não libera (`app_proj_liberar` segue só Engenharia). VRP com controlador mostra o código e a fase, com "Abrir intervenção".
    Lista: `app_proj_ctrl_vrps(p_consorcio)`. Tela larga (≥1000 px) como a Mobilização social.
  - **Importação de .gpkg** não cria nem altera controlador (`app_proj_intervencao_importar` recusa id de controlador). **Excluir**
    uma "Instalação de VRP" com controlador ligado é recusado (`app_proj_intervencao_excluir`); excluir o controlador libera a VRP.
  - **Etapas** (`etapa_modelo` tipo `ctrl_vrp`, check do tipo ampliado): **sem fase 1 e sem aprovações da Qualidade** (Liberar não
    pede anexo). Pré-obra: **Protocolo CEMIG** (`protocolo_cemig`, natureza `os` → obrigatório como a OS para o status sair de
    Pré-obra; texto livre, sem selo do SIGOS — `pjEhProt`, `data-eprot`; `app_proj_etapa_enviar` guarda o texto), OS SIGOS,
    Liberação TransCon/Transbetim (`alvara`) e GASMIG (No escopo? / Não se aplica). Execução (`PJ_ARV.ctrl_vrp`, tudo em %): corte
    e vala · eletroduto, caixa de solenoides e conexão VRP–controlador · **reaterro e recomposição numa etapa só** (sem par
    Reaterro→Recomposição de pavimento, logo sem ensaio de compactação) · montagem hidráulica (esperas das solenoides) · poste
    (`ativo:false` por padrão — só quando necessário) · painel/padrão · energia CEMIG · comissionamento · dados no Elipse.
    Encerramento: só o **Databook** (PDF, sem folha, sem aprovação).
  - Cabeçalho da intervenção mostra a VRP (`pjSpecs`, `iv.vrpCd`/`iv.vrpIv` vindos de `app_proj_intervencoes`). BI
    `bi_producao_redes` ganhou o nome do tipo. Testado com rollback (161 VRPs, 13 de obra; duplicado recusado; protocolo com
    letras; status configuração → pré-obra → execução) e a tela num harness local com a lista real.
- **🎛️ Controlador de VRP — Vincular já libera e abre a intervenção (2026-12-18, sw v655, `docs/migracao_proj_ctrl_vincular_liberado.sql`).**
  `app_proj_ctrl_criar` ganhou `p_arv` (drop+create): a tela `projeto_ctrl` manda a árvore padrão do tipo (`PJ_ARV.ctrl_vrp()`) e a
  função grava o estado já **travado/liberado** (`locked=true`, `liberado_em`) e o evento `liberado`, no mesmo passo — sem passar pela
  Configuração, mesmo quando quem vincula é só da Gestão de VRPs (decisão do usuário). Vincular e "Abrir obra" vão direto ao
  detalhe (`pjOpen(…,'projeto_ctrl')`, back "‹ Novo controlador de VRP"). Sem `p_arv` a função cria a obra em configuração, como antes.
  Ajustes de escopo depois seguem pela Configuração da Engenharia (reabrir → ajustar → liberar).
- **🎛️ Controlador de VRP — equipamento com ID próprio + vínculo com a VRP (2026-12-18, sw v652,
  `docs/migracao_proj_ctrl_vrp_equip.sql`).** CAPEX (Projetos) × OPEX (Gestão de VRPs):
  - **A obra** (intervenção tipo `Controlador de VRP`) é a **instalação numa VRP** e não muda de lugar. Código `ICTRL-<cd_no_agua>`
    (ou `ICTRL-<id da intervenção de VRP>`; 2ª obra na mesma VRP = `-2`, `-3`…), projeto "Instalação de controlador · <VRP>".
    Os índices únicos `vrp_cd_no_agua`/`vrp_iv_gid` da obra saíram (viraram índices comuns).
  - **O controlador** é o painel físico, com **ID solto** `CTRL-0001…` (sequência `vrp_controlador_cod_seq`), fabricante, modelo,
    nº de série, chip e componentes — pode mudar de VRP no futuro. Tabelas app-only no schema `8 - coleta_campo` (RLS deny-all,
    sem `gis_*`): `vrp_controlador` (status operacao/estoque/baixado; `origem_kind/origem_gid` = obra que cadastrou, único),
    `vrp_controlador_componente` (tipo, descrição, nº de série, `origem` capex/opex, `instalado_em`/`removido_em` — a troca pela
    manutenção fecha um e abre outro), `ctrl_componente_tipo` (catálogo inicial: CLP/RTU, modem, chip, fonte, bateria, solenoide,
    transdutor de pressão, disjuntor/DPS, outro — **a confirmar com o modelo do painel**).
  - **O vínculo** `vrp_controlador_vinculo` (controlador × VRP do cadastro pelo `cd_no_agua` ou intervenção de VRP pelo gid,
    `inicio`/`fim`/`motivo_fim`, obra que instalou): no máximo **1 vínculo ativo por VRP e por controlador** (índices parciais).
  - **Passagem para a operação:** etapa nova **"Cadastro do controlador"** (`ctrl_cadastro`, fase 5, ordem 505, Obras, natureza `os`
    = o valor é o código do controlador; obrigatória — sem "No escopo?" desligável). Só abre com o **comissionamento em campo a 100%**
    (nó `av_comissionamento` da árvore). Formulário (`pjCtrlEqModal`): fabricante, modelo*, nº de série*, chip e a lista de
    componentes (vem preenchida com o catálogo; ➕ outro com descrição) → `app_proj_ctrl_comissionar(p_gid, p_dados)` cria o
    controlador, os componentes (`origem='capex'`) e o vínculo ativo, e marca a etapa. **Corrigir** = mesmo formulário (mesmo código;
    componentes capex regravados) enquanto não houver componente de origem `opex`. `app_proj_etapa_enviar` recusa `ctrl_cadastro`
    (só pelo formulário); `app_proj_etapa_escopo` não deixa tirá-la do escopo. Leitura: `app_proj_ctrl_dados(p_gid)` (controlador +
    componentes ativos + vínculo + catálogo), carregada no `pjPipeLoad` das obras `ctrl_vrp` (`pjCtrlEqCur`).
  - **Tela Novo controlador:** VRP ocupada = **controlador em operação** (vínculo ativo; mostra código e desde quando) ou **obra em
    andamento** (obra sem controlador cadastrado). `app_proj_ctrl_vrps` devolve `ctrl` {id, codigo, desde} + `obra` {gid, id, status,
    pct, aberta}; `app_proj_ctrl_criar` recusa VRP com controlador em operação ("a troca do painel será pela manutenção") ou com obra
    em andamento. Configuração aberta por essa tela volta para `‹ Novo controlador de VRP` (`pjOpenCfg(id, volta)`); o quadro e o
    aviso do Liberar do controlador não falam mais em documentos de projeto/Qualidade.
  - `app_proj_intervencao_excluir`: recusa a obra cujo controlador já foi cadastrado e a "Instalação de VRP" com controlador em operação.
  - Formulário do cadastro com até 640 px no computador (`.vmmcard.pjcqm` — a regra precisa dos dois nomes, senão o `max-width:400px` do `.vmmcard` vence; sw v653).
  - **OPEX na Gestão de VRPs:** escopo da OS e ficha com o controlador (sw v654) e perguntas do painel + troca de componentes na OS
    de campo (sw v656), substituição do painel e preventiva de ciclo único (sw v657) — ver §15.
- **🏢 Empresa responsável (terceira) nas HDD + filtros de seleção múltipla (2026-12-18, sw v648,
  `docs/migracao_proj_empresa_terceira.sql`).**
  - Primeira linha da **3 · Pré-obra** das intervenções **HDD**: "Empresa responsável" com lista **TechDrill / KGC / Conexão**
    (`PJ_EMPRESAS`, `pjEmpRow`/`pjEmpSalvar`). Quem pode = responsáveis de obras (`proj_ator_pode(uid,'obra')`); os demais só veem.
    Troca/limpeza pede confirmação. **Fica fora do pipeline:** não é etapa do `etapa_modelo`, não conta no "x de y" da fase,
    não entra em fila/prazo/aviso e não trava nada.
  - Banco: `"13 - projetos_obra".intervencao_empresa` (PK kind,gid; check nas 3 empresas; RLS deny-all) + histórico append-only
    `intervencao_empresa_evento` (empresa null = removida). RPCs `app_proj_empresas()` (lista, autenticado; carregada no `pjLoad` →
    `iv.emp = {empresa,por,em}`) e `app_proj_empresa_set(kind,gid,p_empresa)` (só HDD; null/'' limpa).
  - **Filtro de empresa** na lista/mapa de Intervenções (Obras e Engenharia, `pjFemp`) e no **Resumo de execução › Execução**
    (`pjRsEmp`, select; não vale na aba Medição). Só HDD tem empresa: escolher uma empresa esconde VCA/pontuais; "HDD sem empresa"
    lista os trechos HDD ainda sem terceira.
  - **Todos os filtros da tela de Intervenções viraram seleção múltipla** (dropdown `.msdd` de `pjFiltroDd`, que ganhou o rótulo
    "todos" opcional): consórcio, tipo, DMC, status, "com quem está", empresa, medição e pendências. Estado em `Set`
    (`pjFcons/pjFtipo/pjFdmc/pjFst/pjFator/pjFemp`; vazio = todos), compartilhado entre Obras e Engenharia; "com quem está" com
    vários atores = está com **qualquer** um deles. No mapa, os DMCs/limites seguem os consórcios marcados.
- **📎 Vários PDFs por documento do Encerramento (2026-11-18, sw v424, `docs/migracao_proj_doc_extras.sql`).** Relatório de
  Furo/Solda/Estanqueidade, Rel. de Qualidade da Pavimentação, As built e Certificado de calibração aceitam mais de um PDF.
  - O **1º PDF** segue em `intervencao_documento` ("Anexar PDF"/"Substituir 1º", sem mudança). Com ele anexado aparece **➕ Mais
    PDFs** (seleção múltipla) → `app_proj_doc_extra_add(p_kind,p_gid,p_chave,p_nome,p_path,p_folha)` grava em
    `"13 - projetos_obra".intervencao_documento_extra` (RLS deny-all). **Só etapas `doc` da fase 5**, mesmo ator/escopo/fase aberta
    do envio normal; As built pede a folha também nos extras.
  - **Cada PDF a mais é um novo envio** (`proj_etapa_envio`): a etapa volta a "enviado" e a aprovação da Qualidade a "aguardando"
    (aviso pelo trigger de evento; o evento guarda o arquivo novo). Remover um extra (🗑, `app_proj_doc_extra_remover(p_id)`, devolve o
    path p/ apagar do Storage) registra evento `removido` e não mexe no status. Depois de aprovado não entra nem sai arquivo.
  - Leitura: `app_proj_docs_extras_listar` → `pjDocsExtra[chave]`; `pjDocsTodos(chave)` = 1º + extras, usado no relatório da tela
    (Abrir 1, 2…), na seção 4 do PDF consolidado e nos anexos mesclados no fim (`Nome (1/3)`). `app_proj_docs_listar` não mudou
    (app em cache segue vendo só o 1º).
- **📏 Metragem do As built + PDF consolidado para a COPASA (2026-12-10, sw v587, `docs/migracao_proj_asbuilt_metragem.sql`).**
  - **Metragem do as built** = extensão final e oficial. Campo "Metragem (m)" ao lado do anexo do As built: **obrigatório ao anexar**
    (front + `app_proj_etapa_enviar`, que no `as_built` grava o `p_valor` normalizado em `intervencao_etapa.valor`; os outros docs
    seguem com valor nulo). Com o PDF já anexado, **Salvar metragem** → `app_proj_asbuilt_metragem(p_kind,p_gid,p_metragem)` corrige só
    o número (mesmo ator da etapa; **não reabre a aprovação**; evento novo `metragem` no histórico). Aceita "1.234,56"/"194,85"/"194.85"
    (`proj_metragem_norm` no banco, `pjMetrNum`/`pjMetrFmt` no front). As built anexado antes de 10/12 fica com "Falta a metragem".
  - **PDF consolidado (`pjRelDocHtml`) = documento de comprovação para a COPASA:** cabeçalho com **Metragem do projeto** (`extensao_m`)
    × **Metragem do as built** + diferença (m e %); **sem** aprovações da Qualidade, situação do pipeline, Relatório de Qualidade da
    Pavimentação, licença ambiental, vistoria, DMC, ramais e responsável. **1.1 Etapas** virou o **sumário** do relatório (seções +
    cada documento com nº do anexo / nº da OS). Documentos só de `PJ_REL_DOCS` (executivo, mapeamento, plano de furo, TransCon/
    Transbetim, GASMIG, OS SIGOS, rel. de furo, solda, estanqueidade, as built), **só os que existem** (`pjRelItens`); ausente é oculto,
    sem "pendente". Anexos numerados (`pjRelAnexos`: "Anexo N — nome").
  - **Pranchas na folha certa na impressão (corrigido 10/12):** com o `#relatorio` em `position:absolute` (REL_CSS) o Chrome
    ignorava os `@page pjf_*` e o PDF inteiro saía em A4 com a prancha fatiada. O PDF consolidado põe `body.pjRelImp` (tirado no
    Fechar): na impressão o resto do app vai a `display:none` e o `#relatorio` fica `position:static`. Conferido com
    `--print-to-pdf` (Chrome e Edge): corpo em A4 e A0/A1/A2/A3/A4, retrato e paisagem, cada prancha inteira na sua folha.
  - **Relatório de Solda "Não se aplica" (`docs/migracao_proj_solda_nao_aplica.sql`):** trecho HDD sem solda → Obras marca o Relatório
    de Solda (fase 5) como "não se aplica" (só pendente, desfazível), como os itens da pré-obra. `app_proj_etapa_nao_aplica` aceita
    fase 3 doc/link **ou** `rel_solda`; no front a lista `PJ_NA_FASE5`. Conta como feito; no PDF consolidado some (sem anexo).
  - **PDFs repetidos (2026-12-10, sw v588, `docs/migracao_proj_docs_hash.sql`):** o mesmo arquivo anexado em mais de uma etapa
    (em 10/12: 49 intervenções, 54 cópias — quase tudo Executivo + Plano de furo/Mapeamento) entra **uma vez** no PDF consolidado.
    Identidade = eTag (MD5) + tamanho do objeto no Storage, via `app_proj_docs_hash(p_kind,p_gid,p_path)` (só autenticado; `docs`
    = hash de cada anexo, `novo` = hash de um caminho recém-enviado da própria intervenção). `pjRelAnexos` agrupa por hash: 1 anexo
    por arquivo, com os nomes das etapas juntos ("Anexo 1 — Projeto Executivo · Plano de furo"), a folha de quem a informou, e o
    sumário/seção 4 apontam cada etapa para o mesmo nº ("mesmo arquivo de …"). Só pega arquivo idêntico (PDF diferente com conteúdo
    parecido entra duas vezes). **Aviso ao anexar** (`pjDocRepetido`): depois do upload, se o hash bater com o anexo de outra etapa,
    confirma; cancelar apaga o upload. Não bloqueia (um PDF pode cobrir duas etapas). Sem a RPC, nada muda (sem agrupar, sem aviso).
  - **Anexos em sequência + tarja nas pranchas (2026-12-10, sw v589, só front):** os anexos saem depois do corpo, na ordem do
    sumário, em `#relFolhas`: sem folha = bloco A4 com título (`.relAnexA4`); **com folha = direto as pranchas**, sem a antiga página
    A4 "pranchas no fim deste documento". Cada prancha leva a **tarja** (`.relTarja`, `pjTarjaHtml`) no canto superior esquerdo,
    a 1,5 mm do topo (cabe na margem de 10 mm; longe do carimbo, embaixo à direita): "Anexo N — etapas · folha A1 · pág. 1/3",
    letra por folha (`PJ_TARJA_PT`: A0 16 pt … A4 8 pt), texto selecionável no PDF. "Imprimir prancha" também leva a tarja.
    Conferido com `--print-to-pdf` rodando o `pjRelRenderAnexos` real (pdf.js simulado).
  - **Cabeçalho com mapa + fotos por atividade + nome do arquivo (2026-12-10, sw v594):** no PDF consolidado, o bloco 1 traz
    os dados **em lista à esquerda** (Código, Tipo, OS SIGOS, Consórcio, Endereço, metragem do projeto e do as built, DN — **sem a
    diferença** as built − projeto) e **o mapa da intervenção à direita** (`#relMapa`, `pjRelMapa`: mesmo desenho do mapa do
    detalhe — traçado na cor do status + I/F, ou o ponto —, sem controles, **320×240 px fixos** p/ não deslocar na impressão; o
    botão Imprimir espera os blocos do mapa carregarem, até 8 s). O **relatório fotográfico** perdeu as datas: fotos **separadas
    por atividade**, cada uma em ordem cronológica e as atividades na ordem em que começaram (legenda = subatividade). O **nome
    do PDF salvo = nº da OS SIGOS** (`document.title` trocado ao abrir o relatório e restaurado ao fechar; sem OS → código).
    **Correção:** ao abrir a intervenção, `pjPipeLoad` trocava `iv.pipe` pelo retorno de `app_proj_pipeline` (sem `asbuilt_m`) e a
    seção "Liberado para medição" mostrava "sem as built" mesmo com a metragem gravada — agora sai da etapa `as_built`.
    **Nome da etapa** `mapeamento` (HDD) → **"Planta de Esquema Hidráulico"** (`docs/migracao_proj_planta_esquema.sql`, só o nome).
  - **"Não se aplica" no Relatório de Qualidade da Pavimentação (2026-12-11, sw v611, `docs/migracao_proj_rel_pav_nao_aplica.sql`):**
    `rel_pav` entrou em `PJ_NA_FASE5` e na RPC `app_proj_etapa_nao_aplica` (junto do `rel_solda`); quem marca é a Qualidade (ator da
    etapa). Conta como feito e dá para desfazer.
  - **Aprovar item de intervenção legado (2026-12-11, `docs/migracao_proj_aprov_legado.sql`, só banco, aplicado):** `app_proj_etapa_avaliar`
    aceita item `acionavel` **ou** `pend_legado` (legado marca os pendentes das fases 1–3 como pend_legado, fora de fila/prazo, mas a
    tela mostra Aprovar/Reprovar). Antes dava "não há documento aguardando esta aprovação" (ex.: Vistoria cautelar da CON-06-AL-16-F14).
  - **Resumo: busca, OS SIGOS, 4 metragens e Excel (2026-12-11, sw v607, só front):** busca por texto no topo do Resumo (as 2 abas),
    a mesma da lista de Intervenções (`pjBusca(iv,pjRsQ)`; filtros juntos em `pjRsIvOk`). Na Medição, coluna **OS SIGOS** com o selo
    de situação (`sgxS`) e 4 metragens das redes (`pjMedMetr4`): **Projeto** (geometria, `extensao_m`), **Puxamento** (lançado pelas
    equipes; assentamento na VCA), **As built** e **Final (medição)** com a origem (as built; puxamento só com a opção da obra). O
    "Exportar Excel" (`pjRsMedXlsx`, ExcelJS) substitui o CSV: faixa de título com os filtros, situação colorida, situação no SIGOS
    por escrito (1 linha por OS), metragens numéricas, final destacada e linha de total com SOMA.
  - **Resumo › Medição redesenhada (2026-12-11, sw v606, só front):** cada intervenção cai em UMA situação — Não liberada ·
    Liberada com pendência · Liberada sem pendência · Medida com pendência · Medida sem pendência (`pjMedSit4`; a Medida foi
    separada por pendência na sw v613, roxo × azul, também no Excel). Barra única proporcional + botões com o nº de intervenções (sem metragem desde a v609; os totais ficam no cabeçalho da tabela)
    (clicar filtra a tabela; clicar de novo volta a Todas) e uma tabela só (intervenção, situação, pendência, liberada em, medição,
    metragem), ordenada pela coluna Intervenção (nome natural — AL 13 antes de AL 15, F02 antes de F10 —, depois ID; sw v608). O cabeçalho de cada coluna de metragem (Projeto, Puxamento, As built, Final) mostra o total da lista filtrada. Clicar no título de qualquer coluna ordena (1º clique = maior→menor/mais recente; 2º inverte; vazio sempre no fim; `pjRsMedOrd`, sw v612); o Excel segue a mesma ordem. A tela `projeto_resumo` é larga no computador (até 1800 px, como Mobilização social/Cronograma; sw v610). "Por medição" só aparece quando já há medição. O período vale para a data da
    liberação; as não liberadas aparecem sempre. CSV com a coluna Situação, do filtro atual (`medicao_projetos.csv`).
  - **Filtros encavalados (2026-12-28, sw v664):** a grade `.pjf6` (Intervenções e Engenharia · Configuração) tem 5 colunas no
    computador (2 linhas) e 2 no celular; Mapa/Lista ocupa 2 colunas. O encavalamento vinha do `pavCss()`: ele injetava `.msdd-btn` com
    `min-width:180px` para o app inteiro depois de abrir uma tela de pavimento ou o Relatório diário. As regras `.msdd` dele agora
    valem só em `#pavprog`. **Cuidado:** CSS injetado por tela deve ser sempre escopado pelo id da tela.
  - **Filtros de múltipla escolha acima do mapa (2026-12-11, sw v605):** `.msdd-panel` das telas do Projetos com `z-index:1100`
    (as camadas do Leaflet vão de 400 a 1000; com 60 as listas de Medição e Pendências abriam atrás do mapa). Só CSS.
  - **Liberação de trânsito cortada por rua no PDF consolidado (2026-12-11, sw v618):** o PDF da TransCon traz 1 página por rua ×
    período ("…a interditar a Rua X, entre…") e o mesmo arquivo vai em várias intervenções. No anexo da etapa `alvara` (só quando
    o anexo não é compartilhado com outra etapa) entram só as páginas cuja rua interditada é uma das ruas da intervenção
    (`iv.end.ruas`): `pjRelAlvaraPags` lê o texto pelo pdf.js e compara com `pjRuaKey` (sem acento, sem tipo de via, sem
    de/da/dos, número por extenso, sem "s" final, letra dobrada = simples). Nenhuma página casou, PDF escaneado (sem texto) ou
    outro formato (Transbetim = 1 AIV p/ todas as ruas) → arquivo inteiro. O arquivo no Storage não muda; o corte é só no PDF.
  - **Mapas do PDF consolidado viram imagem (2026-12-11, sw v617):** o mapa do cabeçalho e o da Mobilização social eram Leaflet
    vivo e, no PDF baixado, os blocos saíam espalhados fora da caixa. Agora são PNG do `relMapaCanvas` (`pjRelImgMapa`, desenho
    em 2× com `zmax:19`, mostrado em 320×240 / 300×420 px): traçado + I/F ou ponto; buffer, traçado e 1 bola por imóvel. Mapa novo
    em relatório para imprimir = imagem, nunca Leaflet.
  - **PDF consolidado › 2 · Mobilização social (2026-12-11, sw v604, `docs/migracao_proj_rel_mobsocial.sql`):** entre a 1.1 Etapas e o
    Relatório fotográfico (que vira 3; Documentos vira 4 — só quando há mobilização; sem OS o tópico não aparece e a numeração fica
    como antes). `app_proj_mobsocial_os(p_kind,p_gid)`: OS 7327900 a até 35 m, só **EXECUTADA** e **NÃO EXEC. C/ VISITA**, 1 por
    base de 10 dígitos, com o ponto do imóvel. Mapa 300×420 px à esquerda (intervenção, limite de 35 m e 1 bola por imóvel — verde
    = alguma OS executada, laranja = só tentativa; prédio em leque) e, à direita, matrícula · OS · situação (bolinha) da mesma
    altura do mapa, em até 3 colunas (linhas encolhem até 7 px; acima de ~170 OS passa da altura do mapa). O mapa é enquadrado
    antes de desenhar (vetor em mapa sem vista quebra o SVG do Leaflet) e o "Imprimir" espera os dois mapas.
  - **Teste de estanqueidade = Relatório de Estanqueidade (2026-12-11, sw v603 — a v602 tinha um anexo próprio, substituído —, `docs/migracao_proj_estanq_relatorio.sql`, aplicado):** a etapa
    da execução `av_estanqueidade` não tem mais lançamento de % + foto (botão "Ver", sem "Lançar"): segue o documento **Relatório de
    Estanqueidade** (`rel_estanq`, 5 · Encerramento) — anexado = 100%, sem ele = 0%. No banco, `proj_estanq_aplica` roda em toda
    gravação da árvore (trigger BEFORE `proj_estado_estanq`, antes do `proj_estado_pct`) e o trigger `proj_doc_estanq` em
    `intervencao_documento` atualiza a execução ao anexar/trocar/remover. Os 17 lançamentos de % + foto (16 intervenções, todas com o
    relatório) foram apagados (fotos ficaram no bucket sem referência); `proj_avanco_z_estanq` recusa lançamento novo (app em cache).
    No Relatório da intervenção (`pjRel`, "Progresso por atividade") a barra do Teste de Estanqueidade segue o % (não os
    avanços): "pelo Relatório de Estanqueidade" / "aguarda o Relatório de Estanqueidade" (2026-12-16, sw v635); atividade com %
    e sem lançamento mostra a barra com "sem lançamento" em vez de "não iniciada".
  - **Acesso só pela engrenagem (2026-12-11, sw v601, `docs/migracao_proj_acesso_sem_cargo.sql`):** o cargo deixou de liberar
    Obras (`proj_obras_pode`/`proj_obras_uuids`) e Qualidade (`pav_qualidade_pode`/`_uuids`, vale também na Gestão de Pavimento);
    só admin ou a liberação individual. Na virada, quem tinha só pelo cargo ganhou a liberação individual (14 de Obras, 1 de
    Qualidade). `proj_obras_cargos()` ficou sem uso.
  - **⚙️ Acessos do Projetos (2026-12-11, sw v600, `docs/migracao_proj_acessos.sql`):** engrenagem no topo do hub (só admin)
    abre `projeto_acesso` (agora **Projetos · Acessos**, volta p/ Projetos): tabela usuário × **Obras · Engenharia · Qualidade**
    com busca e filtro ("com algum acesso", "com acesso a …") e a contagem por coluna. O switch liga/desliga a liberação
    individual (`perfil.proj_obras_acesso` / `proj_sup_acesso` / `qualidade_acesso`, RPC `app_proj_acessos_set`); quem tem pelo
    **cargo** (Obras: `proj_obras_cargos()`; Qualidade: Técnico de Qualidade / Coord. QSMSS) ou é **admin** aparece marcado e
    travado. `app_proj_acessos_listar` (admin). A Qualidade é a mesma da Gestão de Pavimento › Ensaios. Saiu o 🔐 ao lado de
    Engenharia (e o do `projeto_sup`). **Busca da lista:** sigla curta + número viram um termo só ("AL 13" = "AL13") — antes o
    "13" casava com o F13 de outra AL.
  - **6 · Medição: puxamento + pendência (2026-12-11, sw v599, `docs/migracao_proj_medicao_pend.sql`):** a seção "Liberado
    para medição" virou **6 · Medição**. Rede **sem as built** ganha a opção **"Usar a metragem do puxamento da tubulação"**
    (HDD, `av_pullback`; na VCA, Assentamento de tubulação) como metragem final (`intervencao_medicao.usa_puxamento`; o as built,
    quando existir, sempre prevalece — `pjMedFonte`/`pjMedMetr`). Novo campo **Pendências** (Com/Sem + "Qual pendência?",
    `pendencia`/`pendencia_obs`, só com a liberação; desmarcar a liberação limpa) p/ rastrear o que foi liberado mas ficou "para
    trás". `app_proj_medicao_set` ganhou `p_usa_puxamento`/`p_pendencia`/`p_pendencia_obs` (null = mantém). Lista: filtro
    **Pendências** (multi, Com/Sem) ao lado do Medição (`pjFpend`, `pjFiltroDd` genérico) e etiqueta "Com pendência" no card.
    Resumo › Medição: cartão e tabela **Liberadas com pendência** (aguardando × já medidas, com a descrição), coluna Pendência e
    origem da metragem na lista e no CSV.
  - **Metragem final: projeto OU puxamento (2026-12-11, sw v614, `docs/migracao_proj_medicao_metr_origem.sql`):** a caixinha
    do puxamento virou o seletor **Metragem final (sem as built)** — Aguardar o as built · Puxamento da tubulação · **Projeto**
    (`iv.ext`). Coluna nova `intervencao_medicao.metr_origem` ('pux'|'proj'|null; `usa_puxamento` espelha 'pux');
    `app_proj_medicao_set(..., p_metr_origem)` (null = mantém, '' = sem; tela antiga com `p_usa_puxamento` segue valendo);
    json da medição devolve `metr`. O mesmo seletor (curto) aparece na coluna **Final** do Resumo › Medição p/ quem é de obras,
    só nas redes sem as built — grava na hora (`data-morig`). O as built sempre prevalece. Origem "Projeto" na lista e no Excel.
  - **Excel da Medição com Rua(s) e Bairro(s)** (2026-12-11, sw v615): colunas depois do Tipo, do endereço automático (`iv.end`,
    `pjEndRuas`/`pjEndBairros`; várias ruas separadas por " · ").
  - **Chips de situação com seleção múltipla** (2026-12-11, sw v616): `pjRsMedSit` virou lista; cada chip liga/desliga,
    "Todas" limpa; tabela, totais, barra e Excel (filtros no cabeçalho) seguem a seleção.
  - **Filtro de medição** (2026-12-15, sw v629): seletor só na aba Medição, depois do tipo — Todas as medições / Medição N
    (as que existem nas intervenções) / Sem medição (`pjRsMedNum`); filtra a base antes das situações (chips, barra, tabela,
    totais, Por medição e Excel, que leva o filtro no cabeçalho).
  - **Metragem congelada na medição (2026-12-14, sw v619, `docs/migracao_proj_medicao_congelada.sql`):** até aqui a metragem
    final era calculada ao vivo (as built > puxamento/projeto), então qualquer lançamento mudava o total já medido (ex.: 14.886,86 →
    14.651,99 em 11/12 por exclusão de puxamento e as built novos). Agora, ao informar o nº da medição numa rede, o servidor grava
    `intervencao_medicao.metr_med` + `metr_med_org` ('ab'|'pux'|'proj') + `metr_med_em` (também no `_evento`), calculados por
    `proj_medicao_metr_atual` (mesma regra do front; puxamento = `arv` nó `av_pullback`/`av_assentamento`). Enquanto continuar
    medida (trocar pendência, origem ou o nº) **não muda**; tirar o nº da medição/liberação apaga — única forma de reabrir. Rede sem
    metragem final não pode ser medida. Front: `pjMedCong`/`pjMedMetr` usam o congelado; `pjMedFonteViva`/`pjMedMetrViva` = valor de
    hoje (card mostra "Metragem medida", data e "Hoje daria X m" se divergir; Resumo › Medição marca "congelada" e esconde o seletor
    de origem; Excel "(congelada)"). Assinatura do `app_proj_medicao_set` não mudou. **Medição 1 (dez/2026)** carregada em 14/12 com
    as 85 redes liberadas e a metragem do estado de 11/12 ~19h (14.886,86 m: Betim 6.925,80, Contagem 7.961,06).
  - **Diferenças após a medição no Resumo › Medição (2026-12-14, sw v619):** `pjMedMudou(iv)` compara a metragem congelada com a
    de hoje (`pjMedMetrViva`) e dá diferença + motivo pela origem (as built lançado · puxamento/projeto alterado · origem trocada ·
    sem metragem final hoje). Chip vermelho **Mudou após a medição** (nº de redes + diferença total) ao lado das situações filtra a
    tabela (`pjRsMedDif`); linha destacada, coluna **Após a medição** (diferença, "hoje X m", motivo; ordenável; total no cabeçalho);
    "Por medição" com Total medido · Hoje daria · Diferença; Excel com Hoje daria (m), Diferença após a medição (m) e O que mudou.
  - **Medido por DN (2026-12-16, sw v636, só front):** abaixo de "Por medição", tabela **Medido por DN** com as intervenções
    medidas (com e sem pendência) da lista filtrada (período, consórcio, tipo, medição, busca) agrupadas por `iv.dn`: intervenções,
    HDD, VCA e total medido (metragem medida/congelada, `pjMedMetr`) e pontuais em unidades; DN crescente, "Não informado" no fim
    (`pjMedPorDn`). O Excel ganhou a aba **Por DN** com o mesmo quadro (só as medidas da lista exportada).
  - **Tratar DN não informado (2026-12-16, sw v637, `docs/migracao_proj_dn_set.sql`):** clicar numa linha do "Medido por DN" filtra a
    tabela pelas medidas daquele DN (`pjRsMedDn`, 0 = não informado; marca as situações Medida com/sem pendência; clicar de novo ou
    no botão "DN … ✕" tira o filtro; o filtro vai para o cabeçalho do Excel). Coluna **DN** na tabela (ordenável); sem DN aparece
    "Não informado" e, para Engenharia/Obras, um campo para informar o DN na hora → RPC `app_proj_dn_set(p_kind,p_gid,p_dn)`
    (definer; `proj_ator_pode` eng ou obra; DN 15–2000; altera `intervencoes_lineares/_pontuais.dn`, histórico pelo trigger `a_audit`).
  - **Filtro de DN na barra da Medição (2026-12-16, sw v638, só front):** select **Todos os DNs / DN N / DN não informado** ao lado do
    filtro de medição (`pjRsMedDnSel`, DNs de todas as intervenções do módulo). Usa o mesmo `pjRsMedDn` do clique no "Medido por DN"
    (os dois ficam sincronizados, `pjRsMedDnSync`) e agora vale para a tela inteira: barra, chips de situação, tabela, Por medição,
    Medido por DN e Excel.
  - **Medida não reabre o cadeado (2026-12-16, sw v639, `docs/migracao_proj_lock_medicao.sql`):** trigger `trg_lock_medicao` em
    `intervencao_estado` recusa `locked` true→false quando a intervenção tem nº de medição (cobre `app_proj_liberar` e `app_proj_estado_set`);
    na configuração o botão "Reabrir configuração" some e aparece "Na Medição N — o cadeado não pode ser reaberto" (`pjMedNumDe`). Para
    reabrir, tirar antes o nº da medição. Motivo: o Resumo › Medição esconde as em configuração — a BET-02-SUB-01 (206 m) reaberta em 14/12
    sumiu do total de Betim (6.925,80 → 6.719,80) com a metragem congelada intacta no banco.
  - **% sem arredondar para 100 + etapas fechadas (2026-12-11, sw v598, só front):** `pjPctR` arredonda o % das etapas, da
    árvore e da intervenção mas **só mostra 100% quando está completo** (99,67% = 99%); antes 63 de 63,21 m aparecia como 100% e
    "10 de 10 concluídas" enquanto o banco (`exec_pct` 99,9) mantinha "Execução · em andamento". Para fechar abaixo do projeto,
    Obras usa "Marcar como finalizada". No detalhe e na configuração, **toda intervenção abre com as etapas fechadas** (inclusive
    Execução e Programação; re-render mantém como o usuário deixou) e a **fase atual não tem mais borda azul** (`.pjfase.atual` sem estilo).
  - **Finalizado na perfuração piloto e no puxamento (2026-12-10, sw v597, `docs/migracao_proj_finalizado.sql`):** no painel
    de lançamento dessas duas etapas (HDD, `av_piloto`/`av_pullback`), o responsável de obras toca **Marcar como finalizada**
    quando a atividade terminou abaixo da metragem do projeto: é o ponto final e a etapa passa a contar **100%**, independente
    dos lançamentos (Desfazer volta a contar pela metragem). O nó ganha `fin`/`fin_por`/`fin_em`, gravados só pela RPC
    `app_proj_item_finalizar(p_kind,p_gid,p_chave,p_fin)` (gate `proj_obras_pode`, histórico `finalizado`/`desfinalizado` em
    `intervencao_etapa_evento`); `proj_no_pct` e `pjPct` dão 100% p/ nó `m` com `fin`, e `proj_arv_preserva` mantém o `fin` ao
    gravar a árvore. **Árvore antiga sem `c`** (ex.: linha 23, gravada em 30/10, "Perfuração piloto" sem o "de"): a RPC acha a
    etapa pelo nome e grava o `c` no nó (`docs/migracao_proj_finalizado_legado.sql`, 2026-12-11) — antes dava "atividade não encontrada".
    A **metragem executada continua a real** (Consolidador, RDO, extensão e medição seguem pelos metros lançados).
  - **Sem nome de arquivo (2026-12-10, sw v596, só front):** o PDF consolidado não mostra o nome dos arquivos — nem na seção 3 · Documentos (só "Anexo N", "mesmo arquivo de …" e a metragem do as built) nem abaixo do título das páginas de anexo.
  - **Sem o aviso dos anexos (2026-12-10, sw v595, só front):** a seção 3 · Documentos não tem mais a frase "Os anexos são incluídos na íntegra ao final deste documento…"; os anexos seguem logo depois.
  - **Sem % de execução (2026-12-10, sw v593, só front):** o PDF consolidado não mostra mais o % de execução: saiu o campo da seção 1 (fica Código, Tipo, OS SIGOS, Consórcio, metragens e DN) e o selo "N% execução" do topo (o `.relBadge` fica vazio e escondido só como âncora do logo do `relComLogo`).
  - **Relatório fotográfico por dia (2026-12-10, sw v590, só front):** o PDF consolidado não tem mais "Progresso por atividade" nem
    "Avanços por atividade · subatividade" (quantitativos, %, autor, obs). No lugar, a seção **2 Relatório fotográfico**: as fotos dos
    lançamentos agrupadas pela data de execução (`ts`), legenda = atividade › subatividade; dia sem foto não entra. Documentos viram
    a seção 3 (3.1, 3.2…). A tela "Relatório" do app (não o PDF) continua com progresso e avanços.
  - **Liberado para medição (2026-12-10, sw v591, `docs/migracao_proj_medicao.sql`):** seção nova depois do 5 · Encerramento,
    em **todo** tipo de intervenção. O responsável de obras (`proj_obras_pode`) marca "Liberado para medição" + **data da
    liberação** (obrigatória, não futura) e, depois, **em qual medição** do contrato entrou (Medição 1 = **dez/2026** desde 2026-12-14 — antes jul/2026 —, uma por mês;
    `PJ_MED_INI`). Tabela `intervencao_medicao` (estado atual, 1 por intervenção) + `intervencao_medicao_evento` (histórico),
    RPC `app_proj_medicao_set(p_kind,p_gid,p_liberado,p_data,p_medicao)`; `app_proj_pipeline_resumo`/`app_proj_pipeline`
    devolvem `medicao` {liberado,data,medicao,por,em} e a lista devolve `asbuilt_m`. Lista/mapa (Obras e Engenharia) ganharam o
    filtro **Medição** em seleção múltipla (`pjMedDdWire`, mesmo dropdown `.msdd` das Pendências; vazio = todas) com as
    **3 situações em sequência, sem sobreposição** — 1 · Não liberadas p/ medição, 2 · Liberadas p/ medição (ainda sem medição),
    3 · Medidas (`pjFmed` Set, `pjMedOk`, sw v592) — e o card mostra o selo "Liberada p/ medição" ou "Medição N".
    **Resumo › Medição** (aba nova, `pjRsMedRender`): 3 quadros com as mesmas 3 situações (quantidade + as built), tabela por
    medição e lista das liberadas e medidas com CSV; período = data da liberação (as não liberadas não têm data). Metragem = **as built**, só HDD/VCA; VRP, macromedidor e registro contam como "pontuais".
  - O `responsavel` das redes (`intervencoes_lineares.responsavel` = projetista, ex. INOVA) **não é mais exibido** no app (`iv.resp='—'`
    nas linhas); nos pontos segue o responsável cadastrado.
- **🔓 Sem portões de fase (2026-11-18, sw v420, `docs/migracao_proj_sem_portoes.sql`).** Pedido do usuário: tirar as travas que
  impediam o avanço do pipeline do início ao fim.
  - **Toda fase fica aberta desde o início:** `proj_calc` devolve `aberta` = true nas fases 2–5 (e em cada item delas). A Qualidade
    aprova sem esperar o Liberar, Obras anexa a pré-obra/Encerramento e **lança avanço sem OS SIGOS** nem aprovação da Qualidade
    (`app_proj_avanco_registrar`, `app_proj_etapa_enviar`, `app_proj_etapa_nao_aplica`, `app_proj_reaterro_*` conferem essas flags).
    A fase 1 continua como era (Engenharia edita até o Liberar; depois só item em correção).
  - **Continuam:** os papéis (Engenharia/Qualidade/3 cargos de Obras), o **Liberar exigindo os anexos da fase 1** (ele só manda o
    pacote para a Qualidade) e "Concluída" só com tudo feito. (A trava do ensaio de reaterro → recomposição saiu em
    01/12/2026, v511.)
  - **Fase alcançada ≠ fase aberta:** status, `fase`, "com quem está", `exec_pendente` e os carimbos/avisos de "fase aberta"
    (`proj_fase_sync`) seguem a ordem do pipeline, agora em **`c->'chegou'`** (= o antigo `aberta`). Item de fase ainda não
    alcançada só entra na fila (`acionavel`) se estiver **aguardando aprovação ou em correção**; as pendências comuns só entram
    quando o pipeline chega na fase (as filas não lotam).
  - Front: o aviso da Execução no `projeto_det` virou "Execução aberta" e, se o pipeline ainda não chegou lá, diz em que fase está.
  - Testado com rollback (18/11/2026, 86 intervenções): status/fase/concluída/progresso iguais, `chegou` = `aberta` antigo em todas,
    Execução aberta 42 → 86, 7 documentos já enviados (executivo de 2 em configuração, relatório de furo de 5 HDD em execução)
    entram na fila da Qualidade; OS SIGOS lançada antes do Liberar aceita sem gerar evento de fase.
- **🔁 Pipeline — FRONT (2026-11-02, sw v317).** Depende de `docs/migracao_proj_pipeline.sql` aplicado (sem ele
  `app_proj_pipeline_resumo` falha e toda intervenção aparece como "Em configuração").
  - **Hub em 3 atores:** 🏗️ **Obras** (Intervenções · Resumo · Indicadores) · 📐 **Engenharia** (ex-"Suporte":
    Configuração · Importar · 🔐 acesso) · ✅ **Qualidade** (gate `ME.qualidade`: **Aprovações** = tela nova `projeto_qual` ·
    Ensaios de reaterro → `pavqual`). Gates no front: `pjPodeEng` (= `pjPodeSup`), `pjPodeObras` (`ME.proj_obras`),
    `pjPodeQual`, `pjPodeAtor(ator)`.
  - **Carga (`pjLoad`):** além de intervenções + estados, busca `app_proj_pipeline_resumo` (→ `iv.pipe`: status, fase,
    `atores` com dias/faixa, `prog`, `exec_pct`, `legado`, `aberta`) e `app_proj_modelo` (→ `PJ_MODELO`, 1x por sessão).
    `iv.ptipo` = tipo do pipeline (`PJ_PTIPO`: rede_hdd→hdd, rede_vca→vca, vrp_impl→vrp, valvula→registro, macro_impl→macro).
    **Sem dados de exemplo:** o mock `PJ_IVS` saiu (offline/erro = lista vazia). Tipos do módulo agora são só os 5
    (`PJ_TIPOS`: Rede HDD, Rede VCA, Instalação de VRP / de macromedidor / de registro); `PJ_TIPO_MAP` aceita
    `Registro`/`Macromedidor`.
  - **Árvores (`PJ_ARV`) = só a EXECUÇÃO (fase 4):** OS SIGOS, Autorização de Via e todos os nós-documento saíram (viraram
    etapas). Cada etapa de topo tem a chave estável **`c`** (`pjC(c,nó)`) = `etapa_modelo.chave`. HDD com os rótulos da
    planilha (Mobilização e montagem **de** equipamento HDD · Perfuração **de** piloto · Teste de **E**stanqueidade; sem
    Locação/Sondagem); **macromedidor** (`macro_impl`, árvore nova com Caixa do macromedidor); VRP com "Execução da câmara"
    antes do reaterro. **`pjReconcilia(iv)`** ajusta os snapshots salvos: tira OS/doc nodes, tira Locação/Sondagem do HDD
    só se sem avanço, dá a chave `c` casando rótulo com `nome`/`aliases` do modelo (e troca o rótulo pelo do modelo),
    reordena a câmara da VRP.
  - **Histórico de avanço por chave:** `pjAvancosCur` é indexado por **`pjAvKey(top,caminho)`** = chave da etapa de topo +
    resto do caminho (log: `pjAvKeyLog(e)` usa `intervencao_avanco.etapa`); `pjNodeKey(iv,nó)` p/ a árvore. Renomear o
    rótulo de topo não perde mais o vínculo. Gantt do relatório casa por `e.etapa===n.c`.
  - **% de execução:** `pjPct` não conta documento e **limita metro a 100%**; nó com exec > meta mostra o selo "acima da
    meta". `pjStatusLegacy` (cfg/new/run/done) só alimenta a coluna `intervencao_estado.status` (compatibilidade).
  - **Lista/mapa (`projeto_campo`/`projeto_sup`):** status geral = `PJ_PST` (7 status, cor por fase); select **Status**
    (montado em `pjInit`; a lista geral não mostra "Em configuração"), select novo **Com quem está** (`pjFator`; padrão
    "Todos os atores" — v318, rótulo curto p/ não cortar; os 5 filtros quebram em 2–3 linhas no celular), chips de
    **prazo** (`pjRenderPrazo`, pior faixa — reaproveita `.pavchip`), legenda de status sob o mapa. Card: pílula do status,
    chips do ator com dias (`pjAtorChips`), progresso da fase ("Pré-obra 4/6"), selo legado, % de execução. Mapa: cor do
    marcador/traçado = status (a paleta por gid saiu). **Início/fim dos trechos (2026-11-25, sw v460):** cada rede HDD/VCA
    ganha um círculo verde **"I"** no 1º vértice e um quadrado vermelho **"F"** no último (`pjPontaIcon`), ~11 px p/ dentro
    da linha (`pjPontaPos`) p/ que, onde dois trechos se encontram, o F de um e o I do outro fiquem lado a lado; só
    aparecem com zoom ≥ 16 — de 16 a 17 só um ponto pequeno (8 px, sem letra), a partir de 18 com a letra I/F (14 px); antes (até v624) era zoom ≥ 14 com 16 px e as pontas escondiam os trechos (`PJ_PONTA_ZOOM`/`PJ_PONTA_ZOOM_G`, ícone trocado no zoom, camada `pjMaps[ctx].ends`, `pjPontasZoom` no `zoomend`); passar o mouse no
    trecho ou numa ponta engrossa o trecho inteiro; legenda "Início/Fim do trecho" sob o mapa. **Popup + seleção (2026-11-25, sw v462):** tocar num trecho
    (ou numa ponta I/F) ou num ponto não abre mais a intervenção direto: abre um popup (`pjMapSel`) com tipo, local, status,
    barra de **% executado** e tabela: **código da folha** (`codigo_do_documento`), **ID** (`id` da intervenção, ex.
    CON-08-AL-13-F09 → `iv.ref`), fase atual do pipeline, **com quem está** (atores de `pipe.atores` e nº de itens), extensão,
    DN/material, DMC, responsável e consórcio (linhas vazias somem) — e 2 botões — **🧭 Navegar** (Google Maps até o **início do trecho**, ou até o ponto)
    e **Abrir trecho ›** (`E.open`, igual ao clique antigo). O selecionado ganha **destaque** (halo branco com contorno escuro
    por baixo + linha mais grossa; no ponto, anel) até o popup fechar (`popupclose` → `pjMapDesel`; `M.pop` é gravado antes do
    `openOn` para o fechamento do popup anterior não apagar o destaque novo; o clique do botão é delegado no `getElement()` do próprio popup, porque `popup.update()` refaz o conteúdo). O sentido é o da
    geometria em `"7 - setorizacao".intervencoes_lineares` (ordem dos vértices do projeto importado).
    **Mapa alto + tela cheia (2026-12-01, sw v509):** `.pjmapl` = 78vh (mín. 560 px) para o popup completo caber; popup com
    largura/altura/margens calculadas do tamanho do mapa (`pjPopOpt`; no celular abre abaixo dos botões; rola por dentro se passar). Botão **⛶ / ✕** (`pjMapCheioBtn`, canto superior
    direito, sob o 🛰️) expande para a janela toda (`.pjmapl.cheio`, fixed, z 1500; não usa a Fullscreen API, que falha no
    iPhone) e volta; Esc, "Abrir trecho" e `irPara` também recolhem (`pjMapSai`). Vale em Obras e na Engenharia (mesmo `pjRenderMap`).
    **Diâmetro (2026-12-01, sw v510, `pjDnTxt`):** linha própria "Diâmetro" no popup e no cabeçalho (`pjSpecs`, em `projeto_det` e
    `projeto_cfg`) e, desde a v512, nos cards da lista (`pjRenderList`), vinda do `dn` do cadastro; sempre aparece — sem dado mostra "não informado". Material virou linha/rótulo à parte.
  - **Etapas (`pjEtapasHtml(iv,ctx)` + `pjWireEtapas`):** fases 1–5 em acordeão (`details.pjfase`, abre a fase atual); cada
    etapa mostra ator, situação (`pjEtapaSit`), relógio/faixa, selo "pendência do legado", info (arquivo + folha, link,
    OS, comentário, justificativa) e histórico (eventos). Ações por permissão + etapa aberta: documento = **folha A0–A4**
    (`PJ_FOLHAS`, obrigatória quando `pede_folha`) + PDF (`pjEtapaAnexar` → `fotos-campo/projetos/<kind>/<gid>/<chave>_<uuid>.pdf`
    → `app_proj_etapa_enviar`, apaga o arquivo antigo); link da vistoria e OS SIGOS (`pjEtapaValor`); Aprovar/Reprovar
    (`pjAvaliarModal`, motivo obrigatório na reprovação). Na configuração (`ctx='cfg'`) cada documento/link/OS tem o
    toggle **No escopo?** (`pjEtapaEscopo`; justificativa em modal quando o documento tem aprovação; travado com histórico
    ou depois de liberar).
    **Uma linha por documento (2026-12-01, sw v513):** o documento e a sua aprovação viraram uma linha só
    (`pjEtapaRow(iv,it,ap,ctx,ev)`); as fases 1 e 2 são uma seção única, **"1 e 2 · Projeto e aprovação"** (no banco seguem duas fases);
    link e OS a preencher ocupam a linha inteira sob o nome. Cada linha tem
    marcador (○ falta · ● aguardando · ✓ · !), nome, frase da situação com responsável e prazo (`pjEtapaFrase`), arquivos em chips que
    abrem ao tocar e só a ação da vez à direita (borda azul = há ação para você). Substituir, mais PDFs, remover, alterar OS e
    histórico ficam em "Mais opções". O cabeçalho da fase conta **linhas** (a fila/o card da lista seguem contando etapas do
    banco) e a fase não fecha sozinha depois de uma ação (`data-fk`). Permissões e RPCs não mudaram.
    **Execução dentro do bloco 4 (2026-12-01, sw v514):** a árvore saiu do rodapé e mora no acordeão "4 · Execução"
    (`pjEtapasHtml(iv,ctx,exec)`; `exec` = html do `pjRenderDet`, lançamentos, ou do `pjRenderCfg`, escopo). Abre sozinho na fase 4,
    para quem lança avanço (`pjExecOk`) e na configuração ainda não liberada; mantém aberto/fechado no re-render (`data-fk`).
    **Execução simplificada (2026-12-01, sw v515):** no campo a árvore é a `pjCampoHtml` (a `pjNodeHtml` ficou só com a configuração).
    Uma linha por etapa com marcador (✓ · andamento · a fazer); etapa concluída fica discreta e lança por "Mais opções". Valas do HDD
    em cartões (`pjXVala`): Escavação · Reaterro · Pavimento a um toque, com tipo, adicionar e remover; o grupo abre sozinho enquanto
    não acaba. Lançamento (`pjXPainel`) = quanto + foto (1 a 3, obrigatória) + Salvar; a data é agora, salvo "mudar data";
    observação, foto da galeria e histórico abrem em links. OS SIGOS e ensaio ficam no painel da Recomposição ("definir ensaio" /
    "ensaio reprovado" aparecem na etapa fechada). Sem faixa verde e texto de ajuda: só há aviso para quem não pode lançar, que
    consulta o histórico. RPCs e regras não mudaram.
  - **Configuração (`pjRenderCfg`):** cartão **Liberar** (`pjLiberar` → `app_proj_liberar` com a árvore; desabilitado
    enquanto faltar documento da fase 1 com folha, exceto legado) / **Reabrir configuração** (2º toque se houver avanço) ·
    Etapas · Projeto 3D (VRP) · Escopo da execução (árvore). A seção antiga "Documentos" (`PJ_DOCS`) saiu.
  - **Detalhe (`pjRenderDet`):** anel com % de execução, pílula de status + chips do ator, **Etapas** e a árvore de
    **Execução**. Lançar avanço = **`pjExecOk`** (fase 4 aberta **e** responsável de obras) — substitui o antigo `pjLocked`
    no modo campo. `pjOpen`/`pjOpenCfg` carregam `pjPipeLoad` (→ `pjPipeCur` = itens + eventos).
  - **Qualidade (`projeto_qual`, `pjQualInit`/`pjQualRender`):** fila de `app_proj_fila('qual', legado)` — card com
    intervenção, etapa, relógio, Abrir documento (com folha)/vistoria, Aprovar/Reprovar e "Intervenção ›"; checkbox
    "Mostrar também as pendências do legado"; lista dos documentos tirados do escopo com a justificativa.
  - **Relatório:** seção **Etapas e aprovações** (`pjRelEtapasHtml`, última avaliação com quem/quando/comentário);
    documentos = etapas de documento (`pjPipeDocs`) com situação e folha; PDF consolidado ganha a tabela de etapas
    (1.1) e a OS SIGOS vem da etapa.
  - **Avisos:** `supGoAct('pj:<kind>:<gid>')` recarrega e abre a intervenção; `projeto_qual` está em `SCREENS`;
    `NTF_ICON.projetos='📐'`.
- **🔁 Pipeline — PR 3 (2026-11-02, sw v319).** **Importar** lê linhas e pontos do mesmo .gpkg (`pjGpkgWKT` decodifica POINT; ponto exige tipo
  VRP/Macromedidor/Registro; sem `situacao_atual`; mostra `erros`/`tipo_mantido`) + **templates .gpkg** lineares/pontuais (`pjImpTemplateGpkg`,
  sql.js, SRID 31983). **⏱️ Prazos das etapas** (`projeto_prazos`; admin/Engenharia editam via `app_proj_prazo_set`, histórico `app_proj_prazo_log`;
  tela mostra prazo_aten+1/prazo_atraso+1). **Resumo**: filtro de ator, 📌 Situação atual (status × tipo + pendências por ator), 🔁 Pipeline no
  período (`app_proj_eventos`; desde 2026-11-18, sw v423, **só os cartões de contagem** — a lista de eventos por dia foi removida a pedido), CSV com coluna Registro. Etapa em correção mostra o motivo da reprovação na linha do documento.
- **🔁 Pipeline — PR 4: ensaio de reaterro no projeto (2026-11-02, sw v320, `docs/migracao_proj_reaterro.sql`).** Todo **bloco**
  ativo da execução com `Reaterro…` + `Recomposição de pavimento` (Vala N, Câmara da VRP, Caixa do macromedidor, Obra civil,
  Peça N, Obra civil da caixa da interligação; na VCA o bloco é a **raiz**) só libera a Recomposição com o **ensaio de
  compactação aprovado pela Qualidade** — mesma fila/formulário do pavimento (`pavqual`/`pavqual_ens`).
  - **Banco:** `"13 - projetos_obra".proj_reaterro` (1 pedido por `kind,gid,bloco`; `bloco` = chave da etapa de topo + resto do
    caminho do grupo, `''` = raiz; `rotulo` = caminho legível; status `aguardando|aprovado|reprovado|legado`; `pedido_por`/
    `ult_por`). `pav_reaterro_ensaio`/`pav_reaterro_evento` ganharam **`proj_reaterro_id`** (`pav_id` aceita nulo; check
    exatamente um dos dois; evento `pedido` novo). Helpers `proj_reat_bloco_key`/`proj_reat_filhos`/`proj_reat_no`/
    `proj_reat_hist`/`proj_reat_lbl`.
  - **RPCs:** `app_proj_reaterro_listar(kind,gid)` (leitura) · `app_proj_reaterro_solicitar(kind,gid,bloco_caminho,lat,lon,precisao)`
    (Obras; Execução aberta; confere na **árvore gravada** reaterro ativo em 100% — o front grava a árvore pendente antes) ·
    `app_proj_reaterro_refeito(id,data)` (Obras) · `app_proj_reaterro_ensaio(...)` (Qualidade; igual ao do pavimento com
    `p_req_id`; distância até a geometria da intervenção) · `app_qual_reaterro_fila(consorcio)` = `{pav: app_pav_qual_listar,
    proj: [...]}` (a `app_pav_qual_listar` não mudou). **Trava no servidor:** `app_proj_avanco_registrar` (mesma assinatura)
    recusa `<bloco> › Recomposição de pavimento` sem pedido `aprovado`/`legado` quando o Reaterro do bloco está no escopo.
  - **Avisos (trigger em `proj_reaterro`, tipo `projetos`):** na fila (pedido ou refeito) → Qualidade (`pav_qualidade_uuids`,
    link `pavqual`); resultado → quem pediu e quem devolveu (`pj:<kind>:<gid>`). O trigger de resultado do pavimento ignora as
    linhas de projeto.
  - **Legado:** na virada, os 29 blocos de intervenção legado com Recomposição lançada (12) ou Reaterro 100% (17) viraram
    `legado` (não travam); os 7 reaterros parciais seguem a regra nova.
  - **Front:** `projeto_det` carrega `pjReatCur` (`pjReatLoad`); `pjReatBloco(iv,nó)` acha o bloco da Recomposição e
    `pjReatBox` mostra embaixo dela: 🔒 travada (reaterro < 100%) · **🧪 Solicitar ensaio de compactação** (Obras, GPS se ≤ 50 m) ·
    aguardando com prazo (`etapa_modelo` `ensaio_reaterro`, 1/2 dias) · reprovado com motivo + **Reaterro refeito em [data]** ·
    aprovado com laudo. Sem aprovação o "＋ Lançar" da Recomposição some. Na `pavqual` os pedidos de projeto viram "pontos"
    (`pqlProjGrupo`) com título **📐 HDD <id> · Vala 1**; o formulário grava por `app_proj_reaterro_ensaio` (fila offline). Se a
    RPC nova falhar, a fila cai para `app_pav_qual_listar`.
  - **Complemento (2026-11-03, sw v322, `docs/migracao_proj_reaterro_resumo.sql`, achados do QA em produção):** a trava também
    vale ao **gravar a árvore** — `app_proj_estado_set` (mesma assinatura) recusa subir o % da Recomposição de um bloco com Reaterro
    no escopo sem pedido `aprovado`/`legado` (compara com a árvore gravada via `proj_reat_blocos(tipo,arv)`; antes só o
    `app_proj_avanco_registrar` barrava, e uma chamada direta à API passava). **Resumo:** `app_proj_eventos` traz também os
    eventos do ensaio de projeto (natureza `ensaio`: `ensaio_pedido`, `reaterro_refeito`, `ensaio_aprovado`, `ensaio_reprovado` —
    nomes próprios p/ não somar com aprovação de documento); a tela ganhou os KPIs "ensaios de reaterro pedidos / aprovados /
    reprovados" e o CSV marca esses registros como **Ensaio**.
- **Mapeamento de interferências só no HDD (2026-11-03, `docs/migracao_proj_mapeamento_hdd.sql`, só banco):** a etapa
  `mapeamento` e a aprovação `aprov_mapeamento` saíram do `etapa_modelo` de VCA, VRP, registro e macromedidor (nenhuma
  intervenção desses tipos tinha usado). Nesses tipos a fase 1 é só o **Projeto Executivo** (Liberar pede só ele) e a fase 2 só
  a aprovação dele; o HDD segue com Executivo + Mapeamento + Plano de furo. O seed do `migracao_proj_pipeline.sql` já está com `{hdd}`.
- **Relatórios de Furo e de Solda sem aprovação da Qualidade (2026-12-02, `docs/migracao_proj_sem_aprov_rel_hdd.sql`, só banco):**
  as etapas `aprov_rel_furo` e `aprov_rel_solda` saíram do `etapa_modelo` do HDD. No Encerramento esses dois relatórios contam
  como feitos assim que a Obra anexa; a Qualidade segue aprovando os demais documentos de Obras e o As built. Os pedidos que
  aguardavam na fila foram apagados; aprovações antigas e eventos ficam no histórico. O seed do `migracao_proj_pipeline.sql`
  ainda traz as duas linhas — esta migração vem depois.
- **🔁 Pipeline — PR 5: tamanho da folha (2026-11-02, sw v321, só front).** **No anexo** (`pjEtapaAnexar`) com folha escolhida,
  `pjFolhaConfere` lê as páginas pelo pdf.js e compara com `PJ_FOLHA_MM` (ISO A0–A4, ±5 mm, qualquer orientação, `pjFolhaDe`);
  se alguma página não bate, pede confirmação (diz o tamanho real e a folha que ele parece ser). Sem pdf.js/PDF ilegível não bloqueia.
  **No PDF consolidado** (`pjRelPdf`/`pjRelRenderAnexos`): documento com folha não entra mais em A4 — cada página vira imagem a
  ~150 dpi (teto ~16 MP, limite de canvas do celular; A1 ≈ 144 dpi, A0 ≈ 100 dpi) e vai para `#relFolhas`, no fim, num
  `@page` nomeado do tamanho da folha sem margem (`pjf_<folha>_P|L`, orientação da própria página; CSS em `pjFolhaCss`). Na tela
  as pranchas aparecem reduzidas, cada uma com **🖨️ Imprimir prancha** (`pjImprimirPrancha`: janela só com a prancha, plano B se o
  "Salvar PDF" não mantiver folhas de tamanhos diferentes). "Abrir" continua abrindo o PDF original.

- **⭐ Reground nos dados reais (2026-09-25):** `PJ_IVS` deixou de ser mock — agora é **carregado do banco** por
  **`pjLoad()`** (RPC **`app_proj_intervencoes`**, gated admin/`dev_acesso`) a partir das tabelas-base
  **`"7 - setorizacao".intervencoes_pontuais`** (21: VRP 16, Valvula 5) e **`intervencoes_lineares`** (1 rede),
  importadas do GeoPackage `CRONOGRAMA_MG`. `pjLoad` roda no dispatch de cada tela do módulo (`pjLoad().then(...)`),
  mapeia o **`tipo`** real → tipo do módulo (`PJ_TIPO_MAP`: VRP→`vrp_impl`, Valvula→`valvula`) e
  instancia a **árvore-modelo** do tipo (`PJ_ARV[tipo]()`, zerada). As coords reais (GeoJSON 4326) são
  **normalizadas** no mapa esquemático (viewBox 100×62, bbox→[8..92]×[8..54], y invertido). Toda intervenção
  recém-importada entra **`locked=false`** (em configuração no Suporte). O mock antigo de 6 IVs vira só fallback
  (mostrado se a RPC falhar/offline).
- **Mapa Leaflet real (2026-09-25):** `pjRenderMap` deixou de ser o SVG esquemático — agora é **Leaflet**
  (`mapAddCamadaBase`, um mapa por contexto em `pjMaps[ctx]`, `L.layerGroup` recriado a cada refresh). Pontos =
  `circleMarker` coloridos por tipo (`PJ_TIPO_COR`, hex que espelha as CSS `--t-*`, porque Leaflet não aceita
  `var()`), linhas = `polyline`; tooltip com código+tipo, clique abre a intervenção. `iv.ll`=[lat,lon] / `iv.lls`
  (do GeoJSON 4326). ⚠️ **Cuidado:** `fitBounds` roda **dentro** do `setTimeout` do `invalidateSize` (senão, com o
  container ainda sem tamanho, o zoom trava no `maxZoom` centrado no meio). `pjSetView('mapa')` também dá
  `invalidateSize`. Containers `#pjMapaL`/`#pjSupMapaL` (46vh).
- **Persistência por snapshot (2026-09-25):** schema **app-only `13 - projetos_obra`** + tabela
  **`intervencao_estado`** (`kind`,`gid`, **`arv jsonb`** = snapshot da árvore, `locked`, `status`, quem/quando;
  RLS deny-all, acesso só por RPC). RPCs **`app_proj_estados`** (lê todos) e **`app_proj_estado_set`** (upsert),
  definer, gated admin/`dev_acesso`. No `pjLoad`, após instanciar os templates, **sobrepõe** o estado salvo
  (arv/locked/status). Salva (debounce 500 ms — `pjSave`/`pjSaveNow`, chave `kind|gid`) em **toda mutação**:
  toggle "No escopo?", quantidade (±), tipo de peça, registro, **cadeado** (liberar/reabrir) e **lançamento de
  avanço** no campo — o "Lançar avanço" agora é **real** (lê o input `.pjinp` e soma ao `%`/`exec` da folha) e
  persiste. `pjLeafHist` (histórico fabricado) foi zerado e `hasAdv` usa `pjHasAdv` (avanço real).
- **OS SIGOS da recomposição de pavimento (2026-11-13, sw v378, `docs/migracao_proj_recomp_os_sigos.sql`):** todo nó
  "Recomposição de pavimento" do `projeto_det` mostra o campo **OS SIGOS da recomposição** (`.pjrecosinp`, só Obras edita; os
  demais veem o número). O valor mora **no próprio nó** da árvore (`sgos` + `sgos_em`, gravados pelo `pjSave` →
  `app_proj_estado_set`, sem RPC nova). Checagem = a do vínculo SIGOS: selo `sgxS` ao lado + aviso ao digitar (`.pjrecosinp` em
  `SGX_INPUTS`). No banco, `vw_os_vinculo` ganhou o ramo projetos/**"OS da recomposição"** (ref = `kind:gid:rótulo do bloco`, via
  `proj_reat_blocos`; `estado_app='executada'` com recomposição 100%) com divergências próprias, e `app_sigos_os_corrigir` corrige
  dentro da árvore só no bloco do ref (helper `proj_rec_sgos_set`). A regra antiga de divergência de projetos ficou só para a OS da pré-obra.
- **🔁 Trocar documento depois de aprovado (2026-12-02; executivo no #497 sw v524, todos os PDFs no sw v527 —
  `docs/migracao_proj_troca_docs.sql`, que substitui `migracao_proj_troca_executivo.sql`):** todo documento de etapa (natureza `doc`,
  qualquer fase — Projeto Executivo, Mapeamento, relatórios do Encerramento, documentos da pré-obra…) pode ser trocado por quem é o
  ator dele a qualquer momento, mesmo aprovado pela Qualidade e com a fase 1 fechada pelo Liberar (`pjEtapaRow` → `trocaDoc`; botão
  "Trocar PDF" em *Mais opções*). Com o documento aprovado, o app confirma antes (`pjDocAprovado`) — também ao adicionar ou remover PDFs
  a mais do Encerramento. No banco, `app_proj_etapa_enviar` pula para `doc` as travas "fase 1 fechada" e "já aprovado";
  `app_proj_doc_extra_add`/`_remover` aceitam documento aprovado e reenviam. Todo caso passa por `proj_etapa_envio`: a aprovação volta
  para `aguardando` (fila `projeto_qual`) e o trigger avisa a Qualidade. Enquanto não for reaprovado, a intervenção volta a contar como
  **aprovação** (fase 2) ou deixa de estar concluída, sem fechar fases (sem portões). Link da vistoria e OS SIGOS não mudaram.
  `app_proj_doc_remover` (remover o PDF principal, só antes do Liberar) segue recusando documento aprovado.
- **🔓 Ensaio de reaterro não trava mais a recomposição (2026-12-01, sw v511, `docs/migracao_proj_sem_trava_ensaio.sql`):** vale sobre
  o que os itens v320/v322/v375 dizem de trava. O "＋ Lançar" da Recomposição aparece em qualquer estado do ensaio (inclusive reaterro
  < 100%, aguardando e reprovado) e `app_proj_avanco_registrar`/`app_proj_estado_set` não conferem mais `proj_reaterro`. Continuam como
  informação: a pergunta a Obras com o reaterro em 100%, a fila/prazo/resultado da Qualidade, "Reaterro refeito" e os avisos.
- **"É necessário ensaio de compactação?" + ramais com reaterro (2026-11-13, sw v375, `docs/migracao_proj_reaterro_decisao.sql`):**
  em todo bloco Reaterro → Recomposição de pavimento, quando o reaterro chega a 100% o `pjReatBox` pergunta a Obras
  (`pjExecOk`) se precisa de ensaio: **Sim** → `app_proj_reaterro_decidir(p_necessita=true)` = pipeline de sempre (`aguardando` →
  Qualidade na `pavqual`, com aviso); **Não** → status novo **`dispensado`** (evento `nao` em `pav_reaterro_evento`, com confirmação)
  e a recomposição fica liberada (trava em `app_proj_avanco_registrar`/`app_proj_estado_set` e `pjReatBloco` aceitam
  aprovado/legado/dispensado). Dispensado com recomposição em 0% ainda pode virar pedido ("Precisa de ensaio? Pedir à Qualidade").
  Histórico (`proj_reat_hist`, ev `dispensado`) e Resumo (`app_proj_eventos`, evento `ensaio_dispensado` + KPI). `app_proj_reaterro_solicitar`
  segue no banco só p/ app em cache. **Legado:** os blocos `legado` sem recomposição lançada (17 valas HDD) foram apagados e caem na
  pergunta; os 12 com pavimento lançado seguem legado. **Ramais:** cada Ramal N ganhou `Reaterro` + `Recomposição de pavimento`
  (`pjRamal`; `pjReconcilia` acrescenta nos ramais salvos) — o banco já trata qualquer grupo com o par, então o ramal entra na mesma
  pergunta/trava (bloco `av_ramais › Ramal N`). ⚠️ O % dos ramais já lançados cai (2 etapas novas em 0%) até lançar ou tirar do escopo.
- **Endereço automático pelo mapa (2026-11-26, sw v474, `docs/migracao_proj_endereco.sql`):** `app_proj_intervencoes` devolve
  `properties.endereco = {ruas:[…], bairros:[…]}` em pontos e linhas, calculado **ao vivo** por `public.proj_endereco(geom)` sobre
  `"1 - suporte_geografico".logradouros` + `bairros` (acompanha edição da geometria no QGIS; ~0,5 s p/ as 116 intervenções).
  **Ponto** (VRP/válvula/macro): rua mais próxima até 60 m + bairro que contém o ponto. **Trecho HDD/VCA:** amostra o traçado a cada
  ~5 m, pega a rua mais próxima de cada amostra (até 40 m) e fica com as que cobrem **≥ 10% do trecho ou ≥ 20 m** (rua que só cruza
  fica de fora; a dominante fica sempre), **na ordem do início (I) ao fim (F)**; bairros com ≥ 20 m (ou 10%) do trecho. Nome pelo
  `public.proj_fmt_logradouro(tipo,nome)` (R → Rua, AV → Av., PR → Praça…; preposições em minúsculo; romanos/siglas em maiúsculo; sem
  acento porque a base não tem). Front: `iv.end` (carregado em `pjLoad`), helpers `pjEndRuas`/`pjEndBairros`/`pjEndTxt`/`pjEndHtml`;
  aparece no **card da lista** (📍 abaixo do código), no **popup do mapa** (linhas Endereço/Ruas + Bairro) e no topo do `projeto_det`/
  `projeto_cfg`; a busca da tela Pendências também acha pelo endereço. ⚠️ Logradouro sem cadastro na base → a rua mais próxima pode
  ser a paralela; trecho multilinha desconexo usa só a 1ª parte.
- **HDD › Puxamento da tubulação: diâmetro + rua (2026-11-25, sw v455, `docs/migracao_proj_hdd_puxamento.sql`):** o lançamento do
  puxamento (`pjIsPux` = intervenção `rede_hdd` + etapa com "puxamento" no nome) pede **Diâmetro da tubulação** (mm, só número — o
  campo filtra letras; `> 0`) e **Rua** (texto livre), ambos obrigatórios no lançamento novo. A rua vem **preenchida com a última rua
  lançada no puxamento da mesma intervenção** (`pjPuxRuaSug`, editável). Gravação: colunas novas `intervencao_avanco.diametro_mm`
  (check `> 0`) / `rua` / `pux_editado_em` / `pux_editado_por`, pela RPC **`app_proj_avanco_pux_set(p_id,p_diametro_mm,p_rua)`**
  (gate `proj_obras_pode`, recusa lançamento que não seja puxamento HDD) — chamada logo depois do `app_proj_avanco_registrar`
  (assinatura deste não mudou). **Lançamentos antigos:** no histórico da etapa cada puxamento mostra `Ø … mm · 📍 rua` ou
  "⚠️ Sem diâmetro e rua", com **✏️ Informar/Editar** (Obras) que grava pela mesma RPC. ⚠️ Se a 2ª chamada falhar o avanço fica
  lançado sem diâmetro/rua (toast avisa; corrige pelo ✏️). Sem histórico de versões das edições (só quem/quando editou por último).
- **Acumulado só pelos lançamentos (2026-12-09, banco, `docs/migracao_proj_acumulado_log.sql`):** o % e a metragem executada
  da árvore (`p` dos nós `%`, `exec` dos nós `m`) **só mudam por lançamento**: `app_proj_avanco_registrar` soma o valor na árvore
  gravada (`proj_avanco_arv_soma`, % para em 100) e `app_proj_estado_set`/`app_proj_liberar` **mantêm os valores já gravados**
  (`proj_arv_preserva`: casa a etapa de topo pela chave `c` e o resto pelo nome; da árvore do app valem escopo, registros, tipos e
  estrutura). Nó que não existe na árvore gravada (vala/peça nova, formato antigo convertido no `pjLoad`) fica como o app mandou.
  Motivo: telas com a árvore antiga sobrescreviam o acumulado (puxamentos com ~80 m a mais nos gids 392, 394–397, 456, 457; piloto
  do gid 279 sem os 176 m lançados) — corrigidos pela soma dos lançamentos, backup em `_bkp_proj_estado_20261209_acumulado`.
  **Cuidado:** fluxo novo que precise mudar `p`/`exec` tem de passar por RPC que ajusta a árvore no servidor (como
  registrar/editar/excluir); gravar pela árvore não muda mais esses valores.
- **Corrigir lançamento de avanço (2026-12-09, sw v577, `docs/migracao_proj_avanco_editar.sql`):** no histórico de cada etapa
  ("Ver lançamentos") os responsáveis de obras (`proj_obras_pode`) têm **Corrigir** em cada lançamento: avanço (% ou m), data/hora
  em que foi feito e observação, com **motivo obrigatório**. RPC **`app_proj_avanco_editar(p_id,p_valor,p_executado_em,p_obs,p_motivo)`**
  atualiza `intervencao_avanco` (novas colunas `edicoes`/`editado_em`/`editado_por`/`editado_nome`), grava antes/depois/motivo em
  **`intervencao_avanco_edicao`** (append-only, RLS deny-all; `app_proj_avanco_edicoes(kind,gid)` lê) e, se o valor muda, **ajusta a
  árvore no servidor** na mesma transação (delta no nó do caminho via `fisc_arv_ajusta`; etapa de topo pela chave `etapa`, legado
  "Valas de entrada e saída › X" → "Valas de perfuração › Vala 1 › X"; recusa passar de 100%/negativo e caminho que não acha o nó).
  O front grava antes a árvore pendente (`pjSaveNow`) e aplica o mesmo delta na memória. Lançamento corrigido mostra a etiqueta
  "corrigido". Fotos não são editáveis.
  **Excluir** (mesmo lugar, mesma permissão): motivo obrigatório + confirmação; **`app_proj_avanco_excluir(p_id,p_motivo)`** tira o
  valor da árvore (mesma regra, helper interno `"13 - projetos_obra".proj_avanco_arv_delta`), guarda a linha inteira em
  `intervencao_avanco_edicao` (`depois = {"excluido": true}`; a tabela não tem FK para o avanço) e apaga o lançamento. As fotos
  ficam no bucket. Lançamento antigo cujo nó não é achado na árvore só sai pelo suporte.
- **Data de execução livre (2026-11-18, sw v422, `docs/migracao_proj_avanco_data_livre.sql`):** a pergunta virou **"Esse avanço foi
  realizado em outra data?"** — Sim abre um campo de **data e hora** (`datetime-local`, `max` = agora) e aceita **qualquer data**
  que não esteja no futuro (front e `app_proj_avanco_registrar`, tolerância de 5 min). O texto abaixo (só ontem) é o histórico.
- **"Esse avanço foi realizado ontem?" (2026-11-13, sw v374, `docs/migracao_proj_hdd_valas_ontem.sql`):** todo
  "Lançar avanço" do `projeto_det` exige responder Sim/Não (`.pjontem`). **Não** = rito normal (`ts = now()`); **Sim** =
  pede o **horário de execução** e grava a data de **ontem** nessa hora (`p_executado_em`, parâmetro novo opcional — drop +
  create, chamada antiga sem ele continua valendo). O servidor só aceita data = ontem no fuso de Brasília. `intervencao_avanco.ts`
  passa a ser **o momento da execução** (o que Resumo, RDO, Consolidador, Vitrine e BI já leem como data); colunas novas
  **`registrado_em`** (quando foi lançado; antigas = `ts`) e **`retroativo`**. No histórico da etapa o lançamento de ontem
  ganha ⏪ e o tooltip "executado em … · lançado em …". ⚠️ Se o dia de ontem já foi **validado no Consolidador**
  (`fisc_dia`), o avanço retroativo aparece no feed mas não no snapshot validado.
- **⭐ Log de avanço REAL (2026-09-25):** cada "Lançar avanço" grava um registro **append-only** em
  **`"13 - projetos_obra".intervencao_avanco`** (kind,gid, iv_cod/iv_local/consorcio/tipo denormalizados,
  **caminho** "Atividade › … › Sub", atividade, sub, valor, unidade %/m, obs, **fotos[]** no bucket `fotos-campo`
  prefixo `projetos/avanco/`, ts, autor/autor_nome, equipe). RPCs **`app_proj_avanco_registrar`** (devolve a linha),
  **`app_proj_avancos_iv(kind,gid)`** (histórico de uma intervenção) e **`app_proj_avancos(de,ate)`** (feed do
  Resumo) — definer, gated `dev_acesso`. Front: `pjAvancosLoad`/`pjAvancosCur` (por `caminho`), **`pjNodePath`**
  (identidade do nó por referência → caminho único por folha, validado), `pjDDMM`. O **painel de campo** mostra os
  **lançamentos reais** da etapa (data/valor/autor/obs + link da foto) + acumulado; o **Resumo por período**
  (`pjRsFeed`/`pjResumoLoad`) e o **mini-Gantt** do relatório usam as **datas reais** do log. `pjOpen`/`pjRel`
  viraram async (carregam avanços). Lançar = upload fotos → `registrar` → aplica no snapshot → atualiza histórico.
- **Diferenciação HDD × VCA nas linhas (2026-09-28):** `intervencoes_lineares.tipo` já traz **`'HDD'`** (trechos AL13/AL14,
  gid 2–16) ou nulo/`'VCA'` (rede a céu aberto, gid 1); a RPC `app_proj_intervencoes` **já devolve `tipo`** nas
  properties das linhas. Antes o front **fixava toda linha em `rede_vca`** (`pjMapTipo(...,isLine)` hardcoded) — bug.
  Agora `pjLoad` decide por regex `/HDD/i` sobre `tipo`+`layer_dwg` → **`rede_hdd`** (senão `rede_vca`), com árvore
  própria **`PJ_ARV.rede_hdd`** (perfuração direcional trenchless: locação/sondagem → mobilização do equipamento HDD →
  valas de entrada/saída → **furo piloto** (m) → alargamento → **puxamento/pullback** (m) → peças → **ramais**
  (2026-09-28, igual à VCA) → interligação → teste → as-built; sem escavação de vala longa/reaterro/pavimento). Cores
  `--t-rede_hdd` (verde) × `--t-rede_vca` (roxo).
- **Filtro de consórcio (2026-09-28):** select **Ambos/Betim(ZA0200)/Contagem(ZA1004)** nas barras `pjfilt` de Campo
  (`#pjCons`) e Suporte (`#pjSupCons`); estado compartilhado `pjFcons`, entra no `pjOk` (`iv.za` = `p.consorcio` gravado
  em cada iv no `pjLoad`). Filtra mapa+lista+contador. (Consórcio derivado da cidade na RPC: Betim→ZA0200, Contagem→ZA1004.)
- **Status DERIVADO (2026-09-28):** o status deixou de ser campo fixo (todo import entrava `new`) — agora
  **`pjStatusDe(iv)`** deriva do estado real: **`cfg` "Em configuração"** quando `!iv.locked` (travada no Suporte, campo
  bloqueado); depois de liberada, **`new` "Não iniciada"** (0%), **`run` "Em andamento"** (0–100%), **`done`
  "Finalizada"** (≥100%, via `pjIvPct`). Usado em `pjOk` (filtro), nas listas, no as-built e salvo em `p_status`
  (`pjSaveNow`). Pill `.pjpill.cfg` (âmbar). Isso responde "como o status é atribuído": antes não era — ficava tudo
  "Não iniciada". **"Em configuração" só no Suporte (2026-09-28):** `pjStatusView(iv,ctx)` mapeia `cfg`→`new` fora do
  Suporte, então o **Campo** (usuário final) só vê **Não iniciada/Em andamento/Finalizada**; a opção "Em configuração"
  saiu do `#pjStatus` (fica só no `#pjSupStatus`) e o chip "⏳ Em config." agora aparece **só na lista do Suporte** (o
  Campo mostra apenas a pill de status). `pjOk`/`pjInit` recebem `ctx`; `pjFst='cfg'` é limpo ao entrar no Campo.
  **2026-09-29 — Campo esconde de vez o cfg:** `pjOk` filtra `pjStatusDe(iv)!=='cfg'` fora do Suporte, então
  intervenções em configuração **não aparecem no mapa/lista do Campo** (nem contam no total) — só surgem no Suporte
  (configuração das intervenções). Ao liberar o cadeado, entram no Campo.
- **Reconciliação de snapshot — bloco Ramais (2026-09-29):** snapshots de rede (`app_proj_estados`) salvos **antes** da
  adição do bloco **Ramais** ao template não o tinham (ex.: a AL14/F05 tinha 11 nós, 0 ramais). O `pjLoad`, após
  sobrepor o snapshot, **insere o bloco Ramais** (do `PJ_ARV[tipo]()`) logo após "Peças e acessórios" nas árvores
  `rede_vca`/`rede_hdd` que não o tiverem — preserva o resto da config e some sozinho quando o snapshot for regravado.
- **Valas HDD configuráveis + rename (2026-10-06):** a atividade do `PJ_ARV.rede_hdd` **"Valas de entrada e saída" →
  "Valas de perfuração"** (o nome antigo dava a entender que eram exatamente 2) virou **bloco replicável**
  (`pjValas`/`pjVala`, espelha `pjPecas`/`pjPeca`): quantidade setável no Suporte (stepper `rep`), **mínimo 2**
  (`min:2` — entrada + saída, podendo haver mais); cada vala = `pjSel` (Tipo entrada/saída) + obra civil (`pjOc`).
  `pjRepDel` e o stepper (`delDis`) respeitam `node.min`. **Avanços já lançados** (nome/caminho antigos, 2 níveis,
  ex. `Valas de entrada e saída › Escavação`) são preservados **sem mexer no banco** por: (1) `pjLoad` reconcilia
  snapshots antigos — regex `/^valas de (entrada|perfura)/i`, envolve as subs planas em **Vala 1** (preserva o %
  lançado) + **Vala 2 (Saída)** vazia (só HDD, `jaNovo`=algum filho `k==='g'`; já-replicável com nome antigo é só
  renomeado; some ao regravar, igual ao bloco Ramais); (2) `pjAvancosLoad` **normaliza** o avanço legado em memória
  (`atividade`/`caminho` antigos → `Valas de perfuração › Vala 1 › …`) — faz o histórico, o bloco de avanços e o
  **Gantt** (que casa por `atividade`) baterem com a árvore renomeada. Forward-compatible com migração futura do banco.
- **Vala de perfuração sem Escoramento (2026-11-25, sw v465, `docs/migracao_hdd_valas_sem_escoramento.sql` — **aplicado em 25/11**):** cada Vala N do
  HDD passou a ter só **Escavação · Reaterro · Recomposição de pavimento** (+ o tipo). `pjVala` filtra o Escoramento do `pjOc`
  (que segue completo em Peças, Interligação/obra civil da caixa e VRP/macro); o `pjLoad` tira o Escoramento **sem avanço** das
  valas já salvas, e a migração faz o mesmo no banco (backup `_bkp_proj_estado_20261125_escoramento`; em 25/11: 57 HDD, 118
  escoramentos, nenhum com avanço). Como `proj_calc`/`fisc_proj_pct` calculam o % pela árvore, onde o Escoramento estava ativo
  em 0% o % das valas sobe.
- **Valas HDD pela equipe de obras + tipo Intermediária (2026-11-13, sw v374, `docs/migracao_proj_hdd_valas_ontem.sql`):**
  a **quantidade de valas de perfuração saiu da Engenharia** — no `projeto_cfg` o stepper some do bloco `av_valas` (só mostra
  a contagem). No `projeto_det`, quem é de obras (`pjPodeObras`) tem **＋ Adicionar vala** no bloco (`pjValaAdd`: "Vala N+1"
  zerada, tipo a escolher) e **🗑️ Remover esta vala** em cada vala **sem avanço** (`pjValaDel`; qualquer vala, não só a última;
  renumera as seguintes só se nenhuma delas tiver avanço — histórico e ensaio de reaterro casam pelo nome "Vala N"); mínimo
  agora **1** (`min:1`). Tipo = **Entrada / Intermediária / Saída** (`PJ_VALA_TIPOS`, seletor `PJ_VALA_SEL`) e **editável a
  qualquer momento**, mesmo já preenchido ou com a intervenção liberada (obras no campo, Engenharia na config). `pjLoad`
  atualiza o seletor das valas já salvas (rótulo/opções; o valor escolhido fica). **Servidor:** `app_proj_estado_set` recusa
  a árvore em que some uma "Vala N" que tinha avanço (% > 0 na árvore gravada **ou** linha no log com `etapa='av_valas'`).
- **Mapa — traçados distinguíveis (2026-09-28):** cada linha recebe uma **cor distinta** de `PJ_LINE_PAL` (indexada por
  `gid`) p/ separar traçados sobrepostos — o tipo (VCA/HDD) fica no tooltip, não mais na cor da linha. (Tentativa
  anterior de marcadores início/fim "I"/"F" foi descartada: sobrepunham nas pontas.) **Removidos** a legenda de cores
  (`#pjLeg`/`#pjSupLeg`) e os textos de dica sob os dois mapas ("Toque num pino…"/"Toque numa intervenção…").
- **Contorno das ZAs no mapa (2026-09-28):** `app_proj_intervencoes` ganhou a chave **`limites`** (GeoJSON das 2 ZAs
  de `"1 - suporte_geografico".limite_za`, `ST_SimplifyPreserveTopology(geom,30)`→4326, ~15 KB; mesma assinatura, só
  `CREATE OR REPLACE`). `pjLoad` guarda em `PJ_LIMITES`; `pjRenderMap` desenha o contorno tracejado (Betim vermelho /
  Contagem azul, `fillOpacity .04`) **embaixo** dos marcadores, **respeitando o filtro de consórcio** (`pjFcons`) e
  **fora do `fitBounds`** (não afasta o zoom das intervenções). **Marcadores pontuais reduzidos** (`radius` 8→6).
- **⚠️ `sw.js` ASSETS:** restaurados `logo-aguas-integradas.png`/`logo-eficiencia-hidrica.png` no precache (tinham
  caído da lista na resolução de conflito ao empilhar os PRs da Geovana; os arquivos sempre estiveram no repo).
- **Projetos → 🛠️ Execução + política de acesso (2026-09-29):** o card saiu de "Em desenvolvimento" p/ **Execução**
  (`data-go="projetos"`, sem gate). **Gate das RPCs revisto:** leitura/campo (`app_proj_intervencoes`/`_estados`/
  `_avancos`/`_avancos_iv`/`_docs_listar`/`_avanco_registrar`/`_estado_set`) agora só exigem **autenticação** (saiu o
  `dev_acesso`); config de documento (`_doc_set`/`_doc_remover`) e acesso (`app_proj_acesso_*`) migraram p/ o gate
  **Suporte** (admin **ou** `proj_sup_acesso`). `homeGate` não gerencia mais `#cardProj`; a engrenagem ⚙️ de "Em
  desenvolvimento" perdeu a borda (só Perdas/Pessoas seguem lá). E2E: usuário de campo comum lê tudo e **não** consegue
  `doc_set`. **Filtro de DMC (2026-09-29):** `#pjDmc`/`#pjSupDmc` (estado `pjFdmc`, opções = DMCs distintos das
  intervenções carregadas) entra no `pjOk` das duas telas. **Camada de DMCs no mapa:** `app_proj_intervencoes` ganhou
  a chave **`dmcs`** (`"7 - setorizacao".dmc`, simplificada 15 m, `codigo`/`numero`/`consorcio`); `PJ_DMCS` desenhado
  por baixo (tracejado fino, o DMC filtrado em destaque). **Borda da ZA mais forte** (`weight` 1.5→3.5, sólida, sem
  fill). **Cabeçalho por tipo (`pjSpecs`):** nas telas de intervenção (`pjRenderDet`/`pjRenderCfg`) mostra info-chave —
  rede VCA/HDD: **Extensão (m) + DN**; VRP/Válvula/macro: **DN**; + tubulação e DMC quando houver (`ext`/`tubulacao`
  agora guardados no iv das linhas).
- **Loggers `-3` (2026-09-29):** inseridos `J-4971-3`/`J-5048-3`/`J-6499-3`/`J-6635-3` em
  `"8 - coleta_campo".instalacao_logger_calibracao` (ZA0200, pendentes, copiando ponto planejado + modelo dos `-2`).
- **Atividade fora do escopo some no Campo (2026-09-29):** `pjNodeHtml` retorna `''` para nó `ativo===false` quando
  `pjMode==='campo'` — o usuário do Campo não vê mais a atividade **opaca** (no Suporte/config ela continua visível com
  o toggle "No escopo?"). Já era coerente com o %: `pjPct` retorna `null` e `pjLeaves` pula `ativo===false`.
- **3 fotos por avanço (2026-09-29):** o painel de lançamento (`.pjlaunch`) passou de 2 para **3** `.pjph2` (Foto 1/2/3);
  o handler `[data-launch]` já coletava todas via `.pjph2 input[type=file]` e o `app_proj_avanco_registrar.p_fotos text[]`
  aceita qualquer nº — sem mudança de backend. `.pjfotos` ganhou `flex-wrap` + `min-width` p/ caber no celular.
- **Resumo por período → Campo (2026-09-29):** o card "Resumo por período" saiu da categoria **Suporte** para **Campo**
  no `pjHub` e `pjResumoEnter` perdeu o gate `pjPodeSup()` (aberto a todos, como Intervenções). Título "Suporte ·
  Resumo por período" → "Resumo por período". Só **Configuração de intervenções** segue no Suporte (pjPodeSup).
- **Visão 3D nos documentos da config (2026-09-29):** em `projeto_cfg`, para intervenções de **VRP** (`vrp_impl`/
  `vrp_subst`), a seção Documentos ganha a linha **🧊 Visão 3D** → `pjOpen3d(iv)` abre um overlay (`#pj3d`) com
  `<iframe src="https://vrps-3d-aguas-mg.vercel.app/?embed=1" allow="fullscreen; xr-spatial-tracking">` (visor externo
  das 16 VRPs, projeto Vercel independente). **Deep-link por peça (2026-09-29):** o `projeto`/`id` da intervenção de
  VRP já traz o nº (`"VRP-07"`, `"BET-02-VRP-29"`) e essas **16 = exatamente as 16 do visor**, únicas por número — o
  `pjLoad` extrai (`iv.vrp`, regex `/VRP-?(\d+)/i`, mantém o zero à esquerda) e o `pjOpen3d` abre direto em
  `?embed=1&vrp=NN`. Consórcio/DMC não são necessários p/ desambiguar (números não se repetem entre ZAs).
- **"Projeto 3D" na lista de documentos (2026-10-01):** a linha **🧊 Visão 3D** virou **🧊 Projeto 3D** e foi
  **reposicionada para logo após "Projeto executivo"** (antes de "Licença ambiental"); além da `pjRenderCfg`, agora
  aparece também no **relatório** (`pjRel`) para o usuário. Helpers `pj3dIsVrp(iv)`/`pj3dRow()` (botão `data-open3d`
  → `pjOpen3d(iv)`); só intervenções de VRP (`vrp_impl`/`vrp_subst`). Overlay `#pj3d` inalterado.
- **Árvore de Válvula (`PJ_ARV.valvula`, nova):** Locação → Obra civil (vala/caixa) → Retirada (se substituição,
  off) → Instalação da válvula + acessórios → Interligação/religação → Teste/manobra → Cadastro. As demais árvores
  (vrp_impl, rede_vca) seguem o padrão do protótipo. Cor `--t-valvula`.
- **Trava do editor GIS (`gis_editor_2s`):** nas tabelas-base ele tem **SELECT/INSERT/UPDATE, sem DELETE/TRUNCATE**
  (revogados) + auditoria append-only (`intervencoes_audit` via trigger) → alimenta as camadas sem nunca apagar.
  Ver [[copasa-projetos-intervencoes]] na memória.

**Estado anterior (preview):** dados de exemplo no HTML (`PJ_IVS` mock), sem backend. Gate hoje é por
`ME.dev_acesso` (categoria "Em desenvolvimento"), não mais o e-mail hardcoded.

- **Gate:** card `#cardProj` na home. Em `homeGate()` espelha o `cardPerdas`: se
  `ME.email==='sander.sirio@aguasmg.com.br'` vira botão ativo → `irPara('projetos')`, senão fica `.soon` +
  🔒 e `toast('Acesso restrito')`.
- **Hub (`projetos`, `pjHub()`) — 2 categorias, espelha o Almoxarifado:** **🏗️ Campo** → `projeto_campo`
  (dia a dia) e **🧰 Suporte** → `projeto_sup` (configuração/cadeado, card com ícone **⚙️** — engrenagem, distinto
  do cadeado). A categoria Suporte é gateada por **`pjPodeSup()`** = admin **ou** `ME.proj_sup`. O grant é
  definido no **mini-cadeado 🔐** ao lado do título "🧰 Suporte" (só admin, `pjPodeSetSup()`) → tela `projeto_acesso`.
  **Grant persistido no banco (2026-09-25, espelha o `dev_acesso`):** coluna **`perfil.proj_sup_acesso`**, RPCs
  **`app_proj_acesso_listar`** / **`app_proj_acesso_set`** (admin-only) + `app_me` devolve **`proj_sup`**
  (admin **ou** flag). Vale **em qualquer dispositivo** (o localStorage antigo `pj_sup_acesso` foi aposentado).
  ⚠️ **Bug corrigido:** o campo de busca (`#pjAcessoBusca`) recriava o próprio input a cada tecla (`oninput` →
  render total) → cursor/foco pulava e o texto virava minúsculo. Agora o input é fixo e só a **lista**
  (`#pjAcessoList`) re-renderiza (`pjSupAcesso`/`pjSupAcessoRender`).
- **Cadeado (1 por intervenção):** `iv.locked`. **Liberada** (`locked`) = configuração **congelada**, o campo
  lança avanços. **Em configuração** (`!locked`) = só o Suporte edita escopo/quantidade; **avanços bloqueados**
  (evita desativar atividade que já tem avanço). Default: liberada, exceto `status==='new'` (segue em config).
  Chip de estado na lista/Suporte (`.pjlockchip` lib/cfg). **2026-09-28:** removidos os textos de ajuda da tela de
  configuração — a descrição do card "Em configuração" (mantido só o rótulo + botão Liberar) e o parágrafo `.pjhint`
  "Ative/desative atividades…" acima do escopo.
- **Congelamento por item (`pjHasAdv`):** mesmo com o cadeado **aberto**, um item que já tem **lançamento**
  (folha %/m com avanço >0, ou grupo com descendente lançado) **não pode sair do escopo** — o toggle vira 🔒
  e o `−` da Quantidade não remove um bloco com lançamento. "O que foi lançado não pode ser desativado."
- **Telas de campo:**
  - `projeto_campo` — filtros **dropdown** (`#pjTipo`/`#pjStatus`), toggle **Mapa/Lista** (`.pjseg`). Mapa é
    **SVG esquemático** (a versão integrada usa geometrias reais do GIS). `pjInit`/`pjRefresh`/`pjRenderMap`/`pjRenderList`.
  - `projeto_det` — **lançar avanços** (`pjRenderDet()`, `pjMode='campo'`, `pjLocked=iv.locked`). Árvore de
    lançamento = `pjCampoHtml` (ver "Execução simplificada", v515). **Nenhum controle de config aqui** (foi p/ Suporte).
    Botão **📄 Relatório e documentos** no fim da rolagem.
- **Suporte (config + cadeado):**
  - `projeto_sup` (`pjSupEnter()`→`pjInit('sup')`) — **mesma visualização de mapa + filtros do campo** (SVG,
    dropdowns, toggle Mapa/Lista), via **`PJ_CTX`** (mapa de ids campo×sup + ação de toque `pjOpen`×`pjOpenCfg`);
    `pjInit`/`pjSetView`/`pjRefresh`/`pjRenderMap`/`pjRenderList` recebem `ctx`. Toca numa intervenção → `projeto_cfg`.
    Mini-cadeado 🔐 no cabeçalho (`#pjSupAcessoBtn`, só admin) → `projeto_acesso`.
  - `projeto_cfg` (`pjRenderCfg()`, `pjMode='cfg'`) — **cartão do cadeado** no topo (`pjLockcard`): **Liberar para
    execução** (`#pjLock`→`iv.locked=true`) / **Reabrir configuração** (`#pjUnlock`; se já há avanços, exige
    **2 cliques** com aviso, sem `confirm()` nativo). Árvore em **modo config**: **toggle "No escopo?"** (`.pjsw.sm`,
    `data-toggle`→`node.ativo`) em **toda atividade E subatividade mensurável** (grupos + folhas %/m; item lançado
    congela — ver `pjHasAdv` acima); **stepper Quantidade** (`data-repadd/repdel`); **select de tipo** (`sel`,
    `data-sel`) nas peças. Tudo **desabilitado quando `pjLocked`** (frozen). Abaixo do escopo, **📎 Documentos**
    — **é AQUI que se anexa/abre/remove** projeto executivo/autorização de via/relatórios (furo/solda [HDD])/as-built/RTQ. Wiring da árvore compartilhado
    com o campo via **`pjWireTree(d,rerender)`** + `pjSnapOpen`/`pjReopen`.
    - **Documentos REAIS (2026-09-25):** 1 arquivo (PDF) por tipo (`PJ_DOCS`: executivo/licenca/alvara/as_built).
      Upload no bucket **`fotos-campo`** (reaproveitado, prefixo `projetos/<kind>/<gid>/`), registro em
      **`"13 - projetos_obra".intervencao_documento`** (PK `kind,gid,tipo`; RLS deny-all). RPCs **`app_proj_docs_listar`**
      / **`app_proj_doc_set`** (upsert, devolve o path antigo p/ apagar do Storage) / **`app_proj_doc_remover`**
      (devolve o path removido), definer/gated `dev_acesso`. Front: `pjDocsLoad`/`pjDocAnexar`/`pjDocRemover`;
      **Anexar** (input file PDF → upload + `_set`, substitui e apaga o antigo), **Abrir** (`SBASE+path`, nova aba),
      **Remover** (`_remover` + `storage.remove`). `pjOpenCfg` e `pjRel` viraram **async** (carregam docs antes de
      renderizar). No `projeto_rel` os documentos são **só Abrir** (real). O mock `pjMakePdfUrl`/`pjOpenPdf` deixou
      de ser usado pelos docs.
    - **Atividades de encerramento (As-Built + RTQ) (2026-10-15, sw v247):** toda intervenção termina com **duas
      atividades-documento** fixas — **Cadastro do As Built** e **Relatório Técnico de Qualidade** — adicionadas ao fim de
      cada árvore (`PJ_ARV`) e garantidas por reconciliação no `pjLoad` (converte o antigo `pjP('Cadastro / as-built')`;
      insere/reordena como as 2 últimas; some sozinho ao regravar o snapshot). Novo tipo de nó **`k:'doc'`** (`pjDoc(n,doc)`,
      `doc` = `as_built`|`rtq`): **registro único via anexo de PDF (não foto)**, sem % — `pjPct` devolve `null` p/ `doc` (não
      entra no agregado, evita leitura do `pjDocsCur` global entre intervenções na lista/mapa); render próprio em `pjNodeHtml`
      (chip anexado/pendente + 📎 Anexar/Substituir PDF + 👁 Abrir); wiring `data-docattach`/`data-docfile`/`data-docopen` no
      `pjWireTree`. O PDF é gravado pelo **mesmo mecanismo de documentos** (`pjDocAnexar`→`app_proj_doc_set`), então entra
      automaticamente na **lista de Documentos** e no **relatório final/PDF consolidado** (`PJ_DOCS` ganhou `rtq`; `as_built`
      renomeado p/ "Cadastro do As-Built"). No campo o anexo aparece só com a intervenção **liberada** (`pjLocked`); no Suporte
      o anexo segue pela seção Documentos. `pjOpen` virou a carregar docs (`pjDocsLoad`) além dos avanços; `pjDocAnexar`/
      `_remover` re-renderizam a tela corrente via `pjRerender()` (campo×config). Gantt do relatório exclui nós `doc`.
      **Backend:** `app_proj_doc_set` passou a aceitar `rtq` e a **permitir o campo** (qualquer autenticado, mesmo gate do
      `app_proj_avanco_registrar`) a anexar **só** os 2 docs de encerramento (`as_built`/`rtq`); os demais tipos seguem
      restritos ao Suporte (admin/`proj_sup_acesso`). Sem mudança de tabela (whitelist só na RPC; sem CHECK em `tipo`).
    - **As-Built/RTQ contam como 100% (2026-10-15, sw v248):** as 2 atividades de encerramento passaram a **entrar no
      progresso** — `pjPct(doc)` = `node.done?100:0` (antes `null`), `pjLeaves` inclui `doc`, então o **anel/%** da intervenção
      e o **concluídas/total** só fecham 100% com os **dois PDFs anexados** (a intervenção não fica "Finalizada" sem eles).
      Para os **cards da lista/mapa** ficarem corretos sem abrir cada intervenção, nova RPC leve **`app_proj_docs_presenca()`**
      (authenticated; devolve `kind,gid,tipo` dos docs as_built/rtq existentes) → `pjDocsPresLoad`/`pjStampDoc` marcam
      `node.done` em todas as intervenções no `pjLoad`. `pjDocsLoad` (abrir intervenção) re-marca pelo `pjDocsCur`; anexar/
      remover chamam `pjSetDocDone(iv,tipo,bool)` (atualiza `pjDocsPres` + `node.done`) antes do `pjRerender`. O chip do nó
      mostra **"anexado · 100%" / "pendente · 0%"** e o Gantt do relatório volta a listar os nós `doc` com status (anexado/pendente).
    - **OS SIGOS + Relatório de Furo (2026-10-22, sw v268):** (1) **OS SIGOS** é a **1ª atividade de TODA árvore** (`pjOS()`:
      nó `k:'reg'` com flag `os:true`) — **só número** (input `inputmode=numeric`, `oninput` tira não-dígitos, `data-osigos`),
      salvo no snapshot (`pjSave`) e editável no Campo e no Suporte. Por ser `reg`: **não conta no avanço** (`pjPct`→`null`),
      **sem toggle "No escopo?"** nem cadeado (só `isG/%/m` têm toggle) e fora do Gantt/progresso do relatório (filtro `k!=='reg'`).
      O valor sai nos "Dados da intervenção" do PDF (`pjOsVal`). Snapshots antigos ganham o nó no `pjLoad` (reconciliação:
      `unshift` se faltar, move p/ o início se estiver fora de lugar). (2) **Relatório de Furo** (`rel_furo`) = atividade-documento
      **exclusiva de `rede_hdd`**, **antes** do As Built (ordem HDD: … teste › Relatório de Furo › As Built › RTQ). Mesmo mecanismo
      do As-Built/RTQ (PDF, conta 100% quando anexado, campo anexa com a intervenção liberada). `PJ_DOCS` ganhou `{t:'rel_furo',hdd:true}`
      e **`pjDocsFor(iv)`** filtra os docs aplicáveis — usada na lista de Documentos (cfg e relatório), na seção 4 do PDF e nos
      **anexos mesclados** do PDF consolidado (ordem de `PJ_DOCS`: furo antes do as-built). **Backend (migração `proj_doc_rel_furo`):**
      `app_proj_doc_set` aceita `rel_furo` e o libera ao campo (junto de `as_built`/`rtq`); `app_proj_docs_presenca` inclui `rel_furo`.
    - **Autorização de Intervenção de Via + Relatório de Solda + sai a Licença (2026-10-28, sw v281):** (1) **Licença ambiental
      saiu** de `PJ_DOCS` (cfg, relatório, PDF consolidado) e da whitelist do `app_proj_doc_set` — os anexos antigos (`tipo='licenca'`,
      1 na linha 16) **ficam no banco**, só não aparecem. (2) O antigo **"Alvará de execução" virou "Autorização de Intervenção de
      Via"** — **mesmo tipo `alvara`** (anexos existentes migram sozinhos), constante `PJ_AIV_N`/`pjAIV()`. Agora é **atividade-documento
      obrigatória de TODA intervenção**, **logo após a OS SIGOS** (2ª atividade): anexada pelo **campo na tela de lançamento**, igual
      ao As-Built/RTQ, e conta **100% quando anexada** → a intervenção **não chega a 100% sem ela** (não trava o lançamento de avanço).
      Snapshots antigos ganham o nó no `pjLoad` (reconciliação: insere/move para o índice 1, renomeia). (3) **Relatório de Solda**
      (`rel_solda`, `hdd:true`) = atividade-documento **só de `rede_hdd`**, entre Furo e As-Built (ordem HDD: … › Furo › Solda ›
      As Built › RTQ). Os três entram no relatório consolidado e nos anexos mesclados do PDF via `pjDocsFor(iv)` (ordem de `PJ_DOCS`).
      **Backend (migração `proj_excluir_intervencao_e_docs_aiv_solda`):** `app_proj_doc_set` aceita `rel_solda` e libera ao campo
      `alvara`/`as_built`/`rtq`/`rel_furo`/`rel_solda`; `app_proj_docs_presenca` inclui `alvara` e `rel_solda`.
    - **Excluir intervenção (2026-10-28, sw v281):** botão **🗑️ Excluir intervenção** no canto superior direito do `projeto_cfg`
      (`#pjCfgDel`, na `.bar` ao lado do "‹ Suporte"; visível p/ `pjPodeSup()`). Só exclui **sem lançamento**: bloqueado (opaco, toast
      com o motivo) se houver avanço em qualquer item (`pjHasAdv`) **ou** documento da tela de lançamento anexado (`pjIvDocLanc` —
      nó-doc 100%; remova o anexo antes). Confirmação no modal global `vmModal` (`pjExcluirConfirm`) → RPC
      **`app_proj_intervencao_excluir(p_kind,p_gid)`** (definer, gate admin/`proj_sup_acesso`) que **revalida** (log `intervencao_avanco`,
      `%`/`m` > 0 no snapshot via `jsonb_path_exists`, docs `alvara/rel_furo/rel_solda/as_built/rtq`) e apaga **de forma definitiva**:
      a linha em `"7 - setorizacao".intervencoes_pontuais|lineares` (o trigger `a_audit` grava a geometria), `intervencao_estado` e
      `intervencao_documento`. Rastro extra em `intervencoes_audit` (`operacao='EXCLUSAO_APP'`, estado + documentos + `excluido_por`,
      `alterado_por`=e-mail). Devolve `paths` dos arquivos → o app apaga no Storage (`storage.remove`; delete direto em `storage.objects`
      é bloqueado pelo Supabase). **Policy nova** `fotos_campo_projetos_sup_delete` (DELETE em `fotos-campo`, prefixo `projetos/`, só
      admin/`proj_sup_acesso`) — antes **nenhum** `storage.remove` do módulo apagava de fato (sem policy de DELETE, falhava em silêncio;
      no campo, sem acesso ao Suporte, a troca de PDF continua deixando o arquivo antigo órfão). ⚠️ Se a camada de intervenções for
      **reimportada do gpkg de origem**, a intervenção excluída pode voltar.
  - `projeto_acesso` (`pjSupAcesso()`) — **mini-cadeado da categoria Suporte**: lista de usuários (via
    `app_proj_acesso_listar`) com toggle de acesso (admin sempre ligado). Persiste no banco
    (`perfil.proj_sup_acesso` via `app_proj_acesso_set`); busca com input fixo + `#pjAcessoList`.
  - **`projeto_resumo` = Resumo de execução (2026-11-25, sw v463 — substitui o resumo abaixo):** só **execução**, uma
    linha por intervenção **em execução** (`pjRsEmExec`: algum avanço, ou `pipe.fase` ≥ 4; configuração/aprovação sem
    avanço não aparecem). Colunas: intervenção (local, código da folha · ID, tipo · consórcio · último avanço), **% total**
    (`pjIvPct`, igual ao card) com barra, **% no período** (= % no fim − % no início; `pjRsPctSem` reconstrói a árvore
    desfazendo os lançamentos de `intervencao_avanco` com `ts` posterior — `ts` = data da execução, inclusive retroativo;
    valores do log são incrementos), **m no período** (soma do log da etapa de metro) e **m acumulado / projeto**
    (`exec`/`meta` da etapa). Metro de rede (sem dupla contagem, `PJ_RS_METRO`): HDD = `av_pullback`, VCA = `av_assentamento`.
    Filtros: Hoje/7 dias/**Este mês (padrão)**/Tudo + De/Até, consórcio, tipo e "Mostrar também as sem avanço no período"
    (sem marcar: só quem teve lançamento no período; em Tudo, todas com % > 0). KPIs: intervenções com avanço, m HDD e m VCA
    no período, m de rede acumulados (todas as em execução do filtro, independente do período). Linha → `pjOpen(id,'projeto_resumo')`
    ("‹ Resumo"). CSV `resumo_execucao_projetos.csv` com as mesmas colunas. Saíram Situação atual, Pipeline no período, filtro
    de ator, timeline por dia, por atividade e a chamada `app_proj_eventos`. Avanço legado de valas sem "Vala N" casa com a Vala 1.
    Card do hub renomeado "Resumo de execução".
    **Cabeçalho compacto (2026-11-25, sw v464):** filtros numa barra única `.rsf` (segmentado `.rsseg` Hoje/7 dias/Este mês/Tudo,
    De–até inline, consórcio, tipo; rodapé com o período resolvido `pjRsPerTxt` + checkbox) e KPIs em cartões `.rsk` (rótulo em
    caixa alta, valor, linha de apoio; HDD/VCA com a borda na cor do tipo = `PJ_TIPO_COR`, já que as vars `--t-*` só existem em
    `#projetos`). Os selects da barra zeram o `outline` global de `select` (a regra `input:focus, select` deixa todo select com contorno azul).
  - *(histórico)* `projeto_resumo` (`pjResumoEnter`→`pjResumo()`) — **resumo por período** p/ o gestor. Filtro de período
    (atalhos Hoje/7 dias/Este mês/Tudo + `de`/`até` custom) + consórcio + tipo. **KPIs** (nº avanços, intervenções
    com movimento, subatividades, metros executados), **timeline por dia**, **por intervenção** e **por atividade**,
    + **Exportar CSV**. Fonte de dados: **`pjRsFeed`** (RPC `app_proj_avancos`, log **real**), carregado por
    `pjResumoLoad`; `pjRsRange()` resolve o período (filtro cliente por consórcio/tipo/data). (O `pjAllAvancos()`
    antigo, sobre `pjLeafHist`, ficou obsoleto.)
    - **Metros = rede instalada (2026-10-02):** todo total de metros (KPI "metros exec.", Por dia, Por intervenção,
      Por atividade) soma **só Puxamento** (`rede_hdd`) e **Assentamento de tubulação** (`rede_vca`) via
      `pjRsEhMetroRede`/`mNum` — evita dupla contagem (piloto, escavação etc. não entram). O **Por dia** passou a
      agrupar **dia → intervenção → avanços**; cada avanço individual segue mostrando seu valor real (+N m/%).
  - `projeto_rel` — **gestão, tela à parte**. **Documentos** = `pjDocsFor(iv)` (projeto executivo, autorização de intervenção de via, relatórios de furo/solda [HDD], as-built, RTQ),
    **só com botão Abrir** (arquivo real do Storage) — **anexar/remover ficam na configuração** (`projeto_cfg`).
    **Progresso por atividade (2026-10-06, era "mini-Gantt"):** AUDITORIA — o Gantt antigo plotava a barra por
    `ts` (data de **registro** do avanço), não por data de obra; sem cronograma planejado e com lançamento em
    lote (ex. AL13/F02 = 6 avanços em 8 min, 02/10) a linha do tempo colapsava e o eixo repetia a mesma data.
    Trocado por **barra de progresso (0–100%)** por atividade + a janela de registro como rótulo honesto (`gfmt`).
    **Avanços por atividade·subatividade (reescrito):** `pjRelGrupos(iv)` agrupa por atividade (nível 1) →
    subatividade, **só o que tem lançamento de fato** (`pjAvancosCur`), em ordem de execução (árvore); cada sub
    abre por avanço em **ordem de envio** (`ts` asc), com **observação + nome de quem enviou** (`autor_nome`, cai
    p/ `equipe`) + **fotos reais** (miniaturas, `pjRelAvRow`). **Removidos** o toggle `#pjAdvSeg` e o uso do stub
    `pjLeafHist` (deixava o bloco sempre vazio). **PDF consolidado (2026-10-07, merge real):** `pjRelPdf(iv)`
    (async) → overlay `#relatorio` com `pjRelDocHtml(iv)` (REL_CSS): dados + progresso + avanços (c/ autor/obs/
    fotos) + documentos. Os anexos (PDFs do executivo etc.) são **renderizados página a página** via **PDF.js**
    (`pjLoadPdfJs`/`pjRelRenderAnexos`, cdnjs 3.11.174, igual ao Leaflet) como imagens embutidas ao fim (`#relAnexos`,
    cada página `break-before:page`), então o "Salvar PDF" (window.print) sai como **um único documento mesclado** —
    não mais só a nota de "anexado". O botão de imprimir fica **desabilitado até os anexos renderizarem**; anexo que
    falhar (CORS/sem internet) cai numa nota `.relPend` com link p/ abrir. Anexo não anexado segue com nota explicativa.
- **Fotos obrigatórias no avanço (2026-10-07):** o `app_proj_avanco_registrar` só é chamado se houver **≥1 foto**
  (`if(!files.length){ toast(...); return; }` no handler de lançar); antes dava pra lançar sem nenhuma foto.
- **Modelo de dados (nós da árvore):** construtores `pjP` (%), `pjM` (metros meta/exec, % automático),
  `pjR` (registro), `pjSel` (**seleção de tipo**, `k:'sel'` — não mensurável), `pjG` (grupo); helpers `pjOc`
  (obra civil), `pjIL` (interligação), `pjILrep` (container replicável), `pjRamal`/`pjRamais` e
  `pjPeca`/`pjPecas`. **Ramal** (`pjRamal`) traz, nesta ordem: **OS SIGOS** e **Nº do Hidrômetro** (primeiro),
  **Nº do imóvel**, as-built **A1/A2/A3/P1** (registros), depois execução **Escavação/Assentamento/Ligação à
  rede** (% ativáveis). **Peça** (`pjPeca`) traz **Especificação (tipo de componente)** primeiro (`pjSel`, opções
  em `PJ_PECA_TIPOS`: **válvula de manobra, ventosa, descarga** (2026-09-28 — reduzido a essas 3; saíram registro/
  redução/tê/cap/luva/outro); o tipo
  escolhido aparece no cabeçalho do bloco), depois **Escavação/Escoramento/Montagem hidráulica/Reaterro/
  Recomposição de pavimento** (% ativáveis). `pjReg[rid]=node` mapeia elemento→nó p/ os handlers.
  `pjPct()` agrega: % = média das folhas ativas; `m` = exec/meta; grupo = média dos filhos. `ativo:false`,
  `k:'reg'` e `k:'sel'` não entram na média (nem viram `null%`). Meta **não** é limitador (passa de 100%).
- **Render dual (`pjNodeHtml`):** módulo-global `pjMode` (`'campo'`|`'cfg'`) + `pjLocked` decidem o que
  aparece: campo = `＋Lançar`/inputs de registro (só se liberada); cfg = toggles/steppers/selects (só se
  destravada). `pjZero` reseta `sel`→'' ao replicar bloco.
- **Idioma do app:** script é `type="module"` → funções **não** são globais; handlers via `.onclick=`
  (não `onclick=` inline), exceto `toast()` que está em `window`. Telas em `SCREENS` +
  `irPara()`: `projetos`→`pjHub()`, `projeto_campo`→`pjInit()`, `projeto_sup`→`pjSupEnter()`,
  `projeto_acesso`→`pjSupAcesso()`, `projeto_resumo`→`pjResumoEnter()` (det/cfg abrem via `pjOpen`/`pjOpenCfg`).
  Back buttons das telas ligados uma vez no load.
- **✅ Resolvido (2026-09-25):** reground nos dados reais; **persistência por snapshot** (`intervencao_estado`);
  **lançamento de avanço real** (grava no `%`/`exec`); **grant do Suporte no banco** (`proj_sup_acesso`/`ME.proj_sup`,
  vale entre dispositivos); histórico fabricado **removido**; **documentos reais**; **log de avanço real**
  (`intervencao_avanco` — autor/equipe/hora/fotos/obs; Resumo e Gantt reais); schema `13 - projetos_obra` **criado**.
- **⚠️ Ainda pendente:** (a) `status` (run/new/done) é **fixo**, não deriva do progresso; (b) **prazos/planejado ×
  realizado** — o Gantt mostra a janela real mas **não detecta atraso** (falta o cronograma planejado); (c) toggles
  são `<span>` (sem teclado). Datas do log são reais (ts); o parse legado DD/MM só aparece na exibição.
- **Schema `13 - projetos_obra` (2026-09-25):** **`intervencao_estado`** (snapshot da árvore),
  **`intervencao_documento`** (docs por tipo) e **`intervencao_avanco`** (log de lançamentos, append-only).
  Cadastro georref das intervenções vem de **`7 - setorizacao.intervencoes_pontuais`/`intervencoes_lineares`**
  (importadas do gpkg CRONOGRAMA_MG).
- **Próximos passos sugeridos:** controle de atividades = **prazos & atraso** (planejado × realizado, farol) +
  **log de avanço real** (com fotos/equipe), depois impedimentos, painel e alertas.

## 12. Meus colaboradores — tela `meus_colab` (substitui a Gestão de Pessoas, 2026-10)

A antiga **Gestão de Pessoas** (schema `"14 - pessoas"`: candidatos, aprovação de vaga, carta proposta, ativação,
checklist de setup, desligamento, premissas de benefícios, RH/`pessoas_admin`) **foi removida do app**. A
admissão/desligamento voltam a ser pela planilha de usuários (`Usuarios_AcquaHub.xlsx` → `public.perfil`).

- **Quem vê:** desde 2026-11-13 (sw v391) o card **📇 Meus colaboradores** fica **dentro do hub 👥 RH** (§22), que tomou o
  lugar dele na home › 🧰 Suporte; no hub ele só aparece para `ME.pode_aprovar`. **Aprovador** vê os colaboradores **ativos** que o têm como Aprovador 1 ou 2; **admin** vê
  todos os ativos. O próprio usuário não aparece na lista dele.
- **Tela:** busca (nome/e-mail/cargo), chips de consórcio (com contagem), select de área; total + quantitativos
  **por área, consórcio, projeto, cargo, modalidade e direto/indireto** (barras simples, `mcBloco`), e a lista —
  tocar num colaborador abre a ficha (`mcFicha`): e-mail, cargo, consórcio, código+área, frente, projeto,
  direto/indireto, modalidade, matrícula, admissão, aprovador 1 e 2. **CPF não é exibido.**
  Estado `mcData, mcCons, mcArea, mcSel`; tudo filtrado no cliente sobre uma única chamada.
- **RPC:** `app_meus_colaboradores()` (`SECURITY DEFINER`; devolve `[]` se o chamador não for aprovador/admin).
- **Aviso de novo colaborador:** trigger `trg_perfil_novo_colaborador` (`AFTER INSERT OR UPDATE OF aprovador_uuid,
  aprovador2_uuid, ativo ON public.perfil`) → `sup_notificar` (notificação **pessoal**, sem `p_exceto`) para o
  Aprovador 1/2 que **acabou de ser vinculado** (ou quando o colaborador é reativado), `link='meus_colaboradores'`
  (`supGoAct` → `irPara('meus_colab')`; os links antigos `pessoas_*` também caem aqui). Na prática dispara quando
  o admin/a sincronização da planilha preenche os aprovadores de um usuário novo.
- **Migrações:** `docs/migracao_meus_colaboradores.sql` (RPC + trigger). A limpeza do banco antigo é **opcional e
  destrutiva**: `docs/migracao_remove_gestao_pessoas.sql` (dropa `app_pessoas_*` e o schema `"14 - pessoas"`
  inteiro, com dados de candidatos) — só rodar depois de exportar/backup. `perfil.pessoas_admin` foi mantida
  (o `app_me` ainda a devolve; não é mais lida pelo front). Os logos `logo-aguas-integradas.png`/
  `logo-eficiencia-hidrica.png` (usados só pela carta proposta) ficaram em `public/` e no `ASSETS` do `sw.js`.

## 15. Gestão de VRPs (`vrpman`, schema `8 - coleta_campo`)

> **Identificador exibido = `cd_no_agua` (2026-11-25, sw v457, `docs/migracao_vrp_cd_no_agua.sql`):** em toda a
> Gestão de VRPs (campo, gestão de serviços, pendências, ficha, cronograma, programar, PDFs de OS e de visita) a VRP
> aparece pelo **código do nó COPASA** (`vrps.cd_no_agua`, ex. `VRP1435553` — 148/148 preenchidos, sem repetição);
> o `num_vrp` (ex. `ZA 0200/VRP85`) vira **nome secundário** (sublinha/“Nome” no PDF). Helpers `vmVrpId(o)` =
> `cd_no_agua || num_vrp` e `vmVrpSub(o)` = `num_vrp` quando há os dois — **use-os em tela nova do módulo** em vez de
> `o.num_vrp`. Os datalists (Programar e busca da Ficha cadastral) usam `cd_no_agua` como valor e aceitam o `num_vrp`
> digitado. `app_vrp_ficha_listar`/`_os_listar`/`_os_programaveis`/`_pendencias_listar`/`_prev_farol` passaram a
> devolver `cd_no_agua` (lido de `vrps`, não do snapshot da OS) e ordenam por ele; `_os_listar.p_vrp` aceita os dois.
> A chave interna continua `vrps.id` (`vrp_id`). **Estendido ao resto do app (mesmo PR, `docs/migracao_vrp_cd_no_agua_textos.sql`):**
> Visita primária (§2.4, `vrpIdLabel`/`vrpSub`), Cadastro técnico (título do popup `cadVrpTit` + rótulo da busca em
> `app_cadastro_buscar`), Consolidador (`fisc_execucoes.descricao`; o campo `local` segue com o `num_vrp`), RDO (`rdo_eventos`:
> lista de OS e detalhe `vrp`) e Vitrine (`app_vitrine_feed`/`_dados`) — sempre `cd_no_agua` com fallback no `num_vrp`.
> Dias já validados (`fisc_dia`) e RDOs fechados guardam o texto antigo. ⚠️ O `cd_no_agua` já começa com "VRP": não
> prefixe "VRP " de novo (use `fisc_vrp()` no banco; no front, teste `/^\s*VRP/i`).

> **Reorg 2026-10:** o card da home virou **"VRPs – Campo"** (renomeado só **"VRPs"** em 2026-12-16, sw v632) e o hub `vrpman` (`vmHub`) ficou **só com 🏗️ Campo**
> (Minhas OS / Visita primária). As 3 telas de **gestão — `vrpman_serv` (Gestão de serviços), `vrpman_fichas`
> (Ficha cadastral), `vrpman_prev` (Cronograma preventivo)** — **migraram para o Auxiliar de Programação ›
> categoria "Gestão de VRPs"** (renderizadas por `apInit()`, gate `ME.vrp_gestao`, ⚙️ `vrpman_cfg` admin). As
> telas em si não mudaram; seus back-buttons e os redirects de gate agora apontam para `auxiliar_programacao`.
>
> **Ficha cadastral no Campo (2026-11-16, sw v404):** o hub `vrpman` ganhou o botão **📇 Ficha cadastral**
> (`#vmHubFichas`), que abre a mesma tela `vrpman_fichas`. O back-button (`#vmFichasBack`) volta para quem abriu
> (`vmFichasBack` = `vrpman` ou `auxiliar_programacao`). Sem gate de gestão no front; no banco,
> `app_vrp_ficha_listar` passou a exigir só login (`docs/migracao_vrp_ficha_campo.sql`). Na ficha aberta, **＋ Abrir OS**
> e "gerar OS" da pendência seguem só para gestão/admin.
>
> **Melhorias 2026-10 (UX):** (1) **Ficha cadastral** (`vmFichasRender`) ganhou **busca pesquisável de VRP**
> (input + `datalist`, filtra os cards ao digitar); (2) na **ficha aberta** (`vmFichaOpen`) há botão **＋ Abrir OS**
> (gest.) que reusa `vmProgramar(vrp,num)` → escolhe tipo (corretiva/preventiva/substituição) + usuário + data;
> (3) o **select de VRP ao Programar** (`vmProgramar`) virou **input+`datalist` pesquisável** (resolve o texto
> digitado → `vrp_id` via `elig`); (4) **Execução** (`vmPhoto`/`vmPhotoMulti`) — removido `capture="environment"`
> para o usuário **escolher foto da galeria** (não força a câmera); (5) **Gerar OS a partir de pendência**
> (`vmGerarCorr`, usado na ficha, na OS e na gestão › Pendências) agora tem **seletor de tipo de OS**
> (corretiva/preventiva/substituição) — RPC `app_vrp_pendencia_gerar_os` ganhou `p_origem` (drop+create, §0.6;
> deixou de bloquear pendência de substituição); pendências de substituição também viraram acionáveis.

Vertente de **gestão de serviços de manutenção** sobre as VRPs (separada do módulo `vrp`, que é só
levantamento/inventário). Card **🔧 Manutenção de VRPs** na categoria **🚧 Em desenvolvimento** da home
(gate `ME.dev_acesso` via `homeGate` — opaco `.mod soon` + 🔒 p/ quem não tem, como Perdas/Pessoas; quando
maduro, promover para 🛠️ Execução como foi feito com Projetos). Hub (`vmHub`) com 2 categorias: **🏗️ Campo**
(executar OS — qualquer autenticado) e **🧰 Gestão** (backoffice, gate `ME.vrp_gestao`). Campo + Gestão entregues.

**Modelo de dados (app-only, RLS on, acesso só via RPC definer):**
- **`vrp_os`** — ordem de serviço de manutenção. `os_numero` interno `VRP-OS-AAAA-NNNN` (contador por
  ano em `vrp_os_contador`) + **`os_sigos`** (OS da COPASA, opcional, preenchida no backoffice).
  `origem` (preventiva/corretiva/programada/avulsa), `status`
  (programada→em_execucao→concluida/concluida_pendencia/retorno/improdutiva), `atribuido_uuid` (quem
  recebe — **só usuário, não há equipe**), `programada_para`, `dmc` (spatial VRP→DMC via `vrp_dmc_de`),
  geom/gps, campos-ficha reaproveitados da última OS (`modelo`/`tem_controlador`/`controlador_modelo`/
  `ponto_critico_ref`), pressões encontradas/finais, estabilizada/vazamento_pos/liberada, `respostas`/
  `fotos` jsonb, **`pendencia_id`** (quando é uma corretiva que resolve uma pendência).
- **`vrp_pendencia`** — pendência técnica gerada na OS (`os_id`). Ciclo: **aberta → em_andamento**
  (quando o backoffice gera a corretiva, `os_correcao_id`) **→ resolvida** (ao concluir a corretiva,
  `resolvida_os_id`). Regra do usuário: **toda pendência se resolve por uma OS corretiva derivada** —
  nunca fecha manual nem "dentro" de outra visita.
  **Consolidação (2026-10-15):** o encerramento gera **uma única pendência** por OS — `app_vrp_os_concluir`
  consolida todos os problemas relatados num só registro (descrição em lista ` • `; `tipo='multiplos'` se
  houver mais de um, `lado` só se único) em vez de 1 linha por item. E **`app_vrp_pendencia_gerar_os` gera
  UMA OS corretiva que cobre todas as pendências abertas da mesma VRP** (vincula todas via `os_correcao_id`,
  obs lista todas) — uma visita resolve tudo, evita ir ao local mais de uma vez. **Front:** na tela da OS
  (gestão, `vmOsView`), quando há pendência aberta sem corretiva, botão **"Programar correção (OS única)"**
  → abre o diálogo e gera a OS; `vmGerarCorr(pendId, after)` ganhou callback e texto novo. As 2 pendências
  legadas da VRP-OS-2026-0009 foram **mescladas em 1**. **Na ficha da VRP (`vmFichaOpen`, 2026-10-15):** a
  seção "Pendências abertas" ficou **clicável** — uma pendência `aberta` (só p/ gestão `vrp_gestao`/admin) vira
  botão "programar ›" que chama `vmGerarCorr` e gera a OS corretiva única; `#vmModal` subiu p/ z-index 10001
  (abre sobre a ficha).
  **Form de execução (2026-10-15):** campos manuais que abrem condicionalmente agora são **obrigatórios**
  (`vmValid`): descrição do "Intervir" (passo 3·Condição), pressão encontrada quando conecta o manômetro
  (passo 2), "Descreva Outro" (passo 4). E **cada serviço marcado** no passo 4 abre um bloco próprio com
  **descrição + fotos obrigatórias** (`vmSlug(serviço)` → `servd_<slug>` em `respostas`, fotos `serv_<slug>_N`),
  no lugar do campo único de fotos. `vmReport` (PDF) mostra descrição e fotos por serviço (compat. OSs antigas
  com prefixo `servico`). **Gatilhos de status** (sugerido, ajustável no fim): **improdutiva** = na Chegada,
  "VRP localizada? Não" ou "Caixa acessível? Não" (botão "Encerrar como improdutivo" + foto do ponto);
  **concluida_pendencia** = `vmPendencias()` ≥1 (tomada mont/jus não resolvida, adequação civil/acesso não
  resolvidos, vazamento após=Sim, liberada=Não); senão **concluida**.
  **Status 100% automático (2026-10-15):** o executor **não escolhe mais** o status — removido o seletor da tela
  de resultado (`vmScrResult`/`vmstatuspick` e o handler `[data-status]`); `S.status=vmSugere()` sempre. Logo,
  **improdutiva só ocorre pelo caminho da Chegada** (não localizada/inacessível); com visita completa nunca é
  forçável. **Nova regra de pendência:** condição **"Intervir" sem serviço executável mapeado** (corrosão,
  ruído, **condição geral** — fora de `VM_INT_SERV`) **gera pendência** com a descrição (ex.: "precisa trocar a
  VRP"). **"O que aconteceu" visível:** as descrições (`d_<cond>`, `servd_<serviço>`, `serv_outro`) agora
  aparecem na **tela de resultado** (bloco "O que aconteceu"), no **relatório PDF** (`vmReport` §3/§4) e na
  **tela da OS da gestão** (`vmOsView` §3/§4) — antes só os rótulos "Intervir/OK" iam pro PDF.
  **Substituição — parte 1 (2026-10-15):** 3º tipo de OS. **`origem`** aceita **`substituicao`** (programável no diálogo:
  segmento Preventiva/Corretiva/**Substituição**). Na **finalização** o executor responde **"Necessita substituição da VRP?"**
  (`nec_subst`); se Sim + descrição → `vmPendencias` gera uma pendência **`tipo='substituicao'`** própria. No `app_vrp_os_concluir`
  essa pendência **NÃO é consolidada** com as demais (fica separada e evidente); `app_vrp_pendencia_gerar_os` **recusa** gerar
  corretiva para ela e a **exclui** da cobertura (uma substituição não se resolve por corretiva). `app_vrp_os_programar` permite
  **programar substituição mesmo com pendência aberta** e vincula/resolve a pendência de substituição. Displays (ficha, OS, lista de
  pendências) mostram badge **⚠ SUBSTITUIÇÃO** em vermelho.
  **Substituição — parte 2 (2026-10-15, form próprio):** quando a OS é `substituicao`, o wizard usa um **fluxo próprio**
  (`vmExecRender`/`vmStepbar`/`vmValid` ramificam por `hdr.origem`): **Chegada → VRP anterior → VRP nova → Pressões →
  Finalização**. `vmScrSubAnt` mostra o cadastro atual (read-only) + foto da VRP removida + motivo; `vmScrSubNova` captura os
  **dados cadastrais/técnicos da nova VRP** (diâmetro, modelo, atuação, controlador, pressões de projeto, ponto crítico, obs) +
  foto da nova. `app_vrp_os_header` agora devolve `origem` e `atuacao`. Na conclusão, `app_vrp_os_concluir` **recadastra
  `"2 - infra_agua".vrps`** (diametro/pres_max/pres_saida/pres_min/atuacao/observacao) a partir de `p_campos.cad_*`; o **nó de
  água é mantido**. `respostas.vrp_anterior`/`vrp_nova` guardam o antes×depois, exibido no **relatório PDF** e na **tela da OS**
  ("🔁 Substituição — anterior → nova"). `nec_subst` fica oculto no fluxo de substituição. Validado E2E: DN 50→200, 58→55 mca.
- **`vrp_prev_config`** (intervalo padrão por consórcio + `aviso_dias`) + **`vrp_prev_vrp`** (override
  por VRP). Próxima preventiva = última OS concluída + intervalo efetivo (override→consórcio→180).

**RPCs (`public`, definer):** campo (authenticated) — `app_vrp_os_header`/`app_vrp_os_abrir` (gera nº;
assume a programada da VRP se houver)/`app_vrp_os_concluir` (grava tudo, materializa pendências, e se
a OS tem `pendencia_id` e foi concluída, **fecha a pendência**)/`app_vrp_os_minhas`/`app_vrp_os_ver`/
`app_vrp_ficha` (cadastro+última OS+histórico+pendências+próxima preventiva)/`app_vrp_dmc_listar`.
Gestão (admin **ou** `perfil.vrp_gestao_acesso`, via `vrp_pode_gestao`) — `app_vrp_os_listar`
(filtros consórcio/DMC/status/origem/período + lat/lon p/ mapa)/`app_vrp_os_kpis`/`app_vrp_os_programar`
(cria programada e notifica)/`app_vrp_os_set_sigos`/`app_vrp_pendencias_listar`/
`app_vrp_pendencia_gerar_os` (corretiva derivada)/`app_vrp_pendencia_atualizar`/`app_vrp_prev_config_get`
/`_set`/`app_vrp_prev_vrp_set`/`app_vrp_prev_farol`. **Trigger** `trg_vrp_os` → `sup_notificar` (programada
→ o usuário atribuído; retorno/pendência → a gestão). `app_me` expõe `vrp_gestao`.

**OS com escopo VRP + controlador (2026-12-18, sw v654, `docs/migracao_vrp_os_escopo.sql` — OPEX do controlador, parte 1 de 3):**
a OS continua presa à VRP (`vrp_id`) e ganha **`vrp_os.escopo`** (`vrp_ctrl` = VRP + controlador · `vrp` = só VRP, legado/padrão ·
`ctrl` = só controlador) + **`controlador_id`** (o painel atendido; obrigatório quando o escopo inclui o controlador — check
`vrp_os_escopo_ctrl_ck`). O controlador vem do **vínculo ativo** da VRP (`vrp_controlador_vinculo.vrp_cd_no_agua = vrps.cd_no_agua`,
ver §8 › Controlador de VRP). Helpers internos sem grant: `vrp_ctrl_ativo(vrp_id, full)` (código, fabricante/modelo, nº de série,
chip, desde; com `full` também componentes ativos e trocados) e `vrp_ctrl_hist(vrp_id)` (painéis anteriores = vínculos encerrados).
RPC nova `app_vrp_ctrl_ativo(p_vrp_id | p_pendencia_id)` (gestão). `app_vrp_os_programar` e `app_vrp_pendencia_gerar_os` ganharam
`p_escopo` (drop+create, §0.6): escopo com controlador exige controlador em operação, e **substituição só com escopo `vrp`** (a
substituição do controlador é a parte 3). `app_vrp_os_programaveis` devolve `ctrl` (código); `_listar`/`_minhas`/`_ver`/`_ficha`
(histórico) devolvem `escopo` (+ controlador); `app_vrp_os_header` devolve `escopo` da OS programada e `controlador` (com
componentes); `app_vrp_ficha` devolve `controlador` e `controladores_anteriores`. **Front:** no Programar e no Gerar OS da
pendência aparece o segmento **"Atender · controlador CTRL-x"** (VRP + controlador / Só VRP / Só controlador) só quando a VRP tem
controlador em operação (padrão VRP + controlador); cards de OS, Meus serviços, tela da OS e histórico da ficha mostram o escopo
quando não é só VRP (`vmEscTxt`); a ficha ganhou a seção **Controlador** (`vmFichaCtrlHtml`: código, desde, fabricante/modelo,
nº de série, chip, componentes, componentes trocados, controladores anteriores) e a linha "Controlador" da grade mostra o código;
o cabeçalho da OS em campo mostra "Atender" e o controlador. Substituição do controlador e preventiva de ciclo único: parte 3, abaixo.
Decisões do usuário: preventiva em **ciclo único** VRP + controlador; painel retirado vai para **baixa**; o módulo continua "Gestão de VRPs".

**Perguntas do controlador na OS de campo (2026-12-19, sw v656, `docs/migracao_vrp_os_ctrl_campo.sql` — OPEX parte 2 de 3):**
- **Etapas pelo escopo** (`vmFlow()`, chaves em `VM_STEPDEF`; títulos e barra numerados pela posição — `vmNo(chave)`; validação por
  chave em `vmValid`): substituição = Chegada › VRP anterior › VRP nova › Pressões › Calibração › Finalizar (sempre só VRP);
  **VRP + controlador** = Chegada › Pressões › Condição › Serviço › **Painel** › **Componentes** › Calibração › Finalizar;
  **Só controlador** = Chegada › Painel › Componentes › Finalizar; só VRP = como antes. O escopo só vale com controlador no
  cabeçalho (`vmEscExec()`); sem controlador em operação a OS volta a ser só VRP.
- **Chegada (só controlador):** "Painel localizado?/Painel acessível?", sem "Há água", fotos painel fechado/aberto.
- **Painel** (`vmScrPainel`, `VM_CTRL_CK`): energia/alimentação, bateria, comunicação/chip, dados chegando no Elipse, solenoides,
  alarmes — OK / Intervir / Não verificado; Intervir pede o que foi encontrado e "Resolveu agora?" (Não = pendência do controlador).
  No VRP + controlador pede a foto do painel aberto (`painel_aberto`). Estado em `vmExec.pnl`.
- **Componentes** (`vmScrComp`): "Trocou algum componente?" → marca os componentes ativos do controlador; por troca: nº de série do
  novo (opcional), descrição (vazio = a do anterior), motivo (obrigatório) e foto `ctrl_troca_<id>`. Estado em `vmExec.troca`.
- **Finalizar:** "Controlador em operação ao sair?" (Não = descrever + pendência `ctrl_oper`); só controlador não tem as perguntas
  da VRP (mont. final, estabilizada, vazamento, liberada, substituição).
- **Gravação:** `respostas.ctrl = {codigo, painel, trocas:[{componente_id, tipo, tipo_nome, n_serie_ant, n_serie, descricao, motivo}]}`.
  `app_vrp_os_concluir` (mesma assinatura) aplica as trocas quando a OS tem `controlador_id`, escopo `ctrl`/`vrp_ctrl` e foi concluída:
  o componente sai (`removido_em/por`, `motivo_remocao`, **`removido_os`**) e entra um novo do mesmo tipo (`origem='opex'`,
  **`instalado_os`**); componente que não está ativo naquele controlador recusa a OS inteira. `vrp_ctrl_ativo(full)` passou a
  devolver o `id` dos componentes (e `removido_os` nas trocas).
- **Pendência por parte:** coluna nova **`vrp_pendencia.parte`** (`vrp` | `ctrl`, padrão `vrp`). A conclusão consolida **uma pendência
  por parte** (antes: uma só para tudo que não era substituição); parte `ctrl` em OS sem controlador no escopo vira `vrp`.
  `app_vrp_ficha`, `app_vrp_os_ver` e `app_vrp_pendencias_listar` devolvem `parte`; ficha, tela da OS, PDF e Gestão › Pendências
  mostram "Controlador ·" antes da pendência do controlador (`vmPendTxt`). O **Gerar OS** da pendência já vem com o escopo pelas
  partes abertas da VRP (`vmEscDePartes`: só controlador → Só controlador; as duas → VRP + controlador).
- **Resumo, tela da OS e PDF:** seções Painel do controlador e Componentes trocados (`vmCtrlItens`), "Controlador em operação" na
  Finalização, campo "Atender" no PDF, fotos do painel e dos componentes novos; OS só controlador esconde as seções da VRP.

**Substituição do controlador + preventiva de ciclo único (2026-12-19, sw v657, `docs/migracao_vrp_ctrl_subst_prev.sql` — OPEX parte 3 de 3):**
- **Programar / Gerar OS:** "Substituição" aceita Só controlador e VRP + controlador (antes recusava). A pendência de substituição
  da VRP só é ligada à OS quando o escopo inclui a VRP. **Preventiva com controlador em operação = sempre VRP + controlador**:
  o segmento "Atender" mostra só essa opção quando o tipo é Preventiva (`vmEscPaint` guarda `st.orig/st.ctrl/st.box` e repinta ao
  trocar o tipo) e `app_vrp_os_programar`/`app_vrp_pendencia_gerar_os` recusam outro escopo.
- **Etapas** (`vmFlow`): substituição Só controlador = Chegada › **Painel retirado** › **Painel novo** › Finalizar; substituição
  VRP + controlador = Chegada › VRP anterior › VRP nova › Pressões › Painel retirado › Painel novo › Calibração › Finalizar;
  substituição só VRP como antes. `vmEscExec()` passou a valer também na substituição. OS Só controlador não mostra o setpoint da VRP.
- **Painel retirado** (`vmScrCtrlAnt`): dados do painel atual, aviso de baixa, motivo (obrigatório, `ans.ctrl_sub_motivo`) e foto
  `ctrl_removido`. **Painel novo** (`vmScrCtrlNovo`, estado `vmExec.cnovo`): fabricante, modelo*, nº de série*, chip e componentes
  (começa com os tipos do painel atual; tipo/descrição/nº de série, adicionar/remover; "Outro" exige descrição; tipos de
  `app_vrp_os_header.ctrl_tipos`) e foto `ctrl_novo`.
- **Gravação:** `respostas.ctrl = {codigo, painel:{}, trocas:[], sub_motivo, novo:{fabricante, modelo, n_serie, chip, componentes}}`.
  `app_vrp_os_concluir` (mesma assinatura), em OS de substituição com o controlador no escopo e concluída: encerra o vínculo do painel
  antigo (`motivo_fim` = "substituído na OS …: motivo"), marca o painel antigo **`baixado`** (decisão: não volta para estoque),
  cria o controlador novo (`CTRL-xxxx`, `origem_kind='vrp_os'`) com vínculo ativo na mesma VRP e componentes `origem='opex'` /
  `instalado_os`, e grava o código novo em `respostas.ctrl.novo.codigo` (também devolvido em `controlador_novo`). Trocas de
  componente não valem na substituição. O recadastro da VRP só roda quando o escopo inclui a VRP.
- **Tela da OS e PDF:** seções "Substituição do controlador" (motivo, painel retirado → baixado, painel novo com código/modelo/nº de
  série/chip, fotos) e "Componentes do painel novo" (`vmCtrlItens(d).sub`, nomes dos tipos em `VM_CTRL_TIPOS`); o bloco
  "Substituição (anterior → nova)" da VRP só aparece quando o escopo inclui a VRP. A ficha mostra o painel antigo em
  "controladores anteriores" (`vrp_ctrl_hist`).
- **Ciclo da preventiva** (`vrp_prev_ultima(vrp)`, usada em `app_vrp_prev_farol` e no CTE `ult` de `app_vrp_ficha`): conta a
  última OS concluída que **não** é Só controlador e, depois que o controlador entrou em operação, só as que atenderam VRP +
  controlador (OS só VRP antes do vínculo continuam valendo).

**Hub (2026-12-16, sw v633):** tela `vrpman` com título **VRPs** e só 2 cards, sem rótulo de seção nem texto: **Meus serviços**
(ex-"Minhas OS / Executar", `vrpman_campo`, título "Meus serviços") e **Ficha cadastral**. A **Visita primária** (`vrp`) saiu do
hub e ficou sem entrada no app (tela e RPCs `app_vrp_visita_*` seguem no código/banco).

**Frontend Campo (`index.html`, funções `vm*`):** hub `vmHub`; `vmCampoInit` (Minhas OS via
`app_vrp_os_minhas` + "Nova OS corretiva" → `vmNovaPicker` reusa `app_vrp_listar`); wizard de 6 telas
(`vmExecRender`: Chegada→Pressões→Condição→Serviço→**Calibração**→Finalização; substituição: Chegada→VRP anterior→VRP
nova→Pressões→**Calibração**→Finalização; `VM_NSTEP=6`, `VM_STEP_CALIB=5`) sobre o cabeçalho autofill,
com botões OK/Intervir/Não verificado, campos condicionais, pendências automáticas e sugestão de status;
fotos via `comprimir`+`vmUpload` (bucket `fotos-campo` prefixo `vrp-os/`), GPS global `gps`; conclusão
`vmEnviar`→`app_vrp_os_concluir`. **Ficha da VRP** (`vmFichaOpen`, overlay `#vmFicha`) e **relatório PDF**
(`vmReport`, reusa `#relatorio`+`REL_CSS`+`window.print`). Telas: `vrpman`/`vrpman_campo`/`vrpman_exec`.
**Setpoint em campo (2026-10-23):** o cabeçalho da OS (`vmHeaderHtml`) mostra sempre, fora do "dados do cadastro", o
**🎯 Setpoint da VRP (jusante)** = `vmAlvoJus()` (= `proj_jus`; na substituição, o `cad_pres_saida` digitado p/ a VRP
nova) + o montante de projeto como referência. Na tela Pressões o card de jusante rotula o valor como "Setpoint
(projeto)" (mesma fonte `vmAlvoJus()`) e a tela 5 mostra "Deixe a jusante no setpoint: X mca". Se a **Jus. final**
(`fim_jus`) ficar fora do setpoint (`vmJusForaProjeto()`, diferença ≥ `VM_JUS_TOL` = 0,1 mca), pede justificativa
obrigatória `fim_jus_motivo` (vai no `respostas` jsonb, sem mudança de banco; é descartada no envio se a jusante
voltou p/ dentro da tolerância) e ela aparece no resumo. O `onchange` de `fim_jus` só re-renderiza quando o aviso
aparece/some (não perde o foco ao tocar no próximo campo). O setpoint é a **pressão de projeto** (decisão confirmada em 2026-10-23); `pres_saida_campo` ("Jusante em campo") não é usada aqui.
**Ponto crítico × VRP + etapa de Calibração (2026-11-18, sw v418, `docs/migracao_vrp_ponto_critico.sql` — aplicada):**
tabela `"2 - infra_agua".vrp_ponto_critico` (1:1 com `vrps`: `vrp_id` PK/FK, `no_modelo` = nó J-xxxx do modelo,
`geom` Point 31983, `fonte`; RLS sem policy, só via RPC). Carga inicial: **101 VRPs de Betim** do modelo hidráulico
(`MH_ZA0200_Resumo_Atualizado.gpkg`, camada `pontos_criticos`, só localização + vínculo — pressões/setpoints do modelo
**não** foram carregados); VRPs em par (ex.: VRP1456982/83) têm o mesmo ponto. Sem ponto: VRP1684349, VRP1686884,
VRP1620847, VRP1620852, VRP1447579/80 (não opera/reserva) e todas as de Contagem. Helper `vrp_pc_json(vrp_id)` (sem grant)
→ `{no_modelo,lat,lon,dist_m}`, devolvido como `ponto_critico` por `app_vrp_ficha` e `app_vrp_os_header` (este também
passou a devolver `ult_pc`). **Ficha:** seção 🗺️ VRP × ponto crítico com mapa (`vmPcMapa`, VRP azul, PC vermelho, linha
tracejada) + 🧭 Navegar até a VRP (`vmVrpNav`, 2026-12-18, sw v649) e 🧭 Navegar até o ponto crítico (`vmPcNav`), ambos Google Maps; a linha "Ponto crítico" da grade mostra o nó e a distância. **OS — tela 5 · Calibração
(`vmScrCalib`, toda OS):** pressão na jusante (obrigatória → `press_jus_fin`/`fim_jus`, com a justificativa de setpoint que
antes ficava na Finalização) + pressão no ponto crítico (`press_pc_fin`/`fim_pc`) + **foto do manômetro no ponto crítico**
(`fotos.manometro_pc`), com mini-mapa e navegação. PC + foto são obrigatórios quando a VRP tem ponto cadastrado; sem ponto
é opcional, mas pressão informada exige a foto (`vmValidCalib`). A Finalização ficou com montante final + estabilizada/
vazamento/liberada/substituição. Relatório PDF e tela da OS ganharam a seção "5 · Calibração" (foto do manômetro no PDF).
Sem mudança no `app_vrp_os_concluir` (mesmos campos/jsonb).
**Pressão de projeto de Betim (2026-10-29):** carregada da planilha do projeto hidráulico (`VRP_SANDER_ENVIADO.xlsx`,
81 VRPs da ZA0200, casadas por `cd_no_agua`): Pressão de Entrada → `pres_max` (montante de projeto), Pressão de Saída →
`pres_saida` (jusante = setpoint) e Diâmetro da válvula → `diametro`. 67 valores substituídos + 13 preenchidos (1 já igual);
backup dos antigos em `"2 - infra_agua"._bkp_vrps_pressao_20261028`. Scripts `COPASA/scripts/vrp_pressao_projeto/`
(`comparar.py` gera o xlsx de aprovação; `validar.py` confere banco × planilha). A OS lê o cadastro ao vivo
(`app_vrp_os_header`), então OS já programadas passam a mostrar o setpoint novo sem migração. A **ficha** (`vmFichaOpen`)
ganhou no topo o mesmo destaque **🎯 Pressão de projeto — deixar a jusante no setpoint: X mca · montante Y mca**
(ou "não cadastrada"), e o item da grade virou "Proj. jusante (setpoint)". 26 VRPs de Betim fora da planilha e as 41
de Contagem não foram alteradas.
⚠️ **Cuidados:** funções `vm*` vivem no `<script type="module">` (não globais); a OS é criada no
`app_vrp_os_abrir` (abandonar o wizard deixa uma OS `em_execucao` — o backoffice enxerga). Base de VRPs
= `"2 - infra_agua".vrps` (148; `atuacao` é código, ex. "AL"; `pres_max`≈montante, `pres_saida`≈jusante).

**Frontend Gestão (`index.html`, funções `vm*`, gate `ME.vrp_gestao`):** `vmGestaoInit`/`vmGRender` com 3
subtabs + barra de filtros (consórcio + DMC): **Gestão de OS** (`vmGLoadOs`: KPIs + chips de status +
alternador Lista/Mapa Leaflet colorido por status + `＋ Programar`), **detalhe da OS** (`vmOsView`, tela
`vrpman_os`: 5 seções + pendências + **OS SIGOS** editável `vmSigos`→`app_vrp_os_set_sigos` + relatório +
ficha), **Pendências** (`vmGLoadPend`: tabela + `＋ Gerar corretiva` `vmGerarCorr`→`app_vrp_pendencia_gerar_os`),
**Preventivas** (`vmGLoadPrev`: farol Lista/Mapa colorido + config de intervalos `vmCfgSalvar` + `Programar`
`vmProgramar`→`app_vrp_os_programar`). ⚙️ **Acesso** (`vrpman_cfg`, admin) concede `vrp_gestao_acesso`
(`vmCfgInit`/`app_vrp_acesso_*`). Modais reaproveitáveis (`vmModal`). Colaboradores p/ atribuição via
`app_vrp_colaboradores_listar`. Telas `vrpman_gestao`/`vrpman_os`/`vrpman_cfg`. Mapas via `mapAddCamadaBase`
(tiles reais); marcadores `circleMarker` por status/farol. **Backend testado E2E** (abrir→concluir c/
pendência→gerar corretiva→resolver; listar/kpis/farol/programar).

**Reorg (2026-09-30, "Gestão de VRPs"):** módulo renomeado de "Manutenção de VRPs" → **Gestão de VRPs**.
- **Campo** ganhou o card **Visita primária** (`data-go="vrp"` — abre o módulo `vrp`/levantamento antigo), ao
  lado de "Minhas OS / Executar". **(2026-12-16, sw v633: card removido; hub `vmHub` só com Meus serviços + Ficha cadastral.)**
- **Gestão** = **3 cards diretos no hub do módulo** (`vmHub`, sem tela intermediária): **1) Gestão de serviços**
  (`vrpman_serv`, `vmServInit`/`vmServRender`: subtabs OS + Pendências); **2) Ficha cadastral** (`vrpman_fichas`,
  `vmFichasInit`: **lista/mapa de TODAS as VRPs** via `app_vrp_ficha_listar`, por VRP abre o overlay `#vmFicha`);
  **3) Cronograma preventivo** (`vrpman_prev`, `vmPrevInit`→`vmGLoadPrev`: farol + resumo de contadores). A ⚙️ de
  acesso (`vrpman_cfg`, admin) fica no cabeçalho da seção **Gestão** do hub. ⚠️ **Cards do hub são renderizados
  dinamicamente** → o handler global de `[data-go]` (ligado no load) NÃO os cobre; `vmHub` liga cada card
  explicitamente (`data-go` p/ Campo, `data-g` gateado p/ Gestão).

**Home (2026-10-01):** o card **"Gestão de VRPs"** foi **promovido** de 🚧 Em desenvolvimento para a seção **🛠️ Execução**
(mantém o nome; virou card simples `data-go="vrpman"` **sem gate `dev_acesso`** — removidos o `#cardVrpMan` e sua lógica no
`homeGate`; Campo p/ qualquer autenticado, Gestão por `vrp_gestao`). O card **"VRPs"** (`data-go="vrp"`) da seção Execução
foi **removido** — o módulo antigo já está dentro de Campo como **Visita primária**.
- **Gestão de serviços — OS:** filtro por **colaborador** (`p_atribuido`), cartão mostra **para quem está
  programado** e botão **Desprogramar** (`app_vrp_os_desprogramar` — só `programada`; se era corretiva de
  pendência, reabre a pendência).
- **Ficha da VRP (`vmFichaOpen`, `app_vrp_ficha`):** histórico **mescla OS novas + visitas primárias antigas**
  (`vrp_visita`) em ordem cronológica; cada item abre em popup — OS via `vmReport`, visita via `vmVisitaReport`
  (reusa `vrpRespPairs`/`vrpFotoPairs`/`REL_CSS`). Mantém as duas fontes até desativar o módulo `vrp` antigo.
- Novas RPCs: `app_vrp_os_desprogramar`, `app_vrp_ficha_listar`, `app_vrp_ficha` (+`visitas`),
  `app_vrp_acesso_listar`/`_set` (admin concede `vrp_gestao_acesso`), `app_vrp_colaboradores_listar`.

**Fluxo de serviços revisado (2026-10-02):**
- **Status = início→fim:** removidos `em_execucao` e `retorno`. Estados: `programada` (aberta) → `concluida` /
  `concluida_pendencia` / `improdutiva`. `app_vrp_os_abrir` não cria mais `em_execucao` (OS fica `programada` até
  concluir); `app_vrp_os_concluir` aceita só os 3 finais (coage `retorno`→`concluida_pendencia` p/ cliente antigo).
  Migração de dados aplicada (`em_execucao`→`programada`, `retorno`→`concluida_pendencia`).
- **"Não liberada" / "vazou após"** agora **geram pendência** (`vmPendencias`: tipos `nao_liberada`/`vazamento`) → a
  conclusão vira `concluida_pendencia` (antes era `retorno`), rastreável por OS corretiva.
- **Gestão de serviços — OS:** sem cards de KPI; só os **chips** com quantitativo entre parênteses —
  Todas/Programadas/Concluídas/C-pendência/Improdutivas (contagem via `app_vrp_os_kpis`).
- **Programar OS:** o dropdown carrega `app_vrp_os_programaveis` (VRPs **sem OS aberta e sem pendência aberta**).
  **Bloqueio** no `app_vrp_os_programar`: recusa VRP com OS `programada`/`em_execucao` ou pendência `aberta`/`em_andamento`.
- **Pendências ↔ OS:** `app_vrp_pendencias_listar` e `app_vrp_os_ver` expõem **OS pai** (`os_id`/`os_numero`),
  **corretiva** (`os_correcao_id`/`_numero`) e **resolvida** (`resolvida_os_id`). A tabela de pendências ganhou a coluna
  **Vínculo (OS)** clicável; na OS concluída c/ pendência cada pendência tem link **"abrir corretiva"**; a OS corretiva
  mostra o banner **"é corretiva de"** → OS pai. Nova RPC: `app_vrp_os_programaveis` (gestão; definer).
- Telas: +`vrpman_serv`/`vrpman_fichas`/`vrpman_prev`. sw `coleta-v197`→`v198`.

**Ajustes de UX (2026-10-01, sw v199→v200):**
- **Campo não abre mais OS avulsa** — removido "Nova OS corretiva"; o colaborador só executa o que o backoffice
  programou (`vmNovaPicker` removido). **Minhas OS** ganhou **Lista/Mapa** (`vmCampoMapRender`, marcadores dos
  serviços programados; popup com **Navegar** no Google Maps + **Preencher OS** `vmAbrir`). `app_vrp_os_minhas`
  passou a devolver `lat/lon`.
- **Wizard — Condição → Serviço:** marcar **"Intervir"** em Filtro/Piloto/Vazamento **pré-seleciona** o serviço
  correspondente na Tela 4 (`VM_INT_SERV`); corrosão/ruído/geral seguem só como anotação.
- **Wizard — "Resolveu agora?"**: tomada (Tela 2) e adequação civil / acesso (Tela 4) só geram pendência se o
  operador responder **Não**; **Sim = executado em campo, sem pendência** (`vmPendencias` passou a exigir
  `tomres_*`/`res_*` = Não). Atende "ele mesmo executa ao invés de gerar pendência".
- **Wizard — múltiplas fotos de serviço** (`vmPhotoMulti`, chaves `servico_N`); validação e relatório ajustados.
- **Filtros compactos** (`.vmfbar2`/`.vmff`): Consórcio virou **dropdown**, Consórcio + DMC **lado a lado**,
  Colaborador abaixo (ocupa menos espaço horizontal).
- **Tooltip de etapa** nos cards de OS (`title`, `VM_STAGE` + selo ⓘ): explica o status e em que etapa do
  processo a OS vive.

**OS SIGOS obrigatória + filtro de situação no SIGOS (2026-11-11, sw v361, `docs/migracao_vrp_os_sigos_obrig.sql`):**
para não haver serviço executado no AcquaHub sem OS no SIGOS.
- **Programar** (`vmProgramar`) e **Gerar OS da pendência** (`vmGerarCorr`) têm o campo **OS SIGOS \*** (obrigatório,
  `#vmPgSig`/`#vmGcSig`, com o aviso do Vínculo SIGOS ao digitar). O front recusa vazio e número fora do padrão
  (`vmSigOk` = mesma regra de `sigos_os_base`: 12 dígitos sem os zeros à esquerda, ou a base de 10).
  `app_vrp_os_programar` e `app_vrp_pendencia_gerar_os` ganharam `p_os_sigos` (grava em `vrp_os.os_sigos`, recusa
  formato inválido). **Editar** a OS SIGOS (`vmSigos`→`app_vrp_os_set_sigos`) não aceita mais apagar o número.
- **Fase 2 pendente:** no banco o `p_os_sigos` ainda é opcional (default null) para o app antigo em cache não quebrar;
  depois deste front em produção, aplicar o bloco "Fase 2" do arquivo de migração (torna obrigatório no servidor).
- **Gestão de serviços — OS:** segunda linha de chips **Situação no SIGOS** (`vmG.sig`, `VM_SIG`), sobre a lista já
  filtrada por status/consórcio/DMC/colaborador: Sem OS SIGOS · Pendente · Executada · Encerrada sem execução · Não aparece
  no SIGOS · Nº fora do padrão · **⚠️ Concluída no app, não executada no SIGOS** (`vmSigDiverg`). A situação vem do
  mesmo selo do Vínculo SIGOS (`sgxGet` → `app_sigos_os_status`, em lote); filtro só no navegador, sem RPC nova. Chips
  com contagem zero ficam escondidos. Vale para lista e mapa.

**✏️ Correção da OS pela gestão (2026-11-13, sw v376, `docs/migracao_vrp_os_editar.sql`):** na ficha da OS
(`vrpman_os`), quem tem gestão de VRP (`ME.vrp_gestao`/admin) vê um **lápis** ao lado do título quando a OS já foi
executada (status ≠ `programada`). Abre o modal `vmOsEditar` com os campos do formulário de campo — chegada, pressões
(conectou? + encontrada), condição (OK/Intervir/Não verificado + descrição), serviços (chips + peça/outro + detalhe por
serviço), finalização (pressões finais, justificativa da jusante, estabilizada/vazamento/liberada) e observação — e
**motivo da correção obrigatório**. Grava por `app_vrp_os_editar(p_os_id, p_respostas, p_campos, p_motivo)` (gate
`vrp_pode_gestao()`): faz *merge* em `respostas` (preserva `vrp_anterior`/`vrp_nova` etc.) e sobrescreve as colunas
espelhadas `press_*`, `estabilizada`, `vazamento_pos`, `liberada`, `obs`. **Não muda status, pendências, fotos nem GPS**
(nem o cadastro da VRP numa substituição) — o trigger de aviso não dispara (status igual). Cada correção fica em
`"8 - coleta_campo".vrp_os_edicao` (antes/depois + motivo + quem/quando, RLS sem policy) e aparece na ficha na seção
"Correções da gestão" (`app_vrp_os_ver.edicoes`). A ficha também passou a mostrar a observação e a justificativa da jusante.

## 16. Telemetria (CCO COPASA) — `// MÓDULO TELEMETRIA (CCO COPASA)` · tela `telemetria` (admin-only)

Importa os **CSVs horários/sub-horários exportados do sistema CCO da COPASA** (telemetria de macro,
reservatório e booster) e alimenta o banco, já cruzando com o cadastro técnico. **Não há API da COPASA**
(em desenvolvimento) → a extração é manual (o usuário baixa os CSVs) e a ingestão é por **upload no app**.
Card **📡 Telemetria (CCO)** na home › 🚧 Em desenvolvimento (movido em 2026-10), **hidden**, mostrado por `homeGate()` só para **admin**
(`ME.is_admin`); `telemetriaInit()` também barra não-admin.

**Os dados (3 esquemas, detectados pelo cabeçalho):** separador `;`, decimal `.`, timestamp
`DD/MM/YYYY HH:MM`, granularidade **5 min**, `Sinal`=1 (telemetria viva). Nome do arquivo =
`CODIGO - CODIGOCOPASA.csv` (o `CODIGOCOPASA` = `cd_no_agua`, chave de cruzamento).
- `Momento;Vazao;Volume;Sinal` → **macro** (`vazao_volume`): vazão L/s + volume acumulado m³.
- `Momento;B01;B02;B03;B04;Nivel_Suc;Pressao_Suc;Pressao_Rec;Sinal` → **booster** (`bombas_pressao`).
- `Momento;Nivel;Sinal` → **reservatório** (`nivel`).

**Banco — schema `"15 - telemetria"` (app-only):**
- `tele_unidade` — dimensão (1 linha/unidade): código CCO, código COPASA, za/cidade, tipo, esquema +
  cruzamento com o cadastro (`cadastro_tabela`/`cadastro_id`/`nome`; **`null` = unidade fora do nosso
  cadastro**). Match por `cd_no_agua` contra `"2 - infra_agua".unidades_{macromedicao,reservatorio,elevatoria,booster_bomba,poco}`.
- `tele_leitura` — fatos em **formato longo** `(unidade_id, momento, grandeza, valor)`, PK nas 3 primeiras
  (reprocessar não duplica). Um formato serve os 3 esquemas e qualquer grandeza futura. Índices btree
  `(unidade_id,momento)`, BRIN `momento`, btree `grandeza`. Momento = `timestamptz` local −03.
- `tele_carga` — log de ingestão por arquivo.
- Views `vw_cobertura` (unidade × cadastro × estatística de leituras) e `vw_cadastro_sem_tele` (inverso:
  pontos do cadastro sem telemetria).

**RPCs públicas (SECURITY DEFINER, grant `authenticated`+`service_role`):**
- `app_tele_unidade_upsert(p_codigo_unidade,p_codigo_copasa,p_za,p_cidade,p_tipo,p_esquema)` → upsert da
  unidade, resolve o match com o cadastro, retorna `id`.
- `app_tele_ingest(p_codigo_unidade,p_rows jsonb,p_arquivo,p_hash)` → insere o lote `[{m,g,v}]` com
  `on conflict do update`, loga a carga. Exige a unidade já cadastrada.
- `app_tele_cobertura()` → `setof vw_cobertura` para o painel.

**Frontend (`telemetria`):** dropzone (vários CSVs), prévia (arquivo→unidade/tipo/esquema/linhas/cadastro),
**Processar** com barra de progresso, resumo e painel **Cobertura × cadastro** (KPIs + tabela). Parsing é
client-side (mesma lógica do schema); grava **pela sessão do usuário via RPC — sem service key no front**.
Opção **"Enviar só leituras novas"** (incremental): usa `momento_max` da cobertura por unidade e só manda
`momento > último`. Consórcio por `webkitRelativePath` (pasta) → seletor → `null` (upsert faz `coalesce`,
não sobrescreve za bom já gravado). Lotes de 5000 leituras por chamada.

**Cuidados:**
- **Ingestão é online** (grava direto no banco; não passa pela fila offline). É tarefa de mesa/admin.
- **Carga histórica** (meses de 5 min = dezenas de milhões de linhas) é pesada numa aba — o módulo faz com
  progresso e retomada (reprocessar é idempotente; incremental pula o que já entrou), mas para o backfill
  inicial há também o script `scripts/telemetria/ingest_telemetria.py` (mesmas RPCs, via `service_role`,
  mais rápido). Dia a dia = só o módulo.
- Schema **15** (não 14 — "14 - pessoas" é legado). App-only: sem `USAGE` para papéis `gis_*`.
- **Estado atual (2026-10-16):** dimensão com **101 unidades** carregada; **25 no cadastro, 76 fora**
  (candidatas a inclusão — ver `vw_cadastro_sem_tele`/`vw_cobertura`). Série temporal entra pelo
  módulo/script.

## 17. Vitrine (TV) — `// VITRINE (TV)` · tela `vitrine` (🚧 Em desenvolvimento, gate `dev_acesso` — 2026-10-27)

Painel para a TV da sala: **apresentação em loop** com as atividades de campo (fotos + mapas) e indicadores,
**ao vivo** — a cada volta completa busca os dados de novo (`vtCarregar`) e recomeça.
- **Acesso:** card `#homeVitrine` na categoria **🚧 Em desenvolvimento** (mesmo padrão do `#cardPerdas`): nasce
  `mod soon` + 🔒; `homeGate()` libera por **`ME.dev_acesso`** (admin sempre) — tira `soon`/🔒 e liga `onclick` →
  `irPara('vitrine')`; sem acesso, o clique dá `toast('Acesso restrito')`. `vtInit` repete o check (`vtPode()`).
  A RPC **`app_vitrine_dados(p_desde date default null)`** (SECURITY DEFINER, `docs/migracao_vitrine.sql`) usa o
  mesmo gate das `app_nrw_*` (`funcao='admin' or dev_acesso`). **Liberar alguém = engrenagem ⚙️ da categoria**
  (`dev_acesso`), sem código. (Até 2026-10-27 era uma lista de e-mails fixa no app e na RPC — removida.)
- **Período:** padrão = desde a última sexta-feira (`p_desde` nulo). Atividades: instalação/remoção de logger, OS de VRP
  executadas (≠ programada), ocorrências da pesquisa, recomposição de pavimento, mapeamento de pressão, avanços de obra
  (sem GPS) e solicitações de serviço. Indicadores: "Situação agora" (loggers em campo, frota, manutenções, pendências
  VRP, solicitações/ocorrências sem OS, checklists do dia, usuários) e "No mês até agora". "Loggers em campo" = instalados
  e não removidos (`data_instalacao` preenchida — o planejado ainda não instalado não conta).
- **Tela:** `<main id="vitrine">` é overlay `position:fixed` com tema escuro próprio (`.vt-*`), botões ⛶ Tela cheia e
  ✕ Sair (canto sup. dir., semitransparentes). Teclado: ←/→ navega, espaço pausa, Esc sai. Mapas Leaflet com base
  **Esri Dark Gray** (o CARTO passou a exigir chave). `irPara` chama `vtParar()` ao sair (limpa timers).
- Estado em `var`/lista dentro da função de propósito: `homeGate`/`irPara` podem rodar antes do fim da avaliação do módulo.
- **Cuidados:** a TV roda o dia todo — todo mapa criado vai para `vtMapas` e `vtSoltarMapas()` faz `m.remove()` antes
  de remontar o deck (o Leaflet prende o mapa no `resize` do window; sem isso cada volta vaza ~1 mapa por slide). Não
  chamar `vtSoltarMapas` em `vtParar` (roda em todo `irPara`, possivelmente antes de `vtMapas` existir). A linha do
  tempo do slide do dia é ajustada ao mostrar (`vtAjustaTl`): se não cabe, esconde as mais antigas com "+N mais cedo".
- **Vitrine unificada (2026-11-10, sw v346, `docs/migracao_vitrine_unificada.sql`):** a TV deixou de separar "AcquaHub" de
  "SIGOS" — tudo é **serviço executado**, por **família de serviço** (a mesma taxonomia do SIGOS/RDO: `sigos_servico_grupo`;
  o app entra em Loggers de pressão, VRP, Pesquisa de vazamento, Fiscalização de irregularidade (ocorrência `Fraude - …`),
  Recomposição de pavimento (ponto levantado), Obras (projetos) e Atendimento comercial). **Desde 2026-11-11** (migração
  `rdo_fiscalizacao_regra_bi`, ver §21.4) a família do SIGOS vem de `sigos_familia` (regra do BI: Fiscalização = 676 79 00 +
  152 05 00 gerada até 31/10/2026, contando também "NÃO EXEC. C/ VISITA"; "Confirmação de fraude" à parte, cor `#be123c`) e a
  ocorrência `Fraude - …` do app passou para **Pesquisa de vazamento** (Fiscalização = só SIGOS, igual ao BI e ao RDO). Fonte única
  **`app_vitrine_feed(p_desde)`** (mesmo gate/período): `itens` (desde o mais cedo entre "desde" e 7 dias: za, família `f`,
  serviço legível `s`, dia/hora, `quem` = equipe do SIGOS ou colaborador do app, local, lat/lon, fotos, OS), `agg` (dia × ZA ×
  família, 30 dias/mês), `nex` (OS encerradas sem execução), `quem_mes`, `carteira` (em aberto, tira o que já está nas
  Encerradas), `ind` e `cobertura`. **Deduplicação:** lançamento do app com a OS SIGOS do mesmo serviço já executada (logger:
  OS de instalação/remoção; VRP: `os_sigos`) fica **um item só** — o do app (foto, pessoa, GPS) com a OS ao lado; a OS some
  da lista do SIGOS. Deck: **O que executamos desde sexta** (KPIs total/Contagem/Betim/encerradas sem execução + barras por
  família) · **Executado no mês** · **Por dia** (30 dias) · **Onde executamos** (2 mapas, cor = família, aro branco = com
  foto) · **Situação agora** (em aberto/vencidos, loggers em campo, frota, manutenções, pendências VRP, solicitações/ocorrências
  sem OS, km de rede pesquisados) · **Em aberto** · **Quem mais executou** · por dia: mapa + famílias + linha do tempo de
  todos os serviços, RDO do dia e até 6 fotos espalhadas pelo dia — só dias desde "desde" (sem nada no período, os últimos 7 dias). Saíram o slide "No mês até agora" do app (coberto pelas famílias) e "Usuários
  ativos". `app_vitrine_dados`/`app_vitrine_sigos` seguem no banco só para app em cache (≤ v345) — podem ser dropadas depois.
- **Só acumulados + mapas corrigidos (2026-11-10, sw v347, só front):** pedido do usuário — nada por dia. Deck agora =
  **desde sexta** · **no mês** · **Onde executamos** · **Situação agora** · **Em aberto** · **Quem mais executou** · **Fotos —
  últimos serviços executados** (1 slide, mosaico 4×2 com a 1ª foto dos 8 serviços mais recentes que têm foto: família, serviço,
  dia/hora, Contagem/Betim, quem). Saíram o gráfico de 30 dias, os slides por dia (mapa + linha do tempo), o RDO do dia e as
  fotos uma a uma (tDias/tRdoSlide/tAjustaTl removidas; a TV não chama mais pp_vitrine_rdo, que fica no banco p/ cache
  ≤ v346). **Mapas:** o Leaflet não se reajustava quando a caixa mudava de tamanho (tela cheia na TV/troca de resolução) — fundo
  cobria só o tamanho antigo e os pontos ficavam num canto; agora ResizeObserver + tAjusta (invalidateSize + reenquadra)
  a cada mudança e a cada exibição do slide.
- *(histórico)* **SIGOS na Vitrine (2026-11-09, sw v343, `docs/migracao_rdo_vitrine_sigos.sql`):** slides próprios do SIGOS
  (`app_vitrine_sigos`) ao lado dos do AcquaHub (`app_vitrine_dados`) — substituídos pela versão unificada acima.
- **RDO na Vitrine (2026-11-09, sw v342, `docs/migracao_rdo_ajustes.sql`):** a TV busca também `app_vitrine_rdo(desde)` (mesmo
  gate e mesmo período padrão) = `public.rdo_periodo` → linhas do RDO **já revisadas** (dia fechado =
  snapshot; senão rascunho com a revisão aplicada; ocultas fora). Depois do slide "mapa + linha do tempo" de cada dia entra
  o slide **"RDO · dia"** com Contagem e Betim lado a lado (`vtRdoSlide`, até 11 linhas por ZA + "+N"; sem marcar a origem da
  linha); dia só com RDO ganha só o slide do RDO. Se a RPC falhar, a Vitrine segue sem esses slides.

## 18. Segurança do Trabalho (APR · PT · PET) + QSMS — `// SEGURANÇA DO TRABALHO` · telas `seg` / `seg_form` / `qsms` (hub) / `qsms_ind` / `qsms_form` / `qsms_epi_painel` / `qsms_cesta` / `qsms_epi_col` / `qsms_acesso` (2026-10-28)

Substitui os formulários de papel **APR** (modelo COPASA PRT-CSMG-2023_003), **PT de trabalho em altura**
(FOR_PG_22 rev 00, do consórcio — o mesmo modelo serve as duas ZAs, o PDF troca o nome do consórcio) e **PET de
espaço confinado** (COPASA FOR-PES_131-CSMG). **Formulário é só preenchimento**: sai *emitido* (ou *impedido*) e
pronto — **nada fica "aberto"** (sem acompanhamento, encerramento, interrupção ou tratativas; ajuste de 28/10/2026).

**Campo — `seg` (Home › 🛠️ Execução, card ⛑️, sem gate):**
- **Atividade** = cabeçalho comum: tipo de intervenção (`SEG_TIPOS`: VRP separado em instalação/substituição/
  manutenção; válvula limítrofe no lugar de DMC — `dmc`/`vrp` antigos só têm rótulo em `SEG_TIPO_LEGADO`), OS SIGOS
  (texto livre, **sem busca** — a OS ainda não está na base quando o campo preenche), serviço, GPS travado, data/hora,
  usuário. **Endereço (rua mais próxima), bairro, município e consórcio vêm da coordenada** — prévia online por
  `app_seg_local` (card `#segLocal`), valor oficial gravado pelo servidor no registro (`qsms_local`). Sem unidade
  organizacional no formulário (o servidor guarda `perfil.area` em `qsms_atividade.unidade`).
- **APR** (`segAprHtml`): sugestões por tipo (`SEG_TEMPLATE`: fases, riscos marcados "Sim", EPIs — editáveis);
  13 riscos (`SEG_RISCOS`) — risco "Sim" exige "Medida de controle aplicada"; `r2`/`r6` invertidas ("Não"
  bloqueia); EPIs; requer PT/PET; **foto obrigatória da sinalização**. **Assinaturas:** o **responsável é quem
  preenche** (`segEu()`: nome/matrícula/cargo do cadastro, travados — só assina); **executantes = só o nome,
  escolhido da lista** (`app_seg_pessoas`, datalist; nome fora da lista não passa) + assinatura. A lista acha a
  pessoa pelo nome **ou pelo e-mail** (2026-11-03, sw v323): cada opção tem o rótulo "cargo · e-mail" e o navegador
  busca no rótulo; e-mail digitado inteiro é trocado pelo nome (`segPessoaPorNome` casa nome ou e-mail).
- **PT/PET só saem de uma APR** com requer=Sim (botões "+ PT"/"+ PET" na atividade) e **reaproveitam a equipe e as
  assinaturas da APR** (`segNovo` lê a APR por `segDocCarregar` — local ou `app_seg_ver`; sem a APR no aparelho e sem
  sinal, não abre). Participante com `apr:true` vai com `assinatura_apr:true` e o servidor copia a assinatura da APR
  (`qsms_participante.assinatura_apr`).
  - **PT** (`segPtHtml`): descrição, altura, meio de acesso + sistema anti-queda, checklist de **42 itens** em 13
    blocos (`SEG_PT_BLOCOS`; blocos de outro meio de acesso viram NA e somem; p7 já vem Sim; **um "Não" impede**).
    **Participantes** (`segPtEquipe`, 2026-11-03): os executantes da APR **e o emissor** marcam **Participa / Não
    participa** (executantes já vêm "Participa", o emissor "Não participa"; ao menos 1 participante; "✓ assinatura dada
    na APR"); emissor = quem preenche (assinatura da APR); **liberador da área = escolhido da lista + assina** (única
    assinatura nova). Mínimo = 2 pessoas (emissor participando + liberador). Sem "mão de obra".
  - **PET** (`segPetHtml`): cada executante da APR recebe um papel (**Entra / Vigia / Não participa** — um vigia só,
    `segPetEquipe`); supervisor de entrada = quem preenche (assinatura da APR) e **também pode entrar** ("Você também
    entra?", 2026-11-03) — mínimo = 2 pessoas (supervisor que entra + vigia; o vigia sempre é um executante da APR e
    fica fora); 11 ações preliminares (item 1 já Sim;
    **um "Não" impede**); bloqueios; detector (identificação + **foto obrigatória**); insuflação ≥ 10 min; gases P1–P3
    vertical (+ H1/H2) com semáforo (`SEG_GAS`); leitura fora → "↻" nova leitura (a antiga vira ocorrência).
- Com bloqueio de segurança e tudo preenchido aparece **"Registrar PT/PET impedida"** (2 toques) — avisa o QSMS.
- **Validação ao vivo** (`segPendencias`); botão "Emitir X" só habilita sem pendência. **Rascunho** em IndexedDB
  `seg_local.draft`. **Offline:** fila (`segEnviar`, ids `seg-<timestamp>` mantêm APR antes de PT/PET), anexos em
  `item.anexos` (§1 Envio) → `p_anexos`, pasta `seg/`; cópia local em `seg_local.docs`. Limpeza da cópia local em
  `segListar` (só quando a lista do servidor carregou): sai o que já está no servidor há >1 dia, tudo com >5 dias e **o que
  não está mais no servidor** (apagado lá), desde que não esteja na fila e tenha >15 min — assim uma limpeza feita no
  banco some também do celular.
- **Minhas atividades = um bloco por atividade** (APR + PT/PET que saíram dela): chips de status (não clicáveis),
  selo da verificação QSMS quando houver, botões **"📄 PDF da atividade"**, "+ PT", "+ PET".
- **PDF único da atividade** (`segPdfAtividade(ids)`, overlay `#relatorio` + `REL_CSS` + `SEG_REL_CSS`): **capa**
  (`segCapaHtml`: serviço, OS, local, responsável, tabela dos formulários com situação/alertas, equipe consolidada com
  os papéis de cada pessoa em cada formulário, verificação QSMS + histórico) e depois cada formulário em página própria
  (`.segPag`) no layout do papel (`segDocHtml`). Atividade só com APR = sem capa (a verificação vai no fim). Online lê
  cada formulário por `app_seg_ver`; sem sinal usa a cópia local (avisa se faltar algum). Assinaturas reaproveitadas
  aparecem como "assinatura dada na APR".

**Gestão — `qsms` (Home › 🧰 Suporte, card 🦺, gate `ME.qsms`):** `ME.qsms` = admin **ou** engrenagem
`perfil.qsms_acesso` **ou** cargo Téc. Segurança do Trabalho / Téc. Qualidade / Coord. QSMSS
(`"16 - qsms".qsms_pode`). ⚙️ (admin, no hub) → `qsms_acesso` (`app_qsms_acesso_listar/_set`).
**Hub `qsms` em categorias (reorganizado em 2026-11-18, sw v428):** **📊 Indicadores** → `sst_bi` (BI QSMS); **🦺 EPI** →
painel, cesta e EPI por colaborador; **⛑️ SST** → `qsms_form` (**Formulários APR**), Inspeções, ASO, Treinamentos, CIPA, DDS,
Ocorrências (Inspeções/DDS/Ocorrências = a tela `sst_lanc` travada em um tipo, ver §20) e **Checklists de reaterro e pavimento**
(`sst_ck`, POP-022, sw v430 — §20.1). Antes (2026-10-28): **⛑️ APR e derivados** → `qsms_ind` (Indicadores) e
`qsms_form` (Formulários); **🦺 EPI** → `qsms_epi_painel` (Painel de EPI), `qsms_cesta` (Cesta de EPI) e `qsms_epi_col` (EPI
por colaborador), nessa ordem. Cada
tela tem cabeçalho e filtros próprios (período + consórcio com prefixos `qi`/`qf`/`qe`; `qsmsPeriodo`/`qsmsFiltros`/
`qsmsArgs`). Em APR e derivados **a unidade é a atividade** (APR + PT/PET), com **uma verificação por atividade**.
- **Indicadores** (`qsms_ind`) — **removida em 2026-11-18 (sw v428)**: virou a página **APR** do BI QSMS (`sst_bi`, §20). Era: KPIs (atividades, com PT, com PET, com PT/PET impedida,
  leituras de gás fora, com alertas) e verificação (a verificar, conformes, com ressalva, não conformes — **tocar num tile
  abre Formulários já filtrado no mesmo período/consórcio**); atividades por dia, por tipo, por responsável; riscos.
- **Formulários** (`qsms_form`, `qsmsFormInit`/`qsmsLista`/`qsmsCardHtml`; filtros guardados em `qsmsFF`, sobrevivem ao
  trocar período/consórcio): segmento **A verificar / Não conformes / Verificadas / Todas** (contagens
  respeitam os demais filtros); filtros tipo de intervenção, responsável (quem preencheu), formulários (com PT / com PET
  / só APR), "só com alerta ou impedimento", busca (OS, endereço, bairro, pessoa); **Lista / Mapa** (cor = verificação)
  / **XLSX** (1 linha por atividade). Detalhe (`qsmsDetalhe` + `app_qsms_atividade_ver`): dados, formulários com
  situação/alertas/leituras, **equipe consolidada** (papéis por formulário), **PDF da atividade** e **verificação**
  Conforme/Com ressalva/Não conforme (`app_qsms_verificar(p_atividade,…)`; obs obrigatória fora de "conforme"; histórico).
- **EPI por colaborador** (`qsms_epi_col`, `qsmsEpiColInit`): **a mesma tela do Almoxarifado** — `supVEpiPainel(root,pre)`
  desenha em `#qcView` (no Almoxarifado continua em `#supView`); `pre={uuid,nome}` pré-seleciona (vindo do painel, inclusive
  quem nunca recebeu EPI) e o "‹ Voltar" (`#qcBack`) volta ao Painel de EPI. Ficha e comprovantes iguais.
- **Cesta de EPI** (`qsms_cesta`, `qsmsCestaInit`): **a mesma tela da engrenagem ⚙️ "Cargos e cesta de EPI" do
  Almoxarifado** — `supCestaEm(root)` desenha em `#qkView` (no Almoxarifado em `#supView`; `cfgCestaRoot` escopa
  `.cfgCargos`/`#cesta-<id>`). `sup_cargos_admin` e `sup_cesta_set` passaram a aceitar `qsms_pode` além de admin
  (migração `qsms_cesta_epi_acesso`); a engrenagem do Almoxarifado segue visível só p/ admin.
- **Painel de EPI** (`qsms_epi_painel`, `qsmsEpiInit`/`qsmsEpiRender`, RPC `app_qsms_epi_painel(p_de,p_ate,p_consorcio)`;
  colaboradores = perfis ativos, consórcio pelo perfil): situação agora (ativos, com EPI em posse, nunca receberam, itens
  em posse/vencidos/vencem em 30 d), cesta do cargo (com cesta, completa, cargo sem cesta — **referência**, porque a cesta
  lista alternativas e quase ninguém a tem completa), fluxo pendente (aguardando aprovação/separação/retirada, em falta,
  trocas e devoluções pendentes), movimentação no período (entregas/trocas/devoluções + por dia), EPIs mais entregues,
  itens da cesta mais faltantes, tabela por área (vencido / vence 30 d / nunca receberam) e **lista de colaboradores**
  com chips (vencido / vence 30 d / nunca receberam / cesta faltando / todos) + busca + XLSX — tocar abre o EPI por
  colaborador. As RPCs de leitura de EPI (`sup_epi_gestao_colaboradores`, `sup_epi_gestao_colaborador`, `sup_epi_ficha`)
  passaram a aceitar também `qsms_pode` (quem tem a engrenagem do QSMS).

**Backend — schema `"16 - qsms"` (app-only, RLS deny-all, só RPC definer, nada pode ser apagado — trigger
`qsms_sem_delete`):** `qsms_atividade` (geom 31983, `endereco`/`bairro`/`municipio`/`consorcio` pela coordenada,
**`verif_status/obs/por/em`**) · `qsms_formulario` (status **`emitida|impedida`**, `respostas jsonb`, `fotos`, `alertas` +
`n_alertas`) · `qsms_participante` (papel, `pessoa_uuid`, `documento`/`funcao` do cadastro, `assinatura`,
`assinatura_apr`) · `qsms_medicao` · `qsms_evento` (trilha das verificações, por `atividade_id`). Helpers: `qsms_pode`, `qsms_uuids`, `qsms_consorcio`,
`qsms_local` (rua ≤ 80 m + bairro + município + ZA), `qsms_gas_fora`, `qsms_pode_form`. `perfil.qsms_acesso`;
`app_me` devolve `qsms`.
RPCs: `app_seg_registrar(p_id, p_dados, p_anexos)` (idempotente; cria a atividade se não existe; local pela
coordenada; matrícula/cargo do perfil; assinatura da APR quando `assinatura_apr`; **recalcula status e alertas** —
conteúdo inválido vira alerta, não erro, porque a fila descartaria em silêncio), `app_seg_local`, `app_seg_minhas`,
`app_seg_ver` (traz `verificacoes` da atividade), `app_seg_pessoas`, `app_qsms_listar` (`{atividades:[…, forms:[…]]}`),
`app_qsms_atividade_ver`, `app_qsms_verificar(p_atividade, p_status, p_obs)`, `app_qsms_acesso_listar/_set`.
**Avisos** (triggers → `sup_notificar`, tipo `qsms`): atividade não conforme → quem preencheu (`seg`, trigger em
`qsms_atividade`); PT/PET impedida → equipe QSMS menos o ator (`qsms`, trigger em `qsms_formulario`).

**Cuidados:**
- Removidos em 28/10/2026 (ajuste do usuário): tela `seg_acomp`, tratativas (tabela `qsms_tratativa` e RPCs),
  `app_seg_evento`, `app_seg_os_info`, status `liberada/encerrada/interrompida`, colunas `encerrado_*`/`encerramento`.
  Registros de teste anteriores foram convertidos (`liberada` → `emitida`). Ainda em 28/10 a verificação saiu do
  formulário para a atividade (migração `qsms_verificacao_por_atividade`: ficou o pior resultado da atividade).
- PT/PET **não existem sem APR** — a APR é a raiz da atividade; o app só oferece "+ PT/+ PET" a partir dela.
- **Uma PT e uma PET por APR** (2026-10-28): "+ PT"/"+ PET" somem quando a atividade já tem uma emitida (`jaTem` em
  `segListar`; `segNovo` confere de novo). Só uma **impedida** (trabalho não aconteceu) libera nova tentativa. Se mesmo
  assim chegar outra emitida (dois aparelhos / lista desatualizada sem sinal), `app_seg_registrar` grava com o alerta
  "Já existia PT/PET emitida nesta APR — duplicada" (não rejeita: a fila descartaria em silêncio). Reentrada em espaço
  confinado depois de a equipe sair = nova APR (a PET vale para uma entrada).
- Tipos de intervenção e sugestões estão **no código** — não há tela de configuração.
- **Lista de pessoas** (`app_seg_pessoas`): todos os perfis **ativos**, sem filtro de consórcio/área/equipe, com
  `email` desde 2026-11-03 (`docs/migracao_seg_pessoas_email.sql`). O app guarda uma cópia em `localStorage.segPessoas`
  e só a renova ao abrir a tela `seg` com sinal — colaborador cadastrado depois da última renovação não aparece em
  aparelho sem sinal. O `<datalist>` do Chrome casa cada palavra digitada por trecho, no valor (nome) e no rótulo
  (cargo · e-mail); "Ana Souza" acha "Ana da Silva de Souza".
- **Quem preenche em dois papéis** (2026-11-03): o supervisor que entra (PET) e o emissor que participa (PT) são uma
  **linha à parte** em `segD.pes` (`euDup`, `segEuDup()`; nasce `papel:'fora'`) → o servidor recebe 2 linhas da mesma
  pessoa em `qsms_participante` (supervisor + autorizado / emissor + participante — não há índice único) e a capa junta
  os papéis por pessoa. Contagens de pessoas (mínimo de 2 da PET, "Quantidade de trabalhadores") são por pessoa distinta
  (`pessoa_uuid`/nome), no app e no `app_seg_registrar` (alerta "Menos de 2 trabalhadores").
- Itens de capacitação/ASO são declarados pela equipe (sem cadastro de aptidão NR-33/NR-35).
- `perfil.funcao='qsms'` (legado de §6.3) **não** dá acesso — o acesso é `ME.qsms`. A tela `<main id="qsms">`
  reaproveita o id da tela de treinamento removida em 2026-09 (§6.3) — são coisas diferentes.
- Teste de UI sem login: servir uma cópia de `public/` com um script que simula GPS e responde às RPCs; as RPCs
  foram testadas com rollback E2E (§4 do CLAUDE.md).
- **Botão Emitir × GPS** (2026-11-19, sw v436): `segOnGps` chama `segAtualizar(true)` a cada leitura do GPS (no iPhone,
  várias por segundo). Até a v435 isso recriava o HTML de `#segBtns` toda vez, e o toque que começava num botão
  terminava em outro: **"Emitir" azul que não responde** (caso kesse.lopes, 19/11 — nenhuma chamada chegou ao
  servidor; reproduzido com GPS a 150 ms: 10/10 toques perdidos). Agora `segAtualizar` só reescreve `#segErros`/
  `#segBtns` quando o HTML muda (`el._h`) e não mexe nos botões durante o envio (`segEnviando`). **Não volte a
  recriar o botão a cada chamada.** O botão também não usa mais `disabled` com pendência: fica apagado
  (`aria-disabled`), mostra "⚠️ Falta: …" logo abaixo e, ao tocar, rola até a caixa de pendências. Erro durante a
  montagem do envio vira toast e libera o botão (antes ficava travado).
- **Registro de tentativas** (`app_seg_tentativa` → `"16 - qsms".qsms_tentativa`, `docs/migracao_seg_tentativa.sql`):
  cada toque em Emitir grava resultado `falta`/`bloqueio`/`enviando`/`erro` + pendências + precisão do GPS + versão do
  app + aparelho. A chamada vai direto, sem fila; offline ou erro, ela é ignorada. Serve para responder "fulano tentou e não conseguiu".
  Consulta pronta no fim do arquivo SQL. A tabela não tem a trava de "nada pode ser apagado" (é diagnóstico).

## 19. Avisos (pop-ups) — `// AVISOS (pop-ups)` · tela `avisos` (🚧 Em desenvolvimento, admin-only) — `docs/migracao_avisos.sql` + `docs/migracao_avisos_dinamicos.sql`

Módulo **genérico** de avisos (2026-10-28: deixou de ser feito só para o aviso do checklist da frota).
- **Acesso:** Home › 🚧 Em desenvolvimento › 📢 Avisos (`#homeAvisos`, gate `ME.is_admin` + `aviso_eh_admin()` nas RPCs, igual à
  Telemetria — **não** usa a engrenagem `dev_acesso`).
- **Formulário (`avForm`) em 6 blocos:** (1) **conteúdo** — título, texto (`**negrito**` + quebras), imagem (upload → `fotos-campo/avisos/`;
  "Remover imagem" manda `imagem:'-'`); (2) **quem vê** — `filtros` jsonb `{consorcios[], funcoes[], cargos[], pessoas[], condicoes[]}`:
  **dentro de cada filtro qualquer valor serve, entre filtros vale E**; vazio = todos os ativos; condição hoje só `tem_veiculo`; prévia ao vivo
  "👥 N pessoas recebem" (`app_aviso_publico_previa`); (3) **como aparece** — `exibicao` `sempre` | `diario` | `uma_vez` | `confirmar`
  ("Li e entendi"); (4) **botão** — texto + destino: atalhos (`AV_ATALHOS`) + **todos os cards da home** lidos do DOM (`avDestinos`, módulo
  novo entra sozinho) ou **link externo** (`botao_url`, http/https); (5) **período** de/até + ativo; (6) **lembretes por push** —
  horários livres (cada um com seu texto), dias da semana (`lembrete_dias`, ISO 1=seg…7=dom), título do push e **para quem**
  (`lembrete_pendencia`: todo o público | `nao_viu` | `nao_confirmou` (exige `confirmar`) | `nao_fez_checklist`).
- **Lista:** por aviso, período, público resumido, modo, lembretes, **👁 viram / ✅ confirmaram de N no público**; ações Pré-visualizar,
  Editar, **Duplicar** (abre cópia desativada com a mesma imagem), **📊 Quem viu** (`avRelatorio` → `app_aviso_relatorio`: abas
  Todos/Viram/Não viram/Confirmaram + Excel) e ⏸/▶ (`app_aviso_ativar`).
- **Usuário:** `avPopAbrir()` roda 1x por carregamento, logo após o `app_me`; `app_avisos_ativos()` já filtra público + modo de exibição;
  cada pop-up mostrado chama `app_aviso_marcar(id)` e o "Li e entendi" `app_aviso_marcar(id,true)`. Botão: `botao_url` abre nova aba,
  `botao_link` vai por `supGoAct` (que agora aceita **qualquer id de `SCREENS`** além dos atalhos — fallback do Almoxarifado só p/ o resto).
- **Lembretes:** job único **`aviso-lembretes`** (pg_cron `*/15 * * * *`) → `aviso_lembretes_tick()`: manda os horários que venceram nos
  últimos 30 min e ainda não estão em `app_aviso_envio` (não duplica); horário anterior à última edição (`atualizado_em`) não dispara.
  Destino = público ∩ pendência; notificação tipo `aviso` (ícone 📢), título = `lembrete_titulo` ou o título, link = `botao_link` ou
  `notificacoes`. É o **único** lembrete de checklist do app (os diários de 7h30/16h50 da Frota saíram — `docs/migracao_remove_lembretes_frota.sql`).
- **Banco:** `public.app_aviso` (+ `filtros`, `exibicao`, `botao_url`, `lembrete_horarios time[]`, `lembrete_dias`, `lembrete_titulo`,
  `lembrete_pendencia`, `atualizado_em`; `publico`/`lembrete` antigos removidos), `app_aviso_visto` (quem viu/confirmou) e `app_aviso_envio`
  (lembretes enviados) — RLS sem policy, só RPC. **`app_aviso_salvar(p_id, p_dados jsonb)`**: campo novo entra no jsonb, sem mudar
  assinatura. Internos sem grant: `aviso_no_publico`, `aviso_pendente`, `aviso_lembretes_tick`, `aviso_eh_admin`, `aviso_tem_veiculo`.
- 2026-12-27: **Avisos** não chegam mais a terceiros (`perfil.modalidade = TERCEIRO`; admin continua vendo): condição em `aviso_no_publico` (pop-up, prévia, relatório e lembretes), e eles saem também da lista "Pessoas" do formulário (`app_aviso_opcoes`). Só SQL: `docs/migracao_aviso_sem_terceiros.sql` (pendente; sem mudança no app).
- **Cuidados:** filtro de pessoas também é E com os outros (marcar Betim + uma pessoa de Contagem = ninguém); a prévia mostra isso.
  O aviso do checklist (id 1) foi migrado como "com carro vinculado + 08/10/12/14/16h seg–sex, só quem não fez o checklist".

## 20. Indicadores SST (QSMS campo + gestão + BI) — `docs/migracao_sst_indicadores.sql` (2026-11-05; banco = PR-A, campo = PR-B, gestão = PR-C; ajustes do campo em `docs/migracao_sst_campo_ajustes.sql`, sw v330)

Substitui a planilha `18. QSMS\Indicadores\Base_Indicadores_SST_PowerBI.xlsx` e passa a ser a fonte do **BI QSMS**
(`15 - Planejamento\1.0 Biblioteca\2 - Dashboards Ativos\QSMS.pbip`). Banco no PR-A, campo no PR-B, gestão no PR-C:
- **Campo — card novo "QSMS campo" (PR-B), só da equipe de segurança (TSTs).** **Não é** o card ⛑️ `seg` (APR/PT/PET),
  que continua sendo das equipes de execução. Gate `ME.qsms_campo` = `"16 - qsms".sst_campo_pode` = `qsms_pode` (gestão)
  **ou** `perfil.qsms_campo` (engrenagem nova; `app_qsms_campo_set`, admin; `app_qsms_acesso_listar` devolve `campo`).
  **Telas (PR-B, sw v328):** `sst` (Home › 🛠️ Execução › 🦺 QSMS campo; card escondido sem `ME.qsms_campo`) com os
  lançamentos + "Meus lançamentos" (desde sw v472: **lista única abaixo dos botões, sem limite de dias** — `app_sst_minhas(p_dias:36500)`
  + itens ainda na fila + os rascunhos em preenchimento, que saíram do banner do topo e viraram os 1ºs cards com Continuar/Descartar;
  desde sw v475 **vários rascunhos ao mesmo tempo** (chave `sst:<id>` no store `draft`; a chave antiga `sst` é migrada em `sstDraftsAll`),
  sem o bloqueio "Há um lançamento em andamento"; o formulário tem **🗑️ Descartar este lançamento** no fim (2 toques) e o "‹ QSMS campo"
  grava o rascunho na hora (`sstDraftFlush`);
  chips de situação **Todos · Pendentes** (em preenchimento ou aguardando envio) **· Finalizados** (já no servidor), estado `sstSit`;
  cache em `localStorage.sstMinhas`)
  e `sst_form` (um formulário por vez, estado `sstD`, rascunho no IndexedDB `seg_local` store `draft` chave `sst`, com fotos
  e assinaturas):
  - **Área / frente** (inspeção e ocorrência) = lista fixa `SST_AREAS`: HDD, VCA, Instalação/substituição de ramal,
    Instalação/substituição de hidrômetro, Fiscalização de irregularidades, Recadastramento comercial, Substituição de
    VRP/macromedidor/registro, Instalação de VRP/macromedidor/registro, Reparo de vazamento (v330).
  - **Inspeção:** data, área, local, **OS da intervenção** (opcional, `sst_inspecao.os`), **responsável pela intervenção**
    (pessoa da lista `app_seg_pessoas` + assinatura, obrigatórios → `interv_resp_uuid/_nome/_assinatura/_assinado_em`,
    anexo `sig_resp`), checklist do `app_sst_modelo_listar` (cache `localStorage.sstModelo`) agrupado, C / NC / N/A por
    item — **todos os itens respondidos um a um** (o botão "marcar os sem resposta como Conforme" saiu na v330). **NC exige
    descrição + foto + prazo**, ou "corrigida na hora" + como. O papel no indicador (TST/Supervisor/Coordenador/Gerente)
    **não é mais perguntado**: vem do cargo de quem inspeciona (`sst_cargo_ind`: gerente/coordenador/supervisor no nome do
    cargo, senão TST); app antigo que ainda manda `cargo` continua valendo.
  - **DDS:** data, duração, tema, **nº de participantes** + **foto da lista de presença** (câmera ou galeria; a lista é feita
    no papel) e foto da roda, todos obrigatórios. Sem área no formulário (grava `Geral`). `participantes_qtd` vai para o BI
    (`bi_sst_dds."Participantes"` = importado › informado › contagem de `sst_dds_presenca` do app antigo).
  - **Ocorrência:** natureza (Acidente/Quase acidente/Incidente), data, hora, área, descrição (obrigatória), causa (o campo
    local/setor saiu na v330); só no **Acidente**: tipo (lista `SST_TIPOS_OC` por mecanismo: queda de altura, queda no
    mesmo nível, atingido por objeto, batida contra, prensagem, corte, esforço excessivo, eletricidade, químico/temperatura,
    soterramento, trânsito, animal, trajeto, doença ocupacional, outro), vínculo Próprio (colaborador da lista) ou Terceiro
    (nome + empresa) e parte do corpo.
    Classificação, gravidade, CAT e dias ficam para a validação da gestão. 2 fotos opcionais.
  - **GPS travado (≤ `PRECISAO_MAX`) obrigatório na inspeção e no DDS**; opcional na ocorrência (vai se estiver travado).
  - Envio: `enviarOuEnfileirar` com ids `sst-<ts>`, `pasta:'sst'` (`fotos-campo/sst/<id>_<chave>.jpg`), `anexos` =
    `nc_<i>` (foto da NC), `foto_1/foto_2`, `foto_lista` (DDS), `sig_resp` (assinatura do responsável pela intervenção)
    → `p_anexos`. Rascunho de DDS no formato antigo (com lista) é convertido ao abrir: nº = pessoas da lista.
  - Engrenagem ⚙️ `qsms_acesso` ganhou a coluna **Campo** (`app_qsms_campo_set`); quem tem Gestão já lança em campo
    (caixa travada marcada).
- **Gestão — categoria "📊 Indicadores SST" no hub `qsms` (PR-C, sw v329, gate `ME.qsms`):** 6 telas, código `sg*`.
  - `sst_painel` — **removida em 2026-11-18 (sw v428)**, o BI QSMS cobre; a RPC `app_sst_painel` segue no banco sem uso. Era: `app_sst_painel` (mesmas views do BI): acidentes/ocorrências, inspeções, DDS, produção por responsável e
    por semana, ASO, treinamentos por tipo, CIPA. Cada número abre a lista certa (NC pendente/vencida, ocorrência a validar
    e ação aberta abrem com 1 ano para trás, porque não dependem do período).
  - `sst_bi` — **BI QSMS dentro do app** (2026-11-18, sw v425, `docs/migracao_sst_bi.sql`; código `sb*`): 7 páginas do
    Power BI QSMS (Acidentes, Próprios × terceiros, Inspeções, Saúde ocupacional, DDS, Treinamentos, CIPA) em abas,
    com os mesmos cartões (incl. a frase de contexto e "Sem dados" quando a tabela inteira está vazia), gráficos por mês
    (colunas + linha de %, SVG próprio) e por categoria (barras) e tabelas de detalhe. `app_sst_bi(de, ate,
    consorcio)` (gate `sst_gestao_check`) devolve as **linhas** das views `bi_sst_*` + `vazias` + `hoje`; o app chama sem
    período (só consórcio) e calcula as medidas no aparelho com a regra do `_Medidas` do BI (conferido número a número
    com o modelo pelo MCP do Power BI em 18/11/2026, sem filtro, com período e com Área). Filtros = os do BI: período
    (= relação com o Calendário: Data; Treinamentos pela Data de Realização; sem datas = todo o histórico), consórcio, Área
    (não filtra a CIPA, que no BI não tem relação com Área) e as segmentações de cada página (Gravidade/Tipo, Vínculo/Empresa,
    Cargo/Responsável, Cargo/Exame/Situação ASO, Tema/Responsável, Treinamento/Cargo/Situação, Tipo/Representação/Situação do
    Mandato). Saúde, membros da CIPA, situação dos treinamentos e "Dias sem acidente" não dependem do período (no BI:
    sem data ou `REMOVEFILTERS('Calendário')`). Só leitura. A segmentação "Mês de Realização" dos Treinamentos não foi
    reproduzida (o período cobre).
    **Desktop (sw v426):** a tela usa a largura toda (como RH/OS Pendentes); gráficos em 2 colunas a partir de 1040 px,
    tabelas e cartões na linha inteira, SVG do gráfico mensal na largura da coluna (re-render no resize), barras com largura máxima.
    **Visão geral removida** (2026-11-18, a pedido do usuário): a tela abre em Acidentes; a matriz por Área saiu junto.
    **Layout novo (sw v427):** páginas em abas no topo (`#sbNav`, sublinhado, fixas ao rolar logo abaixo do cabeçalho do app; no
    celular rolam na horizontal e a aba ativa fica visível); filtros num cartão `.sbfil` com rótulo em cada campo — Período (de/até +
    atalhos Tudo / Mês atual / Últimos 3 meses / Ano atual, pelo `hoje` do banco), Consórcio, Área e as segmentações da página
    (`#sbSegs`) — e **Limpar filtros** (zera tudo, inclusive segmentações; desabilitado sem filtro). Campo com valor fica em negrito;
    sem o contorno azul global de `select` (escopado em `#sst_bi .sbfil`). Cartões `.sbk` (rótulo em cima, valor grande, contexto
    embaixo), tabelas com cabeçalho fixo e linhas zebradas.
    **sw v428:** filtro de período só com as datas (saíram os atalhos); gráficos de meia largura num mosaico de 2 colunas
    (`sbMosaico` → `.sbmas`, `column-count:2`), sem buraco quando um é mais baixo; cartões no máximo 4 por linha; tabela de
    Inspeções com **📄 Abrir** (relatório da inspeção na tela Inspeções). **Página APR nova** (os antigos Indicadores da APR):
    `app_qsms_listar` com o histórico inteiro do consórcio, período e segmentações (tipo de intervenção, responsável, verificação)
    no aparelho; Área não se aplica (o campo fica desabilitado); KPIs de atividades/PT/PET/impedida/gás/alertas e verificação,
    atividades por mês pela situação da verificação, por tipo, por responsável, riscos das APRs e a lista de atividades.
    **sw v429:** o mosaico virou 2 colunas de verdade (`sbMosaico` mede cada caixa e põe na coluna mais baixa; a última de cada
    coluna estica, então as duas terminam na mesma linha). Gráficos de tempo com **eixo Mês | Dia** no título (`sbTempoCtl`,
    estado por página em `sbi.tg`) e **drill-down**: clicar num mês abre os dias daquele mês (dias seguidos, fim de semana
    sombreado; "‹ mês" volta). No modo Dia sem mês aberto, vai do 1º ao último dia com dado no filtro.
  - `sst_lanc` — **desde sw v428 são 3 botões/telas no hub (Inspeções, DDS, Ocorrências)**: `sgLancAbrir(tipo, id?, volta?)` abre
    a tela travada num tipo (título/subtítulo de `SG_TELA`, sem abas, carrega só aquele tipo); em Inspeções há o botão
    **✅ Checklist da inspeção** (`sst_modelo`, que volta para Inspeções). O BI abre direto o relatório de uma inspeção
    (`sgLancAbrir('inspecao', id, 'sst_bi')`, "Voltar ao BI QSMS"). Antes: abas Inspeções / DDS / Ocorrências (`app_sst_listar`), filtros (NC, NC pendente/vencida, a validar,
    acidentes, ação aberta, alerta), busca, XLSX. Detalhe por `app_sst_ver`: inspeção com OS + responsável pela
    intervenção e assinatura, e **tratativa de NC** (`app_sst_nc_tratar`, obs obrigatória + foto opcional em `fotos-campo/sst/trat_<item>_<ts>.jpg`, e reabrir); DDS com
    presença e assinaturas; ocorrência com **validação** (`app_sst_ocorrencia_validar`; acidente exige classificação e
    gravidade) e **ações corretivas** (`app_sst_acao_salvar`: nova, editar, concluir, anular). Anular qualquer registro
    com motivo (`app_sst_anular`).
  - `sst_aso` — situação atual (exame mais recente por pessoa), sem ASO, histórico; lançar/corrigir exame
    (`app_sst_aso_salvar`, vencimento vazio = +12 meses), anular, XLSX.
  - `sst_trein` — **matriz** pessoa × tipo (`app_sst_trein_matriz`; célula colorida pela situação, toque = registrar
    realização ou anular o registro atual), **lançar turma** (vários colaboradores, mesmo treinamento/data), **tipos**
    (`app_sst_trein_tipo_salvar`) e **sem vínculo** (registro da planilha sem pessoa → vincular ou anular). Editar = novo
    registro (vale o mais recente), não sobrescreve o anterior. XLSX.
  - `sst_cipa` — membros e reuniões (`app_sst_cipa_*`), editar/anular; total de membros sugerido = titulares ativos.
  - `sst_modelo` — checklist da inspeção (`app_sst_modelo_salvar`): grupo, item, ordem, ativo. Sem botão no hub desde sw v428: abre pelo botão dentro de Inspeções.

**Tabelas (schema `"16 - qsms"`, RLS deny-all, só RPC definer, `qsms_sem_delete` em todas, update → `sst_evento`):**
`sst_inspecao` (+ `sst_inspecao_item`: C/NC/NA, foto, prazo, `trat_status` pendente/tratada; checklist-modelo em
`sst_inspecao_modelo`, 10 itens genéricos de partida) · `sst_dds` (+ `sst_dds_presenca`, 1 linha por pessoa;
`efetivo` = foto do efetivo no dia por `sst_efetivo(consórcio, área, data)` — área que existe em `perfil.area` conta só ela,
senão o consórcio inteiro) · `sst_ocorrencia` (natureza Acidente/Quase acidente/Incidente; classificação, gravidade, dias,
CAT validados pela gestão, `status` registrada→validada) + `sst_acao` · `sst_aso` · `sst_treinamento_tipo` (4 da planilha:
DD 24m, NR-35 24m, NR-33 trabalhador 12m, NR-33 supervisor 12m) + `sst_treinamento` (1 registro por realização; data nula =
exigido sem data) · `sst_cipa_membro` · `sst_cipa_reuniao`. Todas têm `origem` app|planilha + `origem_ref` (carga idempotente
da planilha) e **anulação** (`anulado_em/por/motivo`) no lugar de apagar.

**RPCs de campo** (gate `sst_campo_pode`, idempotentes por `p_id`, `p_anexos` = {chave: caminho no Storage}, conteúdo
inválido vira **alerta**, não erro): `app_sst_modelo_listar`, `app_sst_inspecao_registrar`, `app_sst_dds_registrar`,
`app_sst_ocorrencia_registrar`, `app_sst_minhas(p_dias)`. Local/consórcio pela coordenada (`qsms_local`).
**RPCs de gestão** (gate `qsms_pode`): `app_sst_painel(de, ate, consorcio)` (lê as views do BI — mesma regra no app e no BI),
`app_sst_listar(tipo, de, ate, consorcio)`, `app_sst_ver(tipo, id)` (autor também vê o seu), `app_sst_nc_tratar`,
`app_sst_ocorrencia_validar`, `app_sst_acao_salvar`, `app_sst_anular(tipo, id, motivo)`, `app_sst_aso_listar/_salvar`
(vencimento vazio = exame + 12 meses, exceto demissional), `app_sst_trein_tipos/_tipo_salvar/_matriz/_salvar`,
`app_sst_cipa_listar/_membro_salvar/_reuniao_salvar`, `app_sst_modelo_salvar`.

**Views do BI (`bi_sst_*`)** — mesmos nomes e tipos de coluna que as consultas M do `QSMS.SemanticModel` entregam hoje
(+ `Consórcio`), para o modelo trocar só a fonte (DirectQuery): `bi_sst_inspecoes`, `bi_sst_dds`, `bi_sst_acidentes`
(natureza = Acidente), `bi_sst_acidentes_vinculo` (1 linha por acidente, ações consolidadas), `bi_sst_saude` (ASO mais
recente de cada colaborador ativo), `bi_sst_treinamentos` (registro mais recente por colaborador ativo × tipo),
`bi_sst_cipa_membros`, `bi_sst_cipa_reunioes`, `bi_sst_area`, `bi_sst_info`. Situações calculadas com `sst_hoje()` (data de
hoje em BRT); anulados ficam de fora. Leitura pelo **login genérico dos BIs `bi_leitura`** (`docs/migracao_bi_leitura.sql`, 2026-11-05: read-only, timeout 60 s,
**criado sem senha** — o dono do projeto define com `alter role bi_leitura password '…'` no SQL Editor do Supabase; pelo pooler o
usuário é `bi_leitura.lwttadkctfznidzvmury`). As permissões ficam em **grupos por área sem login**: `bi_qsms_leitura` = só
`SELECT` nas 10 views `bi_sst_*` (era login até 2026-11-05). **BI novo:** criar `bi_<area>_leitura` (nologin) com `SELECT` só
nas views curadas dele e `grant bi_<area>_leitura to bi_leitura` — nunca dar `SELECT` em tabela crua nem em `perfil`.

**Área (2026-12-11):** as views `bi_sst_*` entregam a área em MAIÚSCULAS e sem espaços nas pontas
(`docs/migracao_sst_area_grafia.sql`, já aplicada). Se `migracao_sst_indicadores.sql` for reaplicada, rodar de novo.

**Fonte do BI publicado = API HTTPS (2026-11-05, `docs/migracao_bi_api.sql`).** O serviço do Power BI recusa o certificado do
Postgres do Supabase (CA própria) — DirectQuery/5432 exigiria gateway. O `QSMS.pbip` passou a ler em **Import** pela API:
`GET {SbUrl}rest/v1/rpc/bi_dados?p_view=bi_sst_x&apikey={anon}&p_chave={chave}` (M: `Json.Document(Web.Contents(SbUrl,
[RelativePath, Query, ApiKeyName="p_chave"]))` + `Table.FromRecords(…, colunas, MissingField.UseNull)` + tipos). `bi_dados` é
definer, executável só por `anon`, e só devolve views de um schema + prefixo ligados à chave (`public.bi_api_chave`, só hash
sha256, RLS sem policy). A chave fica na credencial **"Chave da API Web"** do Desktop/serviço, nunca no M. Criar/girar (SQL
Editor, mostra uma vez): `select public.bi_chave_criar('qsms', '16 - qsms', 'bi_sst_');`; revogar: `ativo = false`. BI novo =
outra chave com o schema/prefixo dele. O login `bi_leitura` continua valendo para quem lê pelo Postgres (Desktop, gateway).
- GET do PostgREST roda em transação **read-only** → `bi_dados` é `stable` e não grava nada (sem "último uso").
- Lançamento no app aparece no BI publicado só na próxima **atualização agendada** (Import; até 8×/dia no Pro).

**Cuidados:**
- **Aplicado em 05/11/2026** (migrações `sst_indicadores` + `sst_searchpath`, esta fixa `search_path` de `sst_hoje`/`sst_consorcio_nome`
  — `docs/migracao_sst_searchpath.sql`). Base começa vazia; a carga da planilha vem depois.
- `postgres` no Supabase não pode `SET ROLE` para o papel do BI — o smoke test (`qa/smoke_test_sst.sql`) confere os
  privilégios com `has_table_privilege`.
- Os nomes das colunas das views são o contrato com o BI: renomear uma coluna quebra o relatório.
- O `Área` mistura áreas do cadastro (`perfil.area`, em ASO/treinamentos) e as escolhidas no campo (inspeção/DDS/ocorrência) —
  o app de campo deve oferecer a lista de `perfil.area` + "Geral" para não espalhar grafias.

### 20.1 Checklists do POP-022 — reaterro e recomposição de pavimento (2026-11-18, sw v430) — `docs/migracao_sst_checklist_pop022.sql`

Os dois checklists do **POP-022 Rev. 03** (fonte: `checklists_reaterro_recomposicao_POP022.pdf`) saíram do papel:
**01 · Reaterro** (4 grupos, 23 itens) e **02 · Recomposição de pavimento** (3 grupos, 25 itens). Preenchidos pela equipe de
segurança no QSMS campo, vistos na gestão do QSMS e acompanhados numa página nova do BI QSMS.
- **Campo (`sst`/`sst_form`, gate `ME.qsms_campo`):** 2 botões novos no hub — 🧱 **Checklist de reaterro** (`SST_TIPO.rea`) e
  🛣️ **Checklist de recomposição** (`SST_TIPO.rec`), mesmo formulário `sst_form` (rascunho, fila offline, pasta `sst/`).
  Itens na constante `SST_CK` (código `1.1`…, grupo, texto; `pav` = item que só vale para um tipo de pavimento).
  Blocos: **Identificação** (data, **Nº da OS***, **tipo de intervenção*** Implantação/Manutenção/Reparo/Ligação/HDD/Outra,
  **equipe/contratada***, endereço/local opcional, **tipo de pavimento*** na recomposição; fiscal = quem preenche) ·
  **Checklist** (C / NC / N/A em todos; **NC exige observação/evidência**, foto opcional `nc_<i>`; escolher o tipo de
  pavimento põe **N/A automático** nos itens dos outros tipos — `sstCkPav`, `it.auto`) · **Resultado** (Conforme / Não conforme /
  Pendente; com item NC não pode ser "Conforme"; resultado ≠ conforme exige observação/ação corretiva) · **Fotos** antes/depois
  (opcionais, `foto_antes`/`foto_depois`) · **Assinaturas** do **encarregado** (nome da lista ou digitado, p/ terceiro) e da
  **fiscalização** (quem preenche). **GPS travado** obrigatório. "Meus lançamentos" mostra os checklists (`app_sst_minhas.checklists`).
- **Gestão (`sst_ck`, hub QSMS › ⛑️ SST › Checklists de reaterro e pavimento, gate `ME.qsms`):** período + consórcio, KPIs
  (total, por checklist, % itens conformes, itens NC, resultado não conforme, pendentes), filtro por checklist/resultado
  (incl. "com item NC" e "com alerta"), busca, **XLSX**; detalhe (`app_sst_ck_ver`) com cabeçalho, itens por grupo (NC com
  observação e foto), fotos, as 2 assinaturas e **anular** (`app_sst_anular` tipo `checklist`). `ckAbrir(id, volta)` abre direto
  um checklist (usado pelo BI, com "Voltar ao BI QSMS").
- **BI QSMS (`sst_bi`, página "Reaterro e pavimento", `SB_PAG.ck`):** KPIs (checklists, **% conformidade dos itens** =
  C ÷ (C + NC), N/A fora; itens NC; resultado não conforme/pendentes), checklists por mês/dia empilhados por resultado + linha
  de % (drill-down igual às outras páginas), itens com mais NC, por equipe, resultado por tipo de intervenção, NCs por etapa,
  recomposição por tipo de pavimento e tabela com **📄 Abrir**. Segmentações: Checklist, Equipe, Fiscal. **Área desabilitada**
  (checklist não tem área). Os itens seguem os checklists filtrados (pelo `Checklist ID`).

**Banco:** `"16 - qsms".sst_checklist` (cabeçalho: `tipo` reaterro|recomposicao, OS, tipo de intervenção, equipe, local,
tipo de pavimento, `resultado` conforme|nao_conforme|pendente, observações, encarregado + assinatura, assinatura do fiscal,
GPS/geom 31983 + endereço/bairro/município/consórcio por `qsms_local`, fotos, alertas, anulado_*) e `sst_checklist_item`
(ordem, código, grupo, **texto do item gravado junto** — mudar `SST_CK` não altera o que já foi respondido —, C/NC/NA, obs,
foto). RLS deny-all, `qsms_sem_delete` nas duas, `sst_trg_audit` no cabeçalho. RPCs: `app_sst_ck_registrar` (campo,
idempotente pelo id; inválido vira **alerta**: sem OS/GPS/resultado/assinatura, NC sem observação, "conforme" com NC),
`app_sst_ck_listar` (gestão), `app_sst_ck_ver` (gestão ou autor); `app_sst_anular`, `app_sst_minhas` e `app_sst_bi`
redefinidas (+ `checklists`, `checklist_itens`, `vazias.checklists`). Views **`bi_sst_checklist`** e
**`bi_sst_checklist_item`** (grant `bi_qsms_leitura`) — o Power BI QSMS ainda não tem essas tabelas; dá pra incluir depois
pela mesma API. **Aplicado em 18/11/2026** (migração `sst_checklist_pop022`, E2E com rollback ok).

**Preenchimento Manual (26/11/2026, sw v471) — `docs/migracao_sst_ck_preenchimento_manual.sql`:** só no checklist de
**recomposição**. Marcado: o GPS deixa de ser exigido **e não é gravado** (coordenada de quem preenche fora do local
enganaria) e o **Endereço** passa a ser obrigatório (coluna `endereco`; sem o alerta "Sem GPS"; coluna nova
`preenchimento_manual`). Sem coordenada, o consórcio vem do cadastro de quem preenche (`qsms_consorcio`); bairro e
município ficam vazios. Desmarcado, e no reaterro, nada muda. A gestão mostra "✍️ manual" na lista, no detalhe e no XLSX.
**Migração aplicada em produção (26/11/2026)**; é compatível com o app anterior, que não envia o campo e segue como antes.

**Preenchimento Manual no reaterro também (26/11/2026, sw v475) — `docs/migracao_sst_ck_manual_reaterro.sql`:**
a caixa passa a valer nos **dois** checklists, com a mesma regra acima (onde se lê "só no checklist de recomposição"
ou "no reaterro nada muda", vale esta nota). **A migração precisa ser aplicada**: sem ela, o reaterro manual sai com o
alerta "Sem GPS" e o endereço fica em `local`.

**Assinatura do encarregado opcional (26/11/2026, mesma migração):** nos dois checklists o **nome** do encarregado continua
obrigatório, a assinatura não, e o servidor deixa de gravar o alerta "Encarregado sem assinatura". A da fiscalização
continua obrigatória.

---

**Vários lançamentos em preenchimento (sw v475):** acabou o bloqueio "continue ou descarte". Cada lançamento do QSMS campo tem o próprio rascunho no aparelho (`seg_local/draft`, chave `sst:<id>`, timer de gravação por lançamento; o rascunho único antigo `sst` é migrado em `sstDraftsAll`), que aparece como card **Pendente** em *Meus lançamentos* com **Continuar/Descartar**; o formulário tem **🗑️ Descartar este lançamento** no fim (2 toques).

**PDF dos checklists (sw v475):** `sstCkPdf` (overlay `#relatorio` → Imprimir / Salvar PDF). Abre sozinho depois do envio (usa os dados do aparelho, vale sem sinal), e também pelo botão **📄 PDF** em *Meus lançamentos* e no detalhe da gestão (via `app_sst_ck_ver`, precisa de conexão). Sem mudança no banco.

**Checklist Segurança + foto nos itens conformes (sw v476):** no QSMS campo o botão "Nova inspeção" virou **Checklist Segurança** (`SST_TIPO.insp.t`; na gestão continua "Inspeções"). Nos 3 checklists (segurança, reaterro e recomposição) todo item marcado **Conforme** pede **foto obrigatória** (`sstFotoConf`, mesma chave `nc_<i>` do item; `sstPend` bloqueia com "Foto em N itens conformes"). A foto vai em `foto` do item (o banco já aceitava foto em qualquer resultado — sem migração) e aparece no PDF ("Conforme 1.1"), no detalhe do checklist e da inspeção na gestão. A foto da NC também é obrigatória nos 3 (antes era opcional no reaterro/recomposição). O servidor não recusa sem foto — a trava é no app.

**"Está na frente de serviço?" (sw v477):** no Checklist Segurança, DDS, reaterro e recomposição, a 1ª coisa do formulário é a pergunta (o resto só aparece depois de responder; `sstD.na_frente`). **Sim** = coordenada do GPS travado (≤ `PRECISAO_MAX`), como antes. **Não** = mapa (`sstMapaInit`, Leaflet + `mapAddCamadaBase`) para tocar/arrastar o ponto (`sstD.ponto`), obrigatório. O ponto do mapa vai em `lat`/`lon` com **`precisao` nula** — é a convenção que distingue "marcado no mapa" de GPS (o app sempre manda a precisão no GPS); endereço/bairro/município/consórcio continuam saindo da coordenada no servidor (`qsms_local`). Sem migração. A gestão e o PDF mostram "marcado no mapa (fora da frente de serviço)". **Substitui o "Preenchimento Manual"** dos checklists (#448/#449): a caixa saiu e o app manda `preenchimento_manual=false`; registros antigos manuais seguem aparecendo como "Manual (sem localização)". Ocorrência não muda (GPS opcional, sem a pergunta).

**Nº da OS opcional nos checklists de reaterro e recomposição (sw v478) — `docs/migracao_sst_ck_os_opcional.sql` (APLICADO 26/11/2026):** o campo continua no formulário, sem `*`, e `sstPend` não cobra mais; `app_sst_ck_registrar` deixou de gerar o alerta "Sem OS". Na lista, checklist sem OS aparece como "Sem OS". (No Checklist Segurança a OS já era opcional.)

## 21. Carga SIGOS (relatórios de OS da COPASA) — schema `"17 - sigos"` · `docs/migracao_sigos_carga.sql` · Edge Function `sigos-ingest` (2026-11-06)

**Aplicado em 06/11/2026** (migrações `sigos_carga` + `sigos_searchpath`; Edge Function `sigos-ingest` v1 publicada,
verify_jwt=true). Ponto único de entrada dos relatórios de OS exportados à mão do **SIGOS** da COPASA, para servir de base a outras telas,
BI e cruzamentos (ligações, pavimento, pesquisa, fraude). Desde **11/11/2026 (sw v368, `docs/migracao_sigos_carga_2campos.sql`)**
são **2 campos de envio** (um por tipo), cada um aceitando **vários arquivos de uma vez** — a ZA sai de **cada linha** do arquivo.
São 6 relatórios hoje (Contagem, Betim e mobilização social × 2 tipos):

| Campo | Arquivo | ZA de cada linha |
|---|---|---|
| **Relação de Serviços** (OS não executadas, sem limite de dias; 21 colunas, "Abertura OS") | `relacao/geral/…` | coluna **Unidade** (GRCN, ELBE, GNDSEQCT, GNDSEQBE) |
| **Encerradas** (executadas, janela de 30 dias; 40 colunas, "Data de Execução") | `encerradas/geral/…` | **Escritório Local** se estiver no de-para, senão **Gerência** |

*Mobilização social* (código 732 79 00) vem da **GNDS** (Gerência de Desenvolvimento Social), que atende as duas ZAs: quem separa é o
escritório — **GNDSEQCT = ZA1004/Contagem**, **GNDSEQBE = ZA0200/Betim**. Até 11/11 eram 4 campos fixos (tipo × ZA) e a Relação
apagava a carteira da ZA inteira — uma Relação da GNDS no campo da ZA1004 teria apagado a carteira da GRCN.

**Regras (decididas pelo usuário):**
- **Relação = substituição por unidade**: o arquivo novo apaga só a carteira **das unidades que vêm nele** (`os_aberta where
  unidade = any(unidades do arquivo)`) e grava o novo — a GNDS nunca apaga a GRCN e vice-versa. Uma Relação mais antiga que a última
  carregada para alguma dessas unidades é recusada (não regride a carteira). **Unidade que zerar a carteira não aparece no arquivo**
  e a carteira antiga fica — a tela mostra "carteira de" por unidade para isso ficar visível.
- **Encerradas = acumulativa**: `insert … on conflict (numero) do nothing` — só entra OS nova; nada é apagado. Como o SIGOS
  limita a 30 dias, os envios se sobrepõem e o resumo mostra inseridas × já existentes.
- **Conferência**: o tipo vem do cabeçalho (arquivo no campo do outro tipo → recusado) e a ZA de cada linha pelo de-para editável
  `"17 - sigos".gerencia_za` (a chave pode ser gerência, unidade ou escritório: GRCN→ZA1004, GRMS/ELBE→ZA0200,
  GNDSEQCT→ZA1004, GNDSEQBE→ZA0200). Linha sem ZA → arquivo inteiro recusado ("sem ZA cadastrada: GNDS / GNDSEQXX"), banco
  intacto; resolve-se incluindo a chave no de-para e reprocessando. **Exceção (2026-11-11, `docs/migracao_sigos_ignorar_escritorios.sql`):**
  a exportação da GNDS vem com **todos os escritórios dela** (GNDSEQBH, GNDSEQRN, GNDSEQSZ…); linha sem ZA cuja unidade/escritório/
  gerência casa com um padrão de `"17 - sigos".unidade_ignorar` (hoje `GNDS%`) é **descartada** — não entra nem substitui carteira —,
  contada em `arquivo.ignoradas` e citada no aviso ("N OS de fora das ZAs ignoradas (…)"). Arquivo só com linhas ignoradas → recusado
  ("Nenhuma OS das ZAs no arquivo"). Qualquer outra unidade sem ZA continua recusando o arquivo inteiro. App ≤ v367 (4 campos, `slot_za` preenchido) segue
  funcionando: nesse caso ainda confere "arquivo da ZA do campo".
- Mesmo arquivo de novo (sha256) não é recusado — só gera **aviso** "idêntico ao já enviado em …" (reprocessar é inofensivo).

**Fluxo:** app sobe cada `.csv` (um de cada vez, na ordem) em `sigos-relatorios/<tipo>/geral/<AAAA-MM-DD>/<uuid>_<nome>` →
`app_sigos_registrar` com `p_slot_za = null` (linha `pendente` em `arquivo`) → `functions.invoke('sigos-ingest', {arquivo_id})`. A função roda **com o JWT do usuário** (sem
service role): baixa do bucket, decodifica (o SIGOS exporta **UTF-16 LE sem BOM**; cai para UTF-8/Windows-1252), lê o CSV
(`;`, aspas RFC 4180 — as coordenadas vêm como `"=""-19.93"""`) e chama `sigos_processar(arquivo, cabeçalho, linhas, sha256,
tamanho)`. **Toda a regra está no SQL**; a função é só leitor. Falha de leitura → `app_sigos_falha` grava o erro e o campo
oferece "Reprocessar" no histórico (chama a função de novo com o mesmo `arquivo_id`, sem novo upload). Não há rotina agendada: envio só pelo app.

**Banco (`"17 - sigos"`, app-only, RLS sem policy):**
- `arquivo` — log de cargas (nunca apaga): campo (`slot_tipo`; `slot_za` só nas cargas do app antigo, null desde v368), path, nome, sha256, tipo/ZA(s) detectados (`za_detectada` pode ser "ZA0200, ZA1004"), unidades (`gerencias`), período
  (das Encerradas, lido do nome `EncerradasAAAAMMDDaAAAAMMDD…`), linhas/ignoradas/inseridas/já existentes/removidas, status
  `pendente|ok|erro`, erro, aviso, quem/quando.
- `vw_carga_cobertura` — até quando cada ZA tem Relação/Encerradas (usada pelo Consolidador, RDO, Vitrine e Vínculo para o aviso
  "⏳ SIGOS ainda não chegou"). Arquivo com `slot_za` **null** (carga em 2 campos, v368+) conta para **as duas ZAs**; antes
  de 16/11/2026 só contava o arquivo com `slot_za` e a cobertura travou em 11/11 (`docs/migracao_sigos_cobertura_slot_nulo.sql`).
- `os_aberta` (PK `numero`) — carteira atual = última Relação de cada **unidade** (`unidade`; `consorcio` vem da linha). `equipe` e `responsavel` saem de "Equipe e Responsável".
- `os_encerrada` (PK `numero`) — histórico acumulado; `geom_imovel`/`geom_foto` (Point 31983, de lat/lon WGS84; 0,0 → null).
- Views `vw_os_aberta` (+ `idade_dias`, `vencida`, `carteira_de`), `vw_os_encerrada` (+ `no_prazo`, `dist_foto_m`,
  `foto_sem_gps`, `foto_longe` > 200 m), `vw_os_ligacao` (abertas + encerradas ligadas a `"3 - comercial".ligacoes` pela matrícula).
- BI: grupo `bi_sigos_leitura` (as 3 views + `bi_producao_os`) concedido a `bi_leitura`. **Sem acesso GIS** (schema app-only; se for ao QGIS,
  criar view curada na vitrine). O **Dashboard Producao** lê as Encerradas daqui pela API (§21.5).
- RPCs (definer, `authenticated`): `app_sigos_registrar(tipo, za|null, path, nome, tamanho)`, `app_sigos_arquivo_info(id)`,
  `app_sigos_falha(id, erro)`, `sigos_processar(…)`, **`app_sigos_painel()`** (tela v368: carteira por unidade + "carteira de",
  encerradas por gerência × ZA, de-para), `app_sigos_cargas_listar(limite)` (`za` = ZA detectada, + `unidades`).
  `app_sigos_slots()` (4 campos) ficou só para o app ≤ v367 — pode sair depois que ninguém mais estiver nele.
- **Acesso:** helper único `public.sigos_pode_carregar(uid)` usado nas RPCs e nas policies do bucket. **Por ora = qualquer
  usuário logado e ativo** (o usuário vai definir a regra); para restringir, trocar só essa função.
- Bucket **`sigos-relatorios`** privado (20 MB): insert/select para `sigos_pode_carregar`, só nas pastas `<tipo>/ZA1004|ZA0200|geral`; sem update/delete
  (o arquivo bruto fica como prova de cada carga).

**Cuidados:**
- **LGPD**: "Responsável" das Encerradas vem `CPF - NOME` → `sem_cpf()` grava só o nome. **Não são gravados**: Identificador do
  Cliente (11 dígitos, pode ser CPF), Telefone Solicitante (`0 - 0`) e Placa (`SEMPLACA`).
- Os cabeçalhos são casados por chave normalizada (`norm_cab`: minúsculo, sem acento, `_`). Se o SIGOS renomear uma coluna,
  o campo vem vazio sem erro — conferir o resumo da primeira carga depois de qualquer mudança no SIGOS.
- `sigos_processar` nunca levanta erro de validação: grava `status='erro'` + mensagem e devolve `{ok:false}`; erro inesperado
  na gravação desfaz só os dados (subbloco) e também vira `erro` no log.
- Carga concorrente do mesmo tipo é serializada por `pg_advisory_xact_lock` (`sigos:<tipo>`); a tela também manda os arquivos um a um.
- **pg_safeupdate**: nas chamadas do app (PostgREST) todo `UPDATE`/`DELETE` precisa de `WHERE` — senão dá
  "UPDATE requires a WHERE clause". Testes pela Management API/MCP **não** pegam isso (a extensão não carrega lá).
  Corrigido em 06/11/2026 (migração `sigos_processar_safeupdate`: `where true` no update da tabela temporária).

### 21.1 Tela "OS Pendentes" (ex-"OS não executadas", `sigos_abertas`) · `docs/migracao_sigos_abertas.sql` (2026-11-06, sw v333; geocodificação pelo navegador na v334)

Auxiliar de Programação › **📋 Gestão Geral** (1ª categoria do hub, 2026-11-12, sw v372) › **🗺️ OS Pendentes** (antes "OS não executadas", em 📥 Relatórios SIGOS). Mesmo acesso do Auxiliar: `aux_acesso` ou admin,
com o gate do banco em `public.sigos_pode_ver`. Serve para o time de programação olhar a carteira aberta (a última Relação de
Serviços de cada ZA) no mapa e montar a programação.

- **Uma RPC só**, `app_sigos_abertas()`, traz a carteira inteira (≈3,3 mil OS, ~2 MB, < 1 s). Filtros, polígono, tabela e
  CSV rodam no app.
- **Classificação pelo código (2026-11-10, sw v348, `docs/migracao_sigos_codigos.sql`):** a "classificação" do SIGOS
  (COMERCIAL/PERDAS/MANUTENCAO…) **não é mais usada** (decisão do usuário: não serve de nada; o campo `cls` segue na RPC só
  p/ app em cache). Cada OS recebe, pelo código do serviço, **gestor** (Werneck / Igor / Yasmin), **agrupamento** (= família
  da Vitrine/RDO), **categoria** (escopo mínimo c/ RMA · sem remuneração própria · suporte · não usar) e **fluxo** A/B —
  tabela `"17 - sigos".codigo_servico` (RLS sem policy, só via RPC), transcrita do PDF *Gestão de Ordens de Serviço* v3.6
  (116 linhas: escopo mínimo, suporte, "não usar", 20 subcódigos de piso 248/258 79 01…10, DMC e controlador sem código).
  **117 80 00** (HD embaçado cap Y, fora do PDF) = Yasmin, escopo c/ RMA (decisão de 10/11). `public.sigos_cod_info(cod)`
  busca o código exato e, sem achar, o código-mãe (xx xx **00**) — ex.: 505 79 05 cai em 505 79 00. Código novo que não
  estiver na tabela vira **"Sem cadastro"** (aba "Fora do PDF" no pop-up) até ser inserido. Suporte aparece sempre; a
  distinção é só no filtro de categoria.
- **Códigos compartilhados (pavimento 504/505/507, manobras 541/542):** não têm setor fixo — o gestor de cada OS sai da
  **origem**, nesta ordem: (1) **Gestão de Pavimento** — `pav_recomposicao.os_recomposicao` (base de 10 dígitos) = nº da OS →
  `servico_origem` (ramal/rede = Igor; vazamento/vrp/dmc = Werneck; fiscalização = Yasmin, `sigos_gestor_pav_origem`);
  (2) **OS de origem** do SIGOS (`cod_os_origem`, quase sempre vazia na carteira); (3) **outra OS da mesma matrícula**
  (carteira + Encerradas) de serviço que abre vala — prefixos 143/201/180/189/258/163/182/144/512/513/159/141/126 — a mais
  recente até a abertura (+1 dia); (4) senão fica **Compartilhado**. A via e a OS de referência vão no item (`gvia`/`gref`)
  e aparecem na lista, no popup do mapa e no CSV. Em 10/11/2026: 49 recomposições → 38 Igor, 10 Werneck, 1 sem origem
  (só 2 casaram pelo Gestão de Pavimento; o resto pela matrícula). Sondagem (141 79 00, "Igor · Werneck") entra no filtro
  dos dois.
- **Tela (de cima para baixo):** filtros + chips → bloco **"Resumo e gráficos"** recolhível (`<details id="oaPainel">`,
  estado lembrado em `localStorage` `oaPainel`; fechado não calcula os gráficos) → mapa → lista. No bloco: 3 cartões
  (OS em aberto · **% fora do prazo** = vencidas ÷ total · **tempo médio de abertura** = hoje − abertura, em dias) e 2 gráficos
  de barras (`oaGrafRender`): **status SIGOS e agrupamento** (categoria e gestor saíram na v353) — cada barra com quantidade e % fora do prazo;
  clique filtra (agrupamento soma vários); cada gráfico conta sem o próprio filtro. Os cartões de faixa (0–7/8–30/…) e a
  tabela agrupamento × faixa saíram (v349). Sem textos explicativos na tela; explicação só dentro do pop-up.
- **Filtros:** ZA, **gestor**, **agrupamento** (multi), **código / serviço** (multi com busca por código ou
  descrição), status SIGOS, visitas (0/1/2/3+). A busca por OS/matrícula/rua saiu (v349); o filtro de **categoria** saiu
  (v350 — RMA ou não não importa agora; o gráfico de categoria ficou só informativo, sem clique).
- **Prazo em 3 divisões (v350):** Dentro do prazo / Prestes a vencer (até 7 dias) / Vencido — chips com contagem, cor do
  mapa ("Cor: prazo") e CSV. As faixas de tempo corrido 0–7/8–30/31–90/>90 não aparecem mais (todas as OS têm limite). Chip "2+ OS na matrícula" removido (v351). **OS "já executadas" fora da tela (v352):** as que o SIGOS dá como executadas (status EXECUTADA ou encerramento realizado preenchido) ou com outra OS da mesma matrícula encerrada depois da abertura (`oaAlerta`) são descartadas no carregamento; o chip "⚠️ Já executada?" saiu. A RPC continua devolvendo todas. **Layout compacto (v354):** título + data da carteira + botão de códigos numa linha; os 6 filtros numa linha (3 colunas ≤1000px, 2 ≤560px); chips de prazo + botão **"📊 Resumo e gráficos"** (abre/fecha o bloco, estado em `localStorage` `oaPainel`) + cor do mapa numa linha só; sem título "Mapa". Corrigido o "Carteira — ZA1004: —" (o comentário da v352 tinha engolido o `oaCart=`). **Largura total (v355):** no desktop (≥860px) a tela ignora a coluna de 1040px (mesmo padrão do `recad_prog`: `#app.wrap:has(...)` + `main#sigos_abertas{max-width:none}`) e o mapa ocupa a altura da janela (`max(480px, 100vh − 230px)`). **Sem borda azul (v356):** filtros e cor do mapa sem o contorno global de `select` (fica só a borda cinza; contorno azul só no foco por teclado). **Botão do resumo no cabeçalho (v357):** "📊 Resumo e gráficos" fica ao lado de "ℹ️ Códigos e responsáveis", no mesmo formato (`btn ghost`). **Mapa cabe na janela (v358):** `oaMapaFit()` (chamado no `oaRender` e no resize da janela) dá ao mapa a altura = janela − posição dele (com o resumo fechado) − 12px, mínimo 320px — no desktop o mapa aparece inteiro sem rolar e encolhe junto com a janela; no celular (<860px) fica a altura do CSS. **Fora da ZA (v403):** o filtro de ZA virou **seleção múltipla** (caixinhas, mesmo componente `msdd` de Agrupamento/Código; `oaF.zas`, nenhuma marcada = todas) com 4 opções — "ZA1004 — Contagem" / "ZA0200 — Betim" (OS da carteira do consórcio **dentro** do limite da ZA, ou sem localização) e "Fora da ZA — Contagem" / "Fora da ZA — Betim" (OS da carteira cujo ponto cai fora do polígono da própria ZA). Cálculo no navegador (`oaForaZa`, ponto-no-polígono sobre `app_limite_za`, cache em `_limiteZaData`); valores `F:ZA1004`/`F:ZA0200` (`OA_ZAS`, `oaZaCat`). Marcar "ZA1004" + "Fora da ZA — Contagem" = carteira inteira de Contagem.
- **Pop-up "ℹ️ Códigos e responsáveis"** (botão no topo e "ℹ️ Código" em cada OS, que abre já no código): abas por gestor
  (+ Compartilhados com a regra do pavimento, Igor · Werneck, Não usar, Fora do PDF), códigos por grupo do PDF com categoria,
  fluxo, agrupamento, **prazo** e OS em aberto/vencidas; subcódigos de piso recolhidos sob o código-mãe; busca em todas as
  abas; clicar num código filtra a tela por ele. **Prazo** = dias entre abertura e limite no SIGOS (mediana das OS carregadas,
  carteira + Encerradas; menor–maior entre parênteses) — RPC `app_sigos_codigos()` (mesmo gate `sigos_pode_ver`).
- **Chips:**
  - **prazo:** vencida / vence em 7 dias / no prazo / sem prazo;
  - **⚠️ Já executada?:** status `EXECUTADA(E)` ou encerramento realizado preenchido, ou outra OS **encerrada** na mesma
    matrícula depois da abertura (`os_encerrada`);
  - **🔁 2+ OS na matrícula:** uma ida resolve várias;
  - **📍 Sem localização.**
- **Mapa:**
  - a cor do ponto é a faixa de tempo corrido, o **gestor** ou o **agrupamento** (seletor acima do mapa; a legenda acompanha);
  - borda tracejada = ponto aproximado (só a rua); borda roxa = posicionado à mão;
  - polígono ou retângulo (Leaflet.draw) seleciona a área, e lista, tabela e CSV passam a valer só para ela.
- **CSV:** `;`, BOM, decimal com vírgula (abre direto no Excel). Exporta o filtro atual ∩ polígono.

**Localização das OS.** O relatório Relação **não traz coordenada**. A ordem de prioridade é:
1. **cadastro**: ponto da matrícula em `"3 - comercial".ligacoes` (80% da carteira em 06/11/2026);
2. **manual**: o programador clica em "📍 Posicionar/Ajustar" e depois no mapa;
3. **osm**: o endereço é geocodificado no **Nominatim/OpenStreetMap** pelo **navegador** de quem está com a tela aberta
   (`oaGeoRodar`).

Detalhes:
- **Cache:** fica em `"17 - sigos".geo_endereco`, com chave = endereço normalizado (`end_chave`: tipo|rua|nº|bairro|cidade,
  sem complemento/CEP). Um endereço achado nunca é consultado de novo. "Não achou" tenta de novo após 7 dias, no máximo 3 vezes.
  O ponto manual nunca é sobrescrito.
- **Disparo:** quem dispara a geocodificação é a **própria tela**. Ao abrir, ela pega a fila em lotes de 10
  (`app_sigos_geo_pendentes`), consulta o Nominatim (1 req/s, até 2 consultas por endereço) e grava o lote
  (`app_sigos_geo_gravar`), enquanto houver fila e a tela estiver aberta. Não há cron. A faixa amarela mostra o andamento
  e qualquer erro.
- **Por que não é Edge Function:** a primeira versão (Edge Function `sigos-geocode`, v1 publicada em 06/11/2026) recebia
  recusa do Nominatim (IP compartilhado das Edge Functions do Supabase); do banco (pg_net) e do navegador funciona. A
  função publicada ficou sem uso (pode ser apagada no painel); o fonte saiu do repo.
- **Validação:** o resultado só vale se a **cidade** bater (Contagem/Betim) e o estado for MG. Entre os candidatos, prefere o que
  cita o bairro. Precisão `numero` (achou o nº) ou `rua` (ponto da rua, aproximado).
- **Privacidade:** só o **endereço** sai do banco. Não vão matrícula, nome nem nº da OS. O navegador manda o Referer do
  app (o Nominatim aceita isso como identificação de apps web).
- **Por que falta ponto:** as OS sem ponto no cadastro são quase todas de Contagem (CONF. INFRAÇÃO VIOL. TAMP.), em bairros
  fora da base de ligações/logradouros da ZA (Ressaca, Nacional, Tijuco…).

**RPCs**
- `app_sigos_abertas()`
- `app_sigos_geo_pendentes(p_limite)`
- `app_sigos_geo_gravar(p_itens jsonb)`
- `app_sigos_geo_manual(p_chave, p_lat, p_lon, p_za, p_endereco)`: lat/lon nulos removem o ponto manual.

**View** `"17 - sigos".vw_os_aberta_local`: carteira com `geom`, `geo_fonte` e `geo_precisao`, para QGIS/BI
(`bi_sigos_leitura`).

**Cuidados:**
- `end_partes`/`end_chave` são **plpgsql**. Em SQL com `SET search_path` elas não são "inlinadas" e são replanejadas a cada
  linha (~3 ms cada → 20 s na carteira toda, estourando os 8 s do PostgREST).
- Se a Relação mudar o formato do endereço, a chave muda e o cache "esquece". Conferir o `end_partes` com uma amostra.

### 21.2 Vínculo das OS com o SIGOS · `docs/migracao_sigos_vinculo.sql` (2026-11-09, sw v335)
> 2026-11-13: entrou o campo **projetos · OS da recomposição** (OS SIGOS no nó "Recomposição de pavimento" da árvore de execução — §8).

Liga **todo campo de OS do app** à base dos relatórios SIGOS e mostra a situação de cada OS: executada / encerrada sem
execução / pendente / aguardando relatório / suspeita de erro / formato inválido.

**Regra de casamento.** O número SIGOS tem 14 dígitos = `00` + **base de 10** + sufixo de 2 (01/02/03). A base é **única** na
base SIGOS (conferido em 09/11/2026: 6.657 OS, nenhuma base repetida entre abertas e encerradas). `public.sigos_os_base(text)`
tira não-dígitos e zeros à esquerda; 12 dígitos → corta o sufixo; 10 → já é a base; qualquer outro tamanho = inválido.
Assim "00127516560801" e "1275165608" (como os Projetos guardam) acham a mesma OS. Índices de expressão nas duas tabelas.

**Peças no banco:**
- `"17 - sigos".vw_os_situacao` — 1 linha por base; a encerrada vence a aberta. Encerrada `EXECUTADA` → `executada`; encerrada
  `NÃO EXEC. …` → `encerrada_sem_execucao`; aberta com `EXECUTADA(E)` + encerramento realizado → `executada`; resto → `pendente`.
- `"17 - sigos".vw_carga_cobertura` — por ZA: quando chegou a última Relação, até quando vão as Encerradas e desde quando.
- `"17 - sigos".vw_os_vinculo` — **todos os campos de OS do app** (pavimento origem + recomposição, etapa `os_sigos` dos Projetos,
  `vrp_os.os_sigos`, `ocorrencia.os_numero`, `abertura_servico.os_numero`, `pesquisa_dia_os.os_sigos`, `qsms_atividade.os_sigos`,
  `sst_inspecao.os`, `sup_movimento.os`, as 4 OS dos loggers) com a situação, `vinculo`, `divergencia` e `dias`.
  Campo novo de OS no app = acrescentar um `union all` aqui.
- **Suspeita de erro:** a Relação **substitui** a carteira e as Encerradas **acumulam**. Se depois do lançamento (+2 dias)
  chegou Relação nova da ZA **e** as Encerradas cobrem até ela (±2 dias), a OS que não aparece em nenhuma das duas não existe →
  `suspeita`. Enquanto as cargas não cobrem o lançamento → `aguardando` (absorve o atraso dos relatórios). Lançada antes do
  início das Encerradas carregadas → `fora_janela`.
- **Divergência com o app:** recomposição executada no app mas pendente/encerrada sem execução no SIGOS; SIGOS executou a OS de um
  projeto que não concluiu no AcquaHub; SIGOS executou a OS de uma VRP cuja OS interna não está concluída.

**Avanço automático (decisão do usuário 09/11/2026) — só no pavimento.** É a única etapa "foi executada?" sem evidência de campo.
Quando a OS da recomposição aparece **EXECUTADA** no SIGOS, `public.sigos_pav_auto()` marca `execucao_data` com a data do SIGOS,
`execucao_por = 'SIGOS (automático)'` e a coluna nova `execucao_fonte = 'sigos'` (manual = null). Dispara:
- depois de cada carga (trigger statement-level `pos_carga_pav` em `os_encerrada` e `os_aberta`);
- quando alguém lança a OS da recomposição de uma OS que o SIGOS já executou (trigger `pav_os_sigos`).
Nunca marca execução anterior ao registro do pavimento. VRP (checklist + fotos), Projetos (a OS só fecha no fim do pipeline),
APR, Almoxarifado e Pesquisa **só mostram** a situação — não há etapa a avançar sem evidência de campo.

**RPCs:**
- `app_sigos_os_status(p_os text[])` — qualquer usuário ativo; devolve por texto digitado `{base, sit, n, za, st, srv, ab, ex, res}`
  (`sit` = executada | encerrada_sem_execucao | pendente | nao_encontrada | invalida) + cobertura das cargas. Sem cliente,
  endereço ou responsável. Até 500 por chamada.
- `app_sigos_vinculos()` — gate `sigos_pode_ver` (aux/admin); a `vw_os_vinculo` inteira para o painel.

**No app (sem mexer na lógica de cada módulo):**
- **Selo:** `sgxS(v)` devolve `<span data-sgx="v">`; um `MutationObserver` (`sgxBoot`, ligado no login) preenche sozinho qualquer
  selo que aparecer, em lote (1 RPC a cada 250 ms) e com cache por texto. Hoje nos cards da Gestão de Pavimento (origem e
  recomposição), etapa OS dos Projetos, OS de VRP (lista e detalhe), Abertura de serviços (solicitações e ocorrências) e
  Relatório diário da pesquisa.
- **Aviso ao digitar:** os inputs listados em `SGX_INPUTS` ganham uma linha abaixo com a situação (700 ms após parar de digitar).
  Input novo de OS = acrescentar o seletor ali.
- **Painel** `sigos_vinculo` (Auxiliar › 📥 Relatórios SIGOS › 🔗 Vínculo das OS, `svInit`): chips por situação (abre em
  suspeita + inválida + encerrada sem execução), chip de divergência, filtros módulo/ZA/busca, CSV.

**Cuidados:**
- O sufixo (01/02/03) é ignorado no casamento. Se um dia a base repetir com sufixos diferentes, a `vw_os_situacao` pega a
  encerrada; revisar a regra.
- `execucao_por = 'SIGOS (automático)'` é o que o trigger `pav_exec_manual` usa para manter `execucao_fonte`; se o
  `app_pav_executar` mudar o texto gravado, revisar.
- Desmarcar à mão uma execução automática não "pega": a próxima carga marca de novo (o SIGOS é a fonte).

**Correção da OS (2026-11-09, sw v342, `docs/migracao_rdo_ajustes.sql`):** cada linha do painel que não está executada tem
**✏️ Corrigir OS** → número novo (com o selo do SIGOS ao digitar, `.svcorinp` em `SGX_INPUTS`) + motivo →
`app_sigos_os_corrigir(mod, campo, ref, os_antes, os_nova, motivo)` (gate `sigos_pode_ver`):
- grava **só os dígitos** no campo de origem do registro (`mod`/`campo`/`ref` = o que `app_sigos_vinculos` devolve); recusa
  formato inválido e recusa se o valor gravado já não é `os_antes` (outra pessoa mudou → recarregar);
- pavimento **OS de origem** corrige todos os tipos do mesmo ponto (grupo) com o número antigo; **OS da recomposição**
  limpa a execução que tinha vindo do SIGOS (`execucao_fonte='sigos'`) e o gatilho `pav_os_sigos` remarca se a OS nova já
  estiver executada; projetos = `intervencao_etapa` chave `os_sigos`; loggers = coluna do campo;
- histórico em `"17 - sigos".os_correcao` (antes, depois, motivo, quem, quando); `app_sigos_os_correcoes()` alimenta a
  linha "✏️ Corrigida de X para Y por Fulano" no painel.

### 21.3 Tela "Programação do recadastramento" (`recad_prog`) · `docs/migracao_recad_programacao.sql` (2026-11-09, sw v336)

Auxiliar de Programação › 🧾 Serviços comerciais › **📝 Programação do recadastramento**. Mesmo acesso do Auxiliar
(`aux_acesso` ou admin; gate do banco `public.sigos_pode_ver`). Serve para o programador ver, no mapa, o que já foi
recadastrado, o que está em carteira (e com quem) e as matrículas que **ainda não têm OS**, e montar/completar a rota de
cada colaborador.

- **Recadastramento = serviço SIGOS `1990100` "PDC REVISAO CADASTRO CONTRATADA"** (fixo nas RPCs).
- **Universo ("o todo") = todas as matrículas de `"3 - comercial".ligacoes`** (≈135 mil), cada uma um ponto do cadastro.
- **Uma RPC só**, `app_recad_dados()`, traz `pts` (`[matrícula, lat, lon, ZA 1=ZA1004/0=ZA0200, situação R/I/F/P]` de todas as
  ligações) + `os` (por matrícula: `a` = OS da carteira atual, `e` = OS encerradas, com status, equipe, responsável, datas,
  visitas e motivo/ocorrência) + datas das cargas. ~6 MB, ~2 s. Status, %, filtros, polígono e tabela rodam no app.
- **Status atual da matrícula** (`rcClassificar`), nesta ordem:
  1. **Recadastrada (executada)**: alguma Encerrada com status `EXECUTADA` **ou** OS da carteira com `EXECUTADA(E)`;
  2. senão, a OS mais recente da carteira: **Programada (PR)**, **Recebida pela equipe (RE)**, **Não programada (NP)**,
     **Pendente (PE)**, **Agendamento vencido (AV)**, **Não exec. c/ visita (N)**; outro código → "Outro status em carteira";
  3. senão, a Encerrada mais recente: **Encerrada sem execução (c/ visita)** ou **(s/ visita)** — com o motivo (`ocorrencia`,
     ex.: `S05-PT.FECHADO`, `S04-IMPED. CLIENTE`);
  4. senão, **Sem OS de recadastramento**.
- **Visitas** = soma das visitas de todas as OS 1990100 da matrícula (carteira + encerradas).
- **Colaborador/equipe** = responsável (ou equipe) da OS atual da matrícula; OS sem equipe aparecem como "(OS sem equipe)".
- **Cartões** (sobre ZA ∩ polígono = o "todo" do %): matrículas, recadastradas, em carteira, encerradas sem execução, sem OS
  (clicar filtra o grupo) e visitas realizadas; barra de progresso com o **% recadastrado** e o % que já teve OS.
- **Filtros:** ZA, colaborador, visitas (0/1/2/3+), busca por matrícula ou nº da OS (1 resultado → centraliza e abre o
  popup) e chips de status (vários). O polígono/retângulo (Leaflet.draw) muda o universo.
- **Layout (sw v337):** no desktop a tela usa a largura toda da janela (sem a coluna de 1040 px das outras telas) e o mapa
  ocupa quase a altura da janela.
- **Mapa:** camada canvas própria (mesma técnica da Situação dos Imóveis); sem OS = ponto cinza pequeno, por baixo;
  recadastradas por cima. Clique abre o popup com todas as OS da matrícula e "🧭 Navegar".
- **Por colaborador:** tabela (matrículas, programadas/recebidas, não programadas, pendentes, agend. vencido, não executadas,
  recadastradas, % feito, visitas); clicar filtra o colaborador.
- **Exportar:** CSV (`;`, BOM, decimal com vírgula) do filtro atual ∩ polígono — inclusive as **sem OS**, para abrir no SIGOS.
  O endereço/bairro/setor/rota/roteiro vêm de `app_recad_export(p_matriculas)` (lê `vw_gis_cadastro_comercial`) em lotes de
  20 mil (máx. 50 mil por chamada).

**Cuidados:**
- **Executadas só desde a 1ª Encerrada carregada** (Betim 22/09/2026, Contagem 11/09/2026). Recadastramento executado
  antes disso aparece como "Sem OS" até alguém carregar Encerradas mais antigas. A tela mostra essas datas no subtítulo.
- A carteira vale até a última **Relação de Serviços** carregada (substitui por ZA); uma OS encerrada depois dela só sai da
  carteira quando entrar a próxima Relação ou a Encerradas.

### 21.4 RDO diário (`rdo`) · `docs/migracao_rdo_diario.sql` (2026-11-09, sw v339)

Auxiliar de Programação › 📋 RDO › **RDO diário**. Mostra, por **dia × ZA**, só o que foi **executado** ou está **em andamento**
(decisão do usuário: sem efetivo, sem equipamentos, sem documento — é consulta no app). Desde **01/09/2026**.

**Fonte única de eventos:** `public.rdo_eventos(de, ate)` → `dia, za, chave, tipo, fonte, ordem, descricao, qtd, detalhe`.
A `chave` é estável (é nela que a revisão se prende). A Vitrine vai passar a usar a mesma função (PR seguinte).

| Linha | Fonte | Regra |
|---|---|---|
| `sigos:exec:<serviço>` | SIGOS | `vw_os_situacao` executada, por `data_execucao` e serviço — "N OS executadas" (detalhe: OS, matrícula, endereço, resultado) |
| `sigos:nexec:<serviço>` | SIGOS | encerrada sem execução, com/sem visita → **Pendência** |
| `app:pesquisa` | AcquaHub | **km de rede pesquisada** = `pp_execucao` (ZA pela rede, dia de Brasília — desde 2026-11-10, `docs/migracao_rdo_pesquisa_km_rede.sql`; antes era o km andado de `pesquisa_trecho`; mesma conta do Acompanhamento/BI) + ocorrências (vazamento × `Fraude…`) |
| `app:pressao` | AcquaHub | leituras de `mapeamento_pressao` |
| `app:loggers` | AcquaHub | instalados / removidos / dados concluídos, cada etapa na sua data |
| `app:vrp_visita`, `app:vrp_os` | AcquaHub | visita primária; OS de VRP concluída / com pendência / improdutiva (anota quantas também estão executadas no SIGOS) |
| `app:pav_lev`, `app:pav_exec`, `app:reaterro` | AcquaHub | pontos levantados (por grupo); recomposição executada **que o SIGOS não executou no mesmo dia** (`execucao_fonte<>'sigos'`) — senão ela já está na linha do SIGOS; ensaios de reaterro |
| `app:projeto:<kind>:<gid>` | AcquaHub | avanço lançado no dia por intervenção (último valor de cada item) → **Em andamento**; vira **Execução** se `concluida_em` cai no dia |
| `app:atendimento` | AcquaHub | captações, solicitações (abertura_servico) e ocorrências de entrevistadores |

Fusos: `timestamptz` com `at time zone 'America/Sao_Paulo'`; `timestamp` do schema 8 e `execucao` do SIGOS já estão em Brasília.

**Revisão e fechamento** (`"12 - retaguarda"`):
- `rdo_item` — revisão de linha automática (`chave`: texto, tipo, `oculto`) ou linha **manual** (`chave` null).
- `rdo_dia` — fechamento (PK dia+za): quem/quando, `snapshot` das linhas e `hash` (md5 das linhas automáticas).
- Status do dia (`app_rdo_mes`): **vazio**, **rascunho**, **fechado**, **desatualizado** (hash atual ≠ hash do fechamento —
  típico de carga SIGOS que chegou depois). O calendário marca ⏳ quando as Encerradas da ZA ainda não cobrem o dia.
- RPCs (gate `sigos_pode_ver` = `aux_acesso` ou admin): `app_rdo_mes(mes, za)`, `app_rdo_dia(dia, za)`,
  `app_rdo_item_salvar(dia, za, chave, id, tipo, descricao, oculto)`, `app_rdo_item_excluir(dia, za, chave, id)`,
  `app_rdo_fechar(dia, za)`, `app_rdo_reabrir(dia, za)`. Dia fechado não aceita edição (reabrir descarta o fechamento).

**Bloco único SIGOS+AcquaHub e tipo do serviço no título (2026-11-09, sw v345, `docs/migracao_rdo_bloco_unico.sql`):**
- Título da linha do SIGOS sempre diz o tipo, em nome legível (`public.sigos_servico_nome`): "VRP — 2 OS executadas: 2 manutenção",
  "Manobra de registro — 4 OS executadas: 2 abertura de registro, 2 fechamento de registro", "Loggers de pressão — 3 OS executadas:
  2 instalação de logger, 1 retirada de logger". Serviço sem regra cai no nome curto do SIGOS em minúsculas.
- Manutenção de VRP do app cuja OS SIGOS já está executada sai da linha do AcquaHub e entra no bloco do SIGOS, com a VRP ao lado
  da OS no detalhe ("1637900: 00127848460901 (VRP024), …"). A linha do app fica só com o resto e diz por quê ("sem OS SIGOS
  informada" / "aguardando execução no SIGOS"). Pavimento já seguia essa regra; loggers do app não têm OS SIGOS.

**Detalhe enxuto e título curto de projetos (2026-11-09, sw v344, `docs/migracao_rdo_detalhe_enxuto.sql`):**
- Detalhe das linhas do SIGOS = um item por **código de serviço** com todas as OS separadas por vírgula
  (`{cod, oss}` → "5418000: 00127842988401, 00127849823901"); matrícula/endereço/equipe saíram do detalhe.
- Título da linha de projeto = **código da intervenção — tipo (HDD…) — descrição/local — avanço total X%** (ou "concluída
  (100%)"); as atividades lançadas no dia ficam só no detalhe. Dia já fechado mantém o snapshot antigo (reabrir e fechar atualiza).

**Só consulta (2026-11-10, sw v359):** decisão do usuário — o RDO não usa mais rascunho/fechado/desatualizado nem
"Fechar/Reabrir", e não tem mais edição (editar, ocultar, ↺, acrescentar linha). As linhas saem sempre com o texto automático
do feed (`l.auto`), revisões antigas em `rdo_item` (1 linha oculta em 10/11) são ignoradas. Ficam: calendário (dia com
registro = borda azul; ⏳ = SIGOS ainda não chegou), detalhe ▾ e "📋 Copiar RDO" (sem a linha "Situação"). As RPCs
`app_rdo_item_salvar/excluir/fechar/reabrir` e as tabelas `rdo_item`/`rdo_dia` continuam no banco, sem uso pelo app.
**📋 por bloco (2026-11-11, sw v360):** cada linha do dia tem um 📋 ao lado do ▾ que copia só aquele bloco (texto + detalhe,
HTML + texto simples, mesmo formato do "Copiar RDO") — `rdoCopiarBloco(k)`; a cópia em si é `rdoClip(txt, html, msg)`.

**Fiscalização × Confirmação de fraude = regra do BI Produção (2026-11-11, migração `rdo_fiscalizacao_regra_bi`,
`docs/migracao_rdo_fiscalizacao_regra_bi.sql`, aplicada):** o RDO e a Vitrine contam a fiscalização igual ao BI Dashboard
Producao (`qRealizado` + `dCodigo` + aba Regras do `Parametros_Modelo.xlsx`):
- família pela função `public.sigos_familia(cod, desc, abertura)`: **676 79 00** = Fiscalização de irregularidade sempre;
  **152 05 00** = Fiscalização só se a OS foi **gerada até 31/10/2026** (`sigos_fisc_corte()` = `Regras[fiscalizacao_152_gerada_ate]`);
  os demais `CONF. DE INFRACAO…` (152 05 00 gerada depois, 152 06 00…) = família nova **"Confirmação de fraude"** (Suporte, ordem 62),
  mostrada à parte — primeiro acontece a fiscalização, depois pode ser aberta a OS de confirmação; outros códigos de VISTORIA
  DE IMOVEL = "Vistoria de imóvel"; o resto segue `sigos_servico_grupo(desc)`;
- `public.sigos_conta(família, situação, status)`: conta a OS executada e, **só na fiscalização**, também "NÃO EXEC. C/ VISITA"
  (`Regras[fiscalizacao_status_extra]`); sem visita não conta;
- linha do RDO: "Fiscalização de irregularidade — 24 fiscalizações (21 executadas, 3 não executadas com visita)[; N OS sem visita
  (não contam)]: …" (`qtd` = só as que contam); Confirmação de fraude segue o bloco único ("9 OS executadas, 1 OS encerrada sem execução…").
- Conferido em 11/11 (01/10–09/11): Fiscalização ZA0200 384 / ZA1004 281 e Confirmação executada 65 / 13 — iguais ao BI.
- ⚠️ Se a data de corte mudar no BI, mudar também `sigos_fisc_corte()`.

**Recadastramento e Fiscalização num bloco só (2026-11-10, `docs/migracao_rdo_agrupa_familias.sql`, só banco):** para essas
duas famílias o RDO não separa mais "Execução" (`sigos:exec:`) e "Pendência" (`sigos:nexec:`): sai **uma linha por dia × ZA**,
chave `sigos:exec:<família>`, tipo Execução — "Recadastramento — 29 OS executadas, 21 OS encerradas sem execução (21 com
visita): 50 revisão de cadastro" — com o detalhe código → OS unificado. Implementado com a coluna `sk` em `rdo_eventos`
(`'todas'` p/ essas famílias, senão a situação). As outras famílias seguem separadas.
**Troca de hidrômetro** entrou na mesma regra em 2026-11-10 (`docs/migracao_rdo_bloco_unico_familias.sql`, aplicada): "Troca de
hidrômetro — 27 OS executadas, 8 OS encerradas sem execução (7 com visita, 1 sem visita): 35 substituição de hidrômetro cap. Y".
**Vistoria de imóvel** também (2026-11-10, mesmo arquivo, migração `rdo_vistoria_bloco_unico`): "Vistoria de imóvel — 10 OS
executadas, 2 OS encerradas sem execução (2 com visita): 12 vistoria de imóvel".
**Desde 2026-11-10 (migração `rdo_todas_familias_bloco_unico`, mesmo arquivo): TODAS as famílias do SIGOS saem em bloco único**
(`sk` sempre `'todas'`; os ramos `sk='executada'`/`'encerrada_sem_execucao'` ficaram sem uso e a chave `sigos:nexec:` não é mais
gerada). Linha sem nenhuma executada no dia sai com tipo **Pendência** (chave continua `sigos:exec:<família>`).

**Famílias de serviço e cópia com detalhe (2026-11-09, sw v343, `docs/migracao_rdo_vitrine_sigos.sql`):**
- O SIGOS entra por **família** (`public.sigos_servico_grupo`): ex. ABERTURA + FECHAMENTO REGISTRO EXT → "Manobra de registro";
  RECOMPOSICAO PASSEIO/ASFALTO + REATERRO → "Recomposição de pavimento"; SUBST.HIDROMETRO (todas as capacidades) → "Troca de
  hidrômetro". Serviço novo que não casa com nenhuma regra fica com o próprio nome. Chave da linha = `sigos:exec:<família>`.
  Quando a família junta serviços diferentes, o texto traz a quebra ("4 OS executadas (2 ABERTURA REGISTRO EXT, 2 FECHAMENTO
  REGISTRO EXT)", nome curto = `sigos_servico_curto`) e o detalhe de cada OS traz serviço e equipe.
  **2026-11-10:** família **"Mobilização social"** (732 79 00 TRABALHO MOB.SOCIAL…, gerência GNDS; ordem 78; nome "trabalho de
  mobilização social") — `docs/migracao_sigos_familia_mobilizacao.sql`, aplicada.
  **2026-12-03:** família **"Implantação de DMC"** (521 79 00 MELHORIAS OPERACIONAIS CONTRATO PERFORMANCE COMBATE PERDAS; ordem 32,
  logo depois de VRP; nome "implantação de DMC") — vale no Consolidador, na Validação, no RDO e na Vitrine;
  em `codigo_servico` o mesmo código virou o item Implantação de DMC (Werneck) — `docs/migracao_sigos_familia_dmc.sql`, aplicada.
  **2026-11-10:** VISTORIA DE IMOVEL (676 79 00 = fiscalização de fraudes, PDF v3.6) deixou de ser família própria e entra em
  **"Fiscalização de irregularidade"** (mesmo arquivo, migração `sigos_vistoria_em_fiscalizacao`); o detalhe separa por código.
  A cor `'Vistoria de imóvel'` em `VT_F_COR` (Vitrine) ficou sem uso.
- Ordem (`rdo_familia_ordem`): cada família do SIGOS e logo depois a linha do AcquaHub da mesma família (ex.: VRP do SIGOS →
  VRP do app; loggers do SIGOS → loggers do app).
- **📋 Copiar RDO** copia em dois formatos no mesmo clique — **HTML** (cola formatado no Word/e-mail/Teams: título, ZA,
  seções, lista numerada e sub-lista) e **texto simples** — com o **detalhe de cada linha** (`rdoDetLinha`, o mesmo texto da
  tela): OS do SIGOS (nº · serviço · matrícula · endereço · equipe · resultado), itens do projeto ("Alargamento (reaming):
  100%"), loggers, ocorrências, ensaios etc. Fonte entre colchetes no texto simples.

**Consórcios e cópia (2026-11-09, sw v342):** os consórcios são chips de **seleção múltipla** (padrão: os dois). O calendário
junta as ZAs escolhidas (qualquer uma desatualizada → desatualizado; todas as com registro fechadas → fechado) e o dia mostra
uma seção por ZA, cada uma com o seu Fechar/Reabrir. **📋 Copiar RDO** (`rdoTexto`) copia o texto revisado de todas as ZAs
escolhidas, num formato fixo:
`RDO — <dia da semana, dd/mm/aaaa>` / em branco / `<ZA — cidade> — rascunho|fechado por X` / tipo (`Execução`,
`Em andamento`, `Ocorrência`, `Pendência`, `Observações`) / itens numerados `1. …`. Fechado = como foi fechado; ocultas não entram.

**Tela:** ZA + mês (‹ ›, mínimo set/2026) → calendário colorido → painel do dia com linhas numeradas (ocultas ficam riscadas,
sem número), ▾ abre o detalhe (OS do SIGOS, loggers, itens do projeto…), ✏️ editar, 🚫 ocultar, ↺ voltar ao automático,
➕ linha manual, 🔒 Fechar / 🔓 Reabrir. Dia fechado mostra o que foi fechado; "Ver versão atual" compara com o banco.

### 21.5 BI "Dashboard Producao" lendo o SIGOS do banco · `docs/migracao_bi_producao.sql` (2026-11-10)

**Antes:** a consulta `qRealizado` do BI (`2 - Dashboards Ativos\Dashboard Producao\Dashboard Producao.pbip`) lia os CSV
de Encerradas soltos em `Bases\Realizado SIGOS\<AAAA-MM>\*.csv` (pasta do SharePoint pelo OneDrive de quem atualiza;
`fnLerSigos` pegava as colunas por posição). **Agora:** lê `"17 - sigos".os_encerrada` — alimentada pela tela Carga SIGOS —
pela API HTTPS, no mesmo esquema do BI QSMS (`docs/migracao_bi_api.sql`):
`GET {SbUrl}rest/v1/rpc/bi_dados?p_view=bi_producao_os&apikey={SbAnon}&p_chave={SbChave}`.

- View **`bi_producao_os`**: exatamente as colunas que o `fnLerSigos` extraía (`n_os`, `status`, `codigo_bruto`, `descricao`,
  `gerencia`, `matricula` texto, `endereco`, `data_geracao`, `data_execucao`, `empresa` = empresa contratada, `ocorrencia`) +
  `arquivo_origem` (nome do arquivo da carga), `pasta_origem` (AAAA-MM da execução), `carregado_em`. Sem responsável,
  integrantes, coordenadas, reclamação e resultado (LGPD / sem uso). Os nomes das colunas são o **contrato** com o BI.
- **Chave do BI:** `select public.bi_chave_criar('producao', '17 - sigos', 'bi_producao');` (SQL Editor; mostra uma vez). No BI vai no
  parâmetro `SbChave`; no serviço, credencial **Anônimo** + "Ignorar conexão de teste".
- No BI só mudou o começo do `qRealizado` (API no lugar de `Folder.Files` + `fnLerSigos`; sem dedupe — o número é único no
  banco) e o `dInfo` (`arquivos_sigos` = arquivos de carga distintos). Regras de consórcio, de-para código→ação, preço, Redes e
  Pesquisa não mudaram. A pasta `Bases\Realizado SIGOS` deixa de ser lida (as demais bases do `PastaBases` continuam).
- **Conferência (10/11/2026):** das OS em comum, 3.503 batem campo a campo com o BI (status, matrícula, endereço, ocorrência,
  código, descrição, datas). Diferenças que existiam: **233 OS da gerência GNDS** (732 79 00, mobilização social, set/2026)
  só no CSV do BI — o banco recusa gerência sem ZA em `gerencia_za`; e **13 OS de Betim** de exportações posteriores (baixas
  retroativas) — reenviar o mês inteiro na Carga SIGOS resolve, porque Encerradas só soma OS novas.
- **Redes e Pesquisa também do banco (2026-11-10, migração `bi_producao_redes_pesquisa`):** `qRedes` lê a view
  **`bi_producao_redes`** (= `"13 - projetos_obra".intervencao_avanco` no formato do `resumo_avancos_projetos.csv`; atividade = nome da
  etapa pela chave estável em `etapa_modelo`, como o app; dia no horário de Brasília) e `qPesquisa` lê **`bi_producao_pesquisa`**
  (dia × ZA × colaborador: km de rede = `pp_execucao` com ZA pela rede; km andado = `pesquisa_trecho` com **ZA pela geometria no
  `limite_za`** — o `consorcio` do trecho vem vazio/errado em parte dos registros; vazamentos = tipos `Vazamento…`; ocorrências = todas).
  As pastas `Bases\Realizado Redes` e `Bases\Realizado Pesquisa` deixam de ser lidas. As views ficam no `"17 - sigos"` só porque a
  chave do BI é presa a um schema. Conferido: os 29 pullbacks (4.192,25 m) e os 17 dias de pesquisa batem linha a linha com os CSV.
- **Cuidados:** `anon` tem `statement_timeout` 3 s (hoje ~35 ms, ~1,8 MB p/ 3,5 mil OS); se a base crescer muito, paginar por
  período na view/RPC. Baixa retroativa num mês já carregado só entra se o arquivo daquele mês for reenviado.

### 21.6 Consolidador (`fisc`, substitui o RDO) + Fiscalização COPASA (`fiscv`) · `docs/migracao_fisc_consolidador.sql` (2026-11-12, sw v369)

**Para quê:** a fiscalização da COPASA ver o que foi executado — tabela por **dia × ZA**, **uma linha por atividade**
(qtd do dia + **acumulado desde 01/09/2026**), cada execução com detalhe, fotos e mapa, e **obras em andamento com linha
permanente** (só o avanço do dia em p.p. e metros; sem acumulado da obra desde 14/12/2026, sw v620). **O Consolidador é o novo RDO** (decisão do usuário 12/11/2026): o card
📋 RDO saiu do Auxiliar e no lugar entrou **📋 Consolidador** (desde sw v372 na categoria **📋 Gestão Geral**, a primeira do hub, junto com 🗺️ OS Pendentes) (a tela `rdo` antiga, que já era só consulta, ficou no código sem
card). No Consolidador cada linha é **validada** (não existe "ocultar" — só validar) e depois o **dia**; o dia validado vai
para **Execução Física** (`fiscv`), que lê **só** o snapshot validado (só leitura). Desde a v370 ela fica no **4º bloco da
tela inicial, 🏛️ Fiscalização** (`#homeFisc`, depois de Em desenvolvimento; visível p/ admin|aux_acesso, mesma regra de
`fisc_pode_ver_validado`), junto com atalhos p/ **Cadastro técnico** e **Biblioteca** (cópias dos cards do Suporte); saiu do
Auxiliar. No modo fiscalização o ‹ volta para o Início.
Por enquanto os dois são internos; o acesso da COPASA entra em `fisc_pode_ver_validado()`.

**Regras do feed `public.fisc_execucoes(de, ate)` (decisões do usuário, 12/11/2026) — 1 linha por execução:**
- **1 execução = 1 registro, na data do campo.** A OS SIGOS casada pela base de 10 dígitos (`sigos_os_base`) vira
  atributo da execução do app (`os_sigos` + `sigos_sit` "executada no SIGOS em dd/mm" / "aguardando execução no SIGOS");
  OS SIGOS sem lançamento no app entra pela data do SIGOS. Nada muda de dia depois (no RDO a VRP mudava de dia).
- **VRP:** `vrp_os` concluída/com pendência/improdutiva (`os_sigos`) + `vrp_visita`; OS SIGOS de VRP sem `vrp_os` entra pelo SIGOS.
  **Ponto do mapa da VRP = posição no cadastro** (`"2 - infra_agua".vrps.geom` pelo `num_vrp`); o GPS do app só se a VRP não
  estiver no cadastro — o GPS de quem conclui a OS saiu longe do campo em 19 de 57 OS (> 500 m; decisão do usuário 12/11/2026).
- **Loggers:** só o registro do app (instalação/remoção, `os_copasa_instalacao/_remocao` como atributo). **OS SIGOS de
  logger sem vínculo NÃO vira linha** (sem esse cuidado contava 2×; não dá p/ casar por GPS — as coordenadas do SIGOS
  não batem). Com a OS obrigatória no app (§2.2) o vínculo passa a existir.
  **Separados por tipo e etapa (2026-11-13, sw v380, `docs/migracao_fisc_loggers.sql`):** 4 atividades pela flag
  `logger_temporario` — *Logger temporário — instalação/remoção* e *Logger fixo — instalação/remoção* (ordem 20–23;
  Mapeamento de pressão 25). O acumulado de logger conta **desde a 1ª instalação** (não desde 01/09; as remoções de
  setembro eram de loggers instalados em julho/agosto). As linhas de temporário trazem a medida extra
  `{un:'em campo', saldo:true}` = instalados − removidos ao fim do dia; o front (`fscMed`) mostra o saldo só na coluna
  Acumulado ("25 un · 0 em campo") e nunca o soma às outras medidas. Validações da chave antiga `atv:Loggers de pressão`
  foram migradas e os snapshots de `fisc_dia` regerados (o `fisc_dia_hash` não inclui medidas). RDO/Vitrine seguem com a
  família única "Loggers de pressão".
  **Logger fixo = Telemetria (2026-11-16, só banco, `docs/migracao_fisc_logger_fixo_telemetria.sql`):** a OS SIGOS
  **280 79 00** ("EQUIP.DE TELEMETRIA INST.CONT.PERF.PERDA" = instalação de logger definitivo) caía na família *Telemetria*
  e aparecia numa linha própria, contando de novo o mesmo serviço do *Logger fixo — instalação* (Betim: 51 das 54 OS
  tinham logger no app). Causa: `fisc_execucoes` casava pelo campo antigo `os_copasa_instalacao`, mas desde a OS
  obrigatória (§2.2) o app grava em **`os_sigos`**. Agora o vínculo e a situação SIGOS da instalação usam
  `coalesce(os_sigos, os_copasa_instalacao)`, e a OS 2807900 **sem** logger no app entra na própria linha *Logger fixo —
  instalação* (unidade `un`, origem SIGOS). Os códigos de telemetria de suporte (2808000/100/200 — manutenção,
  substituição, retirada) seguem na família *Telemetria*. Backup da definição anterior em
  `"12 - retaguarda"._bkp_funcdef_20261116`.
- **Vazamento:** "Pesquisa de vazamento" = km de rede pesquisada (`pp_execucao`, 1 registro por pesquisador × dia, ZA pela
  rede) + detecção SIGOS 2487900; "Correção de vazamento" = OS SIGOS `COR.VAZ` (2587901/04/05) **só executadas**
  (`fisc_familia` separa da família SIGOS "Pesquisa de vazamento"). **Vazamento localizado (ocorrência do app) sem
  correção executada nunca aparece** — a ocorrência só empresta foto/local à correção da mesma OS.
 - **Pavimento:** **só as OS SIGOS** de recomposição (pela data do SIGOS). Registros do AcquaHub (recomposição executada no app e ensaios de reaterro) não entram desde 12/11/2026 (decisão do usuário; antes a OS casada era atributo do registro do app).
   **Serviço de origem (2026-11-13, sw v377, `docs/migracao_fisc_pav_origem.sql`):** cada recomposição ganha `extra._origem`
   `{os, fonte, cod, desc, servico, familia, situacao, resultado}` — a OS que abriu o buraco, buscada nesta ordem: (1) **SIGOS**
   `os_origem` da própria OS (raro: 4 de 98); (2) **AcquaHub** — registro da Gestão de Pavimento cuja `os_recomposicao` (base de
   10 dígitos) é esta OS → `os_sigos` de origem; (3) **provável** — OS SIGOS EXECUTADA de Ramal predial / Correção de vazamento /
   Manobra / VRP na **mesma matrícula** (ou mesmo endereço) até **120 dias antes** (a mais recente). Origem que aponta para outra
   recomposição é descartada (cai p/ a próxima fonte); sem nada → `{fonte:'nenhuma'}`. Em 13/11: 4 SIGOS + 22 AcquaHub + ~60
   prováveis, ~10 sem origem. `_origem` fica **fora do hash** da linha (dia validado não vira "mudou").
- **Demais famílias SIGOS:** regra do BI (`sigos_conta`: executada; Fiscalização também NÃO EXEC. C/ VISITA).
  **Mobilização social e Recadastramento também contam NÃO EXEC. C/ VISITA** (2026-11-30, pedido do usuário, regra no `sgc` de
  `fisc_execucoes`, `docs/migracao_fisc_visita_mob_recad.sql`) — só no Consolidador; `sigos_conta` (Vitrine/RDO) não mudou.
  Os dias validados em dia foram refeitos (hash, linha e snapshot só dessas duas atividades; mesmo autor/data).
- **Fora:** pontos de pavimento levantados (pendência), atendimento comercial (solicitações/ocorrências), encerradas sem
  execução que não contam, "dados concluídos" do logger (é escritório).
- `exec_id` estável (`app:vrp_os:<id>`, `app:logger:inst:<id>`, `app:pesquisa:<colab>:<dia>`, `app:pav:<os|id>`, `sigos:<numero>`…).

**Obras:** `fisc_projetos(de, ate, za)` — intervenção com `status` run/done a partir de `least(fase4_em, 1º avanço)` até
o dia da conclusão. O **% na data** é reconstruído **de trás p/ frente**: árvore atual (`intervencao_estado.arv`) menos
os incrementos de `intervencao_avanco.valor` lançados depois da data (`fisc_arv_ajusta` por caminho "A › B › C") →
`proj_arv_pct`. Assim o último dia bate com `exec_pct` (conferido nas 25 obras) e o legado sem log fica certo. Só
recalcula em dia com lançamento (repete nos demais). (Sem gráfico de evolução — retirado a pedido do usuário.)
**Acesso Fiscal + ⚙️ do bloco Fiscalização** (`docs/migracao_fiscal_acesso.sql`, sw v371): engrenagem no bloco 🏛️ Fiscalização
da tela inicial (só admin, tela `fisc_acesso`, RPCs `app_fisc_acesso_listar`/`app_fisc_acesso_set(uuid, nivel)`) com 3
níveis por pessoa: **Sem acesso** · **Acessa** (chave `perfil.fisc_acesso`, soma à função) · **Fiscal** (nova função
`perfil.funcao = 'fiscal'`: vê **só** o bloco — Execução Física, Cadastro técnico, Biblioteca; Execução/Suporte/Em
desenvolvimento e o 🔄 Sincronizar **somem** (`body.fiscal-only`, guardado em `localStorage ah_fiscal` p/ não piscar antes do
`app_me`); `irPara` só deixa abrir `FISCAL_TELAS` e força o modo Execução Física). Tirar alguém de Fiscal volta a função p/
Campo. Admin sempre acessa. `fisc_pode_ver_validado` = admin OU `fisc_acesso` OU fiscal (antes era `sigos_pode_ver`: **aux
deixou de ver o bloco automaticamente** — precisa ser marcado na ⚙️). `app_me` + `fisc_acesso`/`is_fiscal`;
`sup_admin_set_funcao` e Configurações de usuários aceitam "Fiscal"; `app_fisc_proj_detalhe` aceita quem vê a Execução
Física. ⚠️ O bloqueio dos outros módulos é de **tela**: RPCs que só exigem login continuam abertas p/ o Fiscal.

**Agregador por AL** (só tela/Excel, sem banco): frentes de HDD da mesma AL (`fscAl`: `AL-13`/`AL_15` no código ou
"AL 14" no local; ex.: CON-08-AL-13-F01…F10) ficam sob **uma linha da AL**, resumida por padrão (▾ abre as frentes), com o
**% ponderado pela extensão de cada frente** (`fscExt`: comprimento da linha da intervenção pelo GeoJSON, haversine —
decisão do usuário 12/11/2026; se alguma frente não tiver linha, cai para média simples e a linha avisa), a extensão total e o Δ do dia, quantas frentes têm avanço e quantas estão validadas, e **✔ todas** (valida as
frentes pendentes da AL, uma a uma — a validação continua por frente). AL com uma frente só também ganha a linha da AL (padrão igual p/ todas — pedido do usuário). Excel
(aba Obras) ganha as colunas **AL** e **Extensão (m)**.
**Obras só com o dia (2026-12-14, sw v620, só front):** a pedido do usuário, o bloco de obras em andamento do Consolidador e
da Execução Física mostra **só o avanço do dia selecionado**: coluna "No dia" = **+p.p. no dia** (obra; tipo/AL = ponderado
pela extensão) e "Rede instalada: +Z m no dia" (Puxamento/Assentamento, `fscEhMetroRede`). Saíram o % total da obra, a barra,
"Extensão feita X de Y" e, no ▾, a árvore "Acumulado até o dia", os **anexos** e "Todos os avanços até o dia" — o ▾ fica só
com "Avanços lançados neste dia" (e, no Consolidador, o "O que mudou"). O banco não mudou: `fisc_dia_dados`/snapshot seguem com
`pct`/`pct_ant`/`ext` e `app_fisc_proj_detalhe` segue existindo, mas a tela não a chama mais. Os parágrafos de Extensão feita e
Detalhe acumulado abaixo ficam como histórico.
**Extensão feita (2026-11-13, sw v381, `docs/migracao_fisc_obra_extensao.sql`; fora da tela desde sw v620):** cada frente e a linha da AL mostram
"Extensão feita: X m de Y m · +Z m no dia". X/Y = metros de **rede instalada** no fim do dia — `fisc_proj_ext(kind, gid, dia)`
(reconstrução igual à do %; só **Puxamento/pullback** no HDD e **Assentamento de tubulação** na VCA, a regra do Resumo de
Projetos `pjRsEhMetroRede`), devolvido como `ext` em cada obra por `fisc_dia_dados` (fora do hash: dias validados não
mudam; snapshot antigo sem `ext` só não mostra a linha); Z = avanços do dia nesses itens. AL = soma das frentes. Não entra no Excel.
**Agrupamento por tipo (2026-11-13, sw v382):** acima das ALs há uma linha por **tipo de intervenção** (`p.tipo`: HDD, VCA…;
sem tipo = "Outros", por último) que junta todos os resultados daquele tipo num bloco só: nº de ALs/frentes/obras fora de AL,
extensão total, extensão feita somada (+ no dia), % ponderado pela extensão de todas as obras do tipo, n/N validadas e "✔ todas"
(valida todas as obras pendentes do tipo; `data-fscgrval` = `za|tipo:X` ou `za|al:AL n`). Hierarquia tipo › AL › frente, tudo
resumido por padrão; obra sem AL fica direto sob o tipo.
**Pesquisa de vazamento segue o SIGOS (2026-11-13, sw v383, `docs/migracao_fisc_pesquisa_os.sql`):** a atividade é feita num dia e
registrada no SIGOS depois; a medição é pelo SIGOS (decisão do usuário). O traçado de campo (km por colaborador × dia) se liga à
**OS SIGOS do dia** lançada no Relatório diário da pesquisa (`"12 - retaguarda".pesquisa_dia_os`; consórcio vazio só se não houver o
do consórcio). OS já contando no SIGOS → o traçado vai para o **dia da OS no SIGOS** e conta os km lá (`extra._campo` = dia do
campo); na tela ele aparece **dentro do card da OS SIGOS** como "Traçado de campo" (`fscAninha`/`fscFilhosHtml`: qualquer
lançamento do app com `os_sigos` = OS SIGOS da mesma linha). Sem OS executada → fica no dia do campo com **0 km**, grupo
"Aguardando SIGOS" (`extra._aguarda`), **fora do hash** da linha (`fisc_linhas`), e a linha pai avisa "n registro(s) aguardando o SIGOS".
**Obra sem avanço não precisa de validação (2026-11-13, sw v384, `docs/migracao_fisc_obra_sem_avanco.sql`):** obra sem avanço
lançado no dia e não concluída nele (`fisc_sem_avanco` / `fscSemAvanco`) continua aparecendo com o % do dia, mas fica com selo
cinza "sem avanço", sem ✔, fora do "✔ todas" (tipo/AL), do "Validar todas as linhas", da contagem "a validar" e da pendência do
"Validar o dia" (`app_fisc_dia_validar`); no calendário (`app_fisc_mes`) não entra em n/pend → dia só com obra sem avanço fica
**vazio** ("Nada a validar"). Entra no snapshot do dia validado (a Fiscalização vê o %); Excel = situação "sem avanço"
(`app_fisc_periodo`). Hashes não mudam: dias já validados seguem validados; avanço lançado depois com data do dia volta a exigir validação.
**Detalhe acumulado da obra** (▾ da obra; **fora da tela desde sw v620**, RPC sem uso): `app_fisc_proj_detalhe(kind, gid, dia)` devolve a **árvore como estava no fim
do dia** achatada (`fisc_arv_linhas`: nível, nome, % / exec÷meta, e os campos `reg`/`sel` como informação), **só os
anexos já feitos até o dia** (`anexos`: `intervencao_documento` com data ≤ fim do dia + links informados nas etapas, com
nome/fase da `etapa_modelo`; o que falta NÃO aparece — pedido do usuário; documento substituído depois aparece só a versão
atual, então some nos dias anteriores à troca) e **todos os avanços até o dia** com fotos. Na tela a árvore é
**recolhível**: cada grupo (Valas de perfuração › Vala 1, Ramais › Ramal N…) abre/resume no próprio botão; 1º nível
aberto, subníveis resumidos, + "abrir tudo"/"resumir tudo"; o estado fica guardado enquanto a tela está aberta. Carregado sob demanda (não entra no snapshot do dia).

**Validação (`fisc_pode_validar` = admin **ou** `perfil.fisc_validar` + `aux_acesso`; desde 2026-11-13, sw v388, a ⚙️ do próprio Consolidador — só admin, tela `fisc_val_acesso`, RPCs `app_fisc_validador_listar`/`app_fisc_validador_set(uuid, bool)`, `docs/migracao_fisc_validador_acesso.sql` — marca quem valida; a lista mostra quem abre o Consolidador; o front já obedece ao `pode_validar` das RPCs):** tabelas `"12 - retaguarda".fisc_linha_val(dia, za, chave, status
validada, hash, obs)` e `fisc_dia(dia, za, hash, snapshot)`. **Sem ocultar** (linha ou execução) — pedido do usuário: tudo o
que foi executado vai para a fiscalização depois de validado. Chave da linha = `atv:<atividade>` ou `proj:<kind>:<gid>`; hash = md5 dos
`exec_id`/descrição/qtd/situação SIGOS (obra: % + avanços do dia). Status do dia: vazio / pendente / pronto / validado /
**desatualizado** (hash mudou depois de validar → linha volta a pendente). Validar o dia exige todas as linhas
validadas e o SIGOS cobrindo o dia; o snapshot é o que a Fiscalização vê (sem `val`/`hash`). Linha/dia
validado trava a edição até **Reabrir**.

**Detalhe do "mudou" (2026-11-16, sw v405, `docs/migracao_fisc_mudou_detalhe.sql`):** a validação da linha grava também
`fisc_linha_val.antes` = resumo enxuto da linha (`fisc_val_resumo(jsonb)`: execuções com id/serviço/descrição/qtd/un/situação e OS
SIGOS/OS app/hora/local; obra: %/concluída/avanços) — o passado foi preenchido pelo snapshot do `fisc_dia` (todas as 388 linhas
validadas tinham dia fechado). `fisc_dia_dados` devolve `val.antes` **só nas linhas cujo hash mudou**. O front (`fscMudou`) compara com o
banco de hoje pelo id da execução: **nova / saiu / alterada** (quantidade, descrição, situação/OS no SIGOS) + total do dia por unidade;
obra: % do dia, concluída, avanços novos/removidos. Aparece em 3 lugares, só no Consolidador (não na Execução Física): resumo em
vermelho embaixo da atividade, quadro "O que mudou desde a validação" (antes riscado → agora) no topo do ▾, e lista das linhas que
mudaram no aviso vermelho do dia. Não mexe em hash, snapshot nem no que a fiscalização vê. Caso típico (out/2026, Betim): instalação de
logger fixo validada "sem OS SIGOS informada" que depois casou com a OS executada no SIGOS.
**Linha que saiu do dia (2026-11-16, sw v406, `docs/migracao_fisc_mudou_sumiu.sql`):** `fisc_dia_dados` ganha `sumiram` (linhas
validadas no dia que não existem mais: chave/por/em/antes) e `destinos` (`{exec_id: {dia, atividade, desc, id}}` das execuções validadas
que saíram do dia — procuradas ±45 dias pelo mesmo id ou pela mesma OS SIGOS; só roda quando há execução sumida, +~1,3 s nesse dia).
Tela: bloco "Linhas validadas que saíram do dia" no fim da tabela, item "Saiu" com "→ agora em DD/MM · atividade" e a linha no aviso
do dia. Caso que motivou: 21/10 ZA0200 "Telemetria" (OS 2807900 executada no SIGOS em 21/10) virou a instalação do Logger Id12 lançada no
app em 22/10 — vale a data do campo. A OS SIGOS **não** move a execução do app de dia.
**Destino no mesmo dia (2026-11-25, só banco, `docs/migracao_fisc_destino_mesmo_dia.sql`):** a busca de `destinos` passou a olhar
também o **próprio dia** (outra linha, pela mesma OS SIGOS) — antes excluía `dia = p_dia` e a execução que só trocou de linha aparecia
como "Não aparece mais no Consolidador". Caso: 20/10 ZA0200, 3 OS 2807900 validadas em "Telemetria" estão em "Logger fixo — instalação"
do mesmo dia (fix de 16/11). As validações órfãs de "Telemetria" com tudo no mesmo dia e a linha de Logger fixo já revalidada
(20/10, 22/10, 29/10 ZA0200) foram apagadas (backup `"12 - retaguarda"._bkp_fisc_linha_val_tele_20261125`); as de 21/10, 23/10,
27/10, 28/10 e 03/11 ficaram (parte das OS está em outro dia — o aviso mostra para onde foram).

**Dia que não abria (2026-11-30, só banco, `docs/migracao_fisc_loggers_rapido.sql`):** o `app_fisc_dia` passou de 8 s ("Não foi
possível carregar o dia") porque o join logger × OS SIGOS de `fisc_execucoes` recalculava `sigos_os_base` a cada par. A base agora é
calculada uma vez por logger (CTE `lg` **materializada**) — **não voltar a chamar `sigos_os_base` dentro do join com `sg_txt`**.

**RPCs** (leitura `sigos_pode_ver` = admin|aux_acesso): `app_fisc_mes(mes, za)`, `app_fisc_dia(dia, za)` (+
cobertura SIGOS, `validado.desatualizado`), `app_fisc_periodo(de, ate, za)` (Excel; ≤ 3 meses; dia
validado sai do snapshot) · escrita: `app_fisc_linha_validar(dia, za, chave, status|null, obs)`,
`app_fisc_linhas_validar_todas`, `app_fisc_dia_validar`, `app_fisc_dia_reabrir` · **Fiscalização (só o validado,
`fisc_pode_ver_validado` = hoje `sigos_pode_ver`):** `app_fiscv_mes(mes, za)` (dias validados), `app_fiscv_dia(dia, za)`
(snapshot ou `nao_validado`), `app_fiscv_periodo(de, ate, za)` (Excel, só dias validados).
Internas (sem grant): `fisc_execucoes`, `fisc_linhas`, `fisc_projetos`, `fisc_dia_dados`, `fisc_proj_pct`, `fisc_arv_ajusta`, `fisc_arv_linhas`. Também `app_fisc_proj_detalhe(kind, gid, dia)`.

**Tela (`fsc*` no index.html, uma tela `fisc` com dois modos — `fscS.modo` `cons`/`fisc`, `irPara('fiscv')` abre no modo
fiscalização; `FSC_RPC` escolhe as RPCs):** ZAs (seleção múltipla; **o Consolidador e a Execução Física abrem sem nenhuma ZA marcada** e só carregam depois que o usuário escolhe uma — as duas juntas estouravam o limite de 8 s do banco em `app_fisc_mes`; `fscInit` zera `fscS.zas` — 2026-11-26, sw v469 no Consolidador e v470 na Execução Física); desde 26/11 o `app_fisc_mes` calcula o hash das linhas direto de `fisc_execucoes` do mês (sem o acumulado de loggers desde jul/2026, que o calendário não usa; ~2 s por ZA em vez de ~4 s) — **se a fórmula de hash de `fisc_linhas` mudar, mudar também ali** (`docs/migracao_fisc_mes_leve.sql`), calendário com cor por status (no modo fiscalização só os
dias validados ficam clicáveis), tabela por ZA (Atividade · No dia · Acumulado · Situação · ✔/🗺️/▾; sem Situação nem ✔ na
fiscalização), detalhe da atividade com **"OS do dia" primeiro** (`fscOsDia`: OS SIGOS, ou a do AcquaHub sem SIGOS, sem
repetir pela base de 10 dígitos, separadas por vírgula, + quantos registros sem OS) e depois cada execução (OS, situação
SIGOS, local, equipe, hora, fotos que abrem em nova aba), mapa Leaflet por linha,
**EXECUTADA(E) = sincronização entre relatórios (2026-11-18, sw v417, só front):** `EXECUTADA(E)` é o status da **carteira**
(Relação de Serviços) para OS executada em campo e ainda **não encerrada** no SIGOS; `EXECUTADA` vem das **Encerradas**. A
`vw_os_situacao` dá prioridade às Encerradas, então na próxima carga de Encerradas a OS só troca de chip (`(E)` → `EXECUTADA`) e
o total do dia não muda (só muda se a data de execução das Encerradas for outra ou se a OS for encerrada sem execução). Na tela:
chip `⟳ EXECUTADA(E)` **contornado/tracejado** com tooltip (`fscPill`, `fscStSync`), grupos do detalhe e do "OS do dia" com o
sufixo "— aguardando encerramento no SIGOS" (`fscStRot`) e **legenda única** abaixo da tabela de atividades quando o dia tem
alguma OS `(E)` (`fscLegendaE`).
**status SIGOS em destaque (2026-11-13, sw v377, só front):** a linha da atividade mostra chips com a contagem por status
(`EXECUTADA · 645`, `NÃO EXEC. C/ VISITA · 126`; `fscResumoLinha`) e, no detalhe, as execuções ficam **agrupadas por status
SIGOS** dentro da atividade (`fscGruposSt`/`fscExecsAgrupadas`: EXECUTADA primeiro; lançamentos do app num grupo "Lançado no
AcquaHub"), e o "OS do dia" também sai separado por status (`fscOsDia`). **Cor só nos chips da linha pai** (verde executada,
laranja não executada): no detalhe os grupos e as execuções ficam sem cor (pedido do usuário 13/11/2026, sw v379); na recomposição de pavimento, bloco **"Serviço de
origem"** (`fscOrigemHtml`: OS + serviço + situação; **não mostra como a origem foi achada** — pedido do usuário 13/11/2026, sw v379;
o `fonte` segue no banco só p/ auditoria) e resumo "origem: Ramal predial N · Correção de vazamento N · sem origem N" na
linha; Excel (aba Execuções) + colunas Status SIGOS / OS de origem / Serviço de origem (sem a fonte). Chaves de `extra` começando com `_` não são listadas no "chave: valor". Avanços de obra **sem "equipe"** (sw v381): a coluna `intervencao_avanco.equipe` é só o responsável do cadastro da intervenção (ex.: INOVA), não quem executou — sai da tela do Consolidador/Execução Física. bloco **Obras em andamento** (% no dia, barra, avanços do
dia; sem acumulado nem anexos desde sw v620) (o botão "Excel do mês" foi removido em 13/11, sw v396; o texto explicativo do topo sai no Consolidador, sw v398, e também na Execução Física e no Relatório consolidado · Fiscalização (`fiscv_rel`), sw v470 — o Excel é o Relatório consolidado, §21.6.1). Desempenho: dia ~1,5 s, mês ~1,4 s por ZA.

**Avanço de obra corrigido (2026-12-09, sw v577, `docs/migracao_proj_avanco_editar.sql`):** cada avanço em `fisc_projetos`/
`app_fisc_proj_detalhe` leva `editado` {n, em, por, motivo, antes:{valor,dia,hora}} (`fisc_avanco_editado`) e o hash da linha da obra
ganha `|e<id:n,…>` **só** quando o dia tem avanço corrigido — linhas sem correção mantêm o hash antigo (testado: 0 de 1.731 mudaram).
Assim qualquer correção num dia validado (valor, horário, só a observação, ou mudança de dia — os dois dias) deixa a linha **mudou**; lançamento **excluído** também (o id sai da linha → "avanço removido" no detalhe; se era o 1º avanço da obra a linha sai do dia → "saiu");
`fisc_val_resumo` passou a guardar `obs` e `ed` do avanço e o detalhe do "mudou" (`fscMudou`) lista o avanço **alterado** (avanço/
horário/observação antes → agora) com quem corrigiu e o motivo (`fscAvEd`, também no detalhe do dia).

**"Mudou" só por dado de campo (2026-12-17, sem sw, `docs/migracao_fisc_hash_sem_pct.sql`):** o hash da obra deixou de levar o
**% da obra no dia** — `fisc_proj_pct` recalcula o % de um dia passado pela árvore **atual** menos os avanços posteriores, então
qualquer mudança no modelo da árvore (estanqueidade pelo Relatório em 11/12, etapas unificadas/retiradas) mudava o % de todos os dias
e deixava 80 de 90 obras e 68 dias em "mudou depois de validado" sem ninguém ter lançado nada. Agora o hash da obra é
`fisc_proj_hash(avancos, concluida)` = ids dos avanços do dia + edições (`id:n`) + conclusão, e o hash do **dia** (`fisc_dia_hash` ao
validar e `app_fisc_mes` no calendário) **ignora obra sem avanço no dia** (`fisc_sem_avanco`), que entrava e saía do dia quando mudava
o início/conclusão da obra. O % segue aparecendo calculado como hoje; a Fiscalização vê o % do snapshot. Os hashes gravados foram
refeitos na fórmula nova a partir do que foi validado (`fisc_linha_val.antes` e `fisc_dia.snapshot`; dia cujo hash antigo o snapshot
não reproduz ficou como estava — 6, validações órfãs). Backups `"12 - retaguarda"._bkp_fisc_linha_val_20261217` /
`_bkp_fisc_dia_hash_20261217`. Testado com rollback: 68 → 26 dias "mudou"; os 26 têm lançamento novo/apagado/editado ou avanço que
passou de uma intervenção para outra (HDD unificadas). **Cuidado:** não volte a pôr no hash nada derivado (%, metragem acumulada,
status) — só o que o campo lançou naquele dia.

**Obra em configuração com avanço (2026-12-17, sem sw, `docs/migracao_fisc_obra_cfg.sql`):** `fisc_projetos` listava só obra
em andamento/concluída (`status` run/done ou `concluida_em`); obra que voltava para **em configuração** (cadeado fechado, `cfg`)
sumia do Consolidador com os avanços já feitos (CON-08-AL-13-F06, CON-06-AL-14-F02/F05 em 13–20/10 ZA1004). Agora obra fora de
andamento entra **só nos dias em que tem avanço** (nos outros dias não aparece nem como "sem avanço"). Assim o conteúdo do dia não
muda quando a Engenharia abre/fecha o cadeado.

**Cuidados:** o feed é independente do `rdo_eventos` (RDO e Vitrine ainda têm a dupla leitura — migrar depois). Se o
corte da Fiscalização mudar no BI, mudar `sigos_fisc_corte()` (vale aqui também). Nova fonte de execução = novo CTE em
`fisc_execucoes` com `exec_id` estável e, se tiver OS SIGOS, entrar em `app_os` p/ não duplicar.

#### 21.6.1 Relatório consolidado (`fisc_rel`, Excel formatado) · `docs/migracao_fisc_relatorio.sql` (2026-11-13, sw v386)

Card **📊 Relatório consolidado** no Auxiliar › **📋 Gestão Geral** (ao lado de Consolidador e OS Pendentes; gate
`aux_acesso|admin`, igual ao Consolidador). Gera um **.xlsx com cara de relatório** (ExcelJS 4.4.0 do cdnjs, carregado só ao
baixar — `excelJsLib()`; o SheetJS do app não formata célula).

- **Parâmetros (recarregam o dado):** período De/Até (atalhos Desde o início / Mês atual / Mês anterior / Últimos 7 dias; mínimo
  01/09/2026), consórcio(s) e **dados considerados**: *Só o validado* = só os dias validados (o snapshot de `fisc_dia`, o que vai
  para a COPASA) · *Todas as informações* = dias validados como foram validados + dias pendentes como estão agora.
  Carrega `app_fisc_periodo` em pedaços de **1 mês por ZA** (a RPC limita 3 meses; ~2 s por mês × ZA, 3 em paralelo).
- **Filtros (no navegador, sem recarregar):** Atividade, **Gestor**, **Agrupamento**, Origem (SIGOS/AcquaHub/Obra) — chips com
  contagem que respeita os outros filtros; **Agrupar o resumo por** Atividade/Gestor/Agrupamento/Consórcio; **Avanço por**
  Diário/Semanal/Mensal.
- **Gestor e agrupamento** = `app_fisc_rel_classes(p_os text[])` (só leitura, gate `sigos_pode_ver`): por OS SIGOS (base de 10
  dígitos) o código do serviço (encerrada › aberta) → `"17 - sigos".codigo_servico` (mesma tabela das OS Pendentes);
  "Compartilhado" (pavimento, manobra) → gestor da OS de origem do SIGOS ou do `extra._origem` da recomposição. Sem OS SIGOS
  (loggers, visita de VRP do app, obras) → mapa **família → gestor/agrupamento** (moda) devolvido pela mesma RPC; atividade →
  família em `FRL_FAM_ATV` (Logger % e **Mapeamento de pressão** → Loggers de pressão = Werneck, decisão do usuário 13/11, sw v387; Obra → Rede de água). Sem correspondência = "Não definido".
- **Abas:** **Resumo** (capa com período/base/filtros/gerado por, 4 indicadores, quadro atividade × unidade com quantidade,
  execuções, dias, média por dia, 1ª/última data — subtotal por grupo — e obras: % no início/fim, p.p., rede instalada) ·
  **Avanço diário/semanal/mensal** (todos os dias do período, por atividade+unidade: no período + acumulado desde a data
  inicial; no diário, coluna com a situação do dia por ZA) · **Base — AcquaHub** e **Base — SIGOS** (separadas a pedido do usuário 13/11, sw v391;
  pela `origem` da execução; obras entram na do AcquaHub com origem "Obra"; 1 linha por execução, autofiltro: data, gestor,
  agrupamento, atividade, serviço, origem, qtd/un, OS SIGOS/status/resultado, OS AcquaHub, matrícula, descrição, local, equipe,
  serviço de origem da recomposição, lat/lon, link da 1ª foto, situação — coluna vazia na aba inteira sai, as 10 primeiras ficam) ·
  **Obras** (avanço por dia).
- **Visual (13/11, sw v392, pedido "mais profissional e segregado"):** faixa de título azul-marinho, ficha do relatório,
  cartões de indicadores, Resumo segregado em blocos (padrão agora = **Agrupamento**), Avanço com cabeçalho em 3 níveis
  (agrupamento › atividade › no dia/acumulado) e separadores por bloco, fim de semana sombreado, total em faixa; bases
  ordenadas por agrupamento → atividade → data com linha separando blocos; casas decimais por coluna (sem "44,");
  impressão A4 com cabeçalho/rodapé e paginação, títulos repetidos.
- **Enxuto (13/11, sw v393, pedido do usuário):** sem cartões de indicadores, sem coluna Execuções no quadro, sem
  "Como ler", sem coluna "Situação do dia" no avanço; bases sem Gestor, Serviço de origem (recomposição), Fotos e Situação
  (Obras também sem Situação).
- **13/11, sw v395:** ficha do Resumo só com consórcio, período e "gerado em"; quadro de obras só com obra, tipo, AL,
  **% atual da obra** e rede instalada no período (saíram % no início, avanço p.p. e dias c/ avanço). **14/12, sw v620:** saiu
  também o % atual da obra — o quadro fica obra, tipo, AL e rede instalada no período (a aba Obras, base por dia, não mudou).
- **Versão Fiscalização (13/11, sw v395, `docs/migracao_fiscv_relatorio.sql`):** botão 📊 Relatório consolidado no bloco
  🏛️ Fiscalização (tela `fiscv_rel` → `fisc_rel` em modo `fisc`, `frlModo`). Só filtro de data e consórcio; só dias
  validados (`app_fiscv_periodo` = snapshot, o mesmo da Execução Física); resumo por agrupamento e avanço diário fixos;
  sem filtros no navegador; Excel "Relatório de Execução Física". `app_fisc_rel_classes` passou a aceitar quem vê o validado
  (`fisc_pode_ver_validado`: admin | fiscal | fisc_acesso).
- **VRP em duas atividades no banco (13/11, sw v391, `docs/migracao_fisc_vrp_separado.sql`):** `fisc_execucoes` devolve
  **Vistoria primária de VRP** (`app:vrp_visita:*`, ordem 30) e **Manutenção de VRP** (OS do app e OS SIGOS de VRP, ordem 31)
  no lugar de "VRP" — vale no Consolidador, relatório e validação. A migração passou as validações `atv:VRP` em dia para as
  chaves novas e refez hash/snapshot dos dias validados em dia (mesmo autor/data); backups `_bkp_fisc_*_vrp_20261113`.
  O front ainda entende "VRP" (dados antigos).
- **Substituição e Instalação de VRP como atividades próprias (2026-12-04, sw v553, `docs/migracao_fisc_vrp_subst_inst.sql`):**
  antes toda OS de VRP caía em "Manutenção de VRP" (a substituição SIGOS 163 80 00 aparecia como manutenção). Agora
  `fisc_execucoes` separa pela **origem da OS do app** (`vrp_os.origem`) ou, para OS SIGOS sem app, pelo **código**:
  **Manutenção de VRP** = preventiva/corretiva + 163 79 00 (ordem 31) · **Substituição de VRP** = `substituicao` + 163 80 00
  (ordem 32) · **Instalação de VRP** = `instalacao` + 163 82 00 (ordem 33; a VRP nova é cadastrada antes pela gestão — a
  origem `instalacao` ainda não existe na tela da OS, o banco já a separa). Rótulos `FSC_UN` = OS de substituição / OS de
  instalação; no relatório (`frlGrupo`) as duas ficam no bloco **VRP**. Validação (APLICADA 04/12): dias validados afetados = 20/10 e 26/10 ZA0200; em 20/10
  (VRP-OS-2026-0012) — linha passou para `atv:Substituição de VRP` e o snapshot/hash foram refeitos, mesmo autor/data
  (regra do 13/11). Migração em 3 etapas (cada `fisc_dia_dados` ~5 s; tudo junto estoura ~1 min do MCP); backups
  `_bkp_funcdef_20261204`, `_bkp_fisc_*_vrpsub_20261204`. RDO/Vitrine não mudam.
- **Regras:** 1 execução = 1 registro na data do campo (feed `fisc_execucoes`); traçado de pesquisa "Aguardando SIGOS" fica
  na base em cinza e **não conta**; obra **sem avanço no dia não entra**; quantidade da obra = metros de rede instalada
  (`fscEhMetroRede`: pullback no HDD / assentamento na VCA). O saldo "em campo" dos loggers temporários não entra (só
  instalações/remoções do período).
- **Cuidados:** o acumulado do relatório começa na data inicial escolhida (não é o "desde 01/09" do Consolidador, a menos que
  o período comece lá). Relatório de períodos longos = muitos pedaços; se a RPC ficar lenta, trocar por uma RPC só do relatório.
- **2026-11-13 (sw v389) — nomes e agrupamento:** unidade com o que mede quando a mesma atividade tem duas (`FSC_UN`/`fscUn`, só
  rótulo de tela e Excel, no Consolidador, na Execução Física e no relatório — banco, hash e snapshot seguem `OS`/`km`/`visita`):
  Pesquisa de vazamento = **OS de detecção** (SIGOS 248 79 00) × **km de rede pesquisada** (traçado do app); VRP = **visita
  primária** (app, sem OS) × **OS de manutenção** (163 79 00); Correção de vazamento = OS de correção. Agrupamento do relatório
  pela regra do BI (`frlGrupo`, antes do código SIGOS): **Fiscalização de irregularidade** (676 79 00 + 152 05 00 gerada até
  31/10 — `sigos_familia`) e **Confirmação de fraude** (152 05 00 depois) no bloco único **"Fiscalização de irregularidades e
  fraudes"**; Mapeamento de pressão e visita primária de VRP → Setorização · DMC e VRP; OS de VRP → Manutenção de VRP existente.
  Ramal predial: hoje só há substituição (143 79 00) no período — sem instalação para separar.
- **2026-11-13 (sw v390) — blocos do relatório:** **Setorização · DMC** = Mapeamento de pressão + Logger temporário (instalação/
  remoção) + Logger fixo (instalação; hoje só Betim, desde 20/10); **VRP** = duas atividades no relatório (`frlAtv`/`FRL_VRP`):
  **Vistoria primária de VRP** (visita do app) e **Manutenção de VRP** (OS) — no Consolidador segue uma linha "VRP" com as
  unidades rotuladas.

### 21.7 Logística reversa de HD (`hd_caixas` › `hdcx_cad` · `hdcx_mov` · `hdcx_bi`) · `docs/migracao_hd_caixas.sql` (2026-11-18, sw v415; telas separadas + Análise na v416)

Controle das **caixas de hidrômetros** que a COPASA entrega aos consórcios para a substituição de HD. Card **📦 Logística reversa de HD**
no Auxiliar de Programação › 🧾 Serviços comerciais; gate `aux_acesso`/admin (front `hxInit`, banco `sigos_pode_ver`).
**Qualquer pessoa com acesso ao Auxiliar faz todos os passos** (decisão do usuário, 18/11/2026).

- **Caixa** = consórcio (ZA1004/ZA0200) + **nº da caixa** (único por consórcio) + **HD inicial** + **HD final** (+ observação). A quantidade
  de HDs e a busca "em qual caixa está o HD X" são calculadas no app quando os dois HDs têm o mesmo prefixo e final numérico (`hxParte`/`hxQtd`/`hxTemHd`).
- **Fluxo:** `disponivel` (cadastrada = **pendente de retirada**) → `em_execucao` (**vinculada** a um responsável = retirada) →
  `devolvida` (o **gestor desvincula** = registra a devolução, com observação opcional). Não há passo intermediário de "devolução pendente";
  caixa devolvida não volta para o ciclo. Corrigir/excluir só enquanto `disponivel`.
- **Telas (reorganizadas em 2026-11-18, sw v416, a pedido do usuário):**
  - **`hd_caixas` = tela inicial do módulo:** quadro da situação atual por consórcio (pendentes / em execução / devolvidas / total, com nº de HDs) e 3 botões.
  - **`hdcx_cad` Cadastro de caixas:** consórcio + uma a uma ou colando do Excel `Nº · HD inicial · HD final` (tab, `;` ou `,`; cabeçalho e linhas
    incompletas ignorados; repetidas na lista e já cadastradas ficam de fora, com aviso) + lista das 20 últimas cadastradas.
  - **`hdcx_mov` Vinculação e devolução:** filtros de situação, consórcio, pessoa e busca (nº da caixa ou nº do HD); cards clicáveis; abas **Caixas**
    (seleção em lote → "Vincular N a um responsável" / "Registrar devolução de N"; ações por linha; ✏️ corrigir/excluir só pendente) e **Por pessoa**
    (em execução, HDs, devolvidas, caixa mais antiga; clique filtra as caixas dela); export CSV. Responsável: perfis ativos, primeiro os do consórcio da caixa.
  - **`hdcx_bi` Análise:** filtros de período (30/90 dias, 12 meses, todo, datas), consórcio e agrupamento (dia/semana/mês; automático pelo tamanho do período).
    Indicadores (recebidas, vinculadas e devolvidas no período com HDs; tempo médio com a caixa; em execução hoje e há > 30 dias; pendentes hoje),
    **histórico no tempo** (colunas recebidas × vinculadas × devolvidas), **caixas em execução** no fim de cada período (linha), **quem mais recebeu**,
    **quem mais devolveu**, **tempo médio por pessoa**, **em execução por tempo** (0–7 / 8–15 / 16–30 / > 30 dias), tabela por pessoa e lista de
    movimentações (vinculações + devoluções) com export CSV. Tudo calculado no app sobre `app_hdcx_listar` (datas `cad_em`/`vinc_em`/`dev_em`, cada caixa
    é vinculada e devolvida uma vez só) — sem RPC nova. Gráficos em SVG próprio com tooltip (`[data-tip]`); cores por entidade em `--hxc1/2/3`
    (azul = recebida/pendente, laranja = vinculada/em execução, verde-água = devolvida), com variante escura.
- **Banco** (schema `12 - retaguarda`, app-only, RLS sem policy): `hd_caixa` (status, `responsavel`, `vinculado_em/_por`, `devolvido_em/_por`,
  `devolucao_obs`, `criado_em/_por`; `unique(consorcio,numero)`) + `hd_caixa_evento` (log cadastro/vinculo/devolucao/edicao).
  RPCs: `app_hdcx_listar()`, `app_hdcx_pessoas()`, `app_hdcx_cadastrar(p_consorcio, p_itens jsonb [{num,ini,fim,obs}])` → `{ins, dup[]}` (até 5.000),
  `app_hdcx_vincular(p_ids bigint[], p_responsavel uuid)` (recusa se alguma não estiver disponível), `app_hdcx_devolver(p_ids bigint[], p_obs)`
  (recusa se alguma não estiver em execução), `app_hdcx_editar(...)`, `app_hdcx_excluir(p_id)`.
- **Carga da COPASA (2026-11-18):** planilha "BANCO - HD" (aba Export, 1 linha por HD com `ID_CAIXA` e `DESTINO_LOC`) → 100 caixas (50 por consórcio,
  1.000 HDs) carregadas direto no banco depois de apagar as 4 caixas de teste. Colunas novas `qtd_hd` e `hds text[]` (`docs/migracao_hd_caixas_lista_hds.sql`):
  **19 caixas de Betim (A25HX…) têm HDs fora de sequência** (obs "HDs não sequenciais na caixa"), então o app usa `qtd`/`hds` quando existem
  (quantidade, busca por HD, lista no hover da faixa e coluna "HDs da caixa" no CSV, sw v419) e só calcula pela faixa no cadastro manual.
  Corrigir a faixa na tela zera `qtd_hd`/`hds`.
- **Cuidados:** os HDs são guardados em maiúsculas; a caixa não registra quais HDs foram instalados (só a faixa recebida). Testado com rollback no banco
  e num harness local com as RPCs simuladas — falta QA logado.

## 22. RH — hub `rh` (Meus colaboradores · Carga RH · Validação gestor · Análise) — schema `"18 - rh"` · `docs/migracao_rh_ponto_carga.sql` + `docs/migracao_rh_ponto_validacao.sql` (2026-11-13, sw v397; migrações aplicadas em 13/11/2026)

Card **👥 RH** na home › **🧰 Suporte** (`#homeRh`, sw v402 — saiu de "Em desenvolvimento" a pedido do usuário em 14/11/2026),
visível só para quem tem o **módulo** liberado. **Acesso por tela** (`docs/migracao_rh_acessos_telas.sql`):
- **⚙️ do hub (só admin) → tela `rh_acesso` ("RH · Acessos")**: tabela pessoa × **Módulo RH · Meus colaboradores · Carga RH ·
  Validação gestor · Análise do ponto** (chips Com acesso / Aprovadores / Todos + busca). Marcar uma tela já libera o módulo; tirar o
  módulo tira todas (pede confirmação). "Meus colaboradores" só pode ser marcado para aprovador. Admin = sempre tudo.
- **Banco:** `perfil.rh_telas text[]` ⊂ {modulo, colab, val, analise}; a **Carga RH continua em `perfil.rh_acesso`** (= "visão RH":
  carrega, vê todos na Validação/Análise e valida/devolve). Helper **`public.rh_tela(uid, tela)`** (admin | ativo + 'modulo' + a tela;
  'carga' = rh_acesso). RPCs `app_rh_acesso_listar` (devolve `telas`, `aprovador`, `rh`) e **`app_rh_tela_set(uuid, tela, on)`**
  (admin-only); `app_rh_acesso_set` antigo continua no banco, sem uso. `app_me` devolve **`rh_telas`** (admin = todas).
- **Gates:** front `rhTela(t)` em cada tela (`rhInit`, `rh_carga`, `rhvInit`, `rhanInit`); banco confere de novo:
  `app_rh_val_lista`/`_tratar` exigem `rh_tela('val')`, `app_rh_val_rh` exige Carga RH + `val`, `app_rh_analise` exige `rh_tela('analise')`.
  O **escopo dos dados não mudou**: aprovador vê só a equipe (Aprovador 1/2), Carga RH vê todos.
- **Seed (14/11/2026):** quem já usava o RH (dev_acesso + aprovador) ficou com módulo + Meus colaboradores + Validação + Análise
  (Amanda, Yasmin, Heron, João Momonuki); ninguém tinha Carga RH.
- **📇 Meus colaboradores** solto em Suporte (`#homeMeusColab`) só aparece para o aprovador que **não** tem essa tela no RH.

O hub (`rhInit`) mostra só os cards liberados: **📇 Meus colaboradores** (tela `meus_colab`, §12, com "‹ RH"; precisa ser aprovador),
**📥 Carga RH** (`rh_carga`), **✅ Validação gestor** (`rh_val`, §22.2) e **📊 Análise do ponto** (`rh_analise`, §22.3) e, desde a v665, **🏢 Estrutura Organizacional** (`estrutura`, §25; `#rhBtnEstr`, gate `orgPode()`, fora da ⚙️ do RH).

### 22.1 Carga RH — tela `rh_carga` · `// ---------- CARGA RH`
Base **única** de horas a partir do **"Relatório de Ponto do Funcionário" do DIMEP Kairos (PDF)**, um por consórcio.
- **Excel do Kairos (formato preferido desde 13/11/2026)** — `rhParseXls`: o "relatorio_ponto_funcionario…xls" é uma **página HTML
  salva como .xls** (sem biblioteca: lido como texto, um bloco por funcionário a partir de "Nome:"). Confere a ordem dos 12 cabeçalhos
  da tabela (layout mudou → recusa) e o CNPJ único no arquivo; devolve **o mesmo JSON do PDF** (nenhuma RPC muda).
  - **O Excel não traz a data de emissão.** Vale a **data/hora do arquivo** (`File.lastModified` = quando foi baixado do Kairos),
    gravada no nome do objeto no bucket (`<dia>/<uuid>_e<AAAAMMDDhhmm>_<nome>.xls`) para o ↻ Reprocessar (`rhDoCarimbo`). Por isso o
    arquivo deve ser enviado como baixou (copiar/editar muda a data). Dias **depois** dessa data ficam de fora (o Excel traz o mês
    inteiro, com o futuro em branco).
  - O Kairos exporta **20 funcionários por arquivo** (paginação da tela). Vários arquivos do mesmo consórcio se somam na base única
    sem duplicar: cada funcionário × dia é independente.
  - Conferido em 13/11/2026 contra o PDF do mesmo dia: dias sobrepostos idênticos (mesmo hash → "iguais"). A única diferença foi o
    13/11, completado no Excel, que é posterior. Bucket aceita `application/vnd.ms-excel` (`docs/migracao_rh_ponto_xls.sql`).
- **Leitura no navegador (PDF):** `rhParsePdf` (pdf.js 3.11.174 via `pjLoadPdfJs`, o mesmo de Projetos) lê cada página (1 funcionário por
  página; continuação na página seguinte é juntada pelo CPF): cabeçalho (empresa, CNPJ, emissão `dd/mm/aaaa - hh:mm` do topo, nome,
  matrícula, PIS, CPF, admissão, base de horas), linhas de dia (horário previsto, marcações, H.Trab, H.E., Ad.N., Ad.N.HE.N., C.Ponte,
  descontos `hh:mm Atraso|Falta|DSR`, banco de horas débito/crédito, justificativa) e rodapé (dias trabalhados, atrasos, faltas, DSR,
  saldos, HE por percentual). As colunas são **faixas fixas de x** (`RH_COLS`, página deitada, em pt); antes de ler, o cabeçalho da
  tabela é conferido (`RH_HDR`) — se o Kairos mudar o layout, o PDF é **recusado** ("o layout do relatório mudou"), nunca gravado com
  coluna trocada. Conferido com os relatórios de 08–13/11/2026: AI 51 funcionários / 304 dias / HE 222:56; EH 43 / 254 / 290:22
  (bate com a análise manual).
- **Recarga do mesmo período = igual às Encerradas do SIGOS** (decisão do usuário, 14/11/2026): o que já está no banco é
  **desconsiderado**; entram só **datas novas** e dias com **informação nova** (alterados no Kairos → atualiza, versão anterior em
  `ponto_dia_hist`). Já era a regra do `app_rh_ponto_processar` (dia igual = só atualiza emissão/parcial); a tela passou a mostrar
  "N dias novos · N com informação nova · N já estavam no banco — desconsiderados" (sw v399). Teste com rollback: o mesmo Excel
  com emissão posterior → 0 novos / 0 alterados / 260 desconsiderados; + 1 dia novo e 1 correção → 1 novo, 1 alterado, 259
  desconsiderados.
- **Fluxo** (um arquivo de cada vez; `rhLerArquivo` escolhe Excel ou PDF pela extensão): sha256 → `app_rh_ponto_checar(sha)` (mesmo PDF já carregado com sucesso → "♻️ Já carregado em …",
  nada sobe) → lê o PDF → upload no bucket **privado `rh-ponto`** (`<AAAA-MM-DD>/<uuid>_<nome>.pdf`, só PDF ≤ 20 MB, sem update/delete
  = prova da carga) → `app_rh_registrar(path, nome, tamanho, sha)` → `app_rh_ponto_processar(arquivo, dados)`. Falha depois do registro
  → `app_rh_falha`; **↻ Reprocessar** em Últimas cargas baixa o PDF do bucket, lê de novo e reenvia com o mesmo `arquivo_id`.
- **Regras (no SQL, `app_rh_ponto_processar`):**
  - Empresa pelo **CNPJ** → consórcio pelo de-para `"18 - rh".empresa` (AI 66.149.888/0001-37 = ZA1004; EH 66.475.418/0001-63 =
    ZA0200). CNPJ fora do de-para → arquivo recusado, banco intacto.
  - **Funcionário = CNPJ + CPF** (`funcionario`, único). `perfil_id` casado pelo CPF com `public.perfil` (só dígitos, 11 com zero à
    esquerda) → o **gestor** de cada um, na validação, será o Aprovador 1/2 desse perfil. Quem não casa aparece em "sem usuário no
    AcquaHub" no painel (em 13/11/2026: 6 dos 94).
  - **Base única = `ponto_dia` (PK funcionário × data).** Relatórios com períodos sobrepostos: o dia fica com o **emitido por último**
    (`emitido_em`). Relatório mais antigo que o gravado para aquele dia → o dia não muda (conta em `dias_antigos`). Mesmo conteúdo →
    `dias_iguais` (só atualiza emissão/arquivo/parcial). Conteúdo diferente → a versão anterior vai para **`ponto_dia_hist`** e `versao`
    sobe (`dias_alterados`) — é o rastro que a RH vai usar para conferir as correções feitas no Kairos depois da validação do gestor.
  - `hash` do dia = md5 do conteúdo (horário, marcações, rendimentos, descontos, BH, justificativa) — não da carga.
  - **`parcial`** = dia ≥ data da emissão (relatório tirado no meio do expediente: batidas incompletas). A próxima carga completa o dia.
  - Mesmo sha256 que chegue ao banco mesmo assim → processa (tudo "igual") e grava **aviso** "idêntico ao já carregado em …".
  - Nunca levanta erro de validação: grava `status='erro'` + mensagem; erro inesperado na gravação desfaz só os dados (subbloco).
    Cargas serializadas por `pg_advisory_xact_lock('rh:ponto')`.
- **Tela:** campo único (seletor `multiple` ou arrastar), fila da sessão com o resumo de cada PDF (empresa · ZA · funcionários · período;
  novos / alterados / iguais / ignorados), **No banco agora** (`app_rh_painel`: por empresa — funcionários, dias, parciais, período,
  última emissão e a lista recolhível de quem não casou com usuário) e **Últimas cargas** (`app_rh_cargas_listar(40)`). Prefixo `rhc*`/`RH_*`.

**Banco (`"18 - rh"`, app-only, RLS sem policy, acesso só por RPC definer):** `empresa` (de-para CNPJ → ZA), `arquivo` (log de cargas,
nunca apaga: path, sha256, CNPJ, ZA, emissão, período, contagens, status/erro/aviso), `funcionario`, `ponto_dia` (marcações `text[]`,
minutos em `*_min`, `descontos` jsonb + `atraso_min`/`falta_min`/`dsr_min` somados, `parcial`, `versao`, `hash`), `ponto_dia_hist`,
`ponto_resumo` (rodapé por carga × funcionário: HE por percentual, saldos). Helper `public.rh_pode_carregar(uid)` = admin ou
`perfil.rh_acesso` (ativo) — usado nas RPCs e nas policies do bucket. `app_me` devolve `rh_acesso`.

**Cuidados:**
- **LGPD:** CPF e PIS ficam só no schema 18 (app-only); a tela não mostra CPF. Sem acesso GIS/BI por enquanto — se for ao BI, criar
  view curada sem CPF/PIS.
- O almoço da Águas Integradas vem **sempre 12:00/13:00** (pré-assinalado no Kairos) e o da Eficiência Hídrica quase sempre não vem
  (2 batidas, sem desconto do intervalo) — é dado do relógio, não erro de leitura; a tela de inconsistências vai tratar isso.
- Coluna nova no relatório / mudança de posição → `RH_HDR` recusa o PDF; ajustar `RH_COLS`/`RH_HDR` com um PDF novo de referência.
- O período do PDF é o que o RH exportou: em 13/11/2026 o zip "01 a 13/11" trazia só 08–13/11.

### 22.2 Validação gestor — tela `rh_val` · `// ---------- RH · VALIDAÇÃO GESTOR` · `docs/migracao_rh_ponto_validacao.sql`
Lista os **dias estranhos** do ponto para o gestor dizer o que aconteceu; a RH faz a 2ª validação depois de corrigir no Kairos.
- **Quem vê:** `"18 - rh".func_visiveis(uid)` — RH (`rh_pode_carregar`) e admin veem todos; o aprovador vê os funcionários cujo perfil
  (casado pelo CPF) o tem como **Aprovador 1 ou 2**. Funcionário sem usuário no app só aparece para a RH.
- **Inconsistências** (`"18 - rh".inconsistencias(ini, fim)`, dias `parcial` ficam fora):
  `marc_impar` (nº ímpar de batidas) · `sem_intervalo` (2 batidas e jornada > 6h — almoço não descontado) · `falta` (dia previsto sem
  batida e sem justificativa) · `falta_pos_deslig` (falta depois de um dia com justificativa de desligamento) · `atraso` (≥ 15 min) ·
  `he_excesso` (HE > 2h no dia) · `trab_descanso` (batida em dia de folga/DSR) · `interjornada` (< 11h entre a última batida do dia
  anterior e a primeira do dia; devolve `interjornada_min`).
- **Ação do gestor** (`app_rh_val_tratar(funcionário, data, ação, marcações, motivo, obs)`): **ajustar** (marcações corretas em pares
  entrada/saída, HH:MM em ordem crescente) · **falta** (faltou / não trabalhou) · **justificar** (motivo obrigatório da lista
  `RH_MOTIVOS` + obs) · **ok** (está correto). Grava `tratativa` (PK funcionário × dia, `status='tratado'`, `versao_dia` = versão do
  `ponto_dia` no momento) e o evento em `tratativa_evento` (log append-only). Pode refazer enquanto não for validado.
- **RH** (`app_rh_val_rh(funcionário, data, validar, obs)`, só `rh_pode_carregar`): **✓ Corrigido no Kairos** → `validado` (travado)
  ou **Devolver** com observação obrigatória → `devolvido` (volta para "A tratar" do gestor, com a observação em vermelho).
- **Conferência com o Kairos:** `app_rh_val_lista` devolve `kairos_atualizado` (chegou carga nova do dia depois da tratativa:
  `versao` > `versao_dia`) e `kairos_bate` (ajustar → marcações iguais às do gestor; falta → falta lançada; justificar de falta →
  falta zerada). A tela mostra "✓ o Kairos já reflete" / "⚠ chegou relatório novo mas ainda não reflete" / "aguardando nova carga".
- **Tela:** período (padrão últimos 30 dias, máx. 3 meses), chips **A tratar / Aguardando RH / Validados / Todos**, chips de consórcio,
  filtro por **gestor** (Aprovador 1 ou 2 do colaborador; "Sem gestor no app" = sem usuário/aprovador, sw v399), filtro por inconsistência
  e busca. **Tabela compacta** (sw v399; refeita na v400): uma **faixa por colaborador** (nome, sigla, matrícula, gestores, nº de dias)
  e, abaixo, **1 linha por dia, todas da mesma altura** (sem quebra) — Data · Inconsistência · Batidas em pares (com a justificativa
  do Kairos) · Horário previsto · H.trab · HE · Falta · Atraso · Situação + botão na mesma célula (tratativa do gestor,
  devolução/validação da RH e conferência com o Kairos aparecem logo abaixo). O formulário abre numa
  linha logo abaixo. **Só aparecem os dias com inconsistência** — dias corretos, folgas/DSR e dias parciais ficam fora (na 1ª carga
  real, 01–13/11: 257 dias com inconsistência de 520; 61 dias trabalhados sem nada, 157 de folga/DSR/feriado, 40 parciais). Prefixo `rhv*`/`RH_TIPOS`/`RH_ACOES`/`RH_MOTIVOS`.
- **📅 Todo o período** (sw v410, `docs/migracao_rh_val_todo_periodo.sql`): 5º chip, depois de A tratar / Aguardando RH / Validados /
  **Todas inconsistências** (ex-"Todos"). Mostra **todos os dias de ponto** dos colaboradores que o gestor vê, com ou sem inconsistência,
  para ver o histórico inteiro de uma pessoa (use a busca). Dia sem inconsistência aparece com o selo cinza "Sem inconsistência" e
  **sem botão Tratar**; dia parcial sem inconsistência mostra "dia parcial". A tela chama `app_rh_val_lista(ini, fim, p_todos => true)`
  (cada item traz `inc` = tem inconsistência, e `parcial`) e filtra no navegador: as 4 primeiras abas e as contagens de gestor/consórcio
  só olham `inc`. Sem `p_todos` a RPC devolve só os dias com inconsistência, como antes (compatível com a v409).
- **Ajuste com almoço + números validados** (sw v411, `docs/migracao_rh_val_ajuste_calculo.sql`):
  - Ao abrir **Ajustar** num dia com menos batidas que o horário previsto (ex.: só entrada/saída, comum na EH), o formulário já vem
    com os pares completos: cada batida vai para um limite previsto (mantendo a ordem, menor distância) e o que falta — em geral o
    **almoço 12:00–13:00** — vem do texto de horário (`rhvSugMarc`), com o aviso "Completado pelo horário previsto … confira".
    Dia sem batida continua abrindo vazio.
  - **Almoço automático** (sw v413, `docs/migracao_rh_ajuste_almoco_auto.sql`, pedido do usuário 17/11/2026): o gestor informa **só
    entrada e saída** (pré-preenchidas pela sugestão acima); o almoço do horário previsto entra sozinho quando cabe inteiro entre as
    duas (`rhvAlmoco` no front, `"18 - rh".rh_ajuste_almoco` no servidor — a `app_rh_val_tratar` normaliza sempre, mesmo vindo de
    app em cache com 4 batidas). Os 3 ajustes já gravados sem almoço foram corrigidos (evento `almoco_auto` em `tratativa_evento`).
    Antes, o ajuste 06:46–17:00 contava o dia corrido (10:14 em vez de 9:14).
  - **Jornada que passa da meia-noite** (sw v572, `docs/migracao_rh_val_virada_fds.sql`, pedido do usuário 08/12/2026): saída
    **antes** da entrada = saída no dia seguinte (ex.: 08:00 → 02:00). As marcações seguem `text[] 'HH:MM'`; a virada é a única vez
    em que um horário é menor que o anterior (`rhSeq` no front, `app_rh_val_tratar` no servidor; 2 viradas ou jornada ≥ 24h são
    recusadas). `calc_marcacoes` e `marc_info` já somavam 1440 nesse ponto, então H.trab/HE/noturno/interjornada da Validação e da
    Análise saem certos. O almoço automático (`rh_ajuste_almoco`/`rhvAlmoco`) também considera a virada. Na tela, os horários do dia
    seguinte aparecem com "(+1)" (`rhMkTxt`, também no Excel). ⚠️ O Kairos grava a saída da madrugada como **1ª batida do dia
    seguinte** e os dois dias ficam com batida ímpar: no dia da entrada o Tratar sugere essa saída (+1); no dia seguinte sugere sem ela
    (regra: os dois dias ímpares e a 1ª batida do dia seguinte antes das 06:00).
  - **Dia sem inconsistência / folga trabalhada sem ponto** (mesma versão): na aba **Todo o período**, dia sem inconsistência ganha o
    botão **Ajustar** (só Ajustar ou Justificar). Quando o horário previsto não tem intervalo (Descanso Semanal, Compensado, Feriado),
    o gestor pode informar o **intervalo** (4 marcações; a `app_rh_val_tratar` mantém as 4 só quando o horário não tem intervalo).
    Depois de tratado, o dia entra nas abas A tratar/Aguardando RH/Validados e no Exportar (`rhvConta` = inconsistência **ou**
    tratativa), com a etiqueta "Incluído pelo gestor"; a tratativa fica com `tipos = '{}'`, então não conta no funil de
    inconsistências da Análise, mas o ajuste validado vale na aba Horas (HE 100% em DSR).
  - **Layout** (sw v573, pedido do usuário 08/12/2026: a coluna Situação saía cortada à direita). Cabeçalho em 3 linhas: período +
    consórcio + **Exportar** (à direita) / abas de situação / gestor, inconsistência e busca. A tabela (`.rhv-tv`, só nesta tela —
    `.rhv-t` também é usada em RH · Acessos) tem `table-layout:fixed` com `<colgroup>` (Data 88px, Inconsistência 16%, Batidas 21%,
    Horário 14%, números 58px, Situação = o resto) e `min-width:1100px`, que rola de lado dentro da caixa só em tela estreita. Texto
    quebra dentro da coluna, mas cada par de batidas e cada período do horário (`.pr`) não quebra no meio. Na Situação ficam a etiqueta
    à esquerda e os botões juntos à direita (`.bs`). Dia sem inconsistência não tem etiqueta. O Ajustar dele é discreto (`.lk`) e só
    ganha destaque no hover. Folga/descanso sem batida fica esmaecido (`tr.fl`).
  - Depois que a RH **valida** um ajuste, a linha mostra as **batidas ajustadas** com o selo verde "✓ validado" (as do Kairos ficam
    riscadas embaixo) e **H.trab / HE / Falta / Atraso recalculados** com elas, em verde (o valor do Kairos fica no tooltip). Quando
    uma carga nova do Kairos substitui o dia **sem** trazer as batidas validadas, os números validados continuam valendo. Quando a carga
    **traz as mesmas batidas** (`kairos_bate`), valem os do Kairos, que é a informação oficial (decisão do usuário, 17/11/2026).
  - Cálculo: `"18 - rh".calc_marcacoes(horário, marcações)` → `{htrab, he, atraso, falta, prev}`, devolvido em `trat.calc` só para
    `acao='ajustar'`. Regra (calibrada contra o Kairos: bate 100% do H.trab e da falta, ~93% da HE e ~97% do atraso nos dias de 4
    batidas): HE = trabalhado fora do previsto, atraso = previsto não trabalhado; tolerância CLT de 5 min por marcação / 10 min no dia,
    separada para HE e atraso (passou, conta tudo); sem batida = falta do previsto inteiro; dia sem horário = tudo HE. É uma
    estimativa do app; desde a sw v412 a **Análise do ponto também usa esses números** (§22.3).
- **Rastro da inconsistência corrigida** (sw v412, `docs/migracao_rh_pipeline_inconsistencias.sql`): dia que teve inconsistência e
  tratativa e que o Kairos já corrigiu (não acusa mais nada) continua na lista (`inc` = true, `corrigido` = true, tipos guardados em
  `tratativa.tipos`), com o selo "✓ corrigida no Kairos" — fica nas abas Validados / Todas inconsistências.
- **Desligamento vale para os dias seguintes** (sw v412, `docs/migracao_rh_desligamento_propaga.sql`): o 1º dia que o gestor justifica
  com o motivo **"Desligado da empresa"** vira a origem, e todo dia com inconsistência **depois** dele, do mesmo colaborador, recebe a
  mesma tratativa automaticamente (`tratativa.auto_de` = data da origem, obs "Desligado desde dd/mm/aaaa (automático)").
  - Os automáticos **seguem a situação da origem**: aguardando RH, validado (mesma RH/data) ou devolvido. A RH valida ou devolve **só a
    origem**: `app_rh_val_rh` recusa um dia automático, e a tela esconde Validar/Devolver nele e mostra "↳ segue o dia dd/mm".
  - Dias que chegarem em cargas futuras entram sozinhos: gatilho `trg_arquivo_deslig` quando `"18 - rh".arquivo.status` vira `ok`. O
    gatilho fica no arquivo, não em `ponto_dia`, porque o processamento grava dia a dia num loop.
  - Dia tratado à mão não é tocado. Refazer um dia automático o torna manual. Se o gestor informar um dia anterior, a origem passa para
    ele. Se a origem deixar de ser desligamento, os automáticos dela são apagados.
  - Tudo em `"18 - rh".rh_deslig_sync(funcionário)` (sem grant; chamada por `app_rh_val_tratar`, que devolve `auto` = nº de dias
    preenchidos para o aviso, por `app_rh_val_rh` e pelo gatilho).
- **⭳ Exportar (Excel)** (sw v529, 2026-12-02, só front, pedido do usuário; **popup** desde a sw v530): o botão ao lado da busca abre um
  **popup** (`#rhvExp` com a classe global `.pltsh` — folha de baixo no celular, centralizado no desktop; fecha no ✕, em Cancelar, clicando
  fora ou com Esc; funções `rhvExp*`) com **período próprio** (padrão = o da tela; máx. 3 meses, como a RPC), **categorias em seleção
  múltipla** — A tratar (inclui os devolvidos) / Aguardando RH / Validados / Todas inconsistências / Todo o período; a planilha leva a
  **união** das marcadas (`rhvExpNaCat`) — e a opção **"Aplicar os filtros da tela"** (consórcio, gestor, inconsistência, busca; ligada por
  padrão). Usa a mesma `app_rh_val_lista(p_todos => true)` (reaproveita `rhvDados` quando o período é o da tela), então cada um exporta só
  a equipe que vê. O .xlsx (ExcelJS via `excelJsLib`) tem **uma aba só, "Revisão por dia"** (sw v530: saíram as abas Resumo e Legenda, a
  pedido do usuário): 1 linha por dia, ordenada por colaborador e data, com autofiltro e cabeçalho congelado, em 6 blocos coloridos —
  Colaborador (nome, matrícula, empresa, consórcio, Aprovador 1/2) · Dia (data, dia, **situação colorida**, inconsistências — com o
  descanso < 11h e "corrigida no Kairos" —, horário previsto) · Ponto no Kairos (batidas em pares, justificativa, H.trab/HE/Falta/Atraso
  em `[h]:mm`, dia parcial) · Tratativa do gestor (ação, entrada/saída informadas com o almoço, motivo, observação, quem/quando, "segue o
  desligamento de") · RH (quem validou/devolveu e quando, o que pediu na devolução, "Kairos já reflete?") · Valores com o ajuste validado
  (só quando a tela mostra os números recalculados).

### 22.3 Análise do ponto — tela `rh_analise` · `// ---------- RH · ANÁLISE DO PONTO`
`app_rh_analise(ini, fim, consórcio, área, funcionário)` (máx. 1 ano) sobre `ponto_dia` + inconsistências. **Desde 2026-11-17 (sw v410,
`docs/migracao_rh_val_todo_periodo.sql`) quem tem a tela `analise` vê todos os colaboradores de todas as áreas** (antes: aprovador só a
equipe, via `func_visiveis`); a Validação gestor continua só com a equipe.
**Duas telas em abas (2026-11-19, sw v434, padrão das abas do BI QSMS — `#rhanNav`, `rhanAba`, só front):** **⏱️ Horas** (padrão) = visão
consolidada das horas — cartões Horas trabalhadas (× previstas) / Absenteísmo / % HE / Pontualidade, mini-indicadores (dias de falta, HE>2h,
descanso<11h, sem intervalo, adicional noturno — refeita na sw v441, ver abaixo), Por área com colunas de horas (ordenada por H.trab), HE por dia + horas de falta por dia,
por consórcio, interjornada e ranking por H.trab/HE/absenteísmo/faltas/atraso; **🛠️ Tratamento das inconsistências** = % não tratadas (sem a
barra/legenda dentro do cartão, retiradas a pedido), conformidade, em aberto, funil do pipeline, Por área (inconsistências), por tipo × por
gestor, inconsistências por dia e ranking A tratar/Inconsist.; o atalho "Abrir a Validação gestor" só aparece nesta aba. Mesma RPC e filtros.
**Gráficos e blocos (2026-11-19, sw v435, só front):** HE, falta e inconsistências no tempo viraram SVG no padrão do BI QSMS (`rhanColChart`):
grade com eixo em horas/quantidade, eixo de datas dd/mm com dias seguidos (fim de semana sombreado), Mês|Dia e drill-down ao clicar no mês
(`rhanTG`, `rhanChaves`); nas inconsistências, a parte vermelha da coluna é o que ainda está a tratar. A tabela **Por consórcio saiu** (a divisão
AI × EH já está no filtro) e deu lugar a **Quem concentra as horas extras / as faltas** (Pareto sobre `func`: quantas pessoas somam metade do total,
% dos 10 primeiros, top 10 clicável para filtrar a pessoa). O **Descanso < 11h** ficou na linha inteira, agrupado por pessoa (reincidência primeiro,
menor descanso, dias em chips; < 10h em vermelho; 10 primeiros + Mostrar todas).
**⏱️ Horas recalculada no navegador + HE por tipo + DSR + conformidade CLT (2026-11-20, sw v441, `docs/migracao_rh_analise_clt.sql` — só
acrescenta `"18 - rh".marc_info(text[])` e `public.app_rh_ponto_dias(ini, fim, consórcio)`; nenhuma RPC existente mudou; APLICADA 20/11):**
- **Base dia a dia:** `app_rh_ponto_dias` devolve `cols` + `dias` (1 array por colaborador × dia, com o ajuste validado pela RH valendo enquanto o
  Kairos não refletir — mesma regra da `app_rh_analise`), `funcs` (área/gestor) e `kairos_he` (como o Kairos classificou a HE no resumo de cada
  relatório). Busca só quando muda período/consórcio (`rhanDiasKey`); a aba Horas inteira (`rhanHoras`) é calculada no front.
- **Filtros cruzados (`rhanX`, `rhanRows(excl)`, `RHAN_DIM`):** clicar em barra (dia no gráfico em modo Dia, dia da semana, faixa de HE, tipo de dia),
  cartão (tipo de HE, regras do DSR), linha da tabela CLT, área ou pessoa vira filtro; chips no topo (`.rhan-fx`) tiram um a um ou tudo. Cada quadro
  ignora o próprio filtro e destaca o escolhido (o resto esmaece). Área/colaborador seguem nos selects (agora na mesma linha do período,
  `#rhanArea,#rhanFunc{flex:1 1 200px;max-width:340px}`) e refazem a aba Horas na hora; a `app_rh_analise` recarrega por baixo só p/ a aba Tratamento.
- **Tipo de HE = regra do Kairos** (conferida com o resumo 01–17/11, bate 100%): **100%** no "Descanso Semanal" (sábado de folga e domingo) e
  "Feriado"; **60%** no dia útil e no "Compensado". **Noturna** = parte da HE entre 22h e 5h, pelas batidas (`marc_info.not`), já contida nas outras.
  Tipo do dia `td`: U útil · C compensado · S sábado de folga (descanso sem `dsr_min`) · D DSR (domingo ou `dsr_min` > 0) · F feriado.
  Indicadores: HE 60%/100%/noturna (clicáveis), custo em horas normais (60% ×1,6 + 100% ×2 + noturna ×0,2), HE habitual (% dos dias trabalhados
  com HE), média por pessoa e por dia, maior HE num dia, horas noturnas e horas noturnas a pagar (hora de 52min30s); HE por dia (vermelho = 100%),
  por dia da semana, por faixa diária e por tipo de dia; Pareto de HE e de HE 100%; ranking com HE 60%/100%/noturna e "Irreg. CLT".
- **DSR** (semanas seg–dom completas, sem dia parcial): houve DSR (≥ 1 dia inteiro sem trabalho e sem falta), DSR respeitado (folga + sem 7 dias
  seguidos + descanso ≥ 35h), semanas sem folga, folga com descanso < 35h, folga no domingo, domingos/feriados trabalhados, semanas com falta sem
  justificativa (DSR descontável) e a lista das semanas com problema. `seq` = dias trabalhados seguidos (olha 13 dias antes do início); `ds` =
  descanso desde a última saída quando houve ≥ 1 dia inteiro sem trabalho.
- **Conformidade CLT (`RHAN_CLT`)**, dia a dia: graves (entram no cartão "Conformidade CLT" = dias trabalhados sem nenhuma) — HE > 2h (art. 59),
  jornada > 10h, intervalo < 1h em jornada > 6h (art. 71 §4º), sem pausa de 15 min em 4–6h (§1º), interjornada < 11h (art. 66/OJ 355), 7º dia
  seguido (art. 67/OJ 410), folga < 35h (Súmula 110), batida ímpar (art. 74 §2º/Súmula 338); informativas — HE habitual em semana compensada
  (Súmula 85 IV: quem tem sábado de folga e HE em ≥ metade dos dias úteis), trabalho em DSR/feriado (Súmula 146), trabalho noturno (art. 73),
  falta sem justificativa (Lei 605/49 art. 6º). Abaixo, **Achados na configuração do ponto** a partir do `kairos_he` e das batidas: mesmo período
  com HE a 50% num relatório e 60% em outro; "Folga Trabalhada" fora dos percentuais; adicional noturno vazio no relatório diário; dias > 6h
  com só 2 batidas (o Kairos conta o almoço como trabalhado → intervalo não concedido ou HE inflada em até 1h/dia).
- Cuidados: `adn_min` do `ponto_dia` vem sempre vazio do Kairos — não usar; o noturno sai das batidas. A conformidade e os números da aba Horas
  usam o H.trab/HE do Kairos (ou do ajuste validado), não recalculam a jornada.
Refeita em estilo BI na sw v400 (`docs/migracao_rh_analise_area.sql`):
- **Filtros numa linha:** período (campos estreitos) · consórcio · **área** (`perfil.area` do colaborador via `funcionario.perfil_id`;
  sem perfil/área = "Sem área"). A lista de áreas vem do banco (`areas`) sem o próprio filtro; clicar numa linha da tabela "Por área" filtra.
  · **Números validados** (sw v412, `docs/migracao_rh_analise_validados.sql` + `docs/migracao_rh_pipeline_inconsistencias.sql`): dia com
  ajuste de batidas validado pela RH usa as marcações do gestor e H.trab/HE/Atraso/Falta de `calc_marcacoes` **enquanto o Kairos não
  refletir o ajuste** (`tv.marcacoes is distinct from pd.marcacoes`); refletiu, valem os números do Kairos (oficial). CTE `d0`→`d`;
  `tot.dias_ajuste_val` aparece no cabeçalho como "✓ N dia(s) com ajuste validado".
  · **Pipeline das inconsistências** (sw v412): o universo das inconsistências = as que o Kairos acusa hoje + as **corrigidas no Kairos**
  (tratativa com `tipos` num dia que o Kairos não acusa mais; situação `corr`, CTE `inc0`). Cada dia está numa etapa: **a tratar** →
  **aguardando RH** → **validada (aguarda o Kairos)** → **corrigida no Kairos**. Abaixo dos KPIs, o **funil "Pipeline das inconsistências"** (sw v414,
  substituiu os 5 cartões da v412) tem uma barra horizontal centralizada por etapa — Identificadas → Tratadas pelo gestor → Validadas
  pela RH → Corrigidas no Kairos — com largura = quantas **chegaram** à etapa (∝ identificadas, nº e % à direita); a parte colorida é o
  que **parou** nela (a tratar / aguardando RH / aguardando Kairos / corrigidas) e a cinza o que seguiu adiante. Só front, sem RPC nova.
  As barras (destaque, por tipo, por gestor) têm as 4 cores. `tratativas.corrigidas`, `corr` em `por_area`/`por_gestor`/`por_dia`/
  `inc_st`/`func`. **Conformidade** = dias avaliados sem inconsistência **em aberto** (a corrigida conta como conforme); "Dias c/
  inconsist." e os tipos contam as identificadas (com as corrigidas); a tabela Por área ganhou a coluna Corrigidas. Inconsistência que
  some sem nunca ter sido tratada não tem tratativa e não entra no rastro.
  · **colaborador** (sw v410): `p_funcionario` recalcula todos os indicadores para uma pessoa só; a lista (`funcs`) traz quem tem ponto no
  período, já com consórcio + área aplicados. Clicar num nome do ranking "Por colaborador" também filtra; "✕ limpar" no cabeçalho volta.
- **KPIs estratégicos** (com selo ok / atenção / crítico — só visual):
  - **Inconsistências ainda não tratadas** (destaque): % dos dias com inconsistência sem tratativa do gestor (devolvido conta como
    não tratado) + barra empilhada a tratar / aguardando RH / validadas.
  - **Conformidade do ponto** = dias avaliados (não parciais) sem inconsistência ÷ dias avaliados (≥ 90% ok, ≥ 75% atenção).
  - **Absenteísmo** = minutos de falta ÷ minutos previstos (dias não parciais). Previsto = soma dos intervalos do texto de horário do
    Kairos (`"18 - rh".prev_min`: "07:00 - 12:00 | 13:00 - 17:00" = 9h; Descanso/Compensado/Feriado = 0) (≤ 3% ok, ≤ 6% atenção).
  - **Horas extras** = HE ÷ horas trabalhadas (≤ 5% ok, ≤ 10% atenção).
  - **Pontualidade** = dias trabalhados com jornada prevista sem atraso ÷ esses dias (≥ 95% ok, ≥ 85% atenção).
  - Linha de apoio: horas trabalhadas, dias de falta, dias HE > 2h, descansos < 11h, dias sem intervalo, adicional noturno.
- **Por área** (tabela): pessoas, dias com inconsistência, **% não tratada** (com barra), conformidade, absenteísmo, % HE,
  pontualidade, HE > 2h, descanso < 11h.
- **Inconsistências por tipo** e **Tratativa por gestor** (Aprovador 1, senão 2; "Sem gestor no app"): barras empilhadas pela situação
  da tratativa + % não tratada.
- **Inconsistências por dia** (vermelho = não tratadas) e **Horas extras por dia** (dois gráficos, um eixo cada), **por consórcio**,
  **descanso < 11h** e **ranking por colaborador** (área, a tratar, inconsistências, absenteísmo, HE, HE > 2h, descanso < 11h, faltas,
  atraso, H.trab — ordena no título da coluna; padrão = a tratar; 20 primeiros + "mostrar todos"). Prefixo `rhan*`.
- Na v400 as telas de Validação e Análise perderam o texto de descrição; datas + consórcio (+ situação, na Validação) ficam numa linha.
- **Largura (sw v401):** no computador (≥ 860 px) as duas telas usam a largura toda da janela, sem a coluna de 1040 px das outras telas (mesmo padrão de `sigos_abertas`), para a tabela da Validação caber inteira.

**Cuidado (17/11/2026):** `"18 - rh".calc_marcacoes(horário, NULL)` devolve um dia **sem batida** (falta = previsto), não NULL. Ao usar
num LEFT JOIN, chame só quando a linha existe (`case when tv.funcionario_id is not null then calc_marcacoes(...) end`). Esse erro deixou
a Análise com H.trab 0 em todos os dias por cerca de uma hora antes da correção. Nas migrações com `do $$ … replace(…) $$`, as marcas de
texto `$a$`/`$b$` fazem o MCP do Supabase falhar sem mensagem; use `$xa$`/`$xb$`.

**Banco da validação** (`docs/migracao_rh_ponto_validacao.sql`, roda **depois** da migração da carga): `tratativa`, `tratativa_evento`,
helpers `"18 - rh".hm`, `func_visiveis`, `inconsistencias`; RPCs `app_rh_val_lista`, `app_rh_val_tratar`, `app_rh_val_rh`,
`app_rh_analise` (definer, só `authenticated`; recriada com o parâmetro de área em `docs/migracao_rh_analise_area.sql`). Testado com rollback em 13/11/2026 com os relatórios de 08–13/11: 273 dias com
inconsistência (sem intervalo 136, HE > 2h 94, falta 55, atraso 55, batida ímpar 18, descanso < 11h 13, falta após desligamento 2).

**Ponto sem terceiros (2026-11-24, `docs/migracao_rh_sem_terceiros.sql`, aplicado em produção):** quem é terceiro (`perfil.modalidade = 'TERCEIRO'`, casado ao funcionário do Kairos pelo CPF em `funcionario.perfil_id`) fica fora de Análise, Horas, Validação e Gestão de pontos. Função `"18 - rh".rh_terceiro(perfil_id)`; `func_visiveis` e o join de `app_rh_analise`, `app_rh_ponto_dias` e `app_rh_val_lista` passam a filtrar. Os dados seguem gravados em `ponto_dia`. Sem perfil no app não dá para saber: continua aparecendo. Em 24/11/2026 nenhum dos 111 funcionários do ponto era terceiro (104 CLT e 7 admitidos em nov sem conta).

## 23. BI de Suprimentos + carga direta dos relatórios do SIENGE — `docs/migracao_sup_bi.sql` (2026-11-19, **PR-A: só banco**)

> **Tela retirada em 2026-12-28 (sw v689):** as páginas de BI descritas aqui foram para `public/bi.html` (§41 a §48). Cargas, banco e regras seguem valendo.

Decisão da usuária (19/11/2026): o Power BI deixa de existir; todo BI vira tela do AcquaHub e os relatórios externos são carregados direto no app.
Este é o 1º BI migrado depois do QSMS. O PR-A traz só o banco (função/tabelas/views novas, nada do app atual muda); a tela de carga (PR-B) e as páginas do BI (PR-C) vêm depois.

- **Regra de substituição (decidida pela usuária):** o relatório novo **substitui** o anterior. Painel de Compras e Vinculados substituem tudo; Mapa de Cotações (1 arquivo por obra) substitui só a obra que veio no arquivo. Nada é apagado até o arquivo novo chegar inteiro (`app_sup_carga_finalizar` troca numa transação). Arquivo sem linha das obras 430/440 é recusado e o banco fica como estava. Mesmo arquivo (sha256) só gera aviso.
- **Escopo:** só obras **430** (ZA1004 · Águas Integradas) e **440** (ZA0200 · Eficiência Hídrica).
- **Fluxo (o app lê o .xlsx no aparelho, o banco recebe linhas normalizadas em lotes):** `app_sup_carga_iniciar(tipo, nome, sha256)` → `app_sup_carga_lote(carga, linhas jsonb)` (N vezes) → `app_sup_carga_finalizar(carga, lidas, fora)`; erro → `app_sup_carga_falha`. Histórico em `app_sup_cargas_listar` (log `sup_carga`, nunca é apagado por falha de leitura).
- **Tabelas (app-only, RLS sem policy), schema `"9 - suprimentos"`:** `sup_carga`, `sup_painel_linha` (41 colunas do Painel, só as usadas), `sup_mapa_linha` (cotação × item × fornecedor, já "desdobrado" em 6 propostas), `sup_cotped_linha` (data da cotação de cada pedido).
- **Views (mesmas colunas e regras do modelo do Power BI):** `sup_bi_solicitacoes` (estágio do funil, backlog, aging/urgência, leads, fila do comprador, valor estimado), `sup_bi_cotacoes_itens`, `sup_bi_preco_ref`. Regras portadas: exclui SC Cancelada, item Reprovado e Pedido Cancelado; "Tem cotação" = obra + insumo normalizado (`sup_norm` = `fnNorm`); preço de referência = menor proposta ÷ qtd da cotação mais recente; valor estimado só até R$ 10 mi; valor evitado só com 2+ fornecedores e menor proposta ≤ R$ 10 mi. "Hoje" = BRT (`sup_bi_hoje()`; `set app.sup_hoje='AAAA-MM-DD'` fixa a data para conferir números antigos).
- **Tela do BI:** `app_sup_bi()` devolve as linhas das views (mesmo desenho do `app_sst_bi`) para o app calcular as medidas.
- **Acesso:** colunas novas `perfil.sup_bi_acesso` (vê o BI) e `perfil.sup_carga_acesso` (sobe relatórios); admin tem os dois. Quem tem cada acesso ainda precisa ser definido (gear no app no PR-B).
- **Validação:** leitores em JS (porta do Power Query) + SQL testados em PostgreSQL (PGlite) com os arquivos de 16/11/2026, `app.sup_hoje='2026-11-16'`: **2.265 linhas (ZA1004 1.004 / ZA0200 1.261) · 518 SCs · 1.352 em aberto · 666 críticos · R$ 2.326.438,24 faturado (228 NFs) · 382 cotações · 1.826 itens cotados** — todos iguais ao Power BI validado naquele dia. Testes de substituição: recarregar a Betim não mexe na Contagem; Painel repetido não duplica; arquivo vazio não altera nada; sem permissão é recusado.
**PR-B (2026-11-19, sw v431, `docs/migracao_sup_bi_acesso.sql`) — hub, carga e acesso no app** (código `spb*`; telas `sup_bi` / `sup_carga` / `sup_acesso`):
- **Card "📊 BI Suprimentos" na Home** (`homeSupBi`): aparece só para quem tem acesso (`app_sup_bi_acesso()` = `ver`/`carregar`/`admin`, 1 RPC cacheada por 5 min; **não mexe no `app_me`**).
- **Hub `sup_bi`:** lista os relatórios que estão no banco agora (tipo · obra · linhas · quando) e abre **Cargas** (quem sobe) e **Acesso** (admin). As páginas do BI vêm no PR-C.
- **Cargas `sup_carga`:** 3 campos (Painel de Compras · Mapa de Cotações · Cotações e Pedidos Vinculados). O .xlsx é lido no aparelho (SheetJS sob demanda, `getXLSX`), o **tipo é conferido pelo conteúdo** (`SPB_P.detectar`; arquivo no campo errado é recusado sem tocar no banco) e as linhas vão em lotes de 400 por `app_sup_carga_iniciar → _lote → _finalizar`; erro → `app_sup_carga_falha` limpa o que já tinha subido. Mapa aceita vários arquivos (um por obra), um de cada vez. Histórico em `app_sup_cargas_listar`.
- **Leitores `SPB_P` (`lerPainel/lerMapa/lerVinculados`):** porta do Power Query (`stgPainel`, `MapaBase/MapaLinhas`, `CotPedMap`); iguais ao leitor testado contra os arquivos de 16/11/2026 (2.673 linhas do Painel nas obras 430/440 · 3.168 + 2.753 propostas do Mapa · 1.417 itens dos Vinculados).
- **Atualizado em 27/11/2026 (sw v482, pedido da usuária):** a carga tem **4 campos, um por arquivo** — Painel, **Mapa ZA1004 (Contagem, obra 430)**, **Mapa ZA0200 (Betim, obra 440)** e Vinculados; mapa de outra obra é recusado. O campo **Estoque saiu da tela** (as páginas de Estoque do BI continuam, sem carga pela tela).
- **Acesso `sup_acesso` (admin):** duas caixas por pessoa — **Ver** e **Subir relatórios** (`app_sup_acesso_listar/_set`; subir inclui ver; admin tem os dois sempre).
**27/11/2026:** o **BI QSMS** (`sst_bi`) também aparece na tela BI (`gi`), para quem tem `ME.qsms`; continua no hub do QSMS.

**PR-C (2026-11-19, sw v432) — módulo "Gestão Integrada" + BI de Suprimentos (6 páginas)** (telas `gi` / `sup_bi`; código `spb*`, reaproveita os componentes do BI QSMS `sb*`):
- **Atualizado em 19/11/2026 (sw v438, decisão do Sander):** o card da Home saiu; o hub `gi` virou o botão **📊 BI** em Auxiliar de Programação › Planejamento (voltar → Auxiliar). Texto original a seguir.
- **Decisão da usuária:** todos os BIs ficam num módulo novo, **Gestão Integrada** (card 📊 na Home, `homeGI`): **Gestão de Suprimentos** (pronto), Gestão de Frotas, Gestão de Pessoas, Gestão Financeira (cards "Em breve"; há mais áreas previstas). O hub de PR-B (`sup_bi`) virou a tela do BI; **Cargas do SIENGE** e **Acesso** passaram a ser botões no cabeçalho da Gestão de Suprimentos.
- **Gestão de Suprimentos (`sup_bi`):** abas = páginas do Power BI — Visão Gerencial, Mesa do Comprador, Cotações, SLA & Lead Time, Estimativa (Sem Pedido), Itens (detalhe). Uma chamada `app_sup_bi()` traz as linhas das views; as **medidas são calculadas no aparelho** (DAX portado: Em Aberto, Backlog Crítico, Valor Faturado por NF distinta, funil de 8 etapas, filas, medianas, concorrência/fonte única/valor evitado, estimativa por referência). Filtros por página como as segmentações do BI (Nº da SC com busca por prefixo e vários números, período da solicitação, obra, comprador, grupo, solicitante, estágio, nº da cotação, faixa de concorrência). Tabelas com **⬇ Excel** (exporta todas as linhas, não só as 300 mostradas). Resumo por obra → comprador é expansível. Faixa "Painel de Compras de dd/mm hh:mm · referência dd/mm/aaaa" mostra a idade dos dados.
- **Diferenças para o Power BI (de propósito):** o gráfico de linha mensal do SLA é de colunas agrupadas; as barras de valor estimado mostram R$; as 2 etapas de lead time sem fonte no SIENGE seguem só como nota.
- **Validação (arquivos de 16/11/2026, `app.sup_hoje='2026-11-16'`, PostgreSQL + as mesmas funções do app):** Visão Gerencial = 518 solicitações · 1.352 em aberto · 666 críticos · R$ 2.326.438,24 faturado (igual ao Power BI); Cotações = 382 cotações · concorrência média 2,5 · 22,7% fonte única; as 6 páginas renderizam com e sem filtros.
- **⚠ Valor evitado:** a regra do Power BI só protege a *menor proposta* (≤ R$ 10 mi), não o preço médio. A cotação **4862** (Serviços de obra, ZA1004) tem uma proposta com média de **R$ 468 mi** e sozinha responde por R$ 467 mi dos R$ 476,8 mi do cartão; sem ela o valor evitado é ≈ R$ 9 mi. É provável erro de digitação no SIENGE (como a cotação 4676). Regra mantida igual ao BI até a usuária decidir (ver MODULOS §23 PR-A).
**PR-D (2026-11-19, sw v433, `docs/migracao_sup_estoque.sql`) — Estoque dentro da Gestão de Suprimentos:**
- **Carga "Posições de Estoque Atual"** (4º campo da tela Cargas): 1 arquivo = 1 obra numa data (a obra e o horário vêm do cabeçalho e do rodapé do relatório; só 430/440). Reaproveita `app_sup_carga_iniciar/_lote/_finalizar/_falha` (agora com o tipo `estoque`; funções recriadas em `migracao_sup_estoque.sql`) + `app_sup_estoque_posicao` (cabeçalho). **Mesma obra no mesmo dia: a exportação nova substitui a anterior** (regra do BI); **dias diferentes ficam de histórico** e os números principais usam a posição **mais recente** de cada obra. Aviso se a soma dos itens difere do "Total da obra" do relatório.
  - **Relatório bruto por empresa (30/11/2026):** o SIENGE também emite sem a linha "Obra". Nesse caso a obra vem da empresa (11 → 430, 12 → 440) e o total é o "Total da empresa". É recusado: arquivo com mais de uma empresa, empresa diferente de 11/12 ou soma dos itens fora do total (tolerância de R$ 0,05 por item).
- **Tabelas:** `sup_estoque_posicao`, `sup_estoque_item` (app-only). **Views:** `sup_bi_estoque` (itens + Classe ABC por obra, participação, pendências, "Mais Recente"), `sup_bi_estoque_posicoes`. RPC `app_sup_bi_estoque()`.
- **Telas:** na Gestão de Suprimentos aparece o seletor **📦 Compras | 🏬 Estoque**. Estoque = 4 páginas do Power BI: Visão Geral (cartões, valor por consórcio, valor por família, matriz consórcio › grupo › família), Concentração e Obras (curva ABC, insumos nas duas obras com diferença de custo médio, valor por família AI × EH, top 10 insumos), Itens (detalhe + Excel) e Qualidade dos Dados (posições carregadas, diferença vs relatório, pendências). Filtros: consórcio, grupo, família, insumo (busca) e data da posição.
- **Validação (arquivos SIENGE de 26/10/2026, PostgreSQL + as mesmas funções do app):** R$ 352.695,10 · 363 itens (AI 173 / R$ 195.940,11; EH 190 / R$ 156.754,99) · 246 insumos · 117 nas duas obras · classe A 39 + 54 = 93 · diferença vs relatório R$ 0,01 por obra — tudo igual ao Power BI Estoque. Testes: reenviar a mesma obra no mesmo dia substitui; dia novo vira histórico e passa a ser o "mais recente".
- Os gráficos de valor em R$ (Estoque e Estimativa de Suprimentos) agora mostram centavos exatos (`spbBarMoney`).
**PR-E (2026-11-19, sw v434, `docs/migracao_frota_bi.sql`) — Gestão de Frotas (BI Frota do Power BI dentro do app):**
- **Fontes:** **veículos e máquinas = cadastro do app** (`"10 - Frotas".frota_veiculo` + vínculo ativo do condutor para colaborador/setor; sem carga); **4 arquivos de apoio carregados na tela** (o arquivo novo substitui o anterior do mesmo tipo): `Orcamento_Equipamentos.xlsx` (abas Orcamento + Areas, gerado do REV21 aba Locação), `De_Para_Equipamentos.xlsx` (abas DePara + Itens: descrição → item do orçamento → grupo), `Controle_Equipamentos_Leves.xlsx` e `Abastecimentos_Base.xlsx` (combustível do Ticket Log, gerado pelo script de consolidação). O tipo do arquivo é conferido pelo conteúdo.
- **Banco:** log `frota_bi_carga`; tabelas `frota_bi_orcamento/_area/_depara/_item_orc/_leve/_abast`; view `frota_bi_itens` (veículos + leves, item pelo de-para, situação hoje, pendências — mesma regra do modelo); RPCs `app_frota_carga_iniciar/_lote(tabela)/_finalizar/_falha`, `app_frota_cargas_listar`, `app_frota_bi`; funções `frota_chave` (fnChave), `frota_cc` ("04.002.009.002" → "4.2.9.2") e `frota_consorcio`. `app.frota_hoje` fixa a data para conferir números antigos.
- **Acesso:** `perfil.frota_bi_acesso` (ver) e `perfil.frota_carga_acesso` (subir arquivos); telas `frota_acesso` (admin, mesmo componente do Suprimentos, agora genérico) e `frota_carga`.
- **Tela `frota_bi` (Gestão de Frotas, dentro da Gestão Integrada):** Resumo, Orçado × Realizado (diferença por área, área › item, mês a mês −6/+18), Frota (ativos por locador, mobilizações × desmobilizações, itens) e Combustível (gasto/litros/preço por mês, 10 maiores postos e veículos) + Qualidade dos Dados (de-para a confirmar, itens sem de-para, pendências, que eram páginas ocultas). Medidas calculadas no aparelho (Ativos na data de referência, Orçado do mês, Aderência, Diferença com cores como no BI).
- **Validação (arquivos de apoio de 18/11/2026 + cadastro de veículos antigo como stand-in; `app.frota_hoje='2026-11-18'`):** orçado nov/26 = 177 (AI 93 / EH 84), pico 177, out/26 = 159; 34 equipamentos leves (24 ativos); combustível 317 linhas; 31 de-paras e 18 itens; as 5 páginas renderizam com e sem filtros e com mês futuro. **Os números de ativos dependem do cadastro real do app** (o stand-in tem só 42 veículos).

**PR-F (2026-11-19, sw v435, `docs/migracao_pessoas_bi.sql`) — Gestão de Pessoas (BI Headcount do Power BI dentro do app):**
- **Fontes (3 arquivos Excel carregados na tela `pessoas_carga`; o novo substitui o anterior do mesmo tipo):** `Base_Contratados.xlsx` (aba CONTRATADOS), `Base_Orcamento.xlsx` (aba ORÇAMENTO, 1 coluna por mês) e `De_Para_Cargo_Area.xlsx` (ÁREA + FUNÇÃO da folha → cargo do orçamento). O tipo é conferido pelo conteúdo. **CPF, matrícula e data de nascimento não são gravados.** O Ponto (HE, faltas, atestados) continua nas telas do RH.
- **Banco (schema `"18 - rh"`):** log `pes_bi_carga`; tabelas `pes_bi_contratado/_orcamento/_depara`; RPCs `app_pes_carga_iniciar/_lote/_finalizar/_falha`, `app_pes_cargas_listar`, `app_pes_bi`, acesso `app_pes_bi_acesso/_acesso_listar/_acesso_set` (`perfil.pes_bi_acesso` ver, `perfil.pes_carga_acesso` subir). As regras do Power Query rodam na consulta (`app_pes_bi`): de-para de cargo por área+função, mapa folha → Orçamento Aprovado (função `pes_cargo_final`, inclui motoristas: Recadastramento → MOTORISTA I, demais campo → AJUDANTE DE SANEAMENTO), MENOR APRENDIZ fora, Analista de RH "Ambos" → Contagem, Contagem → Águas Integradas, Betim → Eficiência Hídrica, Ambos = posição comum. `app.pes_hoje` fixa a data.
- **Tela `pessoas_bi`:** Visão Geral (orçado, realizado, gap, aderência, pico e gap até o pico; orçado × realizado por mês; gap por área e por cargo; tabelas), Pessoas (ativos por empresa/categoria/área/cargo, % feminino, liderança, lista), Rotatividade (admissões, desligamentos, headcount médio, turnover do mês e acumulado, mediana de tempo de casa, ≤30 dias, lista de desligados) e Qualidade dos Dados. Filtros: empresa, categoria, área, cargo, liderança e mês de referência. Medidas portadas do DAX no aparelho, inclusive o **Orçado Comum** (posição "Ambos": 1 na empresa de quem está contratado, 0,5/0,5 enquanto vaga) e o "admissão em branco conta em todos os meses" do modelo.
- **Validação contra o Power BI (cópia do Headcount v4 atualizada com os arquivos de 18/11/2026, consultas DAX; `app.pes_hoje='2026-11-18'`):** **0 divergências** em orçado e realizado de jul/26 a dez/27 (nov/26 = 180 × 109, pico 180 em nov/26–jan/27), por empresa (AI 99×65, EH 81×44), por categoria, liderança, 17 áreas e 15 cargos; admissões, desligamentos, headcount início/fim e turnover mês a mês (set/26 4,5%, out/26 17,3%, nov/26 5,9%), turnover acumulado 44,2% (25 desligamentos), mediana 43 dias, 9 com ≤30 dias, ativos 109 (21,1% feminino, 15 liderança). Contratados sem área ficam fora de Direto/Indireto (como no modelo).

**Consolidação (2026-11-19, sw v438):** os PRs #401, #403, #404, #405, #406 e #407 entraram juntos num PR só, sincronizado com o main.
- **Onde fica:** Auxiliar de Programação › 📅 Planejamento › **📊 BI** (tela `gi`). Saiu da Home.
- **Acesso:** quem tem `aux_acesso` (ou admin) vê os 3 BIs; `*_carga_acesso` continua necessário para subir arquivos.
- **Correção:** `app_sup_carga_falha`, `app_frota_carga_falha` e `app_pes_carga_falha` só apagam linhas de carga ainda `pendente` (antes, chamar com o id de uma carga concluída zerava o BI).
- **SQL aplicado em produção em 19/11/2026** (migrações `sup_bi`, `sup_bi_acesso`, `sup_estoque`, `frota_bi`, `pessoas_bi`). Ordem: `migracao_sup_bi.sql` → `migracao_sup_bi_acesso.sql` → `migracao_sup_estoque.sql` → `migracao_frota_bi.sql` → `migracao_pessoas_bi.sql`.
- **Carga separada (2026-11-19, sw v439):** botões "Cargas do SIENGE"/"Carregar arquivos" saíram das telas de BI; as cargas ficam em Auxiliar › Planejamento › **📥 Carga dos BIs** (`bi_carga`), visível só com `*_carga_acesso`.

## 24. Orçamento por organograma ("fazedor de orçamento") — schema `"19 - orcamento"` · `docs/migracao_orcamento.sql` (2026-11-23; PR-A banco #418, PR-B tela `public/orcamento.html`, sw v442)

Base parcial do **Orçamento Budget.xlsx** (abas Mão de Obra, Locação e parte de Despesas) montada a partir de um
organograma em quadro livre (formato do kit de organograma: caixas, ligações, organizar/alinhar). Cada caixa é uma
pessoa (ou vaga) = uma linha de Mão de Obra; veículos, equipamentos, celular etc. se ligam à pessoa ou a uma **equipe**
(grupo de pessoas). Tela `public/orcamento.html`, card `#cardOrcamento` no bloco 🚧 Em desenvolvimento (§24.1).

- **⚠️ Confidencial:** salários, encargos, benefícios e preços **não ficam no repositório** (público). A carga inicial
  saiu da planilha e foi aplicada direto no banco; o script fica fora do repo. Não citar valores neste documento.
- **Acesso:** admin ou `perfil.dev_acesso` (helper `"19 - orcamento".orc_exige()`); premissas e ZAs só admin.
  Schema app-only: RLS ligada sem policy, sem USAGE para `authenticated`/`gis_*`; tudo por RPC `security definer`.
- **Catálogos:** `orc_premissa` (encargos mensalista/horista, 13º, férias, adicionais, HE, PLR, benefícios fixos, EPI
  por setor, mês 1 e duração do contrato), `orc_za`, `orc_cargo` (dedup por função), `orc_aprop` (aba Auxiliar, nível
  1–4 + cód. SIENGE), `orc_item` (Locação com os componentes locação/motorista/plotagem/lavagem/rastreador/manutenção/
  combustível/avarias + celular, pacote de dados, notebook, kits; `valor` null = preço a definir).
- **Regras combinadas (23/11/2026):** várias ZAs → custo **dividido igual**; período = **mês de entrada e de saída**
  (`mes_ini`/`mes_fim`, 1º dia do mês; itens ligados herdam se vazios); **PJ = só o valor mensal da NF** (`valor_pj`,
  sem encargos/benefícios); cargo que não existe na base → digitar salário etc. (`app_orc_cargo_salvar` cria
  `origem='manual'`). Insalubridade segue a fórmula (salário mínimo × %); `orc_pessoa.adicional_valor` sobrepõe quando
  precisar bater um valor digitado na planilha.
- **RPCs:** leitura `app_orc_catalogos()`, `app_orc_quadros()`, `app_orc_quadro(id)` (quadro + pessoas + equipes com
  membros + vínculos); quadro `app_orc_quadro_salvar(jsonb)` / `_excluir(id)`; pessoa `app_orc_pessoa_salvar(jsonb)`
  (upsert parcial: só as chaves enviadas), `app_orc_pessoas_pos(jsonb[])` (arrastar/organizar em lote),
  `app_orc_pessoa_excluir(id)` (subordinados sobem para o superior); equipe `app_orc_equipe_salvar(jsonb, com membros)`
  / `_excluir`; item ligado `app_orc_vinculo_salvar(jsonb)` (pessoa **ou** equipe, qtd, valor que sobrepõe o catálogo,
  meses) / `_excluir`; catálogos `app_orc_cargo_salvar`, `app_orc_item_salvar`; admin `app_orc_premissa_set`,
  `app_orc_za_set`.
- **O cálculo do custo fica no front** (PR da tela), com as fórmulas da aba Mão de Obra; o banco só guarda as escolhas.
- **SQL aplicado em produção em 23/11/2026** (migrações `orc_19_schema_orcamento` + `orc_19_seed`); teste E2E com
  rollback ok (gate nega usuário sem `dev_acesso`; contagens dos catálogos batem com a planilha; exclusão em cascata).

### 24.1 Tela `public/orcamento.html` (PR-B, sw v442)

- **Página separada** (como `perdas.html`): login pela sessão do AcquaHub (`sb.auth.getSession` + `app_me`), entra quem tem
  `dev_acesso` ou é admin. Card `#cardOrcamento` no bloco 🚧 Em desenvolvimento, ligado em `homeGate()` como o Perdas.
- **Quadro** portado do kit de organograma: selecionar (laço, Ctrl+clique, Shift leva subordinados, setas), ligar
  (subordinado → superior, sem círculo), texto livre, caneta/borracha, cores, organizar em árvore, alinhar/distribuir, grade
  magnética, zoom/pan, PNG. **Sem desfazer** (cada ação grava na hora). Vários organogramas (`orc_quadro`); textos e riscos
  ficam em `orc_quadro.desenho`; posição/ligação em lote por `app_orc_pessoas_pos`.
- **Ficha da pessoa** (abre ao criar, no duplo clique ou Enter), 5 passos: 1) nome + cargo (datalist da base; cargo novo →
  aviso + "guardar na base", `app_orc_cargo_salvar`); 2) modalidade CLT/PJ/Estágio/Aprendiz/Temporário — PJ = valor da NF,
  Estágio = bolsa (sem encargos/benefícios); demais: salário, regime, adicional (fórmula ou valor que sobrepõe), hora extra;
  3) ZAs (várias → divide igual), setor (define o EPI), apropriação (só linhas "Mão de Obra" da aba Auxiliar); 4) mês de
  entrada/saída (vazio = contrato todo); 5) "vai usar veículo/equipamento?" → itens da Locação + despesas (celular, dados,
  notebook, kits) com qtd e preço que sobrepõe o catálogo (item sem preço = "a definir", entra como zero com aviso).
  Subordinado novo herda ZAs, apropriação e período do superior; o setor vem do cargo.
- **Equipes**: selecione caixas → "+ Equipe" (nome, cor, membros, ZAs — vazio = as das pessoas —, apropriação, período e
  itens). Chip da equipe aparece nas caixas; lista no painel lateral.
- **Cálculo (no front, premissas do banco):** CLT/Aprendiz/Temporário = salário + adicional (insalubridade × salário mínimo,
  periculosidade × salário) + HE (salário/220 × horas × (1+%)) → encargos (mensalista/horista) sobre esse total; 13º e férias
  sobre o salário; benefícios fixos + exames; PLR; EPI por setor — confere com a coluna **Custo Mensal TOTAL** da aba Mão de
  Obra (testado em 23/11 com 2 linhas da planilha). Itens mensais × qtd no período; pontuais 1× no mês de início. Tudo
  dividido igual entre as ZAs.
- **Resumo** (por ZA, por pessoa, itens, por mês) e **Excel** (desde v451 formatado e com fórmulas — ver §24.9).
- QA (23/11/2026): fluxo completo testado com banco simulado (premissas fictícias) — criar organograma, pessoa da base,
  subordinado PJ com cargo novo, equipe com item, resumo, Excel, excluir (subordinado sobe), recarregar. Falta QA logado
  em produção.

### 24.2 Ajustes da revisão (23/11/2026, sw v443; fases por ZA sw v444)

- **PJ e Estágio com uniforme/EPI:** pergunta "Recebe uniforme e EPI do consórcio?" (padrão **Sim**) no passo Contratação;
  Sim soma o kit do setor à NF/bolsa. Coluna nova `orc_pessoa.recebe_epi boolean default true` (CLT sempre recebe), gravada
  por `app_orc_pessoa_salvar`; Excel ganha a coluna Uniformes e EPI também para PJ/Estágio. SQL aplicado em 23/11
  (migração `orc_20_recebe_epi`).
- **Custo aberto no passo Contratação:** composição mensal linha a linha (salário, adicional, HE, encargos, 13º, férias,
  benefícios, exames, PLR, uniforme/EPI → total), atualizada ao digitar.
- **Passo 6 "Resumo" na ficha:** cada custo com por mês × meses = total no período (MO aberta + itens; pontual 1× na entrada),
  total do colaborador, divisão por ZA quando há mais de uma e avisos (faltas, item sem preço). O Concluir fica nesse passo.
- **Período no card** (e no PNG): "jul/26 → jun/31"; sem data = início/fim do contrato.
- **Duplicar** (botão, Ctrl+D ou "Duplicar…" no painel): pergunta quantas cópias (1–50) da(s) pessoa(s) selecionada(s). A
  cópia leva cargo, contratação, ZAs, setor, apropriação, período, superior, itens ligados e as **mesmas equipes** (item de
  equipe é da equipe, não por membro — não dobra custo); nome vira "A definir". Ctrl+C / Ctrl+V cola uma cópia por vez. Várias selecionadas com chefe e subordinado → a cópia
  mantém a hierarquia interna. Cópias ficam lado a lado, à direita, na mesma altura.
- **Quebrar vínculo:** clicar na linha entre os cards a seleciona (destaque laranja) → Delete ou "Desligar". O botão
  Desligar fica sempre ativo quando há ligações (antes ficava apagado até selecionar o subordinado e parecia sumido); sem
  seleção válida ele explica o que fazer.
- **Passo "Equipe" na ficha** (antes de Veículos e despesas, ficha agora tem 7 passos): "Vai fazer parte de alguma equipe
  de execução?" Sim → escolhe a(s) equipe(s) (grava a participação via `app_orc_equipe_salvar.membros`) e mostra o que já
  vem da equipe. No passo seguinte esses itens ficam **bloqueados** para a pessoa ("já vem da equipe X"); se já estavam
  ligados à pessoa aparecem em vermelho "duplicado — desmarque aqui". O Resumo da ficha avisa duplicidade; a tela da
  equipe avisa quando um membro já tem o item individual; o painel lateral mostra "⚠ N item(ns) na pessoa e na equipe —
  custo em dobro".
- **Contrato por ZA + fases Execução/Manutenção** (`docs/migracao_orcamento_fases.sql`, aplicado 23/11 como
  `orc_21_fases_za`): `orc_za.inicio/meses/meses_execucao` — ZA1004/ZA0200 jul/2026→jun/2031, ZA1500/ZA1600
  jan/2027→dez/2031 (60 meses; Execução = 18 primeiros, Manutenção = 42 restantes, contados do início de cada ZA).
  `orc_pessoa.fase` / `orc_equipe.fase` ∈ execucao|manutencao|todo (padrão todo). No passo Período a pergunta da fase vem
  **antes** das datas; entrada/saída viram opcionais e só recortam dentro da fase. Eixo do orçamento = do menor início ao
  último fim (jul/2026→dez/2031, 66 meses; Excel com colunas por mês/ano). **Rateio mês a mês:** em cada mês o custo se
  divide igual só entre as ZAs ativas (pessoa em ZA1004+ZA1500: jul–dez/26 100% ZA1004, jan/27–jun/31 50/50,
  jul–dez/31 100% ZA1500); pontual cai no 1º mês ativo. Linhas com rateio variável aparecem como "(varia)". Card mostra
  a fase + início → fim; média/mês por ZA usa os meses da própria ZA.
- QA (23/11): harness com banco simulado — composição CLT/PJ com e sem EPI, resumo com pontual e 2 ZAs (bate com o painel),
  período no card, duplicar 4×, Ctrl+C/V, clicar na linha + Delete (só desliga, não exclui), Desligar com o chefe
  selecionado (aviso). Falta QA logado em produção.

### 24.3 Parâmetros ⚙️, mensal/pontual por item, CC da equipe, kits (23/11/2026, sw v445)

Banco: `docs/migracao_orcamento_parametros.sql` (aplicado 23/11 como `orc_22_parametros` + `orc_22b_cargo_aplicar`).
- **Mensal × pontual por item ligado:** `orc_vinculo.cobranca` (null = a do catálogo). Na ficha e na equipe cada item tem o
  seletor "Mensal recorrente / Pontual (1×)" e a linha mostra a conta com o período: "R$ x/mês × n meses do período = total"
  (mensal) ou "uma vez, no 1º mês do período" (pontual). Grava só quando difere do catálogo, para mudar junto com ele.
  Todo cálculo (cards, painel, resumo, Excel) usa `cobV(v)` = cobrança do vínculo ou do catálogo.
- **Ficha mais larga** (`#dlgP`/`#dlgE` 1080 px; 1ª coluna das tabelas quebra linha): Resumo sem barra horizontal.
- **Kits só de equipe:** `orc_item.so_equipe` (Kit de ferramentas e Kit pesquisa marcados) — somem da lista da pessoa
  (a não ser que já estejam ligados nela) e entram pela equipe. `orc_item.composicao` = itens do kit
  `[{descricao, qtd, valor}]`; com composição o preço do kit é a soma (qtd × unitário).
- **Centro de custo da equipe:** `orc_equipe.aprop_grupo` = 1º nível (nivel3 da aba Auxiliar: VCA, HDD, Implantação de DMC…;
  lista só os grupos que têm sub-CC Equipamentos/Material). Cada item da equipe escolhe o **sub-CC** (nivel4: Mão de obra,
  Equipamentos, Material, Serviços terceiro) em `orc_vinculo.aprop_cod` — padrão Equipamentos para veículo/equipamento e
  Material para o resto; trocar o CC da equipe mantém o mesmo sub-CC pelo nome. `orc_equipe.aprop_cod` fica com o
  Equipamentos do grupo (fallback). Linhas usam `v.aprop_cod || dono.aprop_cod`.
- **Datas:** item da pessoa segue a fase/datas da pessoa; item da equipe segue a fase/datas da equipe. Uma não sobrepõe a
  outra (a pessoa da equipe tem o período dela só para a MO e os itens individuais).
- **⚙️ Parâmetros** (botão na barra, diálogo `#dlgG`, 4 abas): *Premissas de mão de obra* (encargos/adicionais/HE em %,
  benefícios em R$; `app_orc_premissa_set`, só admin; `mes_inicio`/`meses_contrato` ocultas — substituídas pelo contrato
  das ZAs), *Contrato das ZAs* (rótulo, consórcio, início, meses, meses de execução → `app_orc_za_set` /
  `app_orc_za_contrato_set`, só admin), *Cargos e salários* (busca; salário/regime/adicional/HE/setor →
  **`app_orc_cargo_aplicar`**, que leva a mudança às pessoas de **todos** os organogramas ligadas ao cargo que ainda usam o
  valor da base — quem foi ajustado à mão fica), *Itens, veículos e kits* (descrição, categoria, cobrança, preço, só equipe,
  componentes da Locação → preço = soma, composição do kit → preço = soma; `app_orc_item_salvar`; "+ Novo item").
  Salvar recarrega os catálogos e recalcula tudo; item ligado com preço próprio (digitado na ficha) não muda.
- Notebook e periféricos ganhou preço (só no banco). Proposta do kit de ferramentas montada a partir das retiradas do
  Almoxarifado (planilha fora do repo, para aprovação); Kit pesquisa sem base no almox (aguarda lista/preços).
- QA (23/11): harness — mensal/pontual por item e total no período, kit fora da lista da pessoa, CC + sub-CC por item
  (troca de CC remapeia), ⚙️ com premissa, cargo (pessoa acompanhou), componentes, composição do kit e meses de execução:
  total recalculado bate com a conta manual. Falta QA logado em produção.

### 24.4 Pessoa de equipe sem "Veículos e despesas" (24/11/2026, sw v446)

- Ficha, passo **Equipe**: respondendo **Sim** ("vai fazer parte de alguma equipe de execução?") o passo **Veículos e
  despesas** some da ficha (abas renumeram; Próximo/Voltar pulam) — veículo, equipamento e despesa dessa pessoa ficam só na
  equipe, para não lançar duas vezes. **Não** traz o passo de volta.
- Pessoa que já tinha itens na ficha e passa para Sim: os itens saem da prévia e aparece aviso com a lista ("ao salvar eles
  saem da pessoa"); voltar para Não restaura. Ao abrir a ficha de quem já está numa equipe vale o mesmo (Sim marcado).
- Catálogo (só banco, 23–24/11): composição dos kits carregada — ferramentas, EPC (novo), pesquisa (1 conjunto por equipe),
  área de vivência (novo) — e banheiro químico como item mensal; kit de escritório ganhou preço. Valores fora do repo.
- QA (24/11): harness — Sim esconde o passo e pula na navegação, Não volta com a lista e a coluna Cobrança; item marcado
  some com Sim, volta com Não; salvar com Sim apaga o vínculo da pessoa.

### 24.5 Equipe: membros por lista com filtro, período e CC vindos dos membros (24/11/2026, sw v447)

- **Quem faz parte** virou lista suspensa de seleção múltipla (`<details class="msel">`): filtro por apropriação
  (1º nível da apropriação de obra da pessoa, "Sem apropriação" incluso), busca por nome/função, "Marcar/Desmarcar os
  listados". Abaixo, **tabela** só com os selecionados: nome, função, apropriação, ZA, início, fim (1º e último mês com
  custo da ficha) e ✕ para tirar.
- **A equipe não tem data própria**: saíram a pergunta de fase e os campos de início/fim. O período dos itens da equipe é o
  período comum dos membros (`perEquipe()` → usado nas linhas e em "× n meses"). Gravação: `fase='todo'`, datas vazias.
- **O 1º nível do centro de custo (VCA, HDD…) também vem dos membros** (`grupoMembros()`); saiu o seletor de CC da equipe.
  O sub-CC (Equipamentos, Material, Serviços terceiro) continua em cada item. Trocar membros remapeia o sub-CC pelo nome.
- **Impeditivo**: membros com início/fim diferentes ou com 1º nível de apropriação diferente → linhas destacadas, aviso e
  **Salvar desabilitado** (e o clique é barrado com mensagem). Sem membros, o item da equipe vale o contrato todo.
- QA (24/11): harness — filtro por apropriação, marcar listados, datas diferentes e CC diferente bloqueiam, ao tirar os
  divergentes libera; período da equipe 07/2026–12/2027 (18 meses) vindo dos membros no Resumo › Itens.

### 24.6 🔐 Acesso por organograma, colar entre organogramas e Ctrl+Z (24/11/2026, sw v448)

- **🔐 ao lado do organograma** (`#boardAcc` → diálogo `#dlgA`): lista quem tem acesso ao módulo (admin + `dev_acesso`);
  **ninguém marcado = aberto a todos do módulo** (como antes); com gente marcada, só entram os marcados, quem criou e os
  administradores. Só admin ou quem criou muda. Organograma restrito aparece com 🔐 na lista.
  Banco: `docs/migracao_orcamento_acesso_quadro.sql` — tabela `orc_quadro_acesso`, `orc_quadro_pode()`/`orc_quadro_config()`,
  trigger `trg_acesso` (pessoa/equipe/membro/vínculo só gravam em organograma liberado), `app_orc_quadros`/`app_orc_quadro`
  filtram e devolvem `restrito`/`pode_config`, RPCs novas `app_orc_quadro_acesso`/`_acesso_set`. SQL **aplicado em 24/11** (migração `orc_23_acesso_quadro`, E2E com rollback ok).
- **Copiar e colar entre organogramas**: Ctrl+C guarda uma cópia das pessoas selecionadas (com os itens ligados); Ctrl+V
  em outro organograma cria as pessoas lá (cargo, contratação, ZAs, apropriação, período, superior se veio junto, itens).
  **Equipes não vêm junto** (são de cada organograma). No mesmo organograma segue como antes (duplica, com equipes).
- **Ctrl+Z / ↶ Desfazer** (`marcaUndo()`/`desfazer()`): a cada render (e ao soltar um arrasto/desenho) guarda o estado do
  organograma (pessoas, equipes, itens ligados, textos, desenhos); desfazer grava a diferença pelas RPCs de sempre e recarrega.
  Até 30 passos, só na sessão e no organograma aberto (trocar de organograma zera). Pessoa recriada pelo desfazer volta com
  o mesmo id. Não desfaz Parâmetros nem acesso.
- QA (24/11): harness — 🔐 marca/desmarca e mostra 🔐 na lista; colar de outro organograma leva os itens da pessoa;
  desfazer criar, excluir, mover e editar ficha.

### 24.7 Cargo novo nos Parâmetros (24/11/2026, sw v449)

- ⚙️ Parâmetros › **Cargos e salários** ganhou **+ Novo cargo**: linhas novas no topo com nome, salário, regime, adicional,
  hora extra e setor padrão. Ao salvar, cada uma vai para a base por `app_orc_cargo_salvar` (já existia; `origem='manual'`)
  e passa a aparecer na lista de cargos da ficha.
- Nome obrigatório, gravado em maiúsculas e sem espaço duplo; **nome igual a um cargo da base** (ou repetido entre os novos)
  marca a linha e bloqueia salvar — o banco juntaria os dois. Para mudar um cargo que já existe, edite a linha dele.
- Salário em branco = a definir (grava 0). Sem SQL novo.
- **Correção do colar entre organogramas** (24/11): ao trocar de organograma pela lista suspensa o foco ficava nela e o
  Ctrl+V (e C/Z) era ignorado — nada era colado. Agora a lista perde o foco ao trocar e os atalhos Ctrl valem mesmo com
  o foco numa lista. Colado de outro organograma **mantém o nome** (no mesmo organograma segue "A definir") e cai no canto
  de cima/esquerda da área visível; erro ao colar aparece em mensagem.
- **🔐 tira até os administradores** (24/11, `docs/migracao_orcamento_acesso_dono.sql`, aplicado — migração
  `orc_24_acesso_dono`): com a lista preenchida, sempre entram só o **dono do módulo** (tabela `"19 - orcamento".orc_dono`,
  cadastrado à parte, fora do repositório) e quem criou o organograma; os demais administradores aparecem na lista como
  qualquer pessoa e entram só se marcados. Mudar o acesso: dono ou quem criou (`orc_quadro_config`). Candidatos trazem a flag
  `dono` (a tela trava dono + criador). Lista vazia segue aberta a todos do módulo. Parâmetros seguem só admin.

### 24.8 Acesso próprio do módulo — 👥 Acesso (24/11/2026, sw v450)

- O Orçamento **saiu do acesso "Em desenvolvimento"** (`dev_acesso`): entra o **dono do módulo** (`orc_dono`) e quem estiver
  em `"19 - orcamento".orc_usuario`. `orc_pode()` (usada por `orc_exige()` em todas as RPCs `app_orc_*`) passou a ler essa
  tabela; `app_me` ganhou `orc_acesso` e `orc_dono`. Banco: `docs/migracao_orcamento_acesso_modulo.sql` (aplicado,
  `orc_25_acesso_modulo`); semente = quem entrava (admin ou `dev_acesso`, ativo) no dia da aplicação.
- Tela: botão **👥 Acesso** ao lado de ⚙️ Parâmetros, **só para o dono** (`#usrAcc` → `#dlgU`): busca, filtro Com acesso/Todos,
  marcar/desmarcar grava na hora (`app_orc_acesso_listar`/`app_orc_acesso_set`, ambas só dono); o dono fica travado.
- Home: o card `#cardOrcamento` (ainda na categoria 🚧) usa `ME.orc_acesso` em vez de `dev_acesso`. A página `orcamento.html`
  também. O 🔐 de cada organograma oferece só quem entra no módulo.
- Quem é membro do projeto no Supabase continua vendo tudo pelo painel — a trava é de quem está no projeto.
- **Equipe sem ZA própria** (24/11, mesmo PR): saiu o campo "ZA da equipe". A ZA vem dos membros (`zasEquipe()` = ZAs do
  1º membro; sem membros, a gravada — legado) e entra no impeditivo junto com datas e CC: membros com ZAs diferentes
  (`zaKey`, conjunto de ZAs ordenado) → linha destacada, aviso e Salvar bloqueado. Ao salvar grava `zas` = a dos membros.

### 24.9 Excel formatado e com fórmulas (24/11/2026, sw v451)

- O botão **Excel** (barra e diálogo do Resumo) gera o arquivo com **ExcelJS** (cdnjs 4.4.0, carregado sob demanda —
  mesma biblioteca do Relatório consolidado do `index.html`); o SheetJS saiu da página.
- **Abas:** Resumo (por ZA) · Por mês · Mão de Obra · Locação · Despesas · **Premissas** (+ contrato das ZAs) · **Cargos**
  (só os usados no organograma). Cabeçalho escuro, cabeçalho e 1ª coluna congelados, filtro, R$ com 2 casas, linha de Total.
- **Fórmulas mostram a origem:** cada premissa vira um nome `pr_<chave>` (ex.: `=(L5+M5+N5)*pr_enc_mensalista`); o salário
  da base aponta para a aba Cargos; adicional, HE, encargos, 13º, férias, benefícios, exames, PLR e EPI são fórmulas; custo
  mensal = SOMA; cada mês = custo × rateio da ZA (coluna "Rateio na ZA" = `1/k`; quando varia, `/k` no próprio mês); Total =
  SOMA dos meses; Resumo = SOMASES por ZA; Por mês = SOMA das colunas do mês. Item: unitário = SOMA dos componentes quando
  o preço vem deles, valor = qtd × unitário, pontual só no 1º mês. Colunas "Origem do salário"/"Origem do preço" explicam o resto.
- **Azul = valor de origem** (base/digitado), preto = fórmula. Cada fórmula leva o resultado calculado no app (cache), então
  abre com números mesmo sem recálculo; mudar uma premissa/salário no arquivo recalcula tudo.
- Os valores vêm do banco na hora — nada no código. QA 24/11 (banco simulado): 1.120 fórmulas recalculadas no Excel = valores do app.
- **Coluna Equipe** (v452): na Mão de Obra (equipe(s) da pessoa) e em Locação/Despesas (a equipe do item, ou a da pessoa
  dona do item), logo depois do Nome/Categoria — filtra e relaciona as três abas. "Ligado a" mostra a pessoa ou "a equipe".
- **Catálogo (24/11, só banco, migração `orc_26_celular_dados_unico`):** "Celular" e "Pacote de dados" viraram um item só,
  **Celular com pacote de dados** (preço = soma; id 16). Os vínculos do pacote eram pares idênticos do celular e saíram;
  o item 17 ficou inativo. Backup em `"19 - orcamento"._bkp_orc_celular_dados_20261124`.
- **Nome de equipe único em todos os organogramas** (v452, `docs/migracao_orcamento_equipe_nome_unico.sql`, aplicado como
  `orc_27_equipe_nome_unico`): compara sem maiúsculas e com espaços normalizados. Banco: índice único em
  `orc_nome_norm(nome)` + `app_orc_equipe_salvar` recusa com mensagem que diz onde está a outra equipe. Tela: ao abrir a
  equipe busca `app_orc_equipe_nomes()` (título do organograma só se o usuário entra nele), avisa embaixo do nome e bloqueia
  Salvar (`conflitoNome`/`eqBloq`); equipe nova sugere o 1º "Equipe N" livre (`nomeLivre`).
- **Código fixo do card** (v453, `docs/migracao_orcamento_pessoa_codigo.sql`, aplicado como `orc_30_pessoa_codigo`):
  `orc_pessoa.codigo` (sequência única em todos os organogramas, índice único, default `nextval`; os existentes foram
  numerados por organograma → posição). Mostrado como `P-001` (`codP`/`rotP`) no canto do card, no PNG, na ficha, no painel
  lateral, na lista de membros da equipe (a busca aceita o código), no Resumo e no Excel (coluna Nome da Mão de Obra e
  "Ligado a" de Locação/Despesas) — separa as vagas "A definir". Card copiado/duplicado ganha código novo; o código não muda
  com nome/cargo.
- **Nome de equipe único por organograma + colar leva as equipes** (v454, `docs/migracao_orcamento_equipe_nome_por_organograma.sql`,
  aplicado como `orc_31_equipe_nome_por_organograma`; substitui a regra global da v452): índice único
  `(quadro_id, orc_nome_norm(nome))`; `app_orc_equipe_salvar` só confere dentro do organograma (o Excel sai por organograma,
  o filtro não mistura). A tela não chama mais `app_orc_equipe_nomes`. Ctrl+C guarda também as equipes das pessoas copiadas
  (+ itens da equipe); Ctrl+V em outro organograma cria as equipes (`colarEquipes`) com nome, cor, ZAs, apropriação, fase,
  período, itens e só os membros colados — nome que já existe ali vira "(2)", "(3)"… (`nomeLivreDe`). Equipe com o mesmo id
  no destino só ganha os membros. Vínculos colados levam também a apropriação de obra e a obs.

### 24.10 Resumo com filtros, agrupamento e "Juntar ZAs" (25/11/2026, sw v466)

- Barra de filtros em **todas as abas** do Resumo (`filtrosResumoHtml`/`passaFiltro`): chips de ZA (já existiam), busca
  livre (nome, código P-xxx, função, item, equipe, apropriação; sem acento), Aba (MO/Locação/Despesas — fora da aba Por
  pessoa), Modalidade, Equipe e Apropriação + "Limpar filtros". Item de equipe passa no filtro de modalidade se algum membro
  passa. O rodapé conta os filtros ativos.
- **Juntar ZAs** (padrão ligado, abas Por pessoa e Itens; `juntarZAs`): soma numa linha só o que o rateio separou por ZA
  (mesma pessoa na MO, mesmo vínculo no item); a coluna ZA vira "ZA0200 + ZA1004…" e o "/mês" é o custo cheio. Desligado =
  como antes (uma linha por ZA com o %).
- **Agrupar por** com subtotal por grupo (clique abre/fecha; grupos em ordem de valor; `blocosHtml`): Por pessoa → Equipe
  (a 1ª, se estiver em várias), Função, Apropriação, Modalidade, Superior; Itens → Pessoa/equipe, Item, Aba, Apropriação.
- Coluna **Código** (P-001…) em Por pessoa e Itens; Por pessoa ganhou também a coluna Equipe. Por mês ganhou linha de total.
- Só tela: o Excel não mudou. Testado com banco simulado (totais iguais com e sem juntar).

### 24.11 Cards de área, só visuais (30/11/2026, sw v491)

- **Para quê:** distinguir no quadro os grupos de campo de um mesmo encarregado (ex.: Substituição de HD × Fiscalização).
- **Criar:** botão **+ Card de área** — com 2+ pessoas de mesmo superior selecionadas entra acima delas; com 1 pessoa, abaixo dela;
  sem seleção, solto. Cada card nasce com uma cor ainda não usada (troca na paleta); duplo clique/Enter renomeia; a ferramenta Ligar
  aceita pessoa → card e card → pessoa; com o card selecionado, "+ Subordinado" lança a pessoa com o superior do card.
- **Dados:** `orc_quadro.desenho.areas` = `[{id,x,y,text,color,sup,membros[]}]`, **sem migração**. Ligar, desligar ou excluir card
  **nunca grava `parent_id`**; card não entra em custo, Resumo nem Excel (só no quadro e no PNG). Uma pessoa fica abaixo de no máximo
  um card; card não liga em card.
- **Linhas** (`linhasQuadro()`): `m:<pessoa>` e `s:<card>` são visuais; a linha direta pessoa → superior some só quando o card leva ao
  mesmo superior. Superior diferente: as duas linhas aparecem e o aviso diz quem continua sendo o superior no orçamento. Ligar a
  pessoa direto em outra pessoa a tira do card.
- Organizar, Shift+arrastar e a trava de círculo usam `supVisual()`. Ctrl+Z cobre os cards. Duplicar: a cópia entra no card do
  original (card selecionado junto vira card novo); colar em outro organograma leva os cards das pessoas copiadas.
- **Cuidado:** quem grava `desenho` usa `desenhoAtual()`; gravar só notes/strokes apaga os cards (é o que faz uma página aberta numa
  versão anterior à v491).

### 24.12 Localizar pessoa no quadro (01/12/2026, sw v501)

- Campo no canto do quadro (Ctrl+F): código (`191`, `p191`, `P 191`, `P-191`), nome ou função, sem acento. Código exato vem primeiro;
  Enter/clique leva a vista até o card (`irParaCard`), seleciona e pisca. Só vista e seleção: não grava nada, sem SQL.

### 24.13 Formato dos subordinados (01/12/2026, sw v502)

- Botão **Subordinados ▾**: para a(s) pessoa(s)/card(s) de área selecionado(s), Automático · Lado a lado · Empilhado · Colunas por função;
  para o quadro todo, Empilhar o último nível · Tudo lado a lado · Tudo automático. Gravado em `orc_quadro.desenho.formatos`
  (`{id: 'lado'|'pilha'|'funcao'}`; ausente = automático). Só visual: não muda `parent_id`, custo nem Excel. Entra no Ctrl+Z e no PNG. Sem SQL.
- Automático: quem tem equipe e não tem subordinado fica na coluna da equipe, com o nome dela em cima; o resto fica lado a lado.
- A escolha refaz só o ramo (`arrumaRamo`, card de cima parado) e empurra/aproxima os vizinhos; se sobrar card sobre card, organiza tudo
  (`tidy`). A linha lateral e o nome da equipe só aparecem quando os cards estão mesmo na mesma coluna (`colunasNoQuadro`).

### 24.14 Barra enxuta (01/12/2026, sw v503)

- Saíram da barra **+ Subordinado**, **Duplicar** e **Desligar**. Seguem por atalho: Tab (subordinado), Ctrl+D / Ctrl+C e Ctrl+V (cópia;
  o "Duplicar…" do painel lateral saiu no v504) e clique na linha + Delete (quebra o vínculo, inclusive a linha de card de área).

### 24.15 Trava de versão (01/12/2026, sw v505) · `docs/migracao_orcamento_trava_versao.sql` (`orc_32_trava_versao`)

- `orc_quadro.versao` sobe (uma vez por transação, por trigger) em qualquer mudança de pessoa, equipe, membro, item ligado ou desenho, inclusive
  por SQL direto. A tela grava por `app_orc_gravar(quadro, versão lida, função, argumentos)`, em fila; versão diferente → `ORC_DESATUALIZADO`.
- Recusada: a tela recarrega o organograma, zera o Ctrl+Z, fecha ficha/equipe em edição (ficha **nova** fica aberta) e avisa. Nada é gravado.
- `app_orc_quadro_versao` é conferida ao voltar para a aba e a cada 20 s; se mudou e não há nada em andamento, a tela se atualiza sozinha.
- Parâmetros, cargos, itens do catálogo e acessos não passam pela trava.

### 24.16 Regras de custo CLT (01/12/2026, sw v506)

- **Hora extra** = `he_pct` × salário, só com a marca na pessoa e salário ≤ `he_teto` (saíram as horas a 60%/100%). **Encargos** incidem sobre
  salário + adicional + HE + 13º + férias. **Benefícios** ganharam `vale_natalino`; o transporte é `transporte_novo` para quem entra a partir de jan/27.
- **Acordo coletivo:** de `acordo_mes` (aaaamm) em diante o custo mensal CLT (sem uniforme/EPI) sobe `acordo_pct`. **Desligamento** = último mês com
  custo: multa do FGTS (`fgts_pct` × dias/30 × `multa_fgts`) + aviso prévio (30 dias + 3 por ano completo, máx. 90), sem reajuste. PJ e estágio não mudam.
- `moMes(c, i)` é o custo da pessoa no mês; `custoMO().total` continua sendo o mês-base (painel, card). Excel: coluna "Multa FGTS + aviso" e o reajuste na
  fórmula de cada mês (o mês de início do acordo fica fixo no arquivo).
- Fora da tela e do Excel, por não entrarem no cálculo: `he60_*`, `he100_*`, `cesta_basica`, `enc_aprendiz`. Valores só no banco.

### 24.17 Resumo por último nível da apropriação (01/12/2026, sw v507)

- O filtro de apropriação virou dois: **último nível** (nivel4: Mão de obra, Equipamentos, Material…; botões no topo) e **centro de custo** (nivel3).
  Valem em todas as abas. Aba nova **Por apropriação**: centro de custo × último nível, com subtotal por nível 1.
- Item ligado à pessoa sem sub-CC próprio passa a cair em Equipamentos/Material do centro de custo dela (`apropItemPessoa`), também no Excel; antes herdava
  o "Mão de Obra" da pessoa. Só muda a classificação: os totais são os mesmos.

## 25. Estrutura Organizacional — tela `estrutura` (dentro do RH) · `docs/migracao_estrutura_organizacional.sql` (2026-11-26)

- 2026-12-28 (sw v665): o card saiu de 🚧 Em desenvolvimento e foi para o hub **RH** (`#rhBtnEstr`; voltar = "‹ RH"). **Quem vê os dados não mudou** (admin e `dev_acesso`, no front e no banco), mas agora também é preciso ter o módulo RH para chegar ao card.
- 2026-12-08 (sw v571): títulos dos grupos (consórcio · área) viraram caixinha com o texto (`.orgrot`), espaço acima das colunas `ORG_ROT` 34→52.
**Visual (30/11/2026):** mesmo organograma do Orçamento (cartões ligados, distribuição `tidy`, arrastar, zoom e Ajustar), **só consulta**. O cartão mostra apenas nome, cargo e área, sem salário, vínculo, vigência ou consórcio. Tocar num cartão recolhe ou abre a equipe; a busca centraliza o resultado. Para não ficar largo demais, 3 ou mais pessoas do mesmo chefe sem equipe abaixo ficam empilhadas em colunas (até 8 por coluna). Substitui a lista recolhível descrita abaixo.

- **Objetivo:** todo colaborador consultar a estrutura e saber onde está. **Por enquanto** só admin e `dev_acesso` (`orgPode()` no card do RH e `estrutura_pode` no banco). Para liberar a todos: trocar a condição de `estrutura_pode` por `p.ativo` e o gate `orgPode()` no front.
- **Fonte:** `public.perfil`; superior = **Aprovador 1**. Entram os ativos; terceiro e a conta de teste ficam fora. `app_estrutura()` devolve só nome, cargo, área, consórcio e superior.
- **Ciclo de aprovadores** (em 26/11/2026: Heron e Sander são aprovador 1 um do outro): o front escolhe o topo (cargo com "Diretor"; senão a maior equipe direta).
- **Tela:** "Onde estou" (caminho do topo até a pessoa, a quem responde, quantos respondem a ela), árvore recolhível e busca que abre o caminho até o nome.

## 26. Gestão de Frotas — relatórios do Ticket Log como são baixados — `docs/migracao_frota_ticket_log.sql` (2026-11-27, sw v481)

- **Carga (`frota_carga`):** o campo "Abastecimentos (Abastecimentos_Base.xlsx)" saiu; entraram **Ticket Log — Águas Integradas** e
  **Ticket Log — Eficiência Hídrica**, que aceitam vários `RelatorioParametrizado*.xls` de uma vez (tabela HTML, lida no aparelho por `FRT_TL`).
  O relatório **não informa o consórcio**: vale o campo usado.
- **Usados:** GERAL (abastecimentos) e CADASTRO POSTO (CNPJ → nome, tabela `frota_bi_posto`). **Cadastro de motorista e de veículo são
  ignorados e não saem do aparelho** (o de motorista traz CPF, RG e nascimento). Nº do cartão e matrícula também não são enviados.
- **Substituição:** cada GERAL troca só o mesmo consórcio dentro do período do arquivo (`app_frota_ticket_carga`, chamada única e atômica);
  os outros meses e o outro consórcio continuam. Se o arquivo tiver menos lançamentos do que havia no período, o resultado avisa.
- **Arquivo no campo errado:** recusado se já estiver carregado no outro consórcio ou se a maioria das placas for da frota do outro
  (10 ou mais e mais que o dobro). Com poucos veículos reconhecidos a trava não alcança: conferir o campo.
- **Alerta:** "veículo da frota de X abastecido no cartão de Y", comparando a placa com o cadastro de veículos do app.
- **A migração precisa ser aplicada** antes do merge: sem ela os campos do Ticket Log não gravam.

## 27. Custos (Gestão Financeira), etapa 1: carga — `docs/migracao_fin_carga.sql` (2026-11-27, sw v483)

- **Só a carga** (pedido da usuária); as telas do BI de Custos vêm depois. Auxiliar › Carga dos BIs › **Custos (Financeiro)** (`fin_carga`).
- **6 campos:** Extrato, Consulta de Parcelas, Plano de Contas, Orçamento Consolidado, Orçamento Detalhado e Apropriações Manuais.
- **Extrato bruto (30/11/2026):** o campo aceita o relatório "Extrato" exportado do SIENGE, sem tratamento (blocos por conta; `FIN_P` monta a mesma tabela da aba `Lancamentos`). Só passa se bater com cada "Total" de conta, cada "Total da empresa" e o "Total do grupo de empresa" (tolerância de meio centavo); arquivo incompleto é recusado antes de qualquer gravação. O `Extrato.xlsx` tratado continua aceito.
- **Dados crus:** vão só as colunas que o Power Query do Custos 3.0 usa (`FIN_DEF`), sem transformação; linha sem a chave (ex.: total da
  planilha) fica de fora. Tabelas `"20 - financeiro".fin_carga` e `fin_linha` (jsonb, RLS sem policy).
- **Conferência:** `app_fin_carga_finalizar` compara linhas e somas com o que o aparelho leu; se diferir, nada é trocado.
  Isso garante que o banco é igual ao arquivo; a comparação com as medidas do Custos 3.0 fica para a etapa das telas.
- **Acesso:** só admin ou `perfil.fin_carga_acesso` (ninguém por padrão; ainda sem tela de ⚙️). **Nenhuma RPC devolve as linhas.**
  Quem vai **ver** o BI (decisão de 18/11: gestores) entra com as telas.
- Migração **aplicada em produção em 30/11/2026**.

## 28. BI Almoxarifado — tela `almox_bi` · `docs/migracao_almox_bi.sql` (2026-11-30, sw v488)

> **Tela retirada em 2026-12-28 (sw v689):** as páginas de BI descritas aqui foram para `public/bi.html` (§41 a §48). Cargas, banco e regras seguem valendo.

- **Entrada:** só pelo módulo BI (o atalho "BI Almoxarifado" saiu do módulo Almoxarifado em 2026-12-28, sw v685; quem usava por lá entra pelo card BI da Home, §44). **6 páginas:** Visão Geral, Consumo, EPI, Equipamentos e ferramentas, Pendências, Estoque (SIENGE).
- **Fonte:** o que o app já grava (pedidos de material/ferramenta e de EPI, entregas, termos de equipamento, saldo por colaborador `sup_saldo`).
  Posse = mesma regra de `app_sup_controle_posse`. Baixa pendente = item entregue com `baixa_sienge = false`.
- **Estoque:** `sup_bi_estoque` (posição mais recente por obra). O campo **Posições de Estoque Atual voltou** à carga de Suprimentos.
- **Acesso (`almox_bi_pode`):** admin; **Almoxarife** (função ou cargo); cargo que começa com Assistente, Supervisor, Coordenador, Engenheir-, Analista, Gestor ou Gerente; cargos de QSMS,
  Segurança do Trabalho ou Qualidade; e quem é Aprovador 1 ou 2 de alguém. Sem CPF, e-mail, assinatura ou foto no retorno.
- **Medidas:** quantidade só é somada dentro do mesmo item (unidades diferentes não se somam); nos demais casos conta linhas de entrega ou pedidos.
- Migração **aplicada em produção em 30/11/2026**.

## 29. Administração › Colaboradores e módulos do terceiro (2026-11-30)

### Terceiro só com Execução e Fiscalização — `docs/migracao_terceiro_modulos.sql`
- Terceiro = `perfil.modalidade = 'TERCEIRO'`; o `app_me` passa a devolver `terceiro` (a migração só acrescenta a chave na função que já está no banco).
- **Exceção, por enquanto (30/11/2026):** quem já está com material em posse (saldo > 0 ou termo de equipamento aberto; EPI não conta) mantém só o **Almoxarifado** (`app_me.terceiro_almox`). Devolveu tudo, perde.
- Vê o bloco **Execução** (com os mesmos gates de antes) e, se já tiver `fisc_acesso`, o bloco **Fiscalização** (que inclui Cadastro técnico e Biblioteca). Suporte, Em desenvolvimento e Administração somem. Admin e Fiscal não são afetados (o Fiscal segue a regra própria).
- `irPara` e `supGoAct` barram as demais telas (inclusive por notificação). O estado fica no aparelho (`ah_terceiro`) para valer sem internet.
- É uma trava de **telas**. As RPCs dos outros módulos continuam com as permissões que já tinham.

### Módulo Administração (só admin) — telas `admin` e `admin_colab`
- Reúne Colaboradores, Usuários e cargos, Avisos, Telemetria, acesso a Em desenvolvimento e à Fiscalização (Avisos e Telemetria saíram do bloco Em desenvolvimento).
- **Colaboradores** (`docs/migracao_admin_colaboradores.sql`): lista com filtros (situação, consórcio, modalidade, tipo de acesso, cargo e 1º aprovador — os cinco últimos com "Sem …" para achar o campo em branco; as listas só trazem o que alguém usa hoje, sw v667), formulário com os mesmos campos da planilha de usuários, Excel com as mesmas 20 colunas. Só admin **ativo** lê ou grava; vai ao banco só o que mudou; com modalidade TERCEIRO aparecem as marcas de Cadastro técnico e Almoxarifado do terceiro (sw v567, ver "Marcas do terceiro na tela Colaboradores"); `"21 - admin".colab_log` guarda quem, quando, antes e depois.
- Travas no SQL: CPF único entre ativos, aprovador ativo e diferente da própria pessoa, ninguém muda o próprio acesso nem se desativa, o último admin não é rebaixado, Fiscal liga `fisc_acesso`; quem deixa de ser Fiscal perde o acesso, salvo se o admin marcar o campo **Fiscalização**. O CPF também é conferido ao reativar. O Excel sai sempre com o cadastro inteiro.
- **Login** (Edge Function `admin-usuarios`, `verify_jwt=true`): criar conta com senha inicial digitada pelo admin, redefinir senha, trocar e-mail, desativar (bloqueia o login) e reativar. A chave de serviço só é usada depois de confirmar que quem chamou é admin. Se o cadastro for recusado, a conta recém-criada é apagada. Senha não é registrada.
- **Para entrar no ar:** aplicar as 2 migrações **e** publicar a Edge Function (`supabase functions deploy admin-usuarios`). Sem a função, editar o cadastro funciona, mas criar, senha, e-mail e desativar falham.

## 30. Gestão de Pessoas › Horas (ponto) — `docs/migracao_pessoas_horas.sql` (2026-11-30, sw v493)

> **Tela retirada em 2026-12-28 (sw v689):** as páginas de BI descritas aqui foram para `public/bi.html` (§41 a §48). Cargas, banco e regras seguem valendo.

- Quinta aba do BI Gestão de Pessoas, com os dados do ponto que já está no app (não usa arquivo). Mesmas regras da Análise do ponto: ajuste **validado** vale sobre o Kairos, **sem terceiros**, dia parcial fora do percentual. Só recalcula o dia quando há ajuste validado (como a análise em produção; o `migracao_rh_analise_validados.sql` do repositório está desatualizado nesse ponto e leva aviso para não ser rodado).
- Indicadores: pessoas com ponto, horas trabalhadas, horas extras, dias com mais de 2 h extras (CLT art. 59), **jornada sem marcação** (falta do Kairos ÷ jornada prevista), dias contados como falta, atrasos e DSR descontado; por área, gestor, mês e pessoa, com Excel.
- Filtros próprios (empresa, área, cargo, gestor, mês) pelo cadastro do app. Sem CPF, PIS, matrícula, marcações ou justificativa. Acesso igual ao do BI Gestão de Pessoas.
- **Não chamar de absenteísmo:** em 30/11/2026 os 526 dias com falta de novembro eram todos sem marcação e sem justificativa (84 só no feriado de 20/11). A tela avisa.
- Conferido em produção (só leitura): os 13 totais de novembro iguais aos de `app_rh_analise`.
- Banco de horas e adicional noturno **não** entram: em 30/11/2026 vinham zerados na base.

## 31. Gestão Financeira — telas do núcleo (2026-11-30, sw v494)

> **Tela retirada em 2026-12-28 (sw v689):** as páginas de BI descritas aqui foram para `public/bi.html` (§41 a §48). Cargas, banco e regras seguem valendo.

- **Telas** (`fin_bi`, entrada na tela BI): Visão Geral, Fluxo de Caixa, Contas a Pagar e Orçado × Realizado (detalhe do orçado e do realizado na própria página). Filtros: empresa, responsável (coluna **Coordenação** do Plano de Contas), área N3, conta N4 e período. Matrizes e listas com Excel.
- **Motor** (`docs/migracao_fin_bi_motor.sql`): o Power Query do Custos 3.0 em SQL. **Consultas** (`docs/migracao_fin_bi_telas.sql`): `app_fin_bi`, `app_fin_bi_det`, acesso. Aplicar nesta ordem: `migracao_fin_carga` (já aplicado) → motor → telas.
- **Mão de Obra** sai do banco somada (sem credor, histórico, título, documento ou descrição). Saída **sem item de orçamento** continua com histórico, como no BI.
- **Pago** = saídas do extrato nas contas 130085736 e 130086177. Mês de contrato vira no dia 19 (âncora 19/07/2026).
- **Acesso (01/12/2026, por enquanto):** ver = quem é **Aprovador 2** de alguém ativo **ou responsável** por alguma conta no Plano de Contas carregado (coluna Coordenação; casa pelo primeiro nome + todas as palavras, e só se apontar para uma única conta ativa), além de admin e quem sobe arquivos. Todos veem as telas completas. Os responsáveis só passam a valer depois de reenviar o Plano de Contas. A tela de acesso marca só quem sobe arquivos.
- **Carga:** o Plano de Contas passa a gravar `Coordenação` — **reenviar o Plano de Contas** depois do merge; até lá o Responsável aparece como "(sem responsável)".
- **Testes (30/11/2026), com os 6 arquivos do dia:** orçado 100.118.168,40 · pago 6.245.489,95 · a pagar 32.458.465,50; outubro/26: orçado 4.086.031,56 e pago 1.309.977,38 (mesmo pago que o Power BI mostrava em 10/11). Ainda falta comparar tela a tela com o Custos 3.0 atualizado.
- **Fora desta etapa:** Previsão de Pagamento, Econômico, Verificação de Apropriações, Adiantamentos, Reembolsos e Fora das Contas.

- **A migração precisa ser aplicada** antes do merge.

### QSMS campo — foto da resolução (2026-12-01, `docs/migracao_sst_foto_resolucao.sql`, sw v499)

- Na inspeção, item **Não conforme** marcado **Corrigida na hora** ganha o campo **Foto da resolução** (opcional; câmera ou galeria). Grava em `sst_inspecao_item.trat_foto`.
- No detalhe da gestão as fotos aparecem legendadas: **Não conformidade** e **Resolução**.
- Aplicar o SQL **antes** de publicar o app.

### Calendário do Consolidador mais leve (26/11/2026, `docs/migracao_fisc_mes_leve.sql`)

- `app_fisc_mes` calcula o hash direto de `fisc_execucoes` do mês, sem o acumulado de loggers. **Já aplicado em produção** (conferido em 30/11: corpo igual ao arquivo). Se a fórmula de hash de `fisc_linhas` mudar, mudar lá também.

## 32. Projetos — exceção por pessoa na permissão de Obras (`docs/migracao_proj_obras_excecao.sql`, 2026-12-01)

- A permissão de Obras é por cargo. `perfil.proj_obras_acesso` libera uma pessoa **sem mudar o cargo**; é a permissão de Obras completa (VCA e HDD, os dois consórcios). Os avisos de grupo continuam só por cargo.
- **Já aplicado em produção** em 01/12/2026 (16 → 17 pessoas com acesso). A marca de cada pessoa é feita no banco; não há tela.
- Se `migracao_proj_pipeline.sql` for rodada de novo, rodar em seguida este arquivo e `migracao_proj_obras_assistente_eng.sql`.

## 33. Projetos — ramais à parte da rede (`docs/migracao_proj_ramais_1.sql`, 2026-12-01)

- Os ramais saíram da árvore da intervenção e do % da rede. Vivem em `"13 - projetos_obra".ramal` (vínculo `kind`+`gid`, número, OS SIGOS, hidrômetro, imóvel, as-built) e `ramal_etapa` (escavação, assentamento, ligação, reaterro, recomposição — feito/não feito, **foto obrigatória em cada etapa**).
- `proj_trg_estado_pct` tira o bloco "Ramais" de toda gravação da árvore; `app_proj_avanco_registrar` recusa caminho "Ramais ›…" (aplicativo antigo).
- `app_proj_ramais_resumo()` alimenta a faixa "Ramais" da intervenção e do relatório (total, concluídos, %); `app_proj_ramais_qtd` é o campo "Ramais previstos" da Configuração (só Engenharia, só antes de liberar; não remove ramal com dado).
- A rede pode ser concluída com ramal pendente ("Rede concluída · ramais X%").
- A migração recalcula o histórico do Consolidador (hash das linhas e dos dias, % no snapshot), mantendo autor e data das validações. Backups: `_bkp_*_ramais_20261201`.
- Aplicar o SQL **antes** de publicar o app.

### Fase 2 — tela de ramais (`docs/migracao_proj_ramais_2.sql`, app v517)

- Telas `projeto_ramais` (lista por rede: consórcio, DMC, situação, OS) e `projeto_ramal` (ramais de uma rede; aberta pela lista ou por "Abrir ramais" na intervenção).
- Etapa = tocar → câmera → salvo (`app_proj_ramal_etapa`, foto obrigatória em `projetos/ramal/<gid>/<ramal>/`; se a foto não sobe, nada é gravado). "Registrar em sequência" mostra uma etapa por vez, só os ramais que faltam. Data, observação e galeria ficam na ficha. Só online.
- Desfazer (`app_proj_ramal_etapa_desfazer`): quem registrou, na 1ª hora, sem motivo; depois, com motivo. Reaterro que já foi para ensaio não desfaz.
- Ficha (`app_proj_ramal_dados`) salva por campo. Obras adiciona (`app_proj_ramal_add`) e remove ramal sem etapa nem ensaio (`app_proj_ramal_remover`); número removido não é reaproveitado.
- Ensaio (`app_proj_ramal_ensaio`): mesma fila da Qualidade das valas, bloco `av_ramais › Ramal N`; informativo, não trava o pavimento. A fila mostra as fotos do reaterro do ramal.
- Tudo fica em `ramal_evento` (imutável). Lançar/editar: responsáveis de obras; os demais consultam.

### Fase 3 — relatórios (`docs/migracao_proj_ramais_3.sql`, app v518)

- Base: `"13 - projetos_obra".ramal_dia(de, ate)` — 1 linha por ramal × dia com etapa (etapas do dia, fotos, quem, GPS, se fechou as 5 nesse dia).
- **Contagem em dobro:** ramal com **OS SIGOS executada conta só pela OS**. No Consolidador a linha do ramal aparece com 0 ("pela OS SIGOS"); no RDO e na vitrine ele sai da linha do AcquaHub.
- **Consolidador:** atividade **"Ramais das redes"** em `fisc_execucoes` (1 registro por ramal × dia; soma 1 no dia em que fecha as 5 etapas; unidade `ramal`). Dia sem etapa de ramal não muda de hash; etapa lançada em dia já validado faz o dia aparecer como "mudou". No relatório Excel, gestor/agrupamento = Rede de água quando não há OS.
- **RDO:** linha `app:ramais` por dia × ZA (concluídos + etapas do dia; detalhe por ramal). Os ensaios de reaterro dos ramais já entravam na linha de ensaios.
- **Vitrine:** 1 item por rede × dia na família "Obras (projetos)".
- **Vínculo de OS:** `vw_os_vinculo` ganhou projetos/"OS do ramal" e "OS da recomposição do ramal" (ref = id do ramal), com divergências; `app_sigos_os_corrigir` corrige os dois e grava em `ramal_evento`.
- O painel "Linha do tempo" é gerado fora do app (`COPASA/scripts/linha_do_tempo`), 1 serviço por etapa de ramal.
- Fora desta fase: `bi_producao_redes` (BI Produção) lê só `intervencao_avanco`, sem ramais.
- Ramal de rede sem consórcio (`vw_iv.consorcio` nulo e sem avanço) não entra nos relatórios por ZA.

### Fase 4 — matrícula e mapa (`docs/migracao_proj_ramais_4.sql`, app v519)

- Cada ramal pode ter **uma matrícula** do cadastro (`ramal.matricula`; índice único por rede). Vínculo em dois lugares: na ficha ("Vincular") e no mapa da rede ("🗺️ Mapa e matrículas").
- `app_proj_ramal_ligacoes(kind,gid)`: traçado + ligações até 30 m (o app sugere até **15 m**; 30 m é opção), com endereço, situação, HD do cadastro, distância e posição ao longo da rede. Ordem da lista: distância da foto do ramal (GPS da etapa, `gps` em `app_proj_ramais_listar`); sem GPS, posição ao longo da rede.
- `app_proj_ramal_matricula(id, matricula|null, confirma)`: só responsáveis de obras; recusa matrícula fora do cadastro ou repetida na rede; pede confirmação (`{"confirma": texto}`) quando já está em outra rede ou a ligação está a mais de 30 m. Preenche o nº do imóvel só se vazio; o hidrômetro do ramal não é preenchido (pode ser novo). Grava em `ramal_evento`.
- Cuidado: há redes desenhadas em duplicidade (ex.: gid 79/138, 126/139, 199/314) — por isso entre redes é aviso, não trava.

### Fase 5 — mapa numa área maior + provável troca (`docs/migracao_proj_ramais_5.sql`, app v532)

- `app_proj_ramal_ligacoes` passou a devolver as ligações **até 80 m** da rede (`area: 80`) e, em cada uma, **`prov`** = provável troca de ramal: a rua mais próxima da ligação é a mesma do ponto da rede mais perto dela (eixos de `logradouros`, até 60 m), a projeção cai **dentro do trecho** (não antes do I nem depois do F), fica **do mesmo lado da rua** que a rede (a linha ligação → rede não cruza o eixo) e a até 40 m. Conferido contra a quantidade prevista pela Engenharia em 14 redes (ex.: gid 10 → 37/37, gid 16 → 42/42, gid 3 → 29/36).
- Mapa "🗺️ Mapa e matrículas": mostra **todas** as ligações até 80 m, todas do mesmo tamanho (cor = situação; com ramal segue verde com o rótulo R‹nº›) e a contagem ligações × ramais previstos. **Destaque/filtro de provável troca retirado em 2026-12-02 (app v534)**: o critério não ficou bom para pôr em evidência; o banco ainda devolve `prov`, sem uso no app.
- A lista do Vincular na ficha segue pelo raio 15/30 m (não mudou). App antigo (≤ v531) ignora `prov` e continua filtrando por `d`, então o SQL pode entrar antes do front.

### Fase 6 — cadastro do imóvel, trava da execução, 2 OS e módulo "Ramal de intervenções" (`docs/migracao_proj_ramais_6.sql`, app v533)

- **Cadastro do imóvel obrigatório antes de qualquer etapa:** matrícula (mapa ou digitada; `app_proj_ramal_matricula` confere no cadastro de ligações e traz endereço, complemento, bairro e HD do cadastro), **foto da fachada**, **foto do cavalete**, **foto do HD** (`ramal.foto_fachada/foto_cavalete/foto_hd`, `app_proj_ramal_cad_foto(id,tipo,foto,lat,lon,precisao)`; a da fachada grava `cad_lat/cad_lon` se GPS ≤ 50 m) e **nº do HD** (coluna `hidrometro`, que passou a ser o HD encontrado no imóvel). `ramal_cad_falta(r)` diz o que falta; o trigger `ramal_cad` preenche `cad_em/cad_por` quando completa (= habilitado) e, depois da 1ª etapa, recusa deixar o cadastro incompleto. `app_proj_ramal_etapa` recusa etapa sem cadastro.
- **OS:** `os_sigos` = OS da substituição, `os_recomp` = OS da recomposição. **Finalizado** = as duas executadas no SIGOS (`ramal_sg(os)` lê `"17 - sigos".vw_os_situacao`). 5 etapas sem as 2 OS = "Executado · aguardando SIGOS". As etapas seguem lançadas no AcquaHub; Consolidador/RDO não mudaram (continuam contando as 5 etapas / OS executada).
- `ramal_json(r)` monta o ramal para as telas (`app_proj_ramais_listar` e `app_proj_ramais_exec`): + fotos, `cad_falta`, `cad_em/cad_nome`, `cad_gps`, `sg {os,rec}` e `lig` com bairro, complemento e posição da matrícula. `app_proj_ramais_resumo` ganhou `habil` e `final`.
- **Ficha do ramal** em 2 blocos: "1 · Cadastro do imóvel" (vínculo, 3 fotos com câmera, nº do HD com aviso se difere do cadastro comercial, 🧭 Navegar até o imóvel) e "2 · Execução da substituição" (2 OS com selo do SIGOS, as-built, observação). Sem cadastro, o cartão troca as etapas por "📋 Cadastro do imóvel pendente — falta …"; a sequência só mostra habilitados. Filtros novos: cadastro pendente, aguardando SIGOS, finalizados.
- **Módulo "Ramal de intervenções"** (card 🚰 na Home › 🛠️ Execução, tela `ramal_exec`, sem gate — lançar continua só para responsáveis de obras): só ramais habilitados de todas as redes (`app_proj_ramais_exec`), com fotos da fachada e do HD, endereço, bairro, matrícula, HD, rede e situação; ordena pelo mais perto (GPS), filtro de consórcio/situação/busca, mapa com popup (foto da fachada, Navegar, Executar). "Executar ›" abre `projeto_ramal` só com aquele ramal (`pjRmOpen(id,'exec',ramalId)`, volta para o módulo).
- **Vinculação × execução (2026-12-02, app v535, só front):** a tela de ramais da rede (Projetos › Ramais e "Abrir ramais" da intervenção) é a **vinculação**: cartão sem etapas (cadastro pendente ou "✓ Cadastro completo · Abrir na execução ›") e ficha só com cadastro do imóvel + OS da substituição/recomposição + observação. **As-built (A1/A2/A3/P1), etapas (escavação, assentamento, ligação, reaterro, pavimento), ensaio e "Registrar em sequência" só na execução** (`rm.exec`, `pjRmOpen(id,'exec',ramal,de)` — aberta pelo módulo Ramal de intervenções ou pelo "Abrir na execução ›", que volta para a rede).
- Cuidado: aplicar o SQL **junto com o merge** — com o SQL e o app antigo, ninguém consegue lançar etapa (o app antigo não tem as fotos do cadastro). Sem o SQL, o app novo não trava (sem `cad_falta`).


### Fase 7 — ramais vêm da rede antiga substituída (`docs/migracao_proj_ramais_7.sql`, app v561)

- Toda rede de intervenção é **substituição**: a nova entra e a antiga (cadastro COPASA, `"2 - infra_agua".rede`) é desativada. Quem estava ligado na antiga precisa ter o ramal passado para a nova.
- **Relação rede nova × rede antiga** em `"13 - projetos_obra".iv_rede_antiga` (`kind`,`gid`,`consorcio`,`nu_trecho`, `sobre_m`, `comp_m`, `diametro`), calculada por `proj_rede_antiga_calc(gid)`: trecho antigo da mesma ZA a até **5 m** da rede nova, com ≥ 30 m dentro da faixa (ou ≥ 10 m e ≥ 30% do trecho); rede grossa (Ø ≥ 150) só entra se a nova também for Ø ≥ 150. Recalcula sozinha quando muda o traçado, o DN ou a cidade da rede (trigger `z_rede_antiga` em `intervencoes_lineares`). Os papéis `gis_*` leem a tabela.
- **Ramais afetados** (`proj_ramais_afetados(gid)`): ligações **Reais e Inativas** cujo `ligacoes.nu_trecho` (= `NU_TRECHO_` do cliente COPASA, trecho de rede de água; `NU_TRECHO1` é trecho de logradouro) está na relação **e** cujo ponto provável de tomada (ponto do trecho antigo mais perto do imóvel) fica a até 5 m da rede nova — assim o pedaço do trecho antigo que não é substituído não entra. Factíveis/potenciais ficam de fora. Conferido em 03/12/2026 contra a quantidade que a Engenharia previa (ex.: gid 47 26×27, 79 32×33, 21 42×42).
- **Configuração:** o campo "Ramais previstos" saiu. A Engenharia responde **"Haverá troca de ramal?"** Sim/Não (`iv_troca_ramal`, `app_proj_troca_ramal_set`, só com a configuração aberta; desligar com ramal lançado é recusado). Sim → `proj_ramais_sync(gid)` cria **1 ramal por matrícula afetada**, numerado na ordem ao longo da rede nova, com nº do imóvel do cadastro. O cartão mostra quantos imóveis estão na rede antiga (`app_proj_troca_ramal_lista`: `ativo`, `afetados`, `trechos`).
- **Tela de ramais da rede:** sem "+ Adicionar ramal", sem "Remover ramal" e sem Vincular/Trocar/Desvincular matrícula (a matrícula é a da relação). Botão **↻ Atualizar com o cadastro** (`app_proj_ramais_sync`, Obras/Engenharia): entra ligação nova da rede antiga; sai a que deixou de estar, **se não tiver nada lançado** (com dado fica — conta em `ficaram_fora`). O mapa mostra a rede nova (azul), a **rede antiga substituída** (vermelho tracejado) e só os imóveis afetados (verde = com ramal; cinza = fora da lista).
- `app_proj_ramais_qtd`, `app_proj_ramal_add` e `app_proj_ramal_matricula` passaram a recusar com mensagem ("atualize o app"); `app_proj_ramal_ligacoes` devolve `antiga` (trechos substituídos) e `lig` = só os afetados.
- **Carga inicial:** relação de todas as redes; troca **ligada** nas 71 redes que já tinham ramais previstos e desligada nas demais (a Engenharia decide). Os 1.546 ramais "de quantidade" (nenhum com matrícula, etapa, ensaio, OS ou cadastro) foram trocados pelos da relação; os 2 com nº do imóvel digitado (gid 2 e 17) ficaram, sem matrícula.
- Cuidado: aplicar o SQL **junto com o merge** (o app antigo mostra o campo de quantidade e recebe a mensagem de "atualize o app"). Redes desenhadas em duplicidade (gid 79/138, 126/139, 199/314) recebem os mesmos imóveis nas duas.

### Fase 7b — campo × painel, nome do cliente e ramal desativado (`migracao_proj_ramais_7.sql` §5, app v561)

- **Ramal de intervenções = tela de campo.** `app_proj_ramais_exec` lista **todos os ramais ativos** das redes com troca ligada (antes: só os de cadastro completo). Filtro novo **Cadastro pendente** (laranja no mapa); o botão do cartão é **📋 Cadastrar ›** até o cadastro do imóvel ficar completo, depois **Executar ›**. O cartão mostra endereço + complemento, **nome do cliente**, matrícula, HD (do cadastro quando ainda não informado), **coordenadas**, 🧭 Navegar e distância do GPS; a busca acha pelo nome.
- **Projetos › Ramais = painel.** A ficha fica só leitura (fotos, nº do HD, OS e etapas são lançados no campo; "Abrir no campo ›"). Seção **Controle**: **Desativar ramal…/Reativar ramal…** com **motivo obrigatório** (≥5 letras), para Engenharia **e** Obras (`app_proj_ramal_ativo`). Só desativa sem etapa nem ensaio. Desativado: some do campo e do resumo (`app_proj_ramais_resumo` conta só ativos + `desativados`), não recebe lançamento (`ramal_abre` recusa) e a sincronização não o recria (a matrícula continua lá). Filtro "Desativados" no painel; eventos `desativado`/`reativado` no histórico.
- **Nome do cliente (LGPD):** tabela **restrita** `"13 - projetos_obra".cliente_nome(matricula, nome, fonte)` — RLS sem política, sem grant para `authenticated`/`gis_*`. Guarda **só o 1º e o 2º nome** (com a partícula: "Maria de Fatima"), gerados na máquina por `scripts/atualizacao_cadastro/15_carga_nomes.py` a partir do `NO_CLIENTE` do cliente.dbf (o nome completo não sobe). Carga via `app_cliente_nome_carga` (só service_role; arquivo mais antigo não sobrescreve). O app só vê o nome pela ficha do ramal (`ramal_json.cli`), ou seja, só de imóvel com ramal em rede com troca ligada, e só para Obras/Engenharia. Primeira carga: arquivos de 07/07/2026 (134 mil matrículas; ~420 ligações criadas depois ficam sem nome até um arquivo novo).

- **Mapa da tela de ramais (v576):** além da rede nova (azul) e dos trechos antigos substituídos (vermelho tracejado), mostra em lilás fosco as **demais redes existentes do cadastro técnico até 80 m** (`app_proj_ramal_ligacoes.existente`, com trecho, Ø, material e distância à rede nova no tooltip), para julgar a relação — ex.: rede da outra calçada logo fora dos 5 m.

### Fase 8 — lista automática na carga diária e ficha em 3 fases (`docs/migracao_proj_ramais_8.sql`, app v660)

- **Carga diária:** `app_ligacoes_pos_sync` (fim do `9_sync_ligacoes.py`) passa a chamar `proj_ramais_sync_todas()`: recalcula a relação de todas as redes e sincroniza as que têm a troca ligada. Devolve `ramais: {entraram, sairam, redes_alteradas}`. **Trava:** se sairiam mais de 20 ramais e mais de 10% do total (arquivo com `NU_TRECHO_` vazio, por exemplo), nada muda e volta `ramais.erro`; a parte dos HD segue normal.
- Ramal **desativado** não é mais apagado pela sincronização enquanto a troca estiver ligada (a decisão e o motivo ficam).
- **Duas visões (pedido de 22/12/2026), mesma base (`app_proj_ramais_exec`):**
  - **Campo** (`ramal_exec`, `rx*`): alternador **Lista | Mapa**, sem cartões; lista de 60 em 60, do mais perto para o mais longe. Tocar no imóvel abre só aquele ramal (`rm.exec`), com o trabalho do encanador: 1 Cadastro do imóvel → 2 Execução (5 etapas com foto; libera com o cadastro completo) → 3 As built (abre junto com a execução desde a v666). **Sem OS SIGOS e sem histórico.** Situações em `RX_SIT`; concluído = 5 etapas + as built com as 4 medidas.
  - **Gestão** (`projeto_ramais`, `rmt*`): alternador **Ramais | Redes**. Ramais = tabela com 1 linha por ramal ativo: etapa atual (`rmtEt`), OS da substituição e da recomposição **editáveis na linha** (Obras; `app_proj_ramal_dados`, avisa OS repetida), selo do SIGOS, data e foto de cada etapa, as built e Exportar Excel. Filtros: consórcio, DMC, rede, etapa e situação das OS (`RMT_OS`), com contagem que respeita os outros filtros. O endereço abre a ficha (dados do campo só leitura + OS + desativar + histórico). Redes = a lista por rede de antes; os desativados só aparecem dentro da rede.
- **Busca e ordenação da gestão (2026-12-28, sw v693, só front):** a busca das abas Ramais e Redes e a do campo usam `rmBusca(txt)` (devolve o teste a aplicar numa lista de campos): todas as palavras, sem acento e sem ligar para separador, então "AL 13" = "AL13" = "AL-13" = "AL_13". Antes a comparação era literal e só achava a rede com o nome escrito igual. Sigla de até 4 letras (ou "ramal") + número vira um termo só, em sigla inteira: "AL 13" não casa com "Rua Portugal 130". Passou a olhar também folha/ID da rede (`iv.ref`), DMC, complemento e HD do cadastro. **Clicar no cabeçalho** da tabela ordena (de novo = inverte; `RMT_ORD`/`rmtCmp`, estado em `rmtF.ord`/`dir`): vazio sempre no fim, empate pelo código da rede + nº do ramal, etapa na ordem do processo; o Excel sai na ordem da tela. A busca do campo (`ramal_exec`, `rxVis`) usa o mesmo `rmBusca` e também olha código, nome e DMC da rede (via `PJ_IVS`; a RPC só manda o ID).
- A etapa "Pavimento" passou a se chamar **Recomposição**.
- **Ficha do campo no padrão da OS de VRP (v666, 28/12/2026, só front):** `ramal_exec` e a ficha (`rxFicha`) reaproveitam os componentes `.vm*` da execução de VRP (§15) no tema normal do app: cabeçalho `.vmhd` (situação, endereço, cliente, matrícula, bairro, rede, Navegar), barra `.vmstep` tocável, fotos em quadros `.vmphoto`, `.vmopt` e `.vmnav` (‹ Etapa anterior / Próximo ›). **Uma etapa por tela** (`rm.passo`: 1 Cadastro, 2 Execução, 3 As built); ao abrir, vai para a que falta. Só `.rxw`/`.rx*` ajusta letra e área de toque (mín. 44 px). Cada foto e campo **salva na hora**; a navegação só troca de tela. O **as built (A1/A2/A3/P1) abre junto com a Execução** (`rmLib`: cadastro completo ou etapa já registrada), sem esperar o reaterro; sem o cadastro, Próximo avisa o que falta. A trava é só da tela: no banco, `app_proj_ramal_dados` só confere permissão e ramal ativo. **As 4 medidas são obrigatórias** para o ramal sair de "Falta o as built" (`rmAsb`; antes bastava uma), no campo e na gestão (coluna "n de 4"). Na Execução só a próxima etapa é botão, e a pergunta do ensaio fica entre o reaterro e a recomposição. Sem nº do HD informado, a ficha mostra o do cadastro da COPASA e pergunta "O nº no medidor é este?" (Sim grava, "Não, digitar" abre o campo). Saíram da ficha do campo: aviso sob o nome do cliente, coordenadas/Copiar (seguem na ficha da gestão), a lista "Falta …" e "Salva sozinho…". Cuidado: foto e etapa exigem internet (não passam pela fila offline).
- **Ficha do campo em passos (v662, `rxFicha`; aparência e as built mudaram na v666, acima):** um passo de cada vez, de cima para baixo: 1 Cadastro do imóvel → 2 Execução → 3 As built. Na execução, só a próxima etapa tem botão. **Ordem obrigatória** (app e banco, `migracao_proj_ramais_9.sql`): escavação → assentamento → ligação → reaterro → ensaio de compactação → recomposição. A recomposição só libera com o ensaio dispensado (resposta "não") ou aprovado pela Qualidade; desfazer é da última para a primeira. Vale só para os ramais: a árvore das redes segue sem trava de ensaio. A ficha da gestão (`pjRmFicha`) ficou só com leitura + OS.

- **Cuidado (22/12/2026, `docs/migracao_proj_pipeline_resumo_rapido.sql`):** `app_proj_pipeline_resumo` levava ~7 s porque o `proj_calc` era recalculado a cada uso da coluna; com `as materialized` leva ~0,9 s. Função STABLE cara usada em várias colunas = sempre CTE `as materialized`. Se ela estoura os 8 s, `iv.pipe` fica nulo e o app mostra "Execução fechada".

### Cabeçalho da intervenção (app v520, só front)

- `projeto_det` abre com um cartão único (`pjHdHtml`): tipo/status, nome, folha e ID, ruas; **mapa** (`pjHdMapa`) com traçado I/F ou ponto, contorno do DMC e "Você"; **🧭 Navegar** (redes: leva ao início; "Ir até o fim (F)" é o segundo botão); % com "Falta: …" (3 primeiras); OS SIGOS com selo, extensão, diâmetro, material, DMC, consórcio, responsável, primeiro/último avanço e pendências por ator. Campo vazio não aparece (OS e diâmetro avisam "Não informado").
- Cuidado: o mapa é um só (`pjMaps.det`) e é reencaixado a cada `pjRenderDet`; nunca recriar. No celular o arrasto só liga em tela cheia (⛶) para não prender a rolagem. `projeto_cfg` segue com `pjSpecs`.

### Busca de intervenções (app v521, `docs/migracao_proj_busca_os.sql`)

- Campo no topo de `projeto_campo` e `projeto_sup` (`pjBusca`, estado `pjFq` comum às duas): folha, ID, nome, DMC, tipo, responsável, consórcio, ruas/bairro e OS SIGOS. Ignora acento, maiúscula e separador; várias palavras = todas. Soma com os outros filtros, no mapa e na lista; os chips de prazo e o texto descritivo do topo saíram (o prazo segue nos chips de ator de cada intervenção e em Pendências); Enter com 1 resultado abre a intervenção.
- A OS vem em `app_proj_pipeline_resumo` (`os`); sem a migração a busca só não acha pela OS.

### Plano de ataque (app v522, `docs/migracao_proj_plano.sql`) — sem card no hub desde a v632

- `projeto_plano` (Projetos › Obras, prefixo `plt`) é um menu com dois botões, **Tarefas** e **Cronograma** (v523); os dois abrem `projeto_plano_v` (`pltAbre(tab)`), que guarda o filtro de responsável de cada um (Tarefas no meu nome, Cronograma com todos). Tarefas com rede, responsável e data prevista; não altera etapas nem o % das intervenções.
- **Tarefas**: abre no nome de quem entrou (`plano_equipe.uid`), por dia (atrasadas, não realizadas, hoje, próximas, sem data). Cada cartão traz mapa com o ponto e o traçado das redes (`pltMapa`), 🧭 Navegar, Realizado e Não realizado (motivo e data sugerida). Os mapas são criados só perto da tela (IntersectionObserver) e destruídos depois; tela cheia usa `pjMapCheio` em `pjMaps.plano`. Toque no mapa expande.
- **Cronograma** (`pltCrono`): Gantt por dia, agrupado por rede, responsável ou serviço; data anterior tracejada; cartões filtram a situação; Exportar gera CSV.
- **Gestor** (`plano.gestores` + admin): reprograma data/responsável de uma ou várias (`app_plano_reprogramar`; `prevista_orig` não muda depois de definida) e ajusta o ponto no mapa (`app_plano_local`).
- Sem rede: lista em `localStorage` (`plt_<uid>`) e lançamentos na fila (`plano-<uuid>`); `p_op` evita duplicar, e um "não realizado" antigo da fila não desfaz o que foi feito ou reprogramado depois. Online, vale a hora do banco.
- Quem informa: responsáveis de obras, donos de equipe no plano e gestores. Desfaz: quem informou ou o gestor. Histórico em `plano_evento`.
- As tarefas são carregadas direto no banco (o repositório é público); `loc_prec`: numero, esquina, rua (aproximado), rede (sem endereço), ajustado.

### Terceiro com Suprimentos (2026-12-02, `docs/migracao_terceiro_suprimentos.sql`)

- `perfil.terceiro_suprimentos` liga o Suprimentos para um terceiro mesmo sem material em posse (no início, as 6 contas da PAVITHA, HDD/ZA1004; 30 contas marcadas em 07/12/2026). `terceiro_com_material` passou a considerar a marca. Desde a sw v567 é editada na tela Colaboradores (campo **Terceiro · Almoxarifado**, ver "Marcas do terceiro na tela Colaboradores").

## 34. Piloto · Rastreamento das equipes em campo — telas `piloto` (hub) / `piloto_mon` / `piloto_ger` / `piloto_hist` · `docs/migracao_rastreio_piloto.sql` + `docs/migracao_rastreio_vinculo.sql` + `docs/migracao_rastreio_gestor_equipe.sql` + `docs/migracao_rastreio_app_proprio.sql` + `docs/migracao_rastreio_aparelhos_historico.sql` + Edge Function `rastreio-ingest` + `docs/migracao_rastreio_pulso_2s.sql` (2026-12-03, sw v539 → v631)

- **Onde:** card 📍 **Piloto** em 🚧 Em desenvolvimento; gate `ME.dev_acesso` (admin sempre) no `homeGate()`, em cada tela e nas RPCs (`public.rastreio_pode()`), igual à Vitrine.
- **Origem dos dados:** só o app próprio **AcquaHub Suporte** (até a 1.3 chamado "AcquaHub Rastreio"; ver abaixo) no celular corporativo, no tempo entre pulsos definido para cada aparelho, parado ou andando. O AcquaHub (PWA) não rastreia: PWA não manda GPS em segundo plano.
- **Edge Function `rastreio-ingest`** (`verify_jwt=false`, o app não tem login): **só aceita POST com o header `x-rastreio-app`** (versão do app) — qualquer outra origem leva **403** e nada é gravado (desde 2026-12-07, sw v562; antes aceitava também outros apps de rastreio). Corpo `{device_id, location[], estado, eventos[]}` (`location.coords` com `speed` em m/s e `battery.level` 0–1). Posições pela RPC `public.rastreio_ingest(jsonb)` e o resto por `rastreio_app_sync` (só `service_role`). Aparelho desconhecido entra sozinho, sem pessoa. Os aparelhos de outros apps que existiam ficaram sem enviar; os sem pessoa somem pela retenção de 48 h.
- **Schema `22 - rastreio`** (*app-only*, RLS sem policy): `aparelho` (id = número de série do celular, **`perfil_id`** = pessoa vinculada, `vinculado_em`/`vinculado_por`, `visto_em`; `nome`/`za`/`ativo` são da v539 e só ficam por compatibilidade), `posicao` (1 linha por envio: `ts` do GPS, lat/lon 4326, precisão, km/h, rumo, bateria %, em movimento) e `vinculo` (histórico: início/fim, quem, motivo). Índice único parcial: 1 aparelho por pessoa e 1 pessoa por aparelho.
- **Pessoa = base do AcquaHub:** nome, cargo, **área** (`perfil.area`), **apropriação** (`perfil.codigo_area`), projeto, ZA (`perfil.consorcio`) e **gestor** (= Aprovador 1/2: `perfil.aprovador_uuid`/`aprovador2_uuid`, o mesmo "gestor direto" do resto do app) vêm do `perfil` vinculado.
- **Tipo de equipe: removido na v542** (o usuário preferiu só a apropriação). Ficam no banco, sem uso pelo front: `aparelho.equipe_tipo`, `vinculo.equipe_tipo`, o parâmetro `p_equipe` de `app_rastreio_vincular` e `app_rastreio_equipe_salvar` — mantidos para o app em cache v541; podem sair depois.
- **Retenção de 48 h:** job pg_cron `rastreio_retencao_48h` (diário, 03:15 UTC = 00:15 em Brasília) apaga posições com mais de 48 h e aparelhos **sem pessoa** que pararam de enviar há 48 h. Substituiu o job de 90 dias da v539. O histórico de vínculos (`vinculo`) não é apagado.
- **RPCs:** `app_rastreio_mapa(p_dia)` (aparelhos + pessoa + última posição + trajeto do dia, pontos com precisão >150 m fora do trajeto; devolve também `nome`/`za`/`ativo` para o app em cache v539), `app_rastreio_pessoas()` (perfis ativos com área/apropriação/gestor e o aparelho atual), `app_rastreio_vincular(p_aparelho, p_perfil, p_equipe default null)` (v541 trocou a assinatura de 2 args; o default mantém o app em cache funcionando; recusa aparelho já vinculado e pessoa que já tem aparelho), `app_rastreio_desvincular(p_aparelho, p_motivo, p_apagar)` (`p_apagar` apaga o aparelho e as posições). O mapa devolve também `gestor_id`/`gestor` e `gestor2_id`/`gestor2` (e `equipe_tipo`, sem uso desde a v542). `app_rastreio_aparelho_salvar` (v539) segue no banco só para o app em cache — pode sair depois.
- **Telas (`rt*` / `rg*` / `rp*`):**
  - `piloto` = hub com quatro botões: 🗺️ **Monitoramento** (`piloto_mon`), 📍 **Serviços programados** (`piloto_prog`, v623), ⚙️ **Gerenciar aparelhos** (`piloto_ger`) e 🕘 **Histórico dos aparelhos** (`piloto_hist`).
  - `piloto_prog` (2026-12-15, sw v623, `docs/migracao_rastreio_servicos.sql`) = **Serviços programados**: mesmo layout do Monitoramento (classe `.rtmon` nas duas telas; o CSS que era `#piloto_mon …` virou `.rtmon …`) com tudo o que está programado num mapa só e as **pessoas por cima** (posição atual, `app_rastreio_mapa`). **Serviço e pessoa não são ligados** (decisão de 15/12; a 1ª versão casava o responsável da OS com o perfil pelo nome e ligava pino × serviço com distância — removido): a tela mostra só onde estão os serviços e onde estão as pessoas. RPC **`app_rastreio_servicos()`** (definer, gate `rastreio_pode()`, ~125 ms, ~360 KB) devolve `{hoje, sigos, pesquisa, vrp, projetos}`: **SIGOS** = carteira aberta (`"17 - sigos".os_aberta`) nos status PR/RE/PE/AV (a tela mostra só **Programada** por padrão; Recebida, Pendente e Agendamento vencido são caixas opcionais), ponto pela ligação da matrícula ou pelo endereço geocodificado (`geo_endereco`); **Pesquisa programada** = trechos `programacao_pesquisa` pendentes agrupados por colaborador (MultiLineString simplificada); **VRPs** = `vrp_os` com status `programada`; **Projetos** = intervenções não concluídas com `intervencao_programacao` (linha/ponto + datas + fase do dia no popup). **v624 (15/12):** sem filtro de período — sempre toda a programação existente; o SIGOS vem com `fam` = família do código (`sigos_cod_info`, a mesma de OS Pendentes/Vitrine/RDO, "Sem cadastro" fora do PDF) e a caixa **No mapa** abre o SIGOS por família (cor `OA_FAM_COR`, contagem na situação escolhida); a situação no SIGOS (Programada por padrão / Recebida / Pendente / Agendamento vencido) foi para o bloco Filtros. **v626 (15/12):** as pessoas seguem uma **janela fixa de rastreio: hoje das 07:00 até agora, no máximo 20:00** (13 h; `SP_J0`/`SP_J1`) — só entra no mapa/lista quem tem posição na janela (antes das 07:00 a lista avisa que o rastreio começa às 07:00), o pino fica na última posição dentro dela e o cabeçalho mostra "rastreio 07:00–HH:MM". **Clicar na pessoa** (lista ou pino) liga/desliga o **trajeto** desde 07:00 (várias ao mesmo tempo, cor por pessoa `RT_TRAJ_COR`, enquadra ao ligar), desenhado pela mesma `rtTrajCamada` do Monitoramento (agora com mapa e pontos opcionais). **v627 (15/12) — painel em três partes:** no topo busca + limpar e consórcio (vale para serviços e pessoas); **Serviços** = situação no SIGOS + categoria (subgrupos SIGOS por família e AcquaHub: pesquisa, VRPs, projetos); **Pessoas** = gestor (1º/2º aprovador, "(sem gestor)") e área (= apropriação, rótulo "área · apropriação"), opções montadas de quem tem posição na janela, "Mostrar no mapa" no cabeçalho, e a lista. Painel: busca (OS, endereço, serviço, família, pessoa) + limpar; Filtros (consórcio + situação no SIGOS); **No mapa** (SIGOS por família · AcquaHub: pesquisa, VRPs, projetos · Equipes: pessoas); **Pessoas** com posição (clicar centraliza no pino). Posições a cada 60 s, serviços a cada 5 min, só com a tela aberta (`spParar` no `irPara`).
  - `piloto_mon` = mapa (`mapAddCamadaBase` + `mapAddLimiteZA`) só com aparelhos vinculados; cor pela idade da última posição (azul ≤10 min — era verde até a v580 —, amarelo ≤15 min, vermelho = **sem sinal** >15 min até 12 h, cinza = desligado); toast quando alguém *passa* a ficar sem sinal com a tela aberta (`rtAvisarNovos`, compara com a carga anterior). **Sem posição (2026-12-15, sw v622):** quem está vinculado mas não tem posição nas últimas 48 h (a posição mais velha é apagada) entra na lista e na contagem de **Desligado**, no fim, sem pino, com "sem posição desde DD/MM HH:MM" (último contato, `visto_em`) e caixa desabilitada; clicar abre o Histórico do aparelho. Some da lista com a faixa de horário ligada. Antes ficava só uma frase "n pessoa(s) … ainda sem posição". **Layout da Mobilização social (2026-12-09, sw v579):** tela larga (até 1800 px) com **painel à esquerda** (`.rtside`, fixo ao rolar, reaproveita `.msfil`/`.msbox`/`.msck` do `mobsoc`) e **mapa grande à direita** (`#rtMap` = altura da janela − 150 px; no celular empilha: filtros › mapa › pessoas). Painel: busca com o botão-ícone **limpar filtros** (`#rtLimpa`, funil riscado) ao lado; caixa **Filtros** sempre à vista (gestor — Aprovador 1 ou 2, opção "sem gestor" —, apropriação "código · área", ZA e "Trajeto das / às"; o filtro de **Área saiu na v580** por repetir a apropriação); caixa **Situação do sinal** com caixas de seleção e contagem em 2 colunas (várias ao mesmo tempo, `rtStOff`); caixa **Pessoas** (contagem "n de m", Todas/Nenhuma) que ocupa o resto da altura até o pé do mapa, com **caixa de seleção por pessoa** (`rtOff`, desmarcada some do mapa). Os `select` da tela não ficam com o contorno azul fixo da regra global `input:focus,select` (só no foco por teclado). O botão ☰ Filtros, os chips e as pílulas de contagem saíram. **Trajeto de várias pessoas (2026-12-09, sw v581):** cada linha da lista com trajeto hoje tem um botão de trajeto (`rtTrajIds`) que liga/desliga o trajeto daquela pessoa sem esconder as outras e enquadra os trajetos ligados; com 2+ trajetos no mapa cada pessoa ganha uma cor própria (`RT_TRAJ_COR`, sem azul/amarelo/vermelho/cinza da situação; `rtTrajCores`) na linha, nas setas/pontos, na borda do pino e no botão; com 1 só, segue a cor da situação. **Passar o mouse no pino** mostra o nome completo, área · apropriação e a situação (`rtTip`, tooltip do Leaflet). "Trajeto do dia" e "Ver todas" flutuam sobre o mapa. Filtro em `rtFiltra`; **trajeto do dia (v544, `rtTrajCamada`)**: linha ligando os pontos + **pontos clicáveis** (tooltip com a hora; popup "Passou às 14:32" ou "Parado das 12:11 às 12:27 (16 min)" + Google Maps; pontos seguidos a menos de 50 m do centro do grupo viram uma parada; o 1º ponto do dia é preto, "início do dia") + **setas SVG com o sentido** do percurso (~12 por trajeto, mínimo 150 m entre elas, ângulo do trecho projetado); popup aberto de um ponto se mantém na recarga de 60 s (`rtPopKey`). **Faixa de horário (2026-12-08, sw v572):** "Trajeto das / às" (`rtJanela`/`rtTrajDe`, só no navegador, sobre o `traj` de hoje que o `app_rastreio_mapa` já manda) recorta o trajeto à faixa, liga o trajeto de todos e deixa no mapa/lista só quem tem posição na faixa; o pino continua na posição atual; início maior que o fim atravessa a meia-noite; o 1º ponto vira "início da faixa". **Pessoa em foco:** clicar no nome na lista ou no pino deixa **só ela** no mapa (com o trajeto do dia, enquadrado) e mostra "Só Fulano no mapa ✕" no topo da lista; "Ver todas" ou o ✕ voltam. Linha da lista: caixa + nome + idade da posição na cor da situação + bateria (vermelho ≤15%) e gestor · área · apropriação · parada/em deslocamento (texto inteiro no `title`); popup do pino com cargo/gestor/área/apropriação/projeto, os **alertas do celular** (v555, só se houver) e "Navegar até a pessoa" · "🕘 Histórico"; aviso de aparelhos enviando sem pessoa (abre o Gerenciar). Recarrega a cada 60 s só enquanto aberta (`rtParar` no `irPara`).
  - `piloto_ger` (v555, **redesenhada na v562** para ficar mais leve; tela larga de computador, sem cartões de KPI): **divulgação progressiva** — a lista mostra só o essencial e o resto abre numa gaveta.
    - **Aparelhos novos** (`#rgNovos`): faixa amarela no topo, só quando há celular enviando sem pessoa ("N aparelhos novos esperando vínculo"), os 3 mais recentes + "Ver os outros N"; 1 linha por aparelho (ID, modelo, versão, enviando desde, última posição) com **🔗 Vincular** e 🕘. Saíram da tabela.
    - **Busca** + **segmentos com contagem** (`#rgSeg`): Todos · ⚠️ Precisam de atenção (sem sinal ou algum alerta do celular, incl. app desatualizado) · Sem sinal. **⭳ Exportar** (CSV de todos, com e sem pessoa) e ↻.
    - **Tabela enxuta** (1 linha por celular vinculado, quem precisa de atenção primeiro): **Pessoa** (nome + área · apropriação), **Situação** (bolinha + Atualizado/Atrasado/Sem sinal/Desligado + idade da posição + **só o alerta mais grave** com "+N"; todos no `title`), **Aparelho** (ID, modelo · versão) e **Pulso**. Linha inteira clicável (Enter/Espaço no teclado).
    - **Gaveta lateral** (`#rgMod.lado`, `rgDetalhe`; fecha com ✕, Esc ou clique fora): Pessoa (cargo, área, gestor, vinculado em/por), Celular agora (situação, todos os alertas com a explicação, bateria · rede · operadora · retrato há X), Aparelho (ID, modelo, versão, **tempo entre pulsos** 15 s … 1 h — salva ao trocar com `app_rastreio_intervalo_salvar`) e ações 🕘 Histórico · 🔁 Trocar pessoa · ✂️ Desvincular (as mesmas janelas `#rgMod` de antes: busca de pessoa só entre quem não tem aparelho; trocar = desvincular com motivo + vincular; desvincular com motivo e opção de apagar).
    - **App desatualizado** (`RT_APP_ATUAL = '1.3'`, `rgAlertas`): versão menor ou sem versão entra como alerta ⬆️ (conta em "Precisam de atenção"). Ao publicar app novo, suba a constante.
    - Passo a passo de instalação num bloco recolhível no fim. As telas `piloto_vinc`/`piloto_desv` (v541–v554) e o tempo único para todos (v554) saíram na v555.
  - `piloto_hist` (v555, tela larga) = escolhe o aparelho (lista de `app_rastreio_historico()` — todos os que já existiram, inclusive apagados que deixaram histórico, "pessoa — 📱 ID · modelo") e o período (padrão últimos 7 dias, datas de Brasília) e, opcionalmente, uma **faixa de horário Das/Às** (2026-12-08, sw v570; vale para cada dia do período, ex.: 07:00–17:00; início maior que o fim atravessa a meia-noite; vazio = o dia todo). A faixa é filtrada no navegador, sem RPC nova: linha do tempo, trajeto do mapa (quebrado onde a faixa corta), 1ª/última posição e contagem recalculadas dentro da faixa (dias com trajeto guardado) e CSV. Cabeçalho com pessoa, modelo, versão, tempo entre pulsos, "visto há" e os alertas atuais; **linha do tempo** agrupada por dia (dia com nº de posições e 1ª–última hora), mais nova em cima, juntando eventos do celular e do AcquaHub, vínculos (`vinculo`, inclusive os anteriores à v555), **"Sem posição por X"** (lacunas: mais de 3 pulsos sem posição, mín. 5 min; ≥60 min em vermelho) e 1ª/última posição de cada dia; filtro por categoria (Vínculo, Ligar/desligar e bateria, Configurações do celular, Internet, Posições, App, Gestão) com contagem; **mapa** do trajeto do período (linha quebrada nas lacunas, até ~1.500 pontos com a hora no tooltip, verde = 1ª, vermelho = última) — **só as últimas 48 h** têm posição, o aviso diz desde quando; tocar num item marca no mapa a posição mais próxima daquela hora; **⭳ Exportar** (CSV da linha do tempo filtrada). Abre pelo hub, pelo 🕘 do Gerenciar (aparelhos novos e gaveta, já com o aparelho) e pelo popup do Monitoramento.
- **Celular que não envia (pelo cabo):** rodar de novo `scripts/rastreio/instalar_app.sh <serial>` — reinstala por cima e devolve as permissões; roteiro em `docs/rastreio_roteiro_celular.md`. O diagnóstico `scripts/rastreio/celular.sh` (só servia para o app antigo) saiu na v562.
- **App próprio "AcquaHub Suporte" (2026-12-04, sw v554, `docs/migracao_rastreio_app_proprio.sql`; nome trocado de "AcquaHub Rastreio" na 1.4, 2026-12-08, sw v566 — só o nome que aparece no celular; pacote `br.com.aguasmg.rastreio`, chave e IDs iguais, atualiza por cima)** — único app aceito pelo `rastreio-ingest` desde a v562. Código em `android/rastreio/` (Java puro, sem Gradle; `android/rastreio/build.sh` gera `out/acquahub-rastreio.apk`; precisa de JDK 17 + `platforms;android-35` + `build-tools;35.0.0` em `%LOCALAPPDATA%\acquahub-android`; **chave de assinatura fora do repositório** em `%LOCALAPPDATA%\acquahub-android\chave\` — sem ela não dá para atualizar por cima). Instalação só pelo cabo: `scripts/rastreio/instalar_app.sh [serial] [--remover-antigos]` (o `--remover-antigos` desinstala os apps de rastreio do começo do piloto). **Kit de instalação (2026-12-07)** para qualquer pessoa instalar sem o Claude: `scripts/rastreio/montar_kit.sh` gera `AcquaHub-Suporte-kit-v<versão>.zip` (fora do repositório, padrão `../Rastreio`) com `Instalar.bat` + `Instalar.ps1` + `LEIA-ME.txt` + APK; faz o mesmo que o `instalar_app.sh` (já remove os apps antigos), um celular depois do outro, e anota cada um em `registro.txt`. O adb **não** vai no kit (licença do Google): o script baixa o Platform-Tools oficial na 1ª vez, com o aceite de quem usa. **Download pelo próprio app (2026-12-08, sw v568):** o "📲 Como instalar o app num celular novo" do Gerenciar tem o botão **⬇️ Baixar o kit de instalação**, que aponta para `public/rastreio/AcquaHub-Suporte-kit-v<RT_APP_ATUAL>.zip` (arquivo estático, servido como o resto de `public/` — o link é público, mas o APK não tem segredo e aparelho novo só entra vinculado pelo Gerenciar). Ao mudar o app: `build.sh` → `montar_kit.sh --publicar` (gera o .zip, copia para `public/rastreio/` e apaga o da versão anterior) → subir `RT_APP_ATUAL` + `coleta-vN` no mesmo PR (atualiza por cima, mesma chave). App novo = subir `versionName` no `AndroidManifest.xml` **e** `BuildInfo.VERSAO` (o `build.sh` recusa se forem diferentes) **e** `RT_APP_ATUAL` no `index.html` (abaixo dela o Gerenciar mostra "⬆️ App desatualizado").
  - **Sem tela, sem ícone e sem configuração no celular:** o ID do aparelho é o **número de série** (v1.1, 2026-12-04), visível no celular em Configurações › Sobre o telefone › Detalhes do dispositivo › toque em **Modelo** (moto g06/Android 15). O app não consegue ler o número de série sozinho (Android 10+): o script lê `ro.serialno` pelo cabo e passa para a `IniciarActivity` (extra `id`), que grava no app. Sem o script, o ID cai para `ah-` + ANDROID_ID. Aparece em "Enviando sem pessoa vinculada" para vincular como sempre; reinstalar pelo script com outro ID muda o envio na hora (o vínculo antigo precisa ser desfeito no Desvincular).
  - **Volta sozinho e em silêncio depois de reiniciar:** receptor `directBootAware` com `LOCKED_BOOT_COMPLETED` (no moto g06/Android 15 o `BOOT_COMPLETED` de app "frio" é suprimido pelo sistema — era por isso que app comum de rastreio não voltava). Testado: reboot → 1º envio ~1 min depois do boot, sem abrir nada.
  - **Sem notificação fixa:** serviço em primeiro plano tipo location (obrigatório para GPS em segundo plano), mas o app nunca recebe `POST_NOTIFICATIONS` — o Android 13+ mantém o serviço e não mostra o aviso na barra. Ainda aparece em "Apps ativos" no painel rápido, de onde dá para parar.
  - **Permissões "fixas":** o Android não deixa um app se dar localização "o tempo todo" nem sair da otimização de bateria; o script faz pelo cabo (`pm grant` localização precisa/aproximada/segundo plano, `appops` RUN_ANY_IN_BACKGROUND/RUN_IN_BACKGROUND, `AUTO_REVOKE_PERMISSIONS_IF_UNUSED ignore`, `deviceidle whitelist`). Vale depois de reiniciar e de atualizar o app.
  - **Fila offline:** cada pulso grava a posição em SQLite (armazenamento do aparelho, disponível antes do desbloqueio; até 30 mil posições) e esvazia a fila em lotes de 200 (JSON com o header `x-rastreio-app`). Erro de rede/5xx → tenta no próximo pulso; 4xx → descarta o lote. Testado: 3 min sem internet → 4 posições chegaram juntas. A hora gravada é a do pulso; se o GPS não tem posição nova há mais de 2 pulsos (mín. 2 min), vai a última com `evento = 'posicao_antiga'`.
  - **Tempo entre pulsos por aparelho (v555, `docs/migracao_rastreio_aparelhos_historico.sql`):** `"22 - rastreio".aparelho.intervalo_s` (15–3600; aparelho novo nasce com 60 s só para começar a enviar; os que existiam herdaram o valor único da v554). Definido na tabela do `piloto_ger` (`app_rastreio_intervalo_salvar(p_aparelho, p_intervalo_s)`, gate `rastreio_pode()`, grava evento `intervalo_alterado` {de, para} com o autor). O `rastreio-ingest` devolve `{ok, gravadas, intervalo_s}` do próprio aparelho (via `rastreio_app_sync`) quando vem o header `x-rastreio-app`; o app aplica no envio seguinte. A configuração única da v554 (`"22 - rastreio".config`, `rastreio_config()`, `app_rastreio_config()`, `app_rastreio_config_salvar(int)`) ficou no banco só para o app em cache v554 e sai com `docs/migracao_rastreio_config_drop.sql` **depois** que a v555 estiver no ar.
  - **Retrato do celular e eventos (app 1.2, versionCode 3, v555):** a cada pulso o app tira um retrato (`Estado.java`) do que o usuário pode mexer e atrapalha o rastreio — `localizacao`, `gps`/`loc_rede`, `modo_aviao`, `dados_moveis` (`TelephonyManager.isDataEnabled`, senão `Settings.Global mobile_data`; ausente se o Android não deixar ler), `wifi`, `rede` (wifi/movel/nenhuma) + `internet` (rede validada), `posicao_ok` (GPS com posição nova), `economia_energia`, `sem_otimizacao_bateria`, `restrito_segundo_plano`, `perm_localizacao`/`perm_segundo_plano`, `bateria`/`carregando`, `chip`, `operadora`, `fila`, `modelo`, `android`, `app_versao`, `ligado_ha_min` — e compara com o anterior: cada mudança vira **evento** (`localizacao_desligada/ligada`, `modo_aviao_ligado/desligado`, `dados_moveis_desligados/ligados`, `wifi_*`, `sem_internet`/`internet_voltou`, `gps_sem_sinal`/`gps_sinal_voltou`, `economia_energia_*`, `permissao_localizacao_*`, `permissao_segundo_plano_*`, `otimizacao_bateria_*`, `app_restringido`/`app_liberado`, `carregador_*`, `chip_*`, `bateria_baixa` ao cruzar 15%). Receptores (modo avião, localização, economia de energia, carregador, Wi-Fi, rede, `ContentObserver` de dados móveis) conferem o retrato 3 s depois da mudança e já tentam enviar. Ciclo de vida: `celular_ligado` (boot, com `parado_min` e `desligado_normalmente`), `desligando` (`ACTION_SHUTDOWN`, gravado na hora), `app_iniciado` (instalação), `app_atualizado`, `app_reaberto` (o Android reabriu o serviço), `app_ficou_parado` (fora do boot, mais de 3 pulsos/5 min sem pulso), `servico_parado`. Eventos vão numa 2ª tabela da fila offline (`ev`, fila.db v2) e sobem junto com as posições (`{device_id, location[], eventos[], estado}`); sem posição, o retrato sobe mesmo assim.
  - **No banco:** `aparelho.estado` (último retrato), `estado_em`, `modelo`, `app_versao` (do retrato ou do header — o app 1.1 também aparece com a versão) e a tabela **`"22 - rastreio".evento`** (`aparelho` sem FK — fica depois de apagar o aparelho —, `ts`, `origem` celular/acquahub, `tipo`, `detalhe` jsonb, `perfil_id` = pessoa vinculada no momento, `autor`; único `(aparelho, ts, tipo)`; **não entra na retenção de 48 h**). `rastreio_app_sync(p_aparelho, p_estado, p_eventos, p_versao)` (só service_role, chamada pelo `rastreio-ingest`; evento com data ilegível ganha a hora do servidor) grava retrato e eventos e devolve o `intervalo_s`. `app_rastreio_vincular`/`_desvincular` gravam `vinculado`/`desvinculado`/`aparelho_apagado`; `app_rastreio_mapa` devolve `intervalo_s`, `estado`, `estado_em`, `modelo`, `app_versao`; `app_rastreio_historico(p_aparelho, p_de, p_ate)` monta o histórico (sem aparelho = lista de aparelhos).
  - **Pesquisa de vazamento (app 1.3, versionCode 4, sw v561):** com trajeto aberto na Pesquisa (§4.3.10, tela `pesquisa`) o `rastreio_app_sync` devolve 10 s (2 s para app 1.6+ desde a sw v631); o app 1.3 aceita de 10 a 3600 s (o 1.2 aceitava a partir de 15) e, quando o tempo muda, **reagenda o próximo pulso na hora** (antes esperava o pulso já agendado no tempo antigo). Eventos `pesquisa_iniciada`/`pesquisa_finalizada` (origem `acquahub`) aparecem no Histórico.
  - **Religa sozinho (app 1.5, versionCode 6, sw v575, 2026-12-09):** no piloto 3 de 4 celulares ficaram parados com exit-info `LOW_MEMORY`. O logcat do NQS97 mostrou a causa: com `RUN_ANY_IN_BACKGROUND=ignore` o Android **nega o primeiro plano** ("Service.startForeground() not allowed due to bg restriction"), o serviço roda como processo em cache (adj 975), o lmkd o mata primeiro mesmo com memória sobrando, e o Android marca o processo como "bad" e o deixa *stopped* — reiniciar não resolve (app *stopped* não recebe o boot). A liberação dada pelo cabo logo antes de um `adb reboot` pode se perder (o appops grava em disco com atraso): depois de `appops set` rode `cmd appops write-settings`. A 1.5 traz o **Vigia** (`Vigia.java`, JobScheduler a cada 15 min, persistido) que religa o serviço se o processo morreu sem restrição (evento `app_religado_pelo_vigia`). **Sem ícone e sem nada para o usuário tocar** (decisão de 09/12). O app restrito/*stopped* continua só pelo cabo. Limpeza dos celulares (só WhatsApp + AcquaHub em segundo plano) em `COPASA\Rastreio\limpeza_<serial>_2026-12-09.txt` (fora do repo).
  - **Pulso de 2 s (app 1.6, versionCode 7, sw v630, 2026-12-15):** o Gerenciar ganhou a opção **a cada 2 s** (`RT_INTS`); banco aceita 2–3600 s (`aparelho_intervalo_s_check` e `app_rastreio_intervalo_salvar`), e o `rastreio_app_sync` com trajeto de pesquisa aberto devolve `least(10, pulso do aparelho)` (pesquisa não deixa o 2 s mais lento). O app 1.6 aceita 2–3600 s, pede GPS a cada `max(1 s, pulso/2)` (antes mín. 5 s), troca a posição pela mais nova depois de `min(10 s, pulso)` e, com pulso abaixo de 10 s, **grava toda posição na fila mas envia em lotes a cada 10 s** (`ENVIO_MIN_MS`) — evita 1 chamada à Edge Function a cada 2 s. App ≤ 1.5 ignora valores < 10 s (segue no tempo anterior; o Gerenciar avisa "vale depois de atualizar o app para a 1.6"). Cuidado: 2 s = ~23 mil posições em 13 h por celular no `traj` do `app_rastreio_mapa`; use só em quem precisa.
  - **`rastreio_ingest` ignora posição repetida** (mesmo aparelho + mesma `ts`), porque a fila reenvia o lote quando a resposta se perde.
- **Cuidados:** ainda sem filtro de horário de trabalho nem termo de ciência (LGPD), necessários antes de levar para todas as equipes. O endpoint só aceita envio com o header `x-rastreio-app`; quem souber o formato ainda consegue criar aparelho sem pessoa (não aparece no mapa e some em 48 h se parar de enviar).

## 35. Projetos — Programação, Mobilização social e Cronograma das intervenções (`docs/migracao_proj_programacao.sql`, 2026-12-04, sw v547)

- **Programação** (seção 📅 nas Etapas da intervenção, em `projeto_det` e `projeto_cfg`, entre "1 e 2 · Projeto e aprovação" e "3 · Pré-obra"): 3 intervalos = 6 datas — **Pré-obra**, **Execução** e **Encerramento** (`"13 - projetos_obra".intervencao_programacao`, 1 linha por `kind`+`gid`, RLS deny-all). Programa: Engenharia (`proj_eng_pode`) ou responsáveis de obras (`proj_obras_pode`); os demais só consultam.
  - Regras (`app_proj_programacao_set(kind,gid,p_datas,p_motivo)`): cada etapa tem início e fim (ou nenhum); início ≤ fim; a Execução não começa antes da Pré-obra, o Encerramento não começa antes da Execução nem termina antes dela. **Mudar uma data já gravada pede motivo.** Chave ausente em `p_datas` = mantém; vazio = limpa. Histórico append-only em `intervencao_programacao_evento` (antes/depois/motivo/quem; trigger recusa update/delete) — aparece no "Histórico" da seção.
  - Leitura: `app_proj_programacao(kind,gid)` → `{prog, pode, hist}`. `prog` vem de `proj_prog_json`, que já calcula a janela da mobilização (`mob_ini`/`mob_fim`).
  - **Não mexe no pipeline:** `proj_calc`, status, "com quem está", Pendências e prazos continuam iguais.
- **Mobilização social** (seção 🤝, logo depois da Programação): janela **automática = os 2 dias úteis antes do início da Pré-obra** (`proj_dia_util_antes`; sáb/dom e `"13 - projetos_obra".feriado` não contam — semeada com os feriados nacionais + Carnaval, Sexta-feira Santa e Corpus Christi de 2026 a 2028; feriado municipal entra por SQL nessa tabela). No formulário a prévia da janela ignora feriados (o banco é quem vale).
  - `app_proj_mobsocial(kind,gid,p_raio)`: matrículas do `vw_gis_cadastro_comercial` num **buffer em volta do traçado ou do ponto** (raio **fixo de 35 m** desde 04/12/2026, sw v549 — era 80 m e editável; `p_raio` e `mob_raio` no `_set` são ignorados e a coluna tem check = 35) + para cada matrícula a **OS SIGOS de mobilização social (código `7327900`) mais recente** — `os_encerrada` (EXECUTADA → executada; outro → não executada) ∪ `os_aberta` (EXECUTADA(E) → executada; outro status → em aberto), sem duplicar pela base de 10 dígitos — e quantas OS desse código a matrícula tem. Rede gid 10 (80 m): 210 matrículas, 97 com OS, ~0,4 s.
  - Na seção: janela (começa em N dias / em andamento / encerrada), raio fixo de 35 m (só texto), cartões (matrículas · executada · em aberto · não executada · sem OS), **🗺️ Mapa e lista de matrículas ›** e **⭳ Baixar .xlsx** (todas as matrículas). As matrículas carregam sem segurar a abertura da intervenção (`pjMobLoad` redesenha só o corpo da seção).
  - Tela `projeto_mob` (`pjMobTela`): mapa com a área (tracejado roxo), a intervenção e as matrículas coloridas pela situação da OS (popup com endereço, bairro, situação da ligação, economias, OS/status/datas), cartões que filtram, busca (matrícula, endereço, bairro, OS), lista que centraliza no mapa e .xlsx do que está filtrado (`exportarXlsx`, SheetJS). O mapa é destruído ao sair da tela (`pjMobFora` no `irPara`).
  - A OS considerada é a mais recente da matrícula, de qualquer data: uma OS antiga de outra obra próxima conta. A data de abertura aparece na lista/popup para conferir.
- **Cronograma das intervenções** (card 📆 no bloco 🏗️ Obras do hub → tela `projeto_crono`, `pjCrInit`/`pjCrRender`, sem gate): Gantt por consórcio com as barras de mobilização social (roxo), pré-obra (âmbar), execução (azul) e encerramento (verde), mais o **avanço lançado** de fato (traço escuro do 1º ao último `intervencao_avanco.ts`) e ✓ na data de conclusão; linha de hoje. Escala por dia (fim de semana sombreado), semana ou mês; filtros de consórcio, tipo, status do pipeline, busca e um seletor da situação de hoje (Mobilização hoje / Pré-obra hoje / Execução hoje / **Execução atrasada** = fim da execução programada já passou e a execução < 100% / Sem programação, com as contagens) — sem cartões no cabeçalho, resumo numa linha de texto; abaixo, a lista "Sem programação" para abrir e programar. No computador a tela usa a largura toda e o Gantt ocupa a altura da janela; no celular a coluna do nome estreita e mostra o próximo marco. Toque na linha abre a intervenção (volta "‹ Cronograma"). .xlsx com todas as datas, o real e quem programou. Fonte: `app_proj_programacao_todas()` (154 intervenções, ~5 ms).
- Cuidado: a tela usa as RPCs novas; **aplicar o SQL antes do merge** (sem ele a seção mostra "indisponível" e o Cronograma não carrega — o resto da intervenção funciona).

### 35.1 Auxiliar de Programação › Serviços comerciais › 🤝 Mobilização social (`docs/migracao_mobsoc_painel.sql`, 2026-12-04, sw v548)

- Tela `mobsoc` (`msInit`/`msRender`, prefixo `ms`), gate do Auxiliar (`aux_acesso`/admin) no front e `sigos_pode_ver` nas RPCs. Depende do SQL da §35 (`intervencao_programacao`, `proj_prog_json`). Só leitura. Pensada para computador (≥1000 px: tela larga, barra lateral fixa); no celular os blocos empilham. Sem cartões de contagem no cabeçalho. Dados ficam 5 min em memória (↻ Atualizar recarrega).
- `app_mobsoc_painel()` (~0,2 s): `ivs` = **todas as intervenções não concluídas** (sem `concluida_em`, com ou sem programação — desde 04/12/2026, sw v550; antes só as programadas ou em execução; 154 hoje, ~1,7 s) — `"13 - projetos_obra".mobsoc_ivs()` — com a programação (`prog`, janela da mobilização incluída), o contorno do raio (`buf`, GeoJSON simplificado), % executado, 1º avanço e, no raio de cada uma (35 m fixo, sobre `"3 - comercial".ligacoes`), quantas matrículas têm a última OS de mobilização executada / em aberto / não executada / nenhuma; `os` = **todas as OS SIGOS 7327900** (`mobsoc_os()`: encerradas + carteira, sem duplicar pela base de 10 dígitos) com situação, status, datas, resultado, equipe, endereço do SIGOS, ponto da ligação e as intervenções em cujo raio a matrícula está.
- `app_mobsoc_sem_os()` (~0,5 s, carregada junto): matrículas no raio dessas intervenções que **nunca** tiveram OS 7327900, com lat/lon.
- Vistas:
  - **🗺️ Mapa das matrículas** (padrão): um mapa só com as intervenções (cor = janela da mobilização: hoje, próximos 7 dias, mais adiante, já passou, sem data de pré-obra; **sem o desenho do raio** desde a sw v550 — a RPC não manda mais o `buf`) e todas as matrículas (uma por matrícula, situação pela OS mais recente; cor = sem OS aberta / em aberto / executada / não executada). Barra lateral (enxuta desde a sw v550; títulos dentro das caixas, de/até numa linha e coluna com a altura do mapa — botões embaixo — desde a sw v551): busca + consórcio na mesma linha; bloco **Intervenções** com ☑ **Programadas** (período de/até sobre a programação inteira da intervenção — do início da mobilização ao fim do encerramento —, sem atalhos de data; `msIvSpan`/`msIvNoFiltro`) e ☑ **Sem data programada** (não depende do período), cada um com a contagem; **situação** (os 4 grupos e, dentro de cada um, cada status do SIGOS, com contagens); "Só matrículas no raio das intervenções" (no pé da caixa de situação; desligado mostra também as OS fora do raio; ligar/desligar mantém o zoom do mapa, sw v552); **⭳ Baixar .xlsx (N)** com o total filtrado e **📋 Copiar matrículas**. Sem lista de matrículas, sem resumo em texto e sem controle de camadas: seleciona-se pela área/filtros e exporta. No mapa: ⬠/▭ **selecionam uma área** (filtro; ✕ na etiqueta limpa), ⤢ enquadra, legenda; o popup da intervenção tem as datas, "Só esta no filtro" e "Abrir intervenção".
  - **📅 Agenda das intervenções**: tabela ordenada pela mobilização mais próxima com consórcio, status, mobilização, pré-obra, execução, encerramento, barra das matrículas por situação e o nº sem OS; filtro de janela (com as contagens), consórcio e busca; .xlsx; **🗺️ No mapa** abre o mapa filtrado na intervenção.

### Qualidade · Aprovações: filtros (2026-12-02, sw v558)

- Dois filtros no topo da fila: **tipo de documento** (lista os documentos presentes na fila) e **consórcio** (Betim/ZA0200, Contagem/ZA1004). Filtram no aparelho, sem SQL; mostram "x de y".

### Organograma por consórcio e área (2026-12-02, sw v559)

- Abaixo de cada supervisor, quem não tem equipe é agrupado por **consórcio (ZA0200 / ZA1004)** e, dentro dele, por **área** (VRP, reparo, pesquisa, DMC...), cada grupo com título e quantidade. Sem SQL.

### Administração compacta (2026-12-02, sw v560)

- O menu tem **4 cartões**: Colaboradores, Acessos, Avisos e Telemetria. **Usuários e cargos** saiu do menu (o formulário de Colaboradores já edita acesso, cargo, aprovadores e consórcio) e a engrenagem ⚙️ do início abre Colaboradores. A tela antiga continua no código e abre pelo Almoxarifado.
- **Acessos** (`admin_acessos`) reúne as 12 telas de acesso (Em desenvolvimento, Fiscalização, Consolidador, os 4 BIs, Auxiliar, RH, QSMS, Ensaio de reaterro e Engenharia). Abertas por aí, o **Voltar** delas devolve para a lista. Não inclui o acesso do Orçamento (fica em `orcamento.html`).

## 36. Administração › Parâmetros de cálculo — tela `admin_param` · `docs/migracao_parametros_calculo.sql` (2026-12-04, sw v561)

- **24 parâmetros** que antes eram valores fixos (Financeiro, Suprimentos, Estoque, Frota, Pessoas, QSMS, Almoxarifado). Só admin **ativo** vê e grava; cada alteração fica em `"21 - admin".parametro_log` (quem, quando, antes e depois). Os valores de partida são os que estavam no código: **aplicar a migração não muda nenhum número**.
- **Banco:** as views e funções leem `"21 - admin".param_num/param_txt/param_contas`. A migração redefine `parcelas`, `extrato_de`, `sup_bi_cotacoes_itens`, `sup_bi_solicitacoes`, `sup_bi_estoque`, `app_sup_carga_finalizar`, `app_pes_horas`, `bi_sst_saude`, `bi_sst_treinamentos` e `app_sst_painel`. **Quem for recriar um desses objetos precisa partir desta versão**, senão o valor volta a ficar fixo.
- **App:** `PRM` + `prmCarregar()` (RPC `app_param_calc`, sem contas nem CNPJ) antes de cada tela que calcula; sem rede ou antes da migração usa o último lido / os valores de partida.
- **Rótulos** acompanham o valor ("0–7 dias", "A vencer (30 dias)"…). No `app_sst_painel` a contagem passou a ser `like 'A vencer%'`.
- **Fora:** obras 430/440 e empresas 11/12; de-paras; a regra de 2 h extras da tela **Análise do ponto** (CLT, segue fixa: o parâmetro vale para Gestão de Pessoas › Horas); parâmetros do orçamento por organograma (tela própria).
- O parâmetro de 30 dias do Almoxarifado é o de **EPI a vencer**.
- **Testes (PostgreSQL local, relatórios reais):** com os valores de partida, resultado idêntico antes e depois em `sup_bi_solicitacoes` (2.265), `sup_bi_cotacoes_itens` (1.826), `sup_bi_estoque` (363), `extrato()` (2.780) e `parcelas()` (7.174), nas horas e nas views de ASO/treinamento; alteração, limites, não admin e log conferidos. Mês de contrato e farol iguais à regra anterior (2.190 datas).
- **Produção (só leitura, 04/12/2026):** as definições substituídas são iguais às do repositório (única diferença: uma linha de comentário em `app_sup_carga_finalizar`). Migração **ainda não aplicada**; aplicar antes do merge.

## 37. Gestão Financeira — Previsão de Pagamento, Econômico e Contas a Pagar como no Custos 3.0 (2026-12-07, sw v562) · `docs/migracao_fin_bi_paginas.sql`

> **Tela retirada em 2026-12-28 (sw v689):** as páginas de BI descritas aqui foram para `public/bi.html` (§41 a §48). Cargas, banco e regras seguem valendo.

- **Abas na ordem do Power BI:** Visão Geral, Orçado × Realizado, Fluxo de Caixa, Contas a Pagar, **Previsão de Pagamento**, **Econômico**.
- **Contas a Pagar:** sem previsões (Documento PCT/PPC), como o filtro da página no BI; o 2º cartão voltou a ser "Contas a pagar (pagto/vencto)" (no BI dá o mesmo valor do 1º). Tabela de vencimentos com as colunas do BI. Contas pagas não mudam (vêm do extrato).
- **Previsão de Pagamento:** a pagar total (com previsões), vencido (Status da parcela = VENCIDA), próximos 7 e 30 dias (Data Status de hoje até hoje + 7/30), barras por mês vencido × a vencer, matriz área › conta, vencimentos com status.
- **Econômico:** pago + a pagar da Consulta de Parcelas, sem PCT/PPC, **pela data de emissão** (o filtro de período também). Cartões, orçado × econômico por mês, acumulados, matriz N2 › N3 › N4, lançamentos por emissão (Mão de Obra só no total).
- As matrizes escondem "(sem item de orçamento)", como o filtro de visual do BI (nível não vazio).
- **Banco:** só `app_fin_bi` muda (a pagar com Status da parcela e Documento; lista nova `eco`). Mão de Obra continua sem credor, título e documento detalhado.
- **Conferido lado a lado com o Power BI (DAX numa cópia do Custos 3.0 com o cache de 03/12/2026; app com os mesmos 6 arquivos de 03/12, hoje = 07/12/2026), tudo igual ao centavo:** a pagar 33.305.141,61 · sem PCT/PPC 2.639.437,35 · vencido 159.076,31 · próx. 7 dias 256.212,14 · próx. 30 dias 3.021.970,56 · econômico 8.981.270,64 · econômico mês a mês abr/26–dez/26 (out/26 2.572.230,16) · a pagar out/26 97.903,60 · orçado 100.118.168,40 · pago 6.451.944,49 · econômico e a pagar das 5 maiores áreas N3.
- **A migração precisa ser aplicada** antes do merge (depende de `migracao_fin_bi_motor` e `migracao_fin_bi_telas`).


## 38. Gestão de Pessoas (Ponto, matriz, modalidade) e Frota (Detalhe do item) como no Power BI (2026-12-07, sw v565) · `docs/migracao_pes_ponto_bi.sql`
> **Tela retirada em 2026-12-28 (sw v689):** as páginas de BI descritas aqui foram para `public/bi.html` (§41 a §48). Cargas, banco e regras seguem valendo.

- **Pessoas › Ponto** (aba nova, página Ponto do Headcount v4): adesão ao ponto, faltas injustificadas, hora extra, atestados; gráficos por mês (adesão × faltas em % dos dias escalados; HE dia útil × feriado/descanso) e "Quem concentra faltas e hora extra?" (ordem: faltas). Regras da `Base_Ponto` (`bi_ponto/gerar_indicadores.py`) sobre o ponto do app: dia útil = horário fora de Descanso Semanal/Feriado/Folga/Compensado; dia válido = não parcial (dia da emissão em diante) e até a demissão (`perfil.demissao`); falta = dia escalado com falta lançada pelo Kairos; atestado = justificativa com "Atestado". Início pelo parâmetro novo `pes.ponto_inicio` (01/10/2026, como o filtro do BI). `app_pes_horas` só ganhou campos (`esc, trab, fv, atv, heu, hen, atv_min, ponto_ini, ponto_ate`); a aba Horas (ponto) não muda.
- **Diferenças de fonte, não de regra:** o app aplica o ajuste validado pela RH e guarda o relatório do Kairos emitido por último; o Power BI lê o relatório de 17/11. Conferência 01–16/11 (produção, só leitura, 07/12): Águas Integradas **igual em tudo** (505 escalados, 412 trabalhados, 86 faltas, 8 atestados, HE útil 31.684 min, não útil 6.527, atrasos 5.878). Eficiência Hídrica: relatório reemitido em 30/11 mudou a HE; com a versão de 18/11 (histórico) atestados 4 e HE não útil 3.729 iguais, demais próximos (escalados 350 × 355, HE útil 34.188 × 32.989). O app só tem ponto desde 01/11 (outubro só no BI). Pessoas e área vêm do cadastro do app, não da Base_Contratados por nome.
- **Visão Geral › matriz Categoria › Área › Cargo** (clique abre os níveis): orçado e realizado do mês atual, aderência, gap, pico orçado, aderência ao pico, gap até o pico; linha "(sem categoria)" para contratado em área fora do orçamento (o BI mostra em branco). Conferida com o DAX (cópia do Headcount v4, hoje 07/12): **72 linhas de área e cargo iguais** (Direto 144/71, Indireto 36/31, pico 180).
- **Pessoas › Ativos por modalidade** (gráfico do BI). Arquivo de 18/11: CLT 100, PJ 9 (BI de 19/11: 99/9; uma pessoa a menos na base dele).
- **Frota › Detalhe do item** (drill-through oculto do BI): clique no item na tabela Área › item de Orçado × Realizado → cartões Orçado/Ativos/Diferença, gráfico orçado × ativos na janela e veículos do item; "‹ Voltar" retorna. Leva consórcio, grupo e mês da página.
- **Frota › Qualidade:** "Itens por de-para" passou a contar como a medida atual do BI (TREATAS Fonte + Descrição na planilha → descrição do item; antes contava pelo item do orçamento). Medidas alteradas em 25/11 revisadas: Diferença em branco no futuro, pendência sem desmobilizados, gasto do mês de referência e 10 maiores já estavam no app; as de custo orçado e avaria saíram do BI e não existiam no app.
- Testes: `%TEMP%\supbi\t_ponto.mjs` (SQL), `t_mx.mjs`/`t_mx2.mjs` (matriz × DAX), `t_pon_ui.mjs`, `t_frt_det.mjs`.
## 39. Gestão da Produção — as 7 páginas visíveis do Power BI "Dashboard Producao" (2026-12-08, sw v567) · `docs/migracao_prod_bi.sql`

> **Tela retirada em 2026-12-28 (sw v689):** as páginas de BI descritas aqui foram para `public/bi.html` (§41 a §48). Cargas, banco e regras seguem valendo.

Tela `prod_bi` (Auxiliar › Planejamento › BI › Gestão da Produção), cargas em `prod_carga` (Carga dos BIs › Produção) e acesso em `prod_acesso` (admin). Páginas, na ordem do Power BI: Produção × Meta, Detalhe por Atividade, Orçado × Realizado, Faturamento, Faturamento Diário, Realizado Diário dos Serviços, Base de O.S.

- **Realizado** = consulta `qRealizado` do Power BI, em SQL (`"17 - sigos".prod_realizado()`): O.S. de `bi_producao_os` + avanço de redes (`bi_producao_redes`, só tubulação em metros) + pesquisa (`bi_producao_pesquisa`). Consórcio pela empresa contratada (ou pelo município do endereço), código "999 99 99", de-para da aba dCodigo, fiscalização 152 05 00 até a data da aba Regras, status extra só na fiscalização, preço = valor do contrato ÷ fator × % ÷ divisor.
- **Planilhas** sobem como estão: Parametros_Modelo.xlsx (dContrato, dItemTR, dAcaoItem, dCodigo, Regras, dAcaoNome) e Produção - Reformulado.xlsx (aba Escopo e aba Calendario). e Faturado.xlsx (tabela Faturado; pode ir só com o cabeçalho, como hoje — faturado = 0). Cada arquivo novo substitui o anterior do mesmo tipo; arquivo sem todas as abas é recusado.
- **Medidas** (RD …, PM …, PS …, O.S. …) calculadas no aparelho a partir do realizado + meta: meta diária = meta do mês ÷ dias úteis; período de medição de 16 a 15 ("Período atual" = o que contém a última data com O.S.); gatilho de 25% por item do TR; R$ do dia só com os itens do TR (o filtro de serviço não muda o R$, como no Power BI).
- **Faturamento** = `fFaturamentoMensal` do Power BI no aparelho: grade item do TR × mês, meta × fator pago, realizado medível, gatilho de 25% (retroativo pela aba Regras) e teto do escopo; previsão ajustada = realizado nos meses antes do mês de hoje + meta com déficit acumulado nos demais. Faturamento Diário = `fFaturamentoDiario` (R$ por dia e meta do dia útil); o "dia de corte" do cartão ignora o período (dCalendario é tabela de datas no Power BI).
- **Orçado × Realizado**: O.S. executadas sem data entram na coluna "(Em branco)", como no Power BI.
- **Acesso**: `perfil.prod_bi_acesso` (ver) e `perfil.prod_carga_acesso` (subir as planilhas); admin e Auxiliar sempre veem.

Conferência lado a lado com o Power BI atualizado em 07/12/2026 (O.S. até 05/12):
- SQL em produção (só leitura, regra com as planilhas atuais) × tabela fRealizadoOS do Power BI: 7.691 linhas, hash idêntico nos 12 grupos origem × consórcio × categoria (quantidade, ação, item, status, executada, medição, data, valor).
- Base de O.S.: 7.587 encerradas, 5.893 executadas, R$ 11.051.920 (também EH × nov/26 e Medição × EXECUTADA) e as 28 linhas da tabela por código: iguais.
- Realizado Diário (Período atual e EH × nov/26): cartões, 205 células da matriz com as cores, totais, resumo com a ordem e gráfico de O.S. por dia: iguais.
- Detalhe por Atividade: cartões dos 14 serviços × (todos, AI, EH) = 42 cenários, tabela por mês (4.2.8) e por dia (2.1.3 · EH · nov/26): iguais.

Conferência em 08/12/2026 (Power BI de teste atualizado na hora, O.S. até 07/12), 763 valores, 0 divergências:
- Faturamento: 4 cartões (previsto R$ 73.335.085, produzido R$ 11.052.237, faturável R$ 8.056.269, faturado R$ 0), tabela mês a mês, 3 curvas acumuladas, tabela do gatilho (12 linhas + total) e EH × Hidrômetros.
- Faturamento Diário: cartões, dia a dia e itens (Período atual) e EH × nov/26.
- Produção × Meta: 28 linhas consórcio × atividade, 9 colunas, com o texto da base do reajuste.
- Orçado × Realizado: todas as células ação × mês, totais por ação, por mês e geral, e AI × 2026.
- As 3 páginas anteriores conferidas de novo com os dados de 08/12: iguais.

Testes: `%TEMP%\supbi\t_prod_sql.mjs` (migração no PGlite, 31 verificações), `cmp_prod.mjs`, `cmp_pm.mjs` e `cmp_novas.mjs` (páginas × DAX).

### Terceiro com Cadastro técnico (2026-12-07, `docs/migracao_terceiro_cadastro.sql`, sw v563)

- `perfil.terceiro_cadastro` libera o **Cadastro técnico** para um terceiro sem abrir a Fiscalização (antes só vinha com `fisc_acesso`). `app_me.terceiro_cadastro`; no front `terceiroCad()`, classe `terceiro-cad` e `ah_terceiro` guarda `almox`/`cad`. Hoje: Luciano Miranda Pereira (2s). Desde a sw v567 é editada na tela Colaboradores (campo **Terceiro · Cadastro técnico**, abaixo).

### Marcas do terceiro na tela Colaboradores (2026-12-07, `docs/migracao_adm_colab_terceiro.sql`, sw v567)

- Com a modalidade **TERCEIRO** o formulário de Colaboradores mostra 2 campos a mais: **Terceiro · Cadastro técnico** (Não vê / Vê o Cadastro técnico → `perfil.terceiro_cadastro`) e **Terceiro · Almoxarifado** (Só com material em posse / Sempre vê o Almoxarifado → `perfil.terceiro_suprimentos`). Com outra modalidade os campos somem e não vão ao banco (o valor gravado fica, sem efeito, porque as marcas só valem para terceiro).
- `app_adm_colaboradores` devolve as duas marcas e `app_adm_colaborador_salvar` aceita as duas (mesmas travas de admin e mesmo `colab_log`). Criar colaborador passa pela mesma função (Edge Function `admin-usuarios`), então também vale para o cadastro novo.
- A migração só acrescenta trechos nas duas funções que já estão no banco e para se algum trecho não estiver lá exatamente uma vez; pode rodar de novo. **Aplicar o SQL antes do merge:** sem ele, salvar uma das marcas dá "campo não permitido".
- Almoxarifado em "Só com material em posse" não tira o Almoxarifado de quem tem material: a regra de `terceiro_com_material` continua valendo.

- 2026-12-09 (sw v578): Validação gestor (RH) — cada colaborador tem botão －/＋ na faixa para ocultar/mostrar os dias dele, e "Recolher/Expandir todos" acima da tabela (estado só na tela, `rhvFech`).
- 2026-12-09 (sw v578): Validação gestor avisa (faixa amarela) quem está ativo no app mas ainda não está no Kairos — recém-contratado; o app não inventa ponto. RPC `app_rh_sem_kairos` em `docs/migracao_rh_sem_kairos.sql` (SQL já aplicado em produção em 09/12; sem ela a faixa simplesmente não aparece).

- 2026-12-09 (sw v586): Administração › Colaboradores ganhou "Bate ponto (Kairos)?" (`perfil.bate_ponto`, padrão sim). Quem não bate ponto sai do aviso "não está no Kairos" da Validação gestor (`app_rh_sem_kairos`). SQL pendente: `docs/migracao_perfil_bate_ponto.sql` (aplicar antes do merge; para sem alterar nada se as funções não baterem; depois marcar quem não bate ponto na própria tela).

### Gestão Financeira: descritivo em tela própria (2026-12-17, sw v640)

- Na Visão Geral e no Orçado × Realizado, tocar no valor de Orçado, Pago/Realizado ou A pagar abre a tela do descritivo daquele ponto, com Voltar. A tabela embaixo da matriz saiu; tocar no nome da linha só abre/fecha.

### Abas ocultas no Power BI: só administrador (2026-12-10, sw v587)

- Regra única `abasVis(abas, ocultas)`: QSMS (Acidentes, Próprios × terceiros, Saúde ocupacional, Treinamentos), Frota (Qualidade dos Dados e Detalhe do item pelo clique) e Gestão da Produção (Conferências e premissas, nova).
- A restrição é só na tela: as funções do banco continuam entregando os dados a quem tem acesso ao BI.
- Gestão da Produção ganhou também Visão Geral, Plano Semanal e Mensal e Performance (IRVP), todas só para admin (sw v588). A Performance precisa de `docs/migracao_prod_perf.sql` e da carga do `Parametros_Performance.xlsx`; os volumes vêm direto das tabelas do AcquaHub (o Power BI usa CSVs, que podem estar um ou dois meses atrás).
- Gestão Financeira ganhou Verificação Apropriações, Detalhe Orçado, Detalhe Realizado, Reembolsos, Fora das Contas e Adiantamentos, e o QSMS a Visão Geral, todas só para admin (sw v589).
- Reembolsos, Fora das Contas e Adiantamentos precisam de `docs/migracao_fin_bi_ocultas.sql` e de um novo envio da Consulta de Parcelas (a carga passou a levar a "Data de cadastro").
- Na Verificação, o Power BI lista os títulos dentro da matriz; no app a matriz vai até a conta N4 e os títulos a pagar vêm na tabela ao lado.
- Conferido com o Power BI: Reembolsos, Fora das Contas, Verificação e Detalhes batem. Em Adiantamentos os valores batem, mas em 19 de 150 a lista "NFs de substituição" difere: são NFs do mesmo fornecedor pagas no mesmo dia, e o Power Query ordena só pela data.

- 2026-12-15 (sw v628): Administração › Acessos › BIs agora lista a Gestão da Produção, e na Gestão Financeira o admin escolhe quem **vê** (`perfil.fin_bi_acesso`; aprovador 2 e responsáveis seguem entrando pela regra, com o "Ver" travado). SQL pendente: `docs/migracao_fin_bi_ver_escolha.sql` (aplicar antes do merge; para sem alterar nada se as funções não baterem).

### QSMS campo — fotos extras nos checklists (2026-12-17, sw v640)

- Checklist Segurança, reaterro e recomposição ganham **Fotos extras (opcional)**: **Adicionar pela câmera** ou **da galeria** (várias de uma vez), até 20 por lançamento (`SST_EXTRA_MAX`), com **Remover** por foto. Vale no rascunho e na fila offline.
- Vão como anexos `foto_extra_N`; as RPCs já gravam todo anexo `foto_*` em `fotos` — **sem migração**. Aparecem no detalhe da gestão e, nos checklists do POP-022, no PDF ("Foto extra").

### BI QSMS só em Gestão Interna › BI (2026-12-17, sw v641)

- O card do BI QSMS saiu do menu QSMS; fica junto dos outros BIs. Quem tem acesso ao QSMS mas não à Gestão Interna (`aux_acesso`) deixa de ver o BI.

### Gestão Financeira: Orçamento Aprovado num arquivo só (2026-12-17, sw v642)

- Carga dos BIs › Custos troca os campos Orçamento Consolidado e Orçamento Detalhado por **Orçamento Aprovado** (o .xlsx como está). Sem SQL novo: a tela grava os mesmos tipos `orcamento` (aba Final) e `orcamento_det` (abas Mão de Obra, Locação, Despesas e Material, colunas R1…R60).
- Mão de obra e locação: cada mês é repartido entre as parcelas do custo; a conta N4 é a "Mão de Obra" / "Equipamentos" do mesmo nível 3 na aba Final. A contingência sem mês vai para o último mês.
- A carga é recusada se o detalhe não somar igual à aba Final por consórcio × conta × mês.
- Conferido com os arquivos antigos (17/12): Consolidado 0 divergências em 5.898 chaves; Detalhado só difere na grafia "Pacote de Dados"/"Pacote de dados"; total R$ 100.118.168,40.

- O mesmo envio atualiza o orçamento de **Pessoas** (aba Mão de Obra) e de **Frota** (aba Locação); os campos antigos `Base_Orcamento.xlsx` e `Orcamento_Equipamentos.xlsx` saíram. Posição/veículo comum conta uma vez (Consórcio Real). Cada área grava com a própria permissão de carga; se uma falhar, o aviso diz qual.
- Conferido (17/12): Pessoas 2.849 linhas e Frota 2.827 linhas + 16 áreas, iguais às bases atuais.

### Cadastros editáveis no app (2026-12-17, sw v643) · `docs/migracao_cadastros.sql`

- BI › **Cadastros** (ao lado de Carga dos BIs): Plano de Contas, Apropriações manuais, De-para de cargo, De-para de equipamentos, Parâmetros da Produção, Meta, Faturado e Parâmetros da Performance. Cada um aparece para quem pode carregar a área.
- SQL novo só de leitura (`app_dim`). Salvar usa as funções de carga existentes e troca o cadastro inteiro; se outra pessoa gravou nesse meio-tempo, a tela recusa. **Aplicar o SQL antes do merge.**
- Os campos de envio de planilha continuam (carga inicial).

- 2026-12-17 (sw v642): **BI** vira módulo próprio na Home, na seção **Em desenvolvimento** (gate `dev_acesso`, como Piloto e Pesquisa - Rastreador; sem acesso o card aparece com 🔒). Sai da Gestão Interna junto com a Carga dos BIs, e o atalho "BI QSMS" sai do QSMS (o BI QSMS fica só em BI). Enquanto estiver em desenvolvimento, quem não tem `dev_acesso` não entra nos BIs pelo app. Dentro do BI, cada painel segue o próprio acesso. Sem SQL.

### Pendências do Financeiro (2026-12-18, sw v644) · `docs/migracao_fin_pendencias.sql`

- BI › Cadastros › **Pendências**: (1) credores do Extrato sem apropriação, com botão **Cadastrar** que abre Apropriações manuais com o credor já preenchido e a conta numa lista do Plano de Contas; (2) títulos da Consulta de Parcelas sem item de orçamento (corrigir no SIENGE e reenviar); (3) contas usadas que não estão no Plano de Contas.
- SQL novo só de leitura (`app_fin_pendencias`). Aplicar antes do merge.
- Conferido com os arquivos reais (18/12): 1 saída do Extrato sem credor cadastrado (R$ 237,50, tarifa bancária), 54 parcelas / 51 títulos sem item (R$ 1.531.953,36, sendo R$ 1.242.457 a vencer), 0 contas fora do Plano. Cadastrado o credor, a linha some e o Extrato fica com item.

## 40. Módulo BI — foto mensal dos indicadores (2026-12-28, só banco) · `docs/migracao_bi_foto_mensal.sql`

1ª etapa da reconstrução do módulo BI (página nova com menu lateral, comparação com mês e ano anteriores). Sem mudança de tela.

- **Por quê:** contas a pagar, pedidos em aberto, itens em falta, EPI vencido, situação de ASO/treinamento e situação dos veículos só existem "agora"; relatório novo apaga o anterior. Sem foto não há comparação entre meses. O que já tem data própria (pagamentos, entregas, admissões, ponto, OS) **não** entra: a série sai do próprio dado.
- **Tabelas** (schema `21 - admin`, RLS sem política, sem grant): `bi_foto` (mês × BI × indicador × consórcio × dimensão × chave → valor) e `bi_foto_exec` (quando foi tirada, data do relatório de origem em `base_em`, erro).
- **Rotina:** job `bi_foto_mensal`, todo dia às 23:50 de Brasília, chama `bi_foto_tirar()`, que refaz **só o mês corrente**. A foto do último dia do mês fica como fechamento.
- **O que entra:** `bi_foto_financeiro` (a pagar sem PCT/PPC, por prazo e conta; previsões à parte), `bi_foto_suprimentos` (em aberto por estágio e urgência, fila do comprador, itens e valor sem pedido), `bi_foto_almoxarifado` (pedidos em aberto, falta, baixa pendente, EPI, posse, equipamentos), `bi_foto_qsms` (ASO, audiometria, treinamentos), `bi_foto_frotas` (veículos por situação). Mesmas regras das telas atuais.
- **Cuidados:** `dimensao = ''` é o total e cada dimensão repete esse total aberto, então nunca some dimensões diferentes. Com foto no mês, indicador ausente vale zero; sem linha em `bi_foto_exec` com `tirada_em`, é "sem base". Falha em um BI mantém a última foto boa dele e grava `erro`. A foto do Financeiro vale pela **última carga** (`base_em`), não pelo dia em que foi tirada. Mudou a regra de uma tela? Mude também a `bi_foto_*` correspondente.

## 41. Módulo BI — página nova com menu lateral, piloto Gestão Financeira (2026-12-28, sw v682) · `docs/migracao_bi_modulo.sql`

2ª etapa da reconstrução do módulo BI. Página separada `public/bi.html` (como `perdas.html`): menu lateral por BI e subtela, filtros no topo, indicadores, gráfico histórico, quebras e lista, nessa ordem. As telas antigas do `index.html` saíram na última etapa (§48).

- **Entrada:** card **BI** da Home. Só quem tem `dev_acesso` entra: cai no hub `gi`, com o card **BI** (visível se tiver alguma subtela). **Decisão do Sander (2026-12-28): enquanto o módulo estiver em Em desenvolvimento, ninguém fora desse grupo entra, mesmo que hoje veja algum BI por outro caminho.** A regra vale no app (`homeBiGate`) e no banco (`bi_pode` exige `dev_acesso`); a lista da ⚙️ já fica preparada para quando o módulo sair de lá. Sem a migração aplicada, nada aparece. O rodapé do menu volta ao app por `index.html?ir=bi_carga|cadastros` (só esses dois valores são aceitos).
- **Acesso (⚙️ por subtela, só admin):** lista explícita em `"21 - admin".bi_acesso`, com filtro por nome, função e situação e botões para a lista filtrada; histórico em `bi_acesso_log`. `bi_tela` é o catálogo e `bi_pode(uid, chave)` a regra (admin sempre; os demais, `dev_acesso` **e** marcado na lista). A trava está no banco: `app_bi_fin(p_tela, p_pecas)` só devolve as peças de dados que a subtela usa. Carga inicial: quem hoje abre a Gestão Financeira (`dev_acesso` **e** `fin_bi_pode`); as restritas nascem só para admin.
- **RPCs:** `app_bi_menu`, `app_bi_acesso_listar(p_tela)`, `app_bi_acesso_set(p_telas[], p_pessoas[], p_ver)`, `app_bi_fin(p_tela, p_pecas[])`. As funções internas `fin_bi_dados`, `fin_bi_det_dados` e `fin_bi_aux_dados` são **cópias** de `app_fin_bi`, `_det` e `_aux` sem a checagem de acesso, geradas pela migração.
- **Subtelas:** Visão Geral, Orçado × Realizado, Fluxo de Caixa, Contas a Pagar, Previsão de Pagamento, Econômico; restritas: Verificação de Apropriações, Detalhe Orçado, Detalhe Realizado, Reembolsos, Fora das Contas, Adiantamentos.
- **Gráfico histórico:** eixo Dia/Semana/Mês/Trimestre/Ano (na Financeira só Mês/Mês contrato/Ano desde a v690, §49), coluna ou linha, no período ou acumulado, comparação com orçado, MoM ou YoY em série ao lado e faixa de variação embaixo (nunca dois eixos). Clicar num período aprofunda; clicar em barra ou linha filtra a página e vira etiqueta removível.
- **Comparação:** o período em andamento só é comparado até o mesmo dia do último dado (`finAte`), não até hoje. Sem período anterior completo aparece "sem base". Contas a pagar não tem histórico próprio: MoM e YoY desse indicador vêm da foto mensal (§40), só sem filtro de conta.
- **Sobre os dados:** botão em cada subtela com origem, última carga (do banco), o que é cada linha, tratamento, como ler a comparação e cuidados.
- **BI novo:** registrar `BIS.<bi>` em `bi.html` (`nome, telas, carrega, pronto, atual, origem, cargas, filtros`), as linhas em `bi_tela` e uma RPC `app_bi_<bi>` com `bi_pode`.
- **Cuidados:**
  - Mudou `app_fin_bi`, `_det` ou `_aux`? Rode `migracao_bi_modulo.sql` de novo para refazer as cópias (ela para se a função vier diferente do esperado).
  - Mão de obra só como total, igual à tela antiga.

## 42. Módulo BI — Gestão da Produção na página nova (2026-12-28, sw v683) · `docs/migracao_bi_modulo_prod.sql`

3ª etapa. Entram em `bi.html` as 11 subtelas da Produção: Produção × Meta, Detalhe por Atividade, Orçado × Realizado, Faturamento, Faturamento Diário, Realizado Diário e Base de O.S.; restritas a admin: Visão Geral, Plano Semanal e Mensal, Performance (IRVP) e Conferências e premissas. As regras de cálculo são as do §39, sem mudança.

- **Dados:** `app_bi_prod(p_tela, p_pecas[])` com as peças `base` (planilhas + O.S. **sem** matrícula, endereço e ocorrência), `real` (O.S. completas, só em Detalhe por Atividade e Base de O.S.) e `perf` (só Visão Geral e Performance). Usa `"17 - sigos".prod_bi_dados()` e `prod_perf_dados()`, **cópias** de `app_prod_bi` e `app_prod_perf` sem a checagem de acesso, geradas pela migração.
- **Seed do acesso:** quem hoje abre a Produção (`dev_acesso` **e** `prod_bi_pode`), nas 7 subtelas não restritas.
- **Medição como padrão:** o eixo **Medição** (16 a 15; a 1ª vai até 15/09/2026) é o inicial das telas de produção e o MoM dos indicadores compara a medição em andamento com os mesmos dias da anterior. Dá para trocar para mês de calendário no gráfico. Faturamento e IRVP seguem o mês de calendário, como as planilhas.
- **Página (`BIS.prod`):** ganhou o que serve aos próximos BIs: `padrao` (valor inicial dos filtros), `hoje`, `mudou(filtro)`, `rotulo(chave, valor)`; por subtela, `eixo`, `acum` e `soGraf` (abrir um período muda só o gráfico).
- **Diferenças para a tela antiga, de propósito:** não há mais a linha **Total** no Orçado × Realizado por mês (somava metros, ramais e hidrômetros); o total aparece em R$ nos indicadores.
- **Cuidados:**
  - Mudou `app_prod_bi` ou `app_prod_perf`? Rode `migracao_bi_modulo_prod.sql` de novo para refazer as cópias.
  - O.S. executada sem data entra no acumulado, mas não em nenhum período do gráfico.

## 43. Módulo BI — Gestão de Pessoas com a Análise do ponto (2026-12-28, sw v684) · `docs/migracao_bi_modulo_pes.sql`

4ª etapa. Entram em `bi.html` 7 subtelas: Visão Geral, Pessoas, Rotatividade, Ponto, **Horas e CLT**, **Inconsistências do ponto** e Qualidade dos Dados. As duas em negrito são as abas da Análise do ponto do RH (§22). As regras de cálculo são as das telas atuais, sem mudança.

- **Dados:** `app_bi_pes(p_tela, p_pecas[], p_ini, p_fim, p_cons, p_area, p_func)`. Peças: `base` (cadastro × orçamento **sem nomes**, Visão Geral), `nome` (com nomes), `horas` (ponto por mês), `lim` (primeiro e último dia de ponto), `dias` (ponto dia a dia) e `trat` (andamento das inconsistências). Cada subtela só recebe as peças dela. Usa cópias de `app_pes_bi`, `app_pes_horas`, `app_rh_ponto_dias` e `app_rh_analise` sem a checagem antiga, geradas pela migração no schema `18 - rh`.
- **Seed do acesso:** Horas e CLT e Inconsistências → quem tem a tela Análise do ponto (`rh_tela(uid,'analise')`); as outras 5 → quem já abre o BI de Pessoas (`dev_acesso` **e** `pes_bi_pode`).
- **Ponto:** o filtro **Visão** troca entre Adesão e faltas e Horas e jornada (as duas páginas da tela antiga).
- **Horas e CLT:** o ponto é buscado mês a mês; o servidor já olha 13 dias para trás, então o DSR e as sequências não quebram na virada do mês.
- **Inconsistências:** o botão da tela abre `index.html?ir=rh_val` (Validação gestor), que mantém o acesso próprio.
- **Página:** `redes()` no lugar de recarregar a cada filtro; `BIS.x.busca()` diz se o filtro exige dado novo; `barras(…,{em})` aceita texto por barra; cada barra pode ter a sua chave de filtro (`k`).
- **Cuidados:** mudou `rhan*` (Análise do ponto do RH) no `index.html`? Mude também em `bi.html`. Mudou uma das quatro RPCs? Rode a migração de novo.

## 44. Módulo BI — Estoque e Almoxarifado (2026-12-28, sw v685) · `docs/migracao_bi_modulo_almox.sql`

5ª etapa. Junta num BI só o **BI Almoxarifado** (§28) e a área **Estoque** da Gestão de Suprimentos. 9 subtelas: Visão Geral, Consumo, EPI, Equipamentos e Ferramentas, Pendências, Estoque, Concentração e Obras, Itens em estoque e Qualidade do estoque. As regras de cálculo são as das telas atuais.

- **Dados:** `app_bi_almox(p_tela, p_pecas[])`. Cada subtela do almoxarifado recebe só as listas que mostra; a Visão Geral vem **sem nome nem cargo**. As 4 de estoque recebem a peça `est` (itens, posições e cargas). Usa `"9 - suprimentos".almox_bi_dados()` e `estoque_bi_dados()`, cópias de `app_almox_bi` e `app_sup_bi_estoque` sem a checagem antiga, geradas pela migração.
- **Seed do acesso:** as 5 primeiras → `almox_bi_pode`; as 3 últimas → `sup_bi_pode`; **Estoque** → os dois grupos, porque ela existe hoje nas duas telas antigas.
- **O que é novo:** valor e itens em estoque ao longo do tempo (última posição conhecida de cada obra em cada data), tabela por área na Visão Geral, vencimento de EPI e de preventiva no gráfico, itens abaixo do estoque mínimo.
- **Diferenças para as telas antigas, de propósito:** a lista de saldo por item fica só em Itens em estoque; a árvore consórcio › grupo › família virou tabela com filtro por clique (o subtotal aparece nos indicadores).
- **Cuidados:**
  - Em posse, em aberto e situação de equipamento são sempre a foto de hoje: o app não guarda a situação de datas passadas. Os gráficos dessas telas mostram **de quando** são os itens de hoje.
  - Mudou `ALM_PAG`, `SPE_PAG` ou uma das duas RPCs? Mude também em `bi.html` e rode a migração de novo.
  - `al.de[subtela]` guarda as listas de cada subtela em separado. Não junte: a Visão Geral vem sem nomes.

## 45. Módulo BI — Gestão QSMS (2026-12-28, sw v686) · `docs/migracao_bi_modulo_qsms.sql`

6ª etapa. Substitui o BI QSMS (`sst_bi`, §20): Inspeções, APR, DDS, CIPA e Reaterro e pavimento; só admin: Visão Geral, Acidentes, Próprios × terceiros, Saúde ocupacional e Treinamentos. Mesmas views (`bi_sst_*`) e mesmas medidas.

- **Dados:** `app_bi_qsms(p_tela)`. Cada subtela recebe só as listas que mostra; a Visão Geral vem sem nome, matrícula nem descrição; a APR vem sem coordenada nem texto da verificação. Usa `"16 - qsms".sst_bi_dados()` e `apr_bi_dados()`, cópias de `app_sst_bi` e `app_qsms_listar` sem a checagem antiga (a migração para se alguma mudou). Mudou uma das duas? Rode a migração de novo.
- **Seed do acesso:** as 5 abertas → `qsms_pode`; as outras 5 nascem só para admin. Vale a regra geral do módulo (§41): enquanto em desenvolvimento, só entra quem tem `dev_acesso`.
- **Período:** todo o histórico, este mês, 3 meses, ano ou datas. Situação de ASO, treinamentos e mandato da CIPA é sempre a de hoje. Clicar numa coluna do gráfico filtra a página pelo intervalo.
- **"Nenhum registro ainda"** (tabela vazia, `vazias`) é diferente de zero.
- **O que é novo:** MoM e YoY, treinamentos e ASO pela data de vencimento, homem-hora de DDS e % verificado da APR no tempo, clique em qualquer barra filtra a página.
- **Relatório de um registro:** o "Abrir" de Inspeções e Checklists vai para `index.html?ir=sst_insp|sst_check&id=<uuid>`, que segue o acesso do QSMS e volta para o BI (`volta='bi'`).
- **Cuidados:** mudou `SEG_TIPOS`, `SEG_RISCOS` ou `QSMS_VERIF` no `index.html`? Mude também em `bi.html`.

## 46. Módulo BI — Gestão de Frotas (2026-12-28, sw v687) · `docs/migracao_bi_modulo_frota.sql`

7ª etapa. Substitui o BI de Frotas (`frota_bi`, §23): Resumo, Orçado × Realizado, Frota e Combustível; só admin: Qualidade dos Dados. Mesmas regras de cálculo.

- **Dados:** `app_bi_frota(p_tela)`, que usa `"10 - Frotas".frota_bi_dados()`, cópia de `app_frota_bi` sem a checagem antiga (mudou uma? Rode a migração de novo). Resumo e Orçado × Realizado não recebem placa, pessoa nem posto.
- **Seed do acesso:** `frota_bi_pode`; Qualidade nasce só para admin. Vale a regra geral do módulo (§41).
- **Mês de referência** (`fRef`): o do filtro ou o último do período clicado no gráfico; sem escolha, hoje. Mês futuro mostra só o orçado.
- **Combustível:** a comparação para no último abastecimento carregado, para não comparar um mês com carga pela metade com o anterior inteiro. A data que cai fora do mês do relatório vai para o dia 1 do mês do relatório.
- **O que é novo:** Ativos, diferença e aderência ao longo do tempo, combustível no Resumo com MoM, gasto por veículo, ativos por setor, pendências por tipo. O antigo detalhe do item virou o clique no item (filtra a página toda) e a lista fica em Frota.

## 47. Módulo BI — Gestão de Suprimentos (2026-12-28, sw v688) · `docs/migracao_bi_modulo_sup.sql`

8ª etapa. Substitui a área Compras da Gestão de Suprimentos (`sup_bi`, §23): Visão Gerencial, Mesa do Comprador, Cotações, SLA e Lead Time, Estimativa sem Pedido e Itens. O Estoque está em Estoque e Almoxarifado (§44).

- **Dados:** `app_bi_sup(p_tela)`, que usa `"9 - suprimentos".sup_bi_dados()`, cópia de `app_sup_bi` sem a checagem antiga (mudou uma? Rode a migração de novo). Além das views, manda as datas de nota (`nfs`), pedido (`peds`) e cotação (`cots`) dos mesmos relatórios, que a tela antiga não usava.
- **Seed do acesso:** `sup_bi_pode`. Vale a regra geral do módulo (§41).
- **Período** filtra pela data da solicitação. No gráfico, pedidos, entregas e notas usam a própria data; por isso clicar nesses indicadores não filtra a página.
- **Cotação sem data:** a data só existe quando a cotação virou pedido. As outras contam nos indicadores, ficam fora do gráfico e aparecem em "Sem data".
- **Sem histórico da fila:** cada relatório novo substitui o anterior inteiro. A fila ao longo do tempo depende da foto mensal (§40).
- **O que é novo:** histórico de solicitações, pedidos, entregas, faturamento, cotações, medianas e estimativa, com MoM e YoY; previsão de recebimento; fonte única por comprador; medianas por comprador e grupo.

## 48. Módulo BI — retirada das telas antigas (2026-12-28, sw v689)

Última etapa. Saíram do `index.html` as telas `fin_bi`, `prod_bi`, `pessoas_bi`, `almox_bi`, `sst_bi`, `frota_bi` e `sup_bi`, com todo o código que só elas usavam (cerca de 260 KB). Sem migração.

- **Hub `gi`:** três cards: **BI** (abre `bi.html`), **Carga dos BIs** e **Cadastros**.
- **`*_acesso`** (Suprimentos, Frotas, Pessoas, Produção, Financeira) ficaram só para quem sobe arquivos, abertas em Administração › Acessos. Quem vê o quê é a ⚙️ de cada subtela no `bi.html` (§41). As colunas `*_bi_acesso` do perfil não liberam mais tela nenhuma; serviram de carga inicial.
- **Análise do ponto do RH (`rh_analise`, §22) continua.** O RH não está em Em desenvolvimento e quem a usa sem `dev_acesso` ficaria sem ela. Quando o módulo BI for liberado, o card pode virar atalho para `bi.html?t=pes.hclt`.
- **RPCs antigas** (`app_fin_bi`, `app_prod_bi`, `app_pes_bi`, `app_almox_bi`, `app_sst_bi`, `app_frota_bi`, `app_sup_bi`…) seguem no banco: as funções `*_dados` do módulo são copiadas delas. Não apague sem trocar a origem das cópias.
- **Sem as migrações §41 a §47 aplicadas não há BI:** o card não aparece.

## 49. Módulo BI — agrupar por, e conta nível 3 › nível 4 na Financeira (2026-12-28, sw v690)

Ajustes pedidos pelo Sander depois de ver a Financeira com dados reais. Só `bi.html`, sem migração.

- **Agrupar por (tabelas dos 7 BIs, em `tabela()`):** até dois níveis, com subtotal, número de linhas e % do total. `catLista` oferece sozinha as colunas de texto que se repetem; coluna de data vira mês. A escolha fica guardada no navegador (`bi_cat`) e o Excel sai na ordem dos grupos.
- **O que entra no subtotal:** colunas de R$ e as contagens de `CAT_INT`. Preço unitário, média, prazo, acumulado, percentual e quantidade em unidades misturadas ficam em branco (`CAT_NAO`). Tabela que mistura unidades numa coluna aceita usa `semSoma:true`.
- **Conta (Financeira):** o nível 4 nunca aparece sem o nível 3. As listas têm as duas colunas (`N3`, `N4`) e agrupar por nível 4 abre dentro do nível 3. Saíram a categoria (nível 1), o nível 2 e o responsável, dos filtros e dos blocos.
- **Por conta (`finMatriz`):** junta as antigas matriz e barras por área. Cada linha traz a barra (mesma escala em todas) com traço do orçado e, na coluna de %, um medidor com a cor do farol. "Sem orçado" = conta com gasto e orçado zero. Clicar numa linha filtra a página inteira, menos a própria tabela (`finArv` usa `fora:'no'`).
- **Histórico (Financeira, `finHist`):** só Mês, Mês contrato e Ano. Clicar num período filtra a página e o gráfico continua inteiro, com o período em destaque; clicar de novo limpa.
- **Cuidado:** a mão de obra não entra nos subtotais das listas, porque só existe somada; a nota acima da lista mostra o valor.

## 50. BI: barras dentro da tabela nos outros 6 BIs (2026-12-28, sw v691)

Mesmo formato da Financeira (§49): onde a tabela e um bloco de barras mostravam a mesma dimensão, virou um bloco só. Sem SQL.

- **Produção:** Produção × Meta, Realizado Diário (o resumo por serviço sobe para antes do dia a dia), Faturamento Diário (itens do TR) e Conferências (meta ÷ escopo mínimo).
- **Pessoas:** Visão Geral (orçado × realizado; o gap por cargo continua em barras, ao lado do mês a mês), Ponto › Horas (por área), Horas e CLT (conformidade por regra e por área) e Inconsistências (por tipo, por área e por colaborador).
- **Almoxarifado:** Visão Geral (por área) e Estoque (abre agrupado por família). **QSMS:** Visão Geral (vencidos por área). **Frotas:** Orçado × Realizado (abre agrupado por área). **Suprimentos:** Visão Gerencial (abre agrupado por obra; a linha "Todos" virou o subtotal do grupo).
- Eixos de tempo e filtros desses BIs não mudaram: a retirada de dia/semana/trimestre, categoria e responsável vale só para a Financeira.

**Opções novas de `tabela()`** em `public/bi.html`:

| Opção | O que faz |
|---|---|
| `bar:{em,s,ref,max,f}` | barra na última coluna; `em` = última coluna que dá nome à linha na dica; `s` = `[nome, coluna ou função da linha, cor]`; `ref` = traço (orçado, meta); `max` limita a escala; `f` formata a dica |
| `med:{coluna:[cor,cheio]}` | medidor fino embaixo do número; sem `cheio`, a escala é o maior valor da coluna |
| `clica:{k,i,id}` | a célula da coluna `i` vira botão e filtra a página pelo filtro `k` |
| `cat0:[…]` | agrupamento de abertura, enquanto a pessoa não escolher outro |
| `sub(linhas)` | subtotal calculado (percentual, nota fiscal distinta) no lugar da soma das colunas |

**Cuidados:** função em `bar.s`/`bar.ref` recebe a linha já sem cor (`cru`) e, no grupo, a linha de subtotal, onde coluna não somável é nula. A barra some quando o valor é nulo. Não coloque linha de subtotal dentro de `linhas`: ao agrupar ela conta em dobro; use `sub`.

**Posição do gráfico (2026-12-28, sw v692):** a barra comparativa é sempre a última coluna, depois de todas as colunas da tabela, em `tabela()` e em `finMatriz()`. No computador ela fica presa à direita (`td.bc`/`th.bh` sticky): em tabela larga, as colunas rolam por baixo e o gráfico continua à vista. Abaixo de 1.241 px não fica presa.

## 51. BI Gestão Financeira: tela restrita Aporte (2026-12-28, sw v694) · `docs/migracao_fin_aporte.sql`

Subtela `fin.aporte` (nasce `so_admin`; liberar no ⚙️). Monta o aporte mensal dos dois consórcios e exporta o Excel com fórmulas, no formato da planilha validada.

- **Banco**: tabela `"20 - financeiro".aporte` (RLS ligada, sem grants; premissas e ajustes em `cfg` jsonb). RPCs `app_bi_aporte` (abre), `app_bi_aporte_base` (parcelas em aberto até o fim do mês, saldo do banco, orçado dos 2 meses seguintes, contas de Mão de Obra) e `app_bi_aporte_salvar` (trava por `versao`; 0 = aporte novo). As três conferem `bi_pode(uid,'fin.aporte')`.
- **Conta**: `apCalc` (pura) serve a tela e os valores guardados no Excel; `apXlsx` escreve as fórmulas com a mesma regra. **Mudou uma, mude a outra** e recalcule o arquivo no Excel para comparar.
- **Janelas contíguas**: cada janela começa no dia seguinte ao fim da anterior. Na planilha antiga a 2ª começava no mesmo dia em que a 1ª terminava e contava o dia duas vezes.
- **Ajustes manuais** (`cfg.lin`) são guardados pela chave `título|parcela|item|documento`; uma nova carga do SIENGE muda a base e mantém o ajuste das parcelas que continuam em aberto. Só o que difere do automático é gravado.
- **Mão de obra** repete o aporte anterior (`cfg.mo`), 40% no dia 10 e 60% no dia 30; só entra a parcela posterior à data do extrato. Os valores ficam só no banco, nunca no repositório.
- **Sem apropriação** entra na base como "Não", com aviso. Pagamento de pessoal chega sem nome e sem observação.
- **Saldo previsto** no 1º dia do mês = saldo do banco no extrato (conta + aplicação) + aportes ainda fora do extrato − contas a pagar e mão de obra que vencem antes do mês. Vencida não sai do saldo: entra no aporte, na data das Premissas. Os aportes anteriores (`cfg.ant`, data e valor) são comparados com as entradas das consorciadas no extrato: com data até 3 dias antes da última entrada, só conta o que entrou (o que faltou vira aviso e aumenta o aporte); com data posterior, ainda é esperado. Extrato só com saídas não prova que o aporte não veio, por isso a referência é a última **entrada**. As linhas podem ser digitadas.
- **Ordenar e filtrar** (v695): Base, Despesas por conta, Mão de obra e Orçado ordenam pelo cabeçalho (`apOrd`, mesmo `data-ord` dos outros BIs); a Base tem filtro por credor. A ordem vale só na tela: o Excel sai na ordem do modelo.
- **Apropriar na tela** (v696): título sem apropriação ganha a lista do Plano de Contas na coluna da conta (`cfg.lin[k].c` = nível 4; em lote por "Apropriar as sem conta em"). Com a conta, entra no aporte e no Excel (em azul). Vale só para o aporte, passa para o aporte seguinte e perde para a apropriação do SIENGE quando ela chegar.
- **Aporte só em dia útil** (v697): as datas padrão (7, 15 e 21) antecipam para o dia útil anterior (`apJanUtil`), considerando os feriados das Premissas; isso não muda o valor, porque os pagamentos automáticos já caem em dia útil. Data mudada à mão para dia não útil gera aviso com botão para corrigir. No Excel, Premissas E14:E16 faz a mesma verificação.
- **Saldo do banco digitado** (v698): quando o extrato do SIENGE está incompleto, o "Saldo no banco" pode ser digitado no resumo de cada consórcio (`cfg.banco[e]` = `{v, d, rec?, ent?}`); apagar volta ao extrato. Vale só para aquele aporte: não passa para o seguinte. Título sem conta marcado "Não" à mão (ex.: já pago no banco) sai do aviso de sem apropriação.

- 2026-12-29 (sw v700): na Home, os cards de "Em desenvolvimento" (Perdas, Orçamento, Piloto, BI) deixam de aparecer travados com 🔒 para quem não tem acesso: ficam ocultos, e o título da seção some quando não há nenhum card. Regras de acesso iguais. Sem SQL.
