-- Projetos › ramais — FASE 9 (2026-12-22): ordem obrigatória das etapas do ramal.
-- 1) cada etapa só depois da anterior; 2) recomposição só com o ensaio resolvido (dispensado ou aprovado pela Qualidade);
-- 3) desfazer só da última para a primeira. Vale só para os ramais: a árvore das redes segue sem trava de ensaio (01/12/2026).

CREATE OR REPLACE FUNCTION public.app_proj_ramal_etapa(p_id bigint, p_etapa text, p_fotos text[], p_obs text DEFAULT NULL::text, p_em timestamp with time zone DEFAULT NULL::timestamp with time zone, p_lat numeric DEFAULT NULL::numeric, p_lon numeric DEFAULT NULL::numeric, p_precisao numeric DEFAULT NULL::numeric)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare r "13 - projetos_obra".ramal; e "13 - projetos_obra".ramal_etapa; v_nome text; q "13 - projetos_obra".proj_reaterro; v_i int;
  v_ord text[] := array['escavacao','assentamento','ligacao','reaterro','recomposicao'];
  v_nom text[] := array['Escavação','Assentamento','Ligação','Reaterro','Recomposição'];
begin
  r := "13 - projetos_obra".ramal_abre(p_id, true);
  if "13 - projetos_obra".ramal_cad_falta(r) is not null then
    raise exception 'Ramal %: complete o cadastro do imóvel antes de executar (falta %)', r.num, "13 - projetos_obra".ramal_cad_falta(r); end if;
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
  -- ordem obrigatória: a etapa anterior já registrada; a recomposição só com o ensaio resolvido
  v_i := array_position(v_ord, p_etapa);
  if v_i > 1 and not exists (select 1 from "13 - projetos_obra".ramal_etapa where ramal_id = p_id and etapa = v_ord[v_i - 1]) then
    raise exception 'Ramal %: registre antes a etapa %', r.num, v_nom[v_i - 1]; end if;
  if p_etapa = 'recomposicao' then
    q := "13 - projetos_obra".ramal_reat(r.kind, r.gid, r.num);
    if q.status is null then raise exception 'Ramal %: responda antes se é necessário ensaio de compactação', r.num;
    elsif q.status = 'aguardando' then raise exception 'Ramal %: aguarde o ensaio de compactação da Qualidade', r.num;
    elsif q.status = 'reprovado' then raise exception 'Ramal %: o reaterro foi reprovado no ensaio. Refaça e aguarde o novo ensaio', r.num; end if;
  end if;
  if p_precisao is null or p_precisao > 50 then p_lat := null; p_lon := null; p_precisao := null; end if;
  select coalesce(nome, email) into v_nome from public.perfil where id = auth.uid();
  insert into "13 - projetos_obra".ramal_etapa (ramal_id, etapa, feito_em, fotos, obs, retroativo, autor, autor_nome, lat, lon, gps_precisao)
  values (p_id, p_etapa, coalesce(p_em, now()), p_fotos, nullif(btrim(p_obs), ''), p_em is not null, auth.uid(), v_nome, p_lat, p_lon, p_precisao)
  returning * into e;
  perform "13 - projetos_obra".ramal_log(r, 'etapa', jsonb_build_object('etapa', p_etapa, 'feito_em', e.feito_em, 'fotos', to_jsonb(p_fotos), 'obs', e.obs));
  return to_jsonb(e);
end $function$;

CREATE OR REPLACE FUNCTION public.app_proj_ramal_etapa_desfazer(p_id bigint, p_etapa text, p_motivo text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare r "13 - projetos_obra".ramal; e "13 - projetos_obra".ramal_etapa; q "13 - projetos_obra".proj_reaterro;
  v_ord text[] := array['escavacao','assentamento','ligacao','reaterro','recomposicao'];
begin
  r := "13 - projetos_obra".ramal_abre(p_id, false);
  select * into e from "13 - projetos_obra".ramal_etapa where ramal_id = p_id and etapa = p_etapa;
  if not found then raise exception 'esta etapa não está registrada'; end if;
  if not (e.autor is not distinct from auth.uid() and e.registrado_em > now() - interval '1 hour') and coalesce(length(btrim(p_motivo)), 0) < 3 then
    raise exception 'informe o motivo para desfazer'; end if;
  if exists (select 1 from "13 - projetos_obra".ramal_etapa x where x.ramal_id = p_id
              and array_position(v_ord, x.etapa) > array_position(v_ord, p_etapa)) then
    raise exception 'desfaça antes as etapas seguintes'; end if;
  if p_etapa = 'reaterro' then
    q := "13 - projetos_obra".ramal_reat(r.kind, r.gid, r.num);
    if q.status in ('aguardando', 'aprovado', 'reprovado') then raise exception 'o reaterro deste ramal já foi para o ensaio da Qualidade'; end if;
  end if;
  delete from "13 - projetos_obra".ramal_etapa where ramal_id = p_id and etapa = p_etapa;
  perform "13 - projetos_obra".ramal_log(r, 'desfeita', to_jsonb(e) || jsonb_build_object('motivo', nullif(btrim(p_motivo), '')));
  return jsonb_build_object('ok', true);
end $function$;
