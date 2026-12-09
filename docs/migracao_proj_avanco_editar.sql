-- Projetos › corrigir um lançamento de avanço já feito (2026-12-09) — APLICADO em produção 09/12/2026 (migração proj_avanco_editar;
-- backup das 3 funções do Consolidador em "12 - retaguarda"._bkp_funcdef_20261209)
-- Pedido: liberar a edição dos lançamentos para os responsáveis de obras corrigirem dados lançados errado,
-- e garantir que o Consolidador avise ("mudou") quando um lançamento de um dia já validado for corrigido.
--
-- 1) intervencao_avanco ganha edicoes / editado_em / editado_por / editado_nome.
-- 2) intervencao_avanco_edicao (append-only, RLS deny-all): antes/depois/motivo de cada correção.
-- 3) app_proj_avanco_editar(p_id, p_valor, p_executado_em, p_obs, p_motivo): gate proj_obras_pode, motivo obrigatório,
--    data não pode ficar no futuro; se o valor muda, a árvore (intervencao_estado.arv) é ajustada AQUI, na mesma transação
--    (delta = novo − antigo no nó do caminho; % não passa de 100 nem fica negativo). Caminho legado (etapa de topo renomeada,
--    "Valas de entrada e saída › X") é resolvido pela chave da etapa; se o nó não for achado, só data/observação podem mudar.
-- 4) fisc_projetos: cada avanço leva 'editado' {n, em, por, motivo, antes}; o hash da linha ganha '|e<id:n,…>' SÓ quando
--    o dia tem avanço corrigido (linhas sem correção mantêm o hash de antes → nada que já foi validado muda à toa).
--    Assim toda correção (até só da observação, ou de valor que não mexe no % arredondado) deixa o dia "mudou".
-- 5) fisc_val_resumo guarda também obs e ed (nº de correções) do avanço, p/ o detalhe do "mudou" mostrar o que foi alterado.
-- 6) app_fisc_proj_detalhe: avanços com 'editado'.
-- 7) app_proj_avanco_excluir(p_id, p_motivo): apaga o lançamento (motivo obrigatório), tira o valor da árvore e guarda a linha
--    inteira em intervencao_avanco_edicao (depois = {"excluido": true}). No Consolidador o dia validado fica "mudou"
--    (o id sai da linha → "avanço removido"; se era o 1º avanço da obra, a linha some do dia → "linha que saiu").
-- O ajuste da árvore das duas RPCs fica em "13 - projetos_obra".proj_avanco_arv_delta.

alter table "13 - projetos_obra".intervencao_avanco
  add column if not exists edicoes int not null default 0,
  add column if not exists editado_em timestamptz,
  add column if not exists editado_por uuid,
  add column if not exists editado_nome text;

create table if not exists "13 - projetos_obra".intervencao_avanco_edicao (
  id bigserial primary key,
  avanco_id bigint not null,   -- sem FK: o lançamento excluído some da intervencao_avanco e o histórico fica
  kind text not null,
  gid bigint not null,
  antes jsonb not null,
  depois jsonb not null,
  motivo text not null,
  por uuid,
  por_nome text,
  em timestamptz not null default now()
);
create index if not exists intervencao_avanco_edicao_av on "13 - projetos_obra".intervencao_avanco_edicao(avanco_id);
alter table "13 - projetos_obra".intervencao_avanco_edicao enable row level security;
revoke all on "13 - projetos_obra".intervencao_avanco_edicao from public, anon, authenticated;

-- soma p_delta no nó do lançamento (árvore gravada); false = nó não encontrado. Recusa % > 100 / < 0 e metragem negativa.
create or replace function "13 - projetos_obra".proj_avanco_arv_delta(p_kind text, p_gid bigint, p_caminho text, p_etapa text, p_delta numeric)
 returns boolean
 language plpgsql
 security definer
 set search_path to 'public', '13 - projetos_obra'
