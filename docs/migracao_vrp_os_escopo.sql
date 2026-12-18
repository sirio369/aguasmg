-- Gestão de VRPs: OS com escopo VRP + controlador (OPEX, parte 1) — 2026-12-18
-- A OS continua presa à VRP (vrp_id). O gestor escolhe o que será atendido: 'vrp_ctrl' (VRP + controlador),
-- 'vrp' (só VRP — legado) ou 'ctrl' (só controlador). O controlador vem do vínculo ativo da VRP
-- (vrp_controlador_vinculo pelo cd_no_agua) e a OS guarda o controlador atendido (controlador_id).
-- Substituição do controlador ainda não existe (parte 3): substituição só com escopo 'vrp'.

alter table "8 - coleta_campo".vrp_os
  add column if not exists escopo text not null default 'vrp',
  add column if not exists controlador_id bigint references "8 - coleta_campo".vrp_controlador(id);
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'vrp_os_escopo_ck') then
    alter table "8 - coleta_campo".vrp_os add constraint vrp_os_escopo_ck check (escopo in ('vrp','ctrl','vrp_ctrl'));
  end if;
  if not exists (select 1 from pg_constraint where conname = 'vrp_os_escopo_ctrl_ck') then
    alter table "8 - coleta_campo".vrp_os add constraint vrp_os_escopo_ctrl_ck check (escopo = 'vrp' or controlador_id is not null) not valid;
  end if;
end $$;
create index if not exists vrp_os_controlador_ix on "8 - coleta_campo".vrp_os(controlador_id) where controlador_id is not null;

-- controlador em operação numa VRP do cadastro (null se não houver). Interno, sem grant.
create or replace function public.vrp_ctrl_ativo(p_vrp_id bigint, p_full boolean default false)
returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object('id', c.id, 'codigo', c.codigo, 'fabricante', c.fabricante, 'modelo', c.modelo,
           'n_serie', c.n_serie, 'chip', c.chip, 'desde', w.inicio)
         || case when not p_full then '{}'::jsonb else jsonb_build_object(
           'componentes', (select coalesce(jsonb_agg(jsonb_build_object('tipo', k.tipo, 'tipo_nome', t.nome, 'descricao', k.descricao,
                              'n_serie', k.n_serie, 'origem', k.origem, 'instalado_em', k.instalado_em) order by t.ordem, k.id), '[]'::jsonb)
                             from "8 - coleta_campo".vrp_controlador_componente k
                             join "8 - coleta_campo".ctrl_componente_tipo t on t.chave = k.tipo
                            where k.controlador_id = c.id and k.removido_em is null),
           'trocas', (select coalesce(jsonb_agg(jsonb_build_object('tipo_nome', t.nome, 'descricao', k.descricao, 'n_serie', k.n_serie,
                         'instalado_em', k.instalado_em, 'removido_em', k.removido_em, 'motivo', k.motivo_remocao) order by k.removido_em desc), '[]'::jsonb)
                        from "8 - coleta_campo".vrp_controlador_componente k
                        join "8 - coleta_campo".ctrl_componente_tipo t on t.chave = k.tipo
                       where k.controlador_id = c.id and k.removido_em is not null)) end
    from "2 - infra_agua".vrps v
    join "8 - coleta_campo".vrp_controlador_vinculo w on w.vrp_cd_no_agua = v.cd_no_agua and w.fim is null
    join "8 - coleta_campo".vrp_controlador c on c.id = w.controlador_id
   where v.id = p_vrp_id and v.cd_no_agua is not null
   limit 1
$$;
revoke all on function public.vrp_ctrl_ativo(bigint, boolean) from public, anon, authenticated;

-- painéis que já passaram pela VRP (vínculos encerrados). Interno, sem grant.
create or replace function public.vrp_ctrl_hist(p_vrp_id bigint)
returns jsonb language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(jsonb_build_object('codigo', c.codigo, 'modelo', c.modelo, 'n_serie', c.n_serie,
           'inicio', w.inicio, 'fim', w.fim, 'motivo', w.motivo_fim) order by w.inicio desc), '[]'::jsonb)
    from "2 - infra_agua".vrps v
    join "8 - coleta_campo".vrp_controlador_vinculo w on w.vrp_cd_no_agua = v.cd_no_agua and w.fim is not null
    join "8 - coleta_campo".vrp_controlador c on c.id = w.controlador_id
   where v.id = p_vrp_id and v.cd_no_agua is not null
