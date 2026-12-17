-- Projetos · 6 · Medição: metragem do puxamento + pendência (2026-12-11)
-- Sobre docs/migracao_proj_medicao.sql (2026-12-10):
--  - usa_puxamento: rede sem as built pode usar a metragem lançada no Puxamento da tubulação (HDD; Assentamento de
--    tubulação na VCA) como metragem final da intervenção. O as built, quando existir, sempre prevalece (regra no front).
--  - pendencia (+ pendencia_obs): a intervenção foi liberada para medição mas ainda tem pendência — p/ rastrear o que
--    ficou "para trás". Só existe com liberado; desmarcar a liberação limpa a pendência.
--  - app_proj_medicao_set ganha p_usa_puxamento / p_pendencia / p_pendencia_obs (null = mantém o valor atual, então a
--    tela antiga em cache não apaga os campos novos). drop + create: parâmetro novo cria overload (MODULOS §0.6).

alter table "13 - projetos_obra".intervencao_medicao
  add column if not exists usa_puxamento boolean not null default false,
  add column if not exists pendencia boolean not null default false,
  add column if not exists pendencia_obs text;
alter table "13 - projetos_obra".intervencao_medicao drop constraint if exists intervencao_medicao_pend_check;
alter table "13 - projetos_obra".intervencao_medicao add constraint intervencao_medicao_pend_check check (liberado or not pendencia);
alter table "13 - projetos_obra".intervencao_medicao_evento
  add column if not exists usa_puxamento boolean,
  add column if not exists pendencia boolean,
  add column if not exists pendencia_obs text;

create or replace function "13 - projetos_obra".proj_medicao_json(p_kind text, p_gid bigint)
returns jsonb language sql stable security definer set search_path to 'public' as $$
  select jsonb_build_object('liberado', m.liberado, 'data', m.liberado_data, 'medicao', m.medicao, 'por', m.por_nome, 'em', m.em,
                            'usa_pux', m.usa_puxamento, 'pend', m.pendencia, 'pend_obs', m.pendencia_obs)
    from "13 - projetos_obra".intervencao_medicao m where m.kind = p_kind and m.gid = p_gid
$$;
revoke all on function "13 - projetos_obra".proj_medicao_json(text, bigint) from public, anon, authenticated;

drop function if exists public.app_proj_medicao_set(text, bigint, boolean, date, int);
create or replace function public.app_proj_medicao_set(p_kind text, p_gid bigint, p_liberado boolean, p_data date default null,
  p_medicao int default null, p_usa_puxamento boolean default null, p_pendencia boolean default null, p_pendencia_obs text default null)
returns jsonb language plpgsql security definer set search_path to 'public' as $$
declare v_id uuid := auth.uid(); v_nome text; v_old "13 - projetos_obra".intervencao_medicao; v_lib boolean;
  v_pux boolean; v_pend boolean; v_obs text;
begin
  if v_id is null then raise exception 'nao autenticado'; end if;
  if not "13 - projetos_obra".proj_obras_pode(v_id) then raise exception 'só o responsável de obras marca a liberação para medição'; end if;
  if not exists (select 1 from "13 - projetos_obra".vw_iv where kind = p_kind and gid = p_gid) then raise exception 'intervenção não encontrada'; end if;
  v_lib := coalesce(p_liberado, false);
  if v_lib then
    if p_data is null then raise exception 'informe a data da liberação'; end if;
    if p_data > (now() at time zone 'America/Sao_Paulo')::date then raise exception 'a data da liberação não pode ser futura'; end if;
    if p_medicao is not null and (p_medicao < 1 or p_medicao > 120) then raise exception 'medição inválida'; end if;
  elsif p_medicao is not null then raise exception 'marque como liberado antes de informar a medição';
  end if;
  select * into v_old from "13 - projetos_obra".intervencao_medicao where kind = p_kind and gid = p_gid;
  v_pux := coalesce(p_usa_puxamento, v_old.usa_puxamento, false);
  v_pend := v_lib and coalesce(p_pendencia, v_old.pendencia, false);
  if p_pendencia is not null and p_pendencia and not v_lib then raise exception 'a pendência só vale para intervenção liberada para medição'; end if;
  v_obs := case when v_pend then nullif(btrim(coalesce(p_pendencia_obs, v_old.pendencia_obs, '')), '') end;
  select coalesce(nullif(btrim(nome), ''), email) into v_nome from public.perfil where id = v_id;
  insert into "13 - projetos_obra".intervencao_medicao as m (kind, gid, liberado, liberado_data, medicao, usa_puxamento, pendencia, pendencia_obs, por_uuid, por_nome, em)
  values (p_kind, p_gid, v_lib, case when v_lib then p_data end, case when v_lib then p_medicao end, v_pux, v_pend, v_obs, v_id, v_nome, now())
  on conflict (kind, gid) do update set liberado = excluded.liberado, liberado_data = excluded.liberado_data,
    medicao = excluded.medicao, usa_puxamento = excluded.usa_puxamento, pendencia = excluded.pendencia,
    pendencia_obs = excluded.pendencia_obs, por_uuid = excluded.por_uuid, por_nome = excluded.por_nome, em = excluded.em;
  insert into "13 - projetos_obra".intervencao_medicao_evento (kind, gid, liberado, liberado_data, medicao, usa_puxamento, pendencia, pendencia_obs, por_uuid, por_nome)
  values (p_kind, p_gid, v_lib, case when v_lib then p_data end, case when v_lib then p_medicao end, v_pux, v_pend, v_obs, v_id, v_nome);
  return "13 - projetos_obra".proj_medicao_json(p_kind, p_gid);
end $$;
revoke all on function public.app_proj_medicao_set(text, bigint, boolean, date, int, boolean, boolean, text) from public, anon;
grant execute on function public.app_proj_medicao_set(text, bigint, boolean, date, int, boolean, boolean, text) to authenticated;
