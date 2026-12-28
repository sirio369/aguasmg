-- BI de Pessoas: os contratados passam a vir do cadastro de colaboradores (public.perfil), sem planilha.
-- Só troca a leitura de app_pes_bi(); nenhuma tabela é alterada. Pode rodar de novo.
-- Cargo do orçamento: 1) De-para (ÁREA + cargo do cadastro, sem acento/caixa); 2) De-para só pelo cargo, se ele leva a um único cargo do orçamento;
-- 3) o próprio cargo do cadastro. Depois vale a mesma regra de antes (pes_cargo_final).
-- Status: DESLIGADO se a pessoa está inativa ou tem demissão; senão ATIVO. Terceiros ficam fora (como na Base_Contratados).
create or replace function public.app_pes_bi()
returns jsonb language plpgsql stable security definer set search_path to 'public' as $$
begin
  if not "18 - rh".pes_bi_pode(auth.uid()) then raise exception 'sem permissão'; end if;
  return jsonb_build_object(
    'hoje', "18 - rh".pes_bi_hoje(),
    'contratados', coalesce((
      select jsonb_agg(jsonb_build_object('n', p.nome, 'ca', p.codigo_area, 'a', p.area, 'f', sc.nome, 'g', p.genero,
          's', case when not coalesce(p.ativo, true) or p.demissao is not null then 'DESLIGADO' else 'ATIVO' end,
          'p', p.projeto, 'mo', p.modalidade, 'ad', p.admissao, 'de', p.demissao, 'e', upper(p.frente_empresa),
          'cg', "18 - rh".pes_cargo_final(p.codigo_area, coalesce(d.cargo_orc, d2.cargo_orc, translate(upper(sc.nome), 'ÁÀÂÃÉÊÍÓÔÕÚ', 'AAAAEEIOOOU')))))
      from public.perfil p
      left join "9 - suprimentos".sup_cargo sc on sc.id = p.cargo_id
      left join lateral (select dp.cargo_orc from "18 - rh".pes_bi_depara dp join "18 - rh".pes_bi_carga kd on kd.id = dp.carga_id and kd.ativa
                          where dp.area = p.area and translate(upper(dp.funcao_folha), 'ÁÀÂÃÉÊÍÓÔÕÚÇ', 'AAAAEEIOOOUC') = translate(upper(sc.nome), 'ÁÀÂÃÉÊÍÓÔÕÚÇ', 'AAAAEEIOOOUC')
                          order by dp.cargo_orc limit 1) d on true
      left join lateral (select min(dp.cargo_orc) as cargo_orc from "18 - rh".pes_bi_depara dp join "18 - rh".pes_bi_carga kd on kd.id = dp.carga_id and kd.ativa
                          where translate(upper(dp.funcao_folha), 'ÁÀÂÃÉÊÍÓÔÕÚÇ', 'AAAAEEIOOOUC') = translate(upper(sc.nome), 'ÁÀÂÃÉÊÍÓÔÕÚÇ', 'AAAAEEIOOOUC')
                          having count(distinct dp.cargo_orc) = 1) d2 on true
      where p.nome is not null and p.modalidade is distinct from 'TERCEIRO'), '[]'::jsonb),
    -- orçamento já por empresa: Contagem → Águas Integradas, Betim → Eficiência Hídrica, Ambos = posição comum ('COMUM', k=1)
    'orc', coalesce((
      select jsonb_agg(jsonb_build_object('c', t.cod_area, 'a', t.area, 'f', t.funcao, 'e', t.emp, 'k', (t.emp = 'COMUM')::int, 'm', t.mes, 'h', t.h))
      from (select o.cod_area, o.area, o.funcao, o.mes, sum(o.headcount) as h,
                   case when pj = 'Contagem' then 'ÁGUAS INTEGRADAS' when pj = 'Betim' then 'EFICIÊNCIA HÍDRICA' else 'COMUM' end as emp
            from "18 - rh".pes_bi_orcamento o join "18 - rh".pes_bi_carga k on k.id = o.carga_id and k.ativa and k.tipo = 'orcamento',
                 lateral (select case when o.funcao = 'ANALISTA DE RECURSOS HUMANOS' and o.projeto = 'Ambos' then 'Contagem' else o.projeto end as pj) q
            where o.area is not null and o.funcao is distinct from 'MENOR APRENDIZ' and o.headcount is not null
            group by o.cod_area, o.area, o.funcao, o.mes, pj) t), '[]'::jsonb),
    'cargas', coalesce((select jsonb_agg(jsonb_build_object('tipo', k.tipo, 'nome', k.nome_original, 'linhas', k.linhas, 'em', k.concluido_em) order by k.tipo)
        from "18 - rh".pes_bi_carga k where k.ativa and k.tipo <> 'contratados'), '[]'::jsonb)
      || jsonb_build_array(jsonb_build_object('tipo', 'contratados', 'nome', 'Cadastro de colaboradores (AcquaHub)',
           'linhas', (select count(*) from public.perfil p where p.nome is not null and p.modalidade is distinct from 'TERCEIRO'), 'em', now())));
end $$;
revoke all on function public.app_pes_bi() from public, anon;
grant execute on function public.app_pes_bi() to authenticated;
