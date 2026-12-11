-- QSMS: uma só grafia de Área nas views bi_sst_* (2026-12-11)
-- Causa: inspeções gravam a área como na lista do app ("Recadastramento comercial") e treinamentos/ASO
-- usam a área do cadastro (public.perfil, em MAIÚSCULAS). bi_sst_area faz DISTINCT sensível a maiúsculas,
-- o Power BI não é, e o refresh do QSMS.pbip falha por chave duplicada no lado "um" da relação.
-- Correção só nas views: Área sai em MAIÚSCULAS e sem espaços nas pontas (como no cadastro).
-- Envelopa a definição que está no banco (não reescreve a regra); mesmas colunas, tipos e permissões.
-- Dados das tabelas não mudam. Pode rodar de novo. Se migracao_sst_indicadores.sql for reaplicada, rodar esta depois.
begin;
do $$
declare v text; r regclass; d text; cols text;
begin
  foreach v in array array['bi_sst_acidentes','bi_sst_acidentes_vinculo','bi_sst_inspecoes',
                           'bi_sst_saude','bi_sst_dds','bi_sst_treinamentos'] loop
    r := format('"16 - qsms".%I', v)::regclass;
    d := rtrim(pg_get_viewdef(r), E'; \n');
    continue when d ilike '%area_grafia%';   -- já aplicada
    select string_agg(case when a.attname = 'Área'
             then 'nullif(upper(btrim(area_grafia."Área")), '''') as "Área"'
             else format('area_grafia.%I', a.attname) end, ', ' order by a.attnum)
      into cols from pg_attribute a where a.attrelid = r and a.attnum > 0 and not a.attisdropped;
    execute format('create or replace view %s as select %s from (%s) area_grafia', r, cols, d);
  end loop;
end $$;
commit;

-- conferência (esperado: duplicadas = 0)
select count(*) - count(distinct lower("Área")) as duplicadas, count(*) as areas from "16 - qsms".bi_sst_area;
