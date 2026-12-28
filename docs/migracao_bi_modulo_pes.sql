-- Módulo BI (public/bi.html), etapa 4 (2026-12-28): Gestão de Pessoas por subtela, com a Análise do ponto dentro.
-- Entra no catálogo com 7 subtelas. Seed: Horas e CLT e Inconsistências do ponto → quem já tem a Análise do ponto no RH; as outras 5 → quem já
-- abre o BI de Pessoas hoje (regra atual + acesso ao módulo BI).
-- Não muda as telas atuais nem as funções delas: as quatro novas nascem da definição que está no banco, sem a checagem antiga.
-- PARA, sem alterar nada, se alguma dessas funções não estiver como o esperado. Pode rodar mais de uma vez (não refaz o seed).
-- Depende de: migracao_bi_modulo.sql, migracao_pessoas_do_cadastro.sql, migracao_pes_ponto_bi.sql, migracao_rh_analise_clt.sql,
--             migracao_rh_pipeline_inconsistencias.sql.
begin;

with novas as (
  insert into "21 - admin".bi_tela (chave, bi, nome, ordem, so_admin) values
    ('pes.vg', 'pes', 'Visão Geral', 1, false), ('pes.pes', 'pes', 'Pessoas', 2, false), ('pes.rot', 'pes', 'Rotatividade', 3, false),
    ('pes.ponto', 'pes', 'Ponto', 4, false), ('pes.hclt', 'pes', 'Horas e CLT', 5, false), ('pes.inc', 'pes', 'Inconsistências do ponto', 6, false),
    ('pes.qual', 'pes', 'Qualidade dos Dados', 7, false)
  on conflict (chave) do nothing returning chave
)
insert into "21 - admin".bi_acesso (tela, perfil_id)
select n.chave, p.id from novas n cross join public.perfil p
 where coalesce(p.ativo, true) and p.funcao <> 'admin'
   and case when n.chave in ('pes.hclt', 'pes.inc') then coalesce(public.rh_tela(p.id, 'analise'), false)
            else coalesce(p.dev_acesso, false) and coalesce("18 - rh".pes_bi_pode(p.id), false) end
on conflict do nothing;

-- mesmas consultas das telas atuais, com a checagem de acesso fora
do $mig$
declare d text; f record; n int; cab text;
begin
  for f in select * from (values
      ('app_pes_bi',        '',                             'pes_bi_dados',       'if not "18 - rh".pes_bi_pode(auth.uid()) then raise exception ''sem permissão''; end if;'),
      ('app_pes_horas',     '',                             'pes_horas_dados',    'if not coalesce("18 - rh".pes_bi_pode(auth.uid()), false) then raise exception ''sem permissão''; end if;'),
      ('app_rh_ponto_dias', 'date,date,text',               'rh_ponto_dias_dados','if not public.rh_tela(v_uid, ''analise'') then raise exception ''sem permissão''; end if;'),
      ('app_rh_analise',    'date,date,text,text,bigint',   'rh_analise_dados',   'if not public.rh_tela(v_uid, ''analise'') then raise exception ''sem permissão''; end if;')) v(de, args, para, trava) loop
    d := pg_get_functiondef(format('public.%I(%s)', f.de, f.args)::regprocedure);
    cab := 'FUNCTION public.' || f.de || '(';
    n := (length(d) - length(replace(d, f.trava, ''))) / length(f.trava);
    if n <> 1 or position(cab in d) = 0 then raise exception '% diferente do esperado — nada foi alterado', f.de; end if;
    execute replace(replace(d, f.trava, ''), cab, 'FUNCTION "18 - rh".' || f.para || '(');
    execute format('revoke all on function "18 - rh".%I(%s) from public, anon, authenticated', f.para, f.args);
  end loop;
end
$mig$;

-- p_pecas: base (headcount sem nomes, só Visão Geral) · nome (com nomes) · horas (ponto por mês) · lim (primeiro e último dia de ponto) ·
-- dias (ponto dia a dia, só Horas e CLT) · trat (andamento das inconsistências, só Inconsistências do ponto)
create or replace function public.app_bi_pes(p_tela text, p_pecas text[], p_ini date default null, p_fim date default null,
  p_cons text default null, p_area text default null, p_func bigint default null) returns jsonb
language plpgsql stable security definer set search_path to 'public' as $$
declare perm text[]; d jsonb; r jsonb := '{}'::jsonb;
begin
  if not coalesce("21 - admin".bi_pode(auth.uid(), p_tela), false) or p_tela not like 'pes.%' then raise exception 'sem permissão para esta tela'; end if;
  perm := case p_tela when 'pes.vg' then array['base'] when 'pes.ponto' then array['horas'] when 'pes.hclt' then array['lim','dias']
                      when 'pes.inc' then array['lim','trat'] else array['nome'] end;
  if 'base' = any(perm) and 'base' = any(p_pecas) then
    d := "18 - rh".pes_bi_dados();
    r := r || jsonb_build_object('base', jsonb_set(d, '{contratados}', coalesce((select jsonb_agg(x - 'n') from jsonb_array_elements(d -> 'contratados') x), '[]'::jsonb)));
  end if;
  if 'nome' = any(perm) and 'nome' = any(p_pecas) then r := r || jsonb_build_object('base', "18 - rh".pes_bi_dados()); end if;
  if 'horas' = any(perm) and 'horas' = any(p_pecas) then r := r || jsonb_build_object('horas', "18 - rh".pes_horas_dados()); end if;
  if 'lim' = any(perm) and 'lim' = any(p_pecas) then
    r := r || jsonb_build_object('lim', (select jsonb_build_object('de', min(data), 'ate', max(data)) from "18 - rh".ponto_dia)
           || jsonb_build_object('carga', (select max(processado_em) from "18 - rh".arquivo where status = 'ok')));
  end if;
  if 'dias' = any(perm) and 'dias' = any(p_pecas) then r := r || jsonb_build_object('dias', "18 - rh".rh_ponto_dias_dados(p_ini, p_fim, p_cons)); end if;
  if 'trat' = any(perm) and 'trat' = any(p_pecas) then r := r || jsonb_build_object('trat', "18 - rh".rh_analise_dados(p_ini, p_fim, p_cons, p_area, p_func)); end if;
  return r;
end $$;
revoke all on function public.app_bi_pes(text, text[], date, date, text, text, bigint) from public, anon;
grant execute on function public.app_bi_pes(text, text[], date, date, text, text, bigint) to authenticated;

commit;
