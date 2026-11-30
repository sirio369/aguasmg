-- Gestão Financeira (Custos), etapa 2a: MOTOR — o Power Query do Custos 3.0 refeito em SQL (2026-11-30).
-- Lê as cargas ativas de "20 - financeiro" (docs/migracao_fin_carga.sql). Fica no banco de propósito: as linhas de
-- Mão de Obra têm pagamento de pessoal e não podem sair uma a uma para o aparelho.
-- Cada bloco abaixo repete uma etapa do M; ao mudar o Power Query, mude aqui. Pode rodar mais de uma vez.

create or replace function "20 - financeiro".linhas(p_tipo text) returns table (n int, d jsonb)
language sql stable set search_path to 'public' as $$
  select l.n, l.dados from "20 - financeiro".fin_linha l join "20 - financeiro".fin_carga c on c.id = l.carga_id
   where c.tipo = p_tipo and c.ativa
$$;

-- Códigos do SIENGE ('01.001.006.004'): o Power Query (cultura pt-BR) os lê como número ignorando os pontos
create or replace function "20 - financeiro".codigo(t text) returns bigint
language sql immutable as $$ select case when replace(btrim(t), '.', '') ~ '^\d{1,18}$' then replace(btrim(t), '.', '')::bigint end $$;

-- Number.Round(x, 2) + Text.From: só precisa ser igual dos dois lados do cruzamento
create or replace function "20 - financeiro".txt2(x numeric) returns text
language sql immutable as $$ select trim_scale(round(x, 2))::text $$;

-- Extrato antes do cruzamento: Título sem a parcela, sem "Inicialização", sem CONTAMAX e sem reapropriação (RV)
create or replace function "20 - financeiro".extrato_base()
returns table (n int, empresa text, conta text, data date, origem text, historico text, documento text, titulo text,
               saidas numeric, entradas numeric, conciliacao date, tipo text, chave text)
language sql stable set search_path to 'public' as $$
  with a as (
    select l.n, l.d ->> 'Empresa' empresa, l.d ->> 'Conta' conta, (l.d ->> 'Data')::date data, l.d ->> 'Origem' origem,
           l.d ->> 'Historico' historico, l.d ->> 'Documento' documento, split_part(l.d ->> 'Titulo', '/', 1) titulo,
           (l.d ->> 'Saidas')::numeric saidas, (l.d ->> 'Entradas')::numeric entradas, (l.d ->> 'Conciliacao')::date conciliacao
      from "20 - financeiro".linhas('extrato') l
  ), b as (
    select a.*, case when a.entradas is not null then 'Entrada' when a.saidas is not null then 'Saída' end tipo from a
     where (a.historico is null or (position('Inicialização' in a.historico) = 0 and position('CONTAMAX' in a.historico) = 0))
       and a.origem is distinct from 'RV'
  )
  select b.n, b.empresa, b.conta, b.data, b.origem, b.historico, b.documento, b.titulo, b.saidas, b.entradas, b.conciliacao, b.tipo,
         case when b.tipo = 'Saída' then coalesce(b.documento, '') || coalesce(b.titulo, '') || coalesce("20 - financeiro".txt2(b.saidas), '') end
    from b
$$;

-- Consulta de Parcelas (SIENGE) + os pagamentos que só existem no extrato (Apropriações Manuais)
create or replace function "20 - financeiro".parcelas()
returns table (ord bigint, titulo text, parcela text, cod_obra bigint, obra text, item bigint, pct numeric, cod_empresa bigint,
               empresa text, credor text, documento text, num_documento text, origem text, vencimento date, bruto numeric,
               acrescimo numeric, liquido numeric, pagamento date, emissao date, status text, conta text, observacao text,
               prorateado numeric, situacao text, linha_principal int, chave_parcela text, chave_juros text, data_status date)
