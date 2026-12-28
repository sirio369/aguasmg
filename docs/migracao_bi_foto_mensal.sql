-- Módulo BI, etapa 1: FOTO MENSAL dos indicadores que só existem "agora" (2026-12-28).
-- Contas a pagar, pedidos em aberto, itens em falta, EPI vencido, situação de ASO… não têm data própria: quando o dado
-- muda, ou quando um relatório novo substitui o anterior, o valor de ontem se perde e não dá para comparar meses.
-- Todo dia às 23:50 (Brasília) a foto do MÊS CORRENTE é refeita; a do último dia do mês fica como fechamento.
-- Mês passado nunca é regravado. Cada BI tem a própria foto: se um falhar, os outros seguem e o erro fica em bi_foto_exec.
-- Só números agregados (sem nome de pessoa nem de credor). Tabelas fechadas: a leitura virá por RPC, com o acesso de cada tela.
-- Não altera nenhuma tabela, view ou função existente. Pode rodar mais de uma vez.
-- Depende de: parametros_calculo, fin_bi_motor, sup_bi, almox_bi, sst_indicadores.
-- Conferir depois de aplicar: select * from "21 - admin".bi_foto_exec order by mes desc, bi;
begin;

-- Uma linha por mês × BI × indicador × consórcio × quebra. dimensao = '' é o total; as demais quebras repetem o mesmo
-- total aberto por situação, faixa etc. (nunca somar dimensões diferentes entre si).
create table if not exists "21 - admin".bi_foto (
  mes date not null check (extract(day from mes) = 1), bi text not null, indicador text not null,
  consorcio text not null default '', dimensao text not null default '', chave text not null default '',
  valor numeric not null, primary key (mes, bi, indicador, consorcio, dimensao, chave)
);
-- Uma linha por mês × BI. Com foto (tirada_em preenchido), indicador ausente em bi_foto vale zero; sem foto, é "sem base".
-- base_em = quando o relatório de origem foi carregado (nulo nos BIs que leem direto do app).
create table if not exists "21 - admin".bi_foto_exec (
  mes date not null, bi text not null, tirada_em timestamptz, base_em timestamptz, linhas int,
  erro text, erro_em timestamptz, primary key (mes, bi)
);
alter table "21 - admin".bi_foto enable row level security;
alter table "21 - admin".bi_foto_exec enable row level security;
revoke all on "21 - admin".bi_foto, "21 - admin".bi_foto_exec from public, anon, authenticated;

-- ===== o que entra na foto de cada BI =====
create or replace function "21 - admin".bi_foto_financeiro()
returns table (indicador text, consorcio text, dimensao text, chave text, valor numeric)
language sql stable set search_path to 'public' as $$
  with h as (select (now() at time zone 'America/Sao_Paulo')::date as hoje),
  p as materialized (
    select case x.cod_empresa when 11 then 'ZA1004' when 12 then 'ZA0200' else coalesce(x.cod_empresa::text, '') end as cons,
           coalesce(x.documento in ('PCT', 'PPC'), false) as previsao, x.prorateado as v, x.item::text as item, x.vencimento - h.hoje as dias
      from "20 - financeiro".parcelas() x cross join h where x.situacao = 'A Pagar'
  ), a as (select * from p where not previsao)
  select 'a_pagar', cons, '', '', sum(v) from a group by cons
  union all select 'a_pagar', cons, 'prazo',
         case when dias is null then 'Sem vencimento' when dias < 0 then 'Vencido' when dias <= 7 then 'Até 7 dias' when dias <= 30 then '8 a 30 dias' else 'Mais de 30 dias' end, sum(v)
    from a group by 2, 4
  union all select 'a_pagar', cons, 'conta', coalesce(item, 'Sem conta'), sum(v) from a group by 2, 4
  union all select 'previsoes', cons, '', '', sum(v) from p where previsao group by cons
$$;

