-- Projetos · Teste de estanqueidade = Relatório de Estanqueidade (2026-12-11)
-- A etapa da execução av_estanqueidade deixa de ser lançada em % + foto: conta 100% quando o documento "Relatório de
-- Estanqueidade" (rel_estanq, fase 5 · Encerramento) está anexado e 0% quando não está. O que vale é o relatório.
--  - proj_estanq_aplica(arv, kind, gid): devolve a árvore com o nó da estanqueidade em 0/100 conforme o documento
--  - trigger BEFORE em intervencao_estado (roda antes do proj_estado_pct pela ordem do nome): toda gravação da árvore
--    (tela, avanço, finalizar…) já sai com o valor certo
--  - trigger AFTER em intervencao_documento (rel_estanq): anexar/trocar/remover o relatório atualiza a execução na hora
--  - os lançamentos de % + foto da estanqueidade são apagados (17 lançamentos / 16 fotos em 11/12; os arquivos das fotos
--    ficam no bucket sem referência) e o lançamento novo é recusado (app em cache)
create or replace function "13 - projetos_obra".proj_estanq_aplica(p_arv jsonb, p_kind text, p_gid bigint)
returns jsonb language plpgsql stable security definer set search_path to 'public' as $$
declare v_p int;
begin
  if p_arv is null or jsonb_typeof(p_arv) <> 'array' then return p_arv; end if;
  v_p := case when exists (select 1 from "13 - projetos_obra".intervencao_documento d
                            where d.kind = p_kind and d.gid = p_gid and d.tipo = 'rel_estanq') then 100 else 0 end;
  return (select coalesce(jsonb_agg(case when jsonb_typeof(x) = 'object'
                and (x->>'c' = 'av_estanqueidade' or (x->>'c' is null and x->>'k' = '%' and x->>'n' ilike 'teste de estanqueidade%'))
              then x || jsonb_build_object('p', v_p) else x end order by i), '[]'::jsonb)
            from jsonb_array_elements(p_arv) with ordinality t(x, i));
end $$;
revoke all on function "13 - projetos_obra".proj_estanq_aplica(jsonb, text, bigint) from public, anon, authenticated;

create or replace function "13 - projetos_obra".proj_trg_estado_estanq()
returns trigger language plpgsql set search_path to 'public' as $$
begin
  new.arv := "13 - projetos_obra".proj_estanq_aplica(new.arv, new.kind, new.gid);
  return new;
end $$;
drop trigger if exists proj_estado_estanq on "13 - projetos_obra".intervencao_estado;
create trigger proj_estado_estanq before insert or update of arv on "13 - projetos_obra".intervencao_estado
  for each row execute function "13 - projetos_obra".proj_trg_estado_estanq();

create or replace function "13 - projetos_obra".proj_trg_doc_estanq()
returns trigger language plpgsql security definer set search_path to 'public' as $$
declare r record;
begin
  for r in select * from (values (case when tg_op <> 'INSERT' then old.kind end, case when tg_op <> 'INSERT' then old.gid end,
                                  case when tg_op <> 'INSERT' then old.tipo end),
                                 (case when tg_op <> 'DELETE' then new.kind end, case when tg_op <> 'DELETE' then new.gid end,
                                  case when tg_op <> 'DELETE' then new.tipo end)) v(kind, gid, tipo)
            where tipo = 'rel_estanq' loop
    update "13 - projetos_obra".intervencao_estado set arv = arv where kind = r.kind and gid = r.gid;
  end loop;
  return null;
end $$;
drop trigger if exists proj_doc_estanq on "13 - projetos_obra".intervencao_documento;
create trigger proj_doc_estanq after insert or update or delete on "13 - projetos_obra".intervencao_documento
  for each row execute function "13 - projetos_obra".proj_trg_doc_estanq();

delete from "13 - projetos_obra".intervencao_avanco where etapa = 'av_estanqueidade';
create or replace function "13 - projetos_obra".proj_trg_avanco_sem_estanq()
returns trigger language plpgsql set search_path to 'public' as $$
begin
  if new.etapa = 'av_estanqueidade' then
    raise exception 'O teste de estanqueidade é concluído pelo Relatório de Estanqueidade do Encerramento. Atualize o app (feche e abra de novo).';
  end if;
  return new;
end $$;
-- o nome garante que roda depois de proj_avanco_etapa (que preenche a etapa)
drop trigger if exists proj_avanco_z_estanq on "13 - projetos_obra".intervencao_avanco;
create trigger proj_avanco_z_estanq before insert on "13 - projetos_obra".intervencao_avanco
  for each row execute function "13 - projetos_obra".proj_trg_avanco_sem_estanq();

-- aplica em todas as intervenções agora (a trigger recalcula o exec_pct)
update "13 - projetos_obra".intervencao_estado set arv = arv where jsonb_typeof(arv) = 'array';
