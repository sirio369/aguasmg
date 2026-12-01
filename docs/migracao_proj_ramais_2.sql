-- Ramais — fase 2 (2026-12-01): tela própria, lançamento por etapa com foto, ensaio, adicionar/remover, histórico.
-- Depende de migracao_proj_ramais_1.sql. Só acrescenta (não mexe em dado existente). Aplicar ANTES do merge do app.

alter table "13 - projetos_obra".ramal_etapa
  add column if not exists lat numeric, add column if not exists lon numeric, add column if not exists gps_precisao numeric;

-- rastro de tudo o que se faz no ramal (não pode ser alterado nem apagado)
create table if not exists "13 - projetos_obra".ramal_evento (
  id bigint generated always as identity primary key,
  kind text not null, gid bigint not null, ramal_id bigint not null, num int not null,
  acao text not null check (acao in ('criado','removido','dados','etapa','desfeita')),
  dados jsonb not null default '{}'::jsonb,
  em timestamptz not null default now(), por uuid, por_nome text);
create index if not exists ramal_evento_ramal on "13 - projetos_obra".ramal_evento (ramal_id, em);
alter table "13 - projetos_obra".ramal_evento enable row level security;
revoke all on "13 - projetos_obra".ramal_evento from public, anon, authenticated;
drop trigger if exists ramal_evento_fixo on "13 - projetos_obra".ramal_evento;
create trigger ramal_evento_fixo before update or delete on "13 - projetos_obra".ramal_evento
  for each row execute function "13 - projetos_obra".proj_sem_alterar();

-- chave do ramal no pedido de ensaio (a mesma que o bloco antigo da árvore usava) — 'av_ramais › Ramal N'
create or replace function "13 - projetos_obra".ramal_reat(p_kind text, p_gid bigint, p_num int) returns "13 - projetos_obra".proj_reaterro
 language sql stable security definer set search_path to 'public' as $f$
  select r from "13 - projetos_obra".proj_reaterro r where r.kind = p_kind and r.gid = p_gid and r.bloco = 'av_ramais › Ramal ' || p_num limit 1;
$f$;
revoke all on function "13 - projetos_obra".ramal_reat(text, bigint, int) from public, anon, authenticated;

-- valida quem chama + execução aberta e devolve o ramal travado
create or replace function "13 - projetos_obra".ramal_abre(p_id bigint, p_exec boolean) returns "13 - projetos_obra".ramal
 language plpgsql security definer set search_path to 'public' as $f$
declare v_id uuid := auth.uid(); r "13 - projetos_obra".ramal; c jsonb;
begin
  if v_id is null then raise exception 'nao autenticado'; end if;
  if not "13 - projetos_obra".proj_obras_pode(v_id) then raise exception 'sem permissão (Projetos · responsáveis de obras)'; end if;
  select * into r from "13 - projetos_obra".ramal where id = p_id for update;
  if not found then raise exception 'ramal não encontrado — atualize a tela'; end if;
  if p_exec then
    c := "13 - projetos_obra".proj_calc(r.kind, r.gid);
    if c is null then raise exception 'intervenção não encontrada'; end if;
    if not coalesce((c->'aberta'->>'4')::boolean, false) then raise exception 'a execução desta intervenção ainda não foi liberada'; end if;
  end if;
  return r;
end $f$;
revoke all on function "13 - projetos_obra".ramal_abre(bigint, boolean) from public, anon, authenticated;

create or replace function "13 - projetos_obra".ramal_log(p_r "13 - projetos_obra".ramal, p_acao text, p_dados jsonb) returns void
 language sql security definer set search_path to 'public' as $f$
  insert into "13 - projetos_obra".ramal_evento (kind, gid, ramal_id, num, acao, dados, por, por_nome)
  values (p_r.kind, p_r.gid, p_r.id, p_r.num, p_acao, coalesce(p_dados, '{}'::jsonb), auth.uid(),
          (select coalesce(nome, email) from public.perfil where id = auth.uid()));
