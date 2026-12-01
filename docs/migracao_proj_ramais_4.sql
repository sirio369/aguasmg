-- Projetos › ramais à parte da rede — FASE 4: matrícula do ramal e mapa (ligações do cadastro perto da rede).
-- Depende de migracao_proj_ramais_1 a _3. Não altera dado existente (nenhum ramal tem matrícula hoje). Pode ser rodado de novo.

-- a mesma matrícula não se repete dentro da rede
create unique index if not exists ramal_matricula_rede on "13 - projetos_obra".ramal (kind, gid, matricula) where matricula is not null;
create index if not exists ramal_matricula on "13 - projetos_obra".ramal (matricula) where matricula is not null;

-- ligações até 30 m da rede (o app sugere as de até 15 m) + as já vinculadas, com o ramal que usa cada uma; devolve também o traçado da rede
create or replace function public.app_proj_ramal_ligacoes(p_kind text, p_gid bigint) returns jsonb
 language plpgsql stable security definer set search_path to 'public', 'extensions' as $f$
declare g geometry;
begin
  if auth.uid() is null then raise exception 'nao autenticado'; end if;
  if p_kind <> 'linha' then raise exception 'só intervenção de rede tem ramais'; end if;
  select geom into g from "7 - setorizacao".intervencoes_lineares where gid = p_gid;
  if g is null then raise exception 'a rede não tem traçado no mapa'; end if;
  return jsonb_build_object(
    'linha', st_asgeojson(st_transform(g, 4326), 6)::jsonb,
    'lig', coalesce((
      select jsonb_agg(jsonb_build_object('m', l.matricula, 'end', l.endereco, 'num', l.numero, 'comp', nullif(btrim(l.complemento), ''), 'sit', l.situacao,
               'hd', nullif(btrim(h.num_hidr), ''), 'd', round(l.d::numeric, 1), 'pos', round(l.pos::numeric, 1), 'lat', st_y(l.p), 'lon', st_x(l.p),
               'outro', (select min(coalesce(v.id, 'rede ' || r.gid) || ' · Ramal ' || r.num) from "13 - projetos_obra".ramal r
                           left join "13 - projetos_obra".vw_iv v on v.kind = r.kind and v.gid = r.gid
                          where r.matricula = l.matricula and (r.kind, r.gid) <> (p_kind, p_gid))) order by l.pos, l.numero, l.matricula)
        from (select c.matricula, c.endereco, c.numero, c.complemento, c.situacao, st_distance(c.geom, g) d,
                     case when st_geometrytype(st_linemerge(g)) = 'ST_LineString' then st_linelocatepoint(st_linemerge(g), c.geom) * st_length(g) else 0 end pos,
                     st_transform(c.geom, 4326) p
                from "0 - vitrine_gis".vw_gis_cadastro_comercial c
               where st_dwithin(c.geom, g, 30)
                  or c.matricula in (select r.matricula from "13 - projetos_obra".ramal r where r.kind = p_kind and r.gid = p_gid and r.matricula is not null)) l
        left join "11 - perdas_nrw".hd_cadastro h on h.matricula = l.matricula), '[]'::jsonb));
end $f$;

-- vincula, troca ou tira (null) a matrícula do ramal. Sem p_confirma, devolve {"confirma": texto} quando a ligação está longe
-- da rede ou já está em ramal de outra rede. Nº do imóvel vazio é preenchido com o do cadastro.
create or replace function public.app_proj_ramal_matricula(p_id bigint, p_matricula bigint, p_confirma boolean default false) returns jsonb
 language plpgsql security definer set search_path to 'public', 'extensions' as $f$
