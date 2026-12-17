-- Projetos · "Finalizado" em árvore antiga (2026-12-11)
-- Árvore gravada antes das chaves estáveis (ex.: linha 23, salva em 30/10) não tem `c` nas etapas de topo e usa o nome
-- antigo "Perfuração piloto (pilot bore)"; a tela reconcilia e mostra o botão, mas a RPC procurava só por `c` →
-- "atividade não encontrada nesta intervenção". Agora, sem `c`, acha pelo nome e grava o `c` no nó (assim o próximo
-- salvamento da árvore pela tela, que já manda `c`, casa com ele e mantém o "finalizado").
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
  if v_n is null then   -- árvore antiga, sem chave estável: pelo nome da etapa de topo
    select (t.i - 1)::int, t.x into v_i, v_n from jsonb_array_elements(v_arv) with ordinality t(x, i)
     where t.x->>'c' is null and t.x->>'k' = 'm'
       and t.x->>'n' ilike case p_chave when 'av_piloto' then 'perfura%piloto%' else 'puxamento%' end
     order by t.i limit 1;
    if v_n is not null then v_n := v_n || jsonb_build_object('c', p_chave); end if;
  end if;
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