$f$;
revoke all on function "13 - projetos_obra".ramal_log("13 - projetos_obra".ramal, text, jsonb) from public, anon, authenticated;

-- resumo por rede (substitui o da fase 1; só acrescenta campos)
create or replace function public.app_proj_ramais_resumo() returns jsonb
 language plpgsql stable security definer set search_path to 'public' as $f$
begin
  if auth.uid() is null then raise exception 'nao autenticado'; end if;
  return coalesce((select jsonb_agg(to_jsonb(t)) from (
    select z.kind, z.gid, count(*)::int total, count(*) filter (where z.n = 5)::int feitos,
           count(*) filter (where z.n between 1 and 4)::int andamento, round(avg(z.n) * 20)::int pct,
           count(*) filter (where z.os)::int com_os,
           jsonb_build_object('escavacao', sum(z.e1)::int, 'assentamento', sum(z.e2)::int, 'ligacao', sum(z.e3)::int,
                              'reaterro', sum(z.e4)::int, 'recomposicao', sum(z.e5)::int) etapas,
           count(*) filter (where z.e4 = 1 and z.e5 = 0 and z.st is null)::int ens_definir,
           count(*) filter (where z.st = 'aguardando')::int ens_aguardando,
           count(*) filter (where z.st = 'reprovado')::int ens_reprovado
      from (select r.kind, r.gid, coalesce(btrim(r.os_sigos), '') <> '' os, q.status st, e.*
              from "13 - projetos_obra".ramal r
              left join "13 - projetos_obra".proj_reaterro q on q.kind = r.kind and q.gid = r.gid and q.bloco = 'av_ramais › Ramal ' || r.num
              cross join lateral (
                select count(*) n, count(*) filter (where x.etapa = 'escavacao') e1, count(*) filter (where x.etapa = 'assentamento') e2,
                       count(*) filter (where x.etapa = 'ligacao') e3, count(*) filter (where x.etapa = 'reaterro') e4,
                       count(*) filter (where x.etapa = 'recomposicao') e5
                  from "13 - projetos_obra".ramal_etapa x where x.ramal_id = r.id) e) z
     group by 1, 2) t), '[]'::jsonb);
end $f$;

-- ramais de uma rede, com etapas e ensaio
create or replace function public.app_proj_ramais_listar(p_kind text, p_gid bigint) returns jsonb
 language plpgsql stable security definer set search_path to 'public' as $f$
begin
  if auth.uid() is null then raise exception 'nao autenticado'; end if;
  return coalesce((select jsonb_agg(jsonb_build_object('id', r.id, 'num', r.num, 'os_sigos', r.os_sigos, 'hidrometro', r.hidrometro,
      'num_imovel', r.num_imovel, 'matricula', r.matricula, 'a1', r.a1, 'a2', r.a2, 'a3', r.a3, 'p1', r.p1,
      'os_recomp', r.os_recomp, 'os_recomp_em', r.os_recomp_em, 'obs', r.obs,
      'etapas', coalesce((select jsonb_object_agg(e.etapa, jsonb_build_object('em', e.feito_em, 'fotos', to_jsonb(e.fotos), 'obs', e.obs,
                   'ret', e.retroativo, 'reg', e.registrado_em, 'por', e.autor_nome, 'meu', e.autor = auth.uid()))
                   from "13 - projetos_obra".ramal_etapa e where e.ramal_id = r.id), '{}'::jsonb),
      'ensaio', (select jsonb_build_object('id', q.id, 'rotulo', q.rotulo, 'status', q.status, 'status_em', q.status_em, 'pedido_nome', q.pedido_nome,
                   'hist', "13 - projetos_obra".proj_reat_hist(q.id))
                   from "13 - projetos_obra".proj_reaterro q where q.kind = r.kind and q.gid = r.gid and q.bloco = 'av_ramais › Ramal ' || r.num)
      ) order by r.num) from "13 - projetos_obra".ramal r where r.kind = p_kind and r.gid = p_gid), '[]'::jsonb);
