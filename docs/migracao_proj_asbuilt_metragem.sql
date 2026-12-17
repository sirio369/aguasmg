-- Projetos · metragem do As built (2026-12-10)
-- A metragem informada no anexo do As built é a extensão final e oficial da intervenção (vai p/ o cabeçalho do
-- relatório consolidado: metragem do projeto × metragem do as built). Fica em intervencao_etapa.valor da etapa
-- 'as_built' (texto com ponto decimal, ex. '194.85'), que o proj_calc já devolve em itens[].valor.
--  1) app_proj_etapa_enviar: no 'as_built' o p_valor (metragem, > 0) é obrigatório e é gravado; os outros
--     documentos seguem com valor nulo.
--  2) app_proj_asbuilt_metragem: corrige só a metragem, sem reenviar o PDF (não reabre a aprovação).
--     Mesma permissão de quem anexa o As built (ator da etapa). Grava evento 'metragem' no histórico.

alter table "13 - projetos_obra".intervencao_etapa_evento drop constraint intervencao_etapa_evento_evento_check;
alter table "13 - projetos_obra".intervencao_etapa_evento add constraint intervencao_etapa_evento_evento_check
  check (evento = any (array['liberado','reaberto','enviado','aprovado','reprovado','removido','escopo','legado','fase','nao_aplica','aplica','metragem']));

-- metragem em texto → texto normalizado ('1.234,56' | '194,85' | '194.85' → '1234.56' | '194.85'); null se inválida/≤ 0
create or replace function "13 - projetos_obra".proj_metragem_norm(p text)
returns text language plpgsql immutable set search_path to 'public' as $$
declare s text := btrim(coalesce(p, '')); n numeric;
begin
  s := regexp_replace(s, '\s|m$', '', 'gi');
  if s ~ ',' then s := replace(replace(s, '.', ''), ',', '.'); end if;   -- formato BR: ponto = milhar
  if s !~ '^\d+(\.\d+)?$' then return null; end if;
  n := round(s::numeric, 2);
  if n <= 0 then return null; end if;
  return trim(trailing '.' from trim(trailing '0' from n::text));
end $$;

CREATE OR REPLACE FUNCTION public.app_proj_etapa_enviar(p_kind text, p_gid bigint, p_chave text, p_valor text DEFAULT NULL::text, p_folha text DEFAULT NULL::text, p_nome text DEFAULT NULL::text, p_path text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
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
    -- As built: a metragem final (m) vem junto do arquivo
    if p_chave = 'as_built' then
      v_valor := "13 - projetos_obra".proj_metragem_norm(p_valor);
      if v_valor is null then raise exception 'informe a metragem do as built (m)'; end if;
    else
      v_valor := null;
    end if;
    select path into v_old from "13 - projetos_obra".intervencao_documento where kind = p_kind and gid = p_gid and tipo = p_chave;
    insert into "13 - projetos_obra".intervencao_documento (kind, gid, tipo, nome, path, folha, atualizado_por)
    values (p_kind, p_gid, p_chave, p_nome, p_path, case when m.pede_folha then p_folha end, v_id)
    on conflict (kind, gid, tipo) do update set nome = excluded.nome, path = excluded.path, folha = excluded.folha,
      atualizado_em = now(), atualizado_por = v_id;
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

create or replace function public.app_proj_asbuilt_metragem(p_kind text, p_gid bigint, p_metragem text)
returns jsonb language plpgsql security definer set search_path to 'public' as $$
declare v_id uuid := auth.uid(); v_tipo text; m record; v_m text; v_nome text;
begin
  if v_id is null then raise exception 'nao autenticado'; end if;
  select tipo into v_tipo from "13 - projetos_obra".vw_iv where kind = p_kind and gid = p_gid;
  if v_tipo is null then raise exception 'intervenção não encontrada'; end if;
  select * into m from "13 - projetos_obra".etapa_modelo where tipo = v_tipo and chave = 'as_built';
  if not found then raise exception 'esta intervenção não tem As built'; end if;
  if not "13 - projetos_obra".proj_ator_pode(v_id, m.ator) then
    raise exception 'sem permissão (%)', case m.ator when 'eng' then 'Projetos · Engenharia' when 'qual' then 'Qualidade' else 'responsáveis de obras' end;
  end if;
  if not exists (select 1 from "13 - projetos_obra".intervencao_documento where kind = p_kind and gid = p_gid and tipo = 'as_built') then
    raise exception 'anexe o PDF do As built antes'; end if;
  v_m := "13 - projetos_obra".proj_metragem_norm(p_metragem);
  if v_m is null then raise exception 'informe a metragem do as built (m)'; end if;
  update "13 - projetos_obra".intervencao_etapa set valor = v_m, atualizado_em = now()
   where kind = p_kind and gid = p_gid and chave = 'as_built';
  if not found then raise exception 'anexe o PDF do As built antes'; end if;
  select coalesce(nome, email) into v_nome from public.perfil where id = v_id;
  insert into "13 - projetos_obra".intervencao_etapa_evento (kind, gid, chave, evento, valor, por_uuid, por_nome)
  values (p_kind, p_gid, 'as_built', 'metragem', v_m, v_id, v_nome);
  return jsonb_build_object('ok', true, 'metragem', v_m);
end $$;
revoke all on function public.app_proj_asbuilt_metragem(text, bigint, text) from public, anon;
grant execute on function public.app_proj_asbuilt_metragem(text, bigint, text) to authenticated;
