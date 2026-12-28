-- Gestão Financeira · subtela restrita "Aporte" (2026-12-28): projeção mensal de pagamentos e aportes de CAI e CEH.
--   "20 - financeiro".aporte   um registro por aporte (nº): mês de referência, premissas e ajustes manuais (jsonb)
--   app_bi_aporte(nº)          lista dos aportes + o escolhido (sem nº, o último)
--   app_bi_aporte_base(mês)    parcelas em aberto do mês e vencidas + orçado dos 2 meses seguintes, da carga ativa
--   app_bi_aporte_salvar(...)  grava; recusa se outra pessoa salvou antes (versão)
-- Os cálculos ficam no aparelho (bi.html) e nas fórmulas do Excel exportado. Nasce só para admin (bi_tela.so_admin).
-- Depende de: migracao_bi_modulo, migracao_fin_bi_motor. Só cria; não altera nada existente. Pode rodar mais de uma vez.
begin;

create table if not exists "20 - financeiro".aporte (
  numero int primary key check (numero > 0),
  mes date not null check (extract(day from mes) = 1),
  cfg jsonb not null check (jsonb_typeof(cfg) = 'object'),
  versao int not null default 1,
  por uuid default auth.uid(), em timestamptz not null default now()
);
alter table "20 - financeiro".aporte enable row level security;
revoke all on "20 - financeiro".aporte from public, anon, authenticated;

insert into "21 - admin".bi_tela (chave, bi, nome, ordem, so_admin) values ('fin.aporte', 'fin', 'Aporte', 13, true) on conflict (chave) do nothing;

create or replace function public.app_bi_aporte(p_numero int default null) returns jsonb
language plpgsql stable security definer set search_path to 'public' as $$
begin
  if not coalesce("21 - admin".bi_pode(auth.uid(), 'fin.aporte'), false) then raise exception 'sem permissão para esta tela'; end if;
  return jsonb_build_object(
    'hoje', (now() at time zone 'America/Sao_Paulo')::date,
    'lista', coalesce((select jsonb_agg(jsonb_build_object('n', a.numero, 'mes', a.mes) order by a.numero desc) from "20 - financeiro".aporte a), '[]'::jsonb),
    'ap', (select jsonb_build_object('n', a.numero, 'cfg', a.cfg || jsonb_build_object('mes', a.mes), 'versao', a.versao, 'em', a.em, 'por', p.nome)
             from "20 - financeiro".aporte a left join public.perfil p on p.id = a.por
            where a.numero = coalesce(p_numero, (select max(numero) from "20 - financeiro".aporte))));
end $$;

