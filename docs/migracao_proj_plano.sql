-- Projetos › Obras › Plano de ataque: tarefas com responsável e data prevista, "Realizado / Não realizado" no campo,
-- reprogramação pelo gestor e cronograma. NÃO altera etapas, avanço nem % das intervenções. Pode ser rodado de novo.
-- As tarefas (nomes, endereços, datas) são carregadas à parte: o repositório é público.

create table if not exists "13 - projetos_obra".plano (
  id bigint generated always as identity primary key,
  nome text not null,
  ativo boolean not null default true,
  gestores uuid[] not null default '{}',          -- quem reprograma (além de admin)
  criado_em timestamptz not null default now()
);
create table if not exists "13 - projetos_obra".plano_equipe (
  plano_id bigint not null references "13 - projetos_obra".plano(id),
  nome text not null,                             -- como aparece na tela
  uid uuid,                                       -- login de quem responde (null = equipe sem login)
  primary key (plano_id, nome)
);
create table if not exists "13 - projetos_obra".plano_tarefa (
  id bigint generated always as identity primary key,
  plano_id bigint not null references "13 - projetos_obra".plano(id),
  linha text not null,                            -- origem na planilha (aba!linha)
  cidade text not null, ref text not null, codigo text,
  tipo text not null check (tipo in ('hidraulica','teste','pavimento')),
  acao text not null, servico text, solda text, dn text, local text, prior text, obs text,
  equipe text[] not null default '{}', apoio text,
  gid bigint, gids bigint[] not null default '{}', -- intervencoes_lineares: a da tarefa e todas as da rede (mapa)
  lat double precision, lon double precision,
  loc_prec text check (loc_prec in ('numero','esquina','rua','rede','ajustado')),
  prevista_orig date, prevista date,
  status text not null default 'pendente' check (status in ('pendente','feita','nao_feita')),
  feita_em date, motivo text, sugestao date, obs_exec text, fotos text[] not null default '{}',
  reg_por uuid, reg_nome text, reg_em timestamptz, reg_lat double precision, reg_lon double precision,
  unique (plano_id, linha, tipo)
);
create table if not exists "13 - projetos_obra".plano_evento (
  id bigint generated always as identity primary key,
  tarefa_id bigint not null references "13 - projetos_obra".plano_tarefa(id),
  acao text not null check (acao in ('feita','nao_feita','desfeita','reprogramada','local')),
  dados jsonb not null default '{}',
  op uuid unique,                                 -- evita duplicar o que a fila offline reenvia
  por uuid, por_nome text, em timestamptz not null default now()
);
create index if not exists plano_evento_tarefa on "13 - projetos_obra".plano_evento (tarefa_id, em desc);

alter table "13 - projetos_obra".plano        enable row level security;
alter table "13 - projetos_obra".plano_equipe enable row level security;
alter table "13 - projetos_obra".plano_tarefa enable row level security;
alter table "13 - projetos_obra".plano_evento enable row level security;
revoke all on "13 - projetos_obra".plano, "13 - projetos_obra".plano_equipe, "13 - projetos_obra".plano_tarefa, "13 - projetos_obra".plano_evento from public, anon, authenticated;

create or replace function "13 - projetos_obra".plano_gestor(p_plano bigint, p_uid uuid) returns boolean
 language sql stable security definer set search_path to 'public' as $f$
  select exists (select 1 from public.perfil p where p.id = p_uid and coalesce(p.ativo, true)
                 and (p.funcao = 'admin' or exists (select 1 from "13 - projetos_obra".plano x where x.id = p_plano and p_uid = any(x.gestores))));
$f$;
-- quem informa: responsáveis de obras, quem é dono de equipe no plano e o gestor
create or replace function "13 - projetos_obra".plano_pode(p_plano bigint, p_uid uuid) returns boolean
 language sql stable security definer set search_path to 'public' as $f$
  select "13 - projetos_obra".plano_gestor(p_plano, p_uid) or "13 - projetos_obra".proj_obras_pode(p_uid)
      or exists (select 1 from "13 - projetos_obra".plano_equipe e join public.perfil p on p.id = e.uid
                  where e.plano_id = p_plano and e.uid = p_uid and coalesce(p.ativo, true));
$f$;
create or replace function "13 - projetos_obra".plano_abre(p_id bigint, p_gestor boolean) returns "13 - projetos_obra".plano_tarefa
 language plpgsql security definer set search_path to 'public' as $f$
