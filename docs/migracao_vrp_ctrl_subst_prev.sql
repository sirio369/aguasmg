-- OPEX do controlador de VRP — parte 3: substituição do controlador + preventiva ciclo único (2026-12-19, sw v657)
--
-- Substituição do controlador
-- * app_vrp_os_programar / app_vrp_pendencia_gerar_os: aceitam origem 'substituicao' com escopo 'ctrl' ou 'vrp_ctrl'.
--   A pendência de substituição da VRP só é ligada à OS quando o escopo inclui a VRP.
-- * app_vrp_os_concluir (mesma assinatura): OS de substituição com o controlador no escopo e concluída recebe
--   p_respostas->'ctrl'->'novo' = {fabricante, modelo, n_serie, chip, componentes:[{tipo, descricao, n_serie}]} e
--   p_respostas->'ctrl'->'sub_motivo'. O vínculo do painel antigo é encerrado (motivo_fim), o painel antigo vai para
--   'baixado' (não volta para estoque — decisão de 18/12) e nasce um controlador novo (CTRL-xxxx, origem_kind 'vrp_os')
--   com vínculo ativo na mesma VRP e componentes origem 'opex' / instalado_os = OS. O código novo é gravado em
--   respostas->'ctrl'->'novo'->'codigo'.
-- * app_vrp_os_header: devolve 'ctrl_tipos' (tipos de componente) para a tela do painel novo.
--
-- Preventiva ciclo único (VRP + controlador)
-- * Com controlador em operação, a preventiva é sempre 'vrp_ctrl' (programar e gerar OS recusam outro escopo).
-- * vrp_prev_ultima(vrp): última visita que conta para o ciclo = OS concluída que não é "Só controlador" e, depois que o
--   controlador entrou em operação, que atendeu VRP + controlador. Usada no farol e na ficha.

-- ---------------------------------------------------------------- preventiva: última visita que conta para o ciclo
create or replace function public.vrp_prev_ultima(p_vrp_id bigint)
 returns timestamptz
 language sql
 stable security definer
 set search_path to 'public'
as $function$
  select max(o.executado_em)
    from "8 - coleta_campo".vrp_os o
   where o.vrp_id = p_vrp_id
     and o.status in ('concluida','concluida_pendencia')
     and coalesce(o.escopo,'vrp') <> 'ctrl'
     and not (coalesce(o.escopo,'vrp') = 'vrp' and exists (
           select 1 from "2 - infra_agua".vrps v
             join "8 - coleta_campo".vrp_controlador_vinculo w on w.vrp_cd_no_agua = v.cd_no_agua and w.fim is null
            where v.id = o.vrp_id and o.executado_em >= w.inicio))
$function$;
revoke all on function public.vrp_prev_ultima(bigint) from public, anon, authenticated;

create or replace function public.app_vrp_prev_farol(p_consorcio text DEFAULT NULL::text, p_dmc text DEFAULT NULL::text)
 returns jsonb
 language plpgsql
 stable security definer
 set search_path to 'public', 'extensions'
as $function$
begin
  if not public.vrp_pode_gestao() then raise exception 'sem permissão'; end if;
  return coalesce((
   with base as (
     select v.id, v.num_vrp, v.cd_no_agua, v.consorcio, public.vrp_dmc_de(v.id) as dmc,
       ST_Y(ST_Transform(v.geom,4326)) as lat, ST_X(ST_Transform(v.geom,4326)) as lon,
       public.vrp_prev_ultima(v.id) as ultima,
       coalesce(ov.intervalo_dias, cfg.intervalo_dias, 180) as itv, coalesce(cfg.aviso_dias, 30) as av
     from "2 - infra_agua".vrps v
     left join "8 - coleta_campo".vrp_prev_vrp ov on ov.vrp_id=v.id and ov.ativo
     left join "8 - coleta_campo".vrp_prev_config cfg on cfg.consorcio=v.consorcio
     where (p_consorcio is null or v.consorcio=p_consorcio)
   )
   select jsonb_agg(jsonb_build_object(
     'vrp_id',id,'num_vrp',num_vrp,'cd_no_agua',cd_no_agua,'consorcio',consorcio,'dmc',dmc,'lat',lat,'lon',lon,'ultima',ultima,'intervalo',itv,
     'proxima', case when ultima is null then null else (ultima::date + itv) end,
     'status_farol', case when ultima is null then 'sem_historico'
        when (ultima::date + itv) < current_date then 'vencida'
        when (ultima::date + itv) <= current_date + av then 'a_vencer' else 'em_dia' end,
     'dias', case when ultima is null then null else ((ultima::date + itv) - current_date) end,
     'programada', exists(select 1 from "8 - coleta_campo".vrp_os o2 where o2.vrp_id=base.id and o2.status='programada'))
     order by (case when ultima is null then 3 when (ultima::date+itv)<current_date then 0 when (ultima::date+itv)<=current_date+av then 1 else 2 end), coalesce(cd_no_agua,num_vrp))
   from base where (p_dmc is null or dmc=p_dmc)),'[]'::jsonb);
