-- Consolidador · obra só "mudou depois de validado" quando o dado de campo muda (2026-12-17)
--
-- Problema: o hash da linha de obra (fisc_projetos) levava o "% da obra no dia". Esse % é recalculado a partir da árvore
-- ATUAL da intervenção menos os avanços lançados depois do dia (fisc_proj_pct). Toda mudança no modelo da árvore muda o %
-- de todos os dias passados, sem ninguém ter lançado nada: em 11/12 a estanqueidade passou a valer pelo Relatório
-- (sem avanço datado), antes disso etapas foram unificadas/retiradas (HDD, escoramento, ramais)… Resultado: 80 de 90 obras
-- validadas e quase todos os dias do calendário em "mudou depois de validado".
--
-- 2º problema: o hash do DIA incluía as obras sem avanço naquele dia (que nem precisam de validação). Elas entram e saem do
-- dia quando muda o início/conclusão da obra (fase 4, Finalizado…), e o dia inteiro ficava "mudou" por isso.
--
-- Correção:
--  1. o hash da obra passa a ser só o que foi lançado no dia — ids dos avanços, edições e conclusão. O % continua
--     aparecendo (calculado como hoje) e a fiscalização segue vendo o % gravado no snapshot do dia validado;
--  2. o hash do dia (fisc_dia_hash, ao validar, e app_fisc_mes, no calendário) ignora obra sem avanço no dia.
-- Lançamento novo, apagado ou editado naquele dia, ou conclusão, continuam marcando "mudou".
--
-- Os hashes já gravados são refeitos na fórmula nova a partir do que foi validado (fisc_linha_val.antes e
-- fisc_dia.snapshot), então nada é revalidado: o dia volta a "validado" se o que foi lançado nele é o mesmo.
-- Dia cujo hash antigo não é reproduzível pelo snapshot (validações órfãs) fica como está.
-- Para sem alterar nada se fisc_projetos ou app_fisc_mes não tiverem o trecho esperado. Pode rodar de novo.
-- APLICADO em produção em 17/12/2026 (68 → 26 dias "mudou"; obra 17 de 02/11 voltou a validada).

create table if not exists "12 - retaguarda"._bkp_fisc_linha_val_20261217 as select * from "12 - retaguarda".fisc_linha_val;
create table if not exists "12 - retaguarda"._bkp_fisc_dia_hash_20261217 as select dia, za, hash from "12 - retaguarda".fisc_dia;

-- hash de obra a partir de uma lista de avanços (formato de fisc_val_resumo: id + ed, ou de fisc_dia_dados: id + editado.n)
create or replace function public.fisc_proj_hash(p_avancos jsonb, p_concluida boolean)
returns text language sql immutable set search_path to 'public' as $$
  select md5(coalesce((select string_agg(a->>'id', ',' order by (a->>'id')::bigint) from jsonb_array_elements(coalesce(p_avancos, '[]')) a), '')
             || '|' || coalesce(p_concluida, false)::text
             || coalesce('|e' || (select string_agg((a->>'id') || ':' || coalesce(a->>'ed', a->'editado'->>'n'), ',' order by (a->>'id')::bigint)
                                    from jsonb_array_elements(coalesce(p_avancos, '[]')) a
                                   where coalesce((a->>'ed')::int, (a->'editado'->>'n')::int, 0) > 0), ''));
$$;
revoke all on function public.fisc_proj_hash(jsonb, boolean) from public, anon, authenticated;

-- dias: só refaz os que o snapshot reproduz na fórmula antiga
create temp table _fisc_dia_novo on commit drop as
with d as (select f.dia, f.za, f.hash, f.snapshot s from "12 - retaguarda".fisc_dia f),
l as (
  select d.dia, d.za, v.chave, v.hash h_old, v.hash h_new
    from d join "12 - retaguarda".fisc_linha_val v on v.dia = d.dia and v.za = d.za and v.chave like 'atv:%'
  union all
  select d.dia, d.za, p->>'chave',
         md5(coalesce(p->>'pct', '') || '|' || coalesce((select string_agg(a->>'id', ',' order by (a->>'id')::bigint) from jsonb_array_elements(p->'avancos') a), '')
             || '|' || coalesce(p->>'concluida', 'false')
             || coalesce('|e' || (select string_agg((a->>'id') || ':' || (a->'editado'->>'n'), ',' order by (a->>'id')::bigint)
                                    from jsonb_array_elements(p->'avancos') a where a ? 'editado'), '')),
         public.fisc_proj_hash(p->'avancos', (p->>'concluida')::boolean)
    from d, jsonb_array_elements(coalesce(d.s->'projetos', '[]')) p
),
-- h_new: sem as obras sem avanço no dia (hash do dia novo); h_old: tudo, para conferir com o hash gravado
r as (select dia, za, md5(coalesce(string_agg(chave || ':' || h_old, '§' order by chave), '')) h_old,
                      md5(coalesce(string_agg(chave || ':' || h_new, '§' order by chave) filter (where h_new is distinct from public.fisc_proj_hash('[]', false)), '')) h_new
        from l group by 1, 2)
select d.dia, d.za, r.h_new from d join r on r.dia = d.dia and r.za = d.za where r.h_old = d.hash;

do $$
declare d text;
        a text := 'md5(coalesce(x.p::text, '''') || ''|'' || coalesce(array_to_string(x.ids';
        b text := 'md5(coalesce(array_to_string(x.ids';
begin
  d := pg_get_functiondef('public.fisc_projetos(date,date,text)'::regprocedure);
  if position(b in d) > 0 and position(a in d) = 0 then raise notice 'fisc_projetos já está na fórmula nova'; return; end if;
  if (length(d) - length(replace(d, a, ''))) / length(a) <> 1 then
    raise exception 'fisc_projetos não tem o trecho esperado do hash: nada foi alterado';
  end if;
  execute replace(d, a, b);
end $$;

create or replace function public.fisc_dia_hash(d jsonb)
returns text language sql immutable set search_path to 'public' as $$
  select md5(coalesce((select string_agg(x->>'chave' || ':' || (x->>'hash'), '§' order by x->>'chave')
                         from jsonb_array_elements(coalesce(d->'linhas', '[]') || coalesce(d->'projetos', '[]')) x
                        where not public.fisc_sem_avanco(x)), ''));   -- obra sem avanço no dia não entra
$$;

do $$
declare d text;
        a text := 'md5(string_agg(l.chave || '':'' || l.hash, ''§'' order by l.chave)) h';
        b text := 'md5(string_agg(l.chave || '':'' || l.hash, ''§'' order by l.chave) filter (where not l.sa)) h';
begin
  d := pg_get_functiondef('public.app_fisc_mes(date,text)'::regprocedure);
  if position(b in d) > 0 then raise notice 'app_fisc_mes já ignora obra sem avanço'; return; end if;
  if (length(d) - length(replace(d, a, ''))) / length(a) <> 1 then
    raise exception 'app_fisc_mes não tem o trecho esperado do hash do dia: nada foi alterado';
  end if;
  execute replace(d, a, b);
end $$;

-- linhas de obra validadas: hash refeito pelo que foi validado
update "12 - retaguarda".fisc_linha_val v
   set hash = public.fisc_proj_hash(v.antes->'avancos', (v.antes->>'concluida')::boolean)
 where v.chave like 'proj:%' and v.antes is not null;

update "12 - retaguarda".fisc_dia f set hash = n.h_new from _fisc_dia_novo n where n.dia = f.dia and n.za = f.za;