declare t "13 - projetos_obra".plano_tarefa;
begin
  if auth.uid() is null then raise exception 'nao autenticado'; end if;
  select * into t from "13 - projetos_obra".plano_tarefa where id = p_id for update;
  if not found then raise exception 'tarefa não encontrada — atualize a tela'; end if;
  if p_gestor and not "13 - projetos_obra".plano_gestor(t.plano_id, auth.uid()) then raise exception 'só o gestor do plano pode fazer isso'; end if;
  if not "13 - projetos_obra".plano_pode(t.plano_id, auth.uid()) then raise exception 'sem permissão no plano de ataque'; end if;
  return t;
end $f$;
create or replace function "13 - projetos_obra".plano_log(p_id bigint, p_acao text, p_dados jsonb, p_op uuid default null) returns void
 language sql security definer set search_path to 'public' as $f$
  insert into "13 - projetos_obra".plano_evento (tarefa_id, acao, dados, op, por, por_nome)
  values (p_id, p_acao, coalesce(p_dados, '{}'::jsonb), p_op, auth.uid(), (select coalesce(nome, email) from public.perfil where id = auth.uid()));
$f$;
create or replace function "13 - projetos_obra".plano_json(t "13 - projetos_obra".plano_tarefa) returns jsonb
 language sql stable security definer set search_path to 'public' as $f$
  select (to_jsonb(t) - 'plano_id' - 'linha' - 'reg_lat' - 'reg_lon' - 'reg_por') || jsonb_build_object('meu', t.reg_por = auth.uid(),
    'reprog', (select count(*) from "13 - projetos_obra".plano_evento e where e.tarefa_id = t.id and e.acao = 'reprogramada' and e.dados ? 'prevista'));
$f$;

-- tudo o que a tela usa: plano ativo, equipes, tarefas e o traçado das redes
create or replace function public.app_plano_listar() returns jsonb
 language plpgsql stable security definer set search_path to 'public', 'extensions' as $f$
declare p "13 - projetos_obra".plano;
begin
  if auth.uid() is null then raise exception 'nao autenticado'; end if;
  select * into p from "13 - projetos_obra".plano where ativo order by id desc limit 1;
  if not found then return jsonb_build_object('plano', null); end if;
  return jsonb_build_object('plano', jsonb_build_object('id', p.id, 'nome', p.nome),
    'gestor', "13 - projetos_obra".plano_gestor(p.id, auth.uid()), 'pode', "13 - projetos_obra".plano_pode(p.id, auth.uid()),
    'equipes', coalesce((select jsonb_agg(jsonb_build_object('nome', e.nome, 'eu', e.uid = auth.uid(), 'completo', f.nome) order by e.nome)
        from "13 - projetos_obra".plano_equipe e left join public.perfil f on f.id = e.uid where e.plano_id = p.id), '[]'::jsonb),
    'tarefas', coalesce((select jsonb_agg("13 - projetos_obra".plano_json(t) order by t.id) from "13 - projetos_obra".plano_tarefa t where t.plano_id = p.id), '[]'::jsonb),
    'redes', coalesce((select jsonb_object_agg(i.gid, st_asgeojson(st_transform(st_simplifypreservetopology(i.geom, 1), 4326), 6)::jsonb)
        from "7 - setorizacao".intervencoes_lineares i
       where i.geom is not null and i.gid in (select unnest(t.gids) from "13 - projetos_obra".plano_tarefa t where t.plano_id = p.id)), '{}'::jsonb));
end $f$;

-- Realizado / Não realizado. p_quando = hora do toque no aparelho (a fila offline pode chegar depois).
create or replace function public.app_plano_informar(p_id bigint, p_feita boolean, p_op uuid, p_quando timestamptz default now(), p_data date default null,
   p_motivo text default null, p_sugestao date default null, p_obs text default null, p_fotos text[] default '{}',
   p_lat double precision default null, p_lon double precision default null) returns jsonb
 language plpgsql security definer set search_path to 'public' as $f$
declare t "13 - projetos_obra".plano_tarefa; v_hoje date := (now() at time zone 'America/Sao_Paulo')::date; v_q timestamptz := least(coalesce(p_quando, now()), now());
        v_d jsonb; v_aplica boolean;