create or replace function "21 - admin".bi_foto_suprimentos()
returns table (indicador text, consorcio text, dimensao text, chave text, valor numeric)
language sql stable set search_path to 'public' as $$
  with s as materialized (
    select coalesce("Obra Sigla", '') as cons, "Estágio" as estagio, "Urgência" as urgencia, "Dias em Aberto" as dias,
           "Fila do Comprador" as fila, "Valor Estimado (sem pedido)" as est, "Escopo da Estimativa" as escopo, "Backlog Aberto" as aberto
      from "9 - suprimentos".sup_bi_solicitacoes
  ), a as (select * from s where aberto = 'Sim')
  select 'em_aberto', cons, '', '', count(*)::numeric from a group by cons
  union all select 'em_aberto', cons, 'estagio', estagio, count(*) from a group by 2, 4
  union all select 'em_aberto', cons, 'urgencia', coalesce(urgencia, 'Sem data'), count(*) from a group by 2, 4
  union all select 'em_aberto_dias', cons, '', '', sum(dias) from a where dias is not null group by cons
  union all select 'fila_comprador', cons, 'fila', fila, count(*) from s where fila is not null group by 2, 4
  union all select 'sem_pedido', cons, '', '', count(*) from s where escopo = 'Sim' group by cons
  union all select 'sem_pedido_valor', cons, '', '', sum(est) from s where escopo = 'Sim' and est is not null group by cons
$$;

