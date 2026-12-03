-- Piloto de rastreamento das equipes em campo (2026-12-03) — card "Piloto" em 🚧 Em desenvolvimento.
-- O app Traccar Client (celular corporativo) envia a posição a cada ~5 min para a Edge Function `rastreio-ingest`
-- (verify_jwt=false; aceita o formato OsmAnd por query string e o JSON do Traccar Client novo). A função grava
-- pela RPC rastreio_ingest (só service_role). A tela lê por app_rastreio_mapa e nomeia aparelhos por
-- app_rastreio_aparelho_salvar — gate = admin ou perfil.dev_acesso (mesmo da Vitrine).
-- Aparelho desconhecido entra sozinho como "novo" (sem nome, ativo=false) para a gestão nomear na tela.
-- Histórico guardado por 90 dias (pg_cron diário).

create schema if not exists "22 - rastreio";
grant usage on schema "22 - rastreio" to service_role;

create table if not exists "22 - rastreio".aparelho (
  id          text primary key,                 -- "Identificador do dispositivo" do Traccar Client
  nome        text,                             -- equipe (ex.: "Pesquisa 03 — Contagem")
  za          text check (za in ('ZA1004','ZA0200')),
  ativo       boolean not null default false,   -- false = aparelho novo, ainda não nomeado
  obs         text,
  criado_em   timestamptz not null default now(),
  visto_em    timestamptz,
  alterado_por uuid,
  alterado_em timestamptz
);

create table if not exists "22 - rastreio".posicao (
  id           bigserial primary key,
  aparelho     text not null references "22 - rastreio".aparelho(id) on update cascade on delete cascade,
  ts           timestamptz not null,           -- hora do GPS no aparelho
  recebido_em  timestamptz not null default now(),
  lat          double precision not null,
  lon          double precision not null,
  precisao_m   real,
  vel_kmh      real,
  rumo         real,
  altitude     real,
  bateria      real,                            -- 0–100
  carregando   boolean,
  em_movimento boolean,
  evento       text
);
create index if not exists posicao_aparelho_ts on "22 - rastreio".posicao (aparelho, ts desc);
create index if not exists posicao_ts on "22 - rastreio".posicao (ts);

alter table "22 - rastreio".aparelho enable row level security;
alter table "22 - rastreio".posicao  enable row level security;
grant select, insert, update, delete on "22 - rastreio".aparelho, "22 - rastreio".posicao to service_role;
grant usage, select on sequence "22 - rastreio".posicao_id_seq to service_role;

-- Gravação (chamada só pela Edge Function, com service role). p = lista de posições já normalizadas:
-- [{aparelho, ts, lat, lon, precisao_m, vel_kmh, rumo, altitude, bateria, carregando, em_movimento, evento}]
create or replace function public.rastreio_ingest(p jsonb)
returns int language plpgsql security definer set search_path = public as $$
declare r jsonb; n int := 0; v_id text; v_ts timestamptz;
begin
  if jsonb_typeof(p) <> 'array' then p := jsonb_build_array(p); end if;
  for r in select * from jsonb_array_elements(p) loop
    v_id := left(btrim(r->>'aparelho'), 64);
    if v_id is null or v_id = '' or (r->>'lat') is null or (r->>'lon') is null then continue; end if;
    if (r->>'lat')::float8 not between -90 and 90 or (r->>'lon')::float8 not between -180 and 180
       or ((r->>'lat')::float8 = 0 and (r->>'lon')::float8 = 0) then continue; end if;
    v_ts := coalesce((r->>'ts')::timestamptz, now());
    if v_ts > now() + interval '10 minutes' then v_ts := now(); end if;
    insert into "22 - rastreio".aparelho (id, visto_em) values (v_id, now())
      on conflict (id) do update set visto_em = now();
    insert into "22 - rastreio".posicao (aparelho, ts, lat, lon, precisao_m, vel_kmh, rumo, altitude, bateria, carregando, em_movimento, evento)
    values (v_id, v_ts, (r->>'lat')::float8, (r->>'lon')::float8, (r->>'precisao_m')::real, (r->>'vel_kmh')::real,
            (r->>'rumo')::real, (r->>'altitude')::real, (r->>'bateria')::real, (r->>'carregando')::boolean,
            (r->>'em_movimento')::boolean, left(r->>'evento', 40));
    n := n + 1;
  end loop;
  return n;
