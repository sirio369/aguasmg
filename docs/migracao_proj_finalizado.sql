-- Projetos · "Finalizado" na perfuração piloto e no puxamento (HDD) (2026-12-10)
-- O responsável de obras pode declarar a perfuração piloto (av_piloto) e o puxamento (av_pullback) como finalizados mesmo
-- sem bater 100% da metragem do projeto: é o ponto final da atividade e ela passa a contar 100%, independente dos
-- lançamentos. A metragem executada continua a real (Consolidador/RDO/extensão seguem pelos metros lançados).
--  - nó da árvore ganha fin=true + fin_por/fin_em (só pela RPC; gravar a árvore não muda — proj_arv_preserva)
--  - proj_no_pct: nó em metros com fin=true = 100% (exec_pct, proj_calc, Consolidador, RDO… herdam)
--  - app_proj_item_finalizar(p_kind,p_gid,p_chave,p_fin): só Obras; histórico em intervencao_etapa_evento

create or replace function "13 - projetos_obra".proj_no_pct(n jsonb)
 returns numeric language plpgsql immutable set search_path to 'public' as $function$
declare k text; s numeric := 0; c int := 0; x numeric; f jsonb;
begin
  if n is null or jsonb_typeof(n) <> 'object' then return null; end if;
  if n->>'ativo' = 'false' then return null; end if;
  k := n->>'k';
  if k = '%' then return least(greatest(coalesce((n->>'p')::numeric, 0), 0), 100);
  elsif k = 'm' then
    if n->>'fin' = 'true' then return 100; end if;   -- finalizado pela obra (2026-12-10)
    if coalesce((n->>'meta')::numeric, 0) <= 0 then return 0; end if;
    return least(greatest(coalesce((n->>'exec')::numeric, 0), 0) / (n->>'meta')::numeric * 100, 100);
  elsif k = 'g' then
    for f in select value from jsonb_array_elements(coalesce(n->'f', '[]'::jsonb)) loop
      x := "13 - projetos_obra".proj_no_pct(f);
      if x is not null then s := s + x; c := c + 1; end if;
    end loop;
    return case when c = 0 then 0 else s / c end;
  end if;
  return null;   -- reg / sel / doc
end $function$;

-- gravar a árvore mantém % / metragem já gravados (2026-12-09) e agora também o "finalizado" (só muda pela RPC)
create or replace function "13 - projetos_obra".proj_arv_preserva(p_new jsonb, p_old jsonb, p_top boolean default true)
 returns jsonb language plpgsql immutable set search_path to 'public' as $function$
declare out jsonb := '[]'::jsonb; r record; o jsonb;
begin
  if p_new is null or jsonb_typeof(p_new) <> 'array' or p_old is null or jsonb_typeof(p_old) <> 'array' then return p_new; end if;
  for r in
    select x, row_number() over (partition by coalesce(case when p_top then x->>'c' end, '#'||(x->>'n')) order by i) k, i
      from jsonb_array_elements(p_new) with ordinality t(x, i) order by i
  loop
    o := null;
    if jsonb_typeof(r.x) = 'object' then
      select y into o from (
        select y, row_number() over (partition by coalesce(case when p_top then y->>'c' end, '#'||(y->>'n')) order by j) k
          from jsonb_array_elements(p_old) with ordinality t2(y, j) where jsonb_typeof(y) = 'object') s
       where coalesce(case when p_top then y->>'c' end, '#'||(y->>'n')) = coalesce(case when p_top then r.x->>'c' end, '#'||(r.x->>'n'))
         and s.k = r.k limit 1;
    end if;
    if o is null then
      if jsonb_typeof(r.x) = 'object' then r.x := r.x - 'fin' - 'fin_por' - 'fin_em'; end if;
      out := out || jsonb_build_array(r.x); continue;
    end if;
    if r.x->>'k' = '%' and o->>'k' = '%' then r.x := jsonb_set(r.x, '{p}', coalesce(o->'p', '0'::jsonb));
    elsif r.x->>'k' = 'm' and o->>'k' = 'm' then r.x := jsonb_set(r.x, '{exec}', coalesce(o->'exec', '0'::jsonb));
    end if;
    r.x := (r.x - 'fin' - 'fin_por' - 'fin_em')
           || jsonb_strip_nulls(jsonb_build_object('fin', o->'fin', 'fin_por', o->'fin_por', 'fin_em', o->'fin_em'));
    if jsonb_typeof(r.x->'f') = 'array' and jsonb_typeof(o->'f') = 'array' then
      r.x := jsonb_set(r.x, '{f}', "13 - projetos_obra".proj_arv_preserva(r.x->'f', o->'f', false));
    end if;
    out := out || jsonb_build_array(r.x);
  end loop;
  return out;
