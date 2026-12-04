-- Auxiliar de Programação › Serviços comerciais › Mobilização social (2026-12-04).
-- Depende de docs/migracao_proj_programacao.sql (intervencao_programacao, proj_prog_json). Pode ser rodado de novo.
-- Só leitura: não grava nada.
--
-- Para o time de mobilização social se organizar:
--   * todas as OS SIGOS de mobilização social (código 7327900) com a situação;
--   * as intervenções programadas (com data, ainda não concluídas) e as em andamento (execução entre 0 e 100%),
--     com as datas da programação, a janela da mobilização e, no raio de cada uma, quantas matrículas têm OS
--     executada / em aberto / não executada / nenhuma OS;
--   * as matrículas no raio dessas intervenções que ainda não tiveram OS de mobilização aberta.
-- Acesso: o mesmo das telas do SIGOS no Auxiliar (sigos_pode_ver).

-- OS de mobilização social, 1 linha por OS (encerrada vale mais que a cópia da carteira, pela base de 10 dígitos)
create or replace function "13 - projetos_obra".mobsoc_os()
returns table (numero text, consorcio text, matricula bigint, status text, situacao text, abertura timestamp,
               execucao timestamp, resultado text, equipe text, responsavel text, endereco text, origem text)
 language sql stable set search_path to 'public', '17 - sigos' as $f$
  select distinct on (public.sigos_os_base(o.numero)) o.numero, o.consorcio, o.matricula, o.status, o.situacao, o.abertura,
         o.execucao, o.resultado, o.equipe, o.responsavel, o.endereco, o.origem
    from (select e.numero, e.consorcio, nullif(e.matricula, 0) matricula, e.status,
                 case when e.status = 'EXECUTADA' then 'executada' else 'nao_executada' end situacao,
                 e.data_geracao abertura, e.execucao, e.resultado, e.equipe, e.responsavel, e.endereco, 'encerrada' origem, 1 prio
            from "17 - sigos".os_encerrada e where e.cod_servico = '7327900'
          union all
          select a.numero, a.consorcio, nullif(a.matricula, 0), a.status,
                 case when a.status ilike 'EXECUTADA%' then 'executada' else 'pendente' end,
                 a.abertura, a.enc_realizado, null, a.equipe, a.responsavel, a.endereco, 'carteira', 2
            from "17 - sigos".os_aberta a where a.cod_servico = '7327900') o
   where public.sigos_os_base(o.numero) is not null
   order by public.sigos_os_base(o.numero), o.prio $f$;

-- intervenções que interessam à mobilização: programadas e não concluídas, ou com execução em andamento
create or replace function "13 - projetos_obra".mobsoc_ivs()
returns table (kind text, gid bigint, raio int, geom geometry)
 language sql stable set search_path to 'public', 'extensions', '13 - projetos_obra' as $f$
  select v.kind, v.gid, coalesce(p.mob_raio, 35),
         case when v.kind = 'linha' then (select l.geom from "7 - setorizacao".intervencoes_lineares l where l.gid = v.gid)
              else (select t.geom from "7 - setorizacao".intervencoes_pontuais t where t.gid = v.gid) end
    from "13 - projetos_obra".vw_iv v
    left join "13 - projetos_obra".intervencao_programacao p on p.kind = v.kind and p.gid = v.gid
    left join "13 - projetos_obra".intervencao_estado e on e.kind = v.kind and e.gid = v.gid
   where e.concluida_em is null
     and (coalesce(p.pre_ini, p.exec_ini, p.enc_ini) is not null or coalesce(e.exec_pct, 0) > 0 and coalesce(e.exec_pct, 0) < 100) $f$;

create or replace function public.app_mobsoc_painel() returns jsonb
 language plpgsql stable security definer set search_path to 'public', 'extensions', '13 - projetos_obra' as $f$
