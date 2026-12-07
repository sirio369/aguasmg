-- Piloto de rastreamento — intervalo por aparelho, estado do celular e histórico por aparelho (2026-12-07, sw v555).
--  1) Tempo entre pulsos POR APARELHO: "22 - rastreio".aparelho.intervalo_s (15–3600 s). Aparelho novo nasce com 60 s
--     só para começar a enviar; a gestão define o de cada um no Gerenciar. Sai a configuração única da v554
--     ("22 - rastreio".config, rastreio_config(), app_rastreio_config(), app_rastreio_config_salvar()).
--  2) Estado do celular (app AcquaHub Rastreio 1.2): aparelho.estado (último retrato: localização, GPS, dados móveis,
--     Wi-Fi, modo avião, economia de energia, permissões, bateria…), estado_em, modelo, app_versao.
--  3) "22 - rastreio".evento: tudo o que acontece com cada celular, por data — do celular (ligou/desligou, localização
--     desligada, dados móveis desligados, sem internet…) e do AcquaHub (vinculado, desvinculado, intervalo alterado).
--     Fica guardado mesmo depois que o aparelho é apagado (sem FK) e não entra na retenção de 48 h das posições.
--  4) rastreio_app_sync() (Edge Function, service_role), app_rastreio_intervalo_salvar(), app_rastreio_historico();
--     app_rastreio_mapa devolve os campos novos; vincular/desvincular gravam evento.

alter table "22 - rastreio".aparelho
  add column if not exists intervalo_s int not null default 60 check (intervalo_s between 15 and 3600),
  add column if not exists estado      jsonb,
  add column if not exists estado_em   timestamptz,
  add column if not exists modelo      text,
  add column if not exists app_versao  text;

-- quem já existe herda o valor que estava valendo para todos
do $$ begin
  if to_regclass('"22 - rastreio".config') is not null then
    update "22 - rastreio".aparelho set intervalo_s = (select intervalo_s from "22 - rastreio".config where id = 1);
  end if;
end $$;

create table if not exists "22 - rastreio".evento (
  id          bigserial primary key,
  aparelho    text not null,                 -- sem FK: o histórico fica mesmo se o aparelho for apagado
  ts          timestamptz not null,          -- quando aconteceu (relógio do celular ou do servidor)
  recebido_em timestamptz not null default now(),
  origem      text not null check (origem in ('celular','acquahub')),
  tipo        text not null,
  detalhe     jsonb,
  perfil_id   uuid,                          -- pessoa vinculada ao aparelho no momento
  autor       uuid                           -- quem fez (ações do AcquaHub)
);
create unique index if not exists evento_unico on "22 - rastreio".evento (aparelho, ts, tipo);
create index if not exists evento_aparelho_ts on "22 - rastreio".evento (aparelho, ts desc);
alter table "22 - rastreio".evento enable row level security;
grant select, insert, update, delete on "22 - rastreio".evento to service_role;
grant usage, select on sequence "22 - rastreio".evento_id_seq to service_role;

