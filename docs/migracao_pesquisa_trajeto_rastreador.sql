-- =====================================================================================================
-- Pesquisa de vazamento: trajeto pelo rastreador (2026-12-07) — tela própria `pesquisa_rt` (🚧 Em desenvolvimento)
-- Iniciar e atual exigem admin/dev_acesso enquanto estiver em desenvolvimento.
--
-- "▶ Iniciar trajeto" na tela Pesquisa abre um TRAJETO (pesquisa_rota) ligado ao celular rastreado da
-- pessoa ("22 - rastreio".aparelho.perfil_id = auth.uid()). Enquanto o trajeto está aberto:
--   * rastreio_app_sync devolve intervalo_s = 10 ao app (o app 1.3 aceita; o 1.2 segue no tempo dele);
--   * cada envio do app copia as posições novas para pesquisa_rota_ponto (permanente; a posicao só
--     guarda 48 h).
-- "⏹ Finalizar trajeto" fecha a janela e GERA os trechos: o percurso é limpo (precisão > 30 m fora,
-- pedaço a mais de 10 km/h = deslocamento de carro, fora), simplificado (Douglas-Peucker 4 m) e cada
-- trecho reto vira uma linha em pesquisa_trecho (rota_id preenchido) — o MESMO dado do traçado manual,
-- então o cruzamento com a programação (trg_pp_cruzar → pp_recompute), Acompanhamento, Relatório
-- diário, RDO e BI seguem sem mudança.
-- Posição que chega atrasada (celular sem internet) dentro da janela de um trajeto já finalizado
-- (≤ 48 h) refaz os trechos daquele trajeto no próximo envio do app.
-- Trajeto esquecido aberto fecha sozinho (job a cada 10 min): parado há 45 min, sem posição há 3 h
-- ou aberto há mais de 10 h.
-- =====================================================================================================

create table if not exists "8 - coleta_campo".pesquisa_rota (
  id            uuid primary key,
  perfil_id     uuid not null references public.perfil(id),
  usuario       text,
  aparelho      text not null,
  status        text not null default 'em_andamento' check (status in ('em_andamento','finalizada')),
  inicio_ts     timestamptz not null,
  fim_ts        timestamptz,
  encerrada     text check (encerrada in ('usuario','automatico')),
  encerrada_motivo text,
  ini_lat float8, ini_lon float8, ini_precisao numeric,
  fim_lat float8, fim_lon float8, fim_precisao numeric,
  n_pontos      int not null default 0,
  n_trechos     int not null default 0,
  km_andado     numeric not null default 0,   -- percurso inteiro (pontos válidos)
  km_pesquisa   numeric not null default 0,   -- soma dos trechos gerados (sem deslocamento de carro)
  geom          geometry(LineString, 31983),  -- percurso inteiro, para o mapa
  gerado_em     timestamptz,
  criado_em     timestamptz not null default now()
);
create unique index if not exists pesquisa_rota_uma_aberta on "8 - coleta_campo".pesquisa_rota (perfil_id)
  where status = 'em_andamento';
create index if not exists pesquisa_rota_aparelho on "8 - coleta_campo".pesquisa_rota (aparelho, status, fim_ts);
create index if not exists pesquisa_rota_perfil_ini on "8 - coleta_campo".pesquisa_rota (perfil_id, inicio_ts desc);

create table if not exists "8 - coleta_campo".pesquisa_rota_ponto (
  rota_id    uuid not null references "8 - coleta_campo".pesquisa_rota(id) on delete cascade,
  ts         timestamptz not null,
  lat        float8 not null,
  lon        float8 not null,
  precisao_m real,
  vel_kmh    real,
  origem     text not null default 'rastreador' check (origem in ('rastreador','app')),
  geom       geometry(Point, 31983) not null,
  primary key (rota_id, ts)
);

alter table "8 - coleta_campo".pesquisa_trecho add column if not exists rota_id uuid;
create index if not exists pesquisa_trecho_rota on "8 - coleta_campo".pesquisa_trecho (rota_id) where rota_id is not null;

-- app-only (o rastro da pessoa é dado pessoal): RLS sem policy, só via funções definer
alter table "8 - coleta_campo".pesquisa_rota enable row level security;
alter table "8 - coleta_campo".pesquisa_rota_ponto enable row level security;
revoke all on "8 - coleta_campo".pesquisa_rota, "8 - coleta_campo".pesquisa_rota_ponto
  from public, anon, authenticated, gis_visualizacao, gis_editor;

