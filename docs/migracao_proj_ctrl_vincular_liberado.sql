-- Controlador de VRP: obra criada pelo Vincular já nasce configurada e liberada — 2026-12-18
-- app_proj_ctrl_criar ganha p_arv (árvore padrão do tipo, montada pela tela a partir de PJ_ARV.ctrl_vrp): grava o estado
-- travado/liberado e o evento 'liberado' no mesmo passo, sem passar pela Configuração. Quem vincula continua sendo a Gestão
-- de VRPs ou a Engenharia. Sem p_arv a função se comporta como antes (obra em configuração).
drop function if exists public.app_proj_ctrl_criar(text, bigint);
CREATE OR REPLACE FUNCTION public.app_proj_ctrl_criar(p_cd_no_agua text DEFAULT NULL::text, p_vrp_iv bigint DEFAULT NULL::bigint, p_arv jsonb DEFAULT NULL::jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'extensions'
AS $function$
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
  -- já nasce configurada e liberada (decisão do usuário 18/12): árvore padrão do tipo vinda da tela + evento 'liberado'
  if p_arv is not null then
    if jsonb_typeof(p_arv) <> 'array' or jsonb_array_length(p_arv) = 0 then raise exception 'árvore da obra inválida'; end if;
    select coalesce(nome, email) into v_nome from public.perfil where id = v_id;
    insert into "13 - projetos_obra".intervencao_estado (kind, gid, arv, locked, status, atualizado_por, liberado_em)
    values ('ponto', v_gid, p_arv, true, 'new', v_id, now());
    insert into "13 - projetos_obra".intervencao_etapa_evento (kind, gid, evento, por_uuid, por_nome)
    values ('ponto', v_gid, 'liberado', v_id, v_nome);
  end if;
  return jsonb_build_object('ok', true, 'kind', 'ponto', 'gid', v_gid, 'id', v_cod, 'liberada', p_arv is not null);
end $function$;

revoke all on function public.app_proj_ctrl_criar(text, bigint, jsonb) from public, anon;
grant execute on function public.app_proj_ctrl_criar(text, bigint, jsonb) to authenticated;
