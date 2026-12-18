-- Pesquisa com rastreador: pulso de 2 s com trajeto aberto + filtro dos pulsos (2026-12-15, sw v631).
-- 1) rastreio_app_sync: trajeto aberto → 2 s no app ≥ 1.6 (o app ≤ 1.5 não aceita menos de 10 s → segue 10 s).
-- 2) "8 - coleta_campo".pesquisa_rota_limpa(rota, ini, fim): pontos limpos do trajeto, usados pelo mapa ao vivo
--    (app_pesquisa_rota_atual) e pela geração dos trechos (pesquisa_rota_gerar):
--    a) precisão ≤ 30 m (como antes);
--    b) pico: ponto que salta para longe (> 8 m e mais rápido que 2,8 m/s) e volta no seguinte é descartado;
--    c) suavização: média ponderada por 1/precisão² dos pontos a ±6 s (com pulso de 2 s ≈ 7 pontos; pulso ≥ 10 s
--       não muda nada, cada ponto fica sozinho na janela);
--    d) carro: sai o ponto cuja velocidade do GPS (média a ±6 s) passa de 12 km/h;
--    e) pausa automática: sai o ponto parado (velocidade do GPS a ±6 s abaixo de 1 km/h), como o Strava.
--    Teste sintético (2 s, ruído de 4 m, 25 picos, 5 min parado, 2 min de carro, 13 min parado; verdade 1.080 m a pé):
--    antes 10,2 km andados e 187 trechos; depois 1.098 m.
-- 3) pesquisa_rota_gerar: além do que já fazia (quebra o trecho com intervalo > 300 s ou > 2,8 m/s), só aceita o
--    próximo ponto depois de andar 5 m (parado não vira zigue-zague nem km andado) e mede a velocidade com no
--    mínimo 6 s entre pontos (2 s de ruído não quebram o trecho à toa).

-- 1) ------------------------------------------------------------------------------------------------------------
do $$
declare d text; o text := 'case when v_aberto then least(10, v_int) else v_int end';
begin
  select pg_get_functiondef('public.rastreio_app_sync(text,jsonb,jsonb,text)'::regprocedure) into d;
  if position(o in d) = 0 then raise exception 'rastreio_app_sync mudou; revisar'; end if;
  execute replace(d, o,
    'case when v_aberto then (case when coalesce((select string_to_array(substring(a.app_versao from ''^\d+(?:\.\d+)*''), ''.'')::int[]'
    || ' from "22 - rastreio".aparelho a where a.id = v_id), ''{0}'') >= ''{1,6}'' then 2 else 10 end) else v_int end');
end $$;

-- 2) ------------------------------------------------------------------------------------------------------------
create or replace function "8 - coleta_campo".pesquisa_rota_limpa(p_rota uuid, p_ini timestamptz, p_fim timestamptz)
 returns table(ts timestamptz, geom geometry)
 language sql stable security definer set search_path to 'public', 'extensions'
as $function$
  with b as (
    select p.ts, st_x(p.geom) x, st_y(p.geom) y, p.vel_kmh, p.origem,
           1.0 / power(greatest(coalesce(p.precisao_m, 10), 3), 2) w
      from "8 - coleta_campo".pesquisa_rota_ponto p
     where p.rota_id = p_rota and (p.precisao_m is null or p.precisao_m <= 30)
       and p.ts between p_ini and p_fim),
  v as (
    select b.*, lag(x) over o px, lag(y) over o py, lag(b.ts) over o pt,
                lead(x) over o nx, lead(y) over o ny, lead(b.ts) over o nt
      from b window o as (order by b.ts)),
  s as (   -- b) pico: vai longe rápido demais e volta
    select * from v
     where not (px is not null and nx is not null
       and sqrt((x - px)^2 + (y - py)^2) > greatest(8, 2.8 * extract(epoch from v.ts - pt))
       and sqrt((x - nx)^2 + (y - ny)^2) > greatest(8, 2.8 * extract(epoch from nt - v.ts))
       and sqrt((nx - px)^2 + (ny - py)^2) < 0.5 * least(sqrt((x - px)^2 + (y - py)^2), sqrt((x - nx)^2 + (y - ny)^2)))),
  m as (   -- c) suavização ±6 s · d/e) velocidade do GPS ±6 s
    select s.ts, s.origem,
           sum(x * w) over j / sum(w) over j xs, sum(y * w) over j / sum(w) over j ys,
           avg(vel_kmh) over k vk
      from s
    window j as (order by s.ts range between interval '6 seconds' preceding and interval '6 seconds' following),
           k as (order by s.ts range between interval '6 seconds' preceding and interval '6 seconds' following))
  select m.ts, st_setsrid(st_makepoint(m.xs, m.ys), 31983)
    from m
   where m.origem = 'app' or (coalesce(m.vk, 0) <= 12 and coalesce(m.vk, 99) >= 1)
   order by m.ts