as $function$
declare v_arv jsonb; v_new jsonb := '[]'::jsonb; f jsonb; v_top jsonb; v_parts text[]; v_cam text;
begin
  if coalesce(p_delta, 0) = 0 then return true; end if;
  select arv into v_arv from "13 - projetos_obra".intervencao_estado where kind = p_kind and gid = p_gid for update;
  if v_arv is null or jsonb_typeof(v_arv) <> 'array' then return false; end if;
  v_parts := string_to_array(coalesce(p_caminho, ''), ' › ');
  -- etapa de topo pela chave estável (o rótulo pode ter sido renomeado depois do lançamento)
  select x into v_top from jsonb_array_elements(v_arv) x where p_etapa is not null and x->>'c' = p_etapa limit 1;
  if v_top is not null then v_parts[1] := v_top->>'n'; end if;
  -- legado: "Valas de entrada e saída › X" virou "Valas de perfuração › Vala 1 › X"
  if p_caminho ~ '^Valas de entrada e saída › [^›]+$' then v_parts := array[v_parts[1], 'Vala 1', v_parts[2]]; end if;
  v_cam := array_to_string(v_parts, ' › ');
  for f in select value from jsonb_array_elements(v_arv) loop
    v_new := v_new || jsonb_build_array(public.fisc_arv_ajusta(f, null, jsonb_build_object(v_cam, -p_delta)));
  end loop;
  if v_new = v_arv then return false; end if;
  if jsonb_path_exists(v_new, 'strict $.** ? (@.k == "%" && (@.p > 100 || @.p < 0))')
     and not jsonb_path_exists(v_arv, 'strict $.** ? (@.k == "%" && (@.p > 100 || @.p < 0))') then
    raise exception 'Com essa alteração a etapa passaria de 100%% (ou ficaria negativa)';
  end if;
  if jsonb_path_exists(v_new, 'strict $.** ? (@.k == "m" && @.exec < 0)')
     and not jsonb_path_exists(v_arv, 'strict $.** ? (@.k == "m" && @.exec < 0)') then
    raise exception 'Com essa alteração a metragem executada ficaria negativa';
  end if;
  update "13 - projetos_obra".intervencao_estado set arv = v_new where kind = p_kind and gid = p_gid;
  return true;
end $function$;
revoke all on function "13 - projetos_obra".proj_avanco_arv_delta(text, bigint, text, text, numeric) from public, anon, authenticated;

create or replace function public.app_proj_avanco_editar(p_id bigint, p_valor numeric, p_executado_em timestamptz, p_obs text, p_motivo text)
 returns jsonb
 language plpgsql
 security definer
 set search_path to 'public', '13 - projetos_obra'
as $function$
declare v_id uuid := auth.uid(); v_nome text; v_old "13 - projetos_obra".intervencao_avanco; v_row "13 - projetos_obra".intervencao_avanco;
  v_delta numeric;
  v_obs text := nullif(btrim(coalesce(p_obs, '')), ''); v_mot text := nullif(btrim(coalesce(p_motivo, '')), '');
  v_ts timestamptz;
begin
  if v_id is null then raise exception 'nao autenticado'; end if;
  if not "13 - projetos_obra".proj_obras_pode(v_id) then raise exception 'sem permissão (Projetos · responsáveis de obras)'; end if;
  if v_mot is null then raise exception 'Informe o motivo da correção'; end if;
  if p_valor is null or p_valor <= 0 then raise exception 'O avanço deve ser um número maior que zero'; end if;
  select * into v_old from "13 - projetos_obra".intervencao_avanco where id = p_id for update;
  if not found then raise exception 'lançamento não encontrado'; end if;
  v_ts := coalesce(p_executado_em, v_old.ts);
  if v_ts > now() + interval '5 minutes' then raise exception 'A data de execução não pode estar no futuro'; end if;
  if p_valor = v_old.valor and v_ts = v_old.ts and v_obs is not distinct from nullif(btrim(coalesce(v_old.obs, '')), '') then
    raise exception 'Nada foi alterado';
  end if;

  v_delta := p_valor - v_old.valor;
  if v_delta <> 0 and not "13 - projetos_obra".proj_avanco_arv_delta(v_old.kind, v_old.gid, v_old.caminho, v_old.etapa, v_delta) then
    raise exception 'Não foi possível localizar a etapa "%" na árvore desta intervenção — só a data e a observação podem ser corrigidas', v_old.caminho;
  end if;

  select coalesce(nome, email) into v_nome from public.perfil where id = v_id;
  update "13 - projetos_obra".intervencao_avanco
     set valor = p_valor, ts = v_ts, obs = v_obs,
         retroativo = case when v_ts = v_old.ts then retroativo else (abs(extract(epoch from (v_ts - registrado_em))) > 300) end,
         edicoes = edicoes + 1, editado_em = now(), editado_por = v_id, editado_nome = v_nome
   where id = p_id returning * into v_row;
  insert into "13 - projetos_obra".intervencao_avanco_edicao(avanco_id, kind, gid, antes, depois, motivo, por, por_nome)
  values (p_id, v_old.kind, v_old.gid,
          jsonb_build_object('valor', v_old.valor, 'ts', v_old.ts, 'obs', v_old.obs),
          jsonb_build_object('valor', v_row.valor, 'ts', v_row.ts, 'obs', v_row.obs),
          v_mot, v_id, v_nome);
  return to_jsonb(v_row) || jsonb_build_object('motivo', v_mot);
