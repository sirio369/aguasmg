-- Projetos › ramais — FASE 5 (2026-12-02): mapa de matrículas numa área maior + "provável troca".
-- Depende de migracao_proj_ramais_4. Só troca a função de leitura; não altera dado. Pode ser rodado de novo.
--
-- Antes: ligações até 30 m da rede. Agora: até 80 m, cada uma com:
--   prov = provável troca de ramal = (1) a rua mais próxima da ligação é a mesma rua do ponto da rede mais perto dela,
--          (2) ela fica dentro do trecho (a projeção na rede não cai antes do início nem depois do fim),
--          (3) do mesmo lado da rua que a rede (a linha ligação → rede não cruza o eixo da rua) e (4) até 40 m.
--   Conferido em 14 redes contra a quantidade prevista pela Engenharia: 29/36, 33/31, 37/37, 41/40, 37/34, 28/27, 17/17, 42/42…
-- App antigo continua igual: ele só mostra/sugere as de até 15/30 m (filtra por 'd').

create or replace function public.app_proj_ramal_ligacoes(p_kind text, p_gid bigint) returns jsonb
 language plpgsql stable security definer set search_path to 'public', 'extensions' as $f$
declare g geometry; lm geometry;
begin
  if auth.uid() is null then raise exception 'nao autenticado'; end if;
  if p_kind <> 'linha' then raise exception 'só intervenção de rede tem ramais'; end if;
  select geom into g from "7 - setorizacao".intervencoes_lineares where gid = p_gid;
  if g is null then raise exception 'a rede não tem traçado no mapa'; end if;
  lm := st_linemerge(g); if st_geometrytype(lm) <> 'ST_LineString' then lm := null; end if;
  return jsonb_build_object(
    'linha', st_asgeojson(st_transform(g, 4326), 6)::jsonb,
    'area', 80,
    'lig', coalesce((
      select jsonb_agg(jsonb_build_object('m', l.matricula, 'end', l.endereco, 'num', l.numero, 'comp', nullif(btrim(l.complemento), ''), 'sit', l.situacao,
               'hd', nullif(btrim(h.num_hidr), ''), 'd', round(l.d::numeric, 1), 'pos', round(l.pos::numeric, 1), 'lat', st_y(l.p), 'lon', st_x(l.p),
               'prov', l.d <= 40 and rl.nm is not null and rl.nm = rr.nm and (lm is null or l.f > 0 and l.f < 1)
                       and not st_crosses(st_makeline(l.geom, st_closestpoint(g, l.geom)), rl.geom),
               'outro', (select min(coalesce(v.id, 'rede ' || r.gid) || ' · Ramal ' || r.num) from "13 - projetos_obra".ramal r
                           left join "13 - projetos_obra".vw_iv v on v.kind = r.kind and v.gid = r.gid
                          where r.matricula = l.matricula and (r.kind, r.gid) <> (p_kind, p_gid))) order by l.pos, l.numero, l.matricula)
        from (select c.matricula, c.endereco, c.numero, c.complemento, c.situacao, c.geom, st_distance(c.geom, g) d,
                     case when lm is not null then st_linelocatepoint(lm, c.geom) end f,
                     case when lm is not null then st_linelocatepoint(lm, c.geom) * st_length(g) else 0 end pos,
                     st_transform(c.geom, 4326) p
                from "0 - vitrine_gis".vw_gis_cadastro_comercial c
               where st_dwithin(c.geom, g, 80)
                  or c.matricula in (select r.matricula from "13 - projetos_obra".ramal r where r.kind = p_kind and r.gid = p_gid and r.matricula is not null)) l
        left join lateral (select coalesce(x.tipo_logradouro, '') || '|' || x.nome nm, x.geom from "1 - suporte_geografico".logradouros x
                            where st_dwithin(x.geom, l.geom, 60) order by x.geom <-> l.geom limit 1) rl on true
        left join lateral (select coalesce(x.tipo_logradouro, '') || '|' || x.nome nm from "1 - suporte_geografico".logradouros x
                            where st_dwithin(x.geom, st_closestpoint(g, l.geom), 60) order by x.geom <-> st_closestpoint(g, l.geom) limit 1) rr on true
        left join "11 - perdas_nrw".hd_cadastro h on h.matricula = l.matricula), '[]'::jsonb));
end $f$;

revoke all on function public.app_proj_ramal_ligacoes(text, bigint) from public, anon;
grant execute on function public.app_proj_ramal_ligacoes(text, bigint) to authenticated;
