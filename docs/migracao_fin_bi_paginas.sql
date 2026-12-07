-- Gestão Financeira: páginas Previsão de Pagamento e Econômico + filtro de previsões (PCT/PPC) na Contas a Pagar, como no Custos 3.0
-- (2026-12-07). Só recria public.app_fin_bi (mesmas permissões): a pagar ganha Status da parcela e Documento; nova lista 'eco'.
-- Depende de migracao_fin_bi_motor.sql e migracao_fin_bi_telas.sql. Pode rodar mais de uma vez.
create or replace function public.app_fin_bi()
returns jsonb language plpgsql stable security definer set search_path to 'public' as $$
declare r jsonb;
begin
  if not coalesce("20 - financeiro".fin_bi_pode(auth.uid()), false) then raise exception 'sem permissão'; end if;
  with pl as materialized (select * from "20 - financeiro".plano()),
  porchave as materialized (select distinct on (chave) chave, n4, mo from pl where chave is not null order by chave, n4),
  parc as materialized (select * from "20 - financeiro".parcelas()),
  orc as (select o.cod_empresa e, o.n4, o.data d, sum(o.valor) v from "20 - financeiro".orcamento('orcamento') o group by 1, 2, 3),
  e0 as materialized (
    select x.cod_empresa e, x.item n4, x.data d, case x.tipo when 'Entrada' then 'E' else 'S' end t, x.valor v, x.titulo, x.historico,
           x.documento, split_part(coalesce(x.conta, ''), ' ', 1) conta, x.observacao, coalesce(pl.mo, false) mo
      from "20 - financeiro".extrato_de(array(select row(q.ord, q.item, q.pct, q.observacao, q.chave_parcela, q.chave_juros)::"20 - financeiro".parcela_ligacao from parc q)) x
      left join pl on pl.n4 = x.item where x.tipo is not null
  ), ext as (
    select jsonb_build_array(e, n4, d, t, v, titulo, historico, documento, conta, observacao) j, d from e0 where not mo
    union all
    select jsonb_build_array(e, n4, d, t, sum(v), null, null, null, null, null), d from e0 where mo group by e, n4, d, t
  ), p0 as materialized (
    select p.cod_empresa e, c.n4, p.data_status ds, p.vencimento, p.prorateado v, p.titulo, p.parcela,
           coalesce(p.documento, '') || coalesce('.' || p.num_documento, '') doc, p.credor, p.observacao, p.origem, p.pct, p.bruto, coalesce(c.mo, false) mo,
           p.status, p.documento tdoc
      from parc p left join porchave c on c.chave = p.item where p.situacao = 'A Pagar'
  ), apg as (
    select jsonb_build_array(e, n4, ds, vencimento, v, titulo, parcela, doc, credor, observacao, origem, pct, bruto, status, tdoc) j, ds from p0 where not mo
    union all
    select jsonb_build_array(e, n4, ds, vencimento, sum(v), null, null, null, null, null, null, null, null, status, tdoc), ds from p0 where mo group by e, n4, ds, vencimento, status, tdoc
  ), q0 as materialized (
    -- Econômico: pago + a pagar da Consulta de Parcelas, sem previsões (PCT/PPC); leva a Data Status e a Data de emissão
    select p.cod_empresa e, c.n4, p.data_status ds, p.emissao em, p.prorateado v, p.situacao sit, p.credor, p.titulo, p.parcela,
           coalesce(p.documento, '') || coalesce('.' || p.num_documento, '') doc, coalesce(c.mo, false) mo
      from parc p left join porchave c on c.chave = p.item
     where p.situacao in ('Pago', 'A Pagar') and p.documento is distinct from 'PCT' and p.documento is distinct from 'PPC'
  ), eco as (
    select jsonb_build_array(e, n4, ds, em, v, sit, credor, titulo, parcela, doc) j from q0 where not mo
    union all
    select jsonb_build_array(e, n4, ds, em, sum(v), null, null, null, null, null) from q0 where mo group by e, n4, ds, em
  )
  select jsonb_build_object(
    'hoje', (now() at time zone 'America/Sao_Paulo')::date,
    'plano', coalesce((select jsonb_agg(jsonb_build_array(n4, n1j, n2j, n3j, n4j, d4, resp, mo) order by n4) from pl), '[]'::jsonb),
    'orc', coalesce((select jsonb_agg(jsonb_build_array(e, n4, d, v)) from orc), '[]'::jsonb),
    'ext', coalesce((select jsonb_agg(j order by d desc) from ext), '[]'::jsonb),
    'apg', coalesce((select jsonb_agg(j order by ds) from apg), '[]'::jsonb),
    'eco', coalesce((select jsonb_agg(j) from eco), '[]'::jsonb),
    'atualizado', (select max(d) from e0 where v <> 0),
    'cargas', coalesce((select jsonb_agg(jsonb_build_object('tipo', k.tipo, 'em', k.concluido_em) order by k.tipo) from "20 - financeiro".fin_carga k where k.ativa), '[]'::jsonb)
  ) into r;
  return r;
end $$;