end $$;
revoke all on function public.rastreio_ingest(jsonb) from public, anon, authenticated;
grant execute on function public.rastreio_ingest(jsonb) to service_role;

create or replace function public.rastreio_pode() returns boolean language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.perfil where id = auth.uid() and (funcao = 'admin' or coalesce(dev_acesso, false)));
$$;
revoke all on function public.rastreio_pode() from public, anon;
grant execute on function public.rastreio_pode() to authenticated;

-- Tela: aparelhos (com a última posição) + trajeto do dia (hoje em America/Sao_Paulo) de cada um.
create or replace function public.app_rastreio_mapa(p_dia date default null)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare v_dia date := coalesce(p_dia, (now() at time zone 'America/Sao_Paulo')::date);
begin
  if auth.uid() is null then raise exception 'nao autenticado'; end if;
  if not public.rastreio_pode() then raise exception 'sem permissão'; end if;
  return jsonb_build_object(
    'agora', now(), 'dia', v_dia,
    'aparelhos', coalesce((
      select jsonb_agg(jsonb_build_object(
        'id', a.id, 'nome', a.nome, 'za', a.za, 'ativo', a.ativo, 'obs', a.obs, 'criado_em', a.criado_em, 'visto_em', a.visto_em,
        'ult', (select jsonb_build_object('ts', u.ts, 'lat', u.lat, 'lon', u.lon, 'precisao_m', u.precisao_m, 'vel_kmh', u.vel_kmh,
                                          'bateria', u.bateria, 'carregando', u.carregando, 'em_movimento', u.em_movimento)
                  from "22 - rastreio".posicao u where u.aparelho = a.id order by u.ts desc limit 1),
        'traj', (select coalesce(jsonb_agg(jsonb_build_array(round(t.lat::numeric, 6), round(t.lon::numeric, 6), to_char(t.ts at time zone 'America/Sao_Paulo', 'HH24:MI')) order by t.ts), '[]'::jsonb)
                   from "22 - rastreio".posicao t
                  where t.aparelho = a.id and (t.ts at time zone 'America/Sao_Paulo')::date = v_dia
                    and coalesce(t.precisao_m, 0) <= 150)
      ) order by a.ativo desc, a.nome nulls last, a.id)
      from "22 - rastreio".aparelho a), '[]'::jsonb));
end $$;
revoke all on function public.app_rastreio_mapa(date) from public, anon;
grant execute on function public.app_rastreio_mapa(date) to authenticated;

-- Nomear / ativar / desativar / excluir aparelho.
create or replace function public.app_rastreio_aparelho_salvar(p_id text, p_nome text, p_za text, p_ativo boolean, p_obs text default null, p_excluir boolean default false)
returns void language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is null then raise exception 'nao autenticado'; end if;
  if not public.rastreio_pode() then raise exception 'sem permissão'; end if;
  if coalesce(p_excluir, false) then delete from "22 - rastreio".aparelho where id = p_id; return; end if;
  if coalesce(p_ativo, false) and nullif(btrim(p_nome), '') is null then raise exception 'Dê um nome à equipe antes de ativar'; end if;
  update "22 - rastreio".aparelho
     set nome = nullif(btrim(p_nome), ''), za = nullif(p_za, ''), ativo = coalesce(p_ativo, false), obs = nullif(btrim(p_obs), ''),
         alterado_por = auth.uid(), alterado_em = now()
   where id = p_id;
  if not found then raise exception 'Aparelho não encontrado'; end if;
end $$;
revoke all on function public.app_rastreio_aparelho_salvar(text, text, text, boolean, text, boolean) from public, anon;
grant execute on function public.app_rastreio_aparelho_salvar(text, text, text, boolean, text, boolean) to authenticated;

-- Retenção: apaga posições com mais de 90 dias, todo dia às 03:15 (UTC).
select cron.schedule('rastreio_retencao_90d', '15 3 * * *',
  $c$delete from "22 - rastreio".posicao where ts < now() - interval '90 days'$c$);