create or replace function "21 - admin".bi_foto_almoxarifado()
returns table (indicador text, consorcio text, dimensao text, chave text, valor numeric)
language sql stable set search_path to 'public' as $$
  with h as (select (now() at time zone 'America/Sao_Paulo')::date as hoje),
  ped as (   -- pedidos em aberto (mesma separação da tela: só ferramenta = Ferramenta)
    select s.solicitante_uuid as p, s.status::text as st, (s.criado_em at time zone 'America/Sao_Paulo')::date as d,
           case when count(i.id) > 0 and bool_and(coalesce(m.ferramenta, false)) then 'Ferramenta' else 'Material' end as tipo
      from "9 - suprimentos".sup_solicitacao s
      left join "9 - suprimentos".sup_solicitacao_item i on i.solicitacao_id = s.id
      left join "9 - suprimentos".sup_material m on m.id = i.material_id
     where s.status::text in ('solicitada', 'aprovada', 'segregada', 'em_falta') group by s.id
    union all
    select s.solicitante_uuid, s.status::text, (s.criado_em at time zone 'America/Sao_Paulo')::date, 'EPI'
      from "9 - suprimentos".sup_epi_solicitacao s where s.status::text in ('solicitada', 'aprovada', 'segregada', 'em_falta')
  ), pa as (
    select coalesce(f.consorcio, '') as cons, ped.st, ped.tipo, h.hoje - ped.d as idade from ped cross join h left join public.perfil f on f.id = ped.p
  ), fal as (
    select s.solicitante_uuid as p, case when m.ferramenta then 'Ferramenta' else 'Material' end as tipo
      from "9 - suprimentos".sup_solicitacao s join "9 - suprimentos".sup_solicitacao_item i on i.solicitacao_id = s.id
      join "9 - suprimentos".sup_material m on m.id = i.material_id
     where s.status::text in ('solicitada', 'aprovada', 'segregada', 'em_falta') and i.situacao::text in ('falta', 'parcial')
    union all
    select s.solicitante_uuid, 'EPI' from "9 - suprimentos".sup_epi_solicitacao s join "9 - suprimentos".sup_epi_solicitacao_item i on i.solicitacao_id = s.id
     where s.status::text in ('solicitada', 'aprovada', 'segregada', 'em_falta') and i.situacao::text in ('falta', 'parcial')
  ), bx as (   -- entregue sem baixa no SIENGE
    select s.solicitante_uuid as p, case when m.ferramenta then 'Ferramenta' else 'Material' end as tipo
      from "9 - suprimentos".sup_solicitacao s join "9 - suprimentos".sup_solicitacao_item i on i.solicitacao_id = s.id
      join "9 - suprimentos".sup_material m on m.id = i.material_id
     where coalesce(i.qt_entregue, 0) > 0 and s.entregue_em is not null and i.baixa_sienge = false
    union all
    select e.colaborador_uuid, 'EPI' from "9 - suprimentos".sup_epi_entrega e join "9 - suprimentos".sup_epi_entrega_item it on it.entrega_id = e.id
     where e.tipo::text <> 'devolucao' and it.baixa_sienge = false
  ), epi as (
    select coalesce(f.consorcio, '') as cons,
           case when not coalesce(f.ativo, true) then 'Com colaborador inativo' when it.vence_em is null then 'Sem vencimento'
                when it.vence_em::date < h.hoje then 'Vencido' when it.vence_em::date <= h.hoje + (select "21 - admin".param_num('almox.epi_avencer_dias'))::int then 'A vencer'
                else 'Em dia' end as sit
      from "9 - suprimentos".sup_epi_entrega_item it join "9 - suprimentos".sup_epi_entrega e on e.id = it.entrega_id
      cross join h left join public.perfil f on f.id = e.colaborador_uuid
     where it.substituido_em is null and it.devolvido_em is null
  ), sal as (
    select s.colaborador_uuid as p, case when m.ferramenta then 'Ferramenta' else 'Material' end as tipo
      from "9 - suprimentos".sup_saldo s join "9 - suprimentos".sup_material m on m.id = s.material_id where s.saldo > 0
    union all
    select t.colaborador_uuid, 'Equipamento' from "9 - suprimentos".sup_termo t where t.status::text in ('pendente', 'ativo')
  )
  select 'pedidos_em_aberto', cons, '', '', count(*)::numeric from pa group by cons
  union all select 'pedidos_em_aberto', cons, 'situacao', st, count(*) from pa group by 2, 4
  union all select 'pedidos_em_aberto', cons, 'tipo', tipo, count(*) from pa group by 2, 4
  union all select 'pedidos_em_aberto', cons, 'idade',
         case when idade <= 7 then '0–7 dias' when idade <= 15 then '8–15 dias' when idade <= 30 then '16–30 dias' else 'mais de 30 dias' end, count(*) from pa group by 2, 4
  union all select 'itens_em_falta', coalesce(f.consorcio, ''), 'tipo', x.tipo, count(*) from fal x left join public.perfil f on f.id = x.p group by 2, 4
  union all select 'baixa_pendente', coalesce(f.consorcio, ''), 'tipo', x.tipo, count(*) from bx x left join public.perfil f on f.id = x.p group by 2, 4
  union all select 'epi_em_posse', cons, 'situacao', sit, count(*) from epi group by 2, 4
  union all select 'itens_em_posse', coalesce(f.consorcio, ''), 'tipo', x.tipo, count(*) from sal x left join public.perfil f on f.id = x.p group by 2, 4
  union all select 'equipamentos', coalesce(q.consorcio, ''), 'situacao', q.status::text, count(*) from "9 - suprimentos".sup_equipamento q group by 2, 4
$$;

create or replace function "21 - admin".bi_foto_qsms()
returns table (indicador text, consorcio text, dimensao text, chave text, valor numeric)
language sql stable set search_path to 'public' as $$   -- "A vencer (30 dias)" vira "A vencer": o prazo é parâmetro e pode mudar
  select 'aso', coalesce("Consórcio", ''), 'situacao', regexp_replace("Situação ASO", '\s*\(.*\)$', ''), count(*)::numeric from "16 - qsms".bi_sst_saude group by 2, 4
  union all select 'audiometria', coalesce("Consórcio", ''), 'situacao', regexp_replace("Situação Audiometria", '\s*\(.*\)$', ''), count(*) from "16 - qsms".bi_sst_saude group by 2, 4
  union all select 'treinamentos', coalesce("Consórcio", ''), 'situacao', regexp_replace("Situação", '\s*\(.*\)$', ''), count(*) from "16 - qsms".bi_sst_treinamentos group by 2, 4
