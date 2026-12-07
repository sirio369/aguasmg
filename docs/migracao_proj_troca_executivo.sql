-- ⚠️ SUBSTITUÍDO por migracao_proj_troca_docs.sql (vale para todos os documentos). Não aplicar este.
-- Projetos · troca do Projeto Executivo depois de aprovado (2026-12-02)
-- Pedido: na configuração da intervenção, a Engenharia pode trocar o PDF do Projeto Executivo mesmo
-- depois de aprovado pela Qualidade (e depois do Liberar). A troca reabre a aprovação: proj_etapa_envio
-- já volta a aprovação para 'aguardando' e o trigger proj_evento_aviso avisa a Qualidade (intervenção liberada).
-- Só o executivo ganha a exceção; os demais documentos seguem travados depois de aprovados.
create or replace function public.app_proj_etapa_enviar(p_kind text, p_gid bigint, p_chave text, p_valor text default null,
  p_folha text default null, p_nome text default null, p_path text default null)
returns jsonb language plpgsql security definer set search_path to 'public' as $function$
declare v_id uuid := auth.uid(); v_tipo text; m record; it jsonb; v_old text; v_valor text := p_valor;
        v_troca boolean := p_chave = 'executivo';   -- pode ser trocado a qualquer momento (volta p/ a fila da Qualidade)
begin
  if v_id is null then raise exception 'nao autenticado'; end if;
  select tipo into v_tipo from "13 - projetos_obra".vw_iv where kind = p_kind and gid = p_gid;
  if v_tipo is null then raise exception 'intervenção não encontrada'; end if;
  select * into m from "13 - projetos_obra".etapa_modelo where tipo = v_tipo and chave = p_chave;
  if not found or m.natureza not in ('doc','link','os') then raise exception 'etapa inválida'; end if;
  if not "13 - projetos_obra".proj_ator_pode(v_id, m.ator) then
    raise exception 'sem permissão (%)', case m.ator when 'eng' then 'Projetos · Engenharia' when 'qual' then 'Qualidade' else 'responsáveis de obras' end;
  end if;
  select x into it from jsonb_array_elements("13 - projetos_obra".proj_calc(p_kind, p_gid)->'itens') x where x->>'chave' = p_chave;
  if not (it->>'ativo')::boolean then raise exception 'esta etapa está fora do escopo'; end if;
  if not v_troca and not (it->>'aberta')::boolean then raise exception 'esta etapa ainda não foi liberada'; end if;
  if not v_troca and exists (select 1 from "13 - projetos_obra".intervencao_etapa e join "13 - projetos_obra".etapa_modelo a
               on a.tipo = v_tipo and a.chave = e.chave and a.natureza = 'aprovacao' and a.aprova = p_chave
             where e.kind = p_kind and e.gid = p_gid and e.status = 'aprovado') then
    raise exception 'já aprovado pela Qualidade — não pode ser trocado'; end if;
  if m.natureza = 'doc' then
    if nullif(btrim(p_path), '') is null then raise exception 'anexe o arquivo'; end if;
    if m.pede_folha and coalesce(p_folha, '') not in ('A0','A1','A2','A3','A4') then raise exception 'escolha o tamanho da folha (A0 a A4)'; end if;
    select path into v_old from "13 - projetos_obra".intervencao_documento where kind = p_kind and gid = p_gid and tipo = p_chave;
    insert into "13 - projetos_obra".intervencao_documento (kind, gid, tipo, nome, path, folha, atualizado_por)
    values (p_kind, p_gid, p_chave, p_nome, p_path, case when m.pede_folha then p_folha end, v_id)
    on conflict (kind, gid, tipo) do update set nome = excluded.nome, path = excluded.path, folha = excluded.folha,
      atualizado_em = now(), atualizado_por = v_id;
    v_valor := null;
  elsif m.natureza = 'link' then
    v_valor := btrim(coalesce(p_valor, ''));
    if v_valor !~* '^https://\S+$' then raise exception 'informe o link completo (https://…)'; end if;
  else
    v_valor := regexp_replace(coalesce(p_valor, ''), '\D', '', 'g');
    if v_valor = '' then raise exception 'informe o número da OS SIGOS'; end if;
  end if;
  -- envio = documento 'enviado' + aprovação de volta a 'aguardando' (fila da Qualidade) + evento (aviso)
  perform "13 - projetos_obra".proj_etapa_envio(p_kind, p_gid, v_tipo, p_chave, v_id, v_valor,
    case when m.pede_folha then p_folha end, case when m.natureza = 'doc' then p_path end, case when m.natureza = 'doc' then p_nome end);
  perform "13 - projetos_obra".proj_fase_sync(p_kind, p_gid);
  return jsonb_build_object('ok', true, 'old_path', case when v_old is distinct from p_path then v_old end,
    'pipeline', "13 - projetos_obra".proj_calc(p_kind, p_gid) - 'itens');
end $function$;
