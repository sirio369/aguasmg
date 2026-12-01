-- Projetos › ramais à parte da rede — FASE 3 (relatórios): Consolidador, RDO, vitrine e vínculo de OS passam a ler os ramais.
-- Regra contra contagem em dobro: ramal com OS SIGOS EXECUTADA conta só pela OS (no Consolidador a linha do ramal fica com 0;
-- no RDO e na vitrine o ramal sai da linha do AcquaHub). Nada muda em dia sem etapa de ramal lançada — os hashes já validados ficam iguais.
-- Depende de migracao_proj_ramais_1.sql e _2.sql. Pode ser rodado de novo.

-- 1 linha por ramal × dia com etapa feita
create or replace function "13 - projetos_obra".ramal_dia(p_de date, p_ate date)
 returns table(dia date, za text, kind text, gid bigint, cod text, tipo text, local text, ramal_id bigint, num int, os_sigos text,
               etapas text[], concluido boolean, concluido_em date, fotos text[], quem text, hora text, ts timestamptz,
               lat float8, lon float8, lancado date, obs text)
 language sql stable security definer set search_path to 'public' as $f$
  with e as (
    select x.*, (x.feito_em at time zone 'America/Sao_Paulo')::date d,
           array_position(array['escavacao','assentamento','ligacao','reaterro','recomposicao'], x.etapa) o,
           case x.etapa when 'escavacao' then 'escavação' when 'ligacao' then 'ligação' when 'recomposicao' then 'recomposição' else x.etapa end nm
      from "13 - projetos_obra".ramal_etapa x
  ),
  t as (select e.ramal_id, count(*) n, max(e.d) fim from e group by 1),
  g as (
    select e.d, e.ramal_id, array_agg(e.nm order by e.o) et, string_agg(distinct e.autor_nome, ', ') quem, max(e.feito_em) ts,
           to_char(min(e.feito_em) at time zone 'America/Sao_Paulo', 'HH24:MI') hr,
           (array_agg(e.lat order by e.feito_em desc) filter (where e.lat is not null and e.lon is not null))[1] la,
           (array_agg(e.lon order by e.feito_em desc) filter (where e.lat is not null and e.lon is not null))[1] lo,
           max((e.registrado_em at time zone 'America/Sao_Paulo')::date) filter (where e.retroativo) lanc,
           nullif(string_agg(nullif(btrim(e.obs), ''), ' · ' order by e.o), '') ob,
           (select array_agg(f order by y.o, y.i) from (select z.o, u.f, u.i from e z, unnest(z.fotos) with ordinality u(f, i)
                                                         where z.ramal_id = e.ramal_id and z.d = e.d) y) ft
      from e where e.d between p_de and p_ate group by e.d, e.ramal_id
  )
  select g.d, coalesce(v.consorcio, (select case a.consorcio when 'Águas Integradas' then 'ZA1004' when 'Eficiência Hídrica' then 'ZA0200' else a.consorcio end
                                       from "13 - projetos_obra".intervencao_avanco a where a.kind = r.kind and a.gid = r.gid limit 1)),
         r.kind, r.gid, v.id, v.tipo_origem, v.projeto, r.id, r.num, nullif(btrim(r.os_sigos), ''),
         g.et, t.n = 5 and t.fim = g.d, case when t.n = 5 then t.fim end, g.ft, g.quem, g.hr, g.ts, g.la::float8, g.lo::float8, g.lanc, g.ob
    from g
    join "13 - projetos_obra".ramal r on r.id = g.ramal_id
    join t on t.ramal_id = g.ramal_id
    left join "13 - projetos_obra".vw_iv v on v.kind = r.kind and v.gid = r.gid
$f$;
revoke all on function "13 - projetos_obra".ramal_dia(date, date) from public, anon, authenticated;

