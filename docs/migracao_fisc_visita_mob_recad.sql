-- Consolidador: "NÃO EXEC. C/ VISITA" conta também em Mobilização social e Recadastramento (30/11/2026, pedido do usuário:
-- "faça igual a fiscalização; pode incluir e revalidar"). Só fisc_execucoes: sigos_conta (Vitrine/RDO) não muda.
--   * dia validado que estava em dia → continua validado (mesmo autor/data): linha, hash e snapshot refeitos, só nessas 2 atividades;
--     o snapshot também é refeito nos dias em que só o ACUMULADO da linha mudou;
--   * linha nova em dia validado em dia → nasce validada com autor/data do dia;
--   * dia que já estava "mudou" e dia aberto: não mexe (seguem para validação no app).
-- APLICADO em produção em 30/11/2026 (migração fisc_visita_mob_recad). Não rodar de novo: o intervalo de datas é fixo.
-- Backups: "12 - retaguarda"._bkp_funcdef_20261130, _bkp_fisc_dia_visita_20261130, _bkp_fisc_linha_val_visita_20261130.
create table if not exists "12 - retaguarda"._bkp_fisc_dia_visita_20261130 as select * from "12 - retaguarda".fisc_dia;
create table if not exists "12 - retaguarda"._bkp_fisc_linha_val_visita_20261130 as select * from "12 - retaguarda".fisc_linha_val;
revoke all on "12 - retaguarda"._bkp_fisc_dia_visita_20261130, "12 - retaguarda"._bkp_fisc_linha_val_visita_20261130 from public, anon, authenticated;

do $mig$
declare
  d text; a text; b text; z text;
  fams constant text[] := array['atv:Mobilização social', 'atv:Recadastramento'];
begin
  lock table "12 - retaguarda".fisc_dia, "12 - retaguarda".fisc_linha_val in share row exclusive mode;
  create temp table _l0 (dia date, za text, chave text, hash text) on commit drop;
  create temp table _pj (dia date, za text, chave text, hash text) on commit drop;
  create temp table _l1 (dia date, za text, chave text, hash text, x jsonb) on commit drop;

  -- ANTES: linhas e obras de todos os dias (mesma fórmula do app_fisc_mes)
  foreach z in array array['ZA1004', 'ZA0200'] loop
    insert into _l0 select l.dia, l.za, l.chave, l.hash from public.fisc_linhas(date '2026-09-01', date '2026-11-30', z) l;
    insert into _pj select p.dia, z, p.chave, p.hash from public.fisc_projetos(date '2026-09-01', date '2026-11-30', z) p;
  end loop;
  create temp table _ok on commit drop as
    select f.dia, f.za, f.validado_por, f.validado_nome, f.validado_em from "12 - retaguarda".fisc_dia f
     where f.hash = md5(coalesce((select string_agg(t.chave || ':' || t.hash, '§' order by t.chave)
                                    from (select * from _l0 union all select * from _pj) t where t.dia = f.dia and t.za = f.za), ''));

  -- regra
  d := pg_get_functiondef('public.fisc_execucoes(date,date)'::regprocedure);
  a := $x$  sgc as (select * from sg where public.sigos_conta(case when sg.fam = 'Correção de vazamento' then 'x' else sg.fam end, sg.sit, sg.st)),$x$;
  b := $x$  -- não executada com visita conta também em Mobilização social e Recadastramento (30/11/2026; só no Consolidador)
  sgc as (select * from sg where public.sigos_conta(case when sg.fam = 'Correção de vazamento' then 'x' else sg.fam end, sg.sit, sg.st)
             or (sg.fam in ('Mobilização social', 'Recadastramento') and upper(btrim(coalesce(sg.st, ''))) = 'NÃO EXEC. C/ VISITA')),$x$;
  if (length(d) - length(replace(d, a, ''))) / length(a) <> 1 then raise exception 'trecho não achado'; end if;
  insert into "12 - retaguarda"._bkp_funcdef_20261130(nome, def) values ('fisc_execucoes (antes visita mob/recad)', d);
  execute replace(d, a, b);

  -- DEPOIS
  foreach z in array array['ZA1004', 'ZA0200'] loop
    insert into _l1 select l.dia, l.za, l.chave, l.hash, jsonb_build_object('chave', l.chave, 'atividade', l.atividade, 'ordem', l.ordem,
                            'medidas', l.medidas, 'execs', l.execs, 'n', l.n)
      from public.fisc_linhas(date '2026-09-01', date '2026-11-30', z) l;
  end loop;
  if exists (select 1 from _l0 full join _l1 using (dia, za, chave) where _l0.hash is distinct from _l1.hash and chave <> all(fams))
    then raise exception 'mudou linha de outra atividade'; end if;

  -- linhas dos dias em dia: validação existente mantém autor/data/obs; linha nova herda os do dia
  insert into "12 - retaguarda".fisc_linha_val(dia, za, chave, status, hash, por, por_nome, em, antes)
  select k.dia, k.za, l.chave, 'validada', l.hash, k.validado_por, k.validado_nome, k.validado_em, public.fisc_val_resumo(l.x)
    from _ok k join _l1 l on l.dia = k.dia and l.za = k.za and l.chave = any(fams)
  on conflict (dia, za, chave) do update set hash = excluded.hash, antes = excluded.antes
    where fisc_linha_val.hash is distinct from excluded.hash;

  -- hash do dia e, no snapshot, só as duas atividades
  update "12 - retaguarda".fisc_dia f set
    hash = md5(coalesce((select string_agg(t.chave || ':' || t.hash, '§' order by t.chave)
                           from (select dia, za, chave, hash from _l1 union all select * from _pj) t where t.dia = f.dia and t.za = f.za), '')),
    snapshot = jsonb_set(f.snapshot, '{linhas}', (
      select jsonb_agg(y.x order by (y.x->>'ordem')::int, y.x->>'atividade') from (
        select e x from jsonb_array_elements(f.snapshot->'linhas') e where e->>'chave' <> all(fams)
        union all
        select l.x from _l1 l join "12 - retaguarda".fisc_linha_val v on v.dia = l.dia and v.za = l.za and v.chave = l.chave and v.status = 'validada'
         where l.dia = f.dia and l.za = f.za and l.chave = any(fams)) y))
    from _ok k
   where k.dia = f.dia and k.za = f.za and exists (select 1 from _l1 l where l.dia = f.dia and l.za = f.za and l.chave = any(fams));
end $mig$;
