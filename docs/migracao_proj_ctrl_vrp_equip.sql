-- =====================================================================================================
-- Controlador de VRP — equipamento com ID próprio + componentes + vínculo com a VRP (2026-12-18)
-- CAPEX (Projetos) × OPEX (Gestão de VRPs):
--   * a OBRA (intervenção "Controlador de VRP") é o serviço de instalação numa VRP e não muda de lugar;
--   * o CONTROLADOR é o painel físico, com ID solto (CTRL-0001…), nº de série, chip e componentes — pode
--     sair de uma VRP e ir para outra no futuro;
--   * o VÍNCULO diz qual controlador está em qual VRP, de quando até quando, e qual obra o instalou.
-- O controlador nasce no Encerramento da obra (etapa "Cadastro do controlador", depois do comissionamento
-- a 100%): Obras informa fabricante, modelo, nº de série, chip e a lista de componentes com nº de série;
-- isso cria o controlador, os componentes e o vínculo ativo — é a passagem para a operação (OPEX).
-- Regras: no máximo 1 vínculo ativo por VRP e por controlador; nova obra numa VRP só sem controlador
-- em operação e sem outra obra de controlador em andamento (a troca do painel será pela manutenção/OPEX).
-- Tabelas app-only no schema 8 (junto de vrp_os), RLS deny-all, sem acesso dos papéis gis_*.
-- =====================================================================================================

-- 1) obra: o código deixa de ser o do controlador e a regra "1 obra por VRP para sempre" sai
drop index if exists "7 - setorizacao".intervencoes_pontuais_ctrl_cd_uq;
drop index if exists "7 - setorizacao".intervencoes_pontuais_ctrl_iv_uq;
create index if not exists intervencoes_pontuais_ctrl_cd_ix on "7 - setorizacao".intervencoes_pontuais (vrp_cd_no_agua) where vrp_cd_no_agua is not null;
create index if not exists intervencoes_pontuais_ctrl_iv_ix on "7 - setorizacao".intervencoes_pontuais (vrp_iv_gid) where vrp_iv_gid is not null;

-- 2) catálogo de componentes do painel (lista inicial — ajustar quando o modelo do painel for definido)
create table if not exists "8 - coleta_campo".ctrl_componente_tipo (
  chave text primary key,
  nome text not null,
  ordem int not null default 100,
  ativo boolean not null default true
);
insert into "8 - coleta_campo".ctrl_componente_tipo (chave, nome, ordem) values
  ('clp','CLP / RTU',10), ('modem','Modem / roteador',20), ('chip','Chip de dados',30), ('fonte','Fonte de alimentação',40),
  ('bateria','Bateria',50), ('solenoide','Válvula solenoide',60), ('transdutor','Transdutor de pressão',70),
  ('protecao','Disjuntor / DPS',80), ('outro','Outro',999)
on conflict (chave) do nothing;

-- 3) controlador (equipamento)
create sequence if not exists "8 - coleta_campo".vrp_controlador_cod_seq;
create table if not exists "8 - coleta_campo".vrp_controlador (
  id bigserial primary key,
  codigo text not null unique default ('CTRL-' || lpad(nextval('"8 - coleta_campo".vrp_controlador_cod_seq')::text, 4, '0')),
  fabricante text,
  modelo text not null,
  n_serie text not null,
  chip text,                                   -- linha / ICCID do chip de dados
  status text not null default 'operacao' check (status in ('operacao','estoque','baixado')),
  obs text,
  origem_kind text, origem_gid bigint,         -- obra (CAPEX) que cadastrou o controlador
  criado_em timestamptz not null default now(), criado_por uuid,
  atualizado_em timestamptz, atualizado_por uuid
);
create unique index if not exists vrp_controlador_origem_uq on "8 - coleta_campo".vrp_controlador (origem_kind, origem_gid) where origem_gid is not null;

-- 4) componentes (ativo = removido_em is null; a troca pela manutenção fecha um e abre outro)
create table if not exists "8 - coleta_campo".vrp_controlador_componente (
  id bigserial primary key,
  controlador_id bigint not null references "8 - coleta_campo".vrp_controlador(id) on delete cascade,
  tipo text not null references "8 - coleta_campo".ctrl_componente_tipo(chave),
  descricao text,
  n_serie text,
  origem text not null default 'capex' check (origem in ('capex','opex')),
  instalado_em timestamptz not null default now(), instalado_por uuid,
  removido_em timestamptz, removido_por uuid, motivo_remocao text
);
create index if not exists vrp_controlador_componente_ctrl_ix on "8 - coleta_campo".vrp_controlador_componente (controlador_id);

