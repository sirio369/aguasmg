-- Projetos: o acumulado da árvore passa a seguir só os lançamentos (2026-12-09)
--
-- Problema: o app grava a árvore inteira (app_proj_estado_set / app_proj_liberar). Uma tela com a árvore
-- antiga ou errada sobrescrevia o acumulado: puxamentos com ~80 m a mais (gids 392, 394–397, 456, 457) e
-- um piloto que perdeu 176 m (gid 279), sem nenhum lançamento por trás.
--
-- Agora:
-- 1) app_proj_avanco_registrar soma o valor na árvore gravada (proj_avanco_arv_soma; % para em 100).
-- 2) app_proj_estado_set e app_proj_liberar mantêm o % / a metragem executada que já estão gravados
--    (proj_arv_preserva); da árvore enviada pelo app valem só escopo, registros, tipos e estrutura.
--    Nó que não existe na árvore gravada (vala nova, peça nova, formato antigo convertido) fica como veio.
-- 3) Correção dos 8 valores (backup em "13 - projetos_obra"._bkp_proj_estado_20261209_acumulado).

-- mantém p (%) e exec (m) da árvore gravada; casa a etapa de topo pela chave `c` e o resto pelo nome
-- (n-ésimo nó de mesmo nome entre irmãos)
create or replace function "13 - projetos_obra".proj_arv_preserva(p_new jsonb, p_old jsonb, p_top boolean default true)
 returns jsonb
 language plpgsql
 immutable
 set search_path to 'public'
as $function$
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
    if o is null then out := out || jsonb_build_array(r.x); continue; end if;
    if r.x->>'k' = '%' and o->>'k' = '%' then r.x := jsonb_set(r.x, '{p}', coalesce(o->'p', '0'::jsonb));
    elsif r.x->>'k' = 'm' and o->>'k' = 'm' then r.x := jsonb_set(r.x, '{exec}', coalesce(o->'exec', '0'::jsonb));
    end if;
    if jsonb_typeof(r.x->'f') = 'array' and jsonb_typeof(o->'f') = 'array' then
      r.x := jsonb_set(r.x, '{f}', "13 - projetos_obra".proj_arv_preserva(r.x->'f', o->'f', false));
    end if;
    out := out || jsonb_build_array(r.x);
  end loop;
  return out;
end $function$;
revoke all on function "13 - projetos_obra".proj_arv_preserva(jsonb, jsonb, boolean) from public, anon, authenticated;

-- % acima de 100 volta para 100 (igual o app faz ao lançar)
create or replace function "13 - projetos_obra".proj_arv_teto(n jsonb)
 returns jsonb
 language plpgsql
 immutable
 set search_path to 'public'
as $function$
declare out jsonb := '[]'::jsonb; f jsonb;
begin
  if n is null then return n; end if;
  if jsonb_typeof(n) = 'array' then
    for f in select value from jsonb_array_elements(n) loop out := out || jsonb_build_array("13 - projetos_obra".proj_arv_teto(f)); end loop;
    return out;
  end if;
  if jsonb_typeof(n) <> 'object' then return n; end if;
  if n->>'k' = '%' and coalesce((n->>'p')::numeric, 0) > 100 then n := jsonb_set(n, '{p}', '100'::jsonb); end if;
  if jsonb_typeof(n->'f') = 'array' then n := jsonb_set(n, '{f}', "13 - projetos_obra".proj_arv_teto(n->'f')); end if;
  return n;
end $function$;
revoke all on function "13 - projetos_obra".proj_arv_teto(jsonb) from public, anon, authenticated;

-- soma um lançamento novo na árvore gravada; false = nó não encontrado (o app grava o valor na próxima
-- gravação da árvore, porque o nó não casa com a árvore antiga)
create or replace function "13 - projetos_obra".proj_avanco_arv_soma(p_kind text, p_gid bigint, p_caminho text, p_etapa text, p_valor numeric)
 returns boolean
 language plpgsql
 security definer
 set search_path to 'public', '13 - projetos_obra'
