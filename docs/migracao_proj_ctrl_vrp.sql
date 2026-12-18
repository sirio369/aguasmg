-- Projetos · novo tipo de intervenção "Controlador de VRP" (2026-12-18)
-- Sempre ligado a uma VRP que já existe: do cadastro ("2 - infra_agua".vrps, pelo cd_no_agua) ou de uma intervenção
-- "Instalação de VRP" que ainda não entrou no cadastro (pelo gid). Nasce pela tela "Novo controlador de VRP" (Gestão Interna ›
-- Serviços técnicos › Gestão de VRPs; quem tem a Gestão de VRPs — vrp_pode_gestao — ou a Engenharia),
-- nunca pela importação de .gpkg. No máximo 1 controlador por VRP (índices únicos abaixo).
-- Etapas: sem Projeto Executivo nem aprovações da Qualidade. Pré-obra = Protocolo CEMIG (nº, obrigatório como a OS),
-- OS SIGOS, Liberação TransCon/Transbetim (alvara) e GASMIG (No escopo? / Não se aplica). Execução = 9 etapas em %.
-- Encerramento = só o Databook (PDF, sem folha).

-- 1. vínculo com a VRP (só nas linhas do tipo 'Controlador de VRP')
alter table "7 - setorizacao".intervencoes_pontuais
  add column if not exists vrp_cd_no_agua text,      -- VRP do cadastro ("2 - infra_agua".vrps.cd_no_agua)
  add column if not exists vrp_iv_gid     bigint;    -- VRP de uma intervenção "Instalação de VRP" fora do cadastro
create unique index if not exists intervencoes_pontuais_ctrl_cd_uq on "7 - setorizacao".intervencoes_pontuais (vrp_cd_no_agua)
  where vrp_cd_no_agua is not null;
create unique index if not exists intervencoes_pontuais_ctrl_iv_uq on "7 - setorizacao".intervencoes_pontuais (vrp_iv_gid)
  where vrp_iv_gid is not null;

-- 2. tipo do pipeline: 'ctrl_vrp' (antes de 'vrp', que pegava tudo o que não era registro/macro)
create or replace view "13 - projetos_obra".vw_iv as
 SELECT 'ponto'::text AS kind,
    intervencoes_pontuais.gid,
    intervencoes_pontuais.id,
    intervencoes_pontuais.projeto,
    intervencoes_pontuais.cidade,
    intervencoes_pontuais.dmc,
    intervencoes_pontuais.tipo AS tipo_origem,
        CASE
            WHEN (intervencoes_pontuais.tipo ~~* 'controlador%'::text) THEN 'ctrl_vrp'::text
            WHEN (intervencoes_pontuais.tipo ~~* 'vrp'::text) THEN 'vrp'::text
            WHEN (intervencoes_pontuais.tipo ~~* ANY (ARRAY['valvula'::text, 'válvula'::text, 'registro'::text])) THEN 'registro'::text
            WHEN (intervencoes_pontuais.tipo ~~* 'macromedidor'::text) THEN 'macro'::text
            ELSE 'vrp'::text
        END AS tipo,
        CASE
            WHEN (intervencoes_pontuais.cidade ~~* 'BETIM%'::text) THEN 'ZA0200'::text
            WHEN (intervencoes_pontuais.cidade ~~* 'CONTAGEM%'::text) THEN 'ZA1004'::text
            ELSE NULL::text
        END AS consorcio
   FROM "7 - setorizacao".intervencoes_pontuais
UNION ALL
 SELECT 'linha'::text AS kind,
    intervencoes_lineares.gid,
    intervencoes_lineares.id,
    intervencoes_lineares.projeto,
    intervencoes_lineares.cidade,
    intervencoes_lineares.dmc,
    intervencoes_lineares.tipo AS tipo_origem,
        CASE
            WHEN (((COALESCE(intervencoes_lineares.tipo, ''::text) || ' '::text) || COALESCE(intervencoes_lineares.layer_dwg, ''::text)) ~* 'HDD'::text) THEN 'hdd'::text
            ELSE 'vca'::text
        END AS tipo,
        CASE
            WHEN (intervencoes_lineares.cidade ~~* 'BETIM%'::text) THEN 'ZA0200'::text
            WHEN (intervencoes_lineares.cidade ~~* 'CONTAGEM%'::text) THEN 'ZA1004'::text
            ELSE NULL::text
        END AS consorcio
   FROM "7 - setorizacao".intervencoes_lineares;

