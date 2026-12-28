# AcquaHub — Base de conhecimento do app

> Documento de contexto para o Claude. Se você está abrindo este repositório no Claude Code,
> ele é lido automaticamente. Também pode ser colado no início de uma conversa para dar ao
> assistente a mesma base de conhecimento de quem já trabalha no app.
> **Não contém segredos** — chaves privadas/serviço ficam no Supabase, nunca no código.

## Comece aqui (onboarding em ~10 min)

> Se você é o Claude do novo colaborador: guie-o por estes passos na ordem, um de cada vez,
> confirmando cada um antes de seguir. Os detalhes técnicos estão nas seções numeradas abaixo.

1. **Acessos** — confirme que você recebeu e aceitou os convites: **GitHub** (repo
   `sirio369/aguasmg`, permissão de escrita) e **Supabase** (projeto `lwttadkctfznidzvmury`).
   Cloudflare normalmente **não** é necessário (o deploy é automático pelo push — ver §3).
2. **Pré-requisitos** (instale na sua máquina, no seu terminal):
   - **Git**, **Node.js LTS** (traz o `npx`).
   - **Claude Code CLI:** `npm install -g @anthropic-ai/claude-code`.
3. **Clone o repositório:**
   ```bash
   git clone https://github.com/sirio369/aguasmg.git
   cd aguasmg/pwa
   ```
4. **Conecte o Claude ao Supabase (MCP)** — siga a **§10**: gere seu token pessoal e crie o
   `.mcp.json` (já ignorado pelo git). Isso permite ao Claude aplicar migrações e rodar SQL.
5. **Abra no Claude Code:** rode `claude` dentro de `aguasmg/pwa`. Este `CLAUDE.md` é lido
   automaticamente — o assistente já parte com todo o contexto do app.
   - Valide o MCP pedindo: *"liste as tabelas do schema `9 - suprimentos`"*.
6. **Faça um PR de teste** (para exercitar o fluxo sem risco):
   ```bash
   git checkout -b teste-onboarding
   ```
   - Faça uma mudança mínima e visível (ex.: um comentário ou um texto de tela em `public/index.html`).
   - **Incremente** `const CACHE = 'coleta-vN'` em `public/sw.js` (ver §3).
   - **Cheque a sintaxe** (ver `CONTRIBUTING.md`): `node --check` no script e no `sw.js`.
   - Commit, `git push origin teste-onboarding`, abra o **Pull Request** no GitHub (o template
     aparece preenchido). Peça revisão ao Sander; **não** faça merge direto no `main`.
7. **Leia as Regras de ouro (§9)** antes de mexer pra valer. Resumo: nunca commitar no `main`;
   sempre subir `coleta-vN`; PRs pequenos; nada de segredos no frontend.

Pronto — a partir daqui, o resto do documento é referência (arquitetura, banco, módulos, push).

## 1. O que é

**AcquaHub** (nome interno "Coleta Águas MG") é um **PWA de campo** para o programa de redução de
perdas de água da COPASA na RMBH (Consórcios Águas Integradas — ZA1004/Contagem — e Eficiência
Hídrica — ZA0200/Betim). Usado por equipes de campo, encarregados e almoxarife, no celular
(offline-first) e no desktop.

Dois consórcios aparecem o tempo todo nos dados:
- **ZA1004** = Contagem
- **ZA0200** = Betim

## 2. Stack e arquitetura

- **Frontend:** HTML/CSS/JS **puro, sem build**. Praticamente **um único arquivo**:
  `public/index.html` (~250 KB) com um grande `<script type="module">`. Mapa via **Leaflet**;
  banco via **supabase-js** carregado do `esm.sh`.
- **Service Worker:** `public/sw.js` — cache offline + web push.
- **Backend:** **Supabase** (Postgres + PostGIS + Auth + Storage + Edge Functions). Toda a lógica
  vive em **RPCs** `SECURITY DEFINER` no schema `public`, chamadas por `sb.rpc('nome', {args})`.
- **Offline-first:** fila em **IndexedDB** + Service Worker; ações de campo são enfileiradas quando
  offline e sincronizadas depois.

### Layout do repositório
```
pwa/
  public/
    index.html        ← O APP (quase tudo está aqui)
    sw.js             ← service worker (cache + push)
    manifest.webmanifest, icon.png, logo.png
  wrangler.jsonc      ← config do Cloudflare Worker (Worker "campo", serve ./public)
  README.md, CLAUDE.md, CONTRIBUTING.md
```

## 3. Deploy (importante entender antes de mexer)

- **Push no `main` → deploy automático** no Cloudflare (Worker estático **"campo"**, serve `public/`).
  Não há etapa de build nem GitHub Action. **O que entra no `main` vai pra produção.**
- URL de produção: **https://campo.aguas-mg.workers.dev**
- **Toda mudança em `index.html`/`sw.js` exige subir a versão do cache** (senão o usuário continua
  vendo a versão antiga): em `public/sw.js`, incremente `const CACHE = 'coleta-vN'`.
  - Se a mudança altera dados de camadas do **Cadastro técnico**, incremente também `CAD_VER`
    (`'vN|'`) dentro do `index.html` para invalidar o cache do IndexedDB do cadastro.
- **Verificar o deploy** (a propagação leva ~30–60 s): faça o poll do sw publicado até bater a versão:
  ```bash
  curl -s https://campo.aguas-mg.workers.dev/sw.js | grep -o 'coleta-v[0-9]*'
  ```
- **Checar sintaxe antes de commitar** (o app não tem build que pegue erros): extraia o bloco
  `<script type="module">` para um `.mjs` e rode `node --check`.

### Service Worker (`sw.js`)
- `index.html` é **network-first** (online sempre pega a versão nova; offline usa cache).
- Demais assets: cache-first.
- Handlers de **push** e **notificationclick** (deep-link para a tela certa) — ver §7.

## 4. Supabase

- **Project ref:** `lwttadkctfznidzvmury` · **URL:** `https://lwttadkctfznidzvmury.supabase.co`
- A **anon key** fica embutida no `index.html` (é pública por design; RLS protege tudo).
- **Nunca** exponha `service_role`, `vapid_private` ou segredos no frontend.
- Ferramenta de trabalho: **Supabase MCP** (o assistente aplica migrações e roda SQL direto).
  Cada colaborador configura o MCP com **seu próprio token** do Supabase (você tem acesso ao projeto).

### Padrões de banco
- **RLS ligada** e restritiva; o acesso do app se dá por **RPCs `SECURITY DEFINER`** no `public`
  (granted a `authenticated`, revogado de `anon`/`public`).
- Helpers de papel (schema `"9 - suprimentos"`): `sup_funcao(uuid)`, `sup_e_almox(uuid)`
  (= almoxarife/admin), `sup_pode_aprovar(uuid)` (= aprovador/admin).
- **Perfil/roles:** tabela `public.perfil` (id, email, nome, cargo, **funcao**, ...). Funções:
  `admin`, `campo`, `aprovador`, `almoxarife`, `frotas`, `qsms`. O app carrega o próprio perfil via RPC
  `app_me` (objeto `ME`: `is_admin`, `is_almoxarife`, `pode_aprovar`, `funcao`, `equipes`). `funcao='qsms'` é
  legado e não libera nada; o acesso à gestão QSMS é `ME.qsms` (admin, `perfil.qsms_acesso` ou cargo de QSMS).
- **Aprovação/notificação é única pro app inteiro** (não crie hierarquia paralela por módulo):
  `perfil.aprovador_uuid`/`aprovador2_uuid` (config. em Administração › Colaboradores) + `sup_aprovadores_de(uid)`
  + `sup_notificar(...)` disparado por **trigger** na tabela de negócio (nunca inline na RPC). Ver
  docs/MODULOS.md §0.9 e §6.4 (segundo módulo a reaproveitar isso, depois de Suprimentos).
- **Storage:** `fotos-campo` é **público** (só foto operacional); foto/documento com **dado pessoal** (`cnh/`, `pessoas/`,
  `epi/`, `seg/`, `sst/`) vai no **privado `fotos-privadas`** — upload por `fotosBucket(path)`, exibição por URL assinada
  automática (LGPD, 2026-11-06; ver `docs/MODULOS.md §0.12`). `biblioteca` é público (documentos de referência).
- **Geometria:** PostGIS, **SRID 31983** (UTM, metros). Distâncias em metros direto com `ST_Distance`
  (não converta pra `geography`: dá erro "Only lon/lat supported"). Para exibir no mapa, transforme
  para 4326.
- **Ao rodar SQL:** `execute_sql` do MCP retorna **apenas o resultado da última instrução**. Para
  checar várias coisas numa tacada, combine com `jsonb_build_object(...)`.
- **Teste E2E com rollback** (validar RPC sob um usuário sem gravar nada):
  ```sql
  do $$ begin
    perform set_config('request.jwt.claims',
      json_build_object('sub','<uuid>','role','authenticated')::text, true);
    -- chame as RPCs ...
    raise exception 'ROLLBACK_OK :: %', '<resumo>';
  end $$;
  ```

### Esquemas (cadastro técnico + operação)

**Regra de separação (2026-09):** schema define a **audiência**, não só o assunto.
- **Geo-facing** (o time de GIS conecta o QGIS aqui): `1`–`5`, `7`, `8`, e camadas via view.
- **App-only** (invisível ao GIS — sem `USAGE` pra papéis `gis_*`, acesso só via RPC `SECURITY DEFINER`):
  `9`, `10`, `11`, `12`, `15`, `16`. Tabela nova = decisão explícita no PR de qual lado ela cai.

| Schema | Conteúdo |
|---|---|
| `1 - suporte_geografico` | limites, apoio |
| `2 - infra_agua` | rede, nós de água (`nos_agua`), unidades operacionais, **`vrps`** |
| `3 - comercial` | ligações |
| `4 - redes_terceiros`, `5 - info_copasa` | apoio/cadastro |
| `7 - setorizacao` | **setorização**: `dmc_projetado`/`vrp_projetada` (WaterGEMS), `dmc` (dimensão versionada vigente), `dmc_ligacao`, `dmc_resumo` |
| `8 - coleta_campo` | **coleta de campo geo**: pressão (`mapeamento_pressao`), loggers (`instalacao_logger_calibracao`, `logger_pressao`), pesquisa (`pesquisa_trecho`), **ocorrências da pesquisa** (`ocorrencia`), estanqueidade (`ponto_estanqueidade`), visita a VRP (`vrp_visita`), **pavimento a recompor** (`pav_recomposicao` + ensaio de reaterro `pav_reaterro_ensaio`/`pav_reaterro_evento`, app-only, RLS deny-all), **programação de pesquisa** (`programacao_pesquisa`, `rede_pp_segmento`/`_fonte`, `pp_config` — app-only mesmo estando neste schema geo, sem policy pra `gis_*`), **trajeto pesquisado pelo rastreador** (`pesquisa_rota`/`pesquisa_rota_ponto`, app-only, revogadas dos `gis_*`) + views |
| `9 - suprimentos` | almoxarifado (insumos, EPI, equipamentos, notificações) — *app-only* |
| `10 - Frotas` | veículos, condutores/CNH, termo de responsabilidade, vínculos (self-service), lavagem, manutenção — *app-only* (QSMS/treinamento, Equipes, Ocorrência e empréstimo **removidos por completo** em 2026-09; **abastecimento removido** em 2026-10-14) |
| `11 - perdas_nrw` | analítico/config do módulo de Perdas: `parametros_nrw`, `linha_base`, `medicao_entrada`, `consumo_dmc` — *app-only* |
| `12 - retaguarda` | registros de campo que viram processo (Auxiliar de Programação): `captacao_cliente` (PII: CPF/fotos), `abertura_servico` + `vw_captacao`/`vw_abertura_servico`, `pesquisa_dia_os` (OS SIGOS do dia de pesquisa por colaborador × consórcio, §4.3.9) — *app-only* |
| `13 - projetos_obra` | **Projetos**: árvore de avanço (`intervencao_estado`), log de avanço, documentos e o **pipeline Engenharia → Qualidade → Obras** (`etapa_modelo`, `intervencao_etapa`, `intervencao_etapa_evento` append-only, view `vw_iv`) — *app-only*; a geometria das intervenções fica no `7` |
| `14 - pessoas` | **legado** da antiga Gestão de Pessoas (removida do app em 2026-10): candidatos (PII), admissão, checklist, desligamento — *app-only*; pode ser dropado com `docs/migracao_remove_gestao_pessoas.sql` |
| `15 - telemetria` | **telemetria do CCO COPASA** (vazão/volume macro, nível reservatório, bombas/pressão booster): `tele_unidade` (dimensão + cruzamento c/ cadastro), `tele_leitura` (formato longo), `tele_carga` + views `vw_cobertura`/`vw_cadastro_sem_tele` — *app-only* |
| `16 - qsms` | **Segurança do Trabalho / QSMS** (2026-10-28): APR, PT (altura) e PET (espaço confinado) digitais — `qsms_atividade`, `qsms_formulario`, `qsms_participante` (assinaturas), `qsms_medicao` (gases), `qsms_evento` (verificações); **Indicadores SST** (2026-11-05): `sst_*` (inspeção, DDS, ocorrência + ação, ASO, treinamento, CIPA) + views `bi_sst_*` lidas pelo BI QSMS via o login genérico dos BIs `bi_leitura` (grupo `bi_qsms_leitura`; BI novo = grupo `bi_<area>_leitura` + `grant … to bi_leitura`); o BI publicado lê em Import pela API HTTPS (`rpc/bi_dados` + chave por BI em `public.bi_api_chave`, `docs/migracao_bi_api.sql`) porque o serviço não aceita o certificado do Postgres; nada pode ser apagado (trigger) — *app-only* |
| `17 - sigos` | **Carga SIGOS** (2026-11-06): relatórios de OS do SIGOS enviados pelo Auxiliar de Programação — `arquivo` (log de cargas), `os_aberta` (carteira: Relação substitui por unidade do arquivo, 2026-11-11), `os_encerrada` (Encerradas acumula), views `vw_os_*` (BI via `bi_sigos_leitura`) + `bi_producao_os`/`_redes`/`_pesquisa` (o BI Dashboard Producao lê Encerradas, avanço de obra e pesquisa pela API `rpc/bi_dados`, chave `producao`, 2026-11-10 — `docs/migracao_bi_producao.sql`), `geo_endereco` (cache de localização da tela OS não executadas); bucket privado `sigos-relatorios` + Edge Function `sigos-ingest` — *app-only*, ver `docs/MODULOS.md §21` |
| `18 - rh` | **RH / ponto** (2026-11-13): base única de horas do Kairos — `empresa` (CNPJ → ZA), `arquivo` (log de cargas), `funcionario` (CNPJ+CPF, `perfil_id` pelo CPF), `ponto_dia` (1 linha por funcionário × dia; dia sobreposto fica com o relatório emitido por último), `ponto_dia_hist` (versões anteriores), `ponto_resumo`, `tratativa` + `tratativa_evento` (validação gestor → RH); bucket privado `rh-ponto`; PII (CPF/PIS) — *app-only*, ver `docs/MODULOS.md §22` |
| `19 - orcamento` | **Orçamento por organograma** (2026-11-23, 🚧 tela `public/orcamento.html`): catálogos da base parcial do *Orçamento Budget.xlsx* — `orc_premissa` (encargos/benefícios/HE/EPI), `orc_za` (ZA1004/0200/1500/1600), `orc_cargo` (função → salário/regime/adicional/HE; cargo manual quando não existe), `orc_aprop` (aba Auxiliar, cód. SIENGE), `orc_item` (Locação + celular/dados/notebook/kits) — e o quadro: `orc_quadro`, `orc_pessoa` (caixa = linha de MO; modalidade, ZAs, apropriação, mês entrada/saída), `orc_equipe` + `orc_equipe_membro`, `orc_vinculo` (item ligado a pessoa **ou** equipe); gate próprio `orc_usuario`/`orc_dono` (desde v450) — *app-only*, ver `docs/MODULOS.md §24` |
| `21 - admin` | **Administração**: parâmetros de cálculo dos BIs (`parametro`, `parametro_log`) e **foto mensal dos indicadores** (`bi_foto`, `bi_foto_exec`, job `bi_foto_mensal`, 2026-12-28 — só guarda o que não tem data própria; `docs/migracao_bi_foto_mensal.sql`) + **acesso por subtela do BI novo** (`bi_tela`, `bi_acesso`, `bi_acesso_log`, 2026-12-28, `docs/migracao_bi_modulo.sql`) — *app-only*, ver `docs/MODULOS.md §36` e `§40` | e `§41`
| `22 - rastreio` | **Piloto de rastreamento das equipes** (2026-12-03): `aparelho` (celular corporativo com o app AcquaHub Suporte (ex-"AcquaHub Rastreio") — único aceito pela Edge Function desde a v562 —, vinculado a um `perfil`; tempo entre pulsos e último retrato do celular), `posicao` (1 linha por envio, 48 h), `vinculo` (histórico de vínculos) e `evento` (histórico do celular, sem prazo) — *app-only*, gravado pela Edge Function `rastreio-ingest`, ver `docs/MODULOS.md §34` |
| `public` | RPCs + `perfil`, `push_subscription`, `push_config` |

