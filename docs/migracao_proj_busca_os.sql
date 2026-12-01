-- Projetos › busca de intervenções pela OS SIGOS: o resumo do pipeline passa a devolver o nº da OS (`os`). Só leitura; sem isso a busca funciona nos demais campos.
create or replace function public.app_proj_pipeline_resumo() returns jsonb
 language plpgsql security definer set search_path to 'public' as $f$
begin
  if auth.uid() is null then raise exception 'nao autenticado'; end if;
  return coalesce((select jsonb_agg((c - 'itens') || jsonb_build_object('os',
           (select nullif(btrim(e.valor), '') from "13 - projetos_obra".intervencao_etapa e
             where e.kind = c->>'kind' and e.gid = (c->>'gid')::bigint and e.chave = 'os_sigos' limit 1))
         order by c->>'kind', (c->>'gid')::bigint)
    from (select "13 - projetos_obra".proj_calc(kind, gid) c from "13 - projetos_obra".vw_iv) t where c is not null), '[]'::jsonb);
end $f$;