end $function$;
revoke all on function public.app_proj_avanco_editar(bigint, numeric, timestamptz, text, text) from public, anon;
grant execute on function public.app_proj_avanco_editar(bigint, numeric, timestamptz, text, text) to authenticated;

create or replace function public.app_proj_avanco_excluir(p_id bigint, p_motivo text)
 returns jsonb
 language plpgsql
 security definer
 set search_path to 'public', '13 - projetos_obra'
as $function$
declare v_id uuid := auth.uid(); v_nome text; v_old "13 - projetos_obra".intervencao_avanco;
  v_mot text := nullif(btrim(coalesce(p_motivo, '')), '');
begin
  if v_id is null then raise exception 'nao autenticado'; end if;
  if not "13 - projetos_obra".proj_obras_pode(v_id) then raise exception 'sem permissão (Projetos · responsáveis de obras)'; end if;
  if v_mot is null then raise exception 'Informe o motivo da exclusão'; end if;
  select * into v_old from "13 - projetos_obra".intervencao_avanco where id = p_id for update;
  if not found then raise exception 'lançamento não encontrado'; end if;
  if not "13 - projetos_obra".proj_avanco_arv_delta(v_old.kind, v_old.gid, v_old.caminho, v_old.etapa, -v_old.valor) then
    raise exception 'Não foi possível localizar a etapa "%" na árvore desta intervenção — fale com o suporte para excluir', v_old.caminho;
  end if;
  select coalesce(nome, email) into v_nome from public.perfil where id = v_id;
  insert into "13 - projetos_obra".intervencao_avanco_edicao(avanco_id, kind, gid, antes, depois, motivo, por, por_nome)
  values (p_id, v_old.kind, v_old.gid, to_jsonb(v_old), jsonb_build_object('excluido', true), v_mot, v_id, v_nome);
  delete from "13 - projetos_obra".intervencao_avanco where id = p_id;
  return jsonb_build_object('id', p_id, 'excluido', true);
end $function$;
revoke all on function public.app_proj_avanco_excluir(bigint, text) from public, anon;
grant execute on function public.app_proj_avanco_excluir(bigint, text) to authenticated;

-- histórico de correções de uma intervenção (por lançamento), p/ a tela mostrar o "antes"
create or replace function public.app_proj_avanco_edicoes(p_kind text, p_gid bigint)
 returns jsonb
 language plpgsql
 stable security definer
 set search_path to 'public', '13 - projetos_obra'
as $function$
begin
  if auth.uid() is null then raise exception 'nao autenticado'; end if;
  return coalesce((select jsonb_agg(jsonb_build_object('avanco_id', e.avanco_id, 'antes', e.antes, 'depois', e.depois, 'motivo', e.motivo,
                                                        'por', e.por_nome, 'em', e.em) order by e.avanco_id, e.em)
                     from "13 - projetos_obra".intervencao_avanco_edicao e where e.kind = p_kind and e.gid = p_gid), '[]'::jsonb);
