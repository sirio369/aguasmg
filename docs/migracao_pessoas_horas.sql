-- BI Gestão de Pessoas › Horas (ponto) (2026-11-30). As horas vêm do ponto que já está no AcquaHub (schema "18 - rh").
-- Mesmas regras da Análise do ponto (app_rh_analise): ajuste VALIDADO pela RH vale sobre o Kairos; terceiro fica de fora;
-- dia parcial não entra no cálculo de faltas sobre a jornada prevista.
-- Devolve uma linha por pessoa × mês. Sem CPF, PIS, matrícula, marcações ou justificativa.
-- Acesso: o mesmo do BI Gestão de Pessoas ("18 - rh".pes_bi_pode). Pode rodar mais de uma vez.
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
           count(*) filter (where coalesce(he_min, 0) > 120) as d2,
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
revoke all on function public.app_pes_horas() from public, anon;
grant execute on function public.app_pes_horas() to authenticated;
