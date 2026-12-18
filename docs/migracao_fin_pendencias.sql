-- Pendências do Financeiro: o que o Extrato e a Consulta de Parcelas trazem e ainda não tem cadastro. Só leitura.
-- Aplicar ANTES do merge. Pode rodar de novo.
create or replace function public.app_fin_pendencias()
returns jsonb language plpgsql stable security definer set search_path to 'public' as $$
declare r jsonb;
begin
  if not coalesce("20 - financeiro".fin_carga_pode(auth.uid()), false) then raise exception 'sem permissão'; end if;
  with pl as materialized (select n4 from "20 - financeiro".plano()),
  ex as materialized (select * from "20 - financeiro".extrato()),
  pa as materialized (select * from "20 - financeiro".parcelas()),
  e as (   -- saída do extrato sem item e que NÃO está na Consulta de Parcelas: só falta cadastrar o credor em Apropriações Manuais
    select x.cod_empresa empresa, x.historico, count(*) qtd, sum(x.valor) valor, max(x.data) ultima
      from ex x join "20 - financeiro".extrato_base() b on b.n = x.n
     where x.tipo = 'Saída' and x.item is null
       and not exists (select 1 from pa where pa.origem is distinct from 'Extrato Manual' and (pa.chave_parcela = b.chave or pa.chave_juros = b.chave))
     group by x.cod_empresa, x.historico order by sum(x.valor) desc limit 200
  ), t as (   -- parcela sem item de orçamento no SIENGE
    select titulo, credor, cod_empresa empresa, liquido valor, vencimento,
           case when situacao = 'Pago' then 'Pago' when status = 'VENCIDA' then 'Vencida' else 'A pagar' end situacao
      from pa where item is null and origem is distinct from 'Extrato Manual' order by liquido desc nulls last limit 300
  ), c as (   -- conta usada e que não está no Plano de Contas
    select x.n4, x.origem, count(*) qtd, sum(x.valor) valor from (
      select item n4, 'Extrato' origem, valor from ex where item is not null
      union all select item, 'Consulta de Parcelas', liquido from pa where item is not null
      union all select n4, 'Orçamento', valor from "20 - financeiro".orcamento('orcamento') where n4 is not null) x
     where x.n4 not in (select n4 from pl) group by 1, 2 order by 4 desc nulls last limit 100
  )
  select jsonb_build_object(
    'extrato', coalesce((select jsonb_agg(to_jsonb(e) order by e.valor desc) from e), '[]'::jsonb),
    'titulos', coalesce((select jsonb_agg(to_jsonb(t) order by t.valor desc nulls last) from t), '[]'::jsonb),
    'contas', coalesce((select jsonb_agg(to_jsonb(c) order by c.valor desc nulls last) from c), '[]'::jsonb)) into r;
  return r;
end $$;

revoke all on function public.app_fin_pendencias() from public, anon;
grant execute on function public.app_fin_pendencias() to authenticated;
