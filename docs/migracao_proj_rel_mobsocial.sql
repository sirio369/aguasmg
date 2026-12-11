-- Projetos · PDF consolidado: tópico "2 · Mobilização social" (2026-12-11)
-- OS SIGOS de mobilização social (7327900) nos imóveis a até 35 m da intervenção (mesmo raio da tela de mobilização), só o que
-- teve efeito: EXECUTADA e NÃO EXEC. C/ VISITA (tentativa). Ficam de fora as em aberto, as sem OS e a NÃO EXEC. S/ VISITA.
-- Uma linha por OS (todas as rodadas), 1 OS por base de 10 dígitos (sigos_os_base), com o ponto do imóvel.
create or replace function public.app_proj_mobsocial_os(p_kind text, p_gid bigint)
returns jsonb language plpgsql stable security definer set search_path to 'public', 'extensions' as $$
declare g geometry; r int := 35;
begin
  if auth.uid() is null then raise exception 'nao autenticado'; end if;
  if p_kind = 'linha' then select geom into g from "7 - setorizacao".intervencoes_lineares where gid = p_gid;
  elsif p_kind = 'ponto' then select geom into g from "7 - setorizacao".intervencoes_pontuais where gid = p_gid;
  else raise exception 'tipo de intervenção inválido'; end if;
  if g is null then return jsonb_build_object('os', '[]'::jsonb); end if;
  return jsonb_build_object(
    'buffer', st_asgeojson(st_transform(st_buffer(g, r, 'quad_segs=8'), 4326), 6)::jsonb,
    'os', coalesce((select jsonb_agg(jsonb_build_object('m', s.matricula, 'os', s.numero, 'ex', s.status = 'EXECUTADA',
                                                        'lat', st_y(s.p), 'lon', st_x(s.p))
                                     order by s.endereco, s.matricula, s.execucao)
      from (select distinct on (public.sigos_os_base(e.numero)) e.numero, e.status, e.execucao, l.matricula, l.endereco,
                   st_transform(l.geom, 4326) p
              from "0 - vitrine_gis".vw_gis_cadastro_comercial l
              join "17 - sigos".os_encerrada e on e.matricula = l.matricula and e.cod_servico = '7327900'
                                              and e.status in ('EXECUTADA', 'NÃO EXEC. C/ VISITA')
             where st_dwithin(l.geom, g, r)
             order by public.sigos_os_base(e.numero), (e.status = 'EXECUTADA') desc) s), '[]'::jsonb));
end $$;
revoke all on function public.app_proj_mobsocial_os(text, bigint) from public, anon;
grant execute on function public.app_proj_mobsocial_os(text, bigint) to authenticated;
