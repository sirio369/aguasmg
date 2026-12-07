-- Piloto de rastreamento — app próprio "AcquaHub Rastreio" (2026-12-04, sw v554).
-- O app Android próprio (android/rastreio/) substitui o Traccar Client: volta sozinho e em silêncio depois de
-- reiniciar, guarda as posições quando a internet cai e reenvia em lote. Nada se configura no celular: o tempo
-- entre pulsos vem daqui (Gerenciar aparelhos), devolvido pelo rastreio-ingest a cada envio do app.
--  1) "22 - rastreio".config — 1 linha, intervalo_s (15 a 3600 s, padrão 60).
--  2) rastreio_config() — lida pela Edge Function (service_role).
--  3) app_rastreio_config() / app_rastreio_config_salvar(int) — tela Gerenciar (gate rastreio_pode()).
--  4) rastreio_ingest: ignora posição repetida (mesmo aparelho + mesma hora), porque a fila offline reenvia o
--     lote inteiro quando a resposta do servidor se perde.

create table if not exists "22 - rastreio".config (
  id           int primary key default 1 check (id = 1),
  intervalo_s  int not null default 60 check (intervalo_s between 15 and 3600),
  alterado_por uuid,
  alterado_em  timestamptz
);
insert into "22 - rastreio".config (id) values (1) on conflict (id) do nothing;
alter table "22 - rastreio".config enable row level security;
grant select, insert, update on "22 - rastreio".config to service_role;

create or replace function public.rastreio_config()
returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object('intervalo_s', intervalo_s) from "22 - rastreio".config where id = 1
$$;
revoke all on function public.rastreio_config() from public, anon, authenticated;
grant execute on function public.rastreio_config() to service_role;

create or replace function public.app_rastreio_config()
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare r jsonb;
begin
  if not public.rastreio_pode() then raise exception 'acesso negado'; end if;
  select jsonb_build_object('intervalo_s', c.intervalo_s, 'alterado_em', c.alterado_em,
                            'alterado_por', (select p.nome from public.perfil p where p.id = c.alterado_por))
    into r from "22 - rastreio".config c where c.id = 1;
  return r;
end $$;
revoke all on function public.app_rastreio_config() from public, anon;
grant execute on function public.app_rastreio_config() to authenticated;

create or replace function public.app_rastreio_config_salvar(p_intervalo_s int)
returns void language plpgsql security definer set search_path = public as $$
begin
  if not public.rastreio_pode() then raise exception 'acesso negado'; end if;
  if p_intervalo_s is null or p_intervalo_s not between 15 and 3600 then
    raise exception 'O tempo entre pulsos vai de 15 s a 60 min.';
  end if;
  update "22 - rastreio".config set intervalo_s = p_intervalo_s, alterado_por = auth.uid(), alterado_em = now() where id = 1;
end $$;
revoke all on function public.app_rastreio_config_salvar(int) from public, anon;
grant execute on function public.app_rastreio_config_salvar(int) to authenticated;

-- Igual à versão de docs/migracao_rastreio_piloto.sql + o "if not exists" da posição repetida.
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
    if exists (select 1 from "22 - rastreio".posicao where aparelho = v_id and ts = v_ts) then continue; end if;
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