-- 3. etapas do tipo
alter table "13 - projetos_obra".etapa_modelo drop constraint if exists etapa_modelo_tipo_check;
alter table "13 - projetos_obra".etapa_modelo add constraint etapa_modelo_tipo_check
  check (tipo = any (array['hdd','vca','vrp','registro','macro','ctrl_vrp']));

insert into "13 - projetos_obra".etapa_modelo
  (tipo, chave, fase, ordem, nome, ator, natureza, aprova, aliases, pede_folha, padrao_ativo, prazo_aten, prazo_atraso)
values
  ('ctrl_vrp','protocolo_cemig',   3,205,'Protocolo CEMIG','obra','os',null,'{}',false,true,3,5),
  ('ctrl_vrp','alvara',            3,220,'Liberação TransCon / Transbetim','obra','doc',null,'{"Autorização de Intervenção de Via"}',false,true,null,null),
  ('ctrl_vrp','lib_gasmig',        3,230,'Liberação GASMIG','obra','doc',null,'{}',false,true,null,null),
  ('ctrl_vrp','os_sigos',          3,260,'OS SIGOS','obra','os',null,'{}',false,true,3,5),
  ('ctrl_vrp','av_vala',           4,310,'Corte de pavimento e abertura de vala','obra','avanco',null,'{}',false,true,null,null),
  ('ctrl_vrp','av_eletroduto',     4,320,'Eletroduto, caixa de solenoides na VRP e conexão VRP–controlador','obra','avanco',null,'{}',false,true,null,null),
  ('ctrl_vrp','av_reaterro_recomp',4,330,'Reaterro e recomposição do pavimento','obra','avanco',null,'{}',false,true,null,null),
  ('ctrl_vrp','av_montagem',       4,340,'Montagem hidráulica – esperas para as mangueiras da solenoide','obra','avanco',null,'{}',false,true,null,null),
  ('ctrl_vrp','av_poste',          4,350,'Implantação de poste para o padrão','obra','avanco',null,'{}',false,true,null,null),
  ('ctrl_vrp','av_painel',         4,360,'Instalação do painel/padrão no poste','obra','avanco',null,'{}',false,true,null,null),
  ('ctrl_vrp','av_energia',        4,370,'Energia ligada pela CEMIG','obra','avanco',null,'{}',false,true,null,null),
  ('ctrl_vrp','av_comissionamento',4,380,'Comissionamento em campo','obra','avanco',null,'{}',false,true,null,null),
  ('ctrl_vrp','av_elipse',         4,390,'Dados chegando no supervisório Elipse','obra','avanco',null,'{}',false,true,null,null),
  ('ctrl_vrp','databook',          5,510,'Databook','obra','doc',null,'{}',false,true,5,10)
on conflict (tipo, chave) do update set fase = excluded.fase, ordem = excluded.ordem, nome = excluded.nome, ator = excluded.ator,
  natureza = excluded.natureza, aprova = excluded.aprova, aliases = excluded.aliases, pede_folha = excluded.pede_folha,
  padrao_ativo = excluded.padrao_ativo, prazo_aten = excluded.prazo_aten, prazo_atraso = excluded.prazo_atraso;