-- 5) vínculo controlador × VRP (VRP do cadastro pelo cd_no_agua, ou intervenção de VRP fora do cadastro pelo gid)
create table if not exists "8 - coleta_campo".vrp_controlador_vinculo (
  id bigserial primary key,
  controlador_id bigint not null references "8 - coleta_campo".vrp_controlador(id) on delete cascade,
  vrp_cd_no_agua text,
  vrp_iv_gid bigint,
  obra_kind text, obra_gid bigint,             -- obra que instalou
  inicio timestamptz not null default now(),
  fim timestamptz, motivo_fim text,
  criado_por uuid, encerrado_por uuid,
  check ((vrp_cd_no_agua is null) <> (vrp_iv_gid is null)),
  check (fim is null or fim >= inicio)
);
create unique index if not exists vrp_ctrl_vinc_ctrl_ativo_uq on "8 - coleta_campo".vrp_controlador_vinculo (controlador_id) where fim is null;
create unique index if not exists vrp_ctrl_vinc_cd_ativo_uq on "8 - coleta_campo".vrp_controlador_vinculo (vrp_cd_no_agua) where fim is null and vrp_cd_no_agua is not null;
create unique index if not exists vrp_ctrl_vinc_iv_ativo_uq on "8 - coleta_campo".vrp_controlador_vinculo (vrp_iv_gid) where fim is null and vrp_iv_gid is not null;

-- app-only: RLS sem policy (deny-all) e nenhum acesso direto — tudo via RPC definer
alter table "8 - coleta_campo".ctrl_componente_tipo enable row level security;
alter table "8 - coleta_campo".vrp_controlador enable row level security;
alter table "8 - coleta_campo".vrp_controlador_componente enable row level security;
alter table "8 - coleta_campo".vrp_controlador_vinculo enable row level security;
do $$ declare t text; r text;
begin
  foreach t in array array['ctrl_componente_tipo','vrp_controlador','vrp_controlador_componente','vrp_controlador_vinculo'] loop
    foreach r in array array['public','anon','authenticated','gis_visualizacao','gis_editor'] loop
      if r = 'public' or exists (select 1 from pg_roles where rolname = r) then
        execute format('revoke all on "8 - coleta_campo".%I from %s', t, r); end if;
    end loop;
  end loop;
  foreach r in array array['public','anon','authenticated','gis_visualizacao','gis_editor'] loop
    if r = 'public' or exists (select 1 from pg_roles where rolname = r) then
      execute format('revoke all on sequence "8 - coleta_campo".vrp_controlador_cod_seq from %s', r); end if;
  end loop;
end $$;

-- 6) etapa nova no Encerramento: "Cadastro do controlador" (natureza 'os' = item de valor; o valor é o código do controlador)
insert into "13 - projetos_obra".etapa_modelo (tipo, chave, nome, fase, ordem, ator, natureza, padrao_ativo, prazo_aten, prazo_atraso)
values ('ctrl_vrp', 'ctrl_cadastro', 'Cadastro do controlador', 5, 505, 'obra', 'os', true, 5, 10)
on conflict (tipo, chave) do update set nome = excluded.nome, fase = excluded.fase, ordem = excluded.ordem, ator = excluded.ator,
  natureza = excluded.natureza, padrao_ativo = excluded.padrao_ativo, prazo_aten = excluded.prazo_aten, prazo_atraso = excluded.prazo_atraso;

-- 7) dados do controlador de uma obra (+ catálogo de componentes) — leitura, qualquer autenticado
create or replace function public.app_proj_ctrl_dados(p_gid bigint)
returns jsonb language plpgsql stable security definer set search_path to 'public' as $$
declare v_c record;
begin
  if auth.uid() is null then raise exception 'nao autenticado'; end if;
  select * into v_c from "8 - coleta_campo".vrp_controlador where origem_kind = 'ponto' and origem_gid = p_gid;
  return jsonb_build_object(
    'tipos', (select coalesce(jsonb_agg(jsonb_build_object('chave',chave,'nome',nome) order by ordem, nome), '[]'::jsonb)
                from "8 - coleta_campo".ctrl_componente_tipo where ativo),
    'controlador', case when v_c.id is null then null else jsonb_build_object(
      'id', v_c.id, 'codigo', v_c.codigo, 'fabricante', v_c.fabricante, 'modelo', v_c.modelo, 'n_serie', v_c.n_serie,
      'chip', v_c.chip, 'status', v_c.status, 'obs', v_c.obs, 'criado_em', v_c.criado_em,
      'opex', exists (select 1 from "8 - coleta_campo".vrp_controlador_componente k where k.controlador_id = v_c.id and k.origem = 'opex'),
      'componentes', (select coalesce(jsonb_agg(jsonb_build_object('tipo',k.tipo,'tipo_nome',t.nome,'descricao',k.descricao,'n_serie',k.n_serie)
                        order by t.ordem, k.id), '[]'::jsonb)
                        from "8 - coleta_campo".vrp_controlador_componente k join "8 - coleta_campo".ctrl_componente_tipo t on t.chave = k.tipo
                       where k.controlador_id = v_c.id and k.removido_em is null),
      'vinculo', (select jsonb_build_object('vrp_cd_no_agua', w.vrp_cd_no_agua, 'vrp_iv_gid', w.vrp_iv_gid, 'inicio', w.inicio)
                    from "8 - coleta_campo".vrp_controlador_vinculo w where w.controlador_id = v_c.id and w.fim is null)) end);
