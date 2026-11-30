-- Resultados de pressão e estanqueidade (2026-11-30) — Auxiliar de Programação › Serviços técnicos › Setorização.
-- Devolve TODAS as aferições de "8 - coleta_campo".mapeamento_pressao já situadas em relação aos DMCs oficiais vigentes; os
-- filtros (ZA, DMC, período, lado) e o casamento com os cruzamentos atuais (app_pressao_estanq_pontos) ficam no front.
--   za    = limite_za que contém o ponto (o consórcio gravado vem do aparelho; só vale se o ponto cair fora das ZAs)
--   dmc   = DMC que contém o ponto (cod_dmc_za) · d_lim = distância (m) até o limite desse DMC
--   prox  = outros DMCs a até 200 m do ponto [{c,d}] → o ponto entra como "fora" na leitura desses DMCs
--   par_* = par programado da tela antiga (ponto_estanqueidade, até nov/2026); par_dmc = DMC de hoje do ponto DENTRO
--           programado (ou o mais próximo a até 50 m); par_dist = distância da aferição ao ponto programado
-- Só leitura; mesmo acesso do Auxiliar (sigos_pode_ver).
create or replace function public.app_pressao_resultados()
returns jsonb language plpgsql stable security definer set search_path to 'public', 'extensions' as $$
declare r jsonb;
begin
  if not public.sigos_pode_ver(auth.uid()) then raise exception 'sem permissao'; end if;
  with d as materialized (
    select cod_dmc_za c, geom, ST_Boundary(geom) b from "7 - setorizacao".dmc
    where ativo and vigencia_fim is null and geom is not null
  ), par as materialized (
    select pe.par_id,
      (select d.c from d where ST_DWithin(d.geom, pe.geom, 50) order by ST_Distance(d.geom, pe.geom) limit 1) dmc
    from "8 - coleta_campo".ponto_estanqueidade pe where pe.posicao = 'DENTRO' and pe.geom is not null
  ), m as (
    select mp.*, coalesce(mp.data_hora, mp.created_at at time zone 'America/Sao_Paulo') q,
      (select d.c from d where ST_Intersects(d.geom, mp.geom) limit 1) dmc
    from "8 - coleta_campo".mapeamento_pressao mp where mp.geom is not null
  )
  select coalesce(jsonb_agg(jsonb_build_object(
      'id', m.id, 'quando', to_char(m.q, 'YYYY-MM-DD"T"HH24:MI'), 'pressao', m.pressao_mca, 'cota', m.cota_m, 'hd', nullif(btrim(m.numero_hd), ''),
      'lat', round(ST_Y(ST_Transform(m.geom, 4326))::numeric, 7), 'lon', round(ST_X(ST_Transform(m.geom, 4326))::numeric, 7),
      'e', round(ST_X(m.geom)::numeric, 2), 'n', round(ST_Y(m.geom)::numeric, 2), 'precisao', m.gps_precisao_m,
      'foto', m.foto, 'foto_hd', m.foto_hd,
      'coletor', coalesce((select pf.nome from public.perfil pf where lower(pf.email) = lower(m.usuario) limit 1), m.usuario),
      'za', coalesce((select l.consorcio from "1 - suporte_geografico".limite_za l where ST_Intersects(l.geom, m.geom) limit 1), m.consorcio),
      'dmc', m.dmc,
      'd_lim', (select round(ST_Distance(d.b, m.geom)) from d where d.c = m.dmc),
      'prox', coalesce((select jsonb_agg(jsonb_build_object('c', d.c, 'd', round(ST_Distance(d.geom, m.geom))) order by ST_Distance(d.geom, m.geom))
                from d where d.c is distinct from m.dmc and ST_DWithin(d.geom, m.geom, 200)), '[]'::jsonb),
      'rua', (select g.nome_completo from "1 - suporte_geografico".logradouros g
                where g.geom && ST_Expand(m.geom, 60) and ST_DWithin(g.geom, m.geom, 60) and g.nome_completo is not null
                order by g.geom <-> m.geom limit 1),
      'par', pe.par_id, 'par_pos', pe.posicao, 'par_ref', pe.ref_trecho, 'par_dist', round(ST_Distance(pe.geom, m.geom)),
      'par_dmc', (select p.dmc from par p where p.par_id = pe.par_id limit 1)
    ) order by m.q), '[]'::jsonb) into r
  from m left join "8 - coleta_campo".ponto_estanqueidade pe on pe.id = m.ponto_estanqueidade_id;
  return r;
end $$;
revoke all on function public.app_pressao_resultados() from public, anon;
grant execute on function public.app_pressao_resultados() to authenticated;
