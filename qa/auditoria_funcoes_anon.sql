-- =====================================================================================
-- AcquaHub · Auditoria de funções do schema public executáveis pelo papel `anon`
-- SÓ LEITURA: não altera nada. Rodar no SQL Editor do Supabase (projeto lwttadkctfznidzvmury).
--
-- Por que existe: função nova em `public` nasce executável por PUBLIC (logo pelo `anon`), e
-- `create or replace` mantém os grants antigos. Funções criadas pelo `supabase_admin` ainda ganham
-- EXECUTE direto ao anon por default privilege (PARTE 1 mostra). Ver docs/migracao_hd_rpc_anon.sql.
-- Qualquer um com a anon key (pública, está no index.html) chama /rest/v1/rpc/<função>.
--
-- Como ler o resultado:
--   risco         CRITICO / ALTO / MEDIO / BAIXO / ESPERADO (heurística sobre o corpo; confirme lendo a função)
--   via_public    anon executa porque PUBLIC tem EXECUTE (grant padrão)
--   via_anon      anon tem EXECUTE direto (default privilege do Supabase ou grant explícito)
--   gate_furado   corpo tem "... is not null and not ..." (padrão que deixou passar o anônimo no HD)
--   sql_correcao  revoke sugerido (NÃO roda sozinho). Prefixos que o front chama (app_, sup_, biblioteca_,
--                 logger_pressao_) ganham grant a authenticated; o resto vem comentado para revisar.
-- Extensões (PostGIS etc.) ficam de fora: são da extensão e não são RPC do app.
-- =====================================================================================

-- PARTE 1 (rode sozinha): default privileges que fazem a próxima função nascer aberta.
-- select pg_get_userbyid(d.defaclrole) as dono, coalesce(n.nspname,'(global)') as schema,
--        a.grantee::regrole::text as para, a.privilege_type
-- from pg_default_acl d
-- left join pg_namespace n on n.oid = d.defaclnamespace
-- cross join lateral aclexplode(d.defaclacl) a
-- where d.defaclobjtype = 'f' and (n.nspname = 'public' or n.nspname is null)
-- order by 1, 2, 3;

-- PARTE 2: inventário das funções abertas ao anon
with f as (
  select p.oid,
         p.proname                                   as funcao,
         pg_get_function_identity_arguments(p.oid)   as args,
         p.prosecdef                                 as definer,
         p.prorettype = 'trigger'::regtype           as eh_trigger,
         l.lanname                                   as linguagem,
         case p.provolatile when 'i' then 'immutable' when 's' then 'stable' else 'volatile' end as volatilidade,
         pg_get_userbyid(p.proowner)                 as dono,
         p.proacl is null                            as acl_padrao,
         coalesce(p.proacl, acldefault('f', p.proowner)) as acl,
         lower(coalesce(p.prosrc, ''))               as corpo,
         exists (select 1 from unnest(coalesce(p.proconfig, '{}')) c where c like 'search_path=%') as search_path_fixo
  from pg_proc p
  join pg_namespace n on n.oid = p.pronamespace
  join pg_language  l on l.oid = p.prolang
  where n.nspname = 'public'
    and p.prokind = 'f'
    and not exists (select 1 from pg_depend d
                    where d.classid = 'pg_proc'::regclass and d.objid = p.oid and d.deptype = 'e')
), a as (
  select f.*,
         has_function_privilege('anon', f.oid, 'EXECUTE')          as anon_exec,
         has_function_privilege('authenticated', f.oid, 'EXECUTE') as auth_exec,
         exists (select 1 from aclexplode(f.acl) x where x.grantee = 0
                   and x.privilege_type = 'EXECUTE')               as via_public,
         exists (select 1 from aclexplode(f.acl) x where x.grantee = 'anon'::regrole
                   and x.privilege_type = 'EXECUTE')               as via_anon,
         f.corpo ~ 'auth\.uid\(\)|request\.jwt'                    as usa_auth_uid,
         f.corpo ~ 'raise\s+exception'                             as tem_raise,
         f.corpo ~ 'is\s+not\s+null\s+and\s+not\s'                 as gate_furado,
         f.corpo ~ '\m(insert\s+into|delete\s+from|truncate|update\s+[a-z0-9_".]+\s+(as\s+\w+\s+)?set)\M'
           or f.corpo ~ '\mperform\s+(public\.)?(app_|sup_|net\.http)' as escreve
  from f
)
select
  case
    when funcao in ('bi_dados') then 'ESPERADO'
    when eh_trigger then 'BAIXO'
    when not definer then 'BAIXO'
    when not usa_auth_uid and escreve then 'CRITICO'
    when gate_furado and escreve then 'CRITICO'
    when not usa_auth_uid then 'ALTO'
    when gate_furado then 'ALTO'
    when escreve then 'MEDIO'
    else 'MEDIO'
  end as risco,
  funcao, args, definer, escreve, usa_auth_uid, tem_raise, gate_furado,
  via_public, via_anon, auth_exec, eh_trigger, search_path_fixo, volatilidade, linguagem, dono,
  case
    when funcao in ('bi_dados') then '-- manter (anon por design; chave do BI autoriza)'
    when eh_trigger then format('revoke execute on function public.%I(%s) from public, anon, authenticated;', funcao, args)
    when funcao ~ '^(app_|sup_|biblioteca_|logger_pressao_)' then format('revoke execute on function public.%I(%s) from public, anon; grant execute on function public.%I(%s) to authenticated;', funcao, args, funcao, args)
    else format('-- revisar se o front chama: revoke execute on function public.%I(%s) from public, anon;', funcao, args)
  end as sql_correcao
from a
where anon_exec
order by array_position(array['CRITICO','ALTO','MEDIO','BAIXO','ESPERADO'],
  case
    when funcao in ('bi_dados') then 'ESPERADO'
    when eh_trigger then 'BAIXO'
    when not definer then 'BAIXO'
    when not usa_auth_uid and escreve then 'CRITICO'
    when gate_furado and escreve then 'CRITICO'
    when not usa_auth_uid then 'ALTO'
    when gate_furado then 'ALTO'
    else 'MEDIO'
  end), funcao, args;
