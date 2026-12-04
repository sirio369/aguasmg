-- Mobilização social: raio FIXO de 35 m (era 80 m e editável por intervenção) (2026-12-04, sw v549). Pode ser rodado de novo.
-- Default e check da coluna = 35, as funções ignoram qualquer outro raio, e as programações gravadas passam a 35.
alter table "13 - projetos_obra".intervencao_programacao alter column mob_raio set default 35;
update "13 - projetos_obra".intervencao_programacao set mob_raio = 35 where mob_raio is distinct from 35;
alter table "13 - projetos_obra".intervencao_programacao drop constraint if exists intervencao_programacao_mob_raio_fixo;
alter table "13 - projetos_obra".intervencao_programacao add constraint intervencao_programacao_mob_raio_fixo check (mob_raio = 35);

create or replace function public.app_proj_programacao_set(p_kind text, p_gid bigint, p_datas jsonb, p_motivo text default null) returns jsonb
 language plpgsql security definer set search_path to 'public', '13 - projetos_obra' as $f$
declare
  uid uuid := auth.uid(); a "13 - projetos_obra".intervencao_programacao; n "13 - projetos_obra".intervencao_programacao;
  k text; ks text[] := array['pre_ini','pre_fim','exec_ini','exec_fim','enc_ini','enc_fim']; mudou_data boolean := false; aj jsonb; nj jsonb;
begin
  if uid is null then raise exception 'nao autenticado'; end if;
  if not ("13 - projetos_obra".proj_eng_pode(uid) or "13 - projetos_obra".proj_obras_pode(uid)) then
    raise exception 'Programar é da Engenharia ou dos responsáveis de obras';
  end if;
  if not exists (select 1 from "13 - projetos_obra".vw_iv v where v.kind = p_kind and v.gid = p_gid) then raise exception 'intervenção não encontrada'; end if;
  p_datas := coalesce(p_datas, '{}'::jsonb);

  select * into a from "13 - projetos_obra".intervencao_programacao x where x.kind = p_kind and x.gid = p_gid for update;
  n := a; n.kind := p_kind; n.gid := p_gid; n.mob_raio := 35;  -- raio fixo (não é alterável)
  if p_datas ? 'pre_ini'  then n.pre_ini  := nullif(p_datas->>'pre_ini', '')::date; end if;
  if p_datas ? 'pre_fim'  then n.pre_fim  := nullif(p_datas->>'pre_fim', '')::date; end if;
  if p_datas ? 'exec_ini' then n.exec_ini := nullif(p_datas->>'exec_ini', '')::date; end if;
  if p_datas ? 'exec_fim' then n.exec_fim := nullif(p_datas->>'exec_fim', '')::date; end if;
  if p_datas ? 'enc_ini'  then n.enc_ini  := nullif(p_datas->>'enc_ini', '')::date; end if;
  if p_datas ? 'enc_fim'  then n.enc_fim  := nullif(p_datas->>'enc_fim', '')::date; end if;

  -- cada etapa: as duas datas ou nenhuma; início ≤ fim
  if (n.pre_ini is null) <> (n.pre_fim is null) then raise exception 'Pré-obra: informe o início e o fim'; end if;
  if (n.exec_ini is null) <> (n.exec_fim is null) then raise exception 'Execução: informe o início e o fim'; end if;
  if (n.enc_ini is null) <> (n.enc_fim is null) then raise exception 'Encerramento: informe o início e o fim'; end if;
  if n.pre_ini > n.pre_fim then raise exception 'Pré-obra: o fim é antes do início'; end if;
  if n.exec_ini > n.exec_fim then raise exception 'Execução: o fim é antes do início'; end if;
  if n.enc_ini > n.enc_fim then raise exception 'Encerramento: o fim é antes do início'; end if;
  -- a sequência das etapas: cada uma começa depois do início da anterior
  if n.exec_ini < n.pre_ini then raise exception 'A Execução não pode começar antes da Pré-obra'; end if;
  if n.enc_ini < n.exec_ini then raise exception 'O Encerramento não pode começar antes da Execução'; end if;
  if n.enc_fim < n.exec_fim then raise exception 'O Encerramento não pode terminar antes da Execução'; end if;

  aj := case when a.kind is null then null else to_jsonb(a) - 'atualizado_em' - 'atualizado_por' - 'kind' - 'gid' end;
  nj := to_jsonb(n) - 'atualizado_em' - 'atualizado_por' - 'kind' - 'gid';
  if aj is not distinct from nj then return "13 - projetos_obra".proj_prog_json(a); end if;

  -- mudar uma data que já estava gravada = reprogramar → motivo obrigatório
  if a.kind is not null then
    foreach k in array ks loop
      if (aj->>k) is not null and (aj->>k) is distinct from (nj->>k) then mudou_data := true; end if;
    end loop;
  end if;
  if mudou_data and coalesce(btrim(p_motivo), '') = '' then raise exception 'Informe o motivo da reprogramação'; end if;

  n.atualizado_em := now(); n.atualizado_por := uid;
  insert into "13 - projetos_obra".intervencao_programacao values (n.*)
    on conflict (kind, gid) do update set pre_ini = excluded.pre_ini, pre_fim = excluded.pre_fim, exec_ini = excluded.exec_ini,
      exec_fim = excluded.exec_fim, enc_ini = excluded.enc_ini, enc_fim = excluded.enc_fim, mob_raio = excluded.mob_raio,
      atualizado_em = excluded.atualizado_em, atualizado_por = excluded.atualizado_por;
  insert into "13 - projetos_obra".intervencao_programacao_evento (kind, gid, antes, depois, motivo, por, por_nome)
    values (p_kind, p_gid, aj, nj, nullif(btrim(p_motivo), ''), uid,
            (select coalesce(nullif(btrim(pf.nome), ''), pf.email) from public.perfil pf where pf.id = uid));
  return "13 - projetos_obra".proj_prog_json(n);
