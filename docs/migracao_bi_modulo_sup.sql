-- Módulo BI (public/bi.html), etapa 8 (2026-12-28): Gestão de Suprimentos (compras). O Estoque já está em Estoque e Almoxarifado.
-- Entra no catálogo com 6 subtelas. Seed: quem já abre a Gestão de Suprimentos.
-- Não muda a tela atual nem a função dela: a nova nasce da definição que está no banco, sem a checagem antiga.
-- PARA, sem alterar nada, se a função não estiver como o esperado. Pode rodar mais de uma vez (não refaz o seed).
-- Depende de: migracao_bi_modulo.sql, migracao_sup_bi.sql.
begin;

with novas as (
  insert into "21 - admin".bi_tela (chave, bi, nome, ordem, so_admin) values
    ('sup.ger', 'sup', 'Visão Gerencial', 1, false), ('sup.comp', 'sup', 'Mesa do Comprador', 2, false), ('sup.cot', 'sup', 'Cotações', 3, false),
    ('sup.sla', 'sup', 'SLA e Lead Time', 4, false), ('sup.est', 'sup', 'Estimativa sem Pedido', 5, false), ('sup.itens', 'sup', 'Itens', 6, false)
  on conflict (chave) do nothing returning chave
)
insert into "21 - admin".bi_acesso (tela, perfil_id)
select n.chave, p.id from novas n cross join public.perfil p
 where coalesce(p.ativo, true) and p.funcao <> 'admin' and coalesce("9 - suprimentos".sup_bi_pode(p.id), false)
on conflict do nothing;

-- mesmas consultas da tela atual, com a checagem de acesso fora
do $mig$
declare d text := pg_get_functiondef('public.app_sup_bi()'::regprocedure); n int; cab text := 'FUNCTION public.app_sup_bi(';
  trava text := 'if not "9 - suprimentos".sup_bi_pode(auth.uid()) then raise exception ''sem permissão''; end if;';
begin
  n := (length(d) - length(replace(d, trava, ''))) / length(trava);
  if n <> 1 or position(cab in d) = 0 then raise exception 'app_sup_bi diferente do esperado — nada foi alterado'; end if;
  execute replace(replace(d, trava, ''), cab, 'FUNCTION "9 - suprimentos".sup_bi_dados(');
  revoke all on function "9 - suprimentos".sup_bi_dados() from public, anon, authenticated;
end
$mig$;

-- cada subtela recebe só a lista que mostra. nfs/peds/cots = datas de nota, pedido e cotação, que as views não trazem (para o gráfico no tempo)
create or replace function public.app_bi_sup(p_tela text) returns jsonb
language plpgsql stable security definer set search_path to 'public' as $$
declare d jsonb; r jsonb;
begin
  if not coalesce("21 - admin".bi_pode(auth.uid(), p_tela), false) or p_tela not like 'sup.%' then raise exception 'sem permissão para esta tela'; end if;
  d := "9 - suprimentos".sup_bi_dados();
  r := jsonb_build_object('hoje', d -> 'hoje', 'cargas', coalesce((select jsonb_agg(x - 'nome') from jsonb_array_elements(d -> 'cargas') x), '[]'::jsonb));
  if p_tela = 'sup.cot' then
    return r || jsonb_build_object('cot', d -> 'cot', 'cots', coalesce((select jsonb_object_agg(t.cotacao, t.dt) from (
      select c.cotacao, min(c.data_cotacao) as dt from "9 - suprimentos".sup_cotped_linha c join "9 - suprimentos".sup_carga k on k.id = c.carga_id and k.ativa
       where c.cotacao is not null and c.data_cotacao is not null group by 1) t), '{}'::jsonb));
  end if;
  r := r || jsonb_build_object('sol', d -> 'sol');
  if p_tela in ('sup.ger', 'sup.itens') then
    r := r || jsonb_build_object(
      'nfs', coalesce((select jsonb_object_agg(t.k, t.dt) from (
        select l.nf || '|' || coalesce(l.fornecedor, '') as k, max(l.data_nf) as dt from "9 - suprimentos".sup_painel_linha l join "9 - suprimentos".sup_carga c on c.id = l.carga_id and c.ativa
         where l.nf is not null and l.data_nf is not null group by 1) t), '{}'::jsonb),
      'peds', coalesce((select jsonb_object_agg(t.pedido, t.dt) from (
        select l.pedido, min(l.data_pedido) as dt from "9 - suprimentos".sup_painel_linha l join "9 - suprimentos".sup_carga c on c.id = l.carga_id and c.ativa
         where l.pedido is not null and l.data_pedido is not null group by 1) t), '{}'::jsonb));
  end if;
  return r;
end $$;
revoke all on function public.app_bi_sup(text) from public, anon;
grant execute on function public.app_bi_sup(text) to authenticated;

commit;