-- ---------------------------------------------------------------------------------------------------
-- Copia as posições do rastreador que caem na janela do trajeto (idempotente)
create or replace function "8 - coleta_campo".pesquisa_rota_copiar(p_rota uuid)
returns int language plpgsql security definer set search_path to 'public' as $$
declare n int;
begin
  insert into "8 - coleta_campo".pesquisa_rota_ponto (rota_id, ts, lat, lon, precisao_m, vel_kmh, origem, geom)
  select r.id, p.ts, p.lat, p.lon, p.precisao_m, p.vel_kmh, 'rastreador',
         st_transform(st_setsrid(st_makepoint(p.lon, p.lat), 4326), 31983)
    from "8 - coleta_campo".pesquisa_rota r
    join "22 - rastreio".posicao p
      on p.aparelho = r.aparelho
     and p.ts >= r.inicio_ts
     and p.ts <= coalesce(r.fim_ts, now() + interval '10 minutes')
   where r.id = p_rota
     and coalesce(p.evento, '') <> 'posicao_antiga'
  on conflict (rota_id, ts) do nothing;
  get diagnostics n = row_count;
  return n;
end $$;

-- ---------------------------------------------------------------------------------------------------
-- Gera (ou refaz) os trechos retos do trajeto em pesquisa_trecho
create or replace function "8 - coleta_campo".pesquisa_rota_gerar(p_rota uuid)
returns jsonb language plpgsql security definer set search_path to 'public', 'extensions' as $$
declare
  r "8 - coleta_campo".pesquisa_rota%rowtype; p record;
  v_prec  constant real    := 30;    -- precisão máxima aceita (m)
  v_vmax  constant numeric := 2.8;   -- acima disso (≈10 km/h) é deslocamento, não pesquisa
  v_gap   constant numeric := 300;   -- mais de 5 min sem posição quebra o percurso
  v_simp  constant numeric := 4;     -- tolerância da simplificação (m)
  g_run geometry[] := '{}'; t_run timestamptz[] := '{}';
  g_all geometry[] := '{}';
  g0 geometry; t0 timestamptz; d numeric; dt numeric;
  n_tr int := 0; n_pt int := 0;
begin
  select * into r from "8 - coleta_campo".pesquisa_rota where id = p_rota for update;
  if not found then return null; end if;
  perform "8 - coleta_campo".pesquisa_rota_copiar(p_rota);

  delete from "8 - coleta_campo".pesquisa_trecho where rota_id = p_rota;

  for p in
    select ts, geom from "8 - coleta_campo".pesquisa_rota_ponto
     where rota_id = p_rota
       and (precisao_m is null or precisao_m <= v_prec)
       and ts >= r.inicio_ts and ts <= coalesce(r.fim_ts, now())
     order by ts
  loop
    n_pt := n_pt + 1;
    g_all := g_all || p.geom;
    if g0 is not null then
      d  := st_distance(g0, p.geom);
      dt := extract(epoch from p.ts - t0);
      if dt <= 0 or dt > v_gap or d / dt > v_vmax then
        n_tr := n_tr + "8 - coleta_campo".pesquisa_rota_trechos(r, g_run, t_run, v_simp);
        g_run := '{}'; t_run := '{}';
      end if;
    end if;
    g_run := g_run || p.geom; t_run := t_run || p.ts;
    g0 := p.geom; t0 := p.ts;
  end loop;
  n_tr := n_tr + "8 - coleta_campo".pesquisa_rota_trechos(r, g_run, t_run, v_simp);

  update "8 - coleta_campo".pesquisa_rota
     set n_pontos  = n_pt,
         n_trechos = n_tr,
         geom      = case when array_length(g_all, 1) >= 2 then st_makeline(g_all) end,
         km_andado = case when array_length(g_all, 1) >= 2 then round((st_length(st_makeline(g_all)) / 1000)::numeric, 3) else 0 end,
         km_pesquisa = coalesce((select round(sum(comprimento_m) / 1000, 3) from "8 - coleta_campo".pesquisa_trecho where rota_id = p_rota), 0),
         gerado_em = now()
   where id = p_rota;
  return (select jsonb_build_object('n_pontos', n_pontos, 'n_trechos', n_trechos, 'km_andado', km_andado,
                                    'km_pesquisa', km_pesquisa)
            from "8 - coleta_campo".pesquisa_rota where id = p_rota);
