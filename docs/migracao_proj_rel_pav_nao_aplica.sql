-- Projetos · "Não se aplica" no Relatório de Qualidade da Pavimentação (2026-12-11)
-- Além dos itens da pré-obra e do Relatório de Solda, o rel_pav (fase 5, ator Qualidade) aceita "Não se aplica" — obra sem
-- pavimento a recompor. Quem marca é o ator da etapa (proj_ator_pode: Qualidade no rel_pav). Mensagem de permissão pelo ator.
create or replace function public.app_proj_etapa_nao_aplica(p_kind text, p_gid bigint, p_chave text, p_nao_aplica boolean)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_id uuid := auth.uid(); v_tipo text; m record; it jsonb; v_nome text;
begin
  if v_id is null then raise exception 'nao autenticado'; end if;
  if p_nao_aplica is null then raise exception 'informe se a etapa se aplica'; end if;
  select tipo into v_tipo from "13 - projetos_obra".vw_iv where kind = p_kind and gid = p_gid;
  if v_tipo is null then raise exception 'intervenção não encontrada'; end if;
  select * into m from "13 - projetos_obra".etapa_modelo where tipo = v_tipo and chave = p_chave;
  if not found or not ((m.fase = 3 and m.natureza in ('doc','link')) or p_chave in ('rel_solda', 'rel_pav')) then
    raise exception 'esta etapa não tem "Não se aplica"'; end if;
  if not "13 - projetos_obra".proj_ator_pode(v_id, m.ator) then
    raise exception 'sem permissão (%)', case m.ator when 'eng' then 'Projetos · Engenharia' when 'qual' then 'Qualidade' else 'responsáveis de obras' end; end if;
  select x into it from jsonb_array_elements("13 - projetos_obra".proj_calc(p_kind, p_gid)->'itens') x where x->>'chave' = p_chave;
  if not (it->>'ativo')::boolean then raise exception 'esta etapa está fora do escopo'; end if;
  if not (it->>'aberta')::boolean then raise exception 'esta fase ainda não foi liberada'; end if;
  if p_nao_aplica and it->>'status' not in ('pendente','correcao') then
    raise exception 'só dá para marcar "não se aplica" em item pendente'; end if;
  if not p_nao_aplica and it->>'status' <> 'nao_aplica' then raise exception 'esta etapa não está como "não se aplica"'; end if;
  select coalesce(nome, email) into v_nome from public.perfil where id = v_id;
  insert into "13 - projetos_obra".intervencao_etapa (kind, gid, chave, status, status_em, por_uuid, por_nome)
  values (p_kind, p_gid, p_chave, case when p_nao_aplica then 'nao_aplica' else 'pendente' end, now(), v_id, v_nome)
  on conflict (kind, gid, chave) do update set status = excluded.status, status_em = now(), comentario = null,
    por_uuid = excluded.por_uuid, por_nome = excluded.por_nome, atualizado_em = now();
  insert into "13 - projetos_obra".intervencao_etapa_evento (kind, gid, chave, evento, por_uuid, por_nome)
  values (p_kind, p_gid, p_chave, case when p_nao_aplica then 'nao_aplica' else 'aplica' end, v_id, v_nome);
  perform "13 - projetos_obra".proj_fase_sync(p_kind, p_gid);
  return "13 - projetos_obra".proj_calc(p_kind, p_gid) - 'itens';
end $function$;