end $$;

-- 8) passagem para a operação: Obras cadastra o controlador da obra (cria ou corrige enquanto não houver manutenção)
create or replace function public.app_proj_ctrl_comissionar(p_gid bigint, p_dados jsonb)
returns jsonb language plpgsql security definer set search_path to 'public' as $$
declare
  v_id uuid := auth.uid(); v_ob record; v_arv jsonb; v_pct numeric; v_cid bigint; v_cod text; v_ativo boolean;
  v_fab text := nullif(btrim(p_dados->>'fabricante'), ''); v_mod text := nullif(btrim(p_dados->>'modelo'), '');
  v_ns text := nullif(btrim(p_dados->>'n_serie'), ''); v_chip text := nullif(btrim(p_dados->>'chip'), '');
  v_obs text := nullif(btrim(p_dados->>'obs'), ''); v_comp jsonb := coalesce(p_dados->'componentes', '[]'::jsonb); k jsonb;
begin
  if v_id is null then raise exception 'nao autenticado'; end if;
  if not "13 - projetos_obra".proj_ator_pode(v_id, 'obra') then raise exception 'sem permissão (responsáveis de obras)'; end if;
  select p.gid, p.id, p.vrp_cd_no_agua, p.vrp_iv_gid into v_ob from "7 - setorizacao".intervencoes_pontuais p
   where p.gid = p_gid and p.tipo ~~* 'controlador%';
  if v_ob.gid is null then raise exception 'obra de controlador de VRP não encontrada'; end if;
  if v_ob.vrp_cd_no_agua is null and v_ob.vrp_iv_gid is null then raise exception 'esta obra não está ligada a uma VRP'; end if;
  select coalesce(e.ativo, m.padrao_ativo) into v_ativo from "13 - projetos_obra".etapa_modelo m
    left join "13 - projetos_obra".intervencao_etapa e on e.kind = 'ponto' and e.gid = p_gid and e.chave = m.chave
   where m.tipo = 'ctrl_vrp' and m.chave = 'ctrl_cadastro';
  if not coalesce(v_ativo, false) then raise exception 'o cadastro do controlador está fora do escopo desta obra'; end if;
  -- comissionamento em campo a 100% antes de passar para a operação
  select arv into v_arv from "13 - projetos_obra".intervencao_estado where kind = 'ponto' and gid = p_gid;
  select coalesce((n->>'p')::numeric, 0) into v_pct from jsonb_array_elements(case when jsonb_typeof(v_arv) = 'array' then v_arv else '[]'::jsonb end) n
   where n->>'c' = 'av_comissionamento' limit 1;
  if coalesce(v_pct, 0) < 100 then raise exception 'o comissionamento em campo ainda não está em 100%% — cadastre o controlador depois dele'; end if;
  -- validação
  if v_mod is null then raise exception 'informe o modelo do painel'; end if;
  if v_ns is null then raise exception 'informe o nº de série do painel'; end if;
  if jsonb_typeof(v_comp) <> 'array' or jsonb_array_length(v_comp) = 0 then raise exception 'informe os componentes do painel'; end if;
  for k in select value from jsonb_array_elements(v_comp) loop
    if not exists (select 1 from "8 - coleta_campo".ctrl_componente_tipo t where t.chave = k->>'tipo' and t.ativo) then
      raise exception 'componente inválido: %', coalesce(k->>'tipo', '(vazio)'); end if;
    if k->>'tipo' = 'outro' and nullif(btrim(k->>'descricao'), '') is null then raise exception 'descreva o componente "Outro"'; end if;
  end loop;

  perform pg_advisory_xact_lock(hashtext('ctrl_vrp|' || coalesce(v_ob.vrp_cd_no_agua, 'iv' || v_ob.vrp_iv_gid)));
  select id, codigo into v_cid, v_cod from "8 - coleta_campo".vrp_controlador where origem_kind = 'ponto' and origem_gid = p_gid;
  if v_cid is null then
    if exists (select 1 from "8 - coleta_campo".vrp_controlador_vinculo w where w.fim is null
                and (w.vrp_cd_no_agua = v_ob.vrp_cd_no_agua or w.vrp_iv_gid = v_ob.vrp_iv_gid)) then
      raise exception 'esta VRP já tem um controlador em operação'; end if;
    insert into "8 - coleta_campo".vrp_controlador (fabricante, modelo, n_serie, chip, obs, origem_kind, origem_gid, criado_por)
    values (v_fab, v_mod, v_ns, v_chip, v_obs, 'ponto', p_gid, v_id) returning id, codigo into v_cid, v_cod;
    insert into "8 - coleta_campo".vrp_controlador_vinculo (controlador_id, vrp_cd_no_agua, vrp_iv_gid, obra_kind, obra_gid, criado_por)
    values (v_cid, v_ob.vrp_cd_no_agua, v_ob.vrp_iv_gid, 'ponto', p_gid, v_id);
  else
    if exists (select 1 from "8 - coleta_campo".vrp_controlador_componente where controlador_id = v_cid and origem = 'opex') then
      raise exception 'o controlador % já teve manutenção — corrija pela Gestão de VRPs', v_cod; end if;
    update "8 - coleta_campo".vrp_controlador set fabricante = v_fab, modelo = v_mod, n_serie = v_ns, chip = v_chip, obs = v_obs,
      atualizado_em = now(), atualizado_por = v_id where id = v_cid;
    delete from "8 - coleta_campo".vrp_controlador_componente where controlador_id = v_cid and origem = 'capex';
  end if;
  insert into "8 - coleta_campo".vrp_controlador_componente (controlador_id, tipo, descricao, n_serie, origem, instalado_por)
  select v_cid, x->>'tipo', nullif(btrim(x->>'descricao'), ''), nullif(btrim(x->>'n_serie'), ''), 'capex', v_id
    from jsonb_array_elements(v_comp) x;

  perform "13 - projetos_obra".proj_etapa_envio('ponto', p_gid, 'ctrl_vrp', 'ctrl_cadastro', v_id, v_cod, null, null, null);
  perform "13 - projetos_obra".proj_fase_sync('ponto', p_gid);
  return jsonb_build_object('ok', true, 'codigo', v_cod, 'controlador_id', v_cid,
    'pipeline', "13 - projetos_obra".proj_calc('ponto', p_gid) - 'itens');