language sql stable set search_path to 'public' as $$
  with apr as materialized (
    select l.n, lower(l.d ->> 'CREDOR') credor, "20 - financeiro".codigo(l.d ->> 'APROPRIAÇÃO') apropriacao
      from "20 - financeiro".linhas('apropriacoes') l where l.d ->> 'CREDOR' is not null
  ), p0 as (
    select l.n, l.d ->> 'Título' titulo, l.d ->> 'Parcela' parcela, (l.d ->> 'Cód. obra')::numeric::bigint cod_obra, l.d ->> 'Obra' obra,
           "20 - financeiro".codigo(l.d ->> 'Cód. Item orçamento') item, (l.d ->> '% apropriação obra')::numeric pct,
           (l.d ->> 'Cód. empresa')::numeric::bigint cod_empresa, l.d ->> 'Empresa' empresa, l.d ->> 'Credor' credor,
           l.d ->> 'Documento' documento, l.d ->> 'N° documento' num_documento, l.d ->> 'Origem' origem,
           (l.d ->> 'Data vencimento')::date vencimento, (l.d ->> 'Valor bruto')::numeric bruto, (l.d ->> 'Acréscimo')::numeric acrescimo,
           (l.d ->> 'Valor líquido')::numeric liquido, (l.d ->> 'Data do pagamento')::date pagamento,
           (l.d ->> 'Data emissão')::date emissao0, l.d ->> 'Status da parcela' status, l.d ->> 'Conta corrente' conta,
           l.d ->> 'Observação do título' observacao
      from "20 - financeiro".linhas('parcelas') l where l.d ->> 'Título' is not null
  ), p1 as (
    select p0.*, case when p0.origem = 'Caixa e Bancos' and p0.emissao0 is null then p0.pagamento else p0.emissao0 end emissao,
           p0.titulo || '|' || p0.parcela dedup from p0
  ), p2 as (   -- o SIENGE às vezes repete a mesma apropriação (título + parcela + item): só a primeira conta
    select p1.*, (p1.n = min(p1.n) over (partition by p1.dedup || '|' || coalesce(p1.item::text, ''))) item_principal from p1
  ), p3 as (
    select p2.*,
           sum(p2.pct) filter (where p2.item is not null and p2.item_principal) over (partition by p2.dedup) soma_pct,
           coalesce(min(p2.n) filter (where p2.item is not null) over (partition by p2.dedup), min(p2.n) over (partition by p2.dedup)) menor
      from p2
  ), p4 as (
    select p3.*, case when p3.n = p3.menor then 1 else 0 end linha_principal,
           case when not p3.item_principal then 0 else
             (case when p3.origem = 'Caixa e Bancos' then p3.liquido else p3.bruto end)
             * (case when p3.pct is null then 0 when p3.soma_pct is null or p3.soma_pct = 0 then p3.pct else p3.pct / p3.soma_pct * 100 end) / 100
           end prorateado,
           case when p3.origem = 'Caixa e Bancos' then 'Caixa e Bancos' when p3.status = 'PAGA' then 'Pago' else 'A Pagar' end situacao
      from p3
  ), p5 as (
    select p4.*,
           coalesce(p4.documento, '') || '.' || coalesce(p4.num_documento, '')
             || case when p4.origem = 'Caixa e Bancos' then '' else p4.titulo end || "20 - financeiro".txt2(p4.liquido) chave_parcela,
           coalesce(p4.documento, '') || '.' || coalesce(p4.num_documento, '')
             || case when p4.origem = 'Caixa e Bancos' then '' else p4.titulo end || "20 - financeiro".txt2(p4.acrescimo) chave_juros
      from p4 where p4.cod_empresa is not null and p4.cod_empresa <> 1
  ), base as (   -- pago só vale se saiu de uma das duas contas monitoradas
    select * from p5 where not (p5.situacao in ('Pago', 'Caixa e Bancos')
       and coalesce(p5.conta, '') <> '0130085736' and coalesce(p5.conta, '') <> '0130086177')
  ), chaves as materialized (
    select chave_parcela k from base where chave_parcela is not null union select chave_juros from base where chave_juros is not null
  ), manual as (  -- saída do extrato que o SIENGE não tem, apropriada pelo credor citado no histórico (primeiro da lista)
    select e.*, a.apropriacao
      from "20 - financeiro".extrato_base() e
      cross join lateral (
        select apr.apropriacao from apr where position(apr.credor in lower(coalesce(e.historico, ''))) > 0 order by apr.n limit 1) a
     where e.tipo = 'Saída' and (e.conta like '130085736%' or e.conta like '130086177%')
       and e.chave not in (select c.k from chaves c) and a.apropriacao is not null
  ), tudo as (
    select b.n::bigint ord, b.titulo, b.parcela, b.cod_obra, b.obra, b.item, b.pct, b.cod_empresa, b.empresa, b.credor, b.documento,
           b.num_documento, b.origem, b.vencimento, b.bruto, b.acrescimo, b.liquido, b.pagamento, b.emissao, b.status, b.conta,
           b.observacao, b.prorateado, b.situacao, b.linha_principal, b.chave_parcela, b.chave_juros
      from base b
    union all
    select 1000000000 + m.n, null, null,
           case when m.empresa = '11 - CONSÓRCIO ÁGUAS INTEGRADAS' then 430 when m.empresa = '12 - CONSORCIO EFICIENCIA HIDRICA' then 440 end,
           case when m.empresa = '11 - CONSÓRCIO ÁGUAS INTEGRADAS' then 'Copasa_1120250034 _Água_Águas Integradas'
                when m.empresa = '12 - CONSORCIO EFICIENCIA HIDRICA' then 'Copasa_1120250050 _Água_Eficiência Hídrica' end,
           m.apropriacao, null,
           case when m.empresa = '11 - CONSÓRCIO ÁGUAS INTEGRADAS' then 11 when m.empresa = '12 - CONSORCIO EFICIENCIA HIDRICA' then 12 end,
           case when m.empresa = '11 - CONSÓRCIO ÁGUAS INTEGRADAS' then 'CONSÓRCIO ÁGUAS INTEGRADAS'
                when m.empresa = '12 - CONSORCIO EFICIENCIA HIDRICA' then 'CONSORCIO EFICIENCIA HIDRICA' end,
           m.historico, null, null, 'Extrato Manual', m.data, m.saidas, null, m.saidas, m.data, m.data, 'PAGA', null, null,
           m.saidas, 'Pago', 1, m.chave, m.chave
      from manual m
  )
  select t.ord, t.titulo, t.parcela, t.cod_obra, t.obra, t.item, t.pct, t.cod_empresa, t.empresa, t.credor, t.documento, t.num_documento,
         t.origem, t.vencimento, t.bruto, t.acrescimo, t.liquido, t.pagamento, t.emissao, t.status, t.conta, t.observacao,
         t.prorateado, t.situacao, t.linha_principal, t.chave_parcela, t.chave_juros,
         case when t.status = 'PAGA' or t.status = '' or t.status is null then t.pagamento
              when t.status in ('VENCIDA', 'A_VENCER') then t.vencimento end
    from tudo t where not (t.linha_principal = 0 and t.item is null)