end $function$;
revoke all on function public.app_proj_avanco_edicoes(text, bigint) from public, anon;
grant execute on function public.app_proj_avanco_edicoes(text, bigint) to authenticated;

-- correção mais recente de cada avanço (p/ o Consolidador)
create or replace function public.fisc_avanco_editado(p_id bigint)
 returns jsonb
 language sql
 stable security definer
 set search_path to 'public'
as $function$
  select jsonb_build_object('n', a.edicoes, 'em', a.editado_em, 'por', a.editado_nome, 'motivo', e.motivo,
                            'antes', jsonb_build_object('valor', e0.antes->'valor',
                                                        'dia', ((e0.antes->>'ts')::timestamptz at time zone 'America/Sao_Paulo')::date,
                                                        'hora', to_char((e0.antes->>'ts')::timestamptz at time zone 'America/Sao_Paulo', 'HH24:MI')))
    from "13 - projetos_obra".intervencao_avanco a
    left join lateral (select x.motivo from "13 - projetos_obra".intervencao_avanco_edicao x where x.avanco_id = a.id order by x.id desc limit 1) e on true
    left join lateral (select x.antes from "13 - projetos_obra".intervencao_avanco_edicao x where x.avanco_id = a.id order by x.id limit 1) e0 on true
   where a.id = p_id and a.edicoes > 0;
$function$;
revoke all on function public.fisc_avanco_editado(bigint) from public, anon, authenticated;

CREATE OR REPLACE FUNCTION public.fisc_projetos(p_de date, p_ate date, p_za text)
 RETURNS TABLE(dia date, za text, chave text, kind text, gid bigint, codigo text, tipo text, local text, inicio date, pct numeric, pct_ant numeric, concluida boolean, avancos jsonb, fotos text[], geo jsonb, hash text)
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
#variable_conflict use_column
begin
  return query
  with iv as (
    select e.kind, e.gid, e.concluida_em, v.id cod, v.tipo_origem, v.projeto,
           coalesce(v.consorcio, (select case a.consorcio when 'Águas Integradas' then 'ZA1004' when 'Eficiência Hídrica' then 'ZA0200' else a.consorcio end
                                    from "13 - projetos_obra".intervencao_avanco a where a.kind = e.kind and a.gid = e.gid limit 1)) z,
           least(coalesce((e.fase4_em at time zone 'America/Sao_Paulo')::date, '9999-12-31'),
                 coalesce((select min((a.ts at time zone 'America/Sao_Paulo')::date) from "13 - projetos_obra".intervencao_avanco a where a.kind = e.kind and a.gid = e.gid), '9999-12-31')) ini,
           (e.concluida_em at time zone 'America/Sao_Paulo')::date fim
      from "13 - projetos_obra".intervencao_estado e
      join "13 - projetos_obra".vw_iv v on v.kind = e.kind and v.gid = e.gid
     where e.status in ('run', 'done') or e.concluida_em is not null
  ),
  dd as (
    select d::date d, iv.* from iv, generate_series(greatest(p_de, iv.ini), least(p_ate, coalesce(iv.fim, p_ate)), interval '1 day') d
     where iv.ini <= p_ate and iv.z = p_za
  ),
  av as (
    select a.kind, a.gid, (a.ts at time zone 'America/Sao_Paulo')::date d,
           jsonb_agg(jsonb_build_object('id', a.id, 'item', a.caminho, 'valor', a.valor, 'un', a.unidade, 'obs', nullif(a.obs, ''),
                                        'hora', to_char(a.ts at time zone 'America/Sao_Paulo', 'HH24:MI'), 'por', a.autor_nome, 'equipe', a.equipe,
                                        'fotos', coalesce(to_jsonb(a.fotos), '[]'::jsonb))
                     || case when a.edicoes > 0 then jsonb_build_object('editado', public.fisc_avanco_editado(a.id)) else '{}'::jsonb end
                     order by a.ts) j,
           array_agg(a.id order by a.id) ids,
           -- marca de correção: só existe se algum avanço do dia foi corrigido (hash das linhas sem correção não muda)
           string_agg(a.id || ':' || a.edicoes, ',' order by a.id) filter (where a.edicoes > 0) ed
      from "13 - projetos_obra".intervencao_avanco a
     where (a.ts at time zone 'America/Sao_Paulo')::date between p_de and p_ate
     group by a.kind, a.gid, 3
  ),
  avf as (
    select a.kind, a.gid, (a.ts at time zone 'America/Sao_Paulo')::date d, array_agg(f order by a.ts) ft
      from "13 - projetos_obra".intervencao_avanco a, unnest(a.fotos) f
     where (a.ts at time zone 'America/Sao_Paulo')::date between p_de and p_ate
     group by 1, 2, 3
  ),
  geo as (
    select 'ponto'::text kind, gid, st_asgeojson(st_transform(geom, 4326), 6)::jsonb g from "7 - setorizacao".intervencoes_pontuais
    union all select 'linha', gid, st_asgeojson(st_transform(st_simplify(geom, 0.5), 4326), 6)::jsonb from "7 - setorizacao".intervencoes_lineares
  ),
  -- o % só muda em dia com lançamento: calcula na véspera do período e em cada dia com avanço, e repete nos demais
  kd as (
    select distinct dd.kind, dd.gid, p_de - 1 d from dd
    union select av.kind, av.gid, av.d from av where exists (select 1 from dd where dd.kind = av.kind and dd.gid = av.gid)
  ),
  kp as (select kd.*, public.fisc_proj_pct(kd.kind, kd.gid, kd.d) p from kd),
  x as (
    select dd.*,
           (select kp.p from kp where kp.kind = dd.kind and kp.gid = dd.gid and kp.d <= dd.d order by kp.d desc limit 1) p,
           (select kp.p from kp where kp.kind = dd.kind and kp.gid = dd.gid and kp.d <= dd.d - 1 order by kp.d desc limit 1) p0,
           av.j, av.ids, av.ed, avf.ft
      from dd left join av on av.kind = dd.kind and av.gid = dd.gid and av.d = dd.d
      left join avf on avf.kind = dd.kind and avf.gid = dd.gid and avf.d = dd.d
  )
  select x.d, x.z, 'proj:' || x.kind || ':' || x.gid, x.kind, x.gid, x.cod, x.tipo_origem, x.projeto, case when x.ini = '9999-12-31' then null else x.ini end,
         x.p, x.p0, coalesce(x.fim = x.d, false), coalesce(x.j, '[]'::jsonb), coalesce(x.ft, '{}'), g.g,
         md5(coalesce(x.p::text, '') || '|' || coalesce(array_to_string(x.ids, ','), '') || '|' || coalesce(x.fim = x.d, false)::text
             || coalesce('|e' || x.ed, ''))
    from x left join geo g on g.kind = x.kind and g.gid = x.gid;