declare r jsonb;
begin
  if not public.sigos_pode_ver(auth.uid()) then raise exception 'sem permissão'; end if;
  with os as (select * from "13 - projetos_obra".mobsoc_os()),
  ult as (select distinct on (os.matricula) os.matricula, os.situacao from os where os.matricula is not null
           order by os.matricula, os.abertura desc nulls last),
  iv as (select * from "13 - projetos_obra".mobsoc_ivs() where geom is not null),
  m as (select iv.kind, iv.gid, c.matricula from iv join "3 - comercial".ligacoes c on st_dwithin(c.geom, iv.geom, iv.raio)),
  cnt as (select m.kind, m.gid, count(*) n,
                 count(*) filter (where u.situacao = 'executada') n_exec,
                 count(*) filter (where u.situacao = 'pendente') n_pend,
                 count(*) filter (where u.situacao = 'nao_executada') n_nexe,
                 count(*) filter (where u.situacao is null) n_sem
            from m left join ult u on u.matricula = m.matricula group by m.kind, m.gid),
  ivm as (select m.matricula, jsonb_agg(distinct jsonb_build_array(m.kind, m.gid)) ivs from m group by m.matricula)
  select jsonb_build_object(
    'ivs', coalesce((select jsonb_agg(jsonb_build_object('kind', iv.kind, 'gid', iv.gid, 'raio', iv.raio,
              'buf', st_asgeojson(st_transform(st_simplify(st_buffer(iv.geom, iv.raio, 4), 2), 4326), 6)::jsonb,
              'prog', "13 - projetos_obra".proj_prog_json(p), 'exec_pct', round(coalesce(e.exec_pct, 0)::numeric, 1),
              'av_ini', (select min(x.ts)::date from "13 - projetos_obra".intervencao_avanco x where x.kind = iv.kind and x.gid = iv.gid),
              'n', coalesce(c.n, 0), 'n_exec', coalesce(c.n_exec, 0), 'n_pend', coalesce(c.n_pend, 0), 'n_nexe', coalesce(c.n_nexe, 0), 'n_sem', coalesce(c.n_sem, 0)))
      from iv
      left join "13 - projetos_obra".intervencao_programacao p on p.kind = iv.kind and p.gid = iv.gid
      left join "13 - projetos_obra".intervencao_estado e on e.kind = iv.kind and e.gid = iv.gid
      left join cnt c on c.kind = iv.kind and c.gid = iv.gid), '[]'::jsonb),
    'os', coalesce((select jsonb_agg(jsonb_strip_nulls(jsonb_build_object('n', os.numero, 'za', os.consorcio, 'm', os.matricula, 'st', os.status, 's', os.situacao,
              'ab', os.abertura::date, 'ex', os.execucao::date, 'res', os.resultado, 'eq', os.equipe, 'resp', os.responsavel,
              'end', os.endereco, 'ivs', ivm.ivs,
              'lat', round(st_y(st_transform(l.geom, 4326))::numeric, 6), 'lon', round(st_x(st_transform(l.geom, 4326))::numeric, 6))) order by os.abertura desc nulls last)
      from os left join "3 - comercial".ligacoes l on l.matricula = os.matricula
      left join ivm on ivm.matricula = os.matricula), '[]'::jsonb)) into r;
  return r;
end $f$;

-- matrículas no raio das intervenções da mobilização que nunca tiveram OS de mobilização social (com a coordenada, para o mapa)
create or replace function public.app_mobsoc_sem_os() returns jsonb
 language plpgsql stable security definer set search_path to 'public', 'extensions', '13 - projetos_obra' as $f$
begin
  if not public.sigos_pode_ver(auth.uid()) then raise exception 'sem permissão'; end if;
  return coalesce((
    select jsonb_agg(jsonb_strip_nulls(jsonb_build_object('k', left(iv.kind, 1), 'g', iv.gid, 'm', c.matricula, 'end', c.endereco, 'comp', nullif(btrim(c.complemento), ''),
             'b', c.bairro, 'sit', c.situacao, 'd', round(st_distance(c.geom, iv.geom)::numeric),
             'lat', round(st_y(st_transform(c.geom, 4326))::numeric, 6), 'lon', round(st_x(st_transform(c.geom, 4326))::numeric, 6)))
             order by iv.kind, iv.gid, c.endereco, c.numero)
      from "13 - projetos_obra".mobsoc_ivs() iv
      join "0 - vitrine_gis".vw_gis_cadastro_comercial c on iv.geom is not null and st_dwithin(c.geom, iv.geom, iv.raio)
     where not exists (select 1 from "17 - sigos".os_encerrada e where e.matricula = c.matricula and e.cod_servico = '7327900')
       and not exists (select 1 from "17 - sigos".os_aberta a where a.matricula = c.matricula and a.cod_servico = '7327900')), '[]'::jsonb);
end $f$;

revoke all on function "13 - projetos_obra".mobsoc_os() from public, anon;
revoke all on function "13 - projetos_obra".mobsoc_ivs() from public, anon;
revoke all on function public.app_mobsoc_painel() from public, anon;
revoke all on function public.app_mobsoc_sem_os() from public, anon;
grant execute on function public.app_mobsoc_painel() to authenticated;
grant execute on function public.app_mobsoc_sem_os() to authenticated;