exception when unique_violation then raise exception 'esta VRP já tem um controlador em operação';
end $$;

revoke all on function public.app_proj_ctrl_dados(bigint) from public, anon;
revoke all on function public.app_proj_ctrl_comissionar(bigint, jsonb) from public, anon;
grant execute on function public.app_proj_ctrl_dados(bigint) to authenticated;
grant execute on function public.app_proj_ctrl_comissionar(bigint, jsonb) to authenticated;

-- 9) lista de VRPs da tela "Novo controlador": controlador em operação (vínculo ativo) + última obra da VRP
create or replace function public.app_proj_ctrl_vrps(p_consorcio text default null)
returns jsonb language plpgsql stable security definer set search_path to 'public', 'extensions' as $$
declare v_id uuid := auth.uid();
begin
  if v_id is null then raise exception 'nao autenticado'; end if;
  if not ("13 - projetos_obra".proj_eng_pode(v_id) or public.vrp_pode_gestao()) then raise exception 'sem permissão (Gestão de VRPs ou Projetos · Engenharia)'; end if;
  return coalesce((select jsonb_agg(s.x || jsonb_build_object(
      'ctrl', (select jsonb_build_object('id', c.id, 'codigo', c.codigo, 'desde', w.inicio)
                 from "8 - coleta_campo".vrp_controlador_vinculo w join "8 - coleta_campo".vrp_controlador c on c.id = w.controlador_id
                where w.fim is null and (w.vrp_cd_no_agua = s.x->>'cd_no_agua' or w.vrp_iv_gid = (s.x->>'iv_gid')::bigint)),
      'obra', (select jsonb_build_object('gid', o.gid, 'id', o.id, 'status', k->>'status', 'pct', k->'exec_pct',
                        'aberta', not exists (select 1 from "8 - coleta_campo".vrp_controlador c where c.origem_kind = 'ponto' and c.origem_gid = o.gid))
                 from "7 - setorizacao".intervencoes_pontuais o
                 cross join lateral (select "13 - projetos_obra".proj_calc('ponto', o.gid) - 'itens' k) kk
                where o.tipo ~~* 'controlador%' and (o.vrp_cd_no_agua = s.x->>'cd_no_agua' or o.vrp_iv_gid = (s.x->>'iv_gid')::bigint)
                order by o.gid desc limit 1))
    order by s.x->>'consorcio', s.x->>'origem', s.x->>'nome') from (
    select jsonb_build_object('origem','cadastro','cd_no_agua',v.cd_no_agua,'iv_gid',null,
             'nome',coalesce(nullif(btrim(v.num_vrp),''),v.cd_no_agua),'consorcio',v.consorcio,
             'dn',v.diametro,'pres_saida',v.pres_saida,'pres_max',v.pres_max,'atuacao',v.atuacao,
             'dmc',(select d.codigo_dmc from "7 - setorizacao".dmc d where coalesce(d.ativo,true) and d.consorcio = v.consorcio
                      and ST_Intersects(d.geom, v.geom) limit 1),
             'lat',ST_Y(ST_Transform(v.geom,4326)),'lon',ST_X(ST_Transform(v.geom,4326))) x
      from "2 - infra_agua".vrps v
     where v.geom is not null and coalesce(btrim(v.cd_no_agua),'') <> ''
       and (p_consorcio is null or v.consorcio = p_consorcio)
    union all
    select jsonb_build_object('origem','obra','cd_no_agua',null,'iv_gid',i.gid,
             'nome',coalesce(nullif(btrim(i.id),''),i.projeto,'#'||i.gid),'consorcio',i.cons,
             'dn',i.dn,'pres_saida',null,'pres_max',null,'atuacao',null,'dmc',i.dmc,
             'lat',ST_Y(ST_Transform(i.geom,4326)),'lon',ST_X(ST_Transform(i.geom,4326)))
      from (select p.*, case when p.cidade ilike 'BETIM%' then 'ZA0200' when p.cidade ilike 'CONTAGEM%' then 'ZA1004' end cons
              from "7 - setorizacao".intervencoes_pontuais p where p.tipo ~~* 'vrp' and p.geom is not null) i
     where (p_consorcio is null or i.cons = p_consorcio)
       and not exists (select 1 from "2 - infra_agua".vrps v where v.geom is not null and ST_DWithin(v.geom, i.geom, 10))
  ) s), '[]'::jsonb);