end $function$;

-- ficha: mesma regra da última visita (troca só o CTE "ult")
do $$
declare d text; n text;
begin
  select pg_get_functiondef('public.app_vrp_ficha'::regproc) into d;
  if position('vrp_prev_ultima' in d) > 0 then return; end if;
  n := replace(d, 'ult as (select max(executado_em) u from "8 - coleta_campo".vrp_os where vrp_id=p_vrp_id and status in (''concluida'',''concluida_pendencia''))',
                  'ult as (select public.vrp_prev_ultima(p_vrp_id) u)');
  if n = d then raise exception 'não achei o CTE ult em app_vrp_ficha'; end if;
  execute n;
end $$;

-- ---------------------------------------------------------------- programar / gerar OS
create or replace function public.app_vrp_os_programar(p_vrp_id bigint, p_atribuido_uuid uuid DEFAULT NULL::uuid, p_data date DEFAULT NULL::date, p_origem text DEFAULT 'preventiva'::text, p_os_sigos text DEFAULT NULL::text, p_escopo text DEFAULT 'vrp'::text)
 returns jsonb
 language plpgsql
 security definer
 set search_path to 'public', 'extensions'
as $function$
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
  v_ctrl := (public.vrp_ctrl_ativo(p_vrp_id, false)->>'id')::bigint;
  if v_esc <> 'vrp' and v_ctrl is null then raise exception 'Esta VRP não tem controlador em operação — programe só a VRP.'; end if;
  if v_orig = 'preventiva' and v_ctrl is not null and v_esc <> 'vrp_ctrl' then
    raise exception 'A preventiva é um ciclo único: com controlador em operação, ela atende VRP + controlador.'; end if;
  if v_esc = 'vrp' then v_ctrl := null; end if;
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
     case when v_orig='substituicao' and v_esc<>'ctrl' then (select id from "8 - coleta_campo".vrp_pendencia where vrp_id=p_vrp_id and tipo='substituicao' and status='aberta' and os_correcao_id is null order by aberta_em limit 1) else null end,v_esc,v_ctrl)
  returning id into v_id;
  if v_orig='substituicao' and v_esc<>'ctrl' then
    update "8 - coleta_campo".vrp_pendencia set status='em_andamento', os_correcao_id=v_id
      where vrp_id=p_vrp_id and tipo='substituicao' and status='aberta' and os_correcao_id is null;
  end if;
  return jsonb_build_object('os_id',v_id,'os_numero',v_os,'os_sigos',v_sig,'escopo',v_esc);
end $function$;

create or replace function public.app_vrp_pendencia_gerar_os(p_pendencia_id uuid, p_atribuido_uuid uuid DEFAULT NULL::uuid, p_data date DEFAULT NULL::date, p_origem text DEFAULT 'corretiva'::text, p_os_sigos text DEFAULT NULL::text, p_escopo text DEFAULT 'vrp'::text)
 returns jsonb
 language plpgsql
 security definer
 set search_path to 'public', 'extensions'
as $function$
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
  v_ctrl := (public.vrp_ctrl_ativo(v.vrp_id, false)->>'id')::bigint;
  if v_esc <> 'vrp' and v_ctrl is null then raise exception 'Esta VRP não tem controlador em operação — programe só a VRP.'; end if;
  if v_orig = 'preventiva' and v_ctrl is not null and v_esc <> 'vrp_ctrl' then
    raise exception 'A preventiva é um ciclo único: com controlador em operação, ela atende VRP + controlador.'; end if;
  if v_esc = 'vrp' then v_ctrl := null; end if;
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

-- ---------------------------------------------------------------- cabeçalho da OS: tipos de componente
create or replace function public.app_vrp_os_header(p_vrp_id bigint)
 returns jsonb
 language plpgsql
 stable security definer
 set search_path to 'public', 'extensions'