do $m$
declare d text; a text; b text; n int;
begin
  -- ---------- Consolidador ----------
  d := replace(pg_get_functiondef('public.fisc_ordem(text)'::regprocedure), E'\r', '');
  if position('Ramais das redes' in d) = 0 then
    a := $x$    when 'Vistoria primária de VRP' then 30$x$;
    if (length(d) - length(replace(d, a, ''))) / length(a) <> 1 then raise exception 'fisc_ordem: trecho não achado'; end if;
    execute replace(d, a, $x$    when 'Ramais das redes' then 46
$x$ || a);
  end if;

  d := replace(pg_get_functiondef('public.fisc_execucoes(date,date)'::regprocedure), E'\r', '');
  if position('ramal_dia' in d) = 0 then
    a := $x$  todas as (
    select * from e_vrp_os union all$x$;
    b := $x$    union all select * from e_pesq union all select * from e_sig$x$;
    if (length(d) - length(replace(d, a, ''))) / length(a) <> 1 or (length(d) - length(replace(d, b, ''))) / length(b) <> 1 then raise exception 'fisc_execucoes: trecho não achado'; end if;
    d := replace(d, a, $x$  -- ---------------- Ramais das redes (Projetos): 1 registro por ramal × dia; conta no dia em que o ramal fecha as 5 etapas ----------------
  -- ramal com OS SIGOS executada: conta só pela OS (qtd 0 aqui)
  e_ram as (
    select r.dia, r.za, 'Ramais das redes'::text, 'app:ramal:' || r.ramal_id || ':' || r.dia, 'AcquaHub', 'Ramal de rede — ' || coalesce(r.tipo, 'rede'),
           'Ramal ' || r.num || ' — ' || array_to_string(r.etapas, ', ') || case when r.concluido then '; ramal concluído' else '' end,
           concat_ws(' — ', r.cod, r.local), r.quem, r.hora,
           case when r.concluido and coalesce(t.txt, '') not like 'executada%' then 1 else 0 end::numeric, 'ramal', null::text, r.os_sigos,
           case when r.concluido then t.txt end,   -- só no dia da conclusão: a OS executada depois não mexe nos dias das outras etapas
           coalesce(r.fotos, '{}'::text[]), public.fisc_pt(r.lat, r.lon),
           jsonb_strip_nulls(jsonb_build_object('Contagem', case when r.concluido and t.txt like 'executada%' then 'pela OS SIGOS (não soma aqui)' end,
                                                'Lançado em', to_char(r.lancado, 'DD/MM/YYYY'), 'Obs.', r.obs, '_gid', r.gid))
      from "13 - projetos_obra".ramal_dia(p_de, p_ate) r
      left join sg_txt t on t.base = public.sigos_os_base(r.os_sigos)
  ),
$x$ || a);
    execute replace(d, b, b || ' union all select * from e_ram');
  end if;

  -- ---------- RDO ----------
  d := replace(pg_get_functiondef('public.rdo_eventos(date,date)'::regprocedure), E'\r', '');
  if position('ramal_dia' in d) = 0 then
    a := $x$  -- Atendimento comercial de campo (entrevistadores)$x$;
    b := $x$ union all select * from l_proj union all$x$;
    if (length(d) - length(replace(d, a, ''))) / length(a) <> 1 or (length(d) - length(replace(d, b, ''))) / length(b) <> 1 then raise exception 'rdo_eventos: trecho não achado'; end if;
    d := replace(d, a, $x$  -- Ramais das redes: etapas do dia; ramal com OS SIGOS executada fica só na linha do SIGOS
  rm as (
    select r.* from "13 - projetos_obra".ramal_dia(p_de, p_ate) r
     where not exists (select 1 from "17 - sigos".vw_os_situacao s where s.base = public.sigos_os_base(r.os_sigos) and s.situacao = 'executada')
  ),
  rm_et as (   -- "3 escavações, 2 assentamentos" na ordem da execução
    select q.dia, q.za, string_agg(q.n || ' ' || case when q.n = 1 then q.s else q.p end, ', ' order by q.o) tx
      from (select rm.dia, rm.za, x.o, x.s, x.p, count(*) n
              from rm cross join lateral unnest(rm.etapas) u(nm)
              join (values (1, 'escavação', 'escavações'), (2, 'assentamento', 'assentamentos'), (3, 'ligação', 'ligações'),
                           (4, 'reaterro', 'reaterros'), (5, 'recomposição', 'recomposições')) x(o, s, p) on x.s = u.nm
             group by 1, 2, 3, 4, 5) q group by 1, 2
  ),
  l_ram as (
    select rm.dia, rm.za, 'app:ramais', case when bool_or(rm.concluido) then 'Execução' else 'Em andamento' end, 'AcquaHub',
           public.rdo_familia_ordem('Obras (projetos)') * 10 + 6,
           'Ramais das redes — ' || concat_ws('; ',
              nullif(count(*) filter (where rm.concluido), 0) || case when count(*) filter (where rm.concluido) = 1 then ' ramal concluído' else ' ramais concluídos' end,
              min(e.tx)) || ' (' || string_agg(distinct coalesce(rm.cod, '—'), ', ') || ')',
           (count(*) filter (where rm.concluido))::numeric,
           jsonb_agg(jsonb_build_object('tipo', coalesce(rm.cod, '—') || ' › Ramal ' || rm.num, 'local', array_to_string(rm.etapas, ', '), 'os', rm.os_sigos)
                     order by rm.cod, rm.num)
      from rm join rm_et e on e.dia = rm.dia and e.za = rm.za
     group by rm.dia, rm.za
  ),
$x$ || a);
    execute replace(d, b, ' union all select * from l_proj union all select * from l_ram union all');
  end if;

  -- ---------- Vitrine (TV): 1 item por rede × dia, na família de obras ----------
  d := replace(pg_get_functiondef('public.app_vitrine_feed(date)'::regprocedure), E'\r', '');
  if position('ramal_dia' in d) = 0 then
    a := $x$    union all
    select a.consorcio, 'Atendimento comercial', 'Solicitação de serviço — '$x$;
    if (length(d) - length(replace(d, a, ''))) / length(a) <> 1 then raise exception 'app_vitrine_feed: trecho não achado'; end if;
    execute replace(d, a, $x$    union all
    select r.za, 'Obras (projetos)', 'Ramais — ' || coalesce(min(r.tipo), 'rede'), max(r.ts at time zone 'America/Sao_Paulo'), string_agg(distinct r.quem, ', '),
           concat_ws(' · ', min(r.cod), min(r.local), count(*) || case when count(*) = 1 then ' ramal trabalhado' else ' ramais trabalhados' end,
                     nullif(count(*) filter (where r.concluido), 0) || case when count(*) filter (where r.concluido) = 1 then ' concluído' else ' concluídos' end),
           avg(r.lat), avg(r.lon),
           (array_remove(string_to_array(string_agg(array_to_string(r.fotos, '|'), '|' order by r.ts desc), '|'), ''))[1:4], null
      from "13 - projetos_obra".ramal_dia(v_ini, v_hoje) r
     where not exists (select 1 from "17 - sigos".vw_os_situacao s where s.base = public.sigos_os_base(r.os_sigos) and s.situacao = 'executada')
     group by r.dia, r.za, r.kind, r.gid
$x$ || a);
  end if;

  -- ---------- Vínculo OS SIGOS × AcquaHub ----------
  d := replace(pg_get_viewdef('"17 - sigos".vw_os_vinculo'::regclass), E'\r', '');
  if position('OS do ramal' in d) = 0 then
    a := $x$        UNION ALL
         SELECT 'vrp'::text AS text,$x$;
    b := $x$            WHEN ((modulo = 'vrp'::text) AND (sit = 'executada'::text)$x$;
    if (length(d) - length(replace(d, a, ''))) / length(a) <> 1 or (length(d) - length(replace(d, b, ''))) / length(b) <> 1 then raise exception 'vw_os_vinculo: trecho não achado'; end if;
    d := replace(d, a, $x$        UNION ALL
         SELECT 'projetos'::text, x.campo, x.ramal_id::text, NULL::text, x.za, x.os, x.em,
            (COALESCE(x.cod, ''::text) || ' · Ramal '::text) || x.num, x.est
           FROM ( SELECT 'OS do ramal'::text AS campo, rr.id AS ramal_id, iv.consorcio AS za, rr.os_sigos AS os, iv.id AS cod, rr.num,
                    COALESCE(( SELECT max(ev.em) FROM "13 - projetos_obra".ramal_evento ev WHERE ev.ramal_id = rr.id AND ev.acao = 'dados' AND ev.dados ? 'os_sigos'), rr.atualizado_em, rr.criado_em) AS em,
                    CASE WHEN ( SELECT count(*) FROM "13 - projetos_obra".ramal_etapa et WHERE et.ramal_id = rr.id) = 5 THEN 'concluida'::text ELSE NULL::text END AS est
                   FROM "13 - projetos_obra".ramal rr LEFT JOIN "13 - projetos_obra".vw_iv iv ON iv.kind = rr.kind AND iv.gid = rr.gid
                  WHERE btrim(COALESCE(rr.os_sigos, ''::text)) <> ''::text
                UNION ALL
                 SELECT 'OS da recomposição do ramal'::text, rr.id, iv.consorcio, rr.os_recomp, iv.id, rr.num, COALESCE(rr.os_recomp_em, rr.atualizado_em, rr.criado_em),
                    CASE WHEN EXISTS ( SELECT 1 FROM "13 - projetos_obra".ramal_etapa et WHERE et.ramal_id = rr.id AND et.etapa = 'recomposicao') THEN 'executada'::text ELSE NULL::text END
                   FROM "13 - projetos_obra".ramal rr LEFT JOIN "13 - projetos_obra".vw_iv iv ON iv.kind = rr.kind AND iv.gid = rr.gid
                  WHERE btrim(COALESCE(rr.os_recomp, ''::text)) <> ''::text) x
$x$ || a);
    d := replace(d, b, $x$            WHEN modulo = 'projetos'::text AND campo = 'OS do ramal'::text AND sit = 'executada'::text AND estado_app IS NULL THEN 'SIGOS executou a OS do ramal, mas o ramal não está concluído no AcquaHub'::text
            WHEN modulo = 'projetos'::text AND campo = 'OS do ramal'::text AND estado_app = 'concluida'::text AND sit = 'encerrada_sem_execucao'::text THEN 'Ramal concluído no AcquaHub, mas o SIGOS diz: '::text || status_sigos
            WHEN modulo = 'projetos'::text AND campo = 'OS da recomposição do ramal'::text AND estado_app = 'executada'::text AND (sit = ANY (ARRAY['pendente'::text, 'encerrada_sem_execucao'::text])) THEN 'Recomposição do ramal feita no AcquaHub, mas o SIGOS diz: '::text || status_sigos
            WHEN modulo = 'projetos'::text AND campo = 'OS da recomposição do ramal'::text AND sit = 'executada'::text AND estado_app IS NULL THEN 'SIGOS executou a recomposição do ramal, mas a etapa não está feita no AcquaHub'::text
$x$ || b);
    execute 'create or replace view "17 - sigos".vw_os_vinculo as ' || d;
  end if;

  -- correção do número da OS pela tela de vínculo (fica no histórico do ramal)
  d := replace(pg_get_functiondef('public.app_sigos_os_corrigir(text,text,text,text,text,text)'::regprocedure), E'\r', '');
  if position('OS do ramal' in d) = 0 then
    a := $x$  elsif p_mod = 'projetos' then
$x$;
    b := $x$  if n = 0 then raise exception 'registro não encontrado ou a OS já foi alterada — recarregue a lista'; end if;
$x$;
    if (length(d) - length(replace(d, a, ''))) / length(a) <> 1 or (length(d) - length(replace(d, b, ''))) / length(b) <> 1 then raise exception 'app_sigos_os_corrigir: trecho não achado'; end if;
    d := replace(d, a, $x$  elsif p_mod = 'projetos' and p_campo = 'OS do ramal' then
    update "13 - projetos_obra".ramal r set os_sigos = v_nova, atualizado_em = now(), atualizado_por = v_uid
     where r.id::text = p_ref and btrim(r.os_sigos) = v_antes;
  elsif p_mod = 'projetos' and p_campo = 'OS da recomposição do ramal' then
    update "13 - projetos_obra".ramal r set os_recomp = v_nova, os_recomp_em = now(), atualizado_em = now(), atualizado_por = v_uid
     where r.id::text = p_ref and btrim(r.os_recomp) = v_antes;
$x$ || a);
    execute replace(d, b, b || $x$  if p_mod = 'projetos' and p_campo in ('OS do ramal', 'OS da recomposição do ramal') then
    perform "13 - projetos_obra".ramal_log(r, 'dados', jsonb_build_object(case p_campo when 'OS do ramal' then 'os_sigos' else 'os_recomp' end, jsonb_build_array(v_antes, v_nova)))
       from "13 - projetos_obra".ramal r where r.id::text = p_ref;
  end if;
$x$);
  end if;
end $m$;