end $$;

-- 10) criar a obra de instalação: código ICTRL-<VRP> (2ª obra na mesma VRP = -2, -3…); bloqueia VRP com
--     controlador em operação ou com outra obra de controlador ainda sem controlador cadastrado
create or replace function public.app_proj_ctrl_criar(p_cd_no_agua text default null, p_vrp_iv bigint default null)
returns jsonb language plpgsql security definer set search_path to 'public', 'extensions' as $$
declare v_id uuid := auth.uid(); v_nome text; v_cons text; v_dn numeric; v_dmc text; v_geom geometry; v_base text; v_cod text; v_gid bigint; v_n int := 1; v_ob text;
begin
  if v_id is null then raise exception 'nao autenticado'; end if;
  if not ("13 - projetos_obra".proj_eng_pode(v_id) or public.vrp_pode_gestao()) then raise exception 'sem permissão (Gestão de VRPs ou Projetos · Engenharia)'; end if;
  p_cd_no_agua := nullif(btrim(p_cd_no_agua), '');
  if (p_cd_no_agua is null) = (p_vrp_iv is null) then raise exception 'escolha uma VRP'; end if;
  perform pg_advisory_xact_lock(hashtext('ctrl_vrp|' || coalesce(p_cd_no_agua, 'iv' || p_vrp_iv)));
  if p_cd_no_agua is not null then
    select coalesce(nullif(btrim(num_vrp),''), cd_no_agua), consorcio, diametro, geom into v_nome, v_cons, v_dn, v_geom
      from "2 - infra_agua".vrps where cd_no_agua = p_cd_no_agua and geom is not null limit 1;
    if v_geom is null then raise exception 'VRP não encontrada no cadastro'; end if;
    v_base := 'ICTRL-' || p_cd_no_agua;
    select d.codigo_dmc into v_dmc from "7 - setorizacao".dmc d
     where coalesce(d.ativo,true) and d.consorcio = v_cons and ST_Intersects(d.geom, v_geom) limit 1;
  else
    select coalesce(nullif(btrim(id),''), projeto, '#'||gid),
           case when cidade ilike 'BETIM%' then 'ZA0200' when cidade ilike 'CONTAGEM%' then 'ZA1004' end, dn, dmc, geom
      into v_nome, v_cons, v_dn, v_dmc, v_geom
      from "7 - setorizacao".intervencoes_pontuais where gid = p_vrp_iv and tipo ~~* 'vrp';
    if v_geom is null then raise exception 'intervenção de VRP não encontrada'; end if;
    v_base := 'ICTRL-' || v_nome;
  end if;
  if exists (select 1 from "8 - coleta_campo".vrp_controlador_vinculo w where w.fim is null
              and (w.vrp_cd_no_agua = p_cd_no_agua or w.vrp_iv_gid = p_vrp_iv)) then
    raise exception 'esta VRP já tem um controlador em operação — a troca do painel será pela manutenção'; end if;
  select o.id into v_ob from "7 - setorizacao".intervencoes_pontuais o
   where o.tipo ~~* 'controlador%' and (o.vrp_cd_no_agua = p_cd_no_agua or o.vrp_iv_gid = p_vrp_iv)
     and not exists (select 1 from "8 - coleta_campo".vrp_controlador c where c.origem_kind = 'ponto' and c.origem_gid = o.gid)
   limit 1;
  if v_ob is not null then raise exception 'esta VRP já tem uma obra de controlador em andamento (%)', v_ob; end if;
  v_cod := v_base;
  while exists (select 1 from "7 - setorizacao".intervencoes_pontuais where id = v_cod) loop
    v_n := v_n + 1; v_cod := v_base || '-' || v_n;
  end loop;
  insert into "7 - setorizacao".intervencoes_pontuais
    (id, projeto, cidade, dmc, tipo, dn, coordenada_x, coordenada_y, criado_em, geom, vrp_cd_no_agua, vrp_iv_gid)
  values (v_cod, 'Instalação de controlador · ' || v_nome, case v_cons when 'ZA0200' then 'Betim' when 'ZA1004' then 'Contagem' end,
          v_dmc, 'Controlador de VRP', v_dn, ST_X(v_geom), ST_Y(v_geom), now(), v_geom, p_cd_no_agua, p_vrp_iv)
  returning gid into v_gid;
  return jsonb_build_object('ok', true, 'kind', 'ponto', 'gid', v_gid, 'id', v_cod);