end $f$;

create or replace function public.app_proj_ramal_hist(p_id bigint) returns jsonb
 language plpgsql stable security definer set search_path to 'public' as $f$
begin
  if auth.uid() is null then raise exception 'nao autenticado'; end if;
  return coalesce((select jsonb_agg(jsonb_build_object('acao', e.acao, 'dados', e.dados, 'em', e.em, 'por', e.por_nome) order by e.id desc)
                     from "13 - projetos_obra".ramal_evento e where e.ramal_id = p_id), '[]'::jsonb);
end $f$;

-- etapa feita: foto obrigatória, data livre (só não no futuro)
create or replace function public.app_proj_ramal_etapa(p_id bigint, p_etapa text, p_fotos text[], p_obs text default null,
  p_em timestamptz default null, p_lat numeric default null, p_lon numeric default null, p_precisao numeric default null) returns jsonb
 language plpgsql security definer set search_path to 'public' as $f$
declare r "13 - projetos_obra".ramal; e "13 - projetos_obra".ramal_etapa; v_nome text;
begin
  r := "13 - projetos_obra".ramal_abre(p_id, true);
  if p_etapa is null or p_etapa not in ('escavacao','assentamento','ligacao','reaterro','recomposicao') then raise exception 'etapa inválida'; end if;
  if coalesce(cardinality(p_fotos), 0) = 0 or exists (select 1 from unnest(p_fotos) f where f is null or f !~ '^projetos/ramal/.+') then
    raise exception 'tire pelo menos uma foto desta etapa'; end if;
  if cardinality(p_fotos) > 5 then raise exception 'até 5 fotos por etapa'; end if;
  if p_em is not null and p_em > now() + interval '5 minutes' then raise exception 'A data de execução não pode estar no futuro'; end if;
  select * into e from "13 - projetos_obra".ramal_etapa where ramal_id = p_id and etapa = p_etapa;
  if found then
    if e.fotos = p_fotos then return to_jsonb(e); end if;   -- reenvio
    raise exception 'esta etapa do Ramal % já foi registrada por %', r.num, coalesce(e.autor_nome, 'outra pessoa');
  end if;
  if p_precisao is null or p_precisao > 50 then p_lat := null; p_lon := null; p_precisao := null; end if;
  select coalesce(nome, email) into v_nome from public.perfil where id = auth.uid();
  insert into "13 - projetos_obra".ramal_etapa (ramal_id, etapa, feito_em, fotos, obs, retroativo, autor, autor_nome, lat, lon, gps_precisao)
  values (p_id, p_etapa, coalesce(p_em, now()), p_fotos, nullif(btrim(p_obs), ''), p_em is not null, auth.uid(), v_nome, p_lat, p_lon, p_precisao)
  returning * into e;
  perform "13 - projetos_obra".ramal_log(r, 'etapa', jsonb_build_object('etapa', p_etapa, 'feito_em', e.feito_em, 'fotos', to_jsonb(p_fotos), 'obs', e.obs));
  return to_jsonb(e);
end $f$;

-- desfazer: quem registrou, na primeira hora, sem motivo; depois disso com motivo. As fotos ficam no histórico
create or replace function public.app_proj_ramal_etapa_desfazer(p_id bigint, p_etapa text, p_motivo text default null) returns jsonb
 language plpgsql security definer set search_path to 'public' as $f$