end $$;

-- Um pedaço contínuo do percurso → simplifica → 1 pesquisa_trecho por par de vértices
create or replace function "8 - coleta_campo".pesquisa_rota_trechos(r "8 - coleta_campo".pesquisa_rota,
  g geometry[], t timestamptz[], p_simp numeric)
returns int language plpgsql security definer set search_path to 'public', 'extensions' as $$
declare
  simp geometry; i int; j int := 1; k int; n int := 0;
  ts_v timestamptz[] := '{}'; v geometry; a geometry; b geometry;
begin
  if coalesce(array_length(g, 1), 0) < 2 then return 0; end if;
  simp := st_simplifypreservetopology(st_makeline(g), p_simp);
  if simp is null or st_geometrytype(simp) <> 'ST_LineString' then return 0; end if;
  -- hora de cada vértice que sobrou: procura o ponto original, sempre andando para a frente
  for i in 1 .. st_npoints(simp) loop
    v := st_pointn(simp, i);
    k := j;
    while k <= array_length(g, 1) and st_distance(g[k], v) > 0.01 loop k := k + 1; end loop;
    if k > array_length(g, 1) then k := j; end if;
    ts_v := ts_v || t[k]; j := k;
  end loop;
  for i in 1 .. st_npoints(simp) - 1 loop
    a := st_pointn(simp, i); b := st_pointn(simp, i + 1);
    continue when st_distance(a, b) < 1;
    insert into "8 - coleta_campo".pesquisa_trecho
      (id, pesquisa_id, consorcio, usuario, inicio_ts, fim_ts, ini_lat, ini_lon, fim_lat, fim_lon,
       dispositivo, geom, rota_id)
    values (gen_random_uuid(), r.id, null, r.usuario,
            ts_v[i] at time zone 'America/Sao_Paulo', ts_v[i + 1] at time zone 'America/Sao_Paulo',
            st_y(st_transform(a, 4326)), st_x(st_transform(a, 4326)),
            st_y(st_transform(b, 4326)), st_x(st_transform(b, 4326)),
            left('rastreio ' || r.aparelho, 60), st_makeline(a, b), r.id);
    n := n + 1;
  end loop;
  return n;
end $$;

-- ---------------------------------------------------------------------------------------------------
-- Fecha um trajeto (usuário ou automático) e gera os trechos
create or replace function "8 - coleta_campo".pesquisa_rota_fechar(p_rota uuid, p_fim timestamptz,
  p_por text, p_motivo text default null, p_lat float8 default null, p_lon float8 default null,
  p_precisao numeric default null)
returns jsonb language plpgsql security definer set search_path to 'public', 'extensions' as $$
begin
  update "8 - coleta_campo".pesquisa_rota
     set status = 'finalizada', fim_ts = greatest(p_fim, inicio_ts), encerrada = p_por, encerrada_motivo = p_motivo,
         fim_lat = p_lat, fim_lon = p_lon, fim_precisao = p_precisao
   where id = p_rota and status = 'em_andamento';
  if not found then return null; end if;
  if p_lat is not null and p_lon is not null then
    insert into "8 - coleta_campo".pesquisa_rota_ponto (rota_id, ts, lat, lon, precisao_m, origem, geom)
    select p_rota, fim_ts, p_lat, p_lon, p_precisao, 'app',
           st_transform(st_setsrid(st_makepoint(p_lon, p_lat), 4326), 31983)
      from "8 - coleta_campo".pesquisa_rota where id = p_rota
    on conflict (rota_id, ts) do nothing;
  end if;
  return "8 - coleta_campo".pesquisa_rota_gerar(p_rota);
end $$;

-- ---------------------------------------------------------------------------------------------------
-- RPCs da tela Pesquisa
create or replace function public.app_pesquisa_rota_iniciar(p_id uuid, p_lat float8, p_lon float8,
  p_precisao numeric default null)