$function$;
revoke all on function "8 - coleta_campo".pesquisa_rota_limpa(uuid, timestamptz, timestamptz) from public, anon, authenticated;

-- 3) ------------------------------------------------------------------------------------------------------------
create or replace function "8 - coleta_campo".pesquisa_rota_gerar(p_rota uuid)
 returns jsonb language plpgsql security definer set search_path to 'public', 'extensions'
as $function$
declare
  r "8 - coleta_campo".pesquisa_rota%rowtype; p record;
  v_vmax  constant numeric := 2.8;   -- m/s (~10 km/h): acima disso é carro, quebra o trecho
  v_gap   constant numeric := 300;   -- s sem posição: quebra o trecho
  v_simp  constant numeric := 4;     -- m de simplificação da linha
  v_min   constant numeric := 5;     -- m: só aceita o próximo ponto depois de andar isso (parado não acumula)
  v_dtv   constant numeric := 6;     -- s: base mínima para medir a velocidade entre dois pontos
  g_run geometry[] := '{}'; t_run timestamptz[] := '{}';
  g_all geometry[] := '{}';
  g0 geometry; t0 timestamptz; d numeric; dt numeric;
  n_tr int := 0; n_pt int := 0;
begin
  select * into r from "8 - coleta_campo".pesquisa_rota where id = p_rota for update;
  if not found then return null; end if;
  perform "8 - coleta_campo".pesquisa_rota_copiar(p_rota);

  delete from "8 - coleta_campo".pesquisa_trecho where rota_id = p_rota;

  for p in select l.ts, l.geom from "8 - coleta_campo".pesquisa_rota_limpa(p_rota, r.inicio_ts, coalesce(r.fim_ts, now())) l
  loop
    if g0 is not null then
      d  := st_distance(g0, p.geom);
      dt := extract(epoch from p.ts - t0);
      if dt > 0 and dt <= v_gap and d < v_min then t0 := p.ts; continue; end if;
      if dt <= 0 or dt > v_gap or d / greatest(dt, v_dtv) > v_vmax then
        n_tr := n_tr + "8 - coleta_campo".pesquisa_rota_trechos(r, g_run, t_run, v_simp);
        g_run := '{}'; t_run := '{}';
      end if;
    end if;
    n_pt := n_pt + 1;
    g_all := g_all || p.geom;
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
end $function$;

-- mapa ao vivo do trajeto aberto com os mesmos pontos limpos
create or replace function public.app_pesquisa_rota_atual()
 returns jsonb language plpgsql security definer set search_path to 'public', 'extensions'
as $function$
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
    select coalesce(jsonb_agg(jsonb_build_array(round(st_y(l.g)::numeric, 6), round(st_x(l.g)::numeric, 6),
                                                extract(epoch from l.ts)::bigint) order by l.ts), '[]')
      into v_pts
      from (select x.ts, st_transform(x.geom, 4326) g
              from "8 - coleta_campo".pesquisa_rota_limpa(v_rota.id, v_rota.inicio_ts, now() + interval '10 minutes') x) l;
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
end $function$;