end $$;

-- 11) travas nas RPCs do pipeline (corpo inteiro; só as linhas marcadas mudaram)
CREATE OR REPLACE FUNCTION public.app_proj_etapa_enviar(p_kind text, p_gid bigint, p_chave text, p_valor text DEFAULT NULL::text, p_folha text DEFAULT NULL::text, p_nome text DEFAULT NULL::text, p_path text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_id uuid := auth.uid(); v_tipo text; m record; it jsonb; v_old text; v_valor text := p_valor; v_troca boolean;
begin
  if v_id is null then raise exception 'nao autenticado'; end if;
  select tipo into v_tipo from "13 - projetos_obra".vw_iv where kind = p_kind and gid = p_gid;
  if v_tipo is null then raise exception 'intervenção não encontrada'; end if;
  select * into m from "13 - projetos_obra".etapa_modelo where tipo = v_tipo and chave = p_chave;
  if not found or m.natureza not in ('doc','link','os') then raise exception 'etapa inválida'; end if;
  if p_chave = 'ctrl_cadastro' then raise exception 'preencha o cadastro do controlador (modelo, nº de série e componentes)'; end if;   -- só por app_proj_ctrl_comissionar
  v_troca := m.natureza = 'doc';
  if not "13 - projetos_obra".proj_ator_pode(v_id, m.ator) then
    raise exception 'sem permissão (%)', case m.ator when 'eng' then 'Projetos · Engenharia' when 'qual' then 'Qualidade' else 'responsáveis de obras' end;
  end if;
  select x into it from jsonb_array_elements("13 - projetos_obra".proj_calc(p_kind, p_gid)->'itens') x where x->>'chave' = p_chave;
  if not (it->>'ativo')::boolean then raise exception 'esta etapa está fora do escopo'; end if;
  if not v_troca and not (it->>'aberta')::boolean then raise exception 'esta etapa ainda não foi liberada'; end if;
  if not v_troca and exists (select 1 from "13 - projetos_obra".intervencao_etapa e join "13 - projetos_obra".etapa_modelo a
               on a.tipo = v_tipo and a.chave = e.chave and a.natureza = 'aprovacao' and a.aprova = p_chave
             where e.kind = p_kind and e.gid = p_gid and e.status = 'aprovado') then
    raise exception 'já aprovado pela Qualidade — não pode ser trocado'; end if;
  if m.natureza = 'doc' then
    if nullif(btrim(p_path), '') is null then raise exception 'anexe o arquivo'; end if;
    if m.pede_folha and coalesce(p_folha, '') not in ('A0','A1','A2','A3','A4') then raise exception 'escolha o tamanho da folha (A0 a A4)'; end if;
    if p_chave = 'as_built' then
      v_valor := "13 - projetos_obra".proj_metragem_norm(p_valor);
      if v_valor is null then raise exception 'informe a metragem do as built (m)'; end if;
    else
      v_valor := null;
    end if;
    select path into v_old from "13 - projetos_obra".intervencao_documento where kind = p_kind and gid = p_gid and tipo = p_chave;
    insert into "13 - projetos_obra".intervencao_documento (kind, gid, tipo, nome, path, folha, atualizado_por)
    values (p_kind, p_gid, p_chave, p_nome, p_path, case when m.pede_folha then p_folha end, v_id)
    on conflict (kind, gid, tipo) do update set nome = excluded.nome, path = excluded.path, folha = excluded.folha,
      atualizado_em = now(), atualizado_por = v_id;
  elsif m.natureza = 'link' then
    v_valor := btrim(coalesce(p_valor, ''));
    if v_valor !~* '^https://\S+$' then raise exception 'informe o link completo (https://…)'; end if;
  elsif p_chave = 'protocolo_cemig' then   -- Controlador de VRP: protocolo da CEMIG pode ter letras/traço
    v_valor := btrim(coalesce(p_valor, ''));
    if length(v_valor) < 3 then raise exception 'informe o nº do protocolo da CEMIG'; end if;
  else
    v_valor := regexp_replace(coalesce(p_valor, ''), '\D', '', 'g');
    if v_valor = '' then raise exception 'informe o número da OS SIGOS'; end if;
  end if;
  perform "13 - projetos_obra".proj_etapa_envio(p_kind, p_gid, v_tipo, p_chave, v_id, v_valor,
    case when m.pede_folha then p_folha end, case when m.natureza = 'doc' then p_path end, case when m.natureza = 'doc' then p_nome end);
  perform "13 - projetos_obra".proj_fase_sync(p_kind, p_gid);
  return jsonb_build_object('ok', true, 'old_path', case when v_old is distinct from p_path then v_old end,
    'pipeline', "13 - projetos_obra".proj_calc(p_kind, p_gid) - 'itens');
end $function$;

CREATE OR REPLACE FUNCTION public.app_proj_etapa_escopo(p_kind text, p_gid bigint, p_chave text, p_ativo boolean, p_justificativa text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_id uuid := auth.uid(); v_tipo text; m record; v_nome text; v_tem_aprov boolean;
begin
  if v_id is null then raise exception 'nao autenticado'; end if;
  if not "13 - projetos_obra".proj_eng_pode(v_id) then raise exception 'sem permissão (Projetos · Engenharia)'; end if;
  if p_ativo is null then raise exception 'informe se a etapa fica no escopo'; end if;
  select tipo into v_tipo from "13 - projetos_obra".vw_iv where kind = p_kind and gid = p_gid;
  if v_tipo is null then raise exception 'intervenção não encontrada'; end if;
  select * into m from "13 - projetos_obra".etapa_modelo where tipo = v_tipo and chave = p_chave;
  if not found or m.natureza not in ('doc','link','os') then raise exception 'esta etapa não tem "No escopo?" (a aprovação acompanha o documento)'; end if;
  if p_chave = 'ctrl_cadastro' and not p_ativo then raise exception 'o cadastro do controlador é obrigatório (passagem para a operação)'; end if;
  if exists (select 1 from "13 - projetos_obra".intervencao_estado where kind = p_kind and gid = p_gid and locked) then
    raise exception 'reabra a configuração para mudar o escopo'; end if;
  if not p_ativo then
    if exists (select 1 from "13 - projetos_obra".intervencao_etapa where kind = p_kind and gid = p_gid and chave = p_chave and status <> 'pendente')
       or exists (select 1 from "13 - projetos_obra".intervencao_etapa_evento where kind = p_kind and gid = p_gid and chave = p_chave
                  and evento in ('enviado','aprovado','reprovado','legado')) then
      raise exception 'etapa com histórico não sai do escopo'; end if;
    v_tem_aprov := exists (select 1 from "13 - projetos_obra".etapa_modelo a where a.tipo = v_tipo and a.natureza = 'aprovacao' and a.aprova = p_chave);
    if v_tem_aprov and length(coalesce(btrim(p_justificativa), '')) < 5 then
      raise exception 'escreva a justificativa para tirar este documento do escopo (ela aparece para a Qualidade)'; end if;
  end if;
  select coalesce(nome, email) into v_nome from public.perfil where id = v_id;
  insert into "13 - projetos_obra".intervencao_etapa (kind, gid, chave, ativo, justificativa, por_uuid, por_nome)
  values (p_kind, p_gid, p_chave, p_ativo, case when p_ativo then null else btrim(p_justificativa) end, v_id, v_nome)
  on conflict (kind, gid, chave) do update set ativo = excluded.ativo, justificativa = excluded.justificativa,
    por_uuid = excluded.por_uuid, por_nome = excluded.por_nome, atualizado_em = now();
  insert into "13 - projetos_obra".intervencao_etapa_evento (kind, gid, chave, evento, ativo, comentario, por_uuid, por_nome)
  values (p_kind, p_gid, p_chave, 'escopo', p_ativo, case when p_ativo then null else btrim(p_justificativa) end, v_id, v_nome);
  return "13 - projetos_obra".proj_calc(p_kind, p_gid) - 'itens';
end $function$;

CREATE OR REPLACE FUNCTION public.app_proj_intervencao_excluir(p_kind text, p_gid bigint)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', '13 - projetos_obra'
AS $function$
declare v_id uuid := auth.uid(); v_email text; v_est jsonb; v_docs jsonb; v_etapas jsonb; v_paths text[]; v_tab text; v_n int; v_ram jsonb;
begin
  if v_id is null then raise exception 'nao autenticado'; end if;
  select coalesce(email, v_id::text) into v_email from public.perfil where id=v_id and (funcao='admin' or coalesce(proj_sup_acesso,false));
  if not found then raise exception 'sem permissão'; end if;
  if p_kind not in ('ponto','linha') then raise exception 'kind inválido'; end if;
  if p_kind = 'ponto' and exists (select 1 from "7 - setorizacao".intervencoes_pontuais where vrp_iv_gid = p_gid) then
    raise exception 'Esta VRP tem um controlador de VRP ligado — exclua o controlador antes';
  end if;
  if p_kind = 'ponto' and exists (select 1 from "8 - coleta_campo".vrp_controlador_vinculo where vrp_iv_gid = p_gid and fim is null) then
    raise exception 'Esta VRP tem um controlador em operação';
  end if;
  if p_kind = 'ponto' and exists (select 1 from "8 - coleta_campo".vrp_controlador where origem_kind = 'ponto' and origem_gid = p_gid) then
    raise exception 'O controlador desta obra já foi cadastrado — a obra não pode ser excluída';
  end if;
  v_tab := case p_kind when 'ponto' then 'intervencoes_pontuais' else 'intervencoes_lineares' end;

  if exists (select 1 from "13 - projetos_obra".intervencao_avanco where kind=p_kind and gid=p_gid)
     or exists (select 1 from "13 - projetos_obra".intervencao_estado where kind=p_kind and gid=p_gid
                and jsonb_path_exists(arv, '$.** ? ((@.k == "%" && @.p > 0) || (@.k == "m" && @.exec > 0))')) then
    raise exception 'Intervenção com avanço lançado não pode ser excluída';
  end if;
  if exists (select 1 from "13 - projetos_obra".intervencao_documento where kind=p_kind and gid=p_gid
             and tipo not in ('executivo','mapeamento','plano_furo','outro')) then
    raise exception 'Intervenção com documento de execução anexado não pode ser excluída — remova o anexo antes';
  end if;
  if exists (select 1 from "13 - projetos_obra".intervencao_etapa_evento where kind=p_kind and gid=p_gid and evento in ('aprovado','reprovado')) then
    raise exception 'Intervenção com documento já avaliado pela Qualidade não pode ser excluída';
  end if;

  if exists (select 1 from "13 - projetos_obra".ramal_etapa e join "13 - projetos_obra".ramal r on r.id = e.ramal_id where r.kind=p_kind and r.gid=p_gid) then
    raise exception 'Intervenção com ramal executado não pode ser excluída';
  end if;

  select to_jsonb(e) into v_est from "13 - projetos_obra".intervencao_estado e where kind=p_kind and gid=p_gid;
  select coalesce(jsonb_agg(to_jsonb(d)),'[]'::jsonb), coalesce(array_agg(d.path) filter (where d.path is not null), '{}')
    into v_docs, v_paths from "13 - projetos_obra".intervencao_documento d where kind=p_kind and gid=p_gid;
  select coalesce(jsonb_agg(to_jsonb(t)),'[]'::jsonb) into v_etapas from "13 - projetos_obra".intervencao_etapa t where kind=p_kind and gid=p_gid;

  select coalesce(jsonb_agg(to_jsonb(r)),'[]'::jsonb) into v_ram from "13 - projetos_obra".ramal r where r.kind=p_kind and r.gid=p_gid;

  if p_kind='ponto' then delete from "7 - setorizacao".intervencoes_pontuais where gid=p_gid;
  else delete from "7 - setorizacao".intervencoes_lineares where gid=p_gid; end if;
  get diagnostics v_n = row_count;
  if v_n=0 then raise exception 'Intervenção não encontrada'; end if;

  delete from "13 - projetos_obra".intervencao_documento where kind=p_kind and gid=p_gid;
  delete from "13 - projetos_obra".intervencao_etapa where kind=p_kind and gid=p_gid;
  delete from "13 - projetos_obra".ramal where kind=p_kind and gid=p_gid;
  delete from "13 - projetos_obra".intervencao_estado where kind=p_kind and gid=p_gid;

  insert into "7 - setorizacao".intervencoes_audit(tabela,operacao,gid,dados_anteriores,alterado_por)
  values (v_tab, 'EXCLUSAO_APP', p_gid, jsonb_build_object('estado',v_est,'documentos',v_docs,'etapas',v_etapas,'ramais',v_ram,'excluido_por',v_id), v_email);

  return jsonb_build_object('ok',true,'paths',to_jsonb(v_paths));
end $function$;