> `6 - analises` foi **aposentado** na reorg de 2026-09 (`logger_pressao` → `8`; `dmc` → `7`; NRW → `11`).

**Papéis GIS (2026-09, consolidado 4 → 2):**
- **`gis_visualizacao`** = *leitura*: `SELECT` em todo o acervo geo (schemas `1`–`5`, `7`, `8`) + `INSERT/UPDATE/DELETE` em `public.layer_styles` (salvar estilo QGIS). Sem escrita em dado geo.
- **`gis_editor`** = *edição*: **herda `gis_visualizacao`** + escreve **só** onde se edita geometria à mão: `7 - setorizacao.dmc_projetado`, `7 - setorizacao.vrp_projetada`, `8 - coleta_campo.instalacao_logger_calibracao`. `dmc`/`dmc_resumo`/`dmc_ligacao` são **só leitura** (saída de recálculo).
- `gis_projetos` / `gis_obras_servicos`: **dropados** (2026-09) — absorvidos pelo modelo de 2 papéis.
- Nenhum papel `gis_*` tem `USAGE` em `9`/`10`/`11`/`12`. Auditoria (deve retornar 0 linhas, ignorando `pg_catalog`/`information_schema`/`net` herdados de `PUBLIC`):
  ```sql
  select r.rolname, n.nspname
  from pg_namespace n
  cross join (values ('gis_visualizacao'),('gis_editor')) r(rolname)
  where has_schema_privilege(r.rolname, n.oid, 'USAGE')
    and n.nspname not in ('1 - suporte_geografico','2 - infra_agua','3 - comercial','4 - redes_terceiros',
                          '5 - info_copasa','7 - setorizacao','8 - coleta_campo','public',
                          'pg_catalog','information_schema','net');
  ```