begin
  t := "13 - projetos_obra".plano_abre(p_id, false);
  if p_op is null then raise exception 'operação sem identificação'; end if;
  if exists (select 1 from "13 - projetos_obra".plano_evento where op = p_op) then return "13 - projetos_obra".plano_json(t); end if;
  if p_feita is null then raise exception 'informe se foi realizado'; end if;
  if coalesce(array_length(p_fotos, 1), 0) > 5 then raise exception 'até 5 fotos'; end if;
  if p_feita then
    if t.status = 'feita' then raise exception 'tarefa já informada como realizada por %', coalesce(t.reg_nome, 'outra pessoa'); end if;
    if coalesce(p_data, v_hoje) > v_hoje then raise exception 'a data não pode estar no futuro'; end if;
  else
    if nullif(btrim(p_motivo), '') is null then raise exception 'informe o motivo'; end if;
    if p_sugestao < (v_q at time zone 'America/Sao_Paulo')::date then raise exception 'a nova data sugerida já passou'; end if;
  end if;
  -- "não realizado" que chegou atrasado da fila não desfaz o que já foi feito ou reprogramado depois dele
  v_aplica := p_feita or not exists (select 1 from "13 - projetos_obra".plano_evento e where e.tarefa_id = p_id and e.em > v_q and e.acao in ('feita', 'reprogramada'));
  if v_aplica and not p_feita and t.status = 'feita' then raise exception 'tarefa já informada como realizada por %', coalesce(t.reg_nome, 'outra pessoa'); end if;
  v_d := jsonb_strip_nulls(jsonb_build_object('data', case when p_feita then coalesce(p_data, v_hoje) end, 'motivo', nullif(btrim(p_motivo), ''), 'sugestao', p_sugestao,
         'obs', nullif(btrim(p_obs), ''), 'fotos', case when coalesce(array_length(p_fotos, 1), 0) > 0 then to_jsonb(p_fotos) end, 'lat', p_lat, 'lon', p_lon, 'quando', v_q,
         'atrasado', case when not v_aplica then true end));
  perform "13 - projetos_obra".plano_log(p_id, case when p_feita then 'feita' else 'nao_feita' end, v_d, p_op);
  if v_aplica then
    update "13 - projetos_obra".plano_tarefa set status = case when p_feita then 'feita' else 'nao_feita' end,
           feita_em = case when p_feita then coalesce(p_data, v_hoje) end, motivo = case when not p_feita then btrim(p_motivo) end,
           sugestao = case when not p_feita then p_sugestao end, obs_exec = nullif(btrim(p_obs), ''), fotos = coalesce(p_fotos, '{}'),
           reg_por = auth.uid(), reg_nome = (select coalesce(nome, email) from public.perfil where id = auth.uid()), reg_em = v_q, reg_lat = p_lat, reg_lon = p_lon
     where id = p_id returning * into t;
  end if;
  return "13 - projetos_obra".plano_json(t);
end $f$;

-- volta para pendente: quem informou ou o gestor. O registro desfeito fica no histórico.
create or replace function public.app_plano_desfazer(p_id bigint) returns jsonb
 language plpgsql security definer set search_path to 'public' as $f$
declare t "13 - projetos_obra".plano_tarefa;
begin
  t := "13 - projetos_obra".plano_abre(p_id, false);
  if t.status = 'pendente' then return "13 - projetos_obra".plano_json(t); end if;
  if t.reg_por is distinct from auth.uid() and not "13 - projetos_obra".plano_gestor(t.plano_id, auth.uid()) then raise exception 'só quem informou ou o gestor do plano pode desfazer'; end if;
  perform "13 - projetos_obra".plano_log(p_id, 'desfeita', jsonb_strip_nulls(jsonb_build_object('status', t.status, 'feita_em', t.feita_em, 'motivo', t.motivo, 'por', t.reg_nome)));
  update "13 - projetos_obra".plano_tarefa set status = 'pendente', feita_em = null, motivo = null, sugestao = null, obs_exec = null, fotos = '{}',
         reg_por = null, reg_nome = null, reg_em = null, reg_lat = null, reg_lon = null where id = p_id returning * into t;
  return "13 - projetos_obra".plano_json(t);
end $f$;

-- gestor: nova data e/ou equipe para uma ou várias tarefas. A data original fica guardada. Tarefa realizada não muda.
create or replace function public.app_plano_reprogramar(p_ids bigint[], p_data date default null, p_equipe text[] default null, p_motivo text default null) returns jsonb
 language plpgsql security definer set search_path to 'public' as $f$