end $function$;

alter table "13 - projetos_obra".intervencao_etapa_evento drop constraint if exists intervencao_etapa_evento_evento_check;
alter table "13 - projetos_obra".intervencao_etapa_evento add constraint intervencao_etapa_evento_evento_check
  check (evento = any (array['liberado','reaberto','enviado','aprovado','reprovado','removido','escopo','legado','fase',
                             'nao_aplica','aplica','metragem','finalizado','desfinalizado']));

create or replace function public.app_proj_item_finalizar(p_kind text, p_gid bigint, p_chave text, p_fin boolean)
returns jsonb language plpgsql security definer set search_path to 'public' as $$
declare v_id uuid := auth.uid(); v_nome text; v_arv jsonb; v_i int; v_n jsonb; v_pct numeric;
begin
  if v_id is null then raise exception 'nao autenticado'; end if;
  if not "13 - projetos_obra".proj_obras_pode(v_id) then raise exception 'só o responsável de obras finaliza a atividade'; end if;
  if p_chave not in ('av_piloto', 'av_pullback') then raise exception 'só a perfuração piloto e o puxamento podem ser finalizados'; end if;
  select arv into v_arv from "13 - projetos_obra".intervencao_estado where kind = p_kind and gid = p_gid for update;
  if v_arv is null or jsonb_typeof(v_arv) <> 'array' then raise exception 'intervenção sem árvore de execução'; end if;
  select (t.i - 1)::int, t.x into v_i, v_n from jsonb_array_elements(v_arv) with ordinality t(x, i) where t.x->>'c' = p_chave limit 1;
  if v_n is null or v_n->>'k' <> 'm' then raise exception 'atividade não encontrada nesta intervenção'; end if;
  if v_n->>'ativo' = 'false' then raise exception 'atividade fora do escopo'; end if;
  select coalesce(nullif(btrim(nome), ''), email) into v_nome from public.perfil where id = v_id;
  if coalesce(p_fin, false) then
    v_n := v_n || jsonb_build_object('fin', true, 'fin_por', v_nome, 'fin_em', now());
  else
    v_n := v_n - 'fin' - 'fin_por' - 'fin_em';
  end if;
  v_arv := jsonb_set(v_arv, array[v_i::text], v_n);
  update "13 - projetos_obra".intervencao_estado set arv = v_arv, atualizado_em = now(), atualizado_por = v_id
   where kind = p_kind and gid = p_gid returning exec_pct into v_pct;
  insert into "13 - projetos_obra".intervencao_etapa_evento (kind, gid, chave, evento, valor, por_uuid, por_nome)
  values (p_kind, p_gid, p_chave, case when p_fin then 'finalizado' else 'desfinalizado' end,
          coalesce(v_n->>'exec', '0') || ' de ' || coalesce(v_n->>'meta', '0') || ' m', v_id, v_nome);
  return jsonb_build_object('no', v_n, 'exec_pct', v_pct);
end $$;
revoke all on function public.app_proj_item_finalizar(text, bigint, text, boolean) from public, anon;
grant execute on function public.app_proj_item_finalizar(text, bigint, text, boolean) to authenticated;