-- 4. VRPs que podem receber controlador (tela "Novo controlador de VRP")
-- cadastro + intervenções "Instalação de VRP" sem VRP do cadastro a até 10 m. Cada uma diz se já tem controlador.
create or replace function public.app_proj_ctrl_vrps(p_consorcio text default null)
returns jsonb language plpgsql stable security definer set search_path to 'public', 'extensions' as $$
declare v_id uuid := auth.uid();
begin
  if v_id is null then raise exception 'nao autenticado'; end if;
  if not ("13 - projetos_obra".proj_eng_pode(v_id) or public.vrp_pode_gestao()) then raise exception 'sem permissão (Gestão de VRPs ou Projetos · Engenharia)'; end if;
  return coalesce((select jsonb_agg(x order by x->>'consorcio', x->>'origem', x->>'nome') from (
    select jsonb_build_object('origem','cadastro','cd_no_agua',v.cd_no_agua,'iv_gid',null,
             'nome',coalesce(nullif(btrim(v.num_vrp),''),v.cd_no_agua),'consorcio',v.consorcio,
             'dn',v.diametro,'pres_saida',v.pres_saida,'pres_max',v.pres_max,'atuacao',v.atuacao,
             'dmc',(select d.codigo_dmc from "7 - setorizacao".dmc d where coalesce(d.ativo,true) and d.consorcio = v.consorcio
                      and ST_Intersects(d.geom, v.geom) limit 1),
             'lat',ST_Y(ST_Transform(v.geom,4326)),'lon',ST_X(ST_Transform(v.geom,4326)),
             'ctrl',(select jsonb_build_object('gid',c.gid,'id',c.id,'status',k->>'status','pct',k->'exec_pct')
                       from "7 - setorizacao".intervencoes_pontuais c
                       cross join lateral (select "13 - projetos_obra".proj_calc('ponto', c.gid) - 'itens' k) kk
                      where c.vrp_cd_no_agua = v.cd_no_agua)) x
      from "2 - infra_agua".vrps v
     where v.geom is not null and coalesce(btrim(v.cd_no_agua),'') <> ''
       and (p_consorcio is null or v.consorcio = p_consorcio)
    union all
    select jsonb_build_object('origem','obra','cd_no_agua',null,'iv_gid',i.gid,
             'nome',coalesce(nullif(btrim(i.id),''),i.projeto,'#'||i.gid),'consorcio',i.cons,
             'dn',i.dn,'pres_saida',null,'pres_max',null,'atuacao',null,'dmc',i.dmc,
             'lat',ST_Y(ST_Transform(i.geom,4326)),'lon',ST_X(ST_Transform(i.geom,4326)),
             'ctrl',(select jsonb_build_object('gid',c.gid,'id',c.id,'status',k->>'status','pct',k->'exec_pct')
                       from "7 - setorizacao".intervencoes_pontuais c
                       cross join lateral (select "13 - projetos_obra".proj_calc('ponto', c.gid) - 'itens' k) kk
                      where c.vrp_iv_gid = i.gid))
      from (select p.*, case when p.cidade ilike 'BETIM%' then 'ZA0200' when p.cidade ilike 'CONTAGEM%' then 'ZA1004' end cons
              from "7 - setorizacao".intervencoes_pontuais p where p.tipo ~~* 'vrp' and p.geom is not null) i
     where (p_consorcio is null or i.cons = p_consorcio)
       and not exists (select 1 from "2 - infra_agua".vrps v where v.geom is not null and ST_DWithin(v.geom, i.geom, 10))
  ) s(x)), '[]'::jsonb);
end $$;