declare r "13 - projetos_obra".ramal; e "13 - projetos_obra".ramal_etapa; q "13 - projetos_obra".proj_reaterro;
begin
  r := "13 - projetos_obra".ramal_abre(p_id, false);
  select * into e from "13 - projetos_obra".ramal_etapa where ramal_id = p_id and etapa = p_etapa;
  if not found then raise exception 'esta etapa não está registrada'; end if;
  if not (e.autor is not distinct from auth.uid() and e.registrado_em > now() - interval '1 hour') and coalesce(length(btrim(p_motivo)), 0) < 3 then
    raise exception 'informe o motivo para desfazer'; end if;
  if p_etapa = 'reaterro' then
    q := "13 - projetos_obra".ramal_reat(r.kind, r.gid, r.num);
    if q.status in ('aguardando', 'aprovado', 'reprovado') then raise exception 'o reaterro deste ramal já foi para o ensaio da Qualidade'; end if;
  end if;
  delete from "13 - projetos_obra".ramal_etapa where ramal_id = p_id and etapa = p_etapa;
  perform "13 - projetos_obra".ramal_log(r, 'desfeita', to_jsonb(e) || jsonb_build_object('motivo', nullif(btrim(p_motivo), '')));
  return jsonb_build_object('ok', true);
end $f$;

-- ficha do ramal (só as chaves enviadas mudam; vazio limpa)
create or replace function public.app_proj_ramal_dados(p_id bigint, p_dados jsonb) returns jsonb
 language plpgsql security definer set search_path to 'public' as $f$
declare r "13 - projetos_obra".ramal; n "13 - projetos_obra".ramal; k text; v text; v_d jsonb := '{}'::jsonb;
begin
  r := "13 - projetos_obra".ramal_abre(p_id, false); n := r;
  if jsonb_typeof(p_dados) is distinct from 'object' then raise exception 'dados inválidos'; end if;
  for k, v in select key, nullif(btrim(value), '') from jsonb_each_text(p_dados) loop
    if k not in ('os_sigos','hidrometro','num_imovel','a1','a2','a3','p1','os_recomp','obs') then raise exception 'campo inválido: %', k; end if;
    if length(v) > (case k when 'obs' then 500 else 60 end) then raise exception 'texto longo demais em %', k; end if;
    if (to_jsonb(r)->>k) is distinct from v then v_d := v_d || jsonb_build_object(k, jsonb_build_array(to_jsonb(r)->k, v)); end if;
    n := jsonb_populate_record(n, jsonb_build_object(k, v));
  end loop;
  if v_d = '{}'::jsonb then return to_jsonb(r); end if;
  update "13 - projetos_obra".ramal set os_sigos = n.os_sigos, hidrometro = n.hidrometro, num_imovel = n.num_imovel,
         a1 = n.a1, a2 = n.a2, a3 = n.a3, p1 = n.p1, os_recomp = n.os_recomp, obs = n.obs,
         os_recomp_em = case when n.os_recomp is null then null when n.os_recomp is distinct from r.os_recomp then now() else os_recomp_em end,
         atualizado_em = now(), atualizado_por = auth.uid()
   where id = p_id returning * into n;
  perform "13 - projetos_obra".ramal_log(n, 'dados', v_d);
  return to_jsonb(n);
end $f$;

-- Obras acrescenta ramais (a qualquer momento da obra)
create or replace function public.app_proj_ramal_add(p_kind text, p_gid bigint, p_qtd int default 1) returns jsonb
 language plpgsql security definer set search_path to 'public' as $f$
declare v_id uuid := auth.uid(); v_tipo text; v_m int; v_n int; c jsonb; r "13 - projetos_obra".ramal;
begin
  if v_id is null then raise exception 'nao autenticado'; end if;
  if not "13 - projetos_obra".proj_obras_pode(v_id) then raise exception 'sem permissão (Projetos · responsáveis de obras)'; end if;
  if p_qtd is null or p_qtd < 1 or p_qtd > 50 then raise exception 'adicione de 1 a 50 ramais por vez'; end if;
  select tipo into v_tipo from "13 - projetos_obra".vw_iv where kind = p_kind and gid = p_gid;
  if v_tipo is null or v_tipo not in ('hdd', 'vca') then raise exception 'só intervenção de rede tem ramais'; end if;
  c := "13 - projetos_obra".proj_calc(p_kind, p_gid);
  if not coalesce((c->'aberta'->>'4')::boolean, false) then raise exception 'a execução desta intervenção ainda não foi liberada'; end if;
  perform pg_advisory_xact_lock(hashtext('ramal|' || p_kind || '|' || p_gid));
  -- número nunca reaproveitado de ramal removido que deixou pedido de ensaio ou histórico
  select greatest(coalesce((select max(num) from "13 - projetos_obra".ramal where kind = p_kind and gid = p_gid), 0),
                  coalesce((select max(num) from "13 - projetos_obra".ramal_evento where kind = p_kind and gid = p_gid), 0)) into v_m;
  select count(*) into v_n from "13 - projetos_obra".ramal where kind = p_kind and gid = p_gid;
  if v_n + p_qtd > 500 then raise exception 'limite de 500 ramais por rede'; end if;
  for r in insert into "13 - projetos_obra".ramal (kind, gid, num, criado_por)
           select p_kind, p_gid, v_m + g, v_id from generate_series(1, p_qtd) g returning * loop
    perform "13 - projetos_obra".ramal_log(r, 'criado', '{}'::jsonb);
  end loop;
  return jsonb_build_object('ok', true, 'total', v_n + p_qtd);
