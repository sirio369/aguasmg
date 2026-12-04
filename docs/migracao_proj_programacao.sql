-- Projetos › Programação + Mobilização social (2026-12-04).
-- Pode ser rodado de novo (create if not exists / create or replace). Não altera dado existente.
--
-- Programação: depois de Projeto e aprovação, cada intervenção recebe 3 intervalos de datas (6 datas):
--   Pré-obra (pre_ini–pre_fim) · Execução (exec_ini–exec_fim) · Encerramento (enc_ini–enc_fim).
--   Quem programa: Engenharia ou responsáveis de obras (e admin). Mudar uma data já gravada pede motivo.
--   Histórico append-only em intervencao_programacao_evento.
-- Mobilização social (entre a Programação e a Pré-obra): janela automática = os 2 dias úteis antes do
--   início da Pré-obra (sáb/dom e feriados de "13 - projetos_obra".feriado não contam). Matrículas do cadastro
--   comercial num buffer em volta do traçado ou do ponto (raio da intervenção, padrão 35 m — era 80 até 04/12/2026) e, por matrícula,
--   a OS SIGOS de mobilização social (código 7327900) mais recente, com a situação.
-- Não mexe no proj_calc: o status do pipeline continua o mesmo.

-- ---------- feriados (dias que não são úteis) ----------
create table if not exists "13 - projetos_obra".feriado (
  data date primary key,
  nome text not null
);
alter table "13 - projetos_obra".feriado enable row level security;

insert into "13 - projetos_obra".feriado (data, nome)
select make_date(a, m, d), n
  from generate_series(2026, 2028) a,
       (values (1,1,'Confraternização Universal'),(4,21,'Tiradentes'),(5,1,'Dia do Trabalho'),(9,7,'Independência'),
               (10,12,'Nossa Senhora Aparecida'),(11,2,'Finados'),(11,15,'Proclamação da República'),
               (11,20,'Consciência Negra'),(12,25,'Natal')) f(m, d, n)
on conflict (data) do nothing;

-- Páscoa 2026-04-05, 2027-03-28, 2028-04-16 → Carnaval (−48/−47), Sexta-feira Santa (−2), Corpus Christi (+60)
insert into "13 - projetos_obra".feriado (data, nome)
select p + o, n
  from (values (date '2026-04-05'), (date '2027-03-28'), (date '2028-04-16')) e(p),
       (values (-48,'Carnaval'),(-47,'Carnaval'),(-2,'Sexta-feira Santa'),(60,'Corpus Christi')) x(o, n)
on conflict (data) do nothing;

-- n dias úteis antes de d (n >= 1)
create or replace function "13 - projetos_obra".proj_dia_util_antes(d date, n int) returns date
 language plpgsql stable set search_path to '13 - projetos_obra', 'public' as $f$
declare x date := d; k int := 0;
begin
  if d is null then return null; end if;
  while k < greatest(n, 1) loop
    x := x - 1;
    if extract(isodow from x) < 6 and not exists (select 1 from "13 - projetos_obra".feriado f where f.data = x) then k := k + 1; end if;
  end loop;
  return x;
end $f$;

-- ---------- programação ----------
create table if not exists "13 - projetos_obra".intervencao_programacao (
  kind text not null check (kind in ('linha', 'ponto')),
  gid bigint not null,
  pre_ini date, pre_fim date,
  exec_ini date, exec_fim date,
  enc_ini date, enc_fim date,
  mob_raio int not null default 35 check (mob_raio between 10 and 300),
  atualizado_em timestamptz not null default now(),
  atualizado_por uuid,
  primary key (kind, gid),
  check ((pre_ini is null) = (pre_fim is null) and (pre_ini is null or pre_ini <= pre_fim)),
  check ((exec_ini is null) = (exec_fim is null) and (exec_ini is null or exec_ini <= exec_fim)),
  check ((enc_ini is null) = (enc_fim is null) and (enc_ini is null or enc_ini <= enc_fim))
);
alter table "13 - projetos_obra".intervencao_programacao enable row level security;

create table if not exists "13 - projetos_obra".intervencao_programacao_evento (
  id bigint generated always as identity primary key,
  kind text not null,
  gid bigint not null,
  antes jsonb,
  depois jsonb not null,
  motivo text,
  por uuid,
  por_nome text,
  em timestamptz not null default now()
);
create index if not exists intervencao_programacao_evento_iv on "13 - projetos_obra".intervencao_programacao_evento (kind, gid, em);
alter table "13 - projetos_obra".intervencao_programacao_evento enable row level security;

create or replace function "13 - projetos_obra".proj_prog_imutavel() returns trigger
 language plpgsql set search_path to '13 - projetos_obra', 'public' as $f$
begin raise exception 'histórico da programação não pode ser alterado'; end $f$;
drop trigger if exists proj_prog_evento_imutavel on "13 - projetos_obra".intervencao_programacao_evento;
create trigger proj_prog_evento_imutavel before update or delete on "13 - projetos_obra".intervencao_programacao_evento
  for each row execute function "13 - projetos_obra".proj_prog_imutavel();