-- Chamada pela Edge Function a cada envio do app: grava o estado e os eventos e devolve a configuração do aparelho.
-- p_versao = header x-rastreio-app (o app 1.1 não manda retrato, mas assim a versão dele aparece no Gerenciar).
create or replace function public.rastreio_app_sync(p_aparelho text, p_estado jsonb, p_eventos jsonb, p_versao text default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_id text := left(btrim(p_aparelho), 64); v_perfil uuid; v_int int; e jsonb;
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
  return jsonb_build_object('intervalo_s', v_int);
end $$;
revoke all on function public.rastreio_app_sync(text, jsonb, jsonb, text) from public, anon, authenticated;
grant execute on function public.rastreio_app_sync(text, jsonb, jsonb, text) to service_role;

create or replace function public.app_rastreio_intervalo_salvar(p_aparelho text, p_intervalo_s int)
returns void language plpgsql security definer set search_path = public as $$
declare v_de int; v_perfil uuid;
begin
  if auth.uid() is null then raise exception 'nao autenticado'; end if;
  if not public.rastreio_pode() then raise exception 'sem permissão'; end if;
  if p_intervalo_s is null or p_intervalo_s not between 15 and 3600 then
    raise exception 'O tempo entre pulsos vai de 15 s a 60 min.';
  end if;
  select intervalo_s, perfil_id into v_de, v_perfil from "22 - rastreio".aparelho where id = p_aparelho for update;
  if not found then raise exception 'Aparelho não encontrado'; end if;
  if v_de = p_intervalo_s then return; end if;
  update "22 - rastreio".aparelho set intervalo_s = p_intervalo_s, alterado_por = auth.uid(), alterado_em = now() where id = p_aparelho;
  insert into "22 - rastreio".evento (aparelho, ts, origem, tipo, detalhe, perfil_id, autor)
  values (p_aparelho, clock_timestamp(), 'acquahub', 'intervalo_alterado', jsonb_build_object('de', v_de, 'para', p_intervalo_s), v_perfil, auth.uid());
end $$;
revoke all on function public.app_rastreio_intervalo_salvar(text, int) from public, anon;
grant execute on function public.app_rastreio_intervalo_salvar(text, int) to authenticated;

-- Vincular / desvincular: iguais aos de docs/migracao_rastreio_gestor_equipe.sql e migracao_rastreio_vinculo.sql + evento
create or replace function public.app_rastreio_vincular(p_aparelho text, p_perfil uuid, p_equipe text default null)
returns void language plpgsql security definer set search_path = public as $$
declare v_atual uuid; v_outro text; v_eq text := nullif(btrim(p_equipe), '');
begin
  if auth.uid() is null then raise exception 'nao autenticado'; end if;
  if not public.rastreio_pode() then raise exception 'sem permissão'; end if;
  select perfil_id into v_atual from "22 - rastreio".aparelho where id = p_aparelho for update;
  if not found then raise exception 'Aparelho não encontrado'; end if;
  if v_atual is not null then raise exception 'Este aparelho já está vinculado. Desvincule antes.'; end if;
  if not exists (select 1 from public.perfil where id = p_perfil and coalesce(ativo, true)) then raise exception 'Pessoa não encontrada ou inativa'; end if;
  select id into v_outro from "22 - rastreio".aparelho where perfil_id = p_perfil;
  if v_outro is not null then raise exception 'Esta pessoa já tem o aparelho % vinculado. Desvincule antes.', v_outro; end if;
  update "22 - rastreio".aparelho
     set perfil_id = p_perfil, vinculado_em = now(), vinculado_por = auth.uid(), ativo = true, equipe_tipo = v_eq,
         alterado_por = auth.uid(), alterado_em = now()
   where id = p_aparelho;
  insert into "22 - rastreio".vinculo (aparelho, perfil_id, inicio_por, equipe_tipo) values (p_aparelho, p_perfil, auth.uid(), v_eq);
  insert into "22 - rastreio".evento (aparelho, ts, origem, tipo, detalhe, perfil_id, autor)
  values (p_aparelho, clock_timestamp(), 'acquahub', 'vinculado',
          jsonb_build_object('pessoa', (select nome from public.perfil where id = p_perfil)), p_perfil, auth.uid());
end $$;
revoke all on function public.app_rastreio_vincular(text, uuid, text) from public, anon;
grant execute on function public.app_rastreio_vincular(text, uuid, text) to authenticated;

create or replace function public.app_rastreio_desvincular(p_aparelho text, p_motivo text default null, p_apagar boolean default false)
returns void language plpgsql security definer set search_path = public as $$
declare v_perfil uuid; v_mot text := nullif(btrim(p_motivo), '');
begin
  if auth.uid() is null then raise exception 'nao autenticado'; end if;
  if not public.rastreio_pode() then raise exception 'sem permissão'; end if;
  select perfil_id into v_perfil from "22 - rastreio".aparelho where id = p_aparelho;
  if not found then raise exception 'Aparelho não encontrado'; end if;
  update "22 - rastreio".vinculo set fim = now(), fim_por = auth.uid(), motivo_fim = v_mot
   where aparelho = p_aparelho and fim is null;
  if v_perfil is not null then
    insert into "22 - rastreio".evento (aparelho, ts, origem, tipo, detalhe, perfil_id, autor)
    values (p_aparelho, clock_timestamp(), 'acquahub', 'desvinculado',
            jsonb_build_object('pessoa', (select nome from public.perfil where id = v_perfil), 'motivo', v_mot), v_perfil, auth.uid());
  end if;
  if coalesce(p_apagar, false) then
    delete from "22 - rastreio".aparelho where id = p_aparelho;
    insert into "22 - rastreio".evento (aparelho, ts, origem, tipo, detalhe, autor)
    values (p_aparelho, clock_timestamp(), 'acquahub', 'aparelho_apagado', jsonb_build_object('motivo', v_mot), auth.uid());
  else
    update "22 - rastreio".aparelho
       set perfil_id = null, vinculado_em = null, vinculado_por = null, ativo = false, nome = null, alterado_por = auth.uid(), alterado_em = now()
     where id = p_aparelho;
  end if;
end $$;
revoke all on function public.app_rastreio_desvincular(text, text, boolean) from public, anon;
grant execute on function public.app_rastreio_desvincular(text, text, boolean) to authenticated;

-- Mapa: igual ao de docs/migracao_rastreio_gestor_equipe.sql + intervalo_s, estado, estado_em, modelo, app_versao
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
        'id', a.id, 'nome', coalesce(p.nome, a.nome), 'za', coalesce(p.consorcio, a.za), 'ativo', a.perfil_id is not null or a.ativo,
        'obs', a.obs, 'criado_em', a.criado_em, 'visto_em', a.visto_em,
        'perfil_id', a.perfil_id, 'vinculado_em', a.vinculado_em, 'cargo', p.cargo, 'area', p.area, 'apropriacao', p.codigo_area,
        'projeto', p.projeto, 'empresa', p.frente_empresa, 'vinculado_por', vp.nome, 'equipe_tipo', a.equipe_tipo,
        'gestor_id', p.aprovador_uuid, 'gestor', g1.nome, 'gestor2_id', p.aprovador2_uuid, 'gestor2', g2.nome,
        'intervalo_s', a.intervalo_s, 'estado', a.estado, 'estado_em', a.estado_em, 'modelo', a.modelo, 'app_versao', a.app_versao,
        'ult', (select jsonb_build_object('ts', u.ts, 'lat', u.lat, 'lon', u.lon, 'precisao_m', u.precisao_m, 'vel_kmh', u.vel_kmh,
                                          'bateria', u.bateria, 'carregando', u.carregando, 'em_movimento', u.em_movimento)
                  from "22 - rastreio".posicao u where u.aparelho = a.id order by u.ts desc limit 1),
        'traj', (select coalesce(jsonb_agg(jsonb_build_array(round(t.lat::numeric, 6), round(t.lon::numeric, 6), to_char(t.ts at time zone 'America/Sao_Paulo', 'HH24:MI')) order by t.ts), '[]'::jsonb)
                   from "22 - rastreio".posicao t
                  where t.aparelho = a.id and (t.ts at time zone 'America/Sao_Paulo')::date = v_dia
                    and coalesce(t.precisao_m, 0) <= 150)
      ) order by (a.perfil_id is null), p.nome nulls last, a.id)
      from "22 - rastreio".aparelho a
      left join public.perfil p  on p.id  = a.perfil_id
      left join public.perfil g1 on g1.id = p.aprovador_uuid
      left join public.perfil g2 on g2.id = p.aprovador2_uuid
      left join public.perfil vp on vp.id = a.vinculado_por), '[]'::jsonb));
