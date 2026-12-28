-- OPEX do controlador de VRP — parte 2: perguntas de campo do controlador na OS de VRP (2026-12-19, sw v656)
--
-- * vrp_pendencia.parte ('vrp' | 'ctrl'): de qual parte é a pendência. A conclusão consolida uma pendência
--   por parte (antes: uma só para tudo que não era substituição).
-- * vrp_controlador_componente.instalado_os / removido_os: a OS de VRP em que o componente entrou / saiu.
-- * app_vrp_os_concluir (mesma assinatura): com OS de escopo ctrl / vrp_ctrl e controlador ligado, aplica as
--   trocas de componente enviadas em p_respostas->'ctrl'->'trocas' = [{componente_id, n_serie, descricao, motivo}]:
--   o componente atual sai (removido_em/por/os, motivo) e entra um novo do mesmo tipo (origem 'opex').
-- * vrp_ctrl_ativo(full): componentes passam a trazer o id (a tela de campo precisa dele para a troca).
-- * app_vrp_ficha / app_vrp_os_ver / app_vrp_pendencias_listar: devolvem 'parte' em cada pendência.

alter table "8 - coleta_campo".vrp_pendencia
  add column if not exists parte text not null default 'vrp';
do $$ begin
  if not exists (select 1 from pg_constraint where conname='vrp_pendencia_parte_ck') then
    alter table "8 - coleta_campo".vrp_pendencia add constraint vrp_pendencia_parte_ck check (parte in ('vrp','ctrl'));
  end if;
end $$;

alter table "8 - coleta_campo".vrp_controlador_componente
  add column if not exists instalado_os uuid references "8 - coleta_campo".vrp_os(id) on delete set null,
  add column if not exists removido_os  uuid references "8 - coleta_campo".vrp_os(id) on delete set null;

create or replace function public.vrp_ctrl_ativo(p_vrp_id bigint, p_full boolean default false)
 returns jsonb
 language sql
 stable security definer
 set search_path to 'public'
as $function$
  select jsonb_build_object('id', c.id, 'codigo', c.codigo, 'fabricante', c.fabricante, 'modelo', c.modelo,
           'n_serie', c.n_serie, 'chip', c.chip, 'desde', w.inicio)
         || case when not p_full then '{}'::jsonb else jsonb_build_object(
           'componentes', (select coalesce(jsonb_agg(jsonb_build_object('id', k.id, 'tipo', k.tipo, 'tipo_nome', t.nome, 'descricao', k.descricao,
                              'n_serie', k.n_serie, 'origem', k.origem, 'instalado_em', k.instalado_em) order by t.ordem, k.id), '[]'::jsonb)
                             from "8 - coleta_campo".vrp_controlador_componente k
                             join "8 - coleta_campo".ctrl_componente_tipo t on t.chave = k.tipo
                            where k.controlador_id = c.id and k.removido_em is null),
           'trocas', (select coalesce(jsonb_agg(jsonb_build_object('tipo_nome', t.nome, 'descricao', k.descricao, 'n_serie', k.n_serie,
                         'instalado_em', k.instalado_em, 'removido_em', k.removido_em, 'motivo', k.motivo_remocao, 'removido_os', k.removido_os) order by k.removido_em desc), '[]'::jsonb)
                        from "8 - coleta_campo".vrp_controlador_componente k
                        join "8 - coleta_campo".ctrl_componente_tipo t on t.chave = k.tipo
                       where k.controlador_id = c.id and k.removido_em is not null)) end
    from "2 - infra_agua".vrps v
    join "8 - coleta_campo".vrp_controlador_vinculo w on w.vrp_cd_no_agua = v.cd_no_agua and w.fim is null
    join "8 - coleta_campo".vrp_controlador c on c.id = w.controlador_id
   where v.id = p_vrp_id and v.cd_no_agua is not null
   limit 1
$function$;

create or replace function public.app_vrp_os_concluir(p_os_id uuid, p_status text, p_respostas jsonb default '{}'::jsonb, p_fotos jsonb default '{}'::jsonb, p_campos jsonb default '{}'::jsonb, p_pendencias jsonb default '[]'::jsonb, p_lat double precision default null::double precision, p_lon double precision default null::double precision, p_prec double precision default null::double precision)
 returns jsonb
 language plpgsql
 security definer
 set search_path to 'public', 'extensions'
as $function$
declare v_uid uuid := auth.uid(); v record; v_np int := 0; v_ns int := 0; v_nt int := 0; v_desc text; v_tipo text; v_lado text;
        r record; t jsonb; k record; v_ctrl_ok boolean;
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
  -- recadastro da VRP (alteração cadastral) quando é substituição concluída
  if v.origem='substituicao' and p_status in ('concluida','concluida_pendencia') then
    update "2 - infra_agua".vrps set
      diametro=coalesce(nullif(p_campos->>'cad_diametro','')::numeric, diametro),
      pres_max=coalesce(nullif(p_campos->>'cad_pres_max','')::numeric, pres_max),
      pres_saida=coalesce(nullif(p_campos->>'cad_pres_saida','')::numeric, pres_saida),
      pres_min=coalesce(nullif(p_campos->>'cad_pres_min','')::numeric, pres_min),
      atuacao=coalesce(nullif(p_campos->>'cad_atuacao',''), atuacao),
      observacao=coalesce(nullif(p_campos->>'cad_obs',''), observacao)
    where id=v.vrp_id;
  end if;
  -- troca de componentes do painel (só OS com o controlador no escopo e concluída)
  if v_ctrl_ok and p_status in ('concluida','concluida_pendencia') then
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
  return jsonb_build_object('ok',true,'status',p_status,'pendencias',v_np+v_ns,'substituicao',v_ns>0,'trocas',v_nt);
end $function$;

-- 'parte' em cada pendência devolvida pela ficha, pela OS e pela lista de pendências (mesmas funções, só o campo novo)
do $$
declare f text; d text; n text;
begin
  foreach f in array array['app_vrp_ficha','app_vrp_os_ver','app_vrp_pendencias_listar'] loop
    select pg_get_functiondef(p.oid) into d from pg_proc p where p.proname=f and p.pronamespace='public'::regnamespace;
    if position('''parte''' in d) > 0 then continue; end if;
    n := replace(replace(d, '''lado'',pe.lado,', '''lado'',pe.lado,''parte'',pe.parte,'), '''lado'',pe2.lado,', '''lado'',pe2.lado,''parte'',pe2.parte,');
    if n = d then raise exception 'não achei onde incluir parte em %', f; end if;
    execute n;
  end loop;
end $$;

revoke all on function public.vrp_ctrl_ativo(bigint, boolean) from public, anon, authenticated;
revoke all on function public.app_vrp_os_concluir(uuid, text, jsonb, jsonb, jsonb, jsonb, double precision, double precision, double precision) from public, anon;
grant execute on function public.app_vrp_os_concluir(uuid, text, jsonb, jsonb, jsonb, jsonb, double precision, double precision, double precision) to authenticated;