returns jsonb language plpgsql security definer set search_path to 'public', 'extensions' as $$
declare v_uid uuid := auth.uid(); v_ap record; v_rota record; v_user text;
begin
  if v_uid is null then raise exception 'nao autenticado'; end if;
  -- 🚧 em desenvolvimento: só admin/dev_acesso (tirar esta trava ao liberar para todos)
  if not exists (select 1 from public.perfil where id = v_uid and (funcao = 'admin' or coalesce(dev_acesso, false))) then
    raise exception 'sem permissão';
  end if;
  select * into v_rota from "8 - coleta_campo".pesquisa_rota where perfil_id = v_uid and status = 'em_andamento';
  if found then
    return jsonb_build_object('id', v_rota.id, 'ja_aberto', true, 'inicio', v_rota.inicio_ts);
  end if;
  select * into v_ap from "22 - rastreio".aparelho where perfil_id = v_uid and app_versao is not null;
  if not found then raise exception 'sem_rastreador'; end if;
  v_user := coalesce(auth.jwt() -> 'user_metadata' ->> 'full_name', auth.jwt() ->> 'email');
  insert into "8 - coleta_campo".pesquisa_rota (id, perfil_id, usuario, aparelho, inicio_ts, ini_lat, ini_lon, ini_precisao)
  values (p_id, v_uid, v_user, v_ap.id, now(), p_lat, p_lon, p_precisao);
  if p_lat is not null and p_lon is not null then
    insert into "8 - coleta_campo".pesquisa_rota_ponto (rota_id, ts, lat, lon, precisao_m, origem, geom)
    values (p_id, now(), p_lat, p_lon, p_precisao, 'app',
            st_transform(st_setsrid(st_makepoint(p_lon, p_lat), 4326), 31983));
  end if;
  insert into "22 - rastreio".evento (aparelho, ts, origem, tipo, detalhe, perfil_id)
  values (v_ap.id, now(), 'acquahub', 'pesquisa_iniciada', jsonb_build_object('rota', p_id), v_uid)
  on conflict do nothing;
  return jsonb_build_object('id', p_id, 'ja_aberto', false, 'inicio', now(), 'aparelho', v_ap.id,
                            'app_versao', v_ap.app_versao, 'intervalo_normal', v_ap.intervalo_s);
end $$;

create or replace function public.app_pesquisa_rota_finalizar(p_id uuid, p_lat float8 default null,
  p_lon float8 default null, p_precisao numeric default null)
returns jsonb language plpgsql security definer set search_path to 'public', 'extensions' as $$
declare v_uid uuid := auth.uid(); v_rota record; v_res jsonb;
begin
  if v_uid is null then raise exception 'nao autenticado'; end if;
  select * into v_rota from "8 - coleta_campo".pesquisa_rota where id = p_id and perfil_id = v_uid;
  if not found then raise exception 'trajeto nao encontrado'; end if;
  if v_rota.status <> 'em_andamento' then
    return jsonb_build_object('ja_finalizado', true, 'n_trechos', v_rota.n_trechos, 'km_pesquisa', v_rota.km_pesquisa,
                              'km_andado', v_rota.km_andado, 'n_pontos', v_rota.n_pontos);
  end if;
  v_res := "8 - coleta_campo".pesquisa_rota_fechar(p_id, now(), 'usuario', null, p_lat, p_lon, p_precisao);
  insert into "22 - rastreio".evento (aparelho, ts, origem, tipo, detalhe, perfil_id)
  values (v_rota.aparelho, now(), 'acquahub', 'pesquisa_finalizada', jsonb_build_object('rota', p_id) || coalesce(v_res, '{}'), v_uid)
  on conflict do nothing;
  return v_res;
end $$;