$$;

-- só o que o cruzamento com o extrato usa
do $t$ begin
  if to_regtype('"20 - financeiro".parcela_ligacao') is null then
    create type "20 - financeiro".parcela_ligacao as (ord bigint, item bigint, pct numeric, observacao text, chave_parcela text, chave_juros text);
  end if;
end $t$;

-- Extrato final: cada lançamento ligado à parcela (ou aos juros) e repartido entre os itens de orçamento. Só as 2 contas.
create or replace function "20 - financeiro".extrato_de(p_parc "20 - financeiro".parcela_ligacao[])
returns table (n int, cod_empresa int, conta text, data date, origem text, historico text, documento text, titulo text,
               tipo text, tipo_entrada text, item bigint, peso numeric, valor numeric, observacao text)
language sql stable set search_path to 'public' as $$
  with e as (
    select x.*, case when x.tipo = 'Saída' and x.historico is not null and (position('juros' in lower(x.historico)) > 0
                      or position('multa' in lower(x.historico)) > 0 or position('pagto c.m.' in lower(x.historico)) > 0)
                     then 'JUROS' else 'PARCELA' end busca
      from "20 - financeiro".extrato_base() x where x.conta like '130085736%' or x.conta like '130086177%'
  ), p as materialized (select * from unnest(p_parc)),
  achados as materialized (
    select e.n, p.ord, p.item, p.pct, p.observacao from e join p on p.chave_parcela = e.chave where e.tipo = 'Saída' and e.busca = 'PARCELA'
    union all
    select e.n, p.ord, p.item, p.pct, p.observacao from e join p on p.chave_juros = e.chave where e.tipo = 'Saída' and e.busca = 'JUROS'
  ), distintos as (
    select distinct a.n, a.item, a.pct from achados a where a.item is not null
  ), pesos as (
    select d.n, d.item, coalesce(d.pct, 100) / nullif(sum(coalesce(d.pct, 100)) over (partition by d.n), 0) peso from distintos d
  ), obs as (
    select distinct on (a.n) a.n, a.observacao from achados a order by a.n, a.ord
  )
  select e.n, nullif(substring(e.empresa from '^\s*(\d+)'), '')::int, e.conta, e.data, e.origem, e.historico, e.documento, e.titulo, e.tipo,
         case when e.tipo = 'Entrada' then
           case when position('05406235000100' in coalesce(e.historico, '')) > 0 then 'Aporte BBL'
                when position('21704420000129' in coalesce(e.historico, '')) > 0 then 'Aporte CSS'
                when position('Retenção' in coalesce(e.historico, '')) > 0 then 'Retenção' else 'Outras Receitas' end end,
         w.item, coalesce(w.peso, 1),
         (case when e.tipo = 'Entrada' then e.entradas else e.saidas end) * coalesce(w.peso, 1),
         o.observacao
    from e
    left join pesos w on w.n = e.n and e.tipo = 'Saída'
    left join obs o on o.n = e.n