as $function$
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
    'escopo', coalesce(v_esc,'vrp'), 'controlador', public.vrp_ctrl_ativo(p_vrp_id, true),
    'ctrl_tipos', (select coalesce(jsonb_agg(jsonb_build_object('chave', t.chave, 'nome', t.nome) order by t.ordem), '[]'::jsonb)
                     from "8 - coleta_campo".ctrl_componente_tipo t where t.ativo));
end $function$;

-- ---------------------------------------------------------------- concluir: substituição do controlador
create or replace function public.app_vrp_os_concluir(p_os_id uuid, p_status text, p_respostas jsonb DEFAULT '{}'::jsonb, p_fotos jsonb DEFAULT '{}'::jsonb, p_campos jsonb DEFAULT '{}'::jsonb, p_pendencias jsonb DEFAULT '[]'::jsonb, p_lat double precision DEFAULT NULL::double precision, p_lon double precision DEFAULT NULL::double precision, p_prec double precision DEFAULT NULL::double precision)
 returns jsonb
 language plpgsql
 security definer
 set search_path to 'public', 'extensions'
as $function$
declare v_uid uuid := auth.uid(); v record; v_np int := 0; v_ns int := 0; v_nt int := 0; v_desc text; v_tipo text; v_lado text;
        r record; t jsonb; k record; v_ctrl_ok boolean;
        v_nv jsonb; v_comp jsonb; v_mot text; v_old record; v_wid bigint; v_ncid bigint; v_ncod text;