end $f$;

create or replace function public.app_proj_ramal_remover(p_id bigint) returns jsonb
 language plpgsql security definer set search_path to 'public' as $f$
declare r "13 - projetos_obra".ramal; q "13 - projetos_obra".proj_reaterro;
begin
  r := "13 - projetos_obra".ramal_abre(p_id, false);
  if exists (select 1 from "13 - projetos_obra".ramal_etapa where ramal_id = p_id) then raise exception 'o Ramal % já tem etapa executada e não pode ser removido', r.num; end if;
  q := "13 - projetos_obra".ramal_reat(r.kind, r.gid, r.num);
  if q.id is not null then raise exception 'o Ramal % já tem ensaio e não pode ser removido', r.num; end if;
  perform "13 - projetos_obra".ramal_log(r, 'removido', to_jsonb(r));
  delete from "13 - projetos_obra".ramal where id = p_id;
  return jsonb_build_object('ok', true);
end $f$;

-- "É necessário ensaio de compactação?" por ramal (informativo, igual às valas). Cai na mesma fila da Qualidade
create or replace function public.app_proj_ramal_ensaio(p_id bigint, p_necessita boolean, p_lat numeric default null, p_lon numeric default null, p_precisao numeric default null) returns jsonb
 language plpgsql security definer set search_path to 'public' as $f$
