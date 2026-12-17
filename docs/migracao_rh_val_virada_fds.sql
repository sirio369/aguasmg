-- RH · Validação gestor (2026-12-08, sw v571)
-- 1) Jornada que passa da meia-noite: o gestor ajusta entrada 08:00 e saída 02:00 no mesmo dia (a saída é do dia seguinte).
--    As marcações continuam text[] 'HH:MM'; a virada é a ÚNICA vez em que um horário é menor que o anterior
--    (calc_marcacoes e marc_info já somam 1440 nesse ponto). Jornada de 24h ou mais é recusada.
-- 2) Dia sem horário previsto com intervalo (folga/DSR/feriado trabalhado sem ponto): o gestor pode informar o intervalo
--    (4 marcações); com intervalo no horário previsto, o almoço continua entrando sozinho (rh_ajuste_almoco).
-- A lista (app_rh_val_lista com p_todos) já traz os dias sem inconsistência; o front passa a deixar tratá-los.

create or replace function "18 - rh".rh_ajuste_almoco(p_horario text, p_marc text[])
 returns text[]
 language plpgsql
 immutable
 set search_path to 'public', '18 - rh'
as $xa$
declare b text[]; e text; s text; r text[]; k int; ee int; ss int; x int; y int;
begin
  if coalesce(cardinality(p_marc), 0) < 2 then return p_marc; end if;
  e := p_marc[1]; s := p_marc[cardinality(p_marc)];
  ee := hm(e); ss := hm(s);
  if ss <= ee then ss := ss + 1440; end if;   -- saída no dia seguinte
  select array_agg(lpad(t.x[1], 5, '0') order by o) into b
    from regexp_matches(coalesce(p_horario, ''), '(\d{1,2}:\d{2})', 'g') with ordinality as t(x, o);
  r := array[e];
  if coalesce(cardinality(b), 0) >= 4 then
    k := 2;
    while k + 1 <= cardinality(b) - 1 loop
      x := hm(b[k]); y := hm(b[k + 1]);
      if x < ee then x := x + 1440; y := y + 1440; end if;   -- intervalo previsto depois da meia-noite
      if x > ee and y < ss and x < y then r := r || b[k] || b[k + 1]; end if;
      k := k + 2;
    end loop;
  end if;
  return r || s;
end $xa$;

create or replace function public.app_rh_val_tratar(p_funcionario bigint, p_data date, p_acao text, p_marcacoes text[] default null::text[], p_motivo text default null::text, p_obs text default null::text)
 returns jsonb
 language plpgsql
 security definer
 set search_path to 'public', '18 - rh'
as $xb$
declare v_uid uuid := auth.uid(); v_tipos text[]; v_ver int; v_st text; m text; prev int := -1; v_auto int := 0;
        v_hor text; v_calc text[]; v_x int; v_ini int; v_virou boolean := false;
begin
  if v_uid is null or not public.rh_tela(v_uid, 'val') or not exists(select 1 from func_visiveis(v_uid) where funcionario_id = p_funcionario) then
    raise exception 'sem permissão para este colaborador'; end if;
  if p_acao not in ('ajustar','falta','justificar','ok') then raise exception 'ação inválida'; end if;
  select status into v_st from "18 - rh".tratativa where funcionario_id = p_funcionario and data = p_data;
  if v_st = 'validado' then raise exception 'dia já validado pela RH'; end if;
  select versao, horario into v_ver, v_hor from "18 - rh".ponto_dia where funcionario_id = p_funcionario and data = p_data;
  if v_ver is null then raise exception 'dia não encontrado'; end if;
  if p_acao = 'ajustar' then
    -- o gestor informa só entrada e saída; o almoço vem do horário previsto (2026-11-17).
    -- Sem intervalo no horário previsto (folga/DSR trabalhado), vale o intervalo que o gestor informar (2026-12-08).
    if coalesce(cardinality(p_marcacoes), 0) >= 2 then
      v_calc := "18 - rh".rh_ajuste_almoco(v_hor, array[p_marcacoes[1], p_marcacoes[cardinality(p_marcacoes)]]);
      if not (cardinality(v_calc) = 2 and cardinality(p_marcacoes) = 4) then p_marcacoes := v_calc; end if;
    end if;
    if coalesce(cardinality(p_marcacoes), 0) = 0 or cardinality(p_marcacoes) % 2 = 1 then
      raise exception 'informe pares de entrada e saída'; end if;
    -- ordem crescente, com UMA virada de meia-noite permitida (saída no dia seguinte)
    foreach m in array p_marcacoes loop
      v_x := hm(m);
      if v_x is null or v_x >= 1440 then raise exception 'horário inválido: %', m; end if;
      if v_virou then v_x := v_x + 1440; end if;
      if prev >= 0 and v_x <= prev then
        if v_virou then raise exception 'os horários precisam estar em ordem (só uma virada de meia-noite)'; end if;
        v_virou := true; v_x := v_x + 1440;
      end if;
      if v_ini is null then v_ini := v_x; end if;
      prev := v_x;
    end loop;
    if prev - v_ini >= 1440 then raise exception 'a jornada não pode passar de 24h'; end if;
  else p_marcacoes := null; end if;
  if p_acao = 'justificar' and coalesce(trim(p_motivo), '') = '' then raise exception 'informe o motivo'; end if;
  select i.tipos into v_tipos from "18 - rh".inconsistencias(p_data, p_data) i where i.funcionario_id = p_funcionario;
  insert into "18 - rh".tratativa as t (funcionario_id, data, tipos, acao, marcacoes, motivo, obs, versao_dia, status, gestor_uuid, gestor_em)
  values (p_funcionario, p_data, coalesce(v_tipos, '{}'), p_acao, p_marcacoes, nullif(trim(p_motivo), ''), nullif(trim(p_obs), ''),
          v_ver, 'tratado', v_uid, now())
  on conflict (funcionario_id, data) do update set tipos = excluded.tipos, acao = excluded.acao, marcacoes = excluded.marcacoes,
    motivo = excluded.motivo, obs = excluded.obs, versao_dia = excluded.versao_dia, status = 'tratado',
    gestor_uuid = excluded.gestor_uuid, gestor_em = now(), rh_uuid = null, rh_em = null, rh_obs = null, auto_de = null;
  insert into "18 - rh".tratativa_evento (funcionario_id, data, evento, dados, por)
  values (p_funcionario, p_data, 'tratado', jsonb_build_object('acao', p_acao, 'marcacoes', p_marcacoes, 'motivo', p_motivo, 'obs', p_obs, 'tipos', v_tipos), v_uid);
  v_auto := "18 - rh".rh_deslig_sync(p_funcionario);
  return jsonb_build_object('ok', true, 'auto', v_auto);
end $xb$;