end $function$;

CREATE OR REPLACE FUNCTION public.fisc_val_resumo(x jsonb)
 RETURNS jsonb
 LANGUAGE sql
 IMMUTABLE
 SET search_path TO 'public'
AS $function$
  select case when x ? 'execs' then
    jsonb_build_object('execs', coalesce((select jsonb_agg(jsonb_strip_nulls(jsonb_build_object(
        'id', e->>'id', 'servico', e->>'servico', 'desc', e->>'desc', 'qtd', e->'qtd', 'un', e->>'un',
        'sigos', e->>'sigos', 'os_sigos', e->>'os_sigos', 'os_app', e->>'os_app', 'hora', e->>'hora', 'local', e->>'local'))
        order by e->>'id') from jsonb_array_elements(x->'execs') e), '[]'::jsonb))
  else
    jsonb_build_object('pct', x->'pct', 'concluida', x->'concluida',
      'avancos', coalesce((select jsonb_agg(jsonb_strip_nulls(jsonb_build_object(
        'id', a->'id', 'item', a->'item', 'valor', a->'valor', 'un', a->>'un', 'hora', a->>'hora', 'por', a->>'por',
        'obs', a->>'obs', 'ed', coalesce((a->'editado'->>'n')::int, 0)))
        order by (a->>'id')) from jsonb_array_elements(coalesce(x->'avancos', '[]'::jsonb)) a), '[]'::jsonb))
  end
$function$;

