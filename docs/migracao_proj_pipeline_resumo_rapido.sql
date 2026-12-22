-- Projetos — app_proj_pipeline_resumo de ~7 s para ~1 s (2026-12-22). Mesmo resultado, mesma assinatura.
-- O proj_calc (STABLE) ficava numa subconsulta que o planejador embutia: era recalculado a cada uso de "c" (~8 vezes por
-- intervenção), perto do limite de 8 s do papel authenticated. Estourando, o app fica sem pipeline e mostra "Execução fechada".
-- "as materialized" garante 1 cálculo por intervenção.
create or replace function public.app_proj_pipeline_resumo() returns jsonb
 language plpgsql security definer set search_path to 'public' as $function$
begin
  if auth.uid() is null then raise exception 'nao autenticado'; end if;
  return coalesce((
    with t as materialized (select "13 - projetos_obra".proj_calc(kind, gid) c from "13 - projetos_obra".vw_iv)
    select jsonb_agg((c - 'itens') || jsonb_build_object('os',
           (select nullif(btrim(e.valor), '') from "13 - projetos_obra".intervencao_etapa e
             where e.kind = c->>'kind' and e.gid = (c->>'gid')::bigint and e.chave = 'os_sigos' limit 1),
           'asbuilt_m',
           (select nullif(btrim(e.valor), '') from "13 - projetos_obra".intervencao_etapa e
             where e.kind = c->>'kind' and e.gid = (c->>'gid')::bigint and e.chave = 'as_built' limit 1),
           'medicao', "13 - projetos_obra".proj_medicao_json(c->>'kind', (c->>'gid')::bigint))
         order by c->>'kind', (c->>'gid')::bigint)
    from t where c is not null), '[]'::jsonb);
end $function$;