$$;

create or replace function "21 - admin".bi_foto_frotas()
returns table (indicador text, consorcio text, dimensao text, chave text, valor numeric)
language sql stable set search_path to 'public' as $$
  select 'veiculos', coalesce(v.consorcio, ''), 'situacao', coalesce(v.status::text, 'sem status'), count(*)::numeric from "10 - Frotas".frota_veiculo v group by 2, 4
$$;

-- ===== tira a foto do mês corrente =====
create or replace function "21 - admin".bi_foto_tirar() returns void
language plpgsql security definer set search_path to 'public' as $$
declare v_mes date := date_trunc('month', now() at time zone 'America/Sao_Paulo')::date; b text; v_base timestamptz; n int;
begin
  foreach b in array array['financeiro', 'suprimentos', 'almoxarifado', 'qsms', 'frotas'] loop
    begin
      v_base := null;
      if b = 'financeiro' then
        select max(concluido_em) into v_base from "20 - financeiro".fin_carga where tipo = 'parcelas' and ativa;
      elsif b = 'suprimentos' then
        select max(concluido_em) into v_base from "9 - suprimentos".sup_carga where tipo = 'painel' and ativa;
      end if;
      -- BI que depende de relatório e ainda não tem nenhum: fica sem foto ("sem base"), e não com zero
      continue when b in ('financeiro', 'suprimentos') and v_base is null;
      delete from "21 - admin".bi_foto where mes = v_mes and bi = b;
      execute format('insert into "21 - admin".bi_foto (mes, bi, indicador, consorcio, dimensao, chave, valor)
                      select $1, $2, f.indicador, f.consorcio, f.dimensao, f.chave, f.valor from "21 - admin".%I() f where f.valor is not null', 'bi_foto_' || b)
        using v_mes, b;
      get diagnostics n = row_count;
      insert into "21 - admin".bi_foto_exec as e (mes, bi, tirada_em, base_em, linhas) values (v_mes, b, now(), v_base, n)
      on conflict (mes, bi) do update set tirada_em = excluded.tirada_em, base_em = excluded.base_em, linhas = excluded.linhas, erro = null, erro_em = null;
    exception when others then   -- desfaz só este BI: a última foto boa do mês continua valendo
      insert into "21 - admin".bi_foto_exec as e (mes, bi, erro, erro_em) values (v_mes, b, sqlerrm, now())
      on conflict (mes, bi) do update set erro = excluded.erro, erro_em = excluded.erro_em;
    end;
  end loop;
end $$;

revoke all on function "21 - admin".bi_foto_financeiro(), "21 - admin".bi_foto_suprimentos(), "21 - admin".bi_foto_almoxarifado(),
  "21 - admin".bi_foto_qsms(), "21 - admin".bi_foto_frotas(), "21 - admin".bi_foto_tirar() from public, anon, authenticated;

select cron.schedule('bi_foto_mensal', '50 2 * * *', $c$select "21 - admin".bi_foto_tirar()$c$);   -- 02:50 UTC = 23:50 em Brasília
select "21 - admin".bi_foto_tirar();   -- primeira foto já ao aplicar

commit;

-- Desfazer: select cron.unschedule('bi_foto_mensal'); drop function "21 - admin".bi_foto_tirar(), "21 - admin".bi_foto_financeiro(),
--   "21 - admin".bi_foto_suprimentos(), "21 - admin".bi_foto_almoxarifado(), "21 - admin".bi_foto_qsms(), "21 - admin".bi_foto_frotas();
--   drop table "21 - admin".bi_foto, "21 - admin".bi_foto_exec;