begin
  if v_uid is null then raise exception 'nao autenticado'; end if;
  select * into v from "8 - coleta_campo".vrp_os where id=p_os_id;
  if not found then raise exception 'OS inexistente'; end if;
  if p_status='retorno' then p_status:='concluida_pendencia'; end if;
  if p_status not in ('concluida','concluida_pendencia','improdutiva') then raise exception 'status invalido: %', p_status; end if;
  v_ctrl_ok := v.controlador_id is not null and coalesce(v.escopo,'vrp') in ('ctrl','vrp_ctrl');
  update "8 - coleta_campo".vrp_os set
    status=p_status, respostas=coalesce(p_respostas,'{}'::jsonb), fotos=coalesce(p_fotos,'{}'::jsonb),
    modelo=coalesce(nullif(p_campos->>'modelo',''), modelo),
    tem_controlador=coalesce((p_campos->>'tem_controlador')::boolean, tem_controlador),
    controlador_modelo=coalesce(nullif(p_campos->>'controlador_modelo',''), controlador_modelo),
    ponto_critico_ref=coalesce(nullif(p_campos->>'ponto_critico_ref',''), ponto_critico_ref),
    press_mont_enc=nullif(p_campos->>'press_mont_enc','')::numeric, press_jus_enc=nullif(p_campos->>'press_jus_enc','')::numeric,
    press_mont_fin=nullif(p_campos->>'press_mont_fin','')::numeric, press_jus_fin=nullif(p_campos->>'press_jus_fin','')::numeric,
    press_pc_fin=nullif(p_campos->>'press_pc_fin','')::numeric,
    estabilizada=(p_campos->>'estabilizada')::boolean, vazamento_pos=(p_campos->>'vazamento_pos')::boolean, liberada=(p_campos->>'liberada')::boolean,
    obs=coalesce(nullif(p_campos->>'obs',''), obs), executado_por=v_uid, executado_em=now(),
    gps_lat=coalesce(p_lat,gps_lat), gps_lon=coalesce(p_lon,gps_lon), gps_precisao_m=coalesce(p_prec,gps_precisao_m),
    geom=coalesce(case when p_lat is not null and p_lon is not null then ST_Transform(ST_SetSRID(ST_MakePoint(p_lon,p_lat),4326),31983) end, geom)
  where id=p_os_id;
  -- recadastro da VRP (alteração cadastral) quando é substituição da VRP concluída
  if v.origem='substituicao' and coalesce(v.escopo,'vrp')<>'ctrl' and p_status in ('concluida','concluida_pendencia') then
    update "2 - infra_agua".vrps set
      diametro=coalesce(nullif(p_campos->>'cad_diametro','')::numeric, diametro),
      pres_max=coalesce(nullif(p_campos->>'cad_pres_max','')::numeric, pres_max),
      pres_saida=coalesce(nullif(p_campos->>'cad_pres_saida','')::numeric, pres_saida),
      pres_min=coalesce(nullif(p_campos->>'cad_pres_min','')::numeric, pres_min),
      atuacao=coalesce(nullif(p_campos->>'cad_atuacao',''), atuacao),
      observacao=coalesce(nullif(p_campos->>'cad_obs',''), observacao)
    where id=v.vrp_id;
  end if;
  -- troca de componentes do painel (só OS com o controlador no escopo e concluída; não vale na substituição do painel)
  if v_ctrl_ok and v.origem<>'substituicao' and p_status in ('concluida','concluida_pendencia') then
    for t in select x from jsonb_array_elements(coalesce(p_respostas->'ctrl'->'trocas','[]'::jsonb)) as e(x) loop
      select * into k from "8 - coleta_campo".vrp_controlador_componente
       where id=nullif(t->>'componente_id','')::bigint and controlador_id=v.controlador_id and removido_em is null
       for update;
      if not found then raise exception 'Componente % não está ativo no controlador desta OS', t->>'componente_id'; end if;
      update "8 - coleta_campo".vrp_controlador_componente
         set removido_em=now(), removido_por=v_uid, removido_os=p_os_id,
             motivo_remocao=coalesce(nullif(btrim(t->>'motivo'),''),'troca em OS de VRP')
       where id=k.id;
      insert into "8 - coleta_campo".vrp_controlador_componente(controlador_id,tipo,descricao,n_serie,origem,instalado_em,instalado_por,instalado_os)
      values (v.controlador_id, k.tipo, coalesce(nullif(btrim(t->>'descricao'),''), k.descricao), nullif(btrim(t->>'n_serie'),''),
              'opex', now(), v_uid, p_os_id);
      v_nt := v_nt + 1;
    end loop;
  end if;
  -- substituição do controlador: baixa do painel antigo, painel novo com vínculo ativo na mesma VRP
  if v_ctrl_ok and v.origem='substituicao' and p_status in ('concluida','concluida_pendencia') then
    v_nv := p_respostas->'ctrl'->'novo';
    v_comp := coalesce(v_nv->'componentes','[]'::jsonb);
    v_mot := nullif(btrim(p_respostas->'ctrl'->>'sub_motivo'),'');
    if v_nv is null or jsonb_typeof(v_nv) <> 'object' then raise exception 'informe o painel novo'; end if;
    if nullif(btrim(v_nv->>'modelo'),'') is null then raise exception 'informe o modelo do painel novo'; end if;
    if nullif(btrim(v_nv->>'n_serie'),'') is null then raise exception 'informe o nº de série do painel novo'; end if;
    if v_mot is null then raise exception 'informe o motivo da substituição do controlador'; end if;
    if jsonb_typeof(v_comp) <> 'array' or jsonb_array_length(v_comp) = 0 then raise exception 'informe os componentes do painel novo'; end if;
    for t in select value from jsonb_array_elements(v_comp) loop
      if not exists (select 1 from "8 - coleta_campo".ctrl_componente_tipo ct where ct.chave = t->>'tipo' and ct.ativo) then
        raise exception 'componente inválido: %', coalesce(t->>'tipo','(vazio)'); end if;
      if t->>'tipo' = 'outro' and nullif(btrim(t->>'descricao'),'') is null then raise exception 'descreva o componente "Outro"'; end if;
    end loop;
    select w.id, w.vrp_cd_no_agua, w.vrp_iv_gid, c.codigo into v_old
      from "8 - coleta_campo".vrp_controlador_vinculo w join "8 - coleta_campo".vrp_controlador c on c.id = w.controlador_id
     where w.controlador_id = v.controlador_id and w.fim is null for update of w;
    if v_old.id is null then raise exception 'o controlador desta OS não está mais em operação nesta VRP'; end if;
    update "8 - coleta_campo".vrp_controlador_vinculo
       set fim = now(), encerrado_por = v_uid, motivo_fim = 'substituído na OS '||v.os_numero||': '||v_mot
     where id = v_old.id;
    update "8 - coleta_campo".vrp_controlador
       set status = 'baixado', atualizado_em = now(), atualizado_por = v_uid,
           obs = concat_ws(E'\n', nullif(obs,''), 'Baixado na substituição (OS '||v.os_numero||'): '||v_mot)
     where id = v.controlador_id;
    insert into "8 - coleta_campo".vrp_controlador (fabricante, modelo, n_serie, chip, origem_kind, origem_gid, criado_por)
    values (nullif(btrim(v_nv->>'fabricante'),''), btrim(v_nv->>'modelo'), btrim(v_nv->>'n_serie'), nullif(btrim(v_nv->>'chip'),''),
            'vrp_os', null, v_uid)
    returning id, codigo into v_ncid, v_ncod;
    insert into "8 - coleta_campo".vrp_controlador_vinculo (controlador_id, vrp_cd_no_agua, vrp_iv_gid, criado_por)
    values (v_ncid, v_old.vrp_cd_no_agua, v_old.vrp_iv_gid, v_uid);
    insert into "8 - coleta_campo".vrp_controlador_componente (controlador_id, tipo, descricao, n_serie, origem, instalado_por, instalado_os)
    select v_ncid, x->>'tipo', nullif(btrim(x->>'descricao'),''), nullif(btrim(x->>'n_serie'),''), 'opex', v_uid, p_os_id
      from jsonb_array_elements(v_comp) x;
    update "8 - coleta_campo".vrp_os
       set respostas = jsonb_set(respostas, '{ctrl,novo,codigo}', to_jsonb(v_ncod), true)
     where id = p_os_id;
  end if;
  -- substituição: pendência própria
  insert into "8 - coleta_campo".vrp_pendencia(os_id,vrp_id,consorcio,num_vrp,dmc,lado,tipo,descricao,status,parte)
    select p_os_id, v.vrp_id, v.consorcio, v.num_vrp, v.dmc, null, 'substituicao', x->>'descricao', 'aberta', 'vrp'
    from jsonb_array_elements(coalesce(p_pendencias,'[]'::jsonb)) as t(x) where x->>'tipo'='substituicao';
  get diagnostics v_ns = row_count;
  -- demais: uma pendência consolidada por parte (VRP / controlador)
  for r in
    select case when x->>'parte'='ctrl' and v_ctrl_ok then 'ctrl' else 'vrp' end as parte,
           string_agg(coalesce(nullif(x->>'descricao',''), x->>'tipo') || case when nullif(x->>'lado','') is not null then ' ('||(x->>'lado')||')' else '' end, ' • ') as descr,
           case when count(distinct x->>'tipo')=1 then max(x->>'tipo') else 'multiplos' end as tipo,
           case when count(distinct coalesce(x->>'lado',''))=1 then max(nullif(x->>'lado','')) else null end as lado
      from jsonb_array_elements(coalesce(p_pendencias,'[]'::jsonb)) as t(x)
     where x->>'tipo' is distinct from 'substituicao'
     group by 1
  loop
    insert into "8 - coleta_campo".vrp_pendencia(os_id,vrp_id,consorcio,num_vrp,dmc,lado,tipo,descricao,status,parte)
      values (p_os_id, v.vrp_id, v.consorcio, v.num_vrp, v.dmc, r.lado, r.tipo, r.descr, 'aberta', r.parte);
    v_np := v_np + 1;
  end loop;
  -- resolve TODAS as pendências cobertas por esta OS (a própria + as vinculadas)
  if p_status in ('concluida','concluida_pendencia') then
    update "8 - coleta_campo".vrp_pendencia
      set status='resolvida', resolvida_em=now(), resolvida_por=v_uid, resolvida_os_id=p_os_id
      where (os_correcao_id=p_os_id or id=v.pendencia_id) and status not in ('resolvida','cancelada');
  end if;
  return jsonb_build_object('ok',true,'status',p_status,'pendencias',v_np+v_ns,'substituicao',v_ns>0,'trocas',v_nt,
    'controlador_novo', v_ncod);
end $function$;

revoke all on function public.app_vrp_os_concluir(uuid, text, jsonb, jsonb, jsonb, jsonb, double precision, double precision, double precision) from public, anon;
grant execute on function public.app_vrp_os_concluir(uuid, text, jsonb, jsonb, jsonb, jsonb, double precision, double precision, double precision) to authenticated;
revoke all on function public.app_vrp_os_programar(bigint, uuid, date, text, text, text) from public, anon;
grant execute on function public.app_vrp_os_programar(bigint, uuid, date, text, text, text) to authenticated;
revoke all on function public.app_vrp_pendencia_gerar_os(uuid, uuid, date, text, text, text) from public, anon;
grant execute on function public.app_vrp_pendencia_gerar_os(uuid, uuid, date, text, text, text) to authenticated;
revoke all on function public.app_vrp_os_header(bigint) from public, anon;
grant execute on function public.app_vrp_os_header(bigint) to authenticated;