declare r "13 - projetos_obra".ramal; n "13 - projetos_obra".ramal; v_num int; v_g geometry; v_d jsonb; v_x text; v_dist numeric;
begin
  r := "13 - projetos_obra".ramal_abre(p_id, false);
  if r.matricula is not distinct from p_matricula then return to_jsonb(r); end if;
  if p_matricula is not null then
    perform pg_advisory_xact_lock(hashtext('ramal_mat|' || p_matricula));
    select c.num_imovel, c.geom into v_num, v_g from "3 - comercial".ligacoes c where c.matricula = p_matricula;
    if not found then raise exception 'matrícula % não está no cadastro de ligações', p_matricula; end if;
    select 'Ramal ' || x.num into v_x from "13 - projetos_obra".ramal x where x.kind = r.kind and x.gid = r.gid and x.matricula = p_matricula and x.id <> p_id;
    if v_x is not null then raise exception 'esta matrícula já está no % desta rede', v_x; end if;
    if not coalesce(p_confirma, false) then
      select string_agg(coalesce(v.id, 'rede ' || x.gid) || ' · Ramal ' || x.num, ', ') into v_x from "13 - projetos_obra".ramal x
        left join "13 - projetos_obra".vw_iv v on v.kind = x.kind and v.gid = x.gid where x.matricula = p_matricula and x.id <> p_id;
      if v_x is not null then return jsonb_build_object('confirma', 'Esta matrícula já está em ' || v_x || '.'); end if;
      select st_distance(i.geom, v_g) into v_dist from "7 - setorizacao".intervencoes_lineares i where i.gid = r.gid;
      if v_dist > 30 then return jsonb_build_object('confirma', 'Esta ligação está a ' || round(v_dist) || ' m da rede.'); end if;
    end if;
  end if;
  update "13 - projetos_obra".ramal set matricula = p_matricula,
         num_imovel = case when nullif(btrim(num_imovel), '') is null and coalesce(v_num, 0) > 0 then v_num::text else num_imovel end,
         atualizado_em = now(), atualizado_por = auth.uid()
   where id = p_id returning * into n;
  v_d := jsonb_build_object('matricula', jsonb_build_array(r.matricula, n.matricula));
  if n.num_imovel is distinct from r.num_imovel then v_d := v_d || jsonb_build_object('num_imovel', jsonb_build_array(r.num_imovel, n.num_imovel)); end if;
  perform "13 - projetos_obra".ramal_log(n, 'dados', v_d);
  return to_jsonb(n);
end $f$;

-- lista de ramais: + endereço/situação/hidrômetro da matrícula vinculada e o GPS da última etapa (sugestão e mapa)
create or replace function public.app_proj_ramais_listar(p_kind text, p_gid bigint) returns jsonb
 language plpgsql stable security definer set search_path to 'public' as $f$
begin
  if auth.uid() is null then raise exception 'nao autenticado'; end if;
  return coalesce((select jsonb_agg(jsonb_build_object('id', r.id, 'num', r.num, 'os_sigos', r.os_sigos, 'hidrometro', r.hidrometro,
      'num_imovel', r.num_imovel, 'matricula', r.matricula, 'a1', r.a1, 'a2', r.a2, 'a3', r.a3, 'p1', r.p1,
      'os_recomp', r.os_recomp, 'os_recomp_em', r.os_recomp_em, 'obs', r.obs,
      'lig', (select jsonb_build_object('m', c.matricula, 'end', c.endereco, 'sit', c.situacao,
                       'hd', (select nullif(btrim(h.num_hidr), '') from "11 - perdas_nrw".hd_cadastro h where h.matricula = c.matricula limit 1))
                from "0 - vitrine_gis".vw_gis_cadastro_comercial c where c.matricula = r.matricula limit 1),
      'gps', (select jsonb_build_array(e.lat, e.lon) from "13 - projetos_obra".ramal_etapa e
               where e.ramal_id = r.id and e.lat is not null and e.lon is not null order by e.gps_precisao nulls last, e.feito_em desc limit 1),
      'etapas', coalesce((select jsonb_object_agg(e.etapa, jsonb_build_object('em', e.feito_em, 'fotos', to_jsonb(e.fotos), 'obs', e.obs,
                   'ret', e.retroativo, 'reg', e.registrado_em, 'por', e.autor_nome, 'meu', e.autor = auth.uid()))
                   from "13 - projetos_obra".ramal_etapa e where e.ramal_id = r.id), '{}'::jsonb),
      'ensaio', (select jsonb_build_object('id', q.id, 'rotulo', q.rotulo, 'status', q.status, 'status_em', q.status_em, 'pedido_nome', q.pedido_nome,
                   'hist', "13 - projetos_obra".proj_reat_hist(q.id))
                   from "13 - projetos_obra".proj_reaterro q where q.kind = r.kind and q.gid = r.gid and q.bloco = 'av_ramais › Ramal ' || r.num)
      ) order by r.num) from "13 - projetos_obra".ramal r where r.kind = p_kind and r.gid = p_gid), '[]'::jsonb);
end $f$;

revoke all on function public.app_proj_ramal_ligacoes(text, bigint), public.app_proj_ramal_matricula(bigint, bigint, boolean) from public, anon;
grant execute on function public.app_proj_ramal_ligacoes(text, bigint), public.app_proj_ramal_matricula(bigint, bigint, boolean) to authenticated;
