-- De-para de cargo: linhas para os cargos do CADASTRO (tabela de cargos de Suprimentos) chegarem ao mesmo cargo do orçamento
-- que o BI de Pessoas mostra hoje (conferido pessoa a pessoa em 18/12/2026). Só acrescenta ao De-para ativo; pode rodar de novo.
-- Aplicar DEPOIS de docs/migracao_pessoas_do_cadastro.sql. Depois disso o De-para continua editável em BI › Cadastros.
do $$
declare v_id bigint; v_n int;
begin
  select id into v_id from "18 - rh".pes_bi_carga where tipo = 'depara' and ativa;
  if v_id is null then raise exception 'não há De-para de cargo ativo'; end if;
  insert into "18 - rh".pes_bi_depara (carga_id, area, funcao_folha, cargo_orc, observacao)
  select v_id, x.area, x.funcao, x.cargo, 'cadastro de colaboradores'
  from (values
    ('PRODUÇÃO',                'ASSISTENTE ADMINISTRATIVO',  'AJUDANTE GERAL'),
    ('ADMINISTRATIVO FINANCEIRO','COMPRADOR TÉCNICO',         'COMPRADOR TÉCNICO'),
    ('ADMINISTRATIVO FINANCEIRO','COORDENADOR ADMINISTRATIVO','COORDENADOR ADMINISTRATIVO FINANCEIRO'),
    ('ENGENHARIA',              'COORDENADOR DE PROJETO',     'ENGENHEIRO PLENO - COORDENADOR DE PROJETO'),
    ('DESPESAS QSMS',           'COORDENADOR DE QSMSS',       'ENGENHEIRO JUNIOR - COORDENADOR DE QSMSS'),
    ('PRODUÇÃO',                'COORDENADOR DE SERVIÇOS',    'COORDENADOR DE SERVIÇOS DE SANEAMENTO'),
    ('PRODUÇÃO',                'ENGENHEIRO DE PRODUÇÃO',     'ENGENHEIRO DE PRODUÇÃO JUNIOR'),
    ('HDD',                     'MOTORISTA',                  'MOTORISTA RETROESCAVADADEIRA'),
    ('PLANEJAMENTO',            'SUPERVISOR DE PRODUÇÃO',     'SUPERVISOR DE PRODUÇÃO SÊNIOR'),
    ('PRODUÇÃO',                'SUPERVISOR DE PRODUÇÃO',     'SUPERVISOR DE PRODUÇÃO SÊNIOR')
  ) x(area, funcao, cargo)
  where not exists (select 1 from "18 - rh".pes_bi_depara d where d.carga_id = v_id and d.area = x.area and d.funcao_folha = x.funcao);
  get diagnostics v_n = row_count;
  update "18 - rh".pes_bi_carga set linhas = (select count(*) from "18 - rh".pes_bi_depara where carga_id = v_id) where id = v_id;
  raise notice 'linhas acrescentadas: %', v_n;
end $$;