-- 5. cria o controlador ligado à VRP escolhida (um dos dois parâmetros)
create or replace function public.app_proj_ctrl_criar(p_cd_no_agua text default null, p_vrp_iv bigint default null)
returns jsonb language plpgsql security definer set search_path to 'public', 'extensions' as $$
declare v_id uuid := auth.uid(); v_nome text; v_cons text; v_dn numeric; v_dmc text; v_geom geometry; v_cod text; v_gid bigint;
begin
  if v_id is null then raise exception 'nao autenticado'; end if;
  if not ("13 - projetos_obra".proj_eng_pode(v_id) or public.vrp_pode_gestao()) then raise exception 'sem permissão (Gestão de VRPs ou Projetos · Engenharia)'; end if;
  p_cd_no_agua := nullif(btrim(p_cd_no_agua), '');
  if (p_cd_no_agua is null) = (p_vrp_iv is null) then raise exception 'escolha uma VRP'; end if;
  if p_cd_no_agua is not null then
    select coalesce(nullif(btrim(num_vrp),''), cd_no_agua), consorcio, diametro, geom into v_nome, v_cons, v_dn, v_geom
      from "2 - infra_agua".vrps where cd_no_agua = p_cd_no_agua and geom is not null limit 1;
    if v_geom is null then raise exception 'VRP não encontrada no cadastro'; end if;
    if exists (select 1 from "7 - setorizacao".intervencoes_pontuais where vrp_cd_no_agua = p_cd_no_agua) then
      raise exception 'esta VRP já tem controlador'; end if;
    v_cod := 'CTRL-' || p_cd_no_agua;
    select d.codigo_dmc into v_dmc from "7 - setorizacao".dmc d
     where coalesce(d.ativo,true) and d.consorcio = v_cons and ST_Intersects(d.geom, v_geom) limit 1;
  else
    select coalesce(nullif(btrim(id),''), projeto, '#'||gid),
           case when cidade ilike 'BETIM%' then 'ZA0200' when cidade ilike 'CONTAGEM%' then 'ZA1004' end, dn, dmc, geom
      into v_nome, v_cons, v_dn, v_dmc, v_geom
      from "7 - setorizacao".intervencoes_pontuais where gid = p_vrp_iv and tipo ~~* 'vrp';
    if v_geom is null then raise exception 'intervenção de VRP não encontrada'; end if;
    if exists (select 1 from "7 - setorizacao".intervencoes_pontuais where vrp_iv_gid = p_vrp_iv) then
      raise exception 'esta VRP já tem controlador'; end if;
    v_cod := 'CTRL-' || v_nome;
  end if;
  if exists (select 1 from "7 - setorizacao".intervencoes_pontuais where id = v_cod) then v_cod := v_cod || '-' || coalesce(p_cd_no_agua, p_vrp_iv::text); end if;
  begin
    insert into "7 - setorizacao".intervencoes_pontuais
      (id, projeto, cidade, dmc, tipo, dn, coordenada_x, coordenada_y, criado_em, geom, vrp_cd_no_agua, vrp_iv_gid)
    values (v_cod, 'Controlador de VRP · ' || v_nome, case v_cons when 'ZA0200' then 'Betim' when 'ZA1004' then 'Contagem' end,
            v_dmc, 'Controlador de VRP', v_dn, ST_X(v_geom), ST_Y(v_geom), now(), v_geom, p_cd_no_agua, p_vrp_iv)
    returning gid into v_gid;
  exception when unique_violation then raise exception 'esta VRP já tem controlador';
  end;
  return jsonb_build_object('ok', true, 'kind', 'ponto', 'gid', v_gid, 'id', v_cod);
end $$;

revoke all on function public.app_proj_ctrl_vrps(text), public.app_proj_ctrl_criar(text, bigint) from public, anon;
grant execute on function public.app_proj_ctrl_vrps(text), public.app_proj_ctrl_criar(text, bigint) to authenticated;

-- 6. BI Produção: nome do tipo novo
create or replace view "17 - sigos".bi_producao_redes as
 SELECT a.id,
    ((a.ts AT TIME ZONE 'America/Sao_Paulo'::text))::date AS "Data",
    a.iv_local AS "Intervencao",
    a.iv_cod AS "Codigo",
    a.consorcio AS "Consorcio",
        CASE a.tipo
            WHEN 'rede_hdd'::text THEN 'Rede HDD'::text
            WHEN 'rede_vca'::text THEN 'Rede VCA'::text
            WHEN 'vrp_impl'::text THEN 'Instalação de VRP'::text
            WHEN 'macro_impl'::text THEN 'Instalação de macromedidor'::text
            WHEN 'valvula'::text THEN 'Instalação de registro'::text
            WHEN 'ctrl_vrp'::text THEN 'Controlador de VRP'::text
            ELSE a.tipo
        END AS "Tipo",
    COALESCE(m.nome, a.atividade) AS "Atividade",
    a.sub AS "Subatividade",
    abs(a.valor) AS "Avanco",
    a.unidade AS "Unidade",
    COALESCE(a.obs, ''::text) AS "Observacao",
    COALESCE(a.equipe, a.autor_nome, ''::text) AS "Equipe"
   FROM ("13 - projetos_obra".intervencao_avanco a
     LEFT JOIN "13 - projetos_obra".etapa_modelo m ON (((m.chave = a.etapa) AND (m.tipo =
        CASE a.tipo
            WHEN 'rede_hdd'::text THEN 'hdd'::text
            WHEN 'rede_vca'::text THEN 'vca'::text
            WHEN 'vrp_impl'::text THEN 'vrp'::text
            WHEN 'valvula'::text THEN 'registro'::text
            WHEN 'macro_impl'::text THEN 'macro'::text
            WHEN 'ctrl_vrp'::text THEN 'ctrl_vrp'::text
            ELSE NULL::text
        END))));