-- detalhe da obra no Consolidador: avanços com 'editado' (mesma função, só o bloco 'avancos' mudou)
CREATE OR REPLACE FUNCTION public.app_fisc_proj_detalhe(p_kind text, p_gid bigint, p_dia date)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_arv jsonb; v_aj jsonb; v_adj jsonb := '[]'::jsonb; f jsonb; v_tipo text; v_lin jsonb := '[]'::jsonb; v_fim timestamptz;
begin
  if not (public.sigos_pode_ver(auth.uid()) or public.fisc_pode_ver_validado(auth.uid())) then raise exception 'sem permissão'; end if;
  v_fim := ((p_dia + 1)::timestamp at time zone 'America/Sao_Paulo');
  select e.arv, v.tipo into v_arv, v_tipo
    from "13 - projetos_obra".intervencao_estado e join "13 - projetos_obra".vw_iv v on v.kind = e.kind and v.gid = e.gid
   where e.kind = p_kind and e.gid = p_gid;
  if jsonb_typeof(v_arv) = 'array' then
    select coalesce(jsonb_object_agg(caminho, s), '{}'::jsonb) into v_aj
      from (select a.caminho, sum(a.valor) s from "13 - projetos_obra".intervencao_avanco a
             where a.kind = p_kind and a.gid = p_gid and a.ts >= v_fim group by 1) t;
    for f in select value from jsonb_array_elements(v_arv) loop
      f := public.fisc_arv_ajusta(f, null, v_aj); v_adj := v_adj || jsonb_build_array(f);
      v_lin := v_lin || public.fisc_arv_linhas(f, 0);
    end loop;
  end if;
  return jsonb_build_object(
    'pct', case when jsonb_typeof(v_arv) = 'array' then "13 - projetos_obra".proj_arv_pct(v_adj) end,
    'arvore', v_lin,
    'anexos', coalesce((
      select jsonb_agg(x.j order by x.fase nulls last, x.ordem nulls last, x.em) from (
        select m.fase, m.ordem, d.atualizado_em em,
               jsonb_build_object('fase', m.fase, 'nome', coalesce(m.nome, d.tipo), 'arquivo', d.nome, 'path', d.path, 'folha', d.folha,
                                  'em', d.atualizado_em, 'por', case when e2.status_em < v_fim then e2.por_nome end) j
          from "13 - projetos_obra".intervencao_documento d
          left join "13 - projetos_obra".etapa_modelo m on m.tipo = v_tipo and m.chave = d.tipo
          left join "13 - projetos_obra".intervencao_etapa e2 on e2.kind = d.kind and e2.gid = d.gid and e2.chave = d.tipo
         where d.kind = p_kind and d.gid = p_gid and d.path is not null and d.atualizado_em < v_fim
        union all
        select m.fase, m.ordem, e.status_em,
               jsonb_build_object('fase', m.fase, 'nome', m.nome, 'link', e.valor, 'em', e.status_em, 'por', e.por_nome)
          from "13 - projetos_obra".intervencao_etapa e
          join "13 - projetos_obra".etapa_modelo m on m.tipo = v_tipo and m.chave = e.chave
         where e.kind = p_kind and e.gid = p_gid and e.status_em < v_fim and e.valor ~* '^https?://') x), '[]'::jsonb),
    'avancos', coalesce((
      select jsonb_agg(jsonb_build_object('dia', (a.ts at time zone 'America/Sao_Paulo')::date, 'hora', to_char(a.ts at time zone 'America/Sao_Paulo', 'HH24:MI'),
               'item', a.caminho, 'valor', a.valor, 'un', a.unidade, 'obs', nullif(a.obs, ''), 'por', a.autor_nome, 'equipe', a.equipe,
               'fotos', coalesce(to_jsonb(a.fotos), '[]'::jsonb))
               || case when a.edicoes > 0 then jsonb_build_object('editado', public.fisc_avanco_editado(a.id)) else '{}'::jsonb end
               order by a.ts desc)
        from "13 - projetos_obra".intervencao_avanco a where a.kind = p_kind and a.gid = p_gid and a.ts < v_fim), '[]'::jsonb));
end $function$;