declare t "13 - projetos_obra".plano_tarefa; n "13 - projetos_obra".plano_tarefa; v_id bigint; v_d jsonb; v_out jsonb := '[]';
begin
  if coalesce(array_length(p_ids, 1), 0) = 0 then raise exception 'nenhuma tarefa escolhida'; end if;
  if p_data is null and p_equipe is null then raise exception 'informe a nova data ou a equipe'; end if;
  if p_data < (now() at time zone 'America/Sao_Paulo')::date then raise exception 'a nova data já passou'; end if;
  for v_id in select distinct unnest(p_ids) order by 1 loop
    t := "13 - projetos_obra".plano_abre(v_id, true);
    if t.status = 'feita' then raise exception 'a tarefa % · % já foi realizada', t.ref, t.acao; end if;
    if p_equipe is not null and exists (select 1 from unnest(p_equipe) e where e not in (select nome from "13 - projetos_obra".plano_equipe where plano_id = t.plano_id)) then
      raise exception 'equipe não cadastrada no plano'; end if;
    update "13 - projetos_obra".plano_tarefa set prevista = coalesce(p_data, prevista), prevista_orig = coalesce(prevista_orig, p_data), equipe = coalesce(p_equipe, equipe),
           status = case when p_data is not null then 'pendente' else status end, motivo = case when p_data is null then motivo end, sugestao = case when p_data is null then sugestao end
     where id = v_id returning * into n;
    v_d := '{}';
    if n.prevista is distinct from t.prevista then v_d := v_d || jsonb_build_object(case when t.prevista is null then 'definida' else 'prevista' end, jsonb_build_array(t.prevista, n.prevista)); end if;
    if n.equipe is distinct from t.equipe then v_d := v_d || jsonb_build_object('equipe', jsonb_build_array(t.equipe, n.equipe)); end if;
    if t.status = 'nao_feita' and n.status = 'pendente' then v_d := v_d || jsonb_strip_nulls(jsonb_build_object('nao_realizado', t.motivo)); end if;
    if v_d <> '{}'::jsonb then
      if nullif(btrim(p_motivo), '') is not null then v_d := v_d || jsonb_build_object('motivo', btrim(p_motivo)); end if;
      perform "13 - projetos_obra".plano_log(v_id, 'reprogramada', v_d);
    end if;
    v_out := v_out || "13 - projetos_obra".plano_json(n);
  end loop;
  return v_out;
end $f$;

-- gestor: corrige no mapa o ponto da tarefa
create or replace function public.app_plano_local(p_id bigint, p_lat double precision, p_lon double precision) returns jsonb
 language plpgsql security definer set search_path to 'public' as $f$
declare t "13 - projetos_obra".plano_tarefa;
begin
  t := "13 - projetos_obra".plano_abre(p_id, true);
  if p_lat is null or p_lon is null or p_lat not between -20.5 and -19.5 or p_lon not between -44.6 and -43.6 then raise exception 'ponto fora da área da obra'; end if;
  perform "13 - projetos_obra".plano_log(p_id, 'local', jsonb_build_object('de', jsonb_build_array(t.lat, t.lon, t.loc_prec), 'para', jsonb_build_array(p_lat, p_lon)));
  update "13 - projetos_obra".plano_tarefa set lat = p_lat, lon = p_lon, loc_prec = 'ajustado' where id = p_id returning * into t;
  return "13 - projetos_obra".plano_json(t);
end $f$;

create or replace function public.app_plano_hist(p_id bigint) returns jsonb
 language plpgsql stable security definer set search_path to 'public' as $f$
begin
  if auth.uid() is null then raise exception 'nao autenticado'; end if;
  return coalesce((select jsonb_agg(jsonb_build_object('acao', e.acao, 'dados', e.dados, 'por', e.por_nome, 'em', e.em) order by e.em desc, e.id desc)
    from "13 - projetos_obra".plano_evento e where e.tarefa_id = p_id), '[]'::jsonb);
end $f$;

revoke all on function "13 - projetos_obra".plano_gestor(bigint, uuid), "13 - projetos_obra".plano_pode(bigint, uuid), "13 - projetos_obra".plano_abre(bigint, boolean),
  "13 - projetos_obra".plano_log(bigint, text, jsonb, uuid), "13 - projetos_obra".plano_json("13 - projetos_obra".plano_tarefa) from public, anon, authenticated;
revoke all on function public.app_plano_listar(), public.app_plano_informar(bigint, boolean, uuid, timestamptz, date, text, date, text, text[], double precision, double precision),
  public.app_plano_desfazer(bigint), public.app_plano_reprogramar(bigint[], date, text[], text), public.app_plano_local(bigint, double precision, double precision),
  public.app_plano_hist(bigint) from public, anon;
grant execute on function public.app_plano_listar(), public.app_plano_informar(bigint, boolean, uuid, timestamptz, date, text, date, text, text[], double precision, double precision),
  public.app_plano_desfazer(bigint), public.app_plano_reprogramar(bigint[], date, text[], text), public.app_plano_local(bigint, double precision, double precision),
  public.app_plano_hist(bigint) to authenticated;