declare v_id uuid := auth.uid(); v_nome text; r "13 - projetos_obra".ramal; q "13 - projetos_obra".proj_reaterro;
begin
  r := "13 - projetos_obra".ramal_abre(p_id, true);
  if p_necessita is null then raise exception 'responda se é necessário ensaio de compactação'; end if;
  if not exists (select 1 from "13 - projetos_obra".ramal_etapa where ramal_id = p_id and etapa = 'reaterro') then raise exception 'o reaterro deste ramal ainda não foi registrado'; end if;
  if p_precisao is null or p_precisao > 50 then p_lat := null; p_lon := null; p_precisao := null; end if;
  select coalesce(nome, email) into v_nome from public.perfil where id = v_id;
  select * into q from "13 - projetos_obra".proj_reaterro where kind = r.kind and gid = r.gid and bloco = 'av_ramais › Ramal ' || r.num for update;
  if found then
    if (p_necessita and q.status = 'aguardando') or (not p_necessita and q.status = 'dispensado') then return to_jsonb(q); end if;
    if p_necessita and q.status = 'dispensado' then
      if exists (select 1 from "13 - projetos_obra".ramal_etapa where ramal_id = p_id and etapa = 'recomposicao') then raise exception 'o pavimento deste ramal já foi registrado — não dá mais para pedir o ensaio'; end if;
      update "13 - projetos_obra".proj_reaterro set status = 'aguardando', status_em = now(), pedido_em = now(), pedido_por = v_id, pedido_nome = v_nome, ult_por = v_id,
             lat = coalesce(p_lat, lat), lon = coalesce(p_lon, lon), gps_precisao = coalesce(p_precisao, gps_precisao) where id = q.id returning * into q;
      insert into "8 - coleta_campo".pav_reaterro_evento (proj_reaterro_id, evento, por_uuid, por_nome) values (q.id, 'pedido', v_id, v_nome);
      return to_jsonb(q);
    end if;
    if q.status = 'reprovado' then raise exception 'o ensaio foi reprovado — informe quando o reaterro foi refeito'; end if;
    if q.status = 'aguardando' then raise exception 'o ensaio já foi pedido à Qualidade'; end if;
    raise exception 'o reaterro deste ramal já foi aprovado';
  end if;
  if p_lat is null then   -- sem GPS agora: posição de onde as etapas foram registradas
    select e.lat, e.lon, e.gps_precisao into p_lat, p_lon, p_precisao from "13 - projetos_obra".ramal_etapa e
     where e.ramal_id = p_id and e.lat is not null order by (e.etapa = 'reaterro') desc, e.registrado_em desc limit 1;
  end if;
  insert into "13 - projetos_obra".proj_reaterro (kind, gid, bloco, rotulo, status, status_em, pedido_em, pedido_por, pedido_nome, ult_por, lat, lon, gps_precisao)
  values (r.kind, r.gid, 'av_ramais › Ramal ' || r.num, 'Ramais › Ramal ' || r.num, case when p_necessita then 'aguardando' else 'dispensado' end,
          now(), now(), v_id, v_nome, v_id, p_lat, p_lon, p_precisao) returning * into q;
  insert into "8 - coleta_campo".pav_reaterro_evento (proj_reaterro_id, evento, por_uuid, por_nome)
  values (q.id, case when p_necessita then 'pedido' else 'nao' end, v_id, v_nome);
  return to_jsonb(q);
end $f$;

do $g$
declare f text;
begin
  foreach f in array array['app_proj_ramais_resumo()','app_proj_ramais_listar(text,bigint)','app_proj_ramal_hist(bigint)',
    'app_proj_ramal_etapa(bigint,text,text[],text,timestamptz,numeric,numeric,numeric)','app_proj_ramal_etapa_desfazer(bigint,text,text)',
    'app_proj_ramal_dados(bigint,jsonb)','app_proj_ramal_add(text,bigint,int)','app_proj_ramal_remover(bigint)',
    'app_proj_ramal_ensaio(bigint,boolean,numeric,numeric,numeric)'] loop
    execute 'revoke all on function public.' || f || ' from public, anon';
    execute 'grant execute on function public.' || f || ' to authenticated';
  end loop;
end $g$;

-- fila da Qualidade: as fotos do reaterro do ramal aparecem como origem do pedido
do $m$
declare d text; a text; b text;
begin
  d := pg_get_functiondef('public.app_qual_reaterro_fila(text)'::regprocedure);
  if position('ramal_etapa' in d) = 0 then
    a := $x$'origem',(select coalesce($x$; b := $x$order by a.ts desc limit 10) a)$x$;
    if (length(d) - length(replace(d, a, ''))) / length(a) <> 1 or (length(d) - length(replace(d, b, ''))) / length(b) <> 1 then raise exception 'fila: trecho não achado'; end if;
    d := replace(d, a, $x$'origem',case when r.bloco like 'av_ramais › %' then (select coalesce(jsonb_agg(jsonb_build_object('em',e.feito_em,'caminho',r.rotulo || ' › Reaterro',
                         'valor',100,'unidade','%','por',e.autor_nome,'obs',e.obs,'fotos',to_jsonb(e.fotos))), '[]'::jsonb)
                         from "13 - projetos_obra".ramal m join "13 - projetos_obra".ramal_etapa e on e.ramal_id = m.id and e.etapa = 'reaterro'
                        where m.kind = r.kind and m.gid = r.gid and r.bloco = 'av_ramais › Ramal ' || m.num) else (select coalesce($x$);
    execute replace(d, b, b || ' end');
  end if;
end $m$;
