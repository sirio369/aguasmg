-- Projetos › ramais — FASE 6 (2026-12-02): cadastro do imóvel antes da execução, OS da substituição + da recomposição
-- com situação no SIGOS e o módulo "Ramal de intervenções" (lista dos ramais habilitados).
-- Depende de migracao_proj_ramais_1 a _5. Só acrescenta colunas/funções; nenhum ramal tem etapa hoje (a trava não pega ninguém no meio).
--
-- Cadastro do imóvel (obrigatório para lançar qualquer etapa): matrícula (do cadastro de ligações), foto da fachada,
-- foto do cavalete, foto do HD e nº do HD (coluna hidrometro, que passa a ser o HD encontrado no imóvel).
-- Completo → cad_em/cad_por (habilitado). Depois da 1ª etapa o cadastro não pode voltar a ficar incompleto.
-- Finalizado = OS da substituição (os_sigos) E OS da recomposição (os_recomp) executadas no SIGOS. As etapas seguem
-- lançadas no AcquaHub; 5 etapas sem as 2 OS executadas = "executado · aguardando SIGOS".

alter table "13 - projetos_obra".ramal
  add column if not exists foto_fachada text, add column if not exists foto_cavalete text, add column if not exists foto_hd text,
  add column if not exists cad_lat numeric, add column if not exists cad_lon numeric, add column if not exists cad_precisao numeric,
  add column if not exists cad_em timestamptz, add column if not exists cad_por uuid;

-- o que falta no cadastro do imóvel (null = completo)
create or replace function "13 - projetos_obra".ramal_cad_falta(p_r "13 - projetos_obra".ramal) returns text
 language sql immutable set search_path to 'public' as $f$
  select nullif(concat_ws(', ',
    case when p_r.matricula is null then 'matrícula' end,
    case when p_r.foto_fachada is null then 'foto da fachada' end,
    case when p_r.foto_cavalete is null then 'foto do cavalete' end,
    case when p_r.foto_hd is null then 'foto do HD' end,
    case when nullif(btrim(p_r.hidrometro), '') is null then 'nº do HD' end), '');
$f$;
revoke all on function "13 - projetos_obra".ramal_cad_falta("13 - projetos_obra".ramal) from public, anon, authenticated;

-- habilita/desabilita sozinho; com etapa lançada o cadastro não pode ficar incompleto
create or replace function "13 - projetos_obra".ramal_trg_cad() returns trigger
 language plpgsql security definer set search_path to 'public' as $f$
declare v_falta text := "13 - projetos_obra".ramal_cad_falta(new);
begin
  if v_falta is null then
    if new.cad_em is null then new.cad_em := now(); new.cad_por := auth.uid(); end if;
  else
    if tg_op = 'UPDATE' and old.cad_em is not null and exists (select 1 from "13 - projetos_obra".ramal_etapa where ramal_id = new.id) then
      raise exception 'o Ramal % já está em execução: o cadastro do imóvel não pode ficar sem %', new.num, v_falta; end if;
    new.cad_em := null; new.cad_por := null;
  end if;
  return new;
end $f$;
drop trigger if exists ramal_cad on "13 - projetos_obra".ramal;
create trigger ramal_cad before insert or update on "13 - projetos_obra".ramal for each row execute function "13 - projetos_obra".ramal_trg_cad();

-- situação de uma OS no SIGOS: {sit: executada|pendente|encerrada_sem_execucao|nao_encontrada|invalida, st, ex}
create or replace function "13 - projetos_obra".ramal_sg(p_os text) returns jsonb
 language sql stable security definer set search_path to 'public' as $f$
  select case when nullif(btrim(p_os), '') is null then null
              when public.sigos_os_base(p_os) is null then jsonb_build_object('sit', 'invalida')
              else coalesce((select jsonb_build_object('sit', s.situacao, 'st', s.status_sigos, 'ex', s.data_execucao)
                               from "17 - sigos".vw_os_situacao s where s.base = public.sigos_os_base(p_os)),
                            jsonb_build_object('sit', 'nao_encontrada')) end;
$f$;
revoke all on function "13 - projetos_obra".ramal_sg(text) from public, anon, authenticated;

