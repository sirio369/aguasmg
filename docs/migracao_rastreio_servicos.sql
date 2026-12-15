-- Piloto · Serviços programados × pessoas (2026-12-15, sw v623): tudo o que está programado, SIGOS e AcquaHub, num só JSON
-- para a tela piloto_prog (mapa com os serviços + a posição das pessoas do app_rastreio_mapa). Mesmo acesso do rastreio.
-- APLICADA em produção em 2026-12-15 (migrações rastreio_servicos_programados + _fix_km).
create or replace function public.rastreio_nome_norm(t text) returns text
 language sql immutable set search_path to 'public' as $$
  select nullif(regexp_replace(upper(translate(btrim(coalesce(t,'')),
    'ÁÀÂÃÄÉÈÊËÍÌÎÏÓÒÔÕÖÚÙÛÜÇáàâãäéèêëíìîïóòôõöúùûüç','AAAAAEEEEIIIIOOOOOUUUUCaaaaaeeeeiiiiooooouuuuc')),'\s+',' ','g'),'') $$;
revoke all on function public.rastreio_nome_norm(text) from public, anon;

create or replace function public.app_rastreio_servicos()
 returns jsonb language plpgsql stable security definer set search_path to 'public' as $$
declare v_hoje date := (now() at time zone 'America/Sao_Paulo')::date;
begin
  if auth.uid() is null then raise exception 'nao autenticado'; end if;
  if not public.rastreio_pode() then raise exception 'sem permissão'; end if;
  return jsonb_build_object(
    'hoje', v_hoje,
    -- SIGOS: carteira aberta programada (PR) + recebida/pendente/agendamento vencido (a tela escolhe). Ponto = ligação da matrícula > endereço geocodificado.
    'sigos', coalesce((
      select jsonb_agg(jsonb_build_object(
        'numero', a.numero, 'st', substring(a.status from '\(([A-Z]+)\)'), 'status', a.status, 'cod', a.cod_servico, 'servico', a.desc_servico,
        'equipe', a.equipe, 'responsavel', a.responsavel, 'perfil_id', pf.id, 'consorcio', a.consorcio,
        'endereco', a.endereco, 'matricula', nullif(a.matricula,0), 'abertura', a.abertura, 'limite', a.limite, 'enc_previsto', a.enc_previsto,
        'lat', round(st_y(st_transform(g.g,4326))::numeric,6), 'lon', round(st_x(st_transform(g.g,4326))::numeric,6), 'local', g.f))
      from "17 - sigos".os_aberta a
      left join lateral (select coalesce(
          (select l.geom from "3 - comercial".ligacoes l where a.matricula > 0 and l.matricula = a.matricula and l.geom is not null limit 1),
          (select ge.geom from "17 - sigos".geo_endereco ge where ge.chave = "17 - sigos".end_chave(a.endereco) and ge.geom is not null limit 1)) g,
          case when exists(select 1 from "3 - comercial".ligacoes l where a.matricula > 0 and l.matricula = a.matricula and l.geom is not null) then 'matrícula' else 'endereço' end f) g on true
      left join lateral (select p.id from public.perfil p where public.rastreio_nome_norm(p.nome) = public.rastreio_nome_norm(a.responsavel)
                          order by exists(select 1 from "22 - rastreio".aparelho x where x.perfil_id = p.id) desc limit 1) pf on true
      where substring(a.status from '\(([A-Z]+)\)') in ('PR','RE','PE','AV')), '[]'::jsonb),
    -- Pesquisa programada: trechos pendentes por colaborador (MultiLineString simplificado)
    'pesquisa', coalesce((
      select jsonb_agg(jsonb_build_object('perfil_id', x.colaborador_uuid, 'pessoa', p.nome, 'consorcio', x.cons, 'n', x.n, 'km', round((x.m/1000.0)::numeric,2),
                                          'desde', x.desde, 'geo', st_asgeojson(st_transform(st_simplify(x.g,2),4326),6)::jsonb))
      from (select pp.colaborador_uuid, min(pp.consorcio) cons, count(*) n, sum(coalesce(pp.comprimento_m, st_length(s.geom))) m,
                   min(pp.programado_em) desde, st_collect(s.geom) g
              from "8 - coleta_campo".programacao_pesquisa pp
              join "8 - coleta_campo".rede_pp_segmento s on s.id = pp.segmento_id
             where pp.status = 'pendente' group by pp.colaborador_uuid) x
      left join public.perfil p on p.id = x.colaborador_uuid), '[]'::jsonb),
    -- VRPs: OS programadas (Gestão de VRPs)
    'vrp', coalesce((
      select jsonb_agg(jsonb_build_object('os', o.os_numero, 'os_sigos', o.os_sigos, 'vrp', coalesce(v.cd_no_agua, o.cd_no_agua), 'num_vrp', coalesce(v.num_vrp, o.num_vrp),
        'origem', o.origem, 'para', o.programada_para, 'perfil_id', o.atribuido_uuid, 'pessoa', p.nome, 'consorcio', o.consorcio,
        'lat', round(st_y(st_transform(coalesce(v.geom,o.geom),4326))::numeric,6), 'lon', round(st_x(st_transform(coalesce(v.geom,o.geom),4326))::numeric,6)))
      from "8 - coleta_campo".vrp_os o
      left join "2 - infra_agua".vrps v on v.id = o.vrp_id
      left join public.perfil p on p.id = o.atribuido_uuid
      where o.status = 'programada'), '[]'::jsonb),
    -- Projetos: intervenções não concluídas com programação (datas de pré-obra/execução/encerramento)
    'projetos', coalesce((
      select jsonb_agg(jsonb_build_object('kind', v.kind, 'gid', v.gid, 'id', v.id, 'projeto', v.projeto, 'tipo', v.tipo, 'consorcio', v.consorcio, 'dmc', v.dmc,
        'exec_pct', e.exec_pct, 'prog', "13 - projetos_obra".proj_prog_json(pg),
        'lat', round(st_y(st_transform(st_pointonsurface(g.g),4326))::numeric,6), 'lon', round(st_x(st_transform(st_pointonsurface(g.g),4326))::numeric,6),
        'geo', case when v.kind = 'linha' then st_asgeojson(st_transform(st_simplify(g.g,1),4326),6)::jsonb end))
      from "13 - projetos_obra".vw_iv v
      join "13 - projetos_obra".intervencao_programacao pg on pg.kind = v.kind and pg.gid = v.gid
      left join "13 - projetos_obra".intervencao_estado e on e.kind = v.kind and e.gid = v.gid
      left join lateral (select case when v.kind = 'linha' then (select l.geom from "7 - setorizacao".intervencoes_lineares l where l.gid = v.gid)
                                     else (select t.geom from "7 - setorizacao".intervencoes_pontuais t where t.gid = v.gid) end g) g on true
      where e.concluida_em is null and g.g is not null), '[]'::jsonb));
end $$;
revoke all on function public.app_rastreio_servicos() from public, anon;
grant execute on function public.app_rastreio_servicos() to authenticated;
