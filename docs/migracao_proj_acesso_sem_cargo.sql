-- Projetos · acesso só pela engrenagem (2026-12-11)
-- Obras e Qualidade deixam de ser liberados pelo cargo: vale admin ou a liberação individual da ⚙️ Projetos · Acessos.
-- Continuidade: quem hoje tinha o acesso só pelo cargo recebe a liberação individual (ninguém perde acesso na virada;
-- dá para tirar depois na engrenagem). A Qualidade é a mesma da Gestão de Pavimento › Ensaios, que também deixa de olhar o cargo.
update public.perfil p set proj_obras_acesso = true
  from "9 - suprimentos".sup_cargo c
 where c.id = p.cargo_id and coalesce(p.ativo, true) and not coalesce(p.proj_obras_acesso, false)
   and c.nome = any("13 - projetos_obra".proj_obras_cargos());
update public.perfil p set qualidade_acesso = true
  from "9 - suprimentos".sup_cargo c
 where c.id = p.cargo_id and coalesce(p.ativo, true) and not coalesce(p.qualidade_acesso, false)
   and c.nome in ('Técnico de Qualidade','Coordenador de QSMSS');

create or replace function "13 - projetos_obra".proj_obras_pode(p_uid uuid)
returns boolean language sql stable security definer set search_path to 'public' as $$
  select exists (select 1 from public.perfil p where p.id = p_uid and coalesce(p.ativo, true)
                 and (p.funcao = 'admin' or coalesce(p.proj_obras_acesso, false)));
$$;
-- quem recebe os avisos de Obras: quem tem a liberação (antes: só quem tinha o cargo)
create or replace function "13 - projetos_obra".proj_obras_uuids()
returns uuid[] language sql stable security definer set search_path to 'public' as $$
  select coalesce(array_agg(p.id), '{}') from public.perfil p
   where coalesce(p.ativo, true) and coalesce(p.proj_obras_acesso, false);
$$;
create or replace function "8 - coleta_campo".pav_qualidade_pode(p_uid uuid)
returns boolean language sql stable security definer set search_path to 'public' as $$
  select exists (select 1 from public.perfil p where p.id = p_uid and coalesce(p.ativo, true)
                 and (p.funcao = 'admin' or coalesce(p.qualidade_acesso, false)));
$$;
create or replace function "8 - coleta_campo".pav_qualidade_uuids()
returns uuid[] language sql stable security definer set search_path to 'public' as $$
  select coalesce(array_agg(p.id), '{}') from public.perfil p
   where coalesce(p.ativo, true) and coalesce(p.qualidade_acesso, false);
$$;
-- tela antiga da Qualidade (Gestão de Pavimento): só admin fica travado
create or replace function public.app_pav_qual_acesso_listar()
returns jsonb language plpgsql security definer set search_path to 'public' as $$
declare v_id uuid := auth.uid();
begin
  if v_id is null then raise exception 'nao autenticado'; end if;
  if not exists (select 1 from public.perfil where id=v_id and funcao='admin') then raise exception 'sem permissão'; end if;
  return coalesce((select jsonb_agg(jsonb_build_object('id',p.id,'nome',coalesce(p.nome,p.email),'email',p.email,'funcao',p.funcao,
      'cargo',c.nome,'acesso',"8 - coleta_campo".pav_qualidade_pode(p.id),'acesso_pelo_cargo',(p.funcao='admin'))
      order by coalesce(p.nome,p.email))
    from public.perfil p left join "9 - suprimentos".sup_cargo c on c.id=p.cargo_id where coalesce(p.ativo,true)),'[]'::jsonb);
end $$;
-- engrenagem do Projetos: sem a coluna "pelo cargo"
create or replace function public.app_proj_acessos_listar()
returns jsonb language plpgsql stable security definer set search_path to 'public' as $$
declare v_id uuid := auth.uid();
begin
  if v_id is null then raise exception 'nao autenticado'; end if;
  if not exists (select 1 from public.perfil where id = v_id and funcao = 'admin') then raise exception 'sem permissão'; end if;
  return coalesce((select jsonb_agg(jsonb_build_object(
      'id', p.id, 'nome', coalesce(nullif(btrim(p.nome), ''), p.email), 'email', p.email, 'cargo', c.nome,
      'admin', p.funcao = 'admin',
      'obras', jsonb_build_object('ind', coalesce(p.proj_obras_acesso, false)),
      'eng',   jsonb_build_object('ind', coalesce(p.proj_sup_acesso, false)),
      'qual',  jsonb_build_object('ind', coalesce(p.qualidade_acesso, false)))
    order by coalesce(nullif(btrim(p.nome), ''), p.email))
    from public.perfil p left join "9 - suprimentos".sup_cargo c on c.id = p.cargo_id
   where coalesce(p.ativo, true)), '[]'::jsonb);
end $$;