-- ramal → objeto da tela (lista de uma rede e módulo Ramal de intervenções usam o mesmo)
create or replace function "13 - projetos_obra".ramal_json(p_r "13 - projetos_obra".ramal) returns jsonb
 language sql stable security definer set search_path to 'public' as $f$
  select jsonb_build_object('id', r.id, 'kind', r.kind, 'gid', r.gid, 'num', r.num, 'os_sigos', r.os_sigos, 'hidrometro', r.hidrometro,
      'num_imovel', r.num_imovel, 'matricula', r.matricula, 'a1', r.a1, 'a2', r.a2, 'a3', r.a3, 'p1', r.p1,
      'os_recomp', r.os_recomp, 'os_recomp_em', r.os_recomp_em, 'obs', r.obs,
      'foto_fachada', r.foto_fachada, 'foto_cavalete', r.foto_cavalete, 'foto_hd', r.foto_hd,
      'cad_gps', case when r.cad_lat is not null then jsonb_build_array(r.cad_lat, r.cad_lon) end,
      'cad_em', r.cad_em, 'cad_nome', (select coalesce(p.nome, p.email) from public.perfil p where p.id = r.cad_por),
      'cad_falta', "13 - projetos_obra".ramal_cad_falta(p_r),
      'sg', jsonb_build_object('os', "13 - projetos_obra".ramal_sg(r.os_sigos), 'rec', "13 - projetos_obra".ramal_sg(r.os_recomp)),
      'lig', (select jsonb_build_object('m', c.matricula, 'end', c.endereco, 'sit', c.situacao, 'bairro', c.bairro, 'comp', nullif(btrim(c.complemento), ''),
                       'lat', st_y(st_transform(c.geom, 4326)), 'lon', st_x(st_transform(c.geom, 4326)),
                       'hd', (select nullif(btrim(h.num_hidr), '') from "11 - perdas_nrw".hd_cadastro h where h.matricula = c.matricula limit 1))
                from "0 - vitrine_gis".vw_gis_cadastro_comercial c where c.matricula = r.matricula limit 1),
      'gps', (select jsonb_build_array(e.lat, e.lon) from "13 - projetos_obra".ramal_etapa e
               where e.ramal_id = r.id and e.lat is not null and e.lon is not null order by e.gps_precisao nulls last, e.feito_em desc limit 1),
      'etapas', coalesce((select jsonb_object_agg(e.etapa, jsonb_build_object('em', e.feito_em, 'fotos', to_jsonb(e.fotos), 'obs', e.obs,
                   'ret', e.retroativo, 'reg', e.registrado_em, 'por', e.autor_nome, 'meu', e.autor = auth.uid()))
                   from "13 - projetos_obra".ramal_etapa e where e.ramal_id = r.id), '{}'::jsonb),
      'ensaio', (select jsonb_build_object('id', q.id, 'rotulo', q.rotulo, 'status', q.status, 'status_em', q.status_em, 'pedido_nome', q.pedido_nome,
                   'hist', "13 - projetos_obra".proj_reat_hist(q.id))
                   from "13 - projetos_obra".proj_reaterro q where q.kind = r.kind and q.gid = r.gid and q.bloco = 'av_ramais › Ramal ' || r.num))
  from (select p_r.*) r;
$f$;
revoke all on function "13 - projetos_obra".ramal_json("13 - projetos_obra".ramal) from public, anon, authenticated;

create or replace function public.app_proj_ramais_listar(p_kind text, p_gid bigint) returns jsonb
 language plpgsql stable security definer set search_path to 'public' as $f$
begin
  if auth.uid() is null then raise exception 'nao autenticado'; end if;
  return coalesce((select jsonb_agg("13 - projetos_obra".ramal_json(r) order by r.num)
                     from "13 - projetos_obra".ramal r where r.kind = p_kind and r.gid = p_gid), '[]'::jsonb);
end $f$;

-- módulo "Ramal de intervenções": só os ramais com o cadastro do imóvel completo (habilitados), de todas as redes
create or replace function public.app_proj_ramais_exec() returns jsonb
 language plpgsql stable security definer set search_path to 'public' as $f$
begin
  if auth.uid() is null then raise exception 'nao autenticado'; end if;
  return coalesce((select jsonb_agg("13 - projetos_obra".ramal_json(r) || jsonb_build_object('iv', v.id, 'cons', v.consorcio, 'tipo', v.tipo)
                                    order by v.id, r.num)
                     from "13 - projetos_obra".ramal r left join "13 - projetos_obra".vw_iv v on v.kind = r.kind and v.gid = r.gid
                    where r.cad_em is not null), '[]'::jsonb);
end $f$;

-- foto do cadastro do imóvel (fachada / cavalete / HD). A da fachada guarda também onde o imóvel está (GPS ≤ 50 m)
create or replace function public.app_proj_ramal_cad_foto(p_id bigint, p_tipo text, p_foto text,
  p_lat numeric default null, p_lon numeric default null, p_precisao numeric default null) returns jsonb
 language plpgsql security definer set search_path to 'public' as $f$