create or replace function public.app_bi_aporte_base(p_mes date) returns jsonb
language plpgsql stable security definer set search_path to 'public' as $$
declare v_ini date := date_trunc('month', p_mes)::date; v_fim date := (date_trunc('month', p_mes) + interval '1 month - 1 day')::date; r jsonb;
begin
  if not coalesce("21 - admin".bi_pode(auth.uid(), 'fin.aporte'), false) then raise exception 'sem permissão para esta tela'; end if;
  if p_mes is null then raise exception 'informe o mês'; end if;
  with pl as materialized (select * from "20 - financeiro".plano()),
  c as (
    -- valor da parcela = líquido (bruto quando o líquido é zero); o % já vem repartido e sem apropriação repetida
    select p.ord, p.cod_empresa e, p.documento, p.num_documento, p.titulo, p.parcela, p.origem, p.credor, p.emissao, p.vencimento, p.status, p.observacao, p.item,
           coalesce(nullif(p.liquido, 0), p.bruto) valor, case when p.item is null then 1 when p.bruto <> 0 then p.prorateado / p.bruto end pct
      from "20 - financeiro".parcelas() p
     where p.situacao = 'A Pagar' and p.cod_empresa in (11, 12)
       and p.data_status <= v_fim   -- o que vence antes do mês sai do saldo previsto; vencida entra no aporte
  ), b as (
    select c.*, l.d ->> 'Cód. credor' cod_credor, pl.n3j, pl.n4j, pl.n4, pl.resp,
           -- pagamento de pessoal: sem nome nem observação, como no resto do BI
           (coalesce(pl.mo, false) or c.item is null) and coalesce(c.documento, '') in ('', 'ADT', 'FOL', 'GPS', 'DARF', 'RAD') oculto,
           row_number() over (partition by c.titulo, c.parcela, c.item, c.documento order by c.ord) rep
      from c left join pl on pl.chave = c.item left join "20 - financeiro".linhas('parcelas') l on l.n = c.ord
     where coalesce(c.valor, 0) <> 0 and coalesce(c.pct, 0) <> 0
  )
  select jsonb_build_object(
    'mes', v_ini,
    'cargas', coalesce((select jsonb_object_agg(k.tipo, k.concluido_em) from "20 - financeiro".fin_carga k where k.ativa), '{}'::jsonb),
    'base', coalesce((select jsonb_agg(jsonb_build_array(
        concat_ws('|', titulo, parcela, coalesce(item::text, '-'), documento) || case when rep > 1 then '#' || rep else '' end,
        e, documento, num_documento, titulo, parcela, origem, case when oculto then null else cod_credor end,
        case when oculto then case when item is null then '(credor oculto: sem apropriação)' else 'Pagamento de pessoal' end else credor end, emissao, vencimento, status, valor, pct, n4, n3j, n4j, resp,
        case when oculto then null else observacao end) order by e, vencimento, ord) from b), '[]'::jsonb),
    'orc', coalesce((select jsonb_agg(jsonb_build_array(o.e, o.n4, pl.n3j, pl.n4j, o.a, o.b) order by o.e, o.n4) from (
        select cod_empresa e, n4, coalesce(sum(valor) filter (where data < v_ini + interval '2 months'), 0) a,
               coalesce(sum(valor) filter (where data >= v_ini + interval '2 months'), 0) b
          from "20 - financeiro".orcamento('orcamento')
         where data >= v_ini + interval '1 month' and data < v_ini + interval '3 months' group by 1, 2) o left join pl on pl.n4 = o.n4), '[]'::jsonb),
    -- saldo do banco (conta + aplicação, sem contas de passagem), data do extrato, aportes que entraram no mês anterior e data da última entrada
    'saldo', coalesce((select jsonb_agg(jsonb_build_array(x.e, x.saldo, x.ate, x.rec, x.ent) order by x.e) from (
        select left(l.d ->> 'Empresa', 2)::int e, sum(coalesce((l.d ->> 'Entradas')::numeric, 0) - coalesce((l.d ->> 'Saidas')::numeric, 0)) saldo, max((l.d ->> 'Data')::date) ate,
               coalesce(sum((l.d ->> 'Entradas')::numeric) filter (where (l.d ->> 'Data')::date >= v_ini - interval '1 month' and (l.d ->> 'Data')::date < v_ini
                 and l.d ->> 'Conta' !~* 'aplic' and l.d ->> 'Historico' ~ '(05406235|21704420)'), 0) rec,   -- CNPJ das consorciadas
               max((l.d ->> 'Data')::date) filter (where (l.d ->> 'Entradas')::numeric > 0 and (l.d ->> 'Data')::date >= v_ini - interval '1 month') ent
          from "20 - financeiro".linhas('extrato') l
         where left(l.d ->> 'Empresa', 2) in ('11', '12') and l.d ->> 'Conta' !~* '^(rea |transitoria|c-transito|mutuo|muuo)' group by 1) x), '[]'::jsonb),
    -- folha lançada (paga ou não), para avisar que a projeção de mão de obra pode repetir
    'fol', coalesce((select jsonb_agg(distinct jsonb_build_array(p.cod_empresa, p.data_status)) from "20 - financeiro".parcelas() p
        where p.documento = 'FOL' and p.cod_empresa in (11, 12) and p.data_status between v_ini - interval '1 month' and v_fim), '[]'::jsonb),
    'plano', coalesce((select jsonb_agg(jsonb_build_array(n4, n3j, n4j, resp) order by n4) from pl), '[]'::jsonb),   -- para apropriar na tela título sem conta
    'contas_mo', coalesce((select jsonb_agg(jsonb_build_array(n4, n3j, n4j) order by n4) from pl where mo), '[]'::jsonb)) into r;
  return r;
end $$;

-- p_versao = a que o aparelho leu; 0 = aporte novo
create or replace function public.app_bi_aporte_salvar(p_numero int, p_cfg jsonb, p_versao int) returns int
language plpgsql security definer set search_path to 'public' as $$
declare v int; v_mes date;
begin
  if not coalesce("21 - admin".bi_pode(auth.uid(), 'fin.aporte'), false) then raise exception 'sem permissão para esta tela'; end if;
  if p_numero is null or p_numero < 1 or p_versao is null or jsonb_typeof(p_cfg) is distinct from 'object' or length(p_cfg::text) > 2000000 then raise exception 'dados inválidos'; end if;
  v_mes := date_trunc('month', (p_cfg ->> 'mes')::date)::date;
  if v_mes is null then raise exception 'informe o mês de referência'; end if;
  if p_versao = 0 then
    insert into "20 - financeiro".aporte (numero, mes, cfg) values (p_numero, v_mes, p_cfg - 'mes') on conflict do nothing returning versao into v;
    if v is null then raise exception 'o %º aporte já existe. Abra a tela de novo.', p_numero; end if;
  else
    update "20 - financeiro".aporte set mes = v_mes, cfg = p_cfg - 'mes', versao = versao + 1, por = auth.uid(), em = now()
     where numero = p_numero and versao = p_versao returning versao into v;
    if v is null then raise exception 'outra pessoa salvou este aporte antes. Abra a tela de novo para ver a versão atual.'; end if;
  end if;
  return v;
end $$;

revoke all on function public.app_bi_aporte(int), public.app_bi_aporte_base(date), public.app_bi_aporte_salvar(int, jsonb, int) from public, anon;
grant execute on function public.app_bi_aporte(int), public.app_bi_aporte_base(date), public.app_bi_aporte_salvar(int, jsonb, int) to authenticated;

commit;