$$;

create or replace function "20 - financeiro".extrato()
returns table (n int, cod_empresa int, conta text, data date, origem text, historico text, documento text, titulo text,
               tipo text, tipo_entrada text, item bigint, peso numeric, valor numeric, observacao text)
language sql stable set search_path to 'public' as $$
  select * from "20 - financeiro".extrato_de(array(
    select row(p.ord, p.item, p.pct, p.observacao, p.chave_parcela, p.chave_juros)::"20 - financeiro".parcela_ligacao from "20 - financeiro".parcelas() p))
$$;

-- Orçamento (Consolidado e Detalhado): código do nível 4 sem pontos; consórcio vira a empresa 11/12
create or replace function "20 - financeiro".orcamento(p_tipo text)
returns table (cod_empresa int, n4 bigint, desc_n4 text, data date, tipo_custo text, descricao text, atributo text, valor numeric)
language sql stable set search_path to 'public' as $$
  select case l.d ->> 'Consórcio' when 'Águas Integradas' then 11 when 'Eficiência Hídrica' then 12 end,
         nullif(replace(split_part(l.d ->> 'Nível 4 - Aprop Obra', ' - ', 1), '.', ''), '')::bigint,
         btrim(substring(l.d ->> 'Nível 4 - Aprop Obra' from position(' - ' in l.d ->> 'Nível 4 - Aprop Obra') + 3)),
         (l.d ->> 'Mês Calendário')::date, l.d ->> 'Tipo de custo', l.d ->> 'Descrição', l.d ->> 'Atributo',
         coalesce((l.d ->> 'Soma de Valor')::numeric, (l.d ->> 'Valor')::numeric)
    from "20 - financeiro".linhas(p_tipo) l
$$;

revoke all on function "20 - financeiro".linhas(text), "20 - financeiro".codigo(text), "20 - financeiro".txt2(numeric), "20 - financeiro".extrato_base(),
  "20 - financeiro".parcelas(), "20 - financeiro".extrato(), "20 - financeiro".extrato_de("20 - financeiro".parcela_ligacao[]), "20 - financeiro".orcamento(text) from public, anon, authenticated;
