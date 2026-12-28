-- Módulo BI (public/bi.html), etapa 6 (2026-12-28): Gestão QSMS.
-- Entra no catálogo com 10 subtelas. Seed: as 5 que a gestão QSMS já vê (inspeções, APR, DDS, CIPA, checklists) → quem tem o acesso QSMS;
-- as 5 que hoje só o admin vê continuam só do admin.
-- Não muda a tela atual nem as funções dela: as duas novas nascem da definição que está no banco, sem a checagem antiga.
-- PARA, sem alterar nada, se alguma dessas funções não estiver como o esperado. Pode rodar mais de uma vez (não refaz o seed).
-- Depende de: migracao_bi_modulo.sql, migracao_sst_bi.sql, migracao_sst_checklist_pop022.sql.
begin;

with novas as (
  insert into "21 - admin".bi_tela (chave, bi, nome, ordem, so_admin) values
    ('qsms.insp', 'qsms', 'Inspeções', 1, false), ('qsms.apr', 'qsms', 'APR', 2, false), ('qsms.dds', 'qsms', 'DDS', 3, false),
    ('qsms.cipa', 'qsms', 'CIPA', 4, false), ('qsms.ck', 'qsms', 'Reaterro e pavimento', 5, false),
    ('qsms.geral', 'qsms', 'Visão Geral', 6, true), ('qsms.acid', 'qsms', 'Acidentes', 7, true), ('qsms.vinc', 'qsms', 'Próprios × terceiros', 8, true),
    ('qsms.saude', 'qsms', 'Saúde ocupacional', 9, true), ('qsms.trein', 'qsms', 'Treinamentos', 10, true)
  on conflict (chave) do nothing returning chave, so_admin
)
insert into "21 - admin".bi_acesso (tela, perfil_id)
select n.chave, p.id from novas n cross join public.perfil p
 where not n.so_admin and coalesce(p.ativo, true) and p.funcao <> 'admin' and coalesce("16 - qsms".qsms_pode(p.id), false)
on conflict do nothing;

-- mesmas consultas da tela atual, com a checagem de acesso fora
do $mig$
declare d text; f record; n int; cab text;
begin
  for f in select * from (values
      ('app_sst_bi',      'sst_bi_dados', 'perform "16 - qsms".sst_gestao_check();'),
      ('app_qsms_listar', 'apr_bi_dados', 'if not "16 - qsms".qsms_pode(v_uid) then raise exception ''sem permissão''; end if;')) v(de, para, trava) loop
    d := pg_get_functiondef(format('public.%I(date,date,text)', f.de)::regprocedure);
    cab := 'FUNCTION public.' || f.de || '(';
    n := (length(d) - length(replace(d, f.trava, ''))) / length(f.trava);
    if n <> 1 or position(cab in d) = 0 then raise exception '% diferente do esperado — nada foi alterado', f.de; end if;
    execute replace(replace(d, f.trava, ''), cab, 'FUNCTION "16 - qsms".' || f.para || '(');
    execute format('revoke all on function "16 - qsms".%I(date, date, text) from public, anon, authenticated', f.para);
  end loop;
end
$mig$;

-- cada subtela recebe só as listas que mostra; a Visão Geral não mostra nomes e por isso não os recebe
create or replace function public.app_bi_qsms(p_tela text) returns jsonb
language plpgsql stable security definer set search_path to 'public' as $$
declare chaves text[]; d jsonb; r jsonb; k text;
begin
  if not coalesce("21 - admin".bi_pode(auth.uid(), p_tela), false) or p_tela not like 'qsms.%' then raise exception 'sem permissão para esta tela'; end if;
  if p_tela = 'qsms.apr' then
    d := "16 - qsms".apr_bi_dados(date '2000-01-01', date '2100-12-31', null);
    return jsonb_build_object('hoje', (now() at time zone 'America/Sao_Paulo')::date,
      'apr', jsonb_build_object('atividades', coalesce((select jsonb_agg(x - 'usuario_uuid' - 'lat' - 'lon' - 'verif_obs' - 'verif_por_nome' - 'descricao')
        from jsonb_array_elements(d -> 'atividades') x), '[]'::jsonb)));
  end if;
  chaves := case p_tela when 'qsms.insp' then array['inspecoes'] when 'qsms.dds' then array['dds'] when 'qsms.cipa' then array['cipa_membros','cipa_reunioes']
                        when 'qsms.ck' then array['checklists','checklist_itens'] when 'qsms.acid' then array['acidentes'] when 'qsms.vinc' then array['vinculo']
                        when 'qsms.saude' then array['saude'] when 'qsms.trein' then array['treinamentos']
                        when 'qsms.geral' then array['acidentes','inspecoes','dds','saude','treinamentos'] end;
  if chaves is null then return '{}'::jsonb; end if;
  d := "16 - qsms".sst_bi_dados(null, null, null);
  r := jsonb_build_object('hoje', d -> 'hoje', 'vazias', d -> 'vazias');
  foreach k in array chaves loop
    r := r || jsonb_build_object(k, case when p_tela = 'qsms.geral'
      then coalesce((select jsonb_agg(x - 'Colaborador' - 'Matrícula' - 'Responsável' - 'Instrutor' - 'Descrição' - 'Observações') from jsonb_array_elements(d -> k) x), '[]'::jsonb)
      else coalesce(d -> k, '[]'::jsonb) end);
  end loop;
  return r;
end $$;
revoke all on function public.app_bi_qsms(text) from public, anon;
grant execute on function public.app_bi_qsms(text) to authenticated;

commit;