end $$;

-- Histórico de um aparelho num período (datas de Brasília, inclusivas). Sem p_aparelho: lista de todos os aparelhos
-- conhecidos (inclusive os já apagados que deixaram histórico) para o seletor da tela.
create or replace function public.app_rastreio_historico(p_aparelho text default null, p_de date default null, p_ate date default null)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare
  v_de  timestamptz := (coalesce(p_de, (now() at time zone 'America/Sao_Paulo')::date - 6)::timestamp) at time zone 'America/Sao_Paulo';
  v_ate timestamptz := ((coalesce(p_ate, (now() at time zone 'America/Sao_Paulo')::date) + 1)::timestamp) at time zone 'America/Sao_Paulo';
  v_int int; v_lac int;
begin
  if auth.uid() is null then raise exception 'nao autenticado'; end if;
  if not public.rastreio_pode() then raise exception 'sem permissão'; end if;
  if p_aparelho is null then
    return coalesce((
      select jsonb_agg(jsonb_build_object('id', x.id, 'pessoa', x.pessoa, 'existe', x.existe, 'modelo', x.modelo) order by x.pessoa nulls last, x.id)
      from (
        select ids.id, a.id is not null existe, a.modelo,
               coalesce(p.nome, (select pp.nome from "22 - rastreio".vinculo v join public.perfil pp on pp.id = v.perfil_id
                                  where v.aparelho = ids.id order by v.inicio desc limit 1)) pessoa
          from (select id from "22 - rastreio".aparelho
                union select aparelho from "22 - rastreio".evento
                union select aparelho from "22 - rastreio".vinculo) ids
          left join "22 - rastreio".aparelho a on a.id = ids.id
          left join public.perfil p on p.id = a.perfil_id) x), '[]'::jsonb);
  end if;
  select intervalo_s into v_int from "22 - rastreio".aparelho where id = p_aparelho;
  v_lac := greatest(3 * coalesce(v_int, 60), 300);   -- lacuna = sem posição por mais de 3 pulsos (mín. 5 min)
  return jsonb_build_object(
    'de', v_de, 'ate', v_ate, 'lacuna_s', v_lac,
    'aparelho', (select jsonb_build_object('id', a.id, 'modelo', a.modelo, 'app_versao', a.app_versao, 'intervalo_s', a.intervalo_s,
                   'estado', a.estado, 'estado_em', a.estado_em, 'criado_em', a.criado_em, 'visto_em', a.visto_em,
                   'pessoa', p.nome, 'cargo', p.cargo, 'area', p.area, 'vinculado_em', a.vinculado_em)
                   from "22 - rastreio".aparelho a left join public.perfil p on p.id = a.perfil_id where a.id = p_aparelho),
    'posicoes_desde', (select min(ts) from "22 - rastreio".posicao where aparelho = p_aparelho),
    'vinculos', coalesce((select jsonb_agg(jsonb_build_object('inicio', v.inicio, 'fim', v.fim, 'pessoa', p.nome,
                   'inicio_por', ip.nome, 'fim_por', fp.nome, 'motivo', v.motivo_fim) order by v.inicio desc)
                   from "22 - rastreio".vinculo v
                   left join public.perfil p  on p.id  = v.perfil_id
                   left join public.perfil ip on ip.id = v.inicio_por
                   left join public.perfil fp on fp.id = v.fim_por
                  where v.aparelho = p_aparelho and v.inicio < v_ate and coalesce(v.fim, 'infinity') >= v_de), '[]'::jsonb),
    'eventos', coalesce((select jsonb_agg(jsonb_build_object('ts', e.ts, 'origem', e.origem, 'tipo', e.tipo, 'detalhe', e.detalhe,
                   'autor', au.nome, 'pessoa', pe.nome) order by e.ts desc, e.id desc)
                   from (select * from "22 - rastreio".evento where aparelho = p_aparelho and ts >= v_de and ts < v_ate
                         order by ts desc limit 5000) e
                   left join public.perfil au on au.id = e.autor
                   left join public.perfil pe on pe.id = e.perfil_id), '[]'::jsonb),
    'dias', coalesce((select jsonb_agg(jsonb_build_object('dia', d.dia, 'n', d.n, 'primeira', d.primeira, 'ultima', d.ultima) order by d.dia desc)
                   from (select (ts at time zone 'America/Sao_Paulo')::date dia, count(*) n, min(ts) primeira, max(ts) ultima
                           from "22 - rastreio".posicao where aparelho = p_aparelho and ts >= v_de and ts < v_ate group by 1) d), '[]'::jsonb),
    'lacunas', coalesce((select jsonb_agg(jsonb_build_object('de', g.ant, 'ate', g.ts, 'min', round(extract(epoch from g.ts - g.ant) / 60)) order by g.ts desc)
                   from (select ts, lag(ts) over (order by ts) ant from "22 - rastreio".posicao
                          where aparelho = p_aparelho and ts >= v_de and ts < v_ate) g
                  where g.ant is not null and g.ts - g.ant > make_interval(secs => v_lac)), '[]'::jsonb),
    'traj', coalesce((select jsonb_agg(jsonb_build_array(round(t.lat::numeric, 6), round(t.lon::numeric, 6), t.ts) order by t.ts)
                   from "22 - rastreio".posicao t
                  where t.aparelho = p_aparelho and t.ts >= v_de and t.ts < v_ate and coalesce(t.precisao_m, 0) <= 150), '[]'::jsonb));
end $$;
revoke all on function public.app_rastreio_historico(text, date, date) from public, anon;
grant execute on function public.app_rastreio_historico(text, date, date) to authenticated;

-- A configuração única da v554 (config, rastreio_config, app_rastreio_config*) sai só depois que a v555 estiver no ar:
-- docs/migracao_rastreio_config_drop.sql (a v554 ainda lê app_rastreio_config no Gerenciar).
