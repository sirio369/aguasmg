-- Projetos · trocar QUALQUER documento (PDF) depois de aprovado (2026-12-02) — substitui migracao_proj_troca_executivo.sql
-- Pedido: depois do Projeto Executivo (PR #497), "os outros arquivos também podem ser trocados depois de aprovados".
-- Regra: todo documento de etapa (natureza 'doc', qualquer fase) pode ser trocado por quem é o ator dele, mesmo aprovado
-- pela Qualidade e com a fase 1 já fechada pelo Liberar. A troca passa por proj_etapa_envio → aprovação volta a
-- 'aguardando' (fila projeto_qual) + evento 'enviado' (trigger avisa a Qualidade se a intervenção está liberada).
-- PDFs a mais do Encerramento: adicionar/remover também vale com o documento aprovado e reabre a aprovação.
-- Link da vistoria e OS SIGOS não mudam (não são arquivo).

create or replace function public.app_proj_etapa_enviar(p_kind text, p_gid bigint, p_chave text, p_valor text default null,
  p_folha text default null, p_nome text default null, p_path text default null)
returns jsonb language plpgsql security definer set search_path to 'public' as $function$
declare v_id uuid := auth.uid(); v_tipo text; m record; it jsonb; v_old text; v_valor text := p_valor; v_troca boolean;
begin
  if v_id is null then raise exception 'nao autenticado'; end if;
  select tipo into v_tipo from "13 - projetos_obra".vw_iv where kind = p_kind and gid = p_gid;
  if v_tipo is null then raise exception 'intervenção não encontrada'; end if;
  select * into m from "13 - projetos_obra".etapa_modelo where tipo = v_tipo and chave = p_chave;
  if not found or m.natureza not in ('doc','link','os') then raise exception 'etapa inválida'; end if;
  v_troca := m.natureza = 'doc';   -- documento (PDF) pode ser trocado a qualquer momento; se aprovado, volta p/ a fila da Qualidade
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

create or replace function public.app_proj_doc_extra_add(p_kind text, p_gid bigint, p_chave text, p_nome text, p_path text, p_folha text default null)
returns jsonb language plpgsql security definer set search_path to 'public' as $function$
declare v_id uuid := auth.uid(); v_tipo text; m record; it jsonb; d record; v_folha text;
begin
  if v_id is null then raise exception 'nao autenticado'; end if;
  select tipo into v_tipo from "13 - projetos_obra".vw_iv where kind = p_kind and gid = p_gid;
  if v_tipo is null then raise exception 'intervenção não encontrada'; end if;
  select * into m from "13 - projetos_obra".etapa_modelo where tipo = v_tipo and chave = p_chave;
  if not found or m.natureza <> 'doc' or m.fase <> 5 then raise exception 'só documentos do Encerramento aceitam mais de um PDF'; end if;
  if not "13 - projetos_obra".proj_ator_pode(v_id, m.ator) then
    raise exception 'sem permissão (%)', case m.ator when 'eng' then 'Projetos · Engenharia' when 'qual' then 'Qualidade' else 'responsáveis de obras' end;
  end if;
  select x into it from jsonb_array_elements("13 - projetos_obra".proj_calc(p_kind, p_gid)->'itens') x where x->>'chave' = p_chave;
  if not (it->>'ativo')::boolean then raise exception 'esta etapa está fora do escopo'; end if;
  -- (2026-12-02) sem trava de "já aprovado": o envio abaixo devolve a aprovação para 'aguardando'
  if nullif(btrim(p_path), '') is null then raise exception 'anexe o arquivo'; end if;
  select * into d from "13 - projetos_obra".intervencao_documento where kind = p_kind and gid = p_gid and tipo = p_chave;
  if not found then raise exception 'anexe o primeiro PDF antes'; end if;
  v_folha := case when m.pede_folha then p_folha end;
  if m.pede_folha and coalesce(v_folha, '') not in ('A0','A1','A2','A3','A4') then raise exception 'escolha o tamanho da folha (A0 a A4)'; end if;
  insert into "13 - projetos_obra".intervencao_documento_extra (kind, gid, tipo, nome, path, folha, enviado_por)
  values (p_kind, p_gid, p_chave, p_nome, p_path, v_folha, v_id);
  perform "13 - projetos_obra".proj_etapa_envio(p_kind, p_gid, v_tipo, p_chave, v_id, null, d.folha, p_path, p_nome);
  perform "13 - projetos_obra".proj_fase_sync(p_kind, p_gid);
  return jsonb_build_object('ok', true);
end $function$;

create or replace function public.app_proj_doc_extra_remover(p_id uuid)
returns text language plpgsql security definer set search_path to 'public' as $function$
declare v_id uuid := auth.uid(); x record; v_tipo text; m record; v_nome text; d record; v_aprov boolean;
begin
  if v_id is null then raise exception 'nao autenticado'; end if;
  select * into x from "13 - projetos_obra".intervencao_documento_extra where id = p_id;
  if not found then raise exception 'arquivo não encontrado'; end if;
  select tipo into v_tipo from "13 - projetos_obra".vw_iv where kind = x.kind and gid = x.gid;
  select * into m from "13 - projetos_obra".etapa_modelo where tipo = v_tipo and chave = x.tipo;
  if not found or not "13 - projetos_obra".proj_ator_pode(v_id, m.ator) then raise exception 'sem permissão'; end if;
  select exists (select 1 from "13 - projetos_obra".intervencao_etapa e join "13 - projetos_obra".etapa_modelo a
                   on a.tipo = v_tipo and a.chave = e.chave and a.natureza = 'aprovacao' and a.aprova = x.tipo
                 where e.kind = x.kind and e.gid = x.gid and e.status = 'aprovado') into v_aprov;
  delete from "13 - projetos_obra".intervencao_documento_extra where id = p_id;
  select coalesce(nome, email) into v_nome from public.perfil where id = v_id;
  insert into "13 - projetos_obra".intervencao_etapa_evento (kind, gid, chave, evento, arquivo, nome_arquivo, por_uuid, por_nome)
  values (x.kind, x.gid, x.tipo, 'removido', x.path, x.nome, v_id, v_nome);
  -- (2026-12-02) tirar PDF de documento aprovado muda o que foi aprovado → reenvia (aprovação volta para 'aguardando')
  if v_aprov then
    select * into d from "13 - projetos_obra".intervencao_documento where kind = x.kind and gid = x.gid and tipo = x.tipo;
    perform "13 - projetos_obra".proj_etapa_envio(x.kind, x.gid, v_tipo, x.tipo, v_id, null, d.folha, d.path, d.nome);
    perform "13 - projetos_obra".proj_fase_sync(x.kind, x.gid);
  end if;
  return x.path;
end $function$;
