-- Cadastros editáveis no app (dimensões dos BIs). Só leitura: salvar usa as funções de carga que já existem.
-- Aplicar ANTES do merge. Pode rodar de novo.
create or replace function public.app_dim(p_dim text)
returns jsonb language plpgsql stable security definer set search_path to 'public' as $$
declare v_id bigint; v_nome text; v_em timestamptz; v_tab jsonb; v_tipo text;
begin
  if p_dim in ('fin_plano','fin_apropriacoes') then
    if not coalesce("20 - financeiro".fin_carga_pode(auth.uid()), false) then raise exception 'sem permissão'; end if;
    v_tipo := substr(p_dim, 5);
    select id, nome_original, concluido_em into v_id, v_nome, v_em from "20 - financeiro".fin_carga where tipo = v_tipo and ativa;
    select jsonb_build_object(v_tipo, coalesce(jsonb_agg(dados order by n), '[]'::jsonb)) into v_tab from "20 - financeiro".fin_linha where carga_id = v_id;
  elsif p_dim in ('prod_parametros','prod_meta','prod_faturado','prod_performance') then
    if not coalesce("17 - sigos".prod_carga_pode(auth.uid()), false) then raise exception 'sem permissão'; end if;
    v_tipo := substr(p_dim, 6);
    select id, nome_original, concluido_em into v_id, v_nome, v_em from "17 - sigos".prod_bi_carga where tipo = v_tipo and ativa;
    select coalesce(jsonb_object_agg(tabela, linhas), '{}'::jsonb) into v_tab from (
      select tabela, jsonb_agg(dados order by ordem) linhas from "17 - sigos".prod_bi_linha where carga_id = v_id group by tabela) z;
  elsif p_dim = 'frota_depara' then
    if not coalesce("10 - Frotas".frota_carga_pode(auth.uid()), false) then raise exception 'sem permissão'; end if;
    select id, nome_original, concluido_em into v_id, v_nome, v_em from "10 - Frotas".frota_bi_carga where tipo = 'depara' and ativa;
    v_tab := jsonb_build_object(
      'depara', coalesce((select jsonb_agg(to_jsonb(d) - 'carga_id' order by d.fonte, d.descricao) from "10 - Frotas".frota_bi_depara d where d.carga_id = v_id), '[]'::jsonb),
      'item_orc', coalesce((select jsonb_agg(to_jsonb(i) - 'carga_id' order by i.item) from "10 - Frotas".frota_bi_item_orc i where i.carga_id = v_id), '[]'::jsonb));
  elsif p_dim = 'pes_depara' then
    if not coalesce("18 - rh".pes_carga_pode(auth.uid()), false) then raise exception 'sem permissão'; end if;
    select id, nome_original, concluido_em into v_id, v_nome, v_em from "18 - rh".pes_bi_carga where tipo = 'depara' and ativa;
    v_tab := jsonb_build_object('depara', coalesce((select jsonb_agg(to_jsonb(d) - 'carga_id' order by d.area, d.funcao_folha) from "18 - rh".pes_bi_depara d where d.carga_id = v_id), '[]'::jsonb));
  else
    raise exception 'cadastro desconhecido';
  end if;
  return jsonb_build_object('carga', v_id, 'nome', v_nome, 'em', v_em, 'tabelas', coalesce(v_tab, '{}'::jsonb));
end $$;

revoke all on function public.app_dim(text) from public, anon;
grant execute on function public.app_dim(text) to authenticated;