declare r "13 - projetos_obra".ramal; n "13 - projetos_obra".ramal; v_ant text;
begin
  r := "13 - projetos_obra".ramal_abre(p_id, false);
  if p_tipo is null or p_tipo not in ('fachada', 'cavalete', 'hd') then raise exception 'foto inválida'; end if;
  if p_foto is null or p_foto !~ '^projetos/ramal/.+' then raise exception 'tire a foto'; end if;
  v_ant := to_jsonb(r)->>('foto_' || p_tipo);
  if v_ant = p_foto then return "13 - projetos_obra".ramal_json(r); end if;   -- reenvio
  if p_precisao is null or p_precisao > 50 then p_lat := null; p_lon := null; p_precisao := null; end if;
  update "13 - projetos_obra".ramal set
         foto_fachada = case when p_tipo = 'fachada' then p_foto else foto_fachada end,
         foto_cavalete = case when p_tipo = 'cavalete' then p_foto else foto_cavalete end,
         foto_hd = case when p_tipo = 'hd' then p_foto else foto_hd end,
         cad_lat = case when p_tipo = 'fachada' and p_lat is not null then p_lat else cad_lat end,
         cad_lon = case when p_tipo = 'fachada' and p_lat is not null then p_lon else cad_lon end,
         cad_precisao = case when p_tipo = 'fachada' and p_lat is not null then p_precisao else cad_precisao end,
         atualizado_em = now(), atualizado_por = auth.uid()
   where id = p_id returning * into n;
  perform "13 - projetos_obra".ramal_log(n, 'dados', jsonb_build_object('foto_' || p_tipo, jsonb_build_array(v_ant, p_foto)));
  return "13 - projetos_obra".ramal_json(n);
end $f$;

-- resumo por rede: + habilitados (cadastro completo) e finalizados (as 2 OS executadas no SIGOS)
create or replace function public.app_proj_ramais_resumo() returns jsonb
 language plpgsql stable security definer set search_path to 'public' as $f$
begin
  if auth.uid() is null then raise exception 'nao autenticado'; end if;
  return coalesce((select jsonb_agg(to_jsonb(t)) from (
    select z.kind, z.gid, count(*)::int total, count(*) filter (where z.n = 5)::int feitos,
           count(*) filter (where z.n between 1 and 4)::int andamento, round(avg(z.n) * 20)::int pct,
           count(*) filter (where z.os)::int com_os,
           count(*) filter (where z.cad)::int habil,
           count(*) filter (where z.fim)::int final,
           jsonb_build_object('escavacao', sum(z.e1)::int, 'assentamento', sum(z.e2)::int, 'ligacao', sum(z.e3)::int,
                              'reaterro', sum(z.e4)::int, 'recomposicao', sum(z.e5)::int) etapas,
           count(*) filter (where z.e4 = 1 and z.e5 = 0 and z.st is null)::int ens_definir,
           count(*) filter (where z.st = 'aguardando')::int ens_aguardando,
           count(*) filter (where z.st = 'reprovado')::int ens_reprovado
      from (select r.kind, r.gid, coalesce(btrim(r.os_sigos), '') <> '' os, r.cad_em is not null cad,
                   coalesce(("13 - projetos_obra".ramal_sg(r.os_sigos)->>'sit') = 'executada'
                        and ("13 - projetos_obra".ramal_sg(r.os_recomp)->>'sit') = 'executada', false) fim,
                   q.status st, e.*
              from "13 - projetos_obra".ramal r
              left join "13 - projetos_obra".proj_reaterro q on q.kind = r.kind and q.gid = r.gid and q.bloco = 'av_ramais › Ramal ' || r.num
              cross join lateral (
                select count(*) n, count(*) filter (where x.etapa = 'escavacao') e1, count(*) filter (where x.etapa = 'assentamento') e2,
                       count(*) filter (where x.etapa = 'ligacao') e3, count(*) filter (where x.etapa = 'reaterro') e4,
                       count(*) filter (where x.etapa = 'recomposicao') e5
                  from "13 - projetos_obra".ramal_etapa x where x.ramal_id = r.id) e) z
     group by 1, 2) t), '[]'::jsonb);
end $f$;

-- trava: etapa só com o cadastro do imóvel completo
do $m$
declare d text; a text := $x$r := "13 - projetos_obra".ramal_abre(p_id, true);$x$;
begin
  d := pg_get_functiondef('public.app_proj_ramal_etapa(bigint,text,text[],text,timestamptz,numeric,numeric,numeric)'::regprocedure);
  if position('ramal_cad_falta' in d) = 0 then
    if (length(d) - length(replace(d, a, ''))) / length(a) <> 1 then raise exception 'etapa: trecho não achado'; end if;
    execute replace(d, a, a || $x$
  if "13 - projetos_obra".ramal_cad_falta(r) is not null then
    raise exception 'Ramal %: complete o cadastro do imóvel antes de executar (falta %)', r.num, "13 - projetos_obra".ramal_cad_falta(r); end if;$x$);
  end if;
end $m$;

do $g$
declare f text;
begin
  foreach f in array array['app_proj_ramais_listar(text,bigint)','app_proj_ramais_exec()','app_proj_ramais_resumo()',
    'app_proj_ramal_cad_foto(bigint,text,text,numeric,numeric,numeric)'] loop
    execute 'revoke all on function public.' || f || ' from public, anon';
    execute 'grant execute on function public.' || f || ' to authenticated';
  end loop;
end $g$;