end $f$;

create or replace function public.app_proj_mobsocial(p_kind text, p_gid bigint, p_raio int default null) returns jsonb
 language plpgsql stable security definer set search_path to 'public', 'extensions', '13 - projetos_obra' as $f$
declare g geometry; r int; p "13 - projetos_obra".intervencao_programacao;
begin
  if auth.uid() is null then raise exception 'nao autenticado'; end if;
  if p_kind = 'linha' then select geom into g from "7 - setorizacao".intervencoes_lineares where gid = p_gid;
  elsif p_kind = 'ponto' then select geom into g from "7 - setorizacao".intervencoes_pontuais where gid = p_gid;
  else raise exception 'tipo de intervenção inválido'; end if;
  if g is null then raise exception 'a intervenção não tem geometria no mapa'; end if;
  select * into p from "13 - projetos_obra".intervencao_programacao x where x.kind = p_kind and x.gid = p_gid;
  r := 35;  -- raio fixo; p_raio fica na assinatura só por compatibilidade e é ignorado
  return jsonb_build_object(
    'geom', st_asgeojson(st_transform(g, 4326), 6)::jsonb,
    'buffer', st_asgeojson(st_transform(st_buffer(g, r, 'quad_segs=8'), 4326), 6)::jsonb,
    'raio', r,
    'prog', "13 - projetos_obra".proj_prog_json(p),
    'lig', coalesce((
      select jsonb_agg(jsonb_build_object('m', l.matricula, 'end', l.endereco, 'num', l.numero, 'comp', nullif(btrim(l.complemento), ''),
               'bairro', l.bairro, 'sit', l.situacao, 'cat', l.categoria, 'eco', l.eco, 'd', round(l.d::numeric, 1),
               'lat', st_y(l.p), 'lon', st_x(l.p), 'os', os.ult, 'n_os', coalesce(os.n, 0)) order by l.endereco, l.numero, l.matricula)
        from (select c.matricula, c.endereco, c.numero, c.complemento, c.bairro, c.situacao, c.categoria,
                     coalesce(c.economias, 0) + coalesce(c.economias_com, 0) + coalesce(c.economias_ind, 0) + coalesce(c.economias_pub, 0) + coalesce(c.economias_cat4, 0) eco,
                     st_distance(c.geom, g) d, st_transform(c.geom, 4326) p
                from "0 - vitrine_gis".vw_gis_cadastro_comercial c
               where st_dwithin(c.geom, g, r)) l
        left join lateral (
          select count(*) n,
                 (array_agg(jsonb_build_object('numero', s.numero, 'status', s.status, 'situacao', s.situacao,
                                               'abertura', s.abertura, 'execucao', s.execucao, 'resultado', s.resultado)
                            order by s.abertura desc nulls last))[1] ult
            from (select distinct on (public.sigos_os_base(o.numero)) o.*
                    from (select e.numero, e.status, case when e.status = 'EXECUTADA' then 'executada' else 'nao_executada' end situacao,
                                 e.data_geracao abertura, e.execucao, e.resultado, 1 prio
                            from "17 - sigos".os_encerrada e where e.matricula = l.matricula and e.cod_servico = '7327900'
                          union all
                          select a.numero, a.status, case when a.status ilike 'EXECUTADA%' then 'executada' else 'pendente' end,
                                 a.abertura, a.enc_realizado, null, 2
                            from "17 - sigos".os_aberta a where a.matricula = l.matricula and a.cod_servico = '7327900') o
                   order by public.sigos_os_base(o.numero), o.prio) s) os on true), '[]'::jsonb));
end $f$;

create or replace function "13 - projetos_obra".mobsoc_ivs()
returns table (kind text, gid bigint, raio int, geom geometry)
 language sql stable set search_path to 'public', 'extensions', '13 - projetos_obra' as $f$
  select v.kind, v.gid, 35,
         case when v.kind = 'linha' then (select l.geom from "7 - setorizacao".intervencoes_lineares l where l.gid = v.gid)
              else (select t.geom from "7 - setorizacao".intervencoes_pontuais t where t.gid = v.gid) end
    from "13 - projetos_obra".vw_iv v
    left join "13 - projetos_obra".intervencao_programacao p on p.kind = v.kind and p.gid = v.gid
    left join "13 - projetos_obra".intervencao_estado e on e.kind = v.kind and e.gid = v.gid
   where e.concluida_em is null
     and (coalesce(p.pre_ini, p.exec_ini, p.enc_ini) is not null or coalesce(e.exec_pct, 0) > 0 and coalesce(e.exec_pct, 0) < 100) $f$;