-- 7. RPCs existentes ajustadas (corpo completo abaixo):
--    app_proj_etapa_enviar      — Protocolo CEMIG guarda o texto (a OS SIGOS segue só com dígitos)
--    app_proj_intervencao_importar — o .gpkg não sobrescreve um controlador (id CTRL-…)
--    app_proj_intervencoes      — devolve vrp_cd / vrp_iv nos pontos
--    app_proj_intervencao_excluir — não exclui Instalação de VRP que tenha controlador ligado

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

CREATE OR REPLACE FUNCTION public.app_proj_intervencao_importar(p_rows jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare e jsonb; v_id text; v_dmc text; n_ins int:=0; n_upd int:=0; n_mant int:=0; v_erros jsonb := '[]'::jsonb;
  v_geom geometry; v_gt text; v_tipo text; v_gid bigint; v_tipo_old text; v_lock boolean;
begin
  if auth.uid() is null then raise exception 'nao autenticado'; end if;
  if not "13 - projetos_obra".proj_eng_pode(auth.uid()) then raise exception 'sem permissão (Projetos · Engenharia)'; end if;
  for e in select * from jsonb_array_elements(p_rows) loop
    if coalesce(e->>'wkt','')='' then continue; end if;
    v_id := nullif(btrim(e->>'id'),'');
    begin
      v_geom := ST_GeomFromText(e->>'wkt',31983);
    exception when others then
      v_erros := v_erros || jsonb_build_object('id',v_id,'erro','geometria inválida'); continue;
    end;
    v_gt := upper(GeometryType(v_geom));
    v_dmc := nullif(regexp_replace(upper(coalesce(e->>'dmc','')), '_', '-', 'g'), '');  -- normaliza DMC_06 -> DMC-06
    if v_gt = 'POINT' then
      v_tipo := case lower(btrim(coalesce(e->>'tipo',''))) when 'vrp' then 'VRP' when 'macromedidor' then 'Macromedidor'
                  when 'registro' then 'Registro' when 'valvula' then 'Registro' when 'válvula' then 'Registro' end;
      if v_tipo is null then
        v_erros := v_erros || jsonb_build_object('id',v_id,'erro','tipo do ponto obrigatório: VRP, Macromedidor ou Registro'); continue;
      end if;
      select gid, tipo into v_gid, v_tipo_old from "7 - setorizacao".intervencoes_pontuais where v_id is not null and id=v_id limit 1;
      if v_gid is not null and v_tipo_old ~~* 'controlador%' then   -- controlador de VRP nasce e muda só pela tela própria
        v_erros := v_erros || jsonb_build_object('id',v_id,'erro','id de um controlador de VRP — não é alterado pela importação'); continue;
      end if;
      if v_gid is not null then
        select coalesce(locked,false) into v_lock from "13 - projetos_obra".intervencao_estado where kind='ponto' and gid=v_gid;
        if coalesce(v_lock,false) and v_tipo_old is distinct from v_tipo then n_mant := n_mant + 1; end if;
        update "7 - setorizacao".intervencoes_pontuais set
          projeto=e->>'projeto', cidade=e->>'cidade', dmc=v_dmc,
          tipo=case when coalesce(v_lock,false) then tipo else v_tipo end,
          dn=nullif(e->>'dn','')::bigint, tubulacao=e->>'tubulacao',
          codigo_do_documento=e->>'codigo_do_documento', responsavel=e->>'responsavel',
          coordenada_x=ST_X(v_geom), coordenada_y=ST_Y(v_geom), geom=v_geom
        where gid=v_gid;
        n_upd:=n_upd+1;
      else
        insert into "7 - setorizacao".intervencoes_pontuais
          (id, projeto, cidade, dmc, tipo, dn, tubulacao, codigo_do_documento, responsavel, coordenada_x, coordenada_y, criado_em, geom)
        values (v_id, e->>'projeto', e->>'cidade', v_dmc, v_tipo, nullif(e->>'dn','')::bigint, e->>'tubulacao',
          e->>'codigo_do_documento', e->>'responsavel', ST_X(v_geom), ST_Y(v_geom), now(), v_geom);
        n_ins:=n_ins+1;
      end if;
    elsif v_gt = 'LINESTRING' then
      v_tipo := case upper(btrim(coalesce(e->>'tipo',''))) when '' then 'HDD' when 'HDD' then 'HDD' when 'VCA' then 'VCA' end;
      if v_tipo is null then
        v_erros := v_erros || jsonb_build_object('id',v_id,'erro','tipo da linha: HDD ou VCA'); continue;
      end if;
      select gid, tipo into v_gid, v_tipo_old from "7 - setorizacao".intervencoes_lineares where v_id is not null and id=v_id limit 1;
      if v_gid is not null then
        select coalesce(locked,false) into v_lock from "13 - projetos_obra".intervencao_estado where kind='linha' and gid=v_gid;
        if coalesce(v_lock,false) and v_tipo_old is distinct from v_tipo then n_mant := n_mant + 1; end if;
        update "7 - setorizacao".intervencoes_lineares set
          projeto=e->>'projeto', cidade=e->>'cidade', dmc=v_dmc,
          tipo=case when coalesce(v_lock,false) then tipo else v_tipo end,
          dn=nullif(e->>'dn','')::bigint, tubulacao=e->>'tubulacao',
          codigo_do_documento=e->>'codigo_do_documento', responsavel=e->>'responsavel',
          extensao_m=nullif(e->>'extensao_m','')::double precision, geom=v_geom
        where gid=v_gid;
        n_upd:=n_upd+1;
      else
        insert into "7 - setorizacao".intervencoes_lineares
          (id, projeto, cidade, dmc, tipo, dn, tubulacao, codigo_do_documento, responsavel, extensao_m, avanco_percentual, criado_em, geom)
        values (v_id, e->>'projeto', e->>'cidade', v_dmc, v_tipo, nullif(e->>'dn','')::bigint, e->>'tubulacao',
          e->>'codigo_do_documento', e->>'responsavel', nullif(e->>'extensao_m','')::double precision,
          coalesce(nullif(e->>'avanco_percentual','')::double precision,0), now(), v_geom);
        n_ins:=n_ins+1;
      end if;
    else
      v_erros := v_erros || jsonb_build_object('id',v_id,'erro','geometria '||lower(v_gt)||' não suportada (use ponto ou linha simples)');
    end if;
    v_gid := null; v_lock := null; v_tipo_old := null;
  end loop;
  return jsonb_build_object('inseridas',n_ins,'atualizadas',n_upd,'tipo_mantido',n_mant,'erros',v_erros);
end$function$;

CREATE OR REPLACE FUNCTION public.app_proj_intervencoes(p_consorcio text DEFAULT NULL::text, p_tipo text DEFAULT NULL::text, p_dmc text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', '7 - setorizacao', 'extensions'
AS $function$
declare v_id uuid := auth.uid();
begin
  if v_id is null then raise exception 'nao autenticado'; end if;
  return jsonb_build_object(
    'pontos', coalesce((
      select jsonb_build_object('type','FeatureCollection','features', jsonb_agg(jsonb_build_object(
        'type','Feature',
        'geometry', ST_AsGeoJSON(ST_Transform(geom,4326))::jsonb,
        'properties', jsonb_build_object('gid',gid,'id',id,'projeto',projeto,'cidade',cidade,'consorcio',cons,
          'dmc',dmc,'tipo',tipo,'dn',dn,'tubulacao',tubulacao,'codigo',codigo_do_documento,
          'responsavel',responsavel,'avanco',avanco_percentual,
          'vrp_cd',vrp_cd_no_agua,'vrp_iv',vrp_iv_gid,
          'endereco',public.proj_endereco(geom)))))
      from (
        select *, case when cidade ilike 'BETIM%' then 'ZA0200' when cidade ilike 'CONTAGEM%' then 'ZA1004' end cons
        from "7 - setorizacao".intervencoes_pontuais
      ) s
      where geom is not null
        and (p_consorcio is null or cons=p_consorcio)
        and (p_tipo is null or tipo=p_tipo)
        and (p_dmc is null or dmc=p_dmc)
    ), jsonb_build_object('type','FeatureCollection','features',jsonb_build_array())),
    'linhas', coalesce((
      select jsonb_build_object('type','FeatureCollection','features', jsonb_agg(jsonb_build_object(
        'type','Feature',
        'geometry', ST_AsGeoJSON(ST_Transform(geom,4326))::jsonb,
        'properties', jsonb_build_object('gid',gid,'id',id,'projeto',projeto,'cidade',cidade,'consorcio',cons,
          'dmc',dmc,'tipo',tipo,'dn',coalesce(dn,dn_do_layer),'tubulacao',tubulacao,'codigo',codigo_do_documento,
          'responsavel',responsavel,'avanco',avanco_percentual,
          'layer_dwg',layer_dwg,'extensao_m',extensao_m,
          'endereco',public.proj_endereco(geom)))))
      from (
        select *, case when cidade ilike 'BETIM%' then 'ZA0200' when cidade ilike 'CONTAGEM%' then 'ZA1004' end cons
        from "7 - setorizacao".intervencoes_lineares
      ) s
      where geom is not null
        and (p_consorcio is null or cons=p_consorcio or cons is null)
        and (p_tipo is null or tipo=p_tipo or tipo is null)
        and (p_dmc is null or dmc=p_dmc or dmc is null)
    ), jsonb_build_object('type','FeatureCollection','features',jsonb_build_array())),
    'limites', coalesce((
      select jsonb_build_object('type','FeatureCollection','features', jsonb_agg(jsonb_build_object(
        'type','Feature',
        'geometry', ST_AsGeoJSON(ST_Transform(ST_SimplifyPreserveTopology(geom, 30), 4326))::jsonb,
        'properties', jsonb_build_object('consorcio', consorcio, 'nome', no_zona))))
      from "1 - suporte_geografico".limite_za
      where (p_consorcio is null or consorcio=p_consorcio)
    ), jsonb_build_object('type','FeatureCollection','features',jsonb_build_array())),
    'dmcs', coalesce((
      select jsonb_build_object('type','FeatureCollection','features', jsonb_agg(jsonb_build_object(
        'type','Feature',
        'geometry', ST_AsGeoJSON(ST_Transform(ST_SimplifyPreserveTopology(geom, 15), 4326))::jsonb,
        'properties', jsonb_build_object('codigo', codigo_dmc, 'numero', numero_dmc, 'consorcio', consorcio))))
      from "7 - setorizacao".dmc
      where coalesce(ativo,true) and (p_consorcio is null or consorcio=p_consorcio)
    ), jsonb_build_object('type','FeatureCollection','features',jsonb_build_array())),
    'resumo', (
      with p as (select *, case when cidade ilike 'BETIM%' then 'ZA0200' when cidade ilike 'CONTAGEM%' then 'ZA1004' end cons from "7 - setorizacao".intervencoes_pontuais)
      select jsonb_build_object(
        'n_pontos', count(*),
        'n_linhas', (select count(*) from "7 - setorizacao".intervencoes_lineares),
        'por_tipo', (select jsonb_object_agg(tipo,n) from (select tipo,count(*) n from p group by tipo) t),
        'por_cidade', (select jsonb_object_agg(cidade,n) from (select cidade,count(*) n from p group by cidade) t),
        'avanco_medio', round(avg(coalesce(avanco_percentual,0))::numeric,1)
      ) from p
    )
  );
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