**Vitrine GIS — `0 - vitrine_gis` (2026-09):** schema de *apresentação* read-only pro QGIS. 14 views `vw_gis_*` (inclui `vw_gis_cadastro_comercial` sobre `3 - comercial`, abaixo) sobre schemas `7`/`8` (+ join com `2` na `vw_gis_vrp`), só `geom` + colunas estáveis — sem PII, sem `foto_*`/`gps_*` cru, sem `respostas`/`fotos` jsonb, sem internos de cálculo. Views **definer** (rodam como `postgres`) → sobrevivem à revogação de USAGE em 7/8.
- `GRANT USAGE + SELECT` só pra `gis_visualizacao` (editor herda). Nenhuma view pode referenciar `9`–`12` (checar com `pg_depend`) — se um dado app-only precisar ir pro mapa, **move a tabela pro schema geo** primeiro (ex.: `ocorrencia` `12`→`8` em 2026-09) e só então cria a view curada.
- `vw_gis_dmc_projetada` = `dmc_projetado.geom` + KPIs firmes do `dmc_resumo` (1:1 por `dmc_id`); provisórios (`economias`, `consumo_medio_total`, contagens de VRP/OS) ficam de fora até estabilizar.
- **`vw_gis_cadastro_comercial` (2026-09-17):** cadastro comercial concentrado por **matrícula**, 1 linha por ligação (134 k) sobre `"3 - comercial".ligacoes` (que mistura cadastro + roteiro de leitura E-341 + perdas). Resolve, via **subconsulta escalar** (mantém 1:1, sem fan-out), o **nome da rua** (`"1 - suporte_geografico".logradouros` por `cd_localidade`+`cd_logradouro` — o mesmo código existe em >1 localidade; fallback por `consorcio` só quando `cd_localidade` é nulo) e o **bairro** (`bairros` por `cd_localidade`||`lpad(cd_bairro,6)`, com fallback `'Bairro <cd>'`); monta `endereco` (rua+número+complemento), `roteiro_leitura` (`setor-rota-face-sequencia`) e `consorcio_nome`. Traz o **setor de leitura** cru (`setor`) **e** o **`setor_efetivo`** (2026-09-17): as 76 avulsas (`setor='00' and rota='00'`, flag `avulsa`) herdam o setor do ponto de leitura real mais próximo (mesma ancoragem da `vw_roteiro_leitura`, mas inline — a subconsulta nearest-neighbor só roda p/ as avulsas, sem o windowing da view de roteiro). Sem PII (`ligacoes` não tem nome de cliente/CPF). **Cobertura (2026-10-23):** bairro 98,6% (1.892 sem nome), rua 99,98% (Contagem e Betim; `logradouros` agora tem Betim). `geom` nativo 31983.
- **Situação da ligação — fonte única `ligacoes` (2026-10-23, sw v272):** `"3 - comercial".ligacoes.situacao` (CD_SITUACA, água: R/I/F/P) é a situação oficial; `situacao_lig` (CD_SITUA_1) parece ser de esgoto e **não** é usada pelo app. Nova coluna **`situacao_desde`** (DT_SITUACA = data da última mudança). **Priorização de HD** (`hd_priorizacao.situacao_lig`, snapshot) e **fiscalização** (`situacao_atual`) passaram a ler a `ligacoes` (antes: micromedição do último mês); `app_nrw_hd_sync_situacao()` atualiza só as matrículas que mudaram e recalcula os derivados via `app_nrw_hd_recompute_derive(p_matriculas)`. As RPCs `app_nrw_hd_ranking/detalhe` e `app_nrw_fraude_ranking/detalhe` devolvem `situacao_desde` (fraude_detalhe: `endereco.situacao_lig` foi trocado por `endereco.situacao` + `situacao_desde`). `vw_gis_cadastro_comercial` **não tem mais `volume`/`consumo_medio`** (volume é só da micromedição) e ganhou `situacao_desde`. **Rotina diária** (script local `COPASA/scripts/atualizacao_cadastro/8_sync_ligacoes_situacao.py`): lê só 4 campos do `cliente.dbf`, envia em lotes a `app_ligacoes_sync_situacao(jsonb)` (diff no servidor, histórico em `ligacoes_situacao_hist`) e chama `app_ligacoes_pos_sync()`. Nenhum volume do cliente.shp é usado.
- **Cadastro de ligações e nós — carga de 23/10/2026 (COPASA 202609):** `ligacoes` (135.096 = +223 novas, consórcio pelo polígono de `limite_za`) ganhou `economias_com/ind/pub/cat4` (QT_ECONO_1..4; `economias` = QT_ECONOMI = residencial, inferido), `categoria` (residencial|comercial|industrial|publica|cat4|mista|sem_economia), `ramo_atividade`, `grupo_faturamento`, `situacao_desde`; **`volume` e `consumo_medio` foram REMOVIDAS da tabela** (volume é só da `micromedicao_historico`); `valor_faturado` ficou como estava (defasado). A geometria vem do ponto do `cliente.shp` (NÃO de NU_COORDEN/NU_COORD_1, que divergem >1 m em ~5,3 mil imóveis). Rotina diária: `COPASA/scripts/atualizacao_cadastro/9_sync_ligacoes.py` → RPC `app_ligacoes_sync` (diff no servidor; histórico de situação/geometria em `ligacoes_situacao_hist`) + `app_ligacoes_pos_sync`. `vw_gis_cadastro_comercial` expõe as colunas novas (44 colunas). `nos_agua` ganhou `estado`, `diametro`, `pressao`; `cota` agora = QT_COTA__1 (NULL = sem cota; antes recebia QT_COTA_IN, 0 em 99,97%); 1.066 nós novos (+2 em `unidades_operacionais`), textos corrigidos (mojibake 757→4). Script `10_sync_nos.py` (RPC `app_nos_sync`, `--simular` só conta). Backups `_bkp_*_20261023` nos schemas 2 e 3.
- **Logradouros, bairros e limite da ZA — carga de 23/10/2026:** `logradouros` 12.875 (+4.851, inclui Betim) com `cd_localidade` (CD_LOCAL_1), `cd_localidade_log`, `num_min2/num_max2` (outro lado da via); ~2,2 mil linhas antigas ainda sem localidade. `bairros` 155 (+28) com **polígono inteiro** (não mais recortado pela ZA; decisão do usuário para cruzar com os clientes). `limite_za` ZA1004 atualizado (−0,27%); 4 ligações antigas ficaram fora do próprio limite. Scripts `11_sync_logradouros.py` e `12_sync_bairros_limite.py` (`--simular` só conta); RPCs `app_logradouros_sync`, `app_bairros_sync`, `app_limite_za_set`. Backups `_bkp_logradouros|bairros|limite_za_20261023` (schema 1).
- **Ordens de serviço e municípios — carga de 23/10/2026:** `"5 - info_copasa".ordens_servico` passou de 11.941 (só vazamento/falta d'água) para **78.695** com **todos os tipos de serviço** (575 códigos; o filtro por vazamento continua `cd_servico like '148%'/'149%'` ou `de_servico ilike '%vazamento%'` — hoje 15.009). Colunas novas: `tempo_d`, `vol_uti`, `cd_bairro`, `grupo_servico` (DE_GRUPO_S, filtra o tipo sem ilike), `dt_limite`, `sigla_unidade`; índice único em `nu_os`. Matrícula 0 → NULL, tempo_atend <0 ou >8.760 h → NULL, geometria = ponto do .shp, consórcio pelo polígono da ZA. Rodar o `13_sync_os.py` todo dia também fecha as OS abertas (atualiza parecer/execução). `municipios` ganhou `sigla_gerencia`, `cd_nivel3`, `dt_inicio_concessao`, `dt_fim_concessao` (atributos COPASA; geometria IBGE mantida) e **Ibirité** (única que toca as ZAs; geometria COPASA). Scripts `13_sync_os.py`, `14_sync_municipios.py` (`--simular`); RPCs `app_os_sync`, `app_municipios_sync`; backups `_bkp_ordens_servico|municipios_20261023`.
- **Fiscalização — classes pelo cadastro (2026-10-24):** `mm_matricula_stats.classificacao` agora considera `ligacoes.situacao`/`situacao_desde`: *fraude_potencial* e *factivel* só valem se o cadastro ainda é I/F/P; se virou Real depois dos meses anômalos → **`reativada`** (3.127, ~20 mil m³/mês regularizados; fora da lista de suspeitos, lente `p_lente='reativadas'`); se já era Real antes → **`divergencia_cadastro`** (6). O score deixa de pontuar `meses_irregular` nessas classes; `app_nrw_mm_stats_rebuild` aplica a regra nas próximas rodadas; `n_anomalas` (mm_resumo/mm_dmc) não conta `reativada`. Backup `_bkp_mm_matricula_stats_20261024`.
- **Trava aplicada (2026-09):** `gis_visualizacao` **não tem mais** USAGE em `7 - setorizacao` / `8 - coleta_campo` — o leitor puro enxerga só `1`–`5` + `0 - vitrine_gis`. O `gis_editor` mantém USAGE em 7/8 + `SELECT`+escrita nas 3 tabelas de edição de geometria (`dmc_projetado`, `vrp_projetada`, `instalacao_logger_calibracao`); o resto de 7/8 ele também lê pela vitrine.
- **Repontar o projeto QGIS** ("Águas MG"): camadas de leitura → `0 - vitrine_gis.vw_gis_*`; as 3 de escrita seguem na tabela crua (conectar como `gis_editor`).

## 5. Convenções do frontend (`index.html`)

- **Um arquivo grande**; funções agrupadas por módulo, com comentários `// ---------- NOME ----------`.
- Telas: `const SCREENS=[...]`; navegação por `irPara('idDaTela')`; botões `data-go="tela"`.
- Helpers globais: `$` (querySelector), `toast(msg)`, `sb` (cliente supabase), `ME` (perfil),
  `gps` (última posição).
- **Envio de ações (online/offline):** `supEnviar(item, okMsg, after)` e a fila `enviarOuEnfileirar`
  gravam numa store IndexedDB e sincronizam. Ações que **precisam de resposta do servidor na hora**
  (ex.: gerar código, aceitar termo) são feitas **online** e avisam se offline.
- **Estilo:** usa variáveis CSS (`var(--acc)`, `var(--card)`, `var(--line)`, `var(--bad)`,
  `var(--ok-bg)`, `var(--warn-bg)`, ...). Reaproveite-as em vez de cores fixas.
  `.mod`/`.grid` (cards de módulo) são **globais**, reaproveitados em vários hubs (home, Frota,
  Almoxarifado...) — se só uma tela precisa de ajuste de tamanho, use um override escopado
  (`#idDaTela .mod{...}`), como em `#home` (2026-09, botões menores pra caber sem rolar).
- **Relatórios/PDF** (termo de equipamento, comprovantes, ficha de logger): overlay `#relatorio`
  com `REL_CSS`, impressão via `window.print()`.
- **Mapas (Leaflet):** todo mapa novo deve chamar `mapAddCamadaBase(map,tileOpts,ctlPos)` em vez de
  criar seu próprio `L.tileLayer(...)` — é o que dá o botão pequeno de alternar rua/satélite (Esri
  World Imagery, grátis) já usado nos 9 mapas do app (2026-09). Detalhe em `docs/MODULOS.md` §1.

## 6. Mapa de módulos (tela → funções/RPCs principais)

> **Detalhe granular por módulo** (telas, estado, funções-chave, RPCs com args, tabelas/colunas e
> "cuidados") em **[`docs/MODULOS.md`](docs/MODULOS.md)**. **Leia a seção do módulo que você vai
> editar antes de mexer** — este mapa aqui é só o panorama.

**Coleta de campo** (schema `8 - coleta_campo`):
- **Mapeamento de pressão** (`pressao`) — tela inicial é o **mapa** (limites das ZAs + DMCs oficiais + rede com opacidade, liga/desliga; filtros de ZA e de um DMC — sw v408; com DMC escolhido, **pares D/F sugeridos p/ teste de estanqueidade** nos cruzamentos da rede com o limite, `app_pressao_estanq_pontos`, sw v409 — no mapa só o losango preto da fronteira, sem chips D/F, sw v432/v433; ponto "Você" e as pressões das **últimas 36 h de todos**, `app_pressao_recentes`/`app_pressao_dmcs`, 2026-11-17, sw v407); **➕ Registrar pressão** abre o formulário `pressao_reg` (leitura de manômetro + foto + GPS, `app_registrar_pressao`). A antiga tela fixa de pontos do Teste de estanqueidade foi **removida** (v407) e substituída pelos pares calculados por DMC (v409).
- **Loggers** (card "Loggers" → hub `loggers_hub` com **Temporários**/**Fixos** → `loggers`/`logger_det`) —
  os dois modos usam a **mesma tela**; `lgModo` filtra pela flag `logger_temporario` (true=temp, false=fixo)
  e define a flag na criação (`app_logger_criar.p_temporario`). Ciclo do temporário: **pendente → instalado → dados pendentes
  (removido) → concluído** (a remoção sai direto de "instalado"; não há mais promoção automática após
  7 dias); **o fixo termina em "instalado"** (sem remoção; `app_logger_remover` recusa fixo — 2026-11-11, sw v366).
  **OS SIGOS** (2026-11-11): campo **obrigatório** na instalação/criação (`p_os_sigos`; no banco ainda opcional até a fase 2), linha editável no detalhe
  (`app_logger_set_os_sigos`), selo na lista e chips "SIGOS:" de situação, incl. encerrado no app × não executado
  no SIGOS — `docs/migracao_logger_os_sigos.sql`, `docs/MODULOS.md §2.2`. Fotos: HD, leitura, numeração, cavalete, fachada + **foto extra** (opcional); relatório PDF.
  View `vw_loggers` (tem `consorcio`, geom real × planejada; `situacao_atual` é **derivada** das datas —
  não há coluna `situacao` na tabela base `instalacao_logger_calibracao`). Filtro por situação **e por
  consórcio** (ZA1004/ZA0200). No **lápis** (aprovador/admin) dá pra editar/anexar todas as fotos e 3
  campos de **OS COPASA** (instalação/remoção/social). RPCs `app_logger_*` (`_criar`/`_instalar` têm
  `p_foto_extra`; `_editar` recebe paths de foto + OS via `p_campos`).
  **Multiplicador de pressão** (2026-09, só no logger concluído, antes do card "Mínima"): fator
  (padrão 1, editável só por quem já vê o lápis) aplicado **junto com** a conversão kPa→mca — nunca
  no kPa cru. Coluna `multiplicador_pressao`, RPC `app_logger_set_multiplicador`; entra dentro de
  `logger_pressao_stats` e da view `vw_logger_pressao`, então cards, gráfico, CSV e qualquer BI que
  leia a view saem todos já corrigidos, sem passo extra — **não aparece no PDF** (removido 2026-09,
  é detalhe operacional do app/CSV). **CSV (2026-09)** mostra as 4 etapas do cálculo por linha:
  `Pressao_Inicial + Unidade_Inicial → Multiplicador → Pressao_Ajustada → Pressao_Final + Unidade_Final
  → Converteu_MCA` — **colunas sem unidade no nome, unidade só na pressão em coluna própria (2026-09-16)**;
  `Unidade_Inicial` é dinâmica (`kPa` no "Sim", `mca` no "Não"), `Unidade_Final` sempre `mca`. A view
  `vw_logger_pressao` foi recriada (drop+create) com esses nomes (`pressao_inicial`/`pressao_ajustada`/
  `pressao_final`/`unidade_*`/`converteu_mca`); a vitrine `vw_gis_logger_pressao` **também** foi renomeada
  igual (saíram `pressao_kpa`/`pressao_mca` — **repontar a camada no QGIS**). Detalhe em `docs/MODULOS.md §2.2`.
  **Seletor "Necessário conversão para MCA?" (2026-09-16):** na tela de conclusão + no logger concluído,
  segmento Sim/Não (`instalacao_logger_calibracao.converter_mca`, default true, RPC
  `app_logger_set_converter_mca`) muda só o divisor — `mca = kpa*mult/DIV`, `DIV=9,80665` (Sim) ou `1`
  (Não = dados já em MCA, só aplica o multiplicador). Espelhado em `logger_pressao_stats`/`vw_logger_pressao`.
  **Card "Modelo (previsto)"** (2026-09): logo acima do grid Mínima/Média/Mediana/Máxima, com
  `p.pressao_modelo` (já existia, sem RPC nova) — comparação rápida modelo × medido, no logger
  concluído e no preview de finalização. **No PDF mora no tópico 5 · Pressão** (saiu do tópico
  1 · Localização, onde ficava sem nada pra comparar do lado).
- **Pesquisa** (`pesquisa`/`ocorrencia`/`produtividade`) — trajeto pelo rastreador + ocorrências + produtividade. Desde a **v665** (2026-12-28)
  é a **única** pesquisa do app, aberta a todos em 🛠️ Execução: o traçado manual (trechos retos) saiu e a antiga "Pesquisa - Rastreador"
  (`pesquisa_rt`) assumiu o id `pesquisa` (`docs/migracao_pesquisa_rastreador_liberada.sql`): quem tem o app AcquaHub Suporte vinculado toca em Iniciar/Finalizar
  trajeto e o rastreador marca a cada **2 s** (`rastreio_app_sync` devolve 2 com trajeto aberto no app 1.6+, 10 no 1.3–1.5; pontos filtrados estilo Strava — pico, suavização, carro, pausa — em `pesquisa_rota_limpa`, sw v631); o finalizar
  limpa o percurso (precisão, carro > 10 km/h) e grava trechos retos em `pesquisa_trecho` (`rota_id`), então programação/
  passadas/Acompanhamento/Relatório diário seguem iguais. Tabelas `pesquisa_rota`/`pesquisa_rota_ponto` (schema 8,
  app-only), job `pesquisa_rota_auto_fechar` — ver `docs/MODULOS.md §4.3.10`.
  As **ocorrências** (vazamentos e, desde 2026-10-27, **fraudes** — tipos `Fraude - …`; vazamento = tudo que não é
  fraude) registradas aqui (`app_ocorrencia_registrar`, consórcio pelo ponto, tabela
  `"8 - coleta_campo".ocorrencia` — dado geo, exposta no mapa via `0 - vitrine_gis.vw_gis_ocorrencia`)
  alimentam a fila de **Abertura de serviços** (ver Auxiliar de Programação), onde recebem nº de OS.
- **Programação de pesquisa de vazamento** (`programacao_pesquisa`, dentro de Auxiliar de Programação;
  só aprovador/admin) — o programador desenha polígonos no mapa (`app_pp_rede_no_poligono`) e vincula
  as redes selecionadas a um colaborador (`app_pp_atribuir`/`app_pp_desatribuir`, tabela
  `"8 - coleta_campo".programacao_pesquisa`). O geofonista vê sua programação na tela **Pesquisa**
  (camada roxa, `app_pp_minhas`) e ela some conforme ele registra trechos reais; **Produtividade** cruza
  cadastro-programado × cadastro-executado × reporte de campo × **histórico de execuções** (`app_pp_mapa`
  — a 4ª camada, 2026-09, é um log permanente/insert-only em `pp_execucao`, independente do ciclo de
  atribuição ao vivo, que pode ser resetado/reprogramado à vontade sem perder o registro histórico de
  quando cada trecho foi pesquisado). **Redesenho 2026-09 (Fases 1-4, ver docs/MODULOS.md §4.3.7-4.3.8):**
  o TR exige **5 passadas** de toda a rede → conceito de "passada" (`pp_execucao.n_passada`), `pp_recompute`
  só conta traço posterior à programação, e o módulo foi separado por público: geofonista tem Pesquisa +
  "Minha produtividade" pessoal simplificada (`app_pesquisa_minha`, `auth.uid()`); time interno tem, no
  Auxiliar de Programação, **Programar** (rede colorida por nº de passadas 0×..5+×) + **Acompanhamento**
  (tela `pp_acomp`: KPIs com 2 km + vaz/km por km de rede, progresso das 5 passadas, mapa heatmap de
  passadas + ocorrências/reporte ativáveis — ocorrência com popup e atalho p/ o card na Abertura de serviços —,
  produtividade por colaborador com ocorrências/km = (vazamentos + fraudes) ÷ km de rede, matriz ocorrências por
  tipo × local que abre a Abertura já filtrada; a Abertura de serviços — ocorrências filtra por tipo, local e
  consórcio). O cruzamento roda em
  **pedaços de rede** (`"8 - coleta_campo".rede_pp_segmento`, ≤ `pp_config.seg_max_len_m`, **não** a rede
  cadastral inteira) — buffer (`pp_config.tol_m`) + alinhamento de azimute (`max_ang_deg`) + % de
  cobertura (`cov_pct`, ou `min_len_m`+herança de vizinho pra cotos curtos). Detalhe completo, incl. a
  segmentação resiliente a reimportação da base de rede, em `docs/MODULOS.md §4.3`.
- **Entrevistadores** (`entrevistadores`) → só o que é de campo do entrevistador: **Captação de clientes**
  (`captacao`, view `vw_captacao`), **Solicitação de serviços** de campo (`abertura_servicos`) e
  **Registro de ocorrência** (`ent_ocorrencia`). **Ocorrências registradas** (`ent_oc_gestao`) e
  **Roteiro de leitura** (`roteiro`) **saíram daqui** (2026-10 reorg) para o Auxiliar de Programação (o Roteiro de leitura foi **removido do app** em 2026-11-09).
- **Auxiliar de Programação** (`auxiliar_programacao`, na Home › 🧰 Suporte; **exibido como "Gestão Interna"** desde a v634) — **acesso geral próprio da tela**
  (reorg 2026-10): gate `homeGate()` por **`ME.aux_acesso`** (= `perfil.aux_acesso`, admin sempre), controlado por
  uma **⚙️ engrenagem geral** (`#apCfg`, admin) que abre a tela **`aux_acesso`** (lista de usuários com toggle,
  `auxAcInit`/`auxAcRender`, RPCs `app_aux_acesso_listar`/`app_aux_acesso_set` — espelham `dev_acesso`). A
  **engrenagem exclusiva de VRP saiu**: a Gestão de VRPs agora é liberada pelo mesmo acesso geral
  (`app_me.vrp_gestao` e `vrp_pode_gestao()` passaram a incluir `aux_acesso`). Seed de continuidade: os
  **aprovadores** existentes receberam `aux_acesso=true`. `apInit()` monta o hub (barra as não-autorizadas); a **1ª categoria é 📋 Gestão Geral** (2026-11-12, sw v372:
  Consolidador + **OS Pendentes** = ex-"OS não executadas" + **📊 Relatório consolidado** `fisc_rel` = Excel formatado do Consolidador com período, só validado × tudo, filtros por atividade/gestor/agrupamento, sw v386; base separada AcquaHub × SIGOS e VRP = Vistoria primária × Manutenção no banco, sw v391, + Substituição × Instalação de VRP, sw v553, versão Fiscalização no bloco 🏛️ (`fiscv_rel`, só validado, sw v395), `docs/MODULOS.md §21.6.1`); depois:
  - **🧾 Serviços comerciais:** Criação de matrículas (`matriculas`) · **Abertura de serviços** (`programacao_servicos`
    em `pgModo='comercial'` — só a seção de **solicitações** `app_abertura_fila`/`_os`) · Ocorrências registradas
    (`ent_oc_gestao`) · ~~Roteiro de leitura~~ (removido em 2026-11-09, sw v338; RPCs `app_roteiro_*` e views seguem no banco) · **Priorização de troca de HD** e
    **Fiscalização de irregularidades** (abrem `perdas.html?s=hdpri` / `?s=fraudepri` — ver Perdas/NRW) · **Situação dos Imóveis** (`perdas.html?s=situacao`, 2026-10-30: ligações por situação R/I/F/P e por **há quantos dias** estão nela — `ligacoes.situacao`/`situacao_desde` —, filtros em dropdown sobre um mapa em largura total com limite das ZAs + polígono e um botão de export .xlsx com a contagem; RPCs `app_sit_imoveis_resumo/lista/mapa`, gate `_nrw_fraude_gate`). · **Programação do recadastramento** (`recad_prog`, 2026-11-09, sw v336: todas as matrículas no mapa × OS SIGOS 1990100 de recadastramento — recadastrada / status da carteira por colaborador / encerrada sem execução / sem OS —, visitas, % recadastrado, polígono e export CSV; RPCs `app_recad_dados`/`app_recad_export`, `docs/MODULOS.md §21.3`). · **Mobilização social** (`mobsoc`, 2026-12-04, sw v548: mapa único de todas as intervenções não concluídas e das matrículas — OS SIGOS 7327900 por status e as do raio sem OS — com filtros de período/situação, seleção por área e .xlsx; agenda em tabela com as datas da programação; RPCs `app_mobsoc_painel`/`app_mobsoc_sem_os`, `docs/MODULOS.md §35.1`). · **Logística reversa de HD** (`hd_caixas`, 2026-11-18, sw v415: caixas de HD recebidas da COPASA por consórcio — nº + HD inicial/final —, pendente de retirada → vinculada a um responsável (em execução) → devolvida pelo gestor; tela inicial com a situação por consórcio + 3 telas — Cadastro (colando do Excel), Vinculação e devolução (filtros, lote, por pessoa, CSV) e **Análise** estilo BI (sw v416: histórico no tempo, em execução por período, quem mais recebeu/devolveu, tempo médio com a caixa, movimentações); schema `12 - retaguarda` `hd_caixa`/`hd_caixa_evento`, RPCs `app_hdcx_*`, `docs/MODULOS.md §21.7`). *(Análise
    por matrícula / `?s=mm` foi removida do Auxiliar em 2026-10-20; a tela segue existindo no cockpit NRW.)*
  - **🛠️ Serviços técnicos** (2026-11-30, sw v495) junta em **subcategorias** (`.apsub`) Pesquisa de vazamentos, Gestão de VRPs e Setorização:
  - **🎧 Pesquisa de vazamentos** (nesta ordem no hub, 2026-10-30): Programação de pesquisa (`programacao_pesquisa`) ·
    **Abertura de serviços** (`programacao_servicos` em `pgModo='pesquisa'` — só a seção de
    **ocorrências** de vazamento `app_ocorrencia_fila`/`_os`; desde 2026-11-11, sw v365, com abas do **ciclo da OS** — pendente de criação / em aberto / encerrada — e chips de situação no SIGOS, igual à Gestão de VRPs, §4.2) · **Relatório diário** (`pp_diario`, 2026-10-30: lista de
    blocos dia × colaborador × consórcio no estilo da Gestão de Pavimento — abas Pendente de OS/OS criada/Todos, chips de
    prazo, filtros de consórcio, colaborador e dia; o backoffice lança a **OS SIGOS do dia** no bloco (`"12 - retaguarda".pesquisa_dia_os`)
    e cada bloco abre a folha p/ imprimir/PDF — só o trajeto percorrido/pesquisado (km pesquisado, km andado,
    velocidade e mapa da rede + trajeto; **sem vazamentos/fraudes** desde 11/11/2026, sw v364); `app_pp_diario_lista`/`app_pp_diario_os`/`app_pp_relatorio_diario`, §4.3.9) ·
    Acompanhamento da pesquisa (`pp_acomp`, §4.3.8).
  - **🔧 Gestão de VRPs:** Gestão de serviços (`vrpman_serv`) · Ficha cadastral (`vrpman_fichas`) · Cronograma
    preventivo (`vrpman_prev`) — **migradas do hub `vrpman`** (gate `ME.vrp_gestao`; ⚙️ acesso `vrpman_cfg` admin).
  - **📐 Setorização:** **Resultados de pressão e estanqueidade** (`press_res`, 2026-11-30, sw v495): pontos aferidos e pares do teste de
    estanqueidade por DMC + extração (zip com fotos, Excel, KML, GeoJSON e relatório fotográfico em PDF) para o relatório de
    setorização; RPC `app_pressao_resultados`, `docs/MODULOS.md §2.1.1`.
  - **🧱 Gestão de Pavimento:** Pavimentos a recompor (`pavprog`) — lista os registros de campo do módulo
    **Gestão de Pavimento** (`pavimento`, na Home › 🛠️ Execução) agrupados por ponto, com filtro por **consórcio** e
    **serviço de origem**, fotos e export .xlsx. Ver módulo Gestão de Pavimento abaixo.
  - **📥 Relatórios SIGOS:** **Carga SIGOS** (`sigos_carga`, 2026-11-06, sw v332; **2 campos** desde v368) — Relação de Serviços / Encerradas,
    vários arquivos por vez; a ZA vem de cada linha (Unidade / Escritório Local / Gerência — GNDSEQCT/GNDSEQBE = mobilização social
    de Contagem/Betim); Relação substitui a carteira só das unidades do arquivo, Encerradas acumula
    OS novas; arquivo no campo errado é recusado. Bucket privado `sigos-relatorios` + Edge Function `sigos-ingest` + schema
    `17 - sigos` — ver `docs/MODULOS.md §4.5` e `§21`.
    **OS Pendentes** (ex-"OS não executadas"; desde v372 na categoria 📋 Gestão Geral) (`sigos_abertas`, 2026-11-06, sw v333; **v348/v349**: gestor/agrupamento/categoria pelo código do PDF v3.6, gráficos recolhíveis em
    `"17 - sigos".codigo_servico`, pavimento e manobras com gestor pela origem, resumo por gestor antes do mapa e pop-up de
    códigos com prazo — `docs/migracao_sigos_codigos.sql`) — carteira aberta no mapa (polígono, CSV, tempo corrido,
    atividade × faixa, prazo, "já executada?", 2+ OS na matrícula, fila sem localização); ponto = cadastro > manual >
    OpenStreetMap (consultado pelo navegador, cache `geo_endereco`) — ver `docs/MODULOS.md §21.1`.
    **Vínculo das OS** (`sigos_vinculo`, 2026-11-09, sw v335) — todo campo de OS do app (pavimento, projetos, VRP, pesquisa, APR,
    almoxarifado, loggers…) conferido contra o SIGOS pela base de 10 dígitos: selo de situação em qualquer `<span data-sgx>`, aviso
    ao digitar e painel com **suspeita de erro** (chegou relatório novo e a OS não aparece); a **recomposição de pavimento é marcada
    executada sozinha** quando o SIGOS a executa — ver `docs/MODULOS.md §21.2`.
    **RDO diário** (`rdo`, 2026-11-09, sw v339; v342 = seleção múltipla de ZA + 📋 Copiar RDO; correção de OS no Vínculo;
    Vitrine com slide do RDO via `app_vitrine_rdo` — `docs/migracao_rdo_ajustes.sql`; v345 = bloco único SIGOS+app p/ VRP e tipo do serviço no título (`sigos_servico_nome`) —
    `docs/migracao_rdo_bloco_unico.sql`; v344 = detalhe SIGOS por código de serviço + OS separadas por vírgula e título curto de projeto —
    `docs/migracao_rdo_detalhe_enxuto.sql`; v343 = SIGOS por família de serviço
    `sigos_servico_grupo`, cópia formatada com detalhe e Vitrine com slides do SIGOS via `app_vitrine_sigos` —
    `docs/migracao_rdo_vitrine_sigos.sql`) — por dia × ZA, só o executado/em andamento: OS do SIGOS por serviço +
    lançamentos do AcquaHub (feed único `public.rdo_eventos`, que a Vitrine vai reaproveitar); rascunho → revisão (editar/ocultar/
    linha manual) → fechar o dia; fica **desatualizado** se o banco muda depois — ver `docs/MODULOS.md §21.4`.
  - **📋 Gestão Geral › Consolidador** (`fisc`, **substitui o card do RDO**, 2026-11-12, sw v369, `docs/migracao_fisc_consolidador.sql`) e
    **Execução Física** (`fiscv` = mesma tela, só os dias validados, só leitura; fica no 4º bloco da tela inicial **🏛️ Fiscalização**,
    com atalhos p/ Cadastro técnico e Biblioteca, sw v370; ⚙️ do bloco define Sem acesso / Acessa / **Fiscal** — função nova que vê
    só esse bloco, sw v371, `docs/migracao_fiscal_acesso.sql`) —
    tabela dia × ZA × atividade com acumulado, cada execução com fotos/mapa (feed `fisc_execucoes`: 1 execução = 1 registro na
    data do campo, OS SIGOS como atributo; vazamento localizado sem correção nunca aparece) + obras em andamento com % por dia;
    só validar (sem ocultar) por linha e depois o dia (snapshot `"12 - retaguarda".fisc_dia`; valida o admin e quem for marcado na ⚙️ do próprio Consolidador, `perfil.fisc_validar`, sw v388) e Excel; detalhe da
    atividade abre com as OS do dia separadas por vírgula; status SIGOS em destaque com as execuções agrupadas por status e
    recomposição de pavimento com o **serviço de origem** (OS + do que se trata; sw v377, `docs/migracao_fisc_pav_origem.sql`) — ver `docs/MODULOS.md §21.6`.
  - **📅 Planejamento** (2026-11-18, sw v431; 19/11 sw v438): última categoria do hub; botão **📊 BI** (tela `gi`) com os BIs de Suprimentos, Frotas e Pessoas — todo usuário do Auxiliar vê — e, separado como a Carga SIGOS, **📥 Carga dos BIs** (tela `bi_carga`, sw v439; só quem tem `*_carga_acesso`). Distribuição definitiva ainda a rever.
  - **Abertura de serviços segmentada:** a mesma tela `programacao_servicos` serve as duas frentes; `pgModo`
    (comercial/pesquisa) esconde a seção que não é do contexto, sem duplicar código.
- **Gestão de Pavimento** (2026-10-21) — registra pavimentos a recompor após serviços. **Duas telas:**
  (1) **`pavimento`** (Home › 🛠️ Execução) = formulário de campo: serviço de origem (vazamento/ramal/fiscalização/
  vrp/rede_vca/rede_hdd/dmc), OS SIGOS, **coordenada travada no GPS** (`pavOnGps`, trava ≤`PRECISAO_MAX` 15m —
  "Fique próximo ao local"), **multi-seleção de tipos de pavimento** (chips: grama/asfalto/concreto/bloquete/
  paralelepípedo/pedra portuguesa/piso especial/piso tátil/meio-fio/sarjeta) e, por tipo, **dimensão + 2 fotos
  obrigatórias** (câmera **ou galeria**). Salva **1 registro por tipo** (mesmo `grupo` uuid) via a fila offline
  (`enviarOuEnfileirar`, fotos `p_foto1`/`p_foto2`). (2) **`pavprog`** (Auxiliar de Programação) = lista agrupada por
  ponto, com cabeçalho espelhado na "abertura de serviços — ocorrências" (**tabs de status** Pendente de criação/Pendente
  de execução/Executada/Todas +
  **visão Lista/Mapa** Leaflet) e **controle de prazo** (aging de `created_at`, faixas **0–3/4–5/>5 dias**, chips clicáveis
  com contagem que filtram), filtros **consórcio + serviço de origem (dropdown multi-seleção `.msdd`)**, fotos
  (bucket público `fotos-campo`) e export .xlsx (gate `aux_acesso`). **Distinção OS criada × pendente** (como a ocorrência da pesquisa): o programador
  lança a **OS SIGOS da recomposição de cada tipo** no card (**1 campo por tipo** → `app_pav_os_itens(p_itens [{id,os}])`,
  2026-10-28) → o relógio de pendência conta até **todos** os tipos terem OS. (`os_sigos`=OS de origem, do campo, 1 por
  registro; `os_recomposicao`=OS da recomposição, **por tipo**, lançada no `pavprog`.) `app_pav_os(p_grupo,p_os)` fica só
  p/ app em cache (≤ v281): "A, B" numérico com nº de partes = nº de tipos é distribuído na ordem do card (alfabética do tipo).
  **Etapa de execução** (2026-10-28): etapas por tipo **criação → execução → executada**; o ponto fica na mais atrasada.
  Desde 2026-11-09 (sw v342) **não há mais "Marcar executado" na tela**: a execução vem só do SIGOS (`sigos_pav_auto`);
  `app_pav_executar(p_id,p_data)` segue no banco sem uso.
  **Ensaio de reaterro (2026-11-02, sw v314):** antes da OS o programador responde por tipo "Necessita ensaio de compactação
  do reaterro?" (`app_pav_reaterro_decidir`); Sim → fila da **Qualidade** (tela `pavqual`, Home › 🚧 Em desenvolvimento desde a v632, gate
  `ME.qualidade` = admin/engrenagem `qualidade_acesso`; cargo não libera desde 2026-12-11) que registra o ensaio em campo
  (GPS travado, resultado, método, GC, laudo PDF/foto, fotos — `app_pav_reaterro_ensaio`, fila offline); reprovado → "Reaterro
  refeito em [data]" (`app_pav_reaterro_refeito`) → novo ensaio; aprovado/Não → criação da OS. A pavprog virou uma **esteira**
  (Análise › Ensaio › Refazer › Criação de OS › Execução › Executada, com contagem; o ponto aparece em cada etapa onde tem tipo)
  com **relógio e prazo por etapa** (ensaio = 2 dias). Tabelas append-only `pav_reaterro_ensaio`/`pav_reaterro_evento`;
  avisos por trigger (fila → Qualidade; resultado → só quem pediu); trava no banco em `docs/migracao_pav_reaterro_trava.sql`.
  Backend: `"8 - coleta_campo".pav_recomposicao` (1 linha/tipo, geom 4326, `os_recomposicao`/`os_recomp_em`/`os_recomp_por`,
  `execucao_data`/`execucao_em`/`execucao_por`, `reaterro_*`, RLS deny-all) + RPCs definer `app_pav_registrar` (authenticated) /
  `app_pav_minhas` / `app_pav_listar` / `app_pav_os_itens` / `app_pav_executar` / `app_pav_os` / `app_pav_reaterro_decidir` /
  `app_pav_reaterro_refeito` (admin|aux_acesso) / `app_pav_qual_listar` / `app_pav_reaterro_ensaio` (Qualidade). sw v314.
- **Segurança do Trabalho + QSMS** (2026-10-28, schema `16 - qsms`) — substitui a **APR** (modelo COPASA), a **PT**
  de trabalho em altura (FOR_PG_22, do consórcio) e a **PET** de espaço confinado (COPASA) de papel. **Formulário é só
  preenchimento: sai emitido (ou impedido) — nada fica aberto.** **Campo** (`seg`, Home › 🛠️ Execução, sem gate):
  atividade = tipo de intervenção + OS (texto) + GPS travado + data/hora/usuário; endereço, bairro, município e
  consórcio **pela coordenada** (`app_seg_local`/`qsms_local`); a APR sugere fases/riscos/EPIs pelo tipo, exige foto da
  sinalização; quem preenche é o responsável (travado, só assina) e os executantes vêm da lista; PT/PET só saem de APR
  que as indique e **reaproveitam a equipe e as assinaturas da APR** (PT: só o liberador assina, executantes e
  emissor marcam se participam; PET: papéis entra/vigia, o supervisor também pode entrar — mínimo de 2 pessoas nas duas); travas ("Não" impede; gás fora do limite impede); cada atividade (APR + PT/PET) é um bloco com
  **PDF único** (capa + formulários). Offline pela fila
  (`item.anexos`, ids `seg-<ts>`), rascunho e cópia local em IndexedDB `seg_local`. **Gestão** (`qsms`, Home › 🧰
  Suporte, gate `ME.qsms` + ⚙️ `qsms_acesso`): **hub em categorias** como o Almoxarifado — **⛑️ APR e derivados**
  (`qsms_form` **Formulários APR**: por atividade; os antigos Indicadores `qsms_ind` viraram a página APR do BI em 2026-11-18, sw v428;, lista/mapa/XLSX, filtros por situação da verificação,
  tipo, responsável e PT/PET, **uma verificação por atividade** que avisa o autor) e **🦺 EPI** (`qsms_epi_painel` = painel de EPI,
  RPC `app_qsms_epi_painel`; `qsms_cesta` = a tela "Cargos e cesta de EPI" da engrenagem do Almoxarifado reaproveitada,
  editável por quem tem QSMS; `qsms_epi_col` = a tela "EPIs por colaborador" do Almoxarifado reaproveitada). RPCs `app_seg_*`/`app_qsms_*`. Detalhe em `docs/MODULOS.md §18`. **Indicadores SST** (2026-11-05): card próprio **🦺 QSMS campo** para os TSTs (`sst`/`sst_form`, dentro do hub QSMS › Formulários desde a v632 (antes Home › 🛠️ Execução), gate `ME.qsms_campo`, separado do `seg`; inspeção (com OS + responsável pela intervenção que assina), DDS (nº de participantes + foto da lista no papel) e ocorrência pela fila offline, pasta `sst/`, sw v328/v330; liberado na ⚙️ `qsms_acesso`, coluna Campo), hub `qsms` reorganizado em 2026-11-18 (sw v428) em **📊 Indicadores** (as páginas de BI foram para `bi.html`, §45) · **🦺 EPI** · **⛑️ SST** (Formulários APR, Inspeções, ASO, Treinamentos, CIPA, DDS, Ocorrências, **Checklists de reaterro e pavimento** `sst_ck` = POP-022 01/02 preenchidos no QSMS campo, com página **Reaterro e pavimento** no BI, sw v430, `docs/MODULOS.md §20.1`; `sst_painel` removido; `sst_lanc` = 3 telas Inspeções/DDS/Ocorrências com tratativa de NC/validação/ações, `sst_aso`, `sst_trein` matriz + turma, `sst_cipa`, `sst_modelo`) e views `bi_sst_*` como fonte do BI QSMS (substitui a planilha) — RPCs `app_sst_*`, ver `docs/MODULOS.md §20`.
- **Cadastro técnico** (`cadastro`, home › 🛠️ Execução desde a v632) — camadas do PostGIS no mapa (rede, ligações, unidades, **VRPs**,
  **válvulas de manobra** — nós REG/RGF/ALM/VBO via view `unidades_valvulas_manobra`, 2026-11-09,
  **limite das ZAs** — contorno tracejado via `app_limites_zas` + máscara escurecendo o fundo fora das ZAs, 2026-10-29)
  com busca + marcador "Você" (GPS, `cadOnGps`, pane próprio sempre por cima). **Isolamento de trecho** (2026-11-09, sw v340):
  botão "🚱 Isolar este trecho" no popup da rede → `app_isolamento_trecho` devolve as válvulas a fechar (grafo
  `"2 - infra_agua".isolamento_aresta`/`_valvula`; **rodar `isolamento_recalcular()` após carga de rede/nós**) — `docs/MODULOS.md §2.5`. Camadas num dropdown de seleção múltipla (sw v646) + **Exportar** (2026-12-18, sw v645): camadas marcadas × área do mapa em XLSX ou Shapefile (gerado no navegador). RPCs `app_cadastro_geojson` (bbox → GeoJSON) e `app_cadastro_buscar`. Cache em IndexedDB versionado
  por `CAD_VER` (recarregou o `limite_za`? suba `CAD_VER`).
- **Biblioteca** (`biblioteca`) — documentos de referência (bucket Storage `biblioteca`).

**Suprimentos** (`suprimentos`) — ver §8.

**Frota** (card único `frota` na home; telas internas `condutor`/`frotas` — schema `10 - Frotas`) —
o card abre um **hub estilo Suprimentos** (`frotaInit`/`frotaHome`/`frotaBlocks`) com 3 seções
gateadas: **👤 Colaborador**, **🖊️ Gestor**, **🏢 Equipe administrativa** (esta — incl. o **Relatório** —
liberada **só por admin + engrenagem** `frota_admin`; o cargo `funcao='frotas'` não é usado e saiu dos
gates, 2026-09-16). `frotaOpen(id)` é só
roteador: seta `condTarget`/`frotasTarget` e faz `irPara('condutor'|'frotas')`. Detalhe em
`docs/MODULOS.md §6.0`. QSMS/treinamento, Equipes, Ocorrência genérica e aluguel-com-histórico foram
**removidos por completo** numa rodada anterior; **nesta rodada (2026-09, 3ª) o empréstimo também
foi removido** — não é mais um mecanismo próprio, "emprestar" é só desvincular + a outra pessoa
vincular (ver abaixo). Fluxo atual: o **gestor de frota cadastra a CNH** do colaborador (tela Frotas
› Condutores, lista *todos* os colaboradores + busca/filtro + tick "isento" —
`app_frota_usuarios_completo`/`app_frota_condutor_cadastrar`/`app_frota_isentar`) → colaborador
**assina eletronicamente o termo de responsabilidade de condução** (PDF via overlay `#relatorio`,
assinatura em canvas igual EPI — `frotaTermoVer`/`app_frota_termo_assinar`) → **ativo** →
**colaborador se vincula sozinho a um veículo disponível** (tela **Veículos**, self-service —
`app_frota_meu_veiculo`/`app_frota_veiculos_disponiveis`/`app_frota_veiculo_vincular_me`/
`_desvincular_me`; Frotas mantém uma versão admin das mesmas RPCs, sem sufixo `_me`, só pra exceção).
**Um veículo só pode ter um vínculo aberto por vez, e uma pessoa só um veículo** — 2 índices únicos
parciais em `frota_veiculo_vinculo` garantem isso no banco; vincular/desvincular também faz o veículo
oscilar `status` entre `disponivel`/`em_uso` automaticamente. **Veículo, radicalmente simplificado:**
`app_frota_veiculo_salvar` (18 params, **admin-only**: `app_frota_veiculos_listar` também virou
admin-only nesta rodada) cadastra só identificação/combustível/motorização + **`tipo`** (lista
fechada de 9 categorias reais de obra) + **`centro_custo`** (`select` de 16 pares código-Nível-4/
descrição-Nível-3, `CENTROS_CUSTO_FROTA` — subconjunto curado pelo usuário 2026-09-15) + `consorcio`
(obrigatório; dropdown mostra os **nomes** dos consórcios — "Águas Integradas"=ZA1004,
"Eficiência Hídrica"=ZA0200 — valor gravado continua o código ZA) + `contrato_numero` (vincula a um contrato de locação
já existente — sem aluguel próprio). Tela de Frotas ganhou filtro (tipo/condutor) no topo da lista e
um "Ver detalhes" por veículo que abre Editar/Vínculo(admin)/Histórico/Relatório/Devolver numa página
só, em vez de 5 botões no card. **Colaborador**, no seu módulo: CNH (só dados de CNH, não lista mais
veículo nenhum), **Veículos** (self-service acima), **checklist diário** (layout em cartão; os lembretes
diários automáticos das 7h30 e 16h50 foram **removidos** em 2026-10-28 — `docs/migracao_remove_lembretes_frota.sql`;
lembrete de checklist hoje só pelo módulo Avisos, enquanto houver aviso vigente), **Manutenção** e **Lavagem** — cada uma é uma tela de
**histórico + ação**, não só
um formulário avulso (**renomeadas na 5ª rodada**, eram "Registrar problema (manutenção)"/"Solicitar
lavagem", iam direto pro formulário sem mostrar nada do que já existia). Estes 3 últimos ficam
**desabilitados no hub** enquanto o colaborador não tiver veículo vinculado. **Abastecimento removido
por completo (2026-10-14):** o controle de combustível (veículo + equipamento) e todos os relatórios
de abastecimento saíram do módulo — tabelas `frota_checklist_abastecimento`/`frota_equipamento_abastecimento`
e as 5 RPCs `app_frota_%abastec%` foram dropadas (backup em `"_bkp_frota_abastec_20261013"`); `custo_total`
de `app_frota_custos_por_veiculo`/`app_frota_veiculo_relatorio` não soma mais combustível. Checklist agora começa
com os itens **desmarcados por padrão** (5ª rodada — antes vinham todos pré-marcados, então "tudo OK"
era o estado inicial mesmo sem checar nada). **Lavagem** tem ciclo próprio: colaborador solicita
(bloqueado se já houver uma pendente) → Frotas agenda (data/horário/local, notifica) → colaborador
confirma execução (`frota_lavagem`, status `solicitada→agendada→realizada`) — toda a lista fica na
tela de Lavagem, não mais embutida em "Minha CNH" (removida de lá na 5ª rodada). **Manutenção**
também: colaborador solicita (sem valor) → gestor aprova/reprova → Frotas agenda **só a data** (sem
custo — 5ª rodada, custo saiu do agendamento) → **o próprio colaborador dá baixa** (novo — antes não
existia jeito nenhum de concluir fora do papel frotas/admin) quando busca o veículo no mecânico,
informando aí o **custo final** (`app_frota_manutencao_concluir`, permissão ampliada pra aceitar
quem reportou, além de frotas/admin; Frotas mantém um atalho de reforço em Relatório › Manutenções).
Agendar/concluir também fazem `frota_veiculo.status` oscilar por `manutencao` (rótulo que já
existia, mas nenhuma RPC escrevia até agora) e voltar a `em_uso`/`disponivel` ao concluir. **Histórico**
(por veículo ou por colaborador, com filtro de período) junta vínculos/checklists/manutenções (+
empréstimos históricos, se houver) numa timeline só — é a tela de investigação de sinistro; é um item
**dentro de** Relatório (abaixo). **Relatório** ("Painel e custos" antigo, na categoria **Gestor**)
tem 3 submódulos com filtro de veículo/colaborador/data (lavagens/manutenções/
histórico) + custos por veículo sem filtro (soma manutenção **só `status='concluido'`** agora, não
mais `agendado` também — nunca tinha valor real nesse estágio). Aprovação/notificação **reaproveita**
o mecanismo de Suprimentos (não é hierarquia própria) — ver docs/MODULOS.md §6 (detalhe completo) e
§0.9/§6.4 (o mecanismo em si). **Todo campo "e-mail do colaborador" virou dropdown de nome**
(Vincular admin, Histórico, Relatório) e **as mensagens de notificação/erro do módulo tiveram a
acentuação corrigida**. **Navegação (5ª rodada):** cada subtela mostra só **um** botão de voltar — a
barra fixa do topo (`#condBar`/`#frotasBar`) some fora da tela-raiz de cada módulo, já que toda
subtela sempre teve seu próprio "‹ Voltar" contextual (os dois apareciam juntos antes). A tela
**Veículos** perdeu 3 seções-atalho (Condutores/Lavagens a agendar/Manutenções a agendar) que
duplicavam botões já existentes no hub. **Cuidado de bastidor (5ª rodada):** `CREATE OR REPLACE
FUNCTION` que só acrescenta parâmetro cria um **overload novo**, não substitui o original — a regra
(§0.6) já dizia pra usar `drop function`+`create` nesse caso, mas foi esquecida 2x; achados e
limpos overloads órfãos em 4 RPCs (detalhe em docs/MODULOS.md §6 "Cuidados"). **Revisão de UI/QA
(6ª rodada, 2026-09):** rótulos amigáveis centralizados (`labelOf`/`statusBadge`, corrige Histórico e
Relatório de Manutenções que mostravam valor cru do banco) · `.relBadge` dos relatórios em PDF
ganhou `color` padrão (estava branco-em-branco no Relatório do Veículo, VRP e termo assinado) ·
`prompt()`/`confirm()` nativos viraram tela própria em Reprovar manutenção, Devolver à locadora e
"Marcar como concluída" do admin (não dava pra automatizar em teste de navegador) · checklist e
abastecimento agora recusam com o veículo em `manutencao` (RPC + botão desabilitado no hub) · novo
`qa/smoke_test_frota.sql` (6 blocos com rollback garantido, cobre overloads/grants/vínculo/
manutenção/lavagem/o gate novo) — roda contra produção porque criar branch de teste no Supabase
exige uma confirmação de custo (`confirm_cost`) fora do alcance das ferramentas desta sessão.
**Correção de navegação (7ª rodada, 2026-09):** esconder a barra fixa na 5ª rodada expôs 9 botões
"‹ Voltar" hardcoded pra `condSub`/`frotasSub='home'` em subtelas abertas **direto do hub**
(Checklist, Veículos, Abastecimento, Manutenção, Lavagem, Condutores, Lavagens/Manutenções a
agendar) — corrigidos pra `irPara('frota')`. "Registrar problema" (2 pontos de entrada: Checklist e
Manutenção) ganhou variável de contexto `condOcorrenciaBackTo`, mesmo padrão de `frHistBackTo`.
Detalhe em `docs/MODULOS.md §6` "Cuidados". **Regra pra telas novas:** "‹ Voltar" de subtela aberta
direto do hub deve ser `irPara('frota')`, nunca `='home'`. **Fluxos de 2026-10-16 (e-mail Amanda):** multas/ocorrências/avarias (`frota_registro`, cadastro só da equipe de frotas, aviso só ao colaborador + gestor), manutenção preventiva agendada direto pela Frotas e aviso de ocorrência de checklist pra equipe de frotas — avisos pra "equipe de frotas" usam `frota_responsaveis()` (inclui a engrenagem `frota_admin`), ver docs/MODULOS.md §6.6.

**RH** (`rh`, home › 🧰 Suporte desde a sw v402; desde a v665 inclui a **Estrutura Organizacional** (`estrutura`, só admin/`dev_acesso`, §25); ⚙️ do hub (admin) libera por pessoa o módulo e cada tela — `perfil.rh_telas` + `rh_acesso` (Carga RH), `rh_tela()`/`rhTela()`) — hub com **Meus colaboradores** (abaixo),
**Carga RH** (`rh_carga`: "Relatório de Ponto do Funcionário" do Kairos em Excel (.xls = HTML; emissão = data do arquivo) ou PDF lido no navegador; recarga do mesmo período desconsidera o que já está no banco, como as Encerradas do SIGOS → base única
funcionário × dia no schema `18 - rh`; gate `ME.rh_acesso` = admin ou ⚙️ do hub `rh_acesso`), **Validação gestor** (`rh_val`: tabela compacta só com os dias estranhos do
ponto, filtro por gestor → gestor ajusta marcações / confirma falta / justifica / ok → RH valida depois de corrigir no Kairos ou devolve; chip **📅 Todo o período** mostra todos os dias, com ou sem inconsistência, sw v410; ajuste pede só entrada e saída e o almoço do horário previsto entra sozinho (sw v413) e, validado, a linha mostra as batidas ajustadas e H.trab/HE/Falta/Atraso recalculados — `"18 - rh".calc_marcacoes`, sw v411 — que valem também na Análise enquanto o Kairos não refletir o ajuste (refletiu, vale o Kairos), e a Análise mostra o pipeline a tratar → aguardando RH → validada → corrigida no Kairos, sw v412, num funil de barras, sw v414; "Desligado da empresa" num dia preenche sozinho os dias seguintes com inconsistência, `rh_deslig_sync`, sw v412; botão **⭳ Exportar** abre um popup e baixa a revisão em Excel (1 aba, 1 linha por dia) com período e categorias em seleção múltipla, sw v529/v530; ajuste com saída no dia seguinte (08:00 → 02:00, "(+1)") e botão Ajustar em dia sem inconsistência para incluir batidas de folga trabalhada sem ponto, com intervalo opcional, sw v572 — `docs/migracao_rh_val_virada_fds.sql`) e **Análise do
ponto** (`rh_analise`, estilo BI, sw v400; desde a sw v434 em 2 abas — ⏱️ Horas (consolidado) e 🛠️ Tratamento das inconsistências; sw v435: gráficos no tempo no padrão do BI QSMS (Mês/Dia + drill-down) e Pareto de HE/faltas no lugar de Por consórcio; sw v441: aba Horas calculada no navegador sobre `app_rh_ponto_dias` com filtros cruzados (clicar em qualquer barra/cartão/linha filtra a página), HE 60%/100%/noturna pela regra do Kairos, DSR (houve/respeitado) e conformidade com a CLT dia a dia + achados da configuração do ponto: filtro de área (`perfil.area`) e de colaborador (sw v410; todas as áreas para quem tem a tela), % de inconsistências não tratadas, conformidade, absenteísmo, % HE, pontualidade, por área/gestor/tipo/dia, ranking). Ver docs/MODULOS.md §22.

**Meus colaboradores** (`meus_colab`, dentro do hub RH, só aprovador/admin) — substitui a antiga Gestão de
Pessoas (removida em 2026-10). Aprovador vê os colaboradores **ativos** que o têm como Aprovador 1/2 (admin vê todos):
quantitativos por área/consórcio/projeto/cargo/modalidade + ficha com e-mail etc. RPC `app_meus_colaboradores`;
aviso "novo colaborador" por trigger em `public.perfil` quando o aprovador é vinculado. Ver docs/MODULOS.md §12.
Acesso de RH é concedido pela engrenagem ⚙️ do próprio hub (admin-only), igual Frotas. RH configura
os valores de referência dos benefícios (`"14 - pessoas".beneficio_premissa`, tela "Premissas de
benefícios") e marca sim/não por candidato (substituiu o texto livre `beneficios`) — a RPC soma o
custo estimado só pra visão interna do RH, a carta em si mantém texto fixo por benefício, sem
imprimir valores. Painel de headcount/orçamento por área fica para uma Fase 2. Detalhe em
`docs/MODULOS.md §12`.

**Avisos/Notificações** (`notificacoes`) — inbox + badge + web push (§7).

**Orçamento por organograma** (`public/orcamento.html` — **página separada**, 2026-11-23, sw v442) — quadro livre do kit de organograma (caixas, ligar, organizar/alinhar, texto, caneta, PNG) onde cada caixa é uma pessoa = linha de Mão de Obra; ficha com perguntas (cargo da base ou novo, modalidade, ZAs, apropriação, período, veículos/despesas), equipes com itens, resumo por ZA/pessoa/item/mês e export .xlsx formatado com fórmulas (Resumo/Por mês/Mão de Obra/Locação/Despesas/Premissas/Cargos). Revisão v443: PJ/Estágio com uniforme/EPI (`recebe_epi`), custo aberto + passo Resumo na ficha, período no card, duplicar (Ctrl+D, Ctrl+C/V), quebrar vínculo clicando na linha e passo "Equipe" na ficha (item da equipe bloqueado na pessoa, aviso de custo em dobro). Contrato por ZA (`orc_za.inicio`: 1004/0200 jul/26, 1500/1600 jan/27, 60 meses) e fase Execução (18)/Manutenção (42) na pessoa e na equipe; rateio por ZA ativa no mês. v445: ⚙️ Parâmetros (premissas, contrato das ZAs, cargos que propagam às pessoas, itens/componentes/composição dos kits), mensal/pontual por item ligado, centro de custo da equipe (1º nível) + sub-CC por item, kits só de equipe. v446: pessoa que participa de equipe não tem o passo "Veículos e despesas" (tudo vem da equipe). v447: equipe com membros por lista suspensa (filtro por apropriação) + tabela início/fim; período e CC 1º nível vêm dos membros (datas/CC diferentes bloqueiam salvar). v448: 🔐 acesso por organograma (lista vazia = todos do módulo), Ctrl+C/V entre organogramas (sem equipes) e Ctrl+Z/↶ Desfazer (30 passos). v449: ⚙️ Parâmetros › Cargos e salários com "+ Novo cargo" (nome, salário, regime, adicional, HE, setor). 🔐: com lista preenchida só o dono do módulo (`orc_dono`) e o criador entram sempre; outros admins só se marcados. v450: acesso próprio do módulo (👥 Acesso, só o dono; `orc_usuario` + `ME.orc_acesso`) — saiu do `dev_acesso`. Equipe sem ZA própria: ZA vem dos membros (ZAs diferentes bloqueiam salvar). v451: Excel formatado e com fórmulas (ExcelJS; abas Premissas/Cargos com nomes `pr_<chave>`, meses = custo × rateio, Resumo por SOMASES); v452: coluna Equipe na Mão de Obra e nos itens; celular + pacote de dados = 1 item no catálogo; nome de equipe único em todos os organogramas (tela + índice no banco). v453: código fixo do card `P-001` (`orc_pessoa.codigo`, único em todos os organogramas) no card, ficha e Excel. v454: nome de equipe único **por organograma** (não mais global) e Ctrl+V em outro organograma leva as equipes (nome repetido → (2), (3)). v491: **cards de área** só visuais (`orc_quadro.desenho.areas`) entre o superior e o grupo, sem mexer em `parent_id`, custo, Resumo ou Excel. Card `#cardOrcamento` em **🚧 Em desenvolvimento**, gate próprio `ME.orc_acesso` (👥 Acesso do dono, desde v450) no `homeGate()` e na RPC. v506: custo CLT mês a mês — HE em % do salário com teto, encargos sobre 13º e férias, acordo coletivo e multa FGTS + aviso no último mês (§24.16). Cálculo no front com as premissas do banco — **nenhum valor do orçamento no código (repo público)**. Ver `docs/MODULOS.md §24`.

**BI** (`public/bi.html` — **página separada**, 2026-12-28, sw v682) — reconstrução do módulo BI no formato do Perdas NRW: menu lateral com subtelas, filtros cruzados, histórico com eixo de tempo alterável, MoM/YoY, botão "Sobre os dados" e ⚙️ de acesso por subtela (só admin; travado também no banco por `bi_pode`). Piloto: Gestão Financeira; Gestão da Produção desde a v683 (`docs/MODULOS.md §42`); Gestão de Pessoas com a Análise do ponto desde a v684 (`§43`); Estoque e Almoxarifado desde a v685 (`§44`); Gestão QSMS desde a v686 (`§45`); Gestão de Frotas desde a v687 (`§46`); Gestão de Suprimentos desde a v688 (`§47`). As telas antigas saíram do `index.html` na v689 (`§48`); no hub `gi` ficam só BI, Carga dos BIs e Cadastros. v690: "Agrupar por" com subtotais nas tabelas dos 7 BIs e, na Financeira, conta nível 3 › nível 4 com barras na tabela, histórico só por mês/ano, sem categoria nem responsável (`§49`). v691: barras dentro da tabela também nos outros 6 BIs (`§50`). v692: a barra é sempre a última coluna, presa à direita no computador. Ver `docs/MODULOS.md §41`.
**Aporte** (`fin.aporte`, 2026-12-28, sw v694; restrita): aporte mensal dos consórcios dentro do BI Gestão Financeira, com exportação em Excel com fórmulas. `apCalc` (tela) e `apXlsx` (Excel) repetem a mesma regra. Detalhe em `docs/MODULOS.md §51`.

**Perdas / NRW** (`public/perdas.html` — **página separada**, não é tela `<main>`) — cockpit de
acompanhamento de perdas por DMC. Card `#cardPerdas` na categoria **🚧 Em desenvolvimento**, gated em
`homeGate()` por **`ME.dev_acesso`** (controle de acesso por engrenagem — ver abaixo); opaco (`.mod soon`) + 🔒
para quem não tem. A página tem guarda própria pela sessão Supabase.
Dados ainda em snapshot estático (futuro: RPCs `app_nrw_*`). Detalhe em `docs/MODULOS.md §11`.
**Menu (2026-10-22):** `hdpri`/`mm`/`macro` voltaram ao `#nav` do cockpit (Dados & diagnóstico / Execução — comercial); saíram Painel, Componentes IWA, OS/reparos, Parque, Recuperação, Grandes consumidores e Performance contratual (ver `docs/MODULOS.md §11`). **2026-12-08 (sw v569):** `hdpri`/`fraudepri`/`situacao` saíram do `#nav` — só pelo Auxiliar de Programação (sempre em `aux-solo`); "Voltar" virou `‹ AcquaHub` sem ícone.
**Balanço hídrico (2026-10-22, `s-nrw_balanco`, real):** checklist dinâmico de dados do balanço IWA (ZA inteira) — quadro IWA clicável com rastreio da origem de cada componente; itens em `"11 - perdas_nrw".bh_checklist_item` verificados ao vivo por `app_nrw_checklist()`; ajuste manual (admin, nota obrigatória, histórico em `bh_checklist_log`) via `app_nrw_checklist_salvar`.
**Histórico fechado por ZA (2026-10-29, `s-historico`, real):** série dez/2023 → hoje de macro/micro/VP/IP/IRVP — fechamento COPASA até fev/2025 em `"11 - perdas_nrw".historico_za` + meses do sistema, via `app_nrw_historico(p_consorcio)` (chama `app_nrw_resultado`); gráfico com variáveis liga/desliga, linha × coluna e visão sazonal jan–dez por ano (volumes e % em 2 gráficos com o mesmo eixo x). Botão **"📈 Adicionar previsão"** (2026-11-03, sw v327): previsão inercial de **12 meses** de VD/VC/VP/IP/IRVP calculada no navegador a partir da própria série (nível dos últimos 12 meses + sazonalidade, faixa de 80% por backtest), refeita sozinha a cada mês fechado, nas duas visões (na Sazonal = 1 linha a mais jan–dez) — sem tabela/RPC nova.
**Reorg 2026-10:** **Priorização de troca de HD** (`s-hdpri`), **Fiscalização de irregularidades** (`s-fraudepri`,
2026-10-20) e **Análise do micromedido** (`s-mm`; desde 2026-10-26 com bloco **Indicadores de micromedição** da linha de base — sem Abertura por DMC/Análise por matrícula) são acessadas pelo **Auxiliar de Programação** via
deep-link `perdas.html?s=hdpri` / `?s=fraudepri` / `?s=mm` (sem item de menu no cockpit; estão em `AUX_TOOLS`).
O gate da página libera essas ferramentas para **aprovador/admin/`aux_acesso` mesmo sem `dev_acesso`**; nesse caso
entra em **`body.aux-solo`** (esconde o `#nav`, mostrando só a ferramenta + "Voltar ao AcquaHub"). As telas e RPCs
(`app_nrw_hd_*`/`app_nrw_mm_*`/`app_nrw_fraude_*`) continuam no `perdas.html` — só mudou a porta de entrada.
A **Fiscalização** (`fr*`) reaproveita `mm_matricula_stats` (sem motor novo); RPCs `app_nrw_fraude_resumo/ranking/mapa/detalhe`
com gate `admin|dev_acesso|aux_acesso`; lentes grandes-consumidores / **consumo com ligação irregular** (`meses_irregular`) /
**leitura estimada** (`meses_estimada`=`qt_vol_est>0`, coluna nova, rebuild do mm patcheado) / abaixo-da-vizinhança; mapa com
polígono + export .xlsx p/ SIGOS. **Fora de escopo:** priorização por DMC e estimativa de recuperação de volume.
⚠️ **`cd_situaca` (R/I/F/P) = situação da LIGAÇÃO** (Real/Inativo/Factível/Potencial), não da leitura — não confundir.
**HD — recomendação e "troca efetiva" (2026-10-20d, só DB):** dimensionamento por `ref_dim = greatest(mediana, least(p90, média_4m))` (robusto a pico isolado); coluna `hd_priorizacao.media_4m`. **`cal_recomendado` só muda de calibre quando `adequacao` é sub/superdimensionado** (consumo > 1,5× máx da faixa, ou < mín) — migração de faixa que ainda cabe no calibre atual **mantém o calibre**. Flag `troca_efetiva` = `(cal_recomendado≠cap) OU (idade≥idade_alta)` esconde do radar as trocas de mesmo calibre em medidor novo (eram 64%). `app_nrw_hd_resumo/_mapa/_ranking` filtram `troca_efetiva` por padrão (`p_incluir_sem_troca` nos três = select **"Todo o parque de HDs"** no cabeçalho, 2026-10-29). **Filtro por idade (2026-10-29, sw v300):** painel histograma **Idade do medidor** (seleção múltipla por coluna **ou** intervalo de/até) → `p_idades int[]` (30 = 30+, -1 = sem idade) / `p_idade_min`/`p_idade_max` nas 3 RPCs; `_resumo` devolve `por_idade` + `idade_media`. `app_nrw_hd_rebuild` e `_rebuild_chunk` patcheados. **Situação da ligação (2026-10-22):** `situacao_lig` (filtro ativa/inativa + remanejamento) passou a vir de **`"0 - vitrine_gis".vw_gis_micromedicao_atual.situacao_ligacao`** (último mês da micromedição; `"3 - comercial".ligacoes` só fallback) — o cadastro divergia em 22% (28,6k matrículas). Mesmo ancoramento na view na Fiscalização (`app_nrw_fraude_ranking/_detalhe`, lá sem impacto: já usava o último mês via `mm_matricula_stats.situacao_atual`).

**HD × SIGOS (2026-11-09, banco — migração `hd_sigos`, `docs/migracao_hd_sigos.sql`):** helper interno `hd_sigos_situacao()` (plpgsql — não inlinar; sem grant) dá por matrícula a situação da OS de troca de HD (códigos da `hd_calibre` sem espaço ou `SUBST.HIDROMETRO%`): `trocado` (EXECUTADA/`(E)`/motivo S89) › status da carteira NP/PR/RE/PE/AV/BL/N/OUT › `nao_exec` › `sem`; `oculto` = trocado depois de `hd_cadastro.importado_em`. `app_nrw_hd_resumo/_mapa/_ranking` ganharam `p_sigos text[]`, `p_sigos_col`, `p_mostrar_trocados` (default false → **trocados somem da lista por padrão**); `_resumo` + `por_sigos`/`n_trocados_ocultos`/`sigos_por_categoria`/`por_sigos_col`; `_detalhe` + `sigos.hist`; novo `app_nrw_hd_sigos_diverg` (fora_cadastro/sem_troca_recomendada/calibre_diferente). Detalhe em MODULOS §11 (Priorização de HD › Vínculo SIGOS). **Tela (sw v341):** painel *Situação no SIGOS* (barras multi-seleção, Mostrar já trocados, colaborador, P1–P5, ⚠️ Divergências c/ export), cor do mapa por situação, coluna SIGOS na lista, bloco de OS no detalhe e +13 colunas no export. **Acesso (2026-11-09, migração `hd_acesso_aux`):** RPCs de leitura do HD liberadas p/ **admin | dev_acesso | aux_acesso** (programador entra pelo Auxiliar); salvar premissas/rebuild seguem admin|dev.

**Piloto · Rastreamento das equipes** (hub `piloto` → `piloto_mon` Monitoramento + `piloto_prog` Serviços programados (SIGOS por família do código + pesquisa/VRP/projetos do AcquaHub, toda a programação, num mapa com as pessoas por cima, sem ligar serviço a pessoa; rastreio fixo 07:00–20:00 de hoje e trajeto ao clicar na pessoa; painel: consórcio/busca · Serviços (situação, categoria) · Pessoas (gestor, área); RPC `app_rastreio_servicos`, sw v623–v627) + `piloto_ger` Gerenciar + `piloto_hist` Histórico; home › 🚧 Em desenvolvimento, gate `dev_acesso`, 2026-12-03, sw v539–v631) — mapa com a posição de cada pessoa (filtro de horário do trajeto de hoje desde a v572; desde a v579 no layout da Mobilização social: filtros, situação e pessoas com seleção à esquerda, mapa grande, nome e área ao passar o mouse; desde a v581 trajeto de várias pessoas ao mesmo tempo, cada uma com uma cor) com celular corporativo vinculado (app próprio **AcquaHub Suporte** — nome até a 1.3: "AcquaHub Rastreio" —, desde a v554; desde a v562 o `rastreio-ingest` recusa qualquer outra origem — `android/rastreio/`, instalado pelo cabo com `scripts/rastreio/instalar_app.sh` ou pelo **kit para Windows** de `scripts/rastreio/montar_kit.sh` (qualquer pessoa instala, sem o Claude; baixado no próprio Gerenciar › "Como instalar o app num celular novo", `public/rastreio/`, sw v568), volta sozinho e sem notificação depois de reiniciar, religa pelo Vigia (15 min) desde a 1.5 (sw v575), sem ícone nem toque do usuário, fila offline; desde a v555/app 1.2 manda também o **retrato do celular** — localização, dados móveis, modo avião, permissões, bateria… — e os **eventos** do que mudou — → Edge Function `rastreio-ingest` → schema `22 - rastreio`); o Gerenciar (redesenhado na v562) mostra os **aparelhos novos** em destaque para vincular, segmentos Todos/Precisam de atenção/Sem sinal e uma tabela enxuta (pessoa, situação com o alerta mais grave, aparelho, pulso); o detalhe — alertas do celular, **tempo entre pulsos por aparelho** (de 2 s a 60 min; 2 s exige o app 1.6, que envia em lotes a cada 10 s — sw v630), trocar/desvincular — abre numa gaveta lateral; o **Histórico** (`piloto_hist`) mostra tudo o que aconteceu num celular por período e faixa de horário (sw v570; eventos em `"22 - rastreio".evento`, guardados sem prazo); o aparelho é vinculado a um `perfil` (área = `perfil.area`, apropriação = `perfil.codigo_area`); gestor = Aprovador 1/2 do perfil; filtros por gestor/apropriação/área/ZA/situação; aviso de **sem sinal** >15 min; posições guardadas por **48 h** (job diário `rastreio_retencao_48h`); ver docs/MODULOS.md §34. **Vitrine (TV)** (`vitrine`, home › Administração desde a v632 (antes 🚧 Em desenvolvimento) — gate `dev_acesso` pela engrenagem da categoria, no card e na RPC; apresentação em loop do que foi executado em campo — OS do SIGOS + lançamentos do app **juntos, por família de serviço, sem separar a origem** — + indicadores, ao vivo via `app_vitrine_feed` (2026-11-10, sw v346; só acumulados + 1 slide de fotos dos últimos serviços desde v347); ver docs/MODULOS.md §17). **Avisos** (`avisos`, **admin-only**, home › 🚧 Em desenvolvimento (card só p/ admin, sem `dev_acesso`) — avisos genéricos: pop-up + lembretes push para um público montado por consórcio/função/cargo/pessoas/condição, modo de exibição (sempre/1x por dia/1x só/"Li e entendi") com registro de quem viu, botão p/ qualquer tela ou link externo; job único `aviso-lembretes` a cada 15 min; ver docs/MODULOS.md §19). **Telemetria (CCO)** (`telemetria`, **admin-only**, home › 🚧 Em desenvolvimento — schema `15 - telemetria`) — importa os
CSVs exportados do sistema CCO da COPASA (vazão/volume macro, nível reservatório, bombas/pressão booster),
identifica a unidade pelo nome do arquivo, grava em **formato longo** (`tele_leitura`) e cruza com o cadastro
(`tele_unidade.cadastro_tabela`). Upload por dropzone → prévia → **Processar** (lotes via `app_tele_ingest`,
pela sessão do usuário, **sem service key**; idempotente + incremental) + painel **Cobertura × cadastro**
(`app_tele_cobertura`). Backfill histórico também pelo script `scripts/telemetria/ingest_telemetria.py`.
Detalhe em `docs/MODULOS.md §16`.

**Gestão de VRPs** (`vrpman` hub; funções `vm*`, schema `8 - coleta_campo`) — gestão de serviços de manutenção nas VRPs,
**separado do módulo `vrp`** (que é só levantamento/visita primária). Card 🔧 **"VRPs"** (ex-"VRPs – Campo", renomeado na v632) na seção **🛠️ Execução**
(promovido de "Em desenvolvimento" em 2026-10-01; **sem gate `dev_acesso`** — entra por `data-go="vrpman"`); o card antigo "VRPs" da seção Execução foi removido (o módulo `vrp` vive em Campo como "Visita primária"). **Reorg 2026-10:** o hub `vrpman` ficou **só com 🏗️ Campo**; a **🧰 Gestão (Gestão de serviços/Ficha cadastral/Cronograma preventivo) migrou para o Auxiliar de Programação › Gestão de VRPs** (back → `auxiliar_programacao`; **acesso governado pelo acesso geral do Auxiliar `aux_acesso`** — a engrenagem exclusiva `vrpman_cfg` saiu da navegação; `vrp_pode_gestao()`/`ME.vrp_gestao` passaram a incluir `aux_acesso`). Visita primária (`vrp`): back agora → `vrpman`. **Campo:** "Minhas OS / Executar" (`app_vrp_os_minhas`) + Nova OS
corretiva → wizard de 5 telas sobre cabeçalho autofill, fotos (`vmUpload`→`fotos-campo/vrp-os/`), GPS, conclusão
`app_vrp_os_concluir`; o card **Visita primária** saiu do hub na v632→v633 (hub = **Meus serviços** + **Ficha cadastral**, sem textos; tela `vrp` sem entrada). Ficha+histórico (`app_vrp_ficha`,
`#vmFicha`) e relatório PDF (`vmReport`). **Gestão = 3 cards diretos no hub** (`vmHub`, sem tela intermediária; ⚙️ acesso na seção Gestão): **Gestão de serviços**
(`vrpman_serv`: OS + Pendências; filtro por **colaborador**, mostra "programado para" + **Desprogramar**
`app_vrp_os_desprogramar`), **Ficha cadastral** (`vrpman_fichas`: lista/mapa de **todas** as VRPs via
`app_vrp_ficha_listar` → ficha por VRP com histórico que **mescla OS novas + visitas primárias antigas**, cada uma em
popup), **Cronograma preventivo** (`vrpman_prev`: farol + resumo). OS SIGOS editável, **✏️ lápis na ficha da OS executada** p/ a gestão corrigir o lançado (`app_vrp_os_editar`, motivo obrigatório + histórico `vrp_os_edicao`; não muda status/pendências/fotos — 2026-11-13, sw v376), pendência → gerar corretiva,
⚙️ acesso `vrp_gestao_acesso` (`app_vrp_acesso_*`). OS interna `VRP-OS-AAAA-NNNN`. **VRP identificada pelo `cd_no_agua` em todo o app** (nó COPASA; `num_vrp` vira nome secundário — helpers `vmVrpId`/`vmVrpSub`, Visita primária `vrpIdLabel`, Cadastro `cadVrpTit`; Consolidador/RDO/Vitrine no banco; 2026-11-25, sw v457). Tabelas
`vrp_os`/`vrp_pendencia`/`vrp_prev_config`/`vrp_prev_vrp` (schema 8, app-only) + RPCs `app_vrp_*` (definer; gestão por
`vrp_pode_gestao`). **Status início→fim** (2026-10-02): `programada`→`concluida`/`concluida_pendencia`/`improdutiva` (sem `em_execucao`/`retorno`; "não liberada"/"vazou" geram pendência→`concluida_pendencia`). **Pendência = OS corretiva derivada**, com vínculo pai↔corretiva exposto em `app_vrp_pendencias_listar`/`_os_ver` (coluna "Vínculo", link "abrir corretiva"). **Programar** só VRP sem serviço aberto (`app_vrp_os_programaveis` + bloqueio em `app_vrp_os_programar`) e **com OS SIGOS obrigatória** (programar e gerar OS da pendência, 2026-11-11, sw v361; chips "Situação no SIGOS" na lista de OS, incl. concluída no app × não executada no SIGOS); OS na Gestão são chips com contagem (sem cards). **Pressão de projeto** = `vrps.pres_max` (montante) / `pres_saida` (jusante = 🎯 setpoint que a equipe deixa na VRP), mostrada no cabeçalho da OS, no topo da ficha e no popup do Cadastro técnico; Betim carregada da planilha do projeto em 2026-10-29. **Ponto crítico** de cada VRP em `"2 - infra_agua".vrp_ponto_critico` (101 de Betim, 2026-11-18): mapa VRP × ponto crítico na ficha e etapa **Calibração** em toda OS (jusante + ponto crítico + foto do manômetro; sw v418). Detalhe em `docs/MODULOS.md §15`.

**Projetos · Intervenções** (`projetos` hub → `projeto_campo`/`projeto_det`/`projeto_sup`/`projeto_cfg`/
`projeto_acesso`/`projeto_resumo`/`projeto_rel`) — acompanhamento diário de obra (macromedidores, VRPs, redes
VCA/HDD). **Pipeline Engenharia → Qualidade → Obras (2026-11-02; banco `docs/migracao_proj_pipeline.sql`, front sw
v317):** 5 fases (Projeto → Aprovação → Pré-obra → Execução → Encerramento) com etapas por tipo em `etapa_modelo`
(5 tipos: Rede HDD/VCA, Instalação de VRP/macromedidor/registro), aprovação da Qualidade com comentário e aviso, prazos
por etapa, legado sem portões. **Pré-obra (2026-11-11, sw v367, `docs/migracao_proj_preobra_nao_aplica.sql`):** só a
**OS SIGOS** trava a Execução; os demais itens têm **"Não se aplica"** (Obras, status `nao_aplica`); prefeitura e Transcon
viraram uma etapa só (`alvara`) com nome pela região — **Liberação TransCon** (ZA1004) / **Liberação Transbetim** (ZA0200).
**Controlador de VRP (2026-12-18, sw v650, `docs/migracao_proj_ctrl_vrp.sql`):** tipo novo sempre ligado a uma VRP existente (cadastro pelo `cd_no_agua` ou intervenção de VRP fora do cadastro), 1 por VRP; nasce só pela tela `projeto_ctrl` (card "Novo controlador de VRP" em Gestão Interna › Serviços técnicos › Gestão de VRPs, para quem tem a Gestão de VRPs ou a Engenharia: mapa + Vincular → Configuração/detalhe; liberar segue com a Engenharia), sem fase 1 nem Qualidade; Pré-obra com Protocolo CEMIG obrigatório, Execução em %, Encerramento só com o Databook.
**Vincular já libera (2026-12-18, sw v655, `docs/migracao_proj_ctrl_vincular_liberado.sql`):** a obra do controlador nasce configurada e liberada (árvore padrão) e a tela abre direto o detalhe da intervenção.
**Controlador como equipamento (2026-12-18, sw v652, `docs/migracao_proj_ctrl_vrp_equip.sql`):** a obra (`ICTRL-<VRP>`) é a instalação; o controlador (`CTRL-0001…`, nº de série, chip, componentes) nasce na etapa "Cadastro do controlador" do Encerramento, depois do comissionamento a 100%, com o vínculo ativo à VRP (`vrp_controlador`/`_componente`/`_vinculo` no schema 8) — base do OPEX (manutenção na Gestão de VRPs, ainda não feito).
**OS de VRP com escopo (2026-12-18, sw v654, `docs/migracao_vrp_os_escopo.sql`):** na Gestão de VRPs o gestor escolhe ao programar o que atender — VRP + controlador / Só VRP / Só controlador (só aparece com controlador em operação); `vrp_os.escopo` + `controlador_id`; ficha da VRP com a seção Controlador. Telas de campo do controlador e substituição do painel ainda não feitas.
**Perguntas do controlador na OS (2026-12-19, sw v656, `docs/migracao_vrp_os_ctrl_campo.sql`):** as etapas da OS seguem o escopo (VRP + controlador ganha Painel e Componentes; Só controlador = Chegada › Painel › Componentes › Finalizar); a troca de componente informada na OS é aplicada no controlador ao concluir (`origem='opex'`, `instalado_os`/`removido_os`) e as pendências saem uma por parte (`vrp_pendencia.parte`). 
**Substituição do controlador + preventiva de ciclo único (2026-12-19, sw v657, `docs/migracao_vrp_ctrl_subst_prev.sql`):** OS de substituição com o controlador no escopo tem as etapas Painel retirado (motivo + foto) e Painel novo (modelo, nº de série, chip, componentes); ao concluir o painel antigo é baixado e nasce um CTRL novo com vínculo na mesma VRP. Com controlador em operação, a preventiva é sempre VRP + controlador, e o farol/ficha só contam OS que atenderam VRP + controlador (`vrp_prev_ultima`).
**Empresa responsável nas HDD (2026-12-18, sw v648, `docs/migracao_proj_empresa_terceira.sql`):** 1ª linha da Pré-obra das HDD com a terceira (TechDrill/KGC/Conexão, Obras escolhe; fora do pipeline, não trava), filtro de empresa na lista de Intervenções e no Resumo de execução › Execução; todos os filtros da lista de Intervenções viraram seleção múltipla.
**Sem portões de fase (2026-11-18, sw v420, `docs/migracao_proj_sem_portoes.sql`):** todas as fases ficam abertas desde o início (aprovar, pré-obra, lançar avanço e encerramento não esperam a fase anterior); o status só mostra onde o pipeline está (`proj_calc.chegou`); seguem os papéis, os anexos do Liberar e o ensaio de reaterro.
**Ramais à parte + "Ramal de intervenções" (2026-12-01/02, sw v516–v533, `docs/migracao_proj_ramais_1..6.sql`):** ramais fora da árvore, tela própria por rede; cada ramal exige o **cadastro do imóvel** (matrícula, fotos da fachada/cavalete/HD, nº do HD) antes de qualquer etapa e fica **finalizado** quando a OS da substituição e a da recomposição constam executadas no SIGOS; card 🚰 **Ramal de intervenções** na Home › Execução (`ramal_exec`) lista os habilitados para a equipe achar o imóvel e executar — `docs/MODULOS.md §33` **Fase 7 (2026-12-03, sw v561, `docs/migracao_proj_ramais_7.sql`):** a Engenharia só marca "Haverá troca de ramal?"; os ramais são os imóveis ligados na **rede antiga substituída** (trechos do cadastro a até 5 m da rede nova, `iv_rede_antiga`, + `ligacoes.nu_trecho`), 1 por matrícula, sem adicionar/trocar à mão. **Fase 7b (v561):** cadastro do imóvel e etapas só no campo (Ramal de intervenções lista todos os ativos, com nome do cliente — tabela restrita `cliente_nome`, só 1º+2º nome, carga `15_carga_nomes.py` — coordenadas e Navegar); Projetos › Ramais é painel (só leitura + desativar/reativar ramal com motivo, Engenharia e Obras, `app_proj_ramal_ativo`). **Fase 8 (v660, `migracao_proj_ramais_8.sql`):** lista sincroniza sozinha na carga diária (`app_ligacoes_pos_sync`, com trava de 10%); **campo** (`ramal_exec`) = Lista | Mapa e só o trabalho do encanador, um passo de cada vez (v662: cadastro → execução com fotos → as built, aberto junto com a execução e com as 4 medidas obrigatórias desde a v666, no padrão visual da OS de VRP, uma etapa por tela; ordem das etapas e ensaio obrigatórios, também no banco: `migracao_proj_ramais_9.sql`; sem OS); **gestão** (Projetos › Ramais) = tabela de todos os ramais com etapa, fotos, OS SIGOS editáveis, filtros, ordenação pelo cabeçalho (v693) e Excel + aba Redes.
**Programação, Mobilização social e Cronograma (2026-12-04, sw v547, `docs/migracao_proj_programacao.sql`):** depois de Projeto e aprovação cada intervenção recebe as datas de Pré-obra, Execução e Encerramento (Engenharia ou Obras; reprogramar pede motivo); a **Mobilização social** fica nos 2 dias úteis antes da pré-obra e lista as matrículas num raio da intervenção (fixo de 35 m desde 04/12/2026, sw v549, não editável) com a OS SIGOS de mobilização (7327900) — mapa, lista e .xlsx (`projeto_mob`); card 📆 **Cronograma** (`projeto_crono`) mostra tudo num Gantt — `docs/MODULOS.md §35`.
**Trocar documento depois de aprovado (2026-12-02, sw v527, `docs/migracao_proj_troca_docs.sql`):** qualquer PDF de etapa (executivo, mapeamento, relatórios…) pode ser trocado por quem o envia, mesmo aprovado; a troca devolve o documento à fila de aprovação da Qualidade.
**Metragem do As built + PDF para a COPASA (2026-12-10, sw v587, `docs/migracao_proj_asbuilt_metragem.sql`):** o anexo do As built exige a metragem final (oficial; `app_proj_asbuilt_metragem` corrige sem reabrir a aprovação); o PDF consolidado traz metragem do projeto × as built no cabeçalho, "Etapas" como sumário e só os documentos anexados (sem aprovações internas, Qualidade da Pavimentação, DMC, ramais nem responsável).
**PDFs repetidos (2026-12-10, sw v588, `docs/migracao_proj_docs_hash.sql`):** o mesmo arquivo anexado em várias etapas (hash do Storage) entra uma vez no PDF consolidado, e o anexo avisa quando o PDF já está em outra etapa.
**Liberado para medição → 6 · Medição (2026-12-10, sw v591, `docs/migracao_proj_medicao.sql`; pendência + metragem do puxamento sem as built em 2026-12-11, sw v599, `docs/migracao_proj_medicao_pend.sql`):** depois do Encerramento, Obras marca o que está liberado para medição (data) e em qual medição entrou (Medição 1 = dez/2026); filtro na lista e aba **Medição** no Resumo pela metragem do as built (só HDD/VCA; as pontuais contam por quantidade). **Metragem congelada (2026-12-14, sw v619, `docs/migracao_proj_medicao_congelada.sql`):** ao informar o nº da medição a metragem final é gravada e não muda mais com puxamento/as built novos; só tirando o nº da medição.
**Pendências (2026-11-20, sw v440, `docs/migracao_proj_pendencias.sql`):** card 🧭 no bloco Obras → tela `projeto_pend` com, por intervenção, cada etapa das 5 fases ok / em andamento / pendente, filtros por ator e fase e o painel "Onde estão os gaps" (RPC `app_proj_pendencias`; plano B `app_proj_pipeline` uma a uma).
**Vários PDFs no Encerramento (2026-11-18, sw v424, `docs/migracao_proj_doc_extras.sql`):** os documentos da fase 5 aceitam PDFs a mais
(➕ Mais PDFs → `intervencao_documento_extra`); cada um reenvia a etapa para a aprovação da Qualidade.
**HDD + avanço de ontem (2026-11-13, sw v374, `docs/migracao_proj_hdd_valas_ontem.sql`):** as **valas de perfuração** são
adicionadas/removidas (só sem avanço) pela **equipe de obras** no `projeto_det`, tipo Entrada/**Intermediária**/Saída editável
a qualquer momento; todo lançamento de avanço pergunta **"Esse avanço foi realizado em outra data?"** (Sim = qualquer data/hora não futura,
sw v422, `docs/migracao_proj_avanco_data_livre.sql` — antes só ontem — em `intervencao_avanco.ts`; `registrado_em`/`retroativo` guardam quando foi lançado).
**Corrigir lançamento (2026-12-09, sw v577, `docs/migracao_proj_avanco_editar.sql`):** responsáveis de obras corrigem avanço, data/hora e observação de um lançamento já feito, ou o excluem (motivo obrigatório, histórico em `intervencao_avanco_edicao`, árvore ajustada no servidor); a correção deixa o dia do Consolidador como "mudou".
**Acumulado só pelos lançamentos (2026-12-09, `docs/migracao_proj_acumulado_log.sql`):** o servidor soma cada lançamento na árvore e, ao gravar/liberar a árvore, mantém o % e a metragem já gravados — tela com árvore antiga não apaga nem inventa avanço.
**Endereço automático (2026-11-26, sw v474, `docs/migracao_proj_endereco.sql`):** cada intervenção mostra a rua (ponto) ou todas as ruas que o trecho HDD/VCA percorre + bairro, calculados pelos eixos de logradouro (`proj_endereco`), no card da lista, no popup do mapa e no topo do detalhe.
**Puxamento HDD com diâmetro (mm) + rua (2026-11-25, sw v455, `docs/migracao_proj_hdd_puxamento.sql`):** cada lançamento do puxamento grava `diametro_mm`/`rua` (`app_proj_avanco_pux_set`); a rua sugere a última da intervenção e os lançamentos antigos ganham ✏️ para informar.
**Ensaio de reaterro opcional (2026-11-13, sw v375, `docs/migracao_proj_reaterro_decisao.sql`):** reaterro 100% → Obras responde
"É necessário ensaio de compactação?" (Sim = Qualidade; Não = `dispensado`, recomposição liberada); ramais ganharam Reaterro +
Recomposição de pavimento; legado só fica onde o pavimento já foi lançado.
**OS SIGOS da recomposição (2026-11-13, sw v378, `docs/migracao_proj_recomp_os_sigos.sql`):** cada "Recomposição de pavimento"
da árvore tem o campo da OS SIGOS (nó `sgos`), com selo/aviso do vínculo SIGOS e entrada no painel de Vínculos. **Hub em 3 atores** (🏗️ Obras · 📐 Engenharia [ex-Suporte] · ✅ Qualidade → tela
`projeto_qual`); lista/mapa com status do pipeline, "com quem está" e busca por palavra-chave (chips de prazo da lista removidos na v521); **Etapas** em acordeão na
configuração (No escopo?, Liberar) e no detalhe (anexar com folha A0–A4, link da vistoria, OS, aprovar/reprovar); a
árvore ficou só com a execução (chave estável `c` por etapa de topo). **Lançar avanço e salvar a árvore exigem ator**
(Obras = admin ou `proj_obras_acesso`; Engenharia = `proj_sup_acesso`; Qualidade = `qualidade_acesso` — todos pela ⚙️ Projetos · Acessos, sem cargo desde 2026-12-11)
e só a Engenharia mexe no cadeado; `situacao_atual` saiu do schema 7. **Ensaio de reaterro no projeto (sw v320,
`docs/migracao_proj_reaterro.sql`):** a Recomposição de pavimento de cada bloco (Vala N, Câmara, Caixa, Obra civil, Peça; raiz na VCA)
só libera com o ensaio de compactação aprovado pela Qualidade — Obras pede no `projeto_det` (`app_proj_reaterro_solicitar`), a
Qualidade ensaia na mesma `pavqual` (`app_qual_reaterro_fila`/`app_proj_reaterro_ensaio`; sw v363: cada pedido mostra a **origem** — fotos do lançamento do reaterro / do registro de campo — e abre a intervenção ou o ponto na Gestão de Pavimento), trava em `app_proj_avanco_registrar` e (sw v322) também ao gravar a árvore em `app_proj_estado_set`; ensaios no Resumo;
tabela `"13 - projetos_obra".proj_reaterro` (29 blocos legado). **Folha (sw v321):** o anexo confere o tamanho real do PDF
contra a folha A0–A4 escolhida e o PDF consolidado imprime cada prancha no fim, na própria folha (`@page` nomeado) — detalhe em `docs/MODULOS.md §8`. Suporte tem 2 telas: **Configuração** (`projeto_cfg`) e **Resumo por período** (`projeto_resumo` —
KPIs+timeline por dia/intervenção/atividade+CSV, sobre o feed `pjAllAvancos`). ⚠️ **Protótipo:** avanços não são
gravados (`pjLeafHist` é mock) e nada persiste — ver fragilidades em `docs/MODULOS.md §8`. **Card em 🛠️ Execução
(2026-09-29)** — Projetos **saiu de "Em desenvolvimento"**: `data-go="projetos"` **visível a todos**, sem gate de
`dev_acesso`. As RPCs de leitura/campo (`app_proj_intervencoes`/`_estados`/`_avancos`/`_avancos_iv`/`_docs_listar`/
`_avanco_registrar`/`_estado_set`) passaram a exigir **só autenticação**; as de config de documento (`app_proj_doc_set`/
`_remover`) e de acesso (`app_proj_acesso_*`) seguem no gate **Suporte** = admin **ou** `proj_sup_acesso`. Ou seja, o
campo vê/lança avanços; a **Configuração (Suporte)** continua restrita por `pjPodeSup()`.
**Controle de acesso "Em desenvolvimento" (2026-09):** engrenagem ⚙️ na categoria (`#homeDevAcesso`, só admin,
`homeGate` mostra) → tela `dev_acesso` (`devAcessoInit`/`devAcessoRender`, espelha `supAreaGate`): lista usuários
com toggle. Backend: coluna **`perfil.dev_acesso`** (admin sempre) + RPCs `app_dev_acesso_listar`/`app_dev_acesso_set`
(admin-only) + `app_me` repassa `dev_acesso`. **Aposentou o gate por e-mail hardcoded.** **Hub em 2 categorias
(espelha o Almoxarifado):** **🏗️ Campo** (`projeto_campo` mapa/lista + `projeto_det` lançar avanços) e **🧰
Suporte** (card **⚙️**; `projeto_sup` mapa/lista+filtros → `projeto_cfg` configurar escopo/quantidade + **cadeado
de liberação**), gateada por `pjPodeSup()` = admin **ou** grant por pessoa definido no **mini-cadeado 🔐** →
`projeto_acesso` (protótipo em localStorage; futuro `proj_acesso`/`ME.proj_areas`). **Cadeado (1 por intervenção,
`iv.locked`):** o Suporte configura e **libera**; enquanto em configuração os **avanços ficam bloqueados** no
campo. **Congelamento por item (`pjHasAdv`):** mesmo com o cadeado aberto, item com lançamento não sai do escopo
(toggle 🔒, `−` da quantidade bloqueado). Toggle **No escopo?** em toda atividade E subatividade; peça começa
pelo **tipo de componente** (`pjSel`); toda intervenção abre com **OS SIGOS** (campo numérico, fora do avanço/escopo) seguida da **Autorização de Intervenção de Via** (PDF obrigatório anexado na tela de lançamento, ex-"Alvará"; sem ela não fecha 100%) e as de **HDD** têm os PDFs **Relatório de Furo** e **Relatório de Solda** antes do As Built (2026-10-22/28); a **Licença ambiental saiu** (2026-10-28). **Excluir intervenção** (🗑️ no topo do `projeto_cfg`, Suporte, só sem lançamento → `app_proj_intervencao_excluir`, apaga geometria+estado+docs de forma definitiva, rastro em `intervencoes_audit`); ramal por **OS SIGOS + Hidrômetro** (+ imóvel, as-built A1/A2/A3/P1).
**Documentos:** anexar/abrir/remover ficam **na configuração** (`projeto_cfg`); no `projeto_rel` é **só abrir**.
**Importar intervenções (2026-10):** card em Projetos › 🧰 Suporte (gate `pjPodeSup`) → tela `projeto_import`
(`pjImportInit`) que **lê um `.gpkg` no navegador via sql.js** (cdnjs, lazy), decodifica a geometria GPKG→WKT
(LINESTRING 31983), mapeia atributos (template `id/projeto/cidade/dmc/tipo/dn/tubulacao/situacao_atual/extensao_m`,
com fallback do gpkg cru do WaterGEMS: ZONE→dmc, LENGTH_→extensão, D→dn, MATERIAL→tubulação), prévia + campos
padrão, e grava em `"7 - setorizacao".intervencoes_lineares` via **RPC `app_proj_intervencao_importar(p_rows jsonb)`**
(SECURITY DEFINER, gate admin/`proj_sup_acesso`, idempotente por `id`). Botão **⭳ template CSV** + spec de colunas
na própria tela. Objetivo: o setor de projetos/Suporte importa **sem depender de SQL manual**.
Dados de exemplo em `PJ_IVS` (sem backend ainda; futuro: RPCs `app_proj_*`). Detalhe em `docs/MODULOS.md §8`.

## 7. Notificações e Web Push

- **Inbox + badge:** tabela `"9 - suprimentos".sup_notificacao` (destino_uuid, tipo, titulo, texto,
  link/act, lida). RPCs `app_notif_contador`/`app_notif_listar`/`app_notif_marcar_lidas`. No app:
  `ntfBadge`, `ntfInit`; o `link` é um "act" (ex.: `epi_segregar`) que abre a tela certa via
  `supGoAct(act)`.
- **Disparo:** triggers em `sup_notificacao` e nas tabelas de solicitação chamam
  `sup_notificar(destinos[], tipo, titulo, texto, link, exceto)`. Regra: notificações **pessoais**
  (ao solicitante/colaborador) **não** passam `exceto`; só as de **grupo** (aprovadores/almoxarifes)
  excluem o ator.
- **Web Push (SW v60+):**
  - Tabelas `public.push_subscription` (assinaturas) e `public.push_config` (chaves VAPID + segredo;
    privada, só `service_role` lê). RPCs `app_push_inscrever`/`app_push_desinscrever`.
  - Edge Function **`push-send`** (verify_jwt=false; auth por header `x-push-secret`) envia via
    `web-push`, apaga assinaturas mortas (404/410).
  - Trigger em `sup_notificacao` → `pg_net.http_post` → `push-send` (espelha o inbox: todo aviso vira push).
  - App: botão "Ativar avisos push" na tela **Avisos**; `pushAutoSync` no login; SW com `push` +
    `notificationclick` (deep-link). **iOS só funciona com o PWA instalado** (Adicionar à Tela de Início, 16.4+).
  - **Chave pública VAPID** está no `index.html` (const `VAPID_PUBLIC`). A **privada e o segredo**
    ficam só em `push_config` — não printe.

## 8. Almoxarifado (schema `9 - suprimentos`)

**Exibido como "Almoxarifado"** (só o rótulo — screen id `suprimentos`, funções `sup_*` e o schema
seguem com o nome antigo). Home em duas seções: **📦 Áreas** — **Insumos**, **Equipamentos**,
**EPI / Uniforme**, **Ferramentas** — e, separadas, **📋 Conferência** — **Baixas/Conferência** — e
**🔎 Controle** — **Itens em posse por colaborador** (2026-11-11: tudo que está com a pessoa — insumos,
ferramentas, equipamentos, EPI/uniforme — p/ cobrar a devolução no desligamento; só leitura, área `controle`
na engrenagem, que **não** conta em `sup_e_almox`; RPCs `app_sup_controle_*`, `docs/MODULOS.md §5.5.1`).
Papéis liberam ações via `ME`. `SUP_ACTS` mapeia act→função; `supBlocks*` monta os menus.
**Acesso às categorias Almoxarifado (de cada área) e Conferência não é mais por `is_almoxarife`** —
2026-09-16 virou **5 engrenagens ⚙️ admin-only** (uma por área: baixas/insumo/equip/epi/ferramenta),
tabela `sup_acesso_area` + RPCs `app_sup_area_listar`/`_set` + `ME.sup_areas`; front `supAreaAcesso(key)`
/`supAreaGate`. `sup_e_almox` virou aditivo (admin/almoxarife OU qualquer área concedida). Detalhe em
`docs/MODULOS.md §5`.

- **Cargos e cesta de EPI (admin)** — `supAbrirConfig()`, aberta pela ⚙️ **dentro de EPI / Uniforme** (`#supCfg`), roda dentro
  de `<main id="suprimentos">`. A ⚙️ da home e a antiga tela "Usuários" saíram em 2026-12-27 (sw v667): acesso, cargo,
  aprovadores e consórcio são editados só em **Administração › Colaboradores** (filtros por situação, consórcio, modalidade,
  acesso, cargo e 1º aprovador, com "Sem …" para achar o campo em branco). Detalhe em `docs/MODULOS.md §5.6`.

- **Insumos** — fluxo: solicitar → aprovar → **segregar** (almoxarife, existe/parcial/falta, gera
  código) → **retirar** (código). Tabelas `sup_solicitacao`/`_item`, `sup_material` (catálogo),
  `sup_saldo`/`sup_movimento` (kardex por equipe). RPCs `sup_solicitar`/`sup_aprovar`/`sup_segregar`/
  `sup_entregar`/`sup_consumir`. Catálogo via `sup_materiais_listar` (exclui categoria `EPI / EPC` e
  itens `ferramenta=true`, ver abaixo). Painel das equipes tem **drill-down**: tocar um item do
  estoque agregado mostra quem tem (`supEstTableDrill`), sem round-trip extra.
- **Ferramentas** (2026-09) — item reusável (trena, alicate, cone, escada, talha etc.) que se
  **empresta e devolve**, nunca se consome — `sup_material.ferramenta=true` fica fora do catálogo de
  Insumos e `sup_consumir` bloqueia consumo desses itens. **4ª área própria** (Campo/Gestão/Almox igual
  Insumos): Campo = **Solicitar ferramenta** + **Minhas ferramentas** (estoque atual com botão
  "Solicitar devolução" embutido + histórico); Gestão = **Aprovar solicitações** (reaproveita
  `sup_aprovar`/`sup_rejeitar`) + **Painel das equipes** (mesma função parametrizada e drill-down de
  Insumos); Almoxarifado = **Separar ferramenta** + **Entregar ferramenta (retirada)** (2 botões como Insumos/EPI desde v480; reaproveita `supAlmoxCard`/`sup_segregar`/
  `sup_entregar`) + **Recebimento** (tela nova: almoxarife confirma devolução digitando o código de
  4 dígitos que o colaborador informa, nunca mostrado nessa tela). Dois códigos simétricos: retirada
  (`codigo_retirada`, padrão já existente) e devolução (`codigo` novo, tabela `sup_ferramenta_devolucao`
  + `_item`; confirmar grava `sup_movimento` tipo **`devolucao`** negativo — enum que existia sem uso
  até agora). RPCs `sup_ferramenta_*` (catálogo/solicitar/meu_estoque/fila_aprovacao/fila_almoxarife/
  painel_multi/devolucao_*). Notifica por trigger (`sup_trg_ferramenta_devolucao`). Detalhe em
  `docs/MODULOS.md §5.4`.
- **Equipamentos** — rastreio por pessoa via **termo de responsabilidade**. Emitir → **aceitar dentro
  do próprio termo** (documento fica **vermelho até aceitar, verde depois**) → usar → devolver por
  código (com defeito → abre manutenção corretiva). Preventiva por tipo (dias). Tela "Equipamentos por
  responsável" mostra movimentações e **destaca quebra/defeito**. **Equipamentos cadastrados**
  (Almoxarifado, 2026-09: inventário do acervo com filtro de tipo/nome-nº-série/situação — Em estoque ×
  Em uso × Manutenção — agrupado por tipo, só leitura sobre `sup_equip_listar`; ver `docs/MODULOS.md
  §5.2`). Tabelas `sup_equipamento`, `sup_equip_tipo`, `sup_termo`, `sup_manutencao`,
  `sup_equip_solicitacao`. RPCs `sup_equip_*`, `sup_termo_*`, `sup_equip_historico`.
- **EPI / Uniforme** — espelha o fluxo de insumo: solicitar → aprovar (sem código) → **Separar EPI**
  (almoxarife, gera código, avisa o colaborador) → **retirada** (código + foto do colaborador com os
  EPIs + assinatura). Status: solicitada/aprovada/**segregada**/entregue/rejeitada. Devolução/troca por
  código, com fotos. **Tamanho** por escala: `letra` (P/M/G/GG/EXG) ou `numero` (33–48, calçados/botas).
  Tabelas `sup_epi*`. RPCs `sup_epi_*` (`_solicitar`/`_aprovar`/`_segregar`/`_entregar`/`_fila_*`/`_baixa_*`).
  **Gestão de EPI (Aprovar EPI + EPIs por colaborador)** liberada também por **cargo** (não só
  `funcao`): `"9 - suprimentos".sup_epi_gestor(uid)` — aprovador/admin **ou** cargo em
  {Técnico de Segurança do Trabalho, Técnico de Qualidade, Coordenador de QSMSS}. Ver `docs/MODULOS.md §5.3`.
- **Baixas / Conferência** — consolida entregas por período para conferência/baixa no SIENGE. **Nunca
  inclui item `ferramenta`** (fix 2026-09 — ferramenta empresta/devolve, não é custo consumido).

## 9. Regras de ouro ao alterar o app

0. **Interface enxuta (2026-12-08, sw v569):** sem parágrafo explicativo abaixo do título da tela, sem emoji em
   títulos (`h1`–`h3`), rótulos de seção (`.sec`/`.apsub`) e botões com texto. Ícone só no card de módulo (`.mod .ic`)
   e em botão só-ícone (⚙️, ✕). Texto de ajuda só quando o campo erra sem ele (ex.: "um trecho por rua reta").
   **Voltar** é sempre `<button class="bk">‹ Nome da tela de destino</button>` (o mesmo nome do `h1`/card de lá),
   nunca "‹ Voltar" nem botão largo `btn ghost`; destino dinâmico → rótulo dinâmico (ex.: `#ocBack`, `_supAreaGateBackLbl`).
   Página separada (perdas/orçamento) volta com `‹ AcquaHub`, sem ícone.
   **Filtros e campos sem contorno azul (2026-12-10, sw v584):** `input/select/textarea:focus` (e `.msdd-btn`) =
   `outline:none` + borda cinza (`--mut`), regra única no topo do CSS (também em perdas/orçamento). Não recoloque
   `outline` em `select`/`input` por tela; contorno de destaque fica só para estado selecionado e foco de botão.

1. **Nunca commite direto no `main`.** Trabalhe em branch, abra PR (o `main` deploya sozinho).
2. **Subiu mudança em `index.html`/`sw.js`? Incremente `coleta-vN` no `sw.js`** (e `CAD_VER` se mexeu
   no cadastro). Verifique o deploy pelo `sw.js` publicado.
3. **Rode `node --check`** no bloco de script antes de commitar (não há build que pegue erro de sintaxe).
4. **Backend:** prefira **migração** (`apply_migration`) para DDL; teste RPC com **rollback E2E** antes
   de expor; conceda `execute` a `authenticated` e revogue de `anon`/`public`.
5. **Segurança:** nada de `service_role`/`vapid_private`/segredos no frontend. Escolha a opção mais
   privada em qualquer coisa externa.
6. **Reaproveite** funções e variáveis CSS existentes; siga o estilo e a densidade de comentários do
   arquivo. É um arquivo enorme editado por poucas pessoas — **PRs pequenos** evitam conflito.
7. **Documentação junto com o código (obrigatório).** Toda mudança que altere comportamento, telas,
   fluxo, RPCs, tabelas/colunas ou regras de um módulo **deve atualizar, no MESMO PR**:
   [`docs/MODULOS.md`](docs/MODULOS.md) (a seção do módulo + os "cuidados") e, se o panorama mudou, o
   **mapa de módulos** (§6) e/ou estas regras. Criou tela nova? Documente-a e registre-a em `SCREENS`.
   Novo invariante/armadilha aprendida? Acrescente em `docs/MODULOS.md §0`. **PR que muda o app sem
   atualizar a doc não deve ser mergeado.** A doc é sempre o espelho do estado atual em produção.

## 10. Conectar o Claude ao Supabase (MCP) — setup do colaborador

Para o Claude aplicar migrações e rodar SQL neste projeto (como quem já trabalha no app), configure o
**Supabase MCP**. Faça isso uma vez, na sua máquina.

**Pré-requisitos**
- **Node.js LTS** instalado (dá acesso ao `npx`).
- **Claude Code CLI** (`npm install -g @anthropic-ai/claude-code`).
- Acesso ao projeto Supabase (você já foi adicionado ao projeto `lwttadkctfznidzvmury`).

**1) Gere o SEU token pessoal** (não use o de outra pessoa):
Supabase Dashboard → canto superior direito (conta) → **Account → Access Tokens** →
**Generate new token** → copie o valor `sbp_...`. Guarde — ele só aparece uma vez.

**2) Configure o MCP** no arquivo `.mcp.json` (na raiz do projeto onde você roda o Claude Code, ou no
seu config de usuário do Claude). ⚠️ O fluxo OAuth novo do Supabase (`https://mcp.supabase.com/mcp`)
**está quebrado** ("Unrecognized client_id"); use o método por `npx` + token:

```jsonc
{
  "mcpServers": {
    "supabase": {
      "command": "npx",
      "args": [
        "-y",
        "@supabase/mcp-server-supabase@latest",
        "--project-ref=lwttadkctfznidzvmury"
        // opcional: "--read-only"  → só leitura, se você só quer inspecionar
      ],
      "env": { "SUPABASE_ACCESS_TOKEN": "sbp_COLE_SEU_TOKEN_AQUI" }
    }
  }
}
```

- `--project-ref` **trava o MCP neste projeto** (recomendado).
- Reinicie o Claude Code; peça algo como "liste as tabelas do schema `9 - suprimentos`" para validar.

**3) Segurança do token** (importante):
- O token fica em **texto puro** no `.mcp.json`. **Nunca** commite/compartilhe esse arquivo — este repo
  já ignora `.mcp.json` no `.gitignore`.
- Se vazar, **revogue** no mesmo lugar em que foi gerado (Account → Access Tokens) e gere outro.
- O token dá **acesso administrativo** ao projeto via API de gestão — trate como senha.

**Como o Claude trabalha no banco depois de conectado** (ver também §4):
- DDL → `apply_migration`; consultas/scripts → `execute_sql` (retorna só o resultado da **última**
  instrução → combine com `jsonb_build_object`).
- Valide RPC com **rollback E2E** antes de expor; conceda `execute` a `authenticated`, revogue de
  `anon`/`public`.
- **Edge Functions** (ex.: `push-send`) são publicadas via `deploy_edge_function`.
- Rode `get_advisors` de vez em quando (checa RLS/segurança).
- Há também um **MCP do QGIS** (opcional) que fala com o mesmo PostGIS, para trabalho de GIS/cadastro.
