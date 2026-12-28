-- Módulo BI (public/bi.html), etapa 3 (2026-12-28): Gestão da Produção por subtela.
-- Entra no catálogo com 11 subtelas (4 só de admin). Seed: quem já abre a Gestão da Produção hoje (regra atual + acesso ao módulo BI).
-- Não muda a tela atual nem as funções dela: as duas novas nascem da definição que está no banco, sem a checagem antiga.
-- PARA, sem alterar nada, se alguma dessas funções não estiver como o esperado. Pode rodar mais de uma vez (não refaz o seed).
-- Depende de: migracao_bi_modulo.sql, migracao_prod_bi.sql, migracao_prod_perf.sql.
begin;

with novas as (
  insert into "21 - admin".bi_tela (chave, bi, nome, ordem, so_admin) values
    ('prod.pmeta', 'prod', 'Produção × Meta', 1, false), ('prod.pm', 'prod', 'Detalhe por Atividade', 2, false), ('prod.or', 'prod', 'Orçado × Realizado', 3, false),
    ('prod.fat', 'prod', 'Faturamento', 4, false), ('prod.fd', 'prod', 'Faturamento Diário', 5, false), ('prod.rd', 'prod', 'Realizado Diário', 6, false),
    ('prod.os', 'prod', 'Base de O.S.', 7, false), ('prod.vg', 'prod', 'Visão Geral', 8, true), ('prod.ps', 'prod', 'Plano Semanal e Mensal', 9, true),
    ('prod.perf', 'prod', 'Performance (IRVP)', 10, true), ('prod.conf', 'prod', 'Conferências e premissas', 11, true)
  on conflict (chave) do nothing returning chave, so_admin
)
insert into "21 - admin".bi_acesso (tela, perfil_id)
select n.chave, p.id from novas n cross join public.perfil p
 where not n.so_admin and coalesce(p.ativo, true) and p.funcao <> 'admin' and coalesce(p.dev_acesso, false) and "17 - sigos".prod_bi_pode(p.id)
on conflict do nothing;

-- mesmas consultas da tela atual, com a checagem de acesso fora
do $mig$
declare d text; f record; n int;
begin
  for f in select * from (values
      ('app_prod_bi', 'prod_bi_dados', 'if not "17 - sigos".prod_bi_pode(auth.uid()) then raise exception ''sem permissão''; end if;'),
      ('app_prod_perf', 'prod_perf_dados', 'if not exists (select 1 from public.perfil where id = auth.uid() and ativo and funcao = ''admin'') then raise exception ''sem permissão''; end if;')) v(de, para, trava) loop
    d := pg_get_functiondef(('public.' || f.de || '()')::regprocedure);
    n := (length(d) - length(replace(d, f.trava, ''))) / length(f.trava);
    if n <> 1 or position('FUNCTION public.' || f.de || '()' in d) = 0 then raise exception '% diferente do esperado — nada foi alterado', f.de; end if;
    execute replace(replace(d, f.trava, ''), 'FUNCTION public.' || f.de || '()', 'FUNCTION "17 - sigos".' || f.para || '()');
    execute 'revoke all on function "17 - sigos".' || f.para || '() from public, anon, authenticated';
  end loop;
end
$mig$;

-- p_pecas = o que o aparelho ainda não tem: base (modelo; O.S. sem matrícula, endereço e ocorrência), real (O.S. completas, só nas telas
-- que listam O.S.) e perf (macro e micromedição). Com 'real' no pedido, a base vai sem as O.S., para não repetir.
create or replace function public.app_bi_prod(p_tela text, p_pecas text[]) returns jsonb
language plpgsql stable security definer set search_path to 'public' as $$
declare perm text[]; d jsonb; r jsonb := '{}'::jsonb; com_real boolean;
begin
  if not coalesce("21 - admin".bi_pode(auth.uid(), p_tela), false) or p_tela not like 'prod.%' then raise exception 'sem permissão para esta tela'; end if;
  perm := case when p_tela in ('prod.pm','prod.os') then array['base','real'] when p_tela in ('prod.vg','prod.perf') then array['base','perf'] else array['base'] end;
  com_real := 'real' = any(perm) and 'real' = any(p_pecas);
  if com_real or 'base' = any(p_pecas) then
    d := "17 - sigos".prod_bi_dados();
    if com_real then r := jsonb_build_object('real', d -> 'real'); end if;
    if 'base' = any(p_pecas) then
      r := r || jsonb_build_object('base', (d - 'real') || case when com_real then '{}'::jsonb else jsonb_build_object('real', coalesce((
        select jsonb_agg(jsonb_set(jsonb_set(jsonb_set(x.v, '{11}', 'null'), '{12}', 'null'), '{13}', 'null') order by x.i)
          from jsonb_array_elements(d -> 'real') with ordinality x(v, i)), '[]'::jsonb)) end);
    end if;
  end if;
  if 'perf' = any(perm) and 'perf' = any(p_pecas) then r := r || jsonb_build_object('perf', "17 - sigos".prod_perf_dados()); end if;
  return r;
end $$;
revoke all on function public.app_bi_prod(text, text[]) from public, anon;
grant execute on function public.app_bi_prod(text, text[]) to authenticated;

commit;
