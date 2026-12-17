-- Projetos · identificação de PDFs repetidos (2026-12-10)
-- Muita intervenção tem o MESMO arquivo anexado em mais de uma etapa (ex.: Projeto Executivo + Plano de furo; 49 intervenções,
-- 54 cópias a mais em 10/12). O relatório consolidado passa a incluir cada arquivo uma vez só e o anexo avisa quando o PDF já
-- está em outra etapa. Identidade do arquivo = eTag (MD5) + tamanho do objeto no Storage (`storage.objects.metadata`).
-- app_proj_docs_hash(p_kind, p_gid, p_path): {docs:[{tipo,path,hash}]} dos anexos da intervenção (1º PDF + extras) e, se
-- p_path vier (arquivo recém-enviado, ainda não gravado como documento), {novo: hash} — só caminhos da própria intervenção.
create or replace function public.app_proj_docs_hash(p_kind text, p_gid bigint, p_path text default null)
returns jsonb language plpgsql stable security definer set search_path to 'public' as $$
declare v_pref text := 'projetos/' || p_kind || '/' || p_gid || '/';
begin
  if auth.uid() is null then raise exception 'nao autenticado'; end if;
  return jsonb_build_object(
    'docs', coalesce((select jsonb_agg(jsonb_build_object('tipo', d.tipo, 'path', d.path,
              'hash', (o.metadata->>'eTag') || ':' || (o.metadata->>'size')) order by d.tipo)
            from (select tipo, path from "13 - projetos_obra".intervencao_documento where kind = p_kind and gid = p_gid
                  union all
                  select tipo, path from "13 - projetos_obra".intervencao_documento_extra where kind = p_kind and gid = p_gid) d
            left join storage.objects o on o.bucket_id = 'fotos-campo' and o.name = d.path), '[]'::jsonb),
    'novo', case when p_path is not null and left(p_path, length(v_pref)) = v_pref then
              (select (o.metadata->>'eTag') || ':' || (o.metadata->>'size') from storage.objects o
                where o.bucket_id = 'fotos-campo' and o.name = p_path) end);
end $$;
revoke all on function public.app_proj_docs_hash(text, bigint, text) from public, anon;
grant execute on function public.app_proj_docs_hash(text, bigint, text) to authenticated;