-- Estado da tela: tem rastreador? trajeto aberto (com os pontos)? trajetos de hoje (trechos gerados)
create or replace function public.app_pesquisa_rota_atual()
returns jsonb language plpgsql security definer set search_path to 'public', 'extensions' as $$
declare v_uid uuid := auth.uid(); v_ap record; v_rota record; v_pts jsonb; v_hoje jsonb;
begin
  if v_uid is null then raise exception 'nao autenticado'; end if;
  if not exists (select 1 from public.perfil where id = v_uid and (funcao = 'admin' or coalesce(dev_acesso, false))) then
    raise exception 'sem permissão';
  end if;
  select id, app_versao, intervalo_s, visto_em into v_ap from "22 - rastreio".aparelho where perfil_id = v_uid;
  select * into v_rota from "8 - coleta_campo".pesquisa_rota where perfil_id = v_uid and status = 'em_andamento';
  if found then
    perform "8 - coleta_campo".pesquisa_rota_copiar(v_rota.id);
    select coalesce(jsonb_agg(jsonb_build_array(round(lat::numeric, 6), round(lon::numeric, 6),
                                                extract(epoch from ts)::bigint) order by ts), '[]')
      into v_pts
      from "8 - coleta_campo".pesquisa_rota_ponto
     where rota_id = v_rota.id and (precisao_m is null or precisao_m <= 30);
  end if;
  select jsonb_build_object('type', 'FeatureCollection', 'features', coalesce(jsonb_agg(jsonb_build_object(
           'type', 'Feature', 'geometry', st_asgeojson(st_transform(t.geom, 4326), 6)::jsonb,
           'properties', jsonb_build_object('rota', t.rota_id))), '[]'))
    into v_hoje
    from "8 - coleta_campo".pesquisa_trecho t
    join "8 - coleta_campo".pesquisa_rota pr on pr.id = t.rota_id
   where pr.perfil_id = v_uid and pr.status = 'finalizada'
     and pr.inicio_ts >= date_trunc('day', now() at time zone 'America/Sao_Paulo') at time zone 'America/Sao_Paulo';
  return jsonb_build_object(
    'rastreador', case when v_ap.id is not null and v_ap.app_versao is not null then jsonb_build_object(
                    'aparelho', v_ap.id, 'app_versao', v_ap.app_versao, 'intervalo_normal', v_ap.intervalo_s,
                    'visto_em', v_ap.visto_em) end,
    'rota', case when v_rota.id is not null then jsonb_build_object('id', v_rota.id, 'inicio', v_rota.inicio_ts) end,
    'pontos', coalesce(v_pts, '[]'::jsonb),
    'hoje', v_hoje);
end $$;

revoke all on function public.app_pesquisa_rota_iniciar(uuid, float8, float8, numeric),
                       public.app_pesquisa_rota_finalizar(uuid, float8, float8, numeric),
                       public.app_pesquisa_rota_atual() from public, anon;
grant execute on function public.app_pesquisa_rota_iniciar(uuid, float8, float8, numeric),
                          public.app_pesquisa_rota_finalizar(uuid, float8, float8, numeric),
                          public.app_pesquisa_rota_atual() to authenticated;
revoke all on function "8 - coleta_campo".pesquisa_rota_copiar(uuid),
                       "8 - coleta_campo".pesquisa_rota_gerar(uuid),
                       "8 - coleta_campo".pesquisa_rota_trechos("8 - coleta_campo".pesquisa_rota, geometry[], timestamptz[], numeric),
                       "8 - coleta_campo".pesquisa_rota_fechar(uuid, timestamptz, text, text, float8, float8, numeric)
  from public, anon, authenticated;

-- ---------------------------------------------------------------------------------------------------
-- Fechamento automático do trajeto esquecido (job a cada 10 min)
create or replace function "8 - coleta_campo".pesquisa_rota_auto_fechar()
returns int language plpgsql security definer set search_path to 'public', 'extensions' as $$
declare r record; v_ult record; v_parado timestamptz; n int := 0;
begin
  for r in select * from "8 - coleta_campo".pesquisa_rota where status = 'em_andamento' loop
    perform "8 - coleta_campo".pesquisa_rota_copiar(r.id);
    select ts, geom into v_ult from "8 - coleta_campo".pesquisa_rota_ponto
     where rota_id = r.id and (precisao_m is null or precisao_m <= 30) order by ts desc limit 1;
    if r.inicio_ts < now() - interval '10 hours' then
      perform "8 - coleta_campo".pesquisa_rota_fechar(r.id, coalesce(v_ult.ts, r.inicio_ts), 'automatico', 'aberto há mais de 10 h');
      n := n + 1;
    elsif coalesce(v_ult.ts, r.inicio_ts) < now() - interval '3 hours' then
      perform "8 - coleta_campo".pesquisa_rota_fechar(r.id, coalesce(v_ult.ts, r.inicio_ts), 'automatico', 'sem posição há 3 h');
      n := n + 1;
    elsif v_ult.ts is not null and r.inicio_ts < now() - interval '45 minutes' then
      -- parado: tudo dos últimos 45 min a menos de 40 m da última posição
      if not exists (select 1 from "8 - coleta_campo".pesquisa_rota_ponto
                      where rota_id = r.id and ts >= now() - interval '45 minutes'
                        and (precisao_m is null or precisao_m <= 30) and st_distance(geom, v_ult.geom) > 40)
         and exists (select 1 from "8 - coleta_campo".pesquisa_rota_ponto
                      where rota_id = r.id and ts <= now() - interval '40 minutes') then
        -- fim = quando ficou parado (1ª posição do trecho parado)
        select min(ts) into v_parado from "8 - coleta_campo".pesquisa_rota_ponto x
         where rota_id = r.id and (precisao_m is null or precisao_m <= 30)
           and ts > coalesce((select max(ts) from "8 - coleta_campo".pesquisa_rota_ponto
                               where rota_id = r.id and (precisao_m is null or precisao_m <= 30)
                                 and st_distance(geom, v_ult.geom) > 40), r.inicio_ts - interval '1 second');
        perform "8 - coleta_campo".pesquisa_rota_fechar(r.id, coalesce(v_parado, v_ult.ts), 'automatico', 'parado há 45 min');
        n := n + 1;
      end if;
    end if;
  end loop;
  return n;
