-- Projetos · 6 · Medição — metragem CONGELADA ao informar o nº da medição (2026-12-14)
-- Pedido do usuário: "o número da medição não pode sofrer alterações depois de configurado; se alguém mudar
-- o puxamento, a medição não pode mudar". Até aqui a metragem final era calculada ao vivo (as built > puxamento/projeto).
--
-- Regra:
--   * ao informar o nº da medição numa REDE (kind='linha'), grava metr_med + metr_med_org ('ab'|'pux'|'proj') + metr_med_em;
--   * enquanto continuar medida (mesmo trocando pendência, origem ou o próprio nº), a metragem gravada NÃO muda;
--   * tirar o nº da medição (ou a liberação) apaga a metragem congelada — é a única forma de "reabrir";
--   * rede sem metragem final (sem as built e sem origem puxamento/projeto) não pode ser medida.
-- Assinatura do app_proj_medicao_set NÃO muda (front antigo continua funcionando).

alter table "13 - projetos_obra".intervencao_medicao
  add column if not exists metr_med numeric(12,2),
  add column if not exists metr_med_org text,
  add column if not exists metr_med_em timestamptz;
alter table "13 - projetos_obra".intervencao_medicao_evento
  add column if not exists metr_med numeric(12,2),
  add column if not exists metr_med_org text,
  add column if not exists metr_med_em timestamptz;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'intervencao_medicao_metr_med_check') then
    alter table "13 - projetos_obra".intervencao_medicao add constraint intervencao_medicao_metr_med_check
      check ((metr_med is null or medicao is not null) and (metr_med_org is null or metr_med_org in ('ab','pux','proj')));
  end if;
end $$;

-- metragem final de hoje (mesma regra do front: as built > puxamento/assentamento > projeto, conforme a origem escolhida)
create or replace function "13 - projetos_obra".proj_medicao_metr_atual(p_kind text, p_gid bigint, p_org text)
returns jsonb language plpgsql stable security definer set search_path to 'public' as $$
declare v_ab numeric; v_tem boolean := false; v_pux numeric; v_proj numeric;
begin
  if p_kind <> 'linha' then return null; end if;
  select "13 - projetos_obra".proj_metragem_norm(e.valor)::numeric into v_ab
    from "13 - projetos_obra".intervencao_etapa e where e.kind = p_kind and e.gid = p_gid and e.chave = 'as_built';
  if v_ab is not null then return jsonb_build_object('m', round(v_ab, 2), 'org', 'ab'); end if;
  if p_org = 'pux' then
    select true, coalesce((n->>'exec')::numeric, 0) into v_tem, v_pux
      from "13 - projetos_obra".intervencao_estado s, jsonb_array_elements(s.arv) n
     where s.kind = p_kind and s.gid = p_gid and n->>'c' in ('av_pullback','av_assentamento') and n->>'k' = 'm' limit 1;
    if coalesce(v_tem, false) then return jsonb_build_object('m', round(v_pux, 2), 'org', 'pux'); end if;
  elsif p_org = 'proj' then
    select l.extensao_m::numeric into v_proj from "7 - setorizacao".intervencoes_lineares l where l.gid = p_gid;
    if v_proj is not null then return jsonb_build_object('m', round(v_proj, 2), 'org', 'proj'); end if;
  end if;
  return null;
end $$;

create or replace function "13 - projetos_obra".proj_medicao_json(p_kind text, p_gid bigint)
returns jsonb language sql stable security definer set search_path to 'public' as $$
  select jsonb_build_object('liberado', m.liberado, 'data', m.liberado_data, 'medicao', m.medicao, 'por', m.por_nome, 'em', m.em,
                            'usa_pux', coalesce(m.metr_origem = 'pux', false), 'metr', m.metr_origem, 'pend', m.pendencia, 'pend_obs', m.pendencia_obs,
                            'metr_med', m.metr_med, 'metr_med_org', m.metr_med_org, 'metr_med_em', m.metr_med_em)
    from "13 - projetos_obra".intervencao_medicao m where m.kind = p_kind and m.gid = p_gid
$$;

