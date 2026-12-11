-- Projetos · aprovar item de intervenção LEGADO (2026-12-11)
-- Bug: em intervenção legado, o proj_calc marca os itens pendentes das fases 1–3 como pend_legado (e acionavel=false) para não
-- entrarem em fila/prazo; a tela mostra Aprovar/Reprovar, mas app_proj_etapa_avaliar só aceitava acionavel → "não há documento
-- aguardando esta aprovação" (ex.: Vistoria cautelar da CON-06-AL-16-F14). Agora aceita acionavel OU pend_legado (os dois
-- exigem a etapa de aprovação ativa e com status 'aguardando').
create or replace function public.app_proj_etapa_avaliar(p_kind text, p_gid bigint, p_chave text, p_aprovado boolean, p_comentario text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_id uuid := auth.uid(); v_tipo text; m record; it jsonb; v_nome text; v_com text := nullif(btrim(p_comentario), '');
begin
  if v_id is null then raise exception 'nao autenticado'; end if;
  if not "8 - coleta_campo".pav_qualidade_pode(v_id) then raise exception 'sem permissão (Qualidade)'; end if;
  if p_aprovado is null then raise exception 'informe aprovado ou reprovado'; end if;
  select tipo into v_tipo from "13 - projetos_obra".vw_iv where kind = p_kind and gid = p_gid;
  if v_tipo is null then raise exception 'intervenção não encontrada'; end if;
  select * into m from "13 - projetos_obra".etapa_modelo where tipo = v_tipo and chave = p_chave;
  if not found or m.natureza <> 'aprovacao' then raise exception 'etapa inválida'; end if;
  select x into it from jsonb_array_elements("13 - projetos_obra".proj_calc(p_kind, p_gid)->'itens') x where x->>'chave' = p_chave;
  if not (coalesce((it->>'acionavel')::boolean, false) or coalesce((it->>'pend_legado')::boolean, false)) then
    raise exception 'não há documento aguardando esta aprovação'; end if;
  if not p_aprovado and v_com is null then raise exception 'descreva o motivo da reprovação'; end if;
  select coalesce(nome, email) into v_nome from public.perfil where id = v_id;
  update "13 - projetos_obra".intervencao_etapa set status = case when p_aprovado then 'aprovado' else 'reprovado' end,
    status_em = now(), por_uuid = v_id, por_nome = v_nome, comentario = v_com, atualizado_em = now()
   where kind = p_kind and gid = p_gid and chave = p_chave;
  if not p_aprovado then
    update "13 - projetos_obra".intervencao_etapa set status = 'correcao', status_em = now(), atualizado_em = now()
     where kind = p_kind and gid = p_gid and chave = m.aprova;
  end if;
  insert into "13 - projetos_obra".intervencao_etapa_evento (kind, gid, chave, evento, comentario, por_uuid, por_nome)
  values (p_kind, p_gid, p_chave, case when p_aprovado then 'aprovado' else 'reprovado' end, v_com, v_id, v_nome);
  perform "13 - projetos_obra".proj_fase_sync(p_kind, p_gid);
  return "13 - projetos_obra".proj_calc(p_kind, p_gid) - 'itens';
end $function$;