-- JSON da programação (com a janela da mobilização social calculada)
create or replace function "13 - projetos_obra".proj_prog_json(p "13 - projetos_obra".intervencao_programacao) returns jsonb
 language sql stable set search_path to '13 - projetos_obra', 'public' as $f$
  select case when p.kind is null then null else jsonb_build_object(
    'pre_ini', p.pre_ini, 'pre_fim', p.pre_fim, 'exec_ini', p.exec_ini, 'exec_fim', p.exec_fim,
    'enc_ini', p.enc_ini, 'enc_fim', p.enc_fim,
    'mob_ini', "13 - projetos_obra".proj_dia_util_antes(p.pre_ini, 2),
    'mob_fim', "13 - projetos_obra".proj_dia_util_antes(p.pre_ini, 1),
    'mob_raio', p.mob_raio, 'em', p.atualizado_em,
    'por_nome', (select coalesce(nullif(btrim(pf.nome), ''), pf.email) from public.perfil pf where pf.id = p.atualizado_por)) end $f$;

-- programação de uma intervenção + histórico
create or replace function public.app_proj_programacao(p_kind text, p_gid bigint) returns jsonb
 language plpgsql stable security definer set search_path to 'public', '13 - projetos_obra' as $f$
declare p "13 - projetos_obra".intervencao_programacao;
begin
  if auth.uid() is null then raise exception 'nao autenticado'; end if;
  select * into p from "13 - projetos_obra".intervencao_programacao x where x.kind = p_kind and x.gid = p_gid;
  return jsonb_build_object(
    'prog', "13 - projetos_obra".proj_prog_json(p),
    'pode', "13 - projetos_obra".proj_eng_pode(auth.uid()) or "13 - projetos_obra".proj_obras_pode(auth.uid()),
    'hist', coalesce((select jsonb_agg(jsonb_build_object('em', e.em, 'por', e.por_nome, 'antes', e.antes, 'depois', e.depois, 'motivo', e.motivo) order by e.em desc)
                        from "13 - projetos_obra".intervencao_programacao_evento e where e.kind = p_kind and e.gid = p_gid), '[]'::jsonb));
end $f$;

-- grava a programação. p_datas = {pre_ini, pre_fim, exec_ini, exec_fim, enc_ini, enc_fim, mob_raio} (chave ausente = mantém; null = limpa)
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
  n := a; n.kind := p_kind; n.gid := p_gid; n.mob_raio := coalesce(n.mob_raio, 35);
  if p_datas ? 'pre_ini'  then n.pre_ini  := nullif(p_datas->>'pre_ini', '')::date; end if;
  if p_datas ? 'pre_fim'  then n.pre_fim  := nullif(p_datas->>'pre_fim', '')::date; end if;
  if p_datas ? 'exec_ini' then n.exec_ini := nullif(p_datas->>'exec_ini', '')::date; end if;
  if p_datas ? 'exec_fim' then n.exec_fim := nullif(p_datas->>'exec_fim', '')::date; end if;
  if p_datas ? 'enc_ini'  then n.enc_ini  := nullif(p_datas->>'enc_ini', '')::date; end if;
  if p_datas ? 'enc_fim'  then n.enc_fim  := nullif(p_datas->>'enc_fim', '')::date; end if;
  if p_datas ? 'mob_raio' then n.mob_raio := coalesce(nullif(p_datas->>'mob_raio', '')::int, 35); end if;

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
  if n.mob_raio < 10 or n.mob_raio > 300 then raise exception 'Raio da mobilização social: de 10 a 300 m'; end if;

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

-- todas as programações (Cronograma): datas + o que já aconteceu de fato
create or replace function public.app_proj_programacao_todas() returns jsonb
 language plpgsql stable security definer set search_path to 'public', '13 - projetos_obra' as $f$
begin
  if auth.uid() is null then raise exception 'nao autenticado'; end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('kind', v.kind, 'gid', v.gid,
             'prog', "13 - projetos_obra".proj_prog_json(p),
             'real', jsonb_build_object('av_ini', av.ini, 'av_fim', av.fim, 'concluida', e.concluida_em::date)))
      from "13 - projetos_obra".vw_iv v
      left join "13 - projetos_obra".intervencao_programacao p on p.kind = v.kind and p.gid = v.gid
      left join "13 - projetos_obra".intervencao_estado e on e.kind = v.kind and e.gid = v.gid
      left join lateral (select min(x.ts)::date ini, max(x.ts)::date fim from "13 - projetos_obra".intervencao_avanco x
                          where x.kind = v.kind and x.gid = v.gid) av on true), '[]'::jsonb);
end $f$;

-- ---------- mobilização social ----------
-- matrículas no raio da intervenção (traçado ou ponto) + OS SIGOS de mobilização social (7327900) por matrícula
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
  r := least(greatest(coalesce(p_raio, p.mob_raio, 35), 10), 300);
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

revoke all on function public.app_proj_programacao(text, bigint) from public, anon;
revoke all on function public.app_proj_programacao_set(text, bigint, jsonb, text) from public, anon;
revoke all on function public.app_proj_programacao_todas() from public, anon;
revoke all on function public.app_proj_mobsocial(text, bigint, int) from public, anon;
grant execute on function public.app_proj_programacao(text, bigint) to authenticated;
grant execute on function public.app_proj_programacao_set(text, bigint, jsonb, text) to authenticated;
grant execute on function public.app_proj_programacao_todas() to authenticated;
grant execute on function public.app_proj_mobsocial(text, bigint, int) to authenticated;
revoke all on function "13 - projetos_obra".proj_dia_util_antes(date, int) from public, anon;
revoke all on function "13 - projetos_obra".proj_prog_json("13 - projetos_obra".intervencao_programacao) from public, anon;