as $function$
declare v_arv jsonb; v_new jsonb := '[]'::jsonb; f jsonb; v_top jsonb; v_parts text[]; v_cam text;
begin
  if coalesce(p_valor, 0) = 0 then return true; end if;
  select arv into v_arv from "13 - projetos_obra".intervencao_estado where kind = p_kind and gid = p_gid for update;
  if v_arv is null or jsonb_typeof(v_arv) <> 'array' then return false; end if;
  v_parts := string_to_array(coalesce(p_caminho, ''), ' › ');
  select x into v_top from jsonb_array_elements(v_arv) x where p_etapa is not null and x->>'c' = p_etapa limit 1;
  if v_top is not null then v_parts[1] := v_top->>'n'; end if;
  v_cam := array_to_string(v_parts, ' › ');
  for f in select value from jsonb_array_elements(v_arv) loop
    v_new := v_new || jsonb_build_array(public.fisc_arv_ajusta(f, null, jsonb_build_object(v_cam, -p_valor)));
  end loop;
  if v_new = v_arv then return false; end if;
  update "13 - projetos_obra".intervencao_estado set arv = "13 - projetos_obra".proj_arv_teto(v_new) where kind = p_kind and gid = p_gid;
  return true;
end $function$;
revoke all on function "13 - projetos_obra".proj_avanco_arv_soma(text, bigint, text, text, numeric) from public, anon, authenticated;

-- as 3 RPCs: troca de trecho exato (recusa se o trecho não estiver lá)
do $mig$
declare d text; a text; b text;
begin
  -- 1) registrar soma na árvore
  d := pg_get_functiondef('public.app_proj_avanco_registrar(text,bigint,text,text,text,text,text,text,text,numeric,text,text,text[],text,timestamp with time zone)'::regprocedure);
  a := E'  returning * into v_row;\n  return to_jsonb(v_row);';
  b := E'  returning * into v_row;\n  -- 2026-12-09: o acumulado da árvore segue o lançamento (o app não grava mais % / metragem)\n  perform "13 - projetos_obra".proj_avanco_arv_soma(p_kind, p_gid, p_caminho, v_row.etapa, p_valor);\n  return to_jsonb(v_row);';
  if position(a in d) = 0 then raise exception 'registrar: trecho não encontrado'; end if;
  execute replace(d, a, b);

  -- 2) estado_set preserva o acumulado gravado
  d := pg_get_functiondef('public.app_proj_estado_set(text,bigint,jsonb,boolean,text)'::regprocedure);
  a := E'  v_lock := coalesce(v_lock_old, false);';
  b := E'  -- 2026-12-09: % e metragem executada só mudam por lançamento; vale o que está gravado\n  if jsonb_typeof(v_arv_old) = \'array\' then p_arv := "13 - projetos_obra".proj_arv_preserva(p_arv, v_arv_old); end if;\n  v_lock := coalesce(v_lock_old, false);';
  if position(a in d) = 0 then raise exception 'estado_set: trecho não encontrado'; end if;
  execute replace(d, a, b);

  -- 3) liberar/reabrir também
  d := pg_get_functiondef('public.app_proj_liberar(text,bigint,boolean,jsonb)'::regprocedure);
  a := 'arv = coalesce(p_arv, arv),';
  b := 'arv = coalesce("13 - projetos_obra".proj_arv_preserva(p_arv, arv), arv),';
  if position(a in d) = 0 then raise exception 'liberar: trecho não encontrado'; end if;
  execute replace(d, a, b);
end $mig$;

-- 3) correção dos 8 valores que não batiam com os lançamentos (intervenções não-legado)
create table if not exists "13 - projetos_obra"._bkp_proj_estado_20261209_acumulado as
  select * from "13 - projetos_obra".intervencao_estado where kind = 'linha' and gid in (279, 392, 394, 395, 396, 397, 456, 457);
update "13 - projetos_obra".intervencao_estado e
   set arv = (select jsonb_agg(case when q->>'k' = 'm' and q->>'c' is not null
                                    then jsonb_set(q, '{exec}', to_jsonb(coalesce((select sum(a.valor) from "13 - projetos_obra".intervencao_avanco a
                                                                                     where a.kind = e.kind and a.gid = e.gid and a.etapa = q->>'c'), 0)))
                                    else q end order by i)
                from jsonb_array_elements(e.arv) with ordinality t(q, i))
 where e.kind = 'linha' and e.gid in (279, 392, 394, 395, 396, 397, 456, 457);
