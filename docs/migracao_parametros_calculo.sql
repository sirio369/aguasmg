-- Administração › Parâmetros de cálculo (2026-12-04). Os valores fixos dos cálculos dos BIs passam a vir de uma tabela
-- editável só por admin ativo, com registro de quem alterou (quando, antes e depois). Os valores iniciais são os mesmos
-- que estavam no código: aplicar esta migração não muda nenhum número. Pode rodar mais de uma vez (não sobrescreve
-- valor já alterado). Depende de: admin_colaboradores, fin_bi_motor, sup_bi, sup_estoque, pessoas_horas, sst_indicadores.
-- Gerada a partir das definições atuais do repositório; só os valores fixos foram trocados.
begin;

create schema if not exists "21 - admin";
create table if not exists "21 - admin".parametro (
  chave text primary key, grupo text not null, rotulo text not null, descricao text not null default '',
  tipo text not null check (tipo in ('numero','inteiro','data','cnpj','contas')),
  valor jsonb not null, padrao jsonb not null, unidade text not null default '', minimo numeric, maximo numeric,
  publico boolean not null default true, ordem int not null default 0, atualizado_por uuid, atualizado_em timestamptz
);
create table if not exists "21 - admin".parametro_log (
  id bigserial primary key, quando timestamptz not null default now(), por uuid, por_nome text,
  chave text not null, antes jsonb, depois jsonb
);
alter table "21 - admin".parametro enable row level security;
alter table "21 - admin".parametro_log enable row level security;

insert into "21 - admin".parametro (chave, grupo, rotulo, descricao, tipo, valor, unidade, minimo, maximo, publico, ordem, padrao)
select v.*, v.column6 from (values
  ('fin.contas_monitoradas', 'Financeiro', 'Contas bancárias monitoradas', 'Só o extrato destas contas entra em Pago, Entradas e Saídas. Números sem zero à esquerda, separados por vírgula.', 'contas', '["130085736","130086177"]'::jsonb, '', null::numeric, null::numeric, false, 0),
  ('fin.cnpj_aporte_bbl', 'Financeiro', 'CNPJ do aporte BBL', 'Entrada com este CNPJ no histórico é classificada como Aporte BBL.', 'cnpj', '"05406235000100"'::jsonb, '', null::numeric, null::numeric, false, 1),
  ('fin.cnpj_aporte_css', 'Financeiro', 'CNPJ do aporte CSS', 'Entrada com este CNPJ no histórico é classificada como Aporte CSS.', 'cnpj', '"21704420000129"'::jsonb, '', null::numeric, null::numeric, false, 2),
  ('fin.dia_virada', 'Financeiro', 'Dia de virada do mês de contrato', 'A partir deste dia o lançamento conta no mês de contrato seguinte.', 'inteiro', '19'::jsonb, 'dia', 1::numeric, 28::numeric, true, 3),
  ('fin.inicio_contrato', 'Financeiro', 'Início do 2º mês de contrato', 'Datas anteriores são o mês 1 (M1).', 'data', '"2026-07-19"'::jsonb, '', null::numeric, null::numeric, true, 4),
  ('fin.farol_amarelo', 'Financeiro', 'Farol amarelo a partir de', 'Percentual do orçado já realizado.', 'numero', '90'::jsonb, '%', 0::numeric, 1000::numeric, true, 5),
  ('fin.farol_vermelho', 'Financeiro', 'Farol vermelho acima de', 'Percentual do orçado já realizado.', 'numero', '100'::jsonb, '%', 0::numeric, 1000::numeric, true, 6),
  ('sup.aging_ok', 'Suprimentos', 'Aging: OK até', 'Dias em aberto da solicitação.', 'inteiro', '7'::jsonb, 'dias', 1::numeric, 3650::numeric, true, 7),
  ('sup.aging_atencao', 'Suprimentos', 'Aging: Atenção até', 'Dias em aberto da solicitação.', 'inteiro', '15'::jsonb, 'dias', 2::numeric, 3650::numeric, true, 8),
  ('sup.aging_prioritario', 'Suprimentos', 'Aging: Prioritário até', 'Acima disso é Crítico.', 'inteiro', '30'::jsonb, 'dias', 3::numeric, 3650::numeric, true, 9),
  ('sup.teto_estimado', 'Suprimentos', 'Teto do valor estimado por item', 'Estimativa acima disto é descartada (provável erro de digitação).', 'numero', '10000000'::jsonb, 'R$', 1::numeric, 1000000000000.0::numeric, true, 10),
  ('sup.teto_evitado', 'Suprimentos', 'Teto da menor proposta (valor evitado)', 'Acima disto o item não gera valor evitado.', 'numero', '10000000'::jsonb, 'R$', 1::numeric, 1000000000000.0::numeric, true, 11),
  ('est.abc_a', 'Estoque', 'Curva ABC: classe A até', 'Percentual acumulado do valor da obra.', 'numero', '80'::jsonb, '%', 1::numeric, 99::numeric, true, 12),
  ('est.abc_b', 'Estoque', 'Curva ABC: classe B até', 'Acima disso é classe C.', 'numero', '95'::jsonb, '%', 2::numeric, 100::numeric, true, 13),
  ('est.tolerancia_item', 'Estoque', 'Tolerância itens x total do relatório', 'Diferença aceita por item na conferência da carga.', 'numero', '0.05'::jsonb, 'R$/item', 0::numeric, 100::numeric, true, 14),
  ('frota.meses_atras', 'Frota', 'Mês a mês: meses para trás', 'Janela do gráfico e da tabela Orçado × ativos.', 'inteiro', '6'::jsonb, 'meses', 0::numeric, 60::numeric, true, 15),
  ('frota.meses_frente', 'Frota', 'Mês a mês: meses para frente', 'Janela do gráfico e da tabela Orçado × ativos.', 'inteiro', '18'::jsonb, 'meses', 0::numeric, 60::numeric, true, 16),
  ('pes.turnover_alerta', 'Pessoas', 'Alerta de turnover do mês acima de', '', 'numero', '5'::jsonb, '%', 0::numeric, 100::numeric, true, 17),
  ('pes.tempo_casa_curto', 'Pessoas', 'Desligado com pouco tempo de casa: até', '', 'inteiro', '30'::jsonb, 'dias', 1::numeric, 3650::numeric, true, 18),
  ('pes.sem_marcacao_alerta', 'Pessoas', 'Alerta de jornada sem marcação acima de', '', 'numero', '3'::jsonb, '%', 0::numeric, 100::numeric, true, 19),
  ('pes.he_dia_min', 'Pessoas', 'Dia com hora extra excessiva: acima de', 'Referência legal: CLT art. 59 (2 h = 120 min).', 'inteiro', '120'::jsonb, 'min', 1::numeric, 720::numeric, true, 20),
  ('qsms.aso_avencer_dias', 'QSMS', 'ASO e audiometria "a vencer" em até', '', 'inteiro', '30'::jsonb, 'dias', 1::numeric, 365::numeric, true, 21),
  ('qsms.trein_avencer_dias', 'QSMS', 'Treinamento "a vencer" em até', '', 'inteiro', '60'::jsonb, 'dias', 1::numeric, 365::numeric, true, 22),
  ('almox.epi_avencer_dias', 'Almoxarifado', 'EPI "a vencer" em até', '', 'inteiro', '30'::jsonb, 'dias', 1::numeric, 365::numeric, true, 23)
) as v
on conflict (chave) do update set grupo = excluded.grupo, rotulo = excluded.rotulo, descricao = excluded.descricao, tipo = excluded.tipo,
  padrao = excluded.padrao, unidade = excluded.unidade, minimo = excluded.minimo, maximo = excluded.maximo, publico = excluded.publico, ordem = excluded.ordem;