end $$;
revoke all on function "8 - coleta_campo".pesquisa_rota_auto_fechar() from public, anon, authenticated;

select cron.unschedule('pesquisa_rota_auto_fechar') where exists (select 1 from cron.job where jobname = 'pesquisa_rota_auto_fechar');
select cron.schedule('pesquisa_rota_auto_fechar', '*/10 * * * *', $$select "8 - coleta_campo".pesquisa_rota_auto_fechar()$$);

-- ---------------------------------------------------------------------------------------------------
-- rastreio_app_sync: copia as posições do trajeto aberto, refaz trajeto finalizado que recebeu posição
-- atrasada e devolve 10 s enquanto houver trajeto aberto
create or replace function public.rastreio_app_sync(p_aparelho text, p_estado jsonb, p_eventos jsonb, p_versao text default null)
returns jsonb language plpgsql security definer set search_path to 'public' as $$
declare v_id text := left(btrim(p_aparelho), 64); v_perfil uuid; v_int int; e jsonb; r record; v_aberto boolean := false;
begin
  if v_id is null or v_id = '' then return null; end if;
  insert into "22 - rastreio".aparelho (id, visto_em) values (v_id, now())
    on conflict (id) do update set visto_em = now();
  if p_estado is not null and jsonb_typeof(p_estado) = 'object' then
    update "22 - rastreio".aparelho
       set estado = p_estado, estado_em = now(),
           modelo = coalesce(nullif(left(p_estado->>'modelo', 80), ''), modelo)
     where id = v_id;
  end if;
  update "22 - rastreio".aparelho
     set app_versao = coalesce(nullif(left(coalesce(p_estado->>'app_versao', p_versao), 20), ''), app_versao)
   where id = v_id;
  select perfil_id, intervalo_s into v_perfil, v_int from "22 - rastreio".aparelho where id = v_id;
  if p_eventos is not null and jsonb_typeof(p_eventos) = 'array' then
    for e in select * from jsonb_array_elements(p_eventos) limit 500 loop
      continue when nullif(e->>'tipo', '') is null;
      insert into "22 - rastreio".evento (aparelho, ts, origem, tipo, detalhe, perfil_id)
      values (v_id, least(coalesce((e->>'ts')::timestamptz, now()), now() + interval '10 minutes'), 'celular',
              left(e->>'tipo', 40), case when jsonb_typeof(e->'detalhe') = 'object' then e->'detalhe' end, v_perfil)
      on conflict (aparelho, ts, tipo) do nothing;
    end loop;
  end if;

  -- pesquisa de vazamento: trajeto aberto neste celular
  for r in select id from "8 - coleta_campo".pesquisa_rota where aparelho = v_id and status = 'em_andamento' loop
    perform "8 - coleta_campo".pesquisa_rota_copiar(r.id);
    v_aberto := true;
  end loop;
  -- posição atrasada dentro de um trajeto já finalizado (até 48 h): refaz os trechos
  for r in select pr.id from "8 - coleta_campo".pesquisa_rota pr
            where pr.aparelho = v_id and pr.status = 'finalizada' and pr.fim_ts > now() - interval '48 hours'
              and exists (select 1 from "22 - rastreio".posicao p
                           where p.aparelho = v_id and p.ts between pr.inicio_ts and pr.fim_ts
                             and p.recebido_em > pr.gerado_em
                             and coalesce(p.evento, '') <> 'posicao_antiga') loop
    perform "8 - coleta_campo".pesquisa_rota_gerar(r.id);
  end loop;

  return jsonb_build_object('intervalo_s', case when v_aberto then 10 else v_int end, 'pesquisa', v_aberto);
end $$;
revoke all on function public.rastreio_app_sync(text, jsonb, jsonb, text) from public, anon, authenticated;
