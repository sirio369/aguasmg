-- Projetos · HDD — Empresa responsável (terceira) na Pré-obra (2026-12-18)
-- Obras informa qual terceira executa o trecho HDD: TechDrill, KGC ou Conexão.
-- Fica fora do cálculo do pipeline (proj_calc): não conta no "x de y" da Pré-obra e não trava nada.
-- Usado nos filtros da tela de Intervenções e do Resumo de execução › Execução.

create table if not exists "13 - projetos_obra".intervencao_empresa (
  kind          text        not null,
  gid           bigint      not null,
  empresa       text        not null check (empresa in ('TechDrill','KGC','Conexão')),
  por_uuid      uuid,
  por_nome      text,
  atualizado_em timestamptz not null default now(),
  primary key (kind, gid)
);
-- histórico (append-only): empresa null = removida
create table if not exists "13 - projetos_obra".intervencao_empresa_evento (
  id       bigserial   primary key,
  kind     text        not null,
  gid      bigint      not null,
  empresa  text,
  por_uuid uuid,
  por_nome text,
  em       timestamptz not null default now()
);
alter table "13 - projetos_obra".intervencao_empresa enable row level security;          -- deny-all: só pelas RPCs
alter table "13 - projetos_obra".intervencao_empresa_evento enable row level security;
revoke all on "13 - projetos_obra".intervencao_empresa, "13 - projetos_obra".intervencao_empresa_evento from anon, authenticated;

-- lista (todas as intervenções com empresa informada)
create or replace function public.app_proj_empresas()
returns jsonb language plpgsql security definer set search_path to 'public' as $$
begin
  if auth.uid() is null then raise exception 'nao autenticado'; end if;
  return coalesce((select jsonb_agg(jsonb_build_object('kind',kind,'gid',gid,'empresa',empresa,'por',por_nome,'em',atualizado_em))
    from "13 - projetos_obra".intervencao_empresa),'[]'::jsonb);
end $$;

-- grava / troca / limpa (p_empresa null ou '') — só HDD, só responsáveis de obras
create or replace function public.app_proj_empresa_set(p_kind text, p_gid bigint, p_empresa text)
returns jsonb language plpgsql security definer set search_path to 'public' as $$
declare v_id uuid := auth.uid(); v_tipo text; v_nome text; v_emp text := nullif(btrim(coalesce(p_empresa,'')),'');
begin
  if v_id is null then raise exception 'nao autenticado'; end if;
  select tipo into v_tipo from "13 - projetos_obra".vw_iv where kind = p_kind and gid = p_gid;
  if v_tipo is null then raise exception 'intervenção não encontrada'; end if;
  if v_tipo <> 'hdd' then raise exception 'empresa responsável só existe nas intervenções HDD'; end if;
  if not "13 - projetos_obra".proj_ator_pode(v_id, 'obra') then raise exception 'sem permissão (responsáveis de obras)'; end if;
  if v_emp is not null and v_emp not in ('TechDrill','KGC','Conexão') then raise exception 'empresa inválida: %', v_emp; end if;
  select coalesce(nome, email) into v_nome from public.perfil where id = v_id;
  if v_emp is null then
    delete from "13 - projetos_obra".intervencao_empresa where kind = p_kind and gid = p_gid;
  else
    insert into "13 - projetos_obra".intervencao_empresa (kind, gid, empresa, por_uuid, por_nome, atualizado_em)
    values (p_kind, p_gid, v_emp, v_id, v_nome, now())
    on conflict (kind, gid) do update set empresa = excluded.empresa, por_uuid = excluded.por_uuid,
      por_nome = excluded.por_nome, atualizado_em = now();
  end if;
  insert into "13 - projetos_obra".intervencao_empresa_evento (kind, gid, empresa, por_uuid, por_nome)
  values (p_kind, p_gid, v_emp, v_id, v_nome);
  return jsonb_build_object('empresa', v_emp, 'por', v_nome, 'em', now());
end $$;

revoke all on function public.app_proj_empresas(), public.app_proj_empresa_set(text, bigint, text) from public, anon;
grant execute on function public.app_proj_empresas(), public.app_proj_empresa_set(text, bigint, text) to authenticated;
