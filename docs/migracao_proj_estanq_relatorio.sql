-- Projetos · Teste de estanqueidade = relatório (2026-12-11)
-- A etapa de topo av_estanqueidade deixa de ser lançada em % + foto: Obras anexa o relatório (PDF) e a etapa conta 100%.
-- O relatório fica no próprio nó (rel = {path, nome, por, em}); remover o relatório volta a etapa a 0%.
-- Quem já estava em 100% por lançamentos antigos continua em 100% (o histórico não é apagado).
alter table "13 - projetos_obra".intervencao_etapa_evento drop constraint if exists intervencao_etapa_evento_evento_check;
alter table "13 - projetos_obra".intervencao_etapa_evento add constraint intervencao_etapa_evento_evento_check
  check (evento = any (array['liberado','reaberto','enviado','aprovado','reprovado','removido','escopo','legado','fase','nao_aplica',
                             'aplica','metragem','finalizado','desfinalizado','relatorio','relatorio_removido']));

create or replace function public.app_proj_estanq_relatorio(p_kind text, p_gid bigint, p_path text, p_nome text)
returns jsonb language plpgsql security definer set search_path to 'public' as $$
declare v_id uuid := auth.uid(); v_nome text; v_arv jsonb; v_i int; v_n jsonb; v_pct numeric; v_old text;
begin
  if v_id is null then raise exception 'nao autenticado'; end if;
  if not "13 - projetos_obra".proj_obras_pode(v_id) then raise exception 'só o responsável de obras anexa o relatório'; end if;
  if p_path is not null and p_path not like 'projetos/' || p_kind || '/' || p_gid || '/%' then raise exception 'arquivo inválido'; end if;
  select arv into v_arv from "13 - projetos_obra".intervencao_estado where kind = p_kind and gid = p_gid for update;
  if v_arv is null or jsonb_typeof(v_arv) <> 'array' then raise exception 'intervenção sem árvore de execução'; end if;
  select (t.i - 1)::int, t.x into v_i, v_n from jsonb_array_elements(v_arv) with ordinality t(x, i)
   where t.x->>'c' = 'av_estanqueidade' or (t.x->>'c' is null and t.x->>'k' = '%' and t.x->>'n' ilike 'teste de estanqueidade%')
   order by (t.x->>'c' is null), t.i limit 1;
  if v_n is null then raise exception 'esta intervenção não tem teste de estanqueidade'; end if;
  if v_n->>'ativo' = 'false' then raise exception 'teste de estanqueidade fora do escopo'; end if;
  v_old := v_n->'rel'->>'path';
  select coalesce(nullif(btrim(nome), ''), email) into v_nome from public.perfil where id = v_id;
  if p_path is not null then
    v_n := v_n || jsonb_build_object('c', 'av_estanqueidade', 'p', 100,
             'rel', jsonb_build_object('path', p_path, 'nome', coalesce(nullif(btrim(p_nome), ''), 'Relatório'), 'por', v_nome, 'em', now()));
  else
    if v_old is null then raise exception 'não há relatório para remover'; end if;
    v_n := (v_n - 'rel') || jsonb_build_object('c', 'av_estanqueidade', 'p', 0);
  end if;
  v_arv := jsonb_set(v_arv, array[v_i::text], v_n);
  update "13 - projetos_obra".intervencao_estado set arv = v_arv, atualizado_em = now(), atualizado_por = v_id
   where kind = p_kind and gid = p_gid returning exec_pct into v_pct;
  insert into "13 - projetos_obra".intervencao_etapa_evento (kind, gid, chave, evento, valor, por_uuid, por_nome)
  values (p_kind, p_gid, 'av_estanqueidade', case when p_path is null then 'relatorio_removido' else 'relatorio' end,
          coalesce(p_nome, v_old), v_id, v_nome);
  return jsonb_build_object('no', v_n, 'exec_pct', v_pct, 'old_path', case when v_old is distinct from p_path then v_old end);
end $$;
revoke all on function public.app_proj_estanq_relatorio(text, bigint, text, text) from public, anon;
grant execute on function public.app_proj_estanq_relatorio(text, bigint, text, text) to authenticated;

-- gravar a árvore pela tela não apaga o relatório (igual ao "finalizado")
create or replace function "13 - projetos_obra".proj_arv_preserva(p_new jsonb, p_old jsonb, p_top boolean default true)
returns jsonb language plpgsql immutable set search_path to 'public' as $$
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
      if jsonb_typeof(r.x) = 'object' then r.x := r.x - 'fin' - 'fin_por' - 'fin_em' - 'rel'; end if;
      out := out || jsonb_build_array(r.x); continue;
    end if;
    if r.x->>'k' = '%' and o->>'k' = '%' then r.x := jsonb_set(r.x, '{p}', coalesce(o->'p', '0'::jsonb));
    elsif r.x->>'k' = 'm' and o->>'k' = 'm' then r.x := jsonb_set(r.x, '{exec}', coalesce(o->'exec', '0'::jsonb));
    end if;
    r.x := (r.x - 'fin' - 'fin_por' - 'fin_em' - 'rel')
           || jsonb_strip_nulls(jsonb_build_object('fin', o->'fin', 'fin_por', o->'fin_por', 'fin_em', o->'fin_em', 'rel', o->'rel'));
    if jsonb_typeof(r.x->'f') = 'array' and jsonb_typeof(o->'f') = 'array' then
      r.x := jsonb_set(r.x, '{f}', "13 - projetos_obra".proj_arv_preserva(r.x->'f', o->'f', false));
    end if;
    out := out || jsonb_build_array(r.x);
  end loop;
  return out;
end $$;