$$;
revoke all on function public.vrp_ctrl_hist(bigint) from public, anon, authenticated;

-- usado pelo Programar / Gerar OS da pendência para saber se a VRP tem controlador em operação
create or replace function public.app_vrp_ctrl_ativo(p_vrp_id bigint default null, p_pendencia_id uuid default null)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare v_vrp bigint := p_vrp_id;
begin
  if not public.vrp_pode_gestao() then raise exception 'sem permissão'; end if;
  if v_vrp is null and p_pendencia_id is not null then
    select vrp_id into v_vrp from "8 - coleta_campo".vrp_pendencia where id = p_pendencia_id; end if;
  if v_vrp is null then return null; end if;
  return public.vrp_ctrl_ativo(v_vrp, false);
end $$;
revoke all on function public.app_vrp_ctrl_ativo(bigint, uuid) from public, anon;
grant execute on function public.app_vrp_ctrl_ativo(bigint, uuid) to authenticated;

drop function if exists public.app_vrp_os_programar(bigint, uuid, date, text, text);
CREATE OR REPLACE FUNCTION public.app_vrp_os_programar(p_vrp_id bigint, p_atribuido_uuid uuid DEFAULT NULL::uuid, p_data date DEFAULT NULL::date, p_origem text DEFAULT 'preventiva'::text, p_os_sigos text DEFAULT NULL::text, p_escopo text DEFAULT 'vrp'::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'extensions'
AS $function$
declare v_cons text; v_num text; v_cd text; v_dmc text; v_ano int := extract(year from now())::int; v_seq int; v_os text; v_id uuid;
  v_orig text := coalesce(p_origem,'preventiva'); v_sig text := nullif(btrim(p_os_sigos),''); v_esc text; v_ctrl bigint;
begin
  if not public.vrp_pode_gestao() then raise exception 'sem permissão'; end if;
  if v_sig is not null and public.sigos_os_base(v_sig) is null then
    raise exception 'Número da OS SIGOS fora do padrão (14 dígitos, ex.: 00127516560801).'; end if;
  select consorcio,num_vrp,cd_no_agua into v_cons,v_num,v_cd from "2 - infra_agua".vrps where id=p_vrp_id;
  if not found then raise exception 'VRP inexistente'; end if;
  v_esc := coalesce(nullif(btrim(p_escopo),''),'vrp');
  if v_esc not in ('vrp','ctrl','vrp_ctrl') then raise exception 'escopo inválido'; end if;
  if v_esc <> 'vrp' then
    v_ctrl := (public.vrp_ctrl_ativo(p_vrp_id, false)->>'id')::bigint;
    if v_ctrl is null then raise exception 'Esta VRP não tem controlador em operação — programe só a VRP.'; end if;
    if v_orig = 'substituicao' then raise exception 'Substituição do controlador ainda não está disponível — a substituição é só da VRP.'; end if;
  end if;
  if exists(select 1 from "8 - coleta_campo".vrp_os where vrp_id=p_vrp_id and status in ('programada','em_execucao')) then
    raise exception 'Esta VRP já tem uma OS em aberto. Conclua-a antes de programar outra.';
  end if;
  if v_orig <> 'substituicao' and exists(select 1 from "8 - coleta_campo".vrp_pendencia where vrp_id=p_vrp_id and status in ('aberta','em_andamento')) then
    raise exception 'Esta VRP tem pendência em aberto - resolva pela OS corretiva antes de programar outra.';
  end if;
  v_dmc := public.vrp_dmc_de(p_vrp_id);
  insert into "8 - coleta_campo".vrp_os_contador(ano,n) values (v_ano,1)
    on conflict (ano) do update set n="8 - coleta_campo".vrp_os_contador.n+1 returning n into v_seq;
  v_os := 'VRP-OS-'||v_ano||'-'||lpad(v_seq::text,4,'0');
  insert into "8 - coleta_campo".vrp_os(os_numero,os_sigos,vrp_id,consorcio,num_vrp,cd_no_agua,dmc,origem,status,atribuido_uuid,programada_para,aberto_por,
     pendencia_id,escopo,controlador_id)
  values (v_os,v_sig,p_vrp_id,v_cons,v_num,v_cd,v_dmc,v_orig,'programada',p_atribuido_uuid,p_data,auth.uid(),
     case when v_orig='substituicao' then (select id from "8 - coleta_campo".vrp_pendencia where vrp_id=p_vrp_id and tipo='substituicao' and status='aberta' and os_correcao_id is null order by aberta_em limit 1) else null end,v_esc,v_ctrl)
  returning id into v_id;
  if v_orig='substituicao' then
    update "8 - coleta_campo".vrp_pendencia set status='em_andamento', os_correcao_id=v_id
      where vrp_id=p_vrp_id and tipo='substituicao' and status='aberta' and os_correcao_id is null;
  end if;
  return jsonb_build_object('os_id',v_id,'os_numero',v_os,'os_sigos',v_sig,'escopo',v_esc);
end $function$;
revoke all on function public.app_vrp_os_programar(bigint, uuid, date, text, text, text) from public, anon;
grant execute on function public.app_vrp_os_programar(bigint, uuid, date, text, text, text) to authenticated;

drop function if exists public.app_vrp_pendencia_gerar_os(uuid, uuid, date, text, text);
CREATE OR REPLACE FUNCTION public.app_vrp_pendencia_gerar_os(p_pendencia_id uuid, p_atribuido_uuid uuid DEFAULT NULL::uuid, p_data date DEFAULT NULL::date, p_origem text DEFAULT 'corretiva'::text, p_os_sigos text DEFAULT NULL::text, p_escopo text DEFAULT 'vrp'::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'extensions'
AS $function$
declare v record; v_cd text; v_ano int := extract(year from now())::int; v_seq int; v_os text; v_id uuid; v_obs text; v_cnt int; v_orig text;
  v_sig text := nullif(btrim(p_os_sigos),''); v_esc text; v_ctrl bigint;
begin
  if not public.vrp_pode_gestao() then raise exception 'sem permissão'; end if;
  if v_sig is not null and public.sigos_os_base(v_sig) is null then
    raise exception 'Número da OS SIGOS fora do padrão (14 dígitos, ex.: 00127516560801).'; end if;
  v_orig := case when lower(coalesce(p_origem,'')) in ('corretiva','preventiva','substituicao') then lower(p_origem) else 'corretiva' end;
  select * into v from "8 - coleta_campo".vrp_pendencia where id=p_pendencia_id;
  if not found then raise exception 'pendência inexistente'; end if;
  if v.status in ('resolvida','cancelada') then raise exception 'pendência já %', v.status; end if;
  if v.os_correcao_id is not null then raise exception 'pendência já tem OS em andamento'; end if;
  v_esc := coalesce(nullif(btrim(p_escopo),''),'vrp');
  if v_esc not in ('vrp','ctrl','vrp_ctrl') then raise exception 'escopo inválido'; end if;
  if v_esc <> 'vrp' then
    v_ctrl := (public.vrp_ctrl_ativo(v.vrp_id, false)->>'id')::bigint;
    if v_ctrl is null then raise exception 'Esta VRP não tem controlador em operação — programe só a VRP.'; end if;
    if v_orig = 'substituicao' then raise exception 'Substituição do controlador ainda não está disponível — a substituição é só da VRP.'; end if;
  end if;
  select cd_no_agua into v_cd from "2 - infra_agua".vrps where id=v.vrp_id;
  select string_agg(coalesce(nullif(descricao,''),tipo), '; '), count(*) into v_obs, v_cnt
    from "8 - coleta_campo".vrp_pendencia where vrp_id=v.vrp_id and status='aberta' and os_correcao_id is null;
  insert into "8 - coleta_campo".vrp_os_contador(ano,n) values (v_ano,1)
    on conflict (ano) do update set n="8 - coleta_campo".vrp_os_contador.n+1 returning n into v_seq;
  v_os := 'VRP-OS-'||v_ano||'-'||lpad(v_seq::text,4,'0');
  insert into "8 - coleta_campo".vrp_os(os_numero,os_sigos,vrp_id,consorcio,num_vrp,cd_no_agua,dmc,origem,status,atribuido_uuid,programada_para,aberto_por,pendencia_id,obs,escopo,controlador_id)
  values (v_os,v_sig,v.vrp_id,v.consorcio,v.num_vrp,v_cd,v.dmc,v_orig,'programada',p_atribuido_uuid,p_data,auth.uid(),p_pendencia_id,
          initcap(v_orig)||' — resolve '||coalesce(v_cnt,1)||' pendência(s): '||coalesce(v_obs,v.descricao,v.tipo),v_esc,v_ctrl)
  returning id into v_id;
  update "8 - coleta_campo".vrp_pendencia set status='em_andamento', os_correcao_id=v_id
    where vrp_id=v.vrp_id and status='aberta' and os_correcao_id is null;
  return jsonb_build_object('os_id',v_id,'os_numero',v_os,'os_sigos',v_sig,'pendencia_id',p_pendencia_id,'pendencias_cobertas',coalesce(v_cnt,1),'origem',v_orig,'escopo',v_esc);
end $function$;
revoke all on function public.app_vrp_pendencia_gerar_os(uuid, uuid, date, text, text, text) from public, anon;
grant execute on function public.app_vrp_pendencia_gerar_os(uuid, uuid, date, text, text, text) to authenticated;

CREATE OR REPLACE FUNCTION public.app_vrp_os_programaveis(p_consorcio text DEFAULT NULL::text, p_dmc text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'extensions'
AS $function$
begin
  if not public.vrp_pode_gestao() then raise exception 'sem permissão'; end if;
  return coalesce((select jsonb_agg(jsonb_build_object('vrp_id',v.id,'num_vrp',v.num_vrp,'cd_no_agua',v.cd_no_agua,'consorcio',v.consorcio,'dmc',public.vrp_dmc_de(v.id),'ctrl',public.vrp_ctrl_ativo(v.id,false)->>'codigo')
      order by coalesce(v.cd_no_agua,v.num_vrp))
    from "2 - infra_agua".vrps v
    where not exists(select 1 from "8 - coleta_campo".vrp_os o where o.vrp_id=v.id and o.status in ('programada','em_execucao'))
      and not exists(select 1 from "8 - coleta_campo".vrp_pendencia pe where pe.vrp_id=v.id and pe.status in ('aberta','em_andamento'))
      and (p_consorcio is null or v.consorcio=p_consorcio)
      and (p_dmc is null or public.vrp_dmc_de(v.id)=p_dmc)
  ),'[]'::jsonb);
end $function$;

CREATE OR REPLACE FUNCTION public.app_vrp_os_listar(p_consorcio text DEFAULT NULL::text, p_status text DEFAULT NULL::text, p_atribuido uuid DEFAULT NULL::uuid, p_de date DEFAULT NULL::date, p_ate date DEFAULT NULL::date, p_vrp text DEFAULT NULL::text, p_origem text DEFAULT NULL::text, p_dmc text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'extensions'
AS $function$
begin
  if not public.vrp_pode_gestao() then raise exception 'sem permissão'; end if;
  return coalesce((select jsonb_agg(jsonb_build_object(
    'os_id',o.id,'os_numero',o.os_numero,'os_sigos',o.os_sigos,'vrp_id',o.vrp_id,'num_vrp',o.num_vrp,
    'cd_no_agua',coalesce(vr.cd_no_agua,o.cd_no_agua),
    'consorcio',o.consorcio,'dmc',o.dmc,'status',o.status,'origem',o.origem,
    'escopo',o.escopo,'controlador',kc.codigo,
    'programada_para',o.programada_para,'aberto_em',o.aberto_em,'executado_em',o.executado_em,'executor',pr.nome,'atribuido',pa.nome,
    'lat', ST_Y(ST_Transform(coalesce(o.geom,vr.geom),4326)), 'lon', ST_X(ST_Transform(coalesce(o.geom,vr.geom),4326)))
    order by coalesce(o.executado_em,o.aberto_em) desc)
   from "8 - coleta_campo".vrp_os o
   left join public.perfil pr on pr.id=o.executado_por
   left join public.perfil pa on pa.id=o.atribuido_uuid
   left join "2 - infra_agua".vrps vr on vr.id=o.vrp_id
   left join "8 - coleta_campo".vrp_controlador kc on kc.id=o.controlador_id
   where (p_consorcio is null or o.consorcio=p_consorcio) and (p_status is null or o.status=p_status)
     and (p_atribuido is null or o.atribuido_uuid=p_atribuido)
     and (p_de is null or coalesce(o.executado_em,o.aberto_em)::date >= p_de)
     and (p_ate is null or coalesce(o.executado_em,o.aberto_em)::date <= p_ate)
     and (p_vrp is null or o.num_vrp=p_vrp or coalesce(vr.cd_no_agua,o.cd_no_agua)=p_vrp) and (p_origem is null or o.origem=p_origem)
     and (p_dmc is null or o.dmc=p_dmc)
  ),'[]'::jsonb);
end $function$;

CREATE OR REPLACE FUNCTION public.app_vrp_os_minhas()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'extensions'
AS $function$
declare v_uid uuid := auth.uid();
begin
  if v_uid is null then raise exception 'nao autenticado'; end if;
  return coalesce((select jsonb_agg(jsonb_build_object('os_id',o.id,'os_numero',o.os_numero,'vrp_id',o.vrp_id,'num_vrp',o.num_vrp,
    'consorcio',o.consorcio,'dmc',o.dmc,'origem',o.origem,'escopo',o.escopo,'status',o.status,'programada_para',o.programada_para,'cd_no_agua',o.cd_no_agua,
    'lat', ST_Y(ST_Transform(coalesce(o.geom,vr.geom),4326)), 'lon', ST_X(ST_Transform(coalesce(o.geom,vr.geom),4326)))
    order by o.programada_para nulls last)
   from "8 - coleta_campo".vrp_os o
   left join "2 - infra_agua".vrps vr on vr.id=o.vrp_id
   where o.status='programada' and (o.atribuido_uuid=v_uid or o.executado_por=v_uid)
  ),'[]'::jsonb);
end $function$;

CREATE OR REPLACE FUNCTION public.app_vrp_os_ver(p_os_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_uid uuid := auth.uid(); v jsonb; v_pend_id uuid; v_corrige jsonb;
begin
  if v_uid is null then raise exception 'nao autenticado'; end if;
  select o.pendencia_id into v_pend_id from "8 - coleta_campo".vrp_os o where o.id=p_os_id;
  select jsonb_build_object('id',o.id,'os_numero',o.os_numero,'os_sigos',o.os_sigos,'vrp_id',o.vrp_id,
    'consorcio',o.consorcio,'num_vrp',o.num_vrp,'cd_no_agua',o.cd_no_agua,'dmc',o.dmc,'origem',o.origem,'status',o.status,
    'atribuido',pa.nome,'programada_para',o.programada_para,'aberto_em',o.aberto_em,'executado_em',o.executado_em,'executor',pex.nome,
    'gps_lat',o.gps_lat,'gps_lon',o.gps_lon,
    'modelo',o.modelo,'tem_controlador',o.tem_controlador,'controlador_modelo',o.controlador_modelo,'ponto_critico_ref',o.ponto_critico_ref,
    'press_mont_enc',o.press_mont_enc,'press_jus_enc',o.press_jus_enc,'press_mont_fin',o.press_mont_fin,'press_jus_fin',o.press_jus_fin,'press_pc_fin',o.press_pc_fin,
    'estabilizada',o.estabilizada,'vazamento_pos',o.vazamento_pos,'liberada',o.liberada,
    'respostas',o.respostas,'fotos',o.fotos,'obs',o.obs,'pendencia_id',o.pendencia_id,
    'escopo',o.escopo,'controlador',case when kc.id is null then null else jsonb_build_object('id',kc.id,'codigo',kc.codigo,'modelo',kc.modelo,'n_serie',kc.n_serie) end)
    into v from "8 - coleta_campo".vrp_os o
    left join public.perfil pa on pa.id=o.atribuido_uuid left join public.perfil pex on pex.id=o.executado_por
    left join "8 - coleta_campo".vrp_controlador kc on kc.id=o.controlador_id
    where o.id=p_os_id;
  if v is null then raise exception 'OS inexistente'; end if;
  if v_pend_id is not null then
    select jsonb_build_object('pendencia_id',pp.id,'descricao',pp.descricao,'tipo',pp.tipo,'os_pai_id',pp.os_id,'os_pai_numero',oo.os_numero)
      into v_corrige from "8 - coleta_campo".vrp_pendencia pp left join "8 - coleta_campo".vrp_os oo on oo.id=pp.os_id where pp.id=v_pend_id;
  end if;
  return v
    || jsonb_build_object('corrige', coalesce(v_corrige,'null'::jsonb))
    || jsonb_build_object('pendencias', coalesce((
       select jsonb_agg(jsonb_build_object('id',pe2.id,'tipo',pe2.tipo,'lado',pe2.lado,'descricao',pe2.descricao,'status',pe2.status,
          'os_correcao_id',pe2.os_correcao_id,'os_correcao_numero',oc.os_numero,'resolvida_os_id',pe2.resolvida_os_id)
          order by pe2.aberta_em)
       from "8 - coleta_campo".vrp_pendencia pe2
       left join "8 - coleta_campo".vrp_os oc on oc.id=pe2.os_correcao_id
       where pe2.os_id=p_os_id),'[]'::jsonb))
    || jsonb_build_object('edicoes', coalesce((
       select jsonb_agg(jsonb_build_object('em',e.editado_em,'por',pe.nome,'motivo',e.motivo) order by e.editado_em desc)
       from "8 - coleta_campo".vrp_os_edicao e left join public.perfil pe on pe.id=e.editado_por
       where e.os_id=p_os_id),'[]'::jsonb));
end $function$;

CREATE OR REPLACE FUNCTION public.app_vrp_os_header(p_vrp_id bigint)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'extensions'
AS $function$
declare v_uid uuid := auth.uid(); v jsonb; l record; v_pend int; v_orig text; v_esc text;
begin
  if v_uid is null then raise exception 'nao autenticado'; end if;
  select jsonb_build_object(
    'vrp_id', vr.id, 'num_vrp', vr.num_vrp, 'cd_no_agua', vr.cd_no_agua, 'consorcio', vr.consorcio,
    'dmc', public.vrp_dmc_de(vr.id),
    'diametro', vr.diametro, 'proj_mont', vr.pres_max, 'proj_jus', vr.pres_saida, 'proj_min', vr.pres_min,
    'atuacao', vr.atuacao, 'observacao', vr.observacao,
    'lat', ST_Y(ST_Transform(vr.geom,4326)), 'lon', ST_X(ST_Transform(vr.geom,4326))
  ) into v from "2 - infra_agua".vrps vr where vr.id=p_vrp_id;
  if v is null then raise exception 'VRP inexistente'; end if;
  select modelo, tem_controlador, controlador_modelo, ponto_critico_ref, press_mont_fin, press_jus_fin, press_pc_fin, os_numero, executado_em
    into l from "8 - coleta_campo".vrp_os where vrp_id=p_vrp_id and status in ('concluida','concluida_pendencia')
    order by executado_em desc nulls last limit 1;
  select origem, escopo into v_orig, v_esc from "8 - coleta_campo".vrp_os where vrp_id=p_vrp_id and status='programada'
    order by programada_para nulls last, aberto_em limit 1;
  select count(*) into v_pend from "8 - coleta_campo".vrp_pendencia where vrp_id=p_vrp_id and status in ('aberta','em_andamento');
  return v || jsonb_build_object('modelo', l.modelo, 'tem_controlador', l.tem_controlador, 'controlador_modelo', l.controlador_modelo,
    'ponto_critico_ref', l.ponto_critico_ref, 'ult_mont', l.press_mont_fin, 'ult_jus', l.press_jus_fin, 'ult_pc', l.press_pc_fin,
    'ult_os', l.os_numero, 'ult_os_em', l.executado_em, 'pendencias_abertas', v_pend, 'origem', v_orig,
    'ponto_critico', public.vrp_pc_json(p_vrp_id),
    'escopo', coalesce(v_esc,'vrp'), 'controlador', public.vrp_ctrl_ativo(p_vrp_id, true));
end $function$;

CREATE OR REPLACE FUNCTION public.app_vrp_ficha(p_vrp_id bigint)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'extensions'
AS $function$
declare v_uid uuid := auth.uid(); v jsonb; v_dmc text;
begin
  if v_uid is null then raise exception 'nao autenticado'; end if;
  v_dmc := public.vrp_dmc_de(p_vrp_id);
  select jsonb_build_object('cadastro', jsonb_build_object(
      'vrp_id',vr.id,'num_vrp',vr.num_vrp,'cd_no_agua',vr.cd_no_agua,'consorcio',vr.consorcio,'dmc',v_dmc,
      'diametro',vr.diametro,'atuacao',vr.atuacao,'pres_max',vr.pres_max,'pres_min',vr.pres_min,'pres_saida',vr.pres_saida,
      'cota',vr.cota,'cota_max',vr.cota_max,'cota_min',vr.cota_min,'responsavel',vr.responsavel,'observacao',vr.observacao,
      'lat',ST_Y(ST_Transform(vr.geom,4326)),'lon',ST_X(ST_Transform(vr.geom,4326))))
    into v from "2 - infra_agua".vrps vr where vr.id=p_vrp_id;
  if v is null then raise exception 'VRP inexistente'; end if;
  return v
    || jsonb_build_object('ponto_critico', public.vrp_pc_json(p_vrp_id))
    || jsonb_build_object('controlador', public.vrp_ctrl_ativo(p_vrp_id, true), 'controladores_anteriores', public.vrp_ctrl_hist(p_vrp_id))
    || jsonb_build_object('ultima', (select jsonb_build_object('modelo',modelo,'tem_controlador',tem_controlador,'controlador_modelo',controlador_modelo,
         'ponto_critico_ref',ponto_critico_ref,'press_mont_fin',press_mont_fin,'press_jus_fin',press_jus_fin,'press_pc_fin',press_pc_fin,'os_numero',os_numero,'executado_em',executado_em)
       from "8 - coleta_campo".vrp_os where vrp_id=p_vrp_id and status in ('concluida','concluida_pendencia') order by executado_em desc nulls last limit 1))
    || jsonb_build_object('historico', coalesce((select jsonb_agg(jsonb_build_object('os_id',o.id,'os_numero',o.os_numero,'os_sigos',o.os_sigos,
         'status',o.status,'origem',o.origem,'escopo',o.escopo,'executado_em',o.executado_em,'programada_para',o.programada_para,'aberto_em',o.aberto_em,'executor',pr.nome)
         order by coalesce(o.executado_em,o.aberto_em) desc)
       from "8 - coleta_campo".vrp_os o left join public.perfil pr on pr.id=o.executado_por where o.vrp_id=p_vrp_id),'[]'::jsonb))
    || jsonb_build_object('visitas', coalesce((select jsonb_agg(jsonb_build_object('id',x.id,'situacao',x.situacao,'visitado_em',x.visitado_em,
         'visitado_por',pr.nome,'respostas',x.respostas,'fotos',x.fotos) order by x.visitado_em desc)
       from "8 - coleta_campo".vrp_visita x left join public.perfil pr on pr.id=x.visitado_por where x.vrp_id=p_vrp_id),'[]'::jsonb))
    || jsonb_build_object('pendencias', coalesce((select jsonb_agg(jsonb_build_object('id',pe.id,'tipo',pe.tipo,'lado',pe.lado,'descricao',pe.descricao,'status',pe.status,'aberta_em',pe.aberta_em)
         order by pe.aberta_em desc)
       from "8 - coleta_campo".vrp_pendencia pe where pe.vrp_id=p_vrp_id and pe.status in ('aberta','em_andamento')),'[]'::jsonb))
    || jsonb_build_object('preventiva', (
         with cfg as (select coalesce(ov.intervalo_dias, c.intervalo_dias, 180) itv, coalesce(c.aviso_dias,30) av
             from "2 - infra_agua".vrps v
             left join "8 - coleta_campo".vrp_prev_vrp ov on ov.vrp_id=v.id and ov.ativo
             left join "8 - coleta_campo".vrp_prev_config c on c.consorcio=v.consorcio where v.id=p_vrp_id),
           ult as (select max(executado_em) u from "8 - coleta_campo".vrp_os where vrp_id=p_vrp_id and status in ('concluida','concluida_pendencia'))
         select jsonb_build_object('intervalo',(select itv from cfg),'ultima',(select u from ult),
           'proxima', case when (select u from ult) is null then null else ((select u from ult)::date + (select itv from cfg)) end)));
end $function$;