create or replace function public.app_proj_medicao_set(p_kind text, p_gid bigint, p_liberado boolean, p_data date DEFAULT NULL::date, p_medicao integer DEFAULT NULL::integer, p_usa_puxamento boolean DEFAULT NULL::boolean, p_pendencia boolean DEFAULT NULL::boolean, p_pendencia_obs text DEFAULT NULL::text, p_metr_origem text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_id uuid := auth.uid(); v_nome text; v_old "13 - projetos_obra".intervencao_medicao; v_lib boolean;
  v_metr text; v_pend boolean; v_obs text; v_med int; v_cm numeric; v_co text; v_ce timestamptz; j jsonb;
begin
  if v_id is null then raise exception 'nao autenticado'; end if;
  if not "13 - projetos_obra".proj_obras_pode(v_id) then raise exception 'só o responsável de obras marca a liberação para medição'; end if;
  if not exists (select 1 from "13 - projetos_obra".vw_iv where kind = p_kind and gid = p_gid) then raise exception 'intervenção não encontrada'; end if;
  v_lib := coalesce(p_liberado, false);
  if v_lib then
    if p_data is null then raise exception 'informe a data da liberação'; end if;
    if p_data > (now() at time zone 'America/Sao_Paulo')::date then raise exception 'a data da liberação não pode ser futura'; end if;
    if p_medicao is not null and (p_medicao < 1 or p_medicao > 120) then raise exception 'medição inválida'; end if;
  elsif p_medicao is not null then raise exception 'marque como liberado antes de informar a medição';
  end if;
  select * into v_old from "13 - projetos_obra".intervencao_medicao where kind = p_kind and gid = p_gid;
  if p_metr_origem is not null then
    v_metr := nullif(btrim(p_metr_origem), '');
    if v_metr is not null and v_metr not in ('pux','proj') then raise exception 'origem da metragem inválida'; end if;
  elsif p_usa_puxamento is not null then
    v_metr := case when p_usa_puxamento then 'pux' when v_old.metr_origem = 'pux' then null else v_old.metr_origem end;
  else v_metr := v_old.metr_origem;
  end if;
  v_pend := v_lib and coalesce(p_pendencia, v_old.pendencia, false);
  if p_pendencia is not null and p_pendencia and not v_lib then raise exception 'a pendência só vale para intervenção liberada para medição'; end if;
  v_obs := case when v_pend then nullif(btrim(coalesce(p_pendencia_obs, v_old.pendencia_obs, '')), '') end;
  -- metragem congelada (2026-12-14): grava ao entrar na medição e não muda mais enquanto continuar medida
  v_med := case when v_lib then p_medicao end;
  if v_med is not null and v_old.medicao is not null and v_old.metr_med is not null then
    v_cm := v_old.metr_med; v_co := v_old.metr_med_org; v_ce := v_old.metr_med_em;
  elsif v_med is not null and p_kind = 'linha' then
    j := "13 - projetos_obra".proj_medicao_metr_atual(p_kind, p_gid, v_metr);
    if j is null then raise exception 'rede sem metragem final: informe o as built ou escolha puxamento/projeto antes de informar a medição'; end if;
    v_cm := (j->>'m')::numeric; v_co := j->>'org'; v_ce := now();
  end if;
  select coalesce(nullif(btrim(nome), ''), email) into v_nome from public.perfil where id = v_id;
  insert into "13 - projetos_obra".intervencao_medicao as m (kind, gid, liberado, liberado_data, medicao, usa_puxamento, metr_origem, pendencia, pendencia_obs, por_uuid, por_nome, em, metr_med, metr_med_org, metr_med_em)
  values (p_kind, p_gid, v_lib, case when v_lib then p_data end, v_med, coalesce(v_metr = 'pux', false), v_metr, v_pend, v_obs, v_id, v_nome, now(), v_cm, v_co, v_ce)
  on conflict (kind, gid) do update set liberado = excluded.liberado, liberado_data = excluded.liberado_data,
    medicao = excluded.medicao, usa_puxamento = excluded.usa_puxamento, metr_origem = excluded.metr_origem, pendencia = excluded.pendencia,
    pendencia_obs = excluded.pendencia_obs, por_uuid = excluded.por_uuid, por_nome = excluded.por_nome, em = excluded.em,
    metr_med = excluded.metr_med, metr_med_org = excluded.metr_med_org, metr_med_em = excluded.metr_med_em;
  insert into "13 - projetos_obra".intervencao_medicao_evento (kind, gid, liberado, liberado_data, medicao, usa_puxamento, metr_origem, pendencia, pendencia_obs, por_uuid, por_nome, metr_med, metr_med_org, metr_med_em)
  values (p_kind, p_gid, v_lib, case when v_lib then p_data end, v_med, coalesce(v_metr = 'pux', false), v_metr, v_pend, v_obs, v_id, v_nome, v_cm, v_co, v_ce);
  return "13 - projetos_obra".proj_medicao_json(p_kind, p_gid);
end $function$;

revoke all on function "13 - projetos_obra".proj_medicao_metr_atual(text, bigint, text) from public, anon, authenticated;
revoke all on function public.app_proj_medicao_set(text, bigint, boolean, date, integer, boolean, boolean, text, text) from public, anon;
grant execute on function public.app_proj_medicao_set(text, bigint, boolean, date, integer, boolean, boolean, text, text) to authenticated;
