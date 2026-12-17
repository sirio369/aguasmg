-- Projetos · Liberado para medição (2026-12-10)
-- Depois do Encerramento (fase 5), o responsável de obras marca o que de fato está liberado para medição, com a
-- data da liberação, e em qual medição do contrato a intervenção foi medida (Medição 1 = jul/2026, 1 por mês).
--  - tabela intervencao_medicao (1 linha por intervenção, estado atual) + intervencao_medicao_evento (histórico)
--  - app_proj_medicao_set: só Obras (proj_obras_pode); medição exige liberado; data não futura
--  - app_proj_pipeline_resumo e app_proj_pipeline passam a devolver `medicao` {liberado,data,medicao,por,em}
--    e a lista devolve também `asbuilt_m` (metragem do as built, p/ o Resumo)

create table if not exists "13 - projetos_obra".intervencao_medicao (
  kind text not null, gid bigint not null,
  liberado boolean not null default false,
  liberado_data date,
  medicao int check (medicao is null or medicao between 1 and 120),
  por_uuid uuid, por_nome text, em timestamptz not null default now(),
  primary key (kind, gid),
  check (liberado or (liberado_data is null and medicao is null)),
  check (not liberado or liberado_data is not null)
);
create table if not exists "13 - projetos_obra".intervencao_medicao_evento (
  id bigserial primary key, kind text not null, gid bigint not null,
  liberado boolean not null, liberado_data date, medicao int,
  por_uuid uuid, por_nome text, em timestamptz not null default now()
);
create index if not exists intervencao_medicao_evento_iv on "13 - projetos_obra".intervencao_medicao_evento (kind, gid, em);
alter table "13 - projetos_obra".intervencao_medicao enable row level security;
alter table "13 - projetos_obra".intervencao_medicao_evento enable row level security;
revoke all on "13 - projetos_obra".intervencao_medicao, "13 - projetos_obra".intervencao_medicao_evento from public, anon, authenticated;

-- objeto da medição de uma intervenção (null = nunca marcada)
create or replace function "13 - projetos_obra".proj_medicao_json(p_kind text, p_gid bigint)
returns jsonb language sql stable security definer set search_path to 'public' as $$
  select jsonb_build_object('liberado', m.liberado, 'data', m.liberado_data, 'medicao', m.medicao, 'por', m.por_nome, 'em', m.em)
    from "13 - projetos_obra".intervencao_medicao m where m.kind = p_kind and m.gid = p_gid
$$;
revoke all on function "13 - projetos_obra".proj_medicao_json(text, bigint) from public, anon, authenticated;

create or replace function public.app_proj_medicao_set(p_kind text, p_gid bigint, p_liberado boolean, p_data date default null, p_medicao int default null)
returns jsonb language plpgsql security definer set search_path to 'public' as $$
declare v_id uuid := auth.uid(); v_nome text;
begin
  if v_id is null then raise exception 'nao autenticado'; end if;
  if not "13 - projetos_obra".proj_obras_pode(v_id) then raise exception 'só o responsável de obras marca a liberação para medição'; end if;
  if not exists (select 1 from "13 - projetos_obra".vw_iv where kind = p_kind and gid = p_gid) then raise exception 'intervenção não encontrada'; end if;
  if coalesce(p_liberado, false) then
    if p_data is null then raise exception 'informe a data da liberação'; end if;
    if p_data > (now() at time zone 'America/Sao_Paulo')::date then raise exception 'a data da liberação não pode ser futura'; end if;
    if p_medicao is not null and (p_medicao < 1 or p_medicao > 120) then raise exception 'medição inválida'; end if;
  elsif p_medicao is not null then raise exception 'marque como liberado antes de informar a medição';
  end if;
  select coalesce(nullif(btrim(nome), ''), email) into v_nome from public.perfil where id = v_id;
  insert into "13 - projetos_obra".intervencao_medicao as m (kind, gid, liberado, liberado_data, medicao, por_uuid, por_nome, em)
  values (p_kind, p_gid, coalesce(p_liberado, false), case when p_liberado then p_data end, case when p_liberado then p_medicao end, v_id, v_nome, now())
  on conflict (kind, gid) do update set liberado = excluded.liberado, liberado_data = excluded.liberado_data,
    medicao = excluded.medicao, por_uuid = excluded.por_uuid, por_nome = excluded.por_nome, em = excluded.em;
  insert into "13 - projetos_obra".intervencao_medicao_evento (kind, gid, liberado, liberado_data, medicao, por_uuid, por_nome)
  values (p_kind, p_gid, coalesce(p_liberado, false), case when p_liberado then p_data end, case when p_liberado then p_medicao end, v_id, v_nome);
  return "13 - projetos_obra".proj_medicao_json(p_kind, p_gid);
end $$;
revoke all on function public.app_proj_medicao_set(text, bigint, boolean, date, int) from public, anon;
grant execute on function public.app_proj_medicao_set(text, bigint, boolean, date, int) to authenticated;

CREATE OR REPLACE FUNCTION public.app_proj_pipeline_resumo()
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
AS $function$
begin
  if auth.uid() is null then raise exception 'nao autenticado'; end if;
  return coalesce((select jsonb_agg((c - 'itens') || jsonb_build_object('os',
           (select nullif(btrim(e.valor), '') from "13 - projetos_obra".intervencao_etapa e
             where e.kind = c->>'kind' and e.gid = (c->>'gid')::bigint and e.chave = 'os_sigos' limit 1),
           'asbuilt_m',
           (select nullif(btrim(e.valor), '') from "13 - projetos_obra".intervencao_etapa e
             where e.kind = c->>'kind' and e.gid = (c->>'gid')::bigint and e.chave = 'as_built' limit 1),
           'medicao', "13 - projetos_obra".proj_medicao_json(c->>'kind', (c->>'gid')::bigint))
         order by c->>'kind', (c->>'gid')::bigint)
    from (select "13 - projetos_obra".proj_calc(kind, gid) c from "13 - projetos_obra".vw_iv) t where c is not null), '[]'::jsonb);
end $function$;

CREATE OR REPLACE FUNCTION public.app_proj_pipeline(p_kind text, p_gid bigint)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
AS $function$
declare c jsonb;
begin
  if auth.uid() is null then raise exception 'nao autenticado'; end if;
  c := "13 - projetos_obra".proj_calc(p_kind, p_gid);
  if c is null then raise exception 'intervenção não encontrada'; end if;
  return c || jsonb_build_object('medicao', "13 - projetos_obra".proj_medicao_json(p_kind, p_gid),
    'eventos', coalesce((select jsonb_agg(jsonb_build_object('id',e.id,'chave',e.chave,
      'nome',m.nome,'evento',e.evento,'valor',e.valor,'arquivo',e.arquivo,'nome_arquivo',e.nome_arquivo,'folha',e.folha,
      'ativo',e.ativo,'comentario',e.comentario,'por',e.por_nome,'em',e.em) order by e.em, e.id)
    from "13 - projetos_obra".intervencao_etapa_evento e
    left join "13 - projetos_obra".etapa_modelo m on m.tipo = c->>'tipo' and m.chave = e.chave
    where e.kind = p_kind and e.gid = p_gid), '[]'::jsonb));
end $function$;