-- Leitura usada pelas views e funções de cálculo (o schema não é exposto na API)
create or replace function "21 - admin".param_txt(p_chave text) returns text
language plpgsql stable security definer set search_path to 'public' as $$
declare v text;
begin
  select p.valor #>> '{}' into v from "21 - admin".parametro p where p.chave = p_chave;
  if v is null then raise exception 'parâmetro de cálculo ausente: %', p_chave; end if;
  return v;
end $$;
create or replace function "21 - admin".param_num(p_chave text) returns numeric
language sql stable security definer set search_path to 'public' as $$ select "21 - admin".param_txt(p_chave)::numeric $$;

-- contas monitoradas, sem zero à esquerda; "prefixos" = com % para o like do extrato
create or replace function "21 - admin".param_contas() returns text[]
language sql stable security definer set search_path to 'public' as $$
  select array(select jsonb_array_elements_text(p.valor) from "21 - admin".parametro p where p.chave = 'fin.contas_monitoradas')
$$;
create or replace function "21 - admin".param_contas_prefixos() returns text[]
language sql stable security definer set search_path to 'public' as $$
  select array(select c || '%' from unnest("21 - admin".param_contas()) c)
$$;

-- valores que as telas precisam para calcular e rotular (contas e CNPJ ficam de fora)
create or replace function public.app_param_calc() returns jsonb
language sql stable security definer set search_path to 'public' as $$
  select case when auth.uid() is null then null
         else coalesce((select jsonb_object_agg(p.chave, p.valor) from "21 - admin".parametro p where p.publico), '{}'::jsonb) end
$$;

create or replace function public.app_param_listar() returns jsonb
language plpgsql stable security definer set search_path to 'public' as $$
begin
  if not "21 - admin".adm_pode(auth.uid()) then raise exception 'apenas admin'; end if;
  return jsonb_build_object(
    'parametros', coalesce((select jsonb_agg(jsonb_build_object('chave', p.chave, 'grupo', p.grupo, 'rotulo', p.rotulo, 'descricao', p.descricao,
        'tipo', p.tipo, 'valor', p.valor, 'padrao', p.padrao, 'unidade', p.unidade, 'minimo', p.minimo, 'maximo', p.maximo,
        'em', p.atualizado_em, 'por', u.nome) order by p.ordem)
      from "21 - admin".parametro p left join public.perfil u on u.id = p.atualizado_por), '[]'::jsonb),
    'log', coalesce((select jsonb_agg(to_jsonb(x)) from (
        select l.quando, l.por_nome as por, l.chave, p.rotulo, p.grupo, l.antes, l.depois
          from "21 - admin".parametro_log l left join "21 - admin".parametro p on p.chave = l.chave
         order by l.id desc limit 200) x), '[]'::jsonb));
end $$;

-- grava vários de uma vez (as regras entre parâmetros são conferidas no fim; erro desfaz tudo)
create or replace function public.app_param_salvar(p_valores jsonb) returns jsonb
language plpgsql security definer set search_path to 'public' as $$
declare r record; p "21 - admin".parametro; v_num numeric; v_txt text; v jsonb; v_nome text; v_n int := 0;
begin
  if not "21 - admin".adm_pode(auth.uid()) then raise exception 'apenas admin'; end if;
  if p_valores is null or jsonb_typeof(p_valores) <> 'object' then raise exception 'nada para gravar'; end if;
  select nome into v_nome from public.perfil where id = auth.uid();
  for r in select key, value from jsonb_each(p_valores) loop
    select * into p from "21 - admin".parametro where chave = r.key for update;
    if not found then raise exception 'parâmetro desconhecido: %', r.key; end if;
    v := r.value; v_txt := v #>> '{}';
    if p.tipo in ('numero','inteiro') then
      if jsonb_typeof(v) <> 'number' then raise exception '%: informe um número', p.rotulo; end if;
      v_num := v_txt::numeric;
      if p.tipo = 'inteiro' and v_num <> trunc(v_num) then raise exception '%: informe um número inteiro', p.rotulo; end if;
      if v_num < p.minimo or v_num > p.maximo then raise exception '%: valor fora do limite (% a %)', p.rotulo, p.minimo, p.maximo; end if;
    elsif p.tipo = 'data' then
      if v_txt !~ '^\d{4}-\d{2}-\d{2}$' then raise exception '%: data inválida', p.rotulo; end if;
      perform v_txt::date;
    elsif p.tipo = 'cnpj' then
      if jsonb_typeof(v) <> 'string' or v_txt !~ '^\d{14}$' then raise exception '%: informe os 14 dígitos', p.rotulo; end if;
    else
      if jsonb_typeof(v) <> 'array' or jsonb_array_length(v) = 0
         or exists (select 1 from jsonb_array_elements(v) e where jsonb_typeof(e) <> 'string' or (e #>> '{}') !~ '^[1-9]\d{4,19}$')
        then raise exception '%: informe ao menos uma conta, só números, sem zero à esquerda', p.rotulo; end if;
    end if;
    if v is distinct from p.valor then
      update "21 - admin".parametro set valor = v, atualizado_por = auth.uid(), atualizado_em = now() where chave = p.chave;
      insert into "21 - admin".parametro_log (por, por_nome, chave, antes, depois) values (auth.uid(), v_nome, p.chave, p.valor, v);
      v_n := v_n + 1;
    end if;
  end loop;
  if not ("21 - admin".param_num('sup.aging_ok') < "21 - admin".param_num('sup.aging_atencao')
      and "21 - admin".param_num('sup.aging_atencao') < "21 - admin".param_num('sup.aging_prioritario'))
    then raise exception 'Aging: os limites precisam ser crescentes (OK < Atenção < Prioritário)'; end if;
  if "21 - admin".param_num('est.abc_a') >= "21 - admin".param_num('est.abc_b') then raise exception 'Curva ABC: A precisa ser menor que B'; end if;
  if "21 - admin".param_num('fin.farol_amarelo') > "21 - admin".param_num('fin.farol_vermelho') then raise exception 'Farol: o amarelo não pode passar do vermelho'; end if;
  return jsonb_build_object('alterados', v_n);
end $$;

revoke all on function public.app_param_calc(), public.app_param_listar(), public.app_param_salvar(jsonb) from public, anon;
grant execute on function public.app_param_calc(), public.app_param_listar(), public.app_param_salvar(jsonb) to authenticated;


-- ===== Financeiro: contas monitoradas e CNPJ dos aportes =====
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
       and not (ltrim(coalesce(p5.conta, ''), '0') = any ((select "21 - admin".param_contas())::text[])))
  ), chaves as materialized (
    select chave_parcela k from base where chave_parcela is not null union select chave_juros from base where chave_juros is not null
  ), manual as (  -- saída do extrato que o SIENGE não tem, apropriada pelo credor citado no histórico (primeiro da lista)
    select e.*, a.apropriacao
      from "20 - financeiro".extrato_base() e
      cross join lateral (
        select apr.apropriacao from apr where position(apr.credor in lower(coalesce(e.historico, ''))) > 0 order by apr.n limit 1) a
     where e.tipo = 'Saída' and e.conta like any ((select "21 - admin".param_contas_prefixos())::text[])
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

create or replace function "20 - financeiro".extrato_de(p_parc "20 - financeiro".parcela_ligacao[])
returns table (n int, cod_empresa int, conta text, data date, origem text, historico text, documento text, titulo text,
               tipo text, tipo_entrada text, item bigint, peso numeric, valor numeric, observacao text)
language sql stable set search_path to 'public' as $$
  with e as (
    select x.*, case when x.tipo = 'Saída' and x.historico is not null and (position('juros' in lower(x.historico)) > 0
                      or position('multa' in lower(x.historico)) > 0 or position('pagto c.m.' in lower(x.historico)) > 0)
                     then 'JUROS' else 'PARCELA' end busca
      from "20 - financeiro".extrato_base() x where x.conta like any ((select "21 - admin".param_contas_prefixos())::text[])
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
           case when position((select "21 - admin".param_txt('fin.cnpj_aporte_bbl')) in coalesce(e.historico, '')) > 0 then 'Aporte BBL'
                when position((select "21 - admin".param_txt('fin.cnpj_aporte_css')) in coalesce(e.historico, '')) > 0 then 'Aporte CSS'
                when position('Retenção' in coalesce(e.historico, '')) > 0 then 'Retenção' else 'Outras Receitas' end end,
         w.item, coalesce(w.peso, 1),
         (case when e.tipo = 'Entrada' then e.entradas else e.saidas end) * coalesce(w.peso, 1),
         o.observacao
    from e
    left join pesos w on w.n = e.n and e.tipo = 'Saída'
    left join obs o on o.n = e.n
$$;

-- ===== Suprimentos: tetos e faixas de aging =====
create or replace view "9 - suprimentos".sup_bi_cotacoes_itens as
with m as (
  select l.* from "9 - suprimentos".sup_mapa_linha l
  join "9 - suprimentos".sup_carga k on k.id = l.carga_id and k.ativa
  where l.preco_total is not null and l.preco_total <> 0
), g as (
  select cotacao, insumo, obra, min(seq) as seq, count(*) as n_forn,
         round(min(preco_total), 2) as menor, round(avg(preco_total), 2) as medio
  from m group by cotacao, insumo, obra
), p as (
  select distinct on (cotacao, insumo, obra) cotacao, insumo, obra, qtd, unidade, comprador
  from m order by cotacao, insumo, obra, seq
)
select g.cotacao as "Cotação",
       case g.obra when 430 then 'ZA1004 · Águas Integradas' when 440 then 'ZA0200 · Eficiência Hídrica' else 'Obra ' || g.obra end as "Obra",
       g.insumo as "Insumo", p.qtd as "Qtd", p.unidade as "Unidade", g.n_forn as "Nº de Fornecedores", g.menor as "Menor Proposta",
       case when g.n_forn >= 2 then g.medio end as "Preço Médio (2+ forn.)",
       case when g.n_forn >= 2 and g.menor <= (select "21 - admin".param_num('sup.teto_evitado')) then greatest(0, g.medio - g.menor) else 0 end as "Valor Evitado",
       p.comprador as "Comprador",
       case when g.n_forn >= 6 then '6+' else g.n_forn::text end as "Faixa de Concorrência",
       g.obra::text || '|' || "9 - suprimentos".sup_norm(g.insumo) as "Chave", g.seq as "Seq"
from g join p using (cotacao, insumo, obra);

create or replace view "9 - suprimentos".sup_bi_solicitacoes as
with h as (select "9 - suprimentos".sup_bi_hoje() as hoje),
b as (
  select l.*,
         case when l.sit_aut_item = 'Reprovado' then 'reprovado'
              when l.sit_aut_item is distinct from 'Autorizado' then 'aguardando_autorizacao_item'
              when l.sit_solicitacao = 'Totalmente atendida' and l.pedido is null then 'atendida_contrato'
              when l.pedido is null then 'pronto_para_comprar'
              when l.sit_aut_pedido is distinct from 'Autorizado' then 'aguardando_autorizacao_pedido'
              when l.data_entrega_obra is null then 'aguardando_entrega'
              when coalesce(l.saldo, 0) > 0.0001 then 'entregue_parcial'
              when l.sit_pagamento = 'Totalmente pago' then 'pago'
              when l.nf is not null then 'faturado'
              else 'entregue_total' end as estagio_id,
         "9 - suprimentos".sup_norm(l.item) as item_norm
  from "9 - suprimentos".sup_painel_linha l
  join "9 - suprimentos".sup_carga k on k.id = l.carga_id and k.ativa
  where l.sit_solicitacao is distinct from 'Cancelada' and l.sit_aut_item is distinct from 'Reprovado' and l.sit_pedido is distinct from 'Cancelado'
),
cp as (
  select distinct on (pedido) pedido, data_cotacao
  from "9 - suprimentos".sup_cotped_linha c join "9 - suprimentos".sup_carga k on k.id = c.carga_id and k.ativa
  order by pedido, idx desc
),
ch as (
  select distinct l.obra::text || '|' || "9 - suprimentos".sup_norm(l.insumo) as chave
  from "9 - suprimentos".sup_mapa_linha l join "9 - suprimentos".sup_carga k on k.id = l.carga_id and k.ativa
),
x as (
  select b.*, h.hoje,
         case when b.grupo ~* 'SERVI|LOCA|CONSULTORIA|ASSESS' then 'Serviço / Contrato'
              when b.grupo ~* 'VERBAS|TAXAS|IMPOSTOS' then 'Taxas / Impostos'
              else 'Aquisição / Material' end as tipo_contratacao,
         b.obra::text || '|' || b.item_norm as chave_cotacao,
         case when b.data_solicitacao is null then null else h.hoje - b.data_solicitacao end as dias_aberto
  from b cross join h
),
y as (
  select x.*,
         (x.estagio_id in ('aguardando_autorizacao_item','pronto_para_comprar','aguardando_autorizacao_pedido','aguardando_entrega','entregue_parcial')) as aberto,
         (x.chave_cotacao in (select chave from ch)) as tem_cot,
         cp.data_cotacao as data_cotacao_pedido,
         pr.preco_unit as preco_ref
  from x left join cp on cp.pedido = x.pedido
         left join "9 - suprimentos".sup_bi_preco_ref pr on pr.chave = x.chave_cotacao
),
z as (
  select y.*,
         case when y.aberto and y.dias_aberto is not null then
              (case when y.dias_aberto <= (select "21 - admin".param_num('sup.aging_ok')) then 'OK' when y.dias_aberto <= (select "21 - admin".param_num('sup.aging_atencao')) then 'Atenção' when y.dias_aberto <= (select "21 - admin".param_num('sup.aging_prioritario')) then 'Prioritário' else 'Crítico' end) end as urgencia,
         case when y.pedido is null and y.estagio_id <> 'atendida_contrato' and y.preco_ref is not null
                   and y.preco_ref * coalesce(y.qtd_solicitada, 0) <= (select "21 - admin".param_num('sup.teto_estimado')) then round(y.preco_ref * coalesce(y.qtd_solicitada, 0), 2) end as valor_estimado,
         (y.tipo_contratacao = 'Aquisição / Material' and y.pedido is null and y.estagio_id not in ('reprovado','atendida_contrato')) as escopo_est
  from y
)
select z.sc::text as "Nº da SC", z.sc as "Nº da Solicitação",
       case z.obra when 430 then 'ZA1004 · Águas Integradas' when 440 then 'ZA0200 · Eficiência Hídrica' else 'Obra ' || z.obra end as "Obra",
       case z.obra when 430 then 'ZA1004' when 440 then 'ZA0200' else z.obra::text end as "Obra Sigla",
       z.item as "Item", z.grupo as "Grupo de Insumo", z.qtd_solicitada as "Qtd Solicitada", z.solicitante as "Solicitante",
       z.sit_aut_item as "Situação Autorização do Item", z.pedido as "Nº do Pedido", z.comprador as "Comprador", z.fornecedor as "Fornecedor",
       z.sit_aut_pedido as "Situação Autorização do Pedido", z.nf as "Nº da Nota Fiscal", z.valor_nf as "Valor da Nota",
       z.sit_pagamento as "Situação do Pagamento", z.data_solicitacao as "Data da Solicitação", z.previsao_entrega as "Previsão de Entrega",
       z.data_entrega_obra as "Data Entrega na Obra",
       case z.estagio_id when 'aguardando_autorizacao_item' then '1. Aguardando autorização do item' when 'pronto_para_comprar' then '2. Pronto para comprar'
         when 'aguardando_autorizacao_pedido' then '3. Aguardando autorização do pedido' when 'aguardando_entrega' then '4. Aguardando entrega'
         when 'entregue_parcial' then '5. Entregue parcialmente' when 'entregue_total' then '6. Entregue (sem nota fiscal)' when 'faturado' then '7. Faturado'
         when 'pago' then '8. Pago' when 'atendida_contrato' then '9. Atendida por contrato (sem pedido)' else '9. Reprovado' end as "Estágio",
       case when z.aberto then 'Sim' else 'Não' end as "Backlog Aberto", z.dias_aberto as "Dias em Aberto", z.urgencia as "Urgência",
       case z.urgencia when 'OK' then '0–' || (select "21 - admin".param_num('sup.aging_ok'))::int || ' dias' when 'Atenção' then ((select "21 - admin".param_num('sup.aging_ok'))::int + 1) || '–' || (select "21 - admin".param_num('sup.aging_atencao'))::int || ' dias' when 'Prioritário' then ((select "21 - admin".param_num('sup.aging_atencao'))::int + 1) || '–' || (select "21 - admin".param_num('sup.aging_prioritario'))::int || ' dias' when 'Crítico' then '> ' || (select "21 - admin".param_num('sup.aging_prioritario'))::int || ' dias' end as "Faixa de Aging",
       case z.urgencia when 'OK' then 1 when 'Atenção' then 2 when 'Prioritário' then 3 when 'Crítico' then 4 end as "Faixa de Aging Ordem",
       case when z.data_solicitacao is null or z.data_aut_solicitacao is null then null else z.data_aut_solicitacao - z.data_solicitacao end as "Lead Solicitação → Autorização",
       case when z.data_pedido is null or z.data_aut_pedido is null then null else z.data_aut_pedido - z.data_pedido end as "Lead Pedido → Autorização",
       case when z.data_pedido is null or z.data_entrega_obra is null then null else z.data_entrega_obra - z.data_pedido end as "Lead Pedido → Entrega",
       case when z.tem_cot then 'Sim' else 'Não' end as "Tem Cotação",
       case when z.estagio_id = 'pronto_para_comprar' then (case when z.tem_cot then 'Cotado, aguardando aprovação' else 'Pronto para cotar' end)
            when z.estagio_id = 'aguardando_autorizacao_pedido' then 'Aguardando autorização do pedido'
            when z.estagio_id = 'aguardando_entrega' then 'Aguardando entrega' end as "Fila do Comprador",
       case when z.estagio_id = 'pronto_para_comprar' then (case when z.tem_cot then 2 else 1 end)
            when z.estagio_id = 'aguardando_autorizacao_pedido' then 3 when z.estagio_id = 'aguardando_entrega' then 4 end as "Fila do Comprador Ordem",
       case when z.previsao_entrega is null then null else z.hoje - z.previsao_entrega end as "Dias de Atraso da Previsão",
       case when z.data_cotacao_pedido is null or z.data_pedido is null then null else z.data_pedido - z.data_cotacao_pedido end as "Lead Cotação → Pedido",
       z.valor_estimado as "Valor Estimado (sem pedido)",
       case when z.escopo_est then 'Sim' else 'Não' end as "Escopo da Estimativa",
       case when not z.escopo_est then null when z.valor_estimado is null then (case when z.preco_ref is not null then 'Estimativa a revisar' else 'Sem cotação equivalente' end)
            else 'Com preço de referência' end as "Situação da Estimativa",
       case when z.nf is not null and z.valor_nf is not null then z.nf || '|' || coalesce(z.fornecedor, '') end as "Chave NF",
       case when z.valor_estimado is null then null else z.valor_estimado / (case when z.qtd_solicitada is null or z.qtd_solicitada = 0 then 1 else z.qtd_solicitada end) end as "Preço Unit. Estimado (exibição)"
from z;

-- ===== Estoque: curva ABC e tolerância da carga =====
create or replace view "9 - suprimentos".sup_bi_estoque as
with p as (
  select o.*, case o.obra when 430 then 'Águas Integradas' when 440 then 'Eficiência Hídrica' end as consorcio,
         max(o.data_posicao) over (partition by o.obra) as ultima
  from "9 - suprimentos".sup_estoque_posicao o join "9 - suprimentos".sup_carga k on k.id = o.carga_id and k.ativa
), i as (
  select it.*, p.obra, p.empresa, p.obra_sienge, p.consorcio, p.data_posicao, p.exportado_em,
         (p.data_posicao = p.ultima) as mais_recente,
         sum(coalesce(it.custo_total, 0)) over (partition by it.carga_id) as tot,
         coalesce(sum(coalesce(it.custo_total, 0)) over (partition by it.carga_id order by it.custo_total desc nulls last, it.codigo asc, it.seq
              rows between unbounded preceding and 1 preceding), 0) as ant,
         count(*) over (partition by it.carga_id, it.codigo) as rep
  from "9 - suprimentos".sup_estoque_item it join p on p.carga_id = it.carga_id
)
select i.consorcio as "Consórcio", i.empresa as "Empresa", i.obra_sienge as "Obra SIENGE", i.data_posicao as "Data da Posição", i.exportado_em as "Exportado em",
       case when i.mais_recente then 'Sim' else 'Não' end as "Mais Recente",
       i.insumo as "Insumo", i.codigo as "Código", i.descricao as "Descrição", i.grupo as "Grupo", i.familia as "Família", i.unidade as "Unidade",
       i.quantidade as "Quantidade", i.custo_medio as "Custo Médio", i.custo_total as "Custo Total", i.estoque_minimo as "Estoque Mínimo", i.qtd_reservada as "Quantidade Reservada",
       case when i.tot = 0 then null when i.ant / i.tot < (select "21 - admin".param_num('est.abc_a')) / 100 then 'A' when i.ant / i.tot < (select "21 - admin".param_num('est.abc_b')) / 100 then 'B' else 'C' end as "Classe ABC",
       case when i.tot = 0 then null else coalesce(i.custo_total, 0) / i.tot end as "Participação na Obra",
       nullif(concat_ws('; ',
         case when i.quantidade is null or i.quantidade <= 0 then 'quantidade zerada ou negativa' end,
         case when i.custo_total is null then 'sem custo total' end,
         case when i.quantidade is not null and i.custo_medio is not null and i.custo_total is not null and abs(i.quantidade * i.custo_medio - i.custo_total) > 0.05
              then 'custo total diferente de quantidade × custo médio' end,
         case when i.familia is null then 'sem família' end,
         case when i.rep > 1 then 'código repetido na mesma posição' end), '') as "Pendências"
from i;

create or replace function public.app_sup_carga_finalizar(p_carga bigint, p_lidas int default null, p_fora int default null)
returns jsonb language plpgsql security definer set search_path to 'public' as $$
declare c "9 - suprimentos".sup_carga; n int; v_obras int[]; v_aviso text; p "9 - suprimentos".sup_estoque_posicao;
begin
  if not "9 - suprimentos".sup_carga_pode(auth.uid()) then raise exception 'sem permissão'; end if;
  select * into c from "9 - suprimentos".sup_carga where id = p_carga and status = 'pendente' for update;
  if not found then raise exception 'carga não encontrada ou já encerrada'; end if;
  if c.tipo = 'painel' then
    select count(*), array_agg(distinct obra order by obra) into n, v_obras from "9 - suprimentos".sup_painel_linha where carga_id = p_carga;
  elsif c.tipo = 'mapa' then
    select count(*), array_agg(distinct obra order by obra) into n, v_obras from "9 - suprimentos".sup_mapa_linha where carga_id = p_carga;
  elsif c.tipo = 'estoque' then
    select * into p from "9 - suprimentos".sup_estoque_posicao where carga_id = p_carga;
    if not found then raise exception 'posição de estoque sem cabeçalho (obra/data) — nada foi alterado'; end if;
    select count(*) into n from "9 - suprimentos".sup_estoque_item where carga_id = p_carga;
    v_obras := array[p.obra];
  else
    select count(*), array_agg(distinct obra order by obra) into n, v_obras from "9 - suprimentos".sup_cotped_linha where carga_id = p_carga;
  end if;
  if coalesce(n, 0) = 0 then
    update "9 - suprimentos".sup_carga set status = 'erro', erro = 'nenhuma linha válida no arquivo', concluido_em = now() where id = p_carga;
    raise exception 'nenhuma linha válida no arquivo — nada foi alterado';
  end if;
  if c.tipo = 'painel' then
    update "9 - suprimentos".sup_carga set ativa = false where tipo = 'painel' and ativa;
    delete from "9 - suprimentos".sup_painel_linha where carga_id in (select id from "9 - suprimentos".sup_carga where tipo = 'painel' and id <> p_carga);
  elsif c.tipo = 'mapa' then
    delete from "9 - suprimentos".sup_mapa_linha where carga_id <> p_carga and obra = any (v_obras)
      and carga_id in (select id from "9 - suprimentos".sup_carga where tipo = 'mapa');
    update "9 - suprimentos".sup_carga k set ativa = false where k.tipo = 'mapa' and k.ativa and k.id <> p_carga
      and not exists (select 1 from "9 - suprimentos".sup_mapa_linha l where l.carga_id = k.id);
  elsif c.tipo = 'estoque' then
    -- mesma obra no mesmo dia: a exportação nova substitui a anterior (como no BI, vale a mais recente); outros dias ficam de histórico
    delete from "9 - suprimentos".sup_estoque_item where carga_id in
      (select o.carga_id from "9 - suprimentos".sup_estoque_posicao o where o.obra = p.obra and o.data_posicao = p.data_posicao and o.carga_id <> p_carga);
    delete from "9 - suprimentos".sup_estoque_posicao where obra = p.obra and data_posicao = p.data_posicao and carga_id <> p_carga;
    update "9 - suprimentos".sup_carga k set ativa = false where k.tipo = 'estoque' and k.ativa and k.id <> p_carga
      and not exists (select 1 from "9 - suprimentos".sup_estoque_posicao o where o.carga_id = k.id);
  else
    update "9 - suprimentos".sup_carga set ativa = false where tipo = 'vinculados' and ativa;
    delete from "9 - suprimentos".sup_cotped_linha where carga_id in (select id from "9 - suprimentos".sup_carga where tipo = 'vinculados' and id <> p_carga);
  end if;
  v_aviso := c.aviso;
  if coalesce(p_fora, 0) > 0 then v_aviso := concat_ws(' · ', v_aviso, p_fora || ' linha(s) de outras obras ignoradas'); end if;
  if c.tipo = 'estoque' and p.total_obra is not null then
    declare v_soma numeric; begin
      select sum(coalesce(custo_total, 0)) into v_soma from "9 - suprimentos".sup_estoque_item where carga_id = p_carga;
      if abs(v_soma - p.total_obra) > "21 - admin".param_num('est.tolerancia_item') * n then
        v_aviso := concat_ws(' · ', v_aviso, 'soma dos itens (' || to_char(v_soma, 'FM999G999G990D00') || ') difere do "Total da obra" do relatório (' || to_char(p.total_obra, 'FM999G999G990D00') || ')');
      end if; end;
  end if;
  update "9 - suprimentos".sup_carga set status = 'ok', ativa = true, obras = v_obras, linhas = n, fora_escopo = p_fora, aviso = v_aviso, concluido_em = now() where id = p_carga;
  return jsonb_build_object('carga_id', p_carga, 'tipo', c.tipo, 'linhas', n, 'obras', v_obras, 'aviso', v_aviso,
    'data_posicao', case when c.tipo = 'estoque' then p.data_posicao end);
end $$;

-- ===== Pessoas › Horas: dia com hora extra excessiva =====
create or replace function public.app_pes_horas()
returns jsonb language plpgsql stable security definer set search_path to 'public', '18 - rh' as $$
declare r jsonb;
begin
  if not coalesce("18 - rh".pes_bi_pode(auth.uid()), false) then raise exception 'sem permissão'; end if;
  with fv as (
    select f.id,
           coalesce(nullif(btrim(p.nome), ''), f.nome) as nome,
           coalesce(nullif(btrim(p.frente_empresa), ''), case e.consorcio when 'ZA1004' then 'ÁGUAS INTEGRADAS' when 'ZA0200' then 'EFICIÊNCIA HÍDRICA' else e.sigla end) as empresa,
           coalesce(nullif(btrim(p.area), ''), 'Sem área') as area,
           coalesce(c.nome, nullif(btrim(f.cargo), ''), 'Sem cargo') as cargo,
           coalesce(g1.nome, g2.nome, 'Sem gestor no app') as gestor
      from "18 - rh".funcionario f
      join "18 - rh".empresa e on e.cnpj = f.cnpj
      left join public.perfil p on p.id = f.perfil_id
      left join "9 - suprimentos".sup_cargo c on c.id = p.cargo_id
      left join public.perfil g1 on g1.id = p.aprovador_uuid
      left join public.perfil g2 on g2.id = p.aprovador2_uuid
     where not "18 - rh".rh_terceiro(f.perfil_id)
  ), d0 as (
    select pd.funcionario_id, pd.data, pd.parcial, pd.marcacoes, pd.htrab_min, pd.he_min, pd.atraso_min, pd.falta_min, pd.dsr_min,
           "18 - rh".prev_min(pd.horario) as prev, tv.marcacoes as marc_val,
           -- só recalcula quando há ajuste validado: sem marcações, calc_marcacoes devolve falta no dia inteiro
           case when tv.funcionario_id is not null then "18 - rh".calc_marcacoes(pd.horario, tv.marcacoes) end as cv
      from "18 - rh".ponto_dia pd
      join fv on fv.id = pd.funcionario_id
      left join "18 - rh".tratativa tv on tv.funcionario_id = pd.funcionario_id and tv.data = pd.data and tv.status = 'validado' and tv.acao = 'ajustar'
  ), d as (
    select funcionario_id, data, parcial, dsr_min, prev, cv is not null as validado,
           case when cv is not null then marc_val else marcacoes end as marcacoes,
           case when cv is not null then (cv->>'htrab')::int  else htrab_min  end as htrab_min,
           case when cv is not null then (cv->>'he')::int     else he_min     end as he_min,
           case when cv is not null then (cv->>'atraso')::int else atraso_min end as atraso_min,
           case when cv is not null then (cv->>'falta')::int  else falta_min  end as falta_min
      from d0
  ), pm as (
    select funcionario_id as f, to_char(data, 'YYYY-MM') as m,
           count(*) filter (where cardinality(marcacoes) > 0) as dt,
           sum(coalesce(htrab_min, 0)) as ht, sum(coalesce(he_min, 0)) as he,
           count(*) filter (where coalesce(he_min, 0) > (select "21 - admin".param_num('pes.he_dia_min'))) as d2,
           sum(coalesce(falta_min, 0)) as fa, count(*) filter (where falta_min > 0) as df,
           sum(coalesce(atraso_min, 0)) as atm, count(*) filter (where atraso_min > 0) as atn,
           count(*) filter (where dsr_min > 0) as dsr,
           coalesce(sum(prev) filter (where not parcial), 0) as pv,
           coalesce(sum(falta_min) filter (where not parcial), 0) as fav,
           count(*) filter (where validado) as val
      from d group by 1, 2
  )
  select jsonb_build_object(
    'de', (select min(data) from d), 'ate', (select max(data) from d),
    'carga', (select max(processado_em) from "18 - rh".arquivo where status = 'ok'),
    'pessoas', coalesce((select jsonb_agg(jsonb_build_object('id', fv.id, 'n', fv.nome, 'e', fv.empresa, 'a', fv.area, 'cg', fv.cargo, 'ge', fv.gestor))
                           from fv where exists (select 1 from pm where pm.f = fv.id)), '[]'::jsonb),
    'meses', coalesce((select jsonb_agg(to_jsonb(pm)) from pm), '[]'::jsonb)
  ) into r;
  return r;
end $$;

-- ===== QSMS: janelas de "a vencer" =====
create or replace view "16 - qsms".bi_sst_saude as
with u as (
  select distinct on (coalesce(s.pessoa_uuid::text, lower(s.colaborador_nome))) s.*
  from "16 - qsms".sst_aso s left join public.perfil p on p.id = s.pessoa_uuid
  where s.anulado_em is null and (s.pessoa_uuid is null or coalesce(p.ativo, true))
  order by coalesce(s.pessoa_uuid::text, lower(s.colaborador_nome)), s.data_exame desc nulls last, s.criado_em desc),
c as (
  select u.*, p.matricula as p_mat, coalesce(p.nome, u.colaborador_nome) as p_nome, coalesce(p.area, u.area) as p_area,
    coalesce(sc.nome, p.cargo, u.cargo) as p_cargo, p.consorcio as p_cons, "16 - qsms".sst_hoje() as hoje,
    case when u.vencimento is null then 'Sem data' when u.vencimento < "16 - qsms".sst_hoje() then 'Vencido'
         when u.vencimento <= "16 - qsms".sst_hoje() + (select "21 - admin".param_num('qsms.aso_avencer_dias'))::int then ('A vencer (' || (select "21 - admin".param_num('qsms.aso_avencer_dias'))::int || ' dias)') else 'Em dia' end as sit_aso,
    case when not u.audiometria then 'Não realizada' when u.audiometria_proxima is null then 'Sem data'
         when u.audiometria_proxima < "16 - qsms".sst_hoje() then 'Vencida'
         when u.audiometria_proxima <= "16 - qsms".sst_hoje() + (select "21 - admin".param_num('qsms.aso_avencer_dias'))::int then ('A vencer (' || (select "21 - admin".param_num('qsms.aso_avencer_dias'))::int || ' dias)') else 'Em dia' end as sit_aud
  from u left join public.perfil p on p.id = u.pessoa_uuid left join "9 - suprimentos".sup_cargo sc on sc.id = p.cargo_id)
select id::text as "ID", coalesce(p_mat, matricula) as "Matrícula", p_nome as "Colaborador", p_area as "Área", p_cons as "Consórcio",
  p_cargo as "Cargo", tipo_exame as "Tipo de Exame", data_exame as "Data do Exame", vencimento as "Vencimento ASO",
  case when audiometria then 'Sim' else 'Não' end as "Realizou Audiometria",
  audiometria_data as "Última Audiometria", audiometria_proxima as "Próxima Audiometria",
  sit_aso as "Situação ASO",
  (case sit_aso when 'Em dia' then 1 when ('A vencer (' || (select "21 - admin".param_num('qsms.aso_avencer_dias'))::int || ' dias)') then 2 when 'Vencido' then 3 else 4 end)::bigint as "Situação ASO Ordem",
  (vencimento - hoje)::bigint as "Dias p/ Vencer ASO",
  sit_aud as "Situação Audiometria",
  (case sit_aud when 'Em dia' then 1 when ('A vencer (' || (select "21 - admin".param_num('qsms.aso_avencer_dias'))::int || ' dias)') then 2 when 'Vencida' then 3 when 'Sem data' then 4 else 5 end)::bigint as "Situação Audiometria Ordem"
from c;

create or replace view "16 - qsms".bi_sst_treinamentos as
with u as (
  select distinct on (coalesce(t.pessoa_uuid::text, lower(t.colaborador_nome)), t.tipo_id) t.*
  from "16 - qsms".sst_treinamento t left join public.perfil p on p.id = t.pessoa_uuid
  where t.anulado_em is null and (t.pessoa_uuid is null or coalesce(p.ativo, true))
  order by coalesce(t.pessoa_uuid::text, lower(t.colaborador_nome)), t.tipo_id, t.data_realizacao desc nulls last, t.criado_em desc),
c as (
  select u.*, tt.nome as tipo_nome, tt.validade_meses, coalesce(u.carga_horaria, tt.carga_horaria, 0) as ch,
    coalesce(p.nome, u.colaborador_nome) as p_nome, coalesce(p.area, u.area) as p_area,
    coalesce(sc.nome, p.cargo, u.cargo) as p_cargo, p.consorcio as p_cons,
    (u.data_realizacao + make_interval(months => tt.validade_meses))::date as venc
  from u join "16 - qsms".sst_treinamento_tipo tt on tt.id = u.tipo_id
  left join public.perfil p on p.id = u.pessoa_uuid left join "9 - suprimentos".sup_cargo sc on sc.id = p.cargo_id),
s as (
  select c.*, case when data_realizacao is null then 'Sem data de realização' when venc < "16 - qsms".sst_hoje() then 'Vencido'
                   when venc <= "16 - qsms".sst_hoje() + (select "21 - admin".param_num('qsms.trein_avencer_dias'))::int then ('A vencer (' || (select "21 - admin".param_num('qsms.trein_avencer_dias'))::int || ' dias)') else 'Válido' end as sit
  from c)
select id::text as "ID", p_nome as "Colaborador", p_area as "Área", p_cons as "Consórcio", p_cargo as "Cargo",
  tipo_nome as "Treinamento", data_realizacao as "Data de Realização", ch::double precision as "Carga Horária (h)",
  instrutor as "Instrutor", validade_meses::double precision as "Validade (meses)",
  case when data_realizacao is null then null else 'Concluído' end as "Status de Realização",
  venc as "Vencimento", sit as "Situação",
  (case sit when 'Válido' then 1 when ('A vencer (' || (select "21 - admin".param_num('qsms.trein_avencer_dias'))::int || ' dias)') then 2 when 'Vencido' then 3 when 'Não realizado' then 4 else 5 end)::bigint as "Situação Ordem",
  case when data_realizacao is null then 'Sem data'
       else (array['jan','fev','mar','abr','mai','jun','jul','ago','set','out','nov','dez'])[extract(month from data_realizacao)::int]
            || '/' || to_char(data_realizacao, 'YY') end as "Mês de Realização",
  coalesce(date_trunc('month', data_realizacao)::date, date '2999-01-01') as "Mês de Realização Ordem"
from s;

create or replace function public.app_sst_painel(p_de date, p_ate date, p_consorcio text default null)
returns jsonb language plpgsql security definer set search_path to 'public' as $$
declare v_c text := nullif(btrim(p_consorcio),''); v_hoje date := "16 - qsms".sst_hoje(); r jsonb;
begin
  perform "16 - qsms".sst_gestao_check();
  with
  i as (select * from "16 - qsms".bi_sst_inspecoes where "Data" between p_de and p_ate and (v_c is null or "Consórcio" = v_c)),
  d as (select * from "16 - qsms".bi_sst_dds where "Data" between p_de and p_ate and (v_c is null or "Consórcio" = v_c)),
  o as (select * from "16 - qsms".sst_ocorrencia where anulado_em is null and data between p_de and p_ate and (v_c is null or consorcio = v_c)),
  s as (select * from "16 - qsms".bi_sst_saude where v_c is null or "Consórcio" = v_c),
  t as (select * from "16 - qsms".bi_sst_treinamentos where v_c is null or "Consórcio" = v_c),
  cm as (select * from "16 - qsms".bi_sst_cipa_membros where v_c is null or "Consórcio" = v_c),
  cr as (select * from "16 - qsms".bi_sst_cipa_reunioes where "Data" between p_de and p_ate and (v_c is null or "Consórcio" = v_c)),
  nc as (select x.* from "16 - qsms".sst_inspecao_item x join "16 - qsms".sst_inspecao ii on ii.id = x.inspecao_id
         where ii.anulado_em is null and x.trat_status = 'pendente' and (v_c is null or ii.consorcio = v_c))
  select jsonb_build_object(
    'inspecoes', (select jsonb_build_object('n', count(*), 'itens', coalesce(sum("Itens Verificados"),0), 'ncs', coalesce(sum("NCs Encontradas"),0),
        'tratadas', coalesce(sum("NCs Tratadas"),0),
        'conformidade', case when sum("Itens Verificados") > 0 then round(((sum("Itens Verificados") - sum("NCs Encontradas")) / sum("Itens Verificados"))::numeric, 4) end,
        'tratativas', case when sum("NCs Encontradas") > 0 then round((sum("NCs Tratadas") / sum("NCs Encontradas"))::numeric, 4) end) from i),
    'nc_pendentes', (select jsonb_build_object('n', count(*), 'vencidas', count(*) filter (where prazo < v_hoje)) from nc),
    'dds', (select jsonb_build_object('n', count(*), 'participacoes', coalesce(sum("Participantes"),0), 'efetivo', coalesce(sum("Efetivo da Área"),0),
        'participacao', case when sum("Efetivo da Área") > 0 then round((sum("Participantes") / sum("Efetivo da Área"))::numeric, 4) end,
        'horas', round(coalesce(sum("Duração (min)"),0)::numeric / 60, 1),
        'homem_hora', round(coalesce(sum("Participantes" * "Duração (min)"),0)::numeric / 60, 1)) from d),
    'ocorrencias', (select jsonb_build_object('acidentes', count(*) filter (where natureza = 'Acidente'),
        'com_afastamento', count(*) filter (where natureza = 'Acidente' and classificacao = 'Com Afastamento'),
        'sem_afastamento', count(*) filter (where natureza = 'Acidente' and classificacao = 'Sem Afastamento'),
        'graves', count(*) filter (where natureza = 'Acidente' and gravidade in ('Grave','Fatal')),
        'quase_acidentes', count(*) filter (where natureza = 'Quase acidente'),
        'incidentes', count(*) filter (where natureza = 'Incidente'),
        'a_validar', count(*) filter (where status = 'registrada'),
        'dias_perdidos', coalesce(sum(dias_perdidos) filter (where natureza = 'Acidente'),0),
        'proprios', count(*) filter (where natureza = 'Acidente' and vinculo = 'Próprio'),
        'terceiros', count(*) filter (where natureza = 'Acidente' and vinculo = 'Terceiro')) from o),
    'dias_sem_acidente_afast', (select v_hoje - max(data) from "16 - qsms".sst_ocorrencia
        where anulado_em is null and natureza = 'Acidente' and classificacao = 'Com Afastamento' and (v_c is null or consorcio = v_c)),
    'acoes', (select jsonb_build_object('abertas', count(*) filter (where ac.status <> 'Concluída'),
        'vencidas', count(*) filter (where ac.status <> 'Concluída' and ac.prazo < v_hoje), 'concluidas', count(*) filter (where ac.status = 'Concluída'))
      from "16 - qsms".sst_acao ac join "16 - qsms".sst_ocorrencia oo on oo.id = ac.ocorrencia_id
      where ac.anulado_em is null and oo.anulado_em is null and (v_c is null or oo.consorcio = v_c)),
    'aso', (select jsonb_build_object('total', count(*), 'em_dia', count(*) filter (where "Situação ASO" = 'Em dia'),
        'a_vencer', count(*) filter (where "Situação ASO" like 'A vencer%'), 'vencidos', count(*) filter (where "Situação ASO" = 'Vencido'),
        'sem_data', count(*) filter (where "Situação ASO" = 'Sem data'),
        'audio_vencidas', count(*) filter (where "Situação Audiometria" = 'Vencida')) from s),
    'treinamentos', (select jsonb_build_object('total', count(*), 'validos', count(*) filter (where "Situação" = 'Válido'),
        'a_vencer', count(*) filter (where "Situação" like 'A vencer%'), 'vencidos', count(*) filter (where "Situação" = 'Vencido'),
        'sem_data', count(*) filter (where "Situação" = 'Sem data de realização'),
        'por_tipo', coalesce((select jsonb_agg(jsonb_build_object('tipo', tp, 'validos', v, 'a_vencer', av, 'vencidos', ve, 'sem_data', sd) order by tp)
          from (select "Treinamento" tp, count(*) filter (where "Situação"='Válido') v, count(*) filter (where "Situação" like 'A vencer%') av,
                count(*) filter (where "Situação"='Vencido') ve, count(*) filter (where "Situação"='Sem data de realização') sd
                from t group by 1) z), '[]'::jsonb)) from t),
    'cipa', jsonb_build_object('ativos', (select count(*) from cm where "Situação do Mandato" = 'Ativo'),
        'titulares', (select count(*) from cm where "Situação do Mandato" = 'Ativo' and "Tipo" = 'Titular'),
        'suplentes', (select count(*) from cm where "Situação do Mandato" = 'Ativo' and "Tipo" = 'Suplente'),
        'fim_mandato', (select max("Fim do Mandato") from cm where "Situação do Mandato" = 'Ativo'),
        'reunioes', (select count(*) from cr),
        'presenca', (select case when sum("Total de Membros") > 0 then round((sum("Presentes") / sum("Total de Membros"))::numeric, 4) end from cr)),
    'por_responsavel', coalesce((select jsonb_agg(jsonb_build_object('nome', nome, 'inspecoes', ni, 'dds', nd, 'ncs', nn) order by ni + nd desc, nome)
        from (select nome, sum(ni) ni, sum(nd) nd, sum(nn) nn from (
                select "Responsável" nome, count(*) ni, 0 nd, sum("NCs Encontradas") nn from i group by 1
                union all select "Responsável", 0, count(*), 0 from d group by 1) u group by nome) z), '[]'::jsonb),
    'por_semana', coalesce((select jsonb_agg(jsonb_build_object('semana', sem, 'inspecoes', ni, 'dds', nd) order by sem)
        from (select sem, sum(ni) ni, sum(nd) nd from (
                select date_trunc('week', "Data")::date sem, count(*) ni, 0 nd from i group by 1
                union all select date_trunc('week', "Data")::date, 0, count(*) from d group by 1) u group by sem) z), '[]'::jsonb)
  ) into r;
  return r;
end $$;

commit;
