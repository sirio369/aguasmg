-- Projetos · ⚙️ Acessos (2026-12-11)
-- Uma tela (admin) para ver e definir quem atua em cada bloco do Projetos: Obras (lançar avanço, OS, vistoria, liberar para
-- medição, finalizar…), Engenharia (configurar, importar, liberar) e Qualidade (aprovações e ensaios de reaterro).
-- Mostra também quem já tem o acesso pelo cargo ou por ser admin (não dá para tirar por aqui).
--  - Obras: perfil.proj_obras_acesso  | cargo em proj_obras_cargos()  (gate proj_obras_pode)
--  - Engenharia: perfil.proj_sup_acesso                                 (gate proj_eng_pode / ME.proj_sup)
--  - Qualidade: perfil.qualidade_acesso | cargo Técnico de Qualidade / Coordenador de QSMSS (gate pav_qualidade_pode —
--    o mesmo da Gestão de Pavimento › Ensaios)
create or replace function public.app_proj_acessos_listar()
returns jsonb language plpgsql stable security definer set search_path to 'public' as $$
declare v_id uuid := auth.uid();
begin
  if v_id is null then raise exception 'nao autenticado'; end if;
  if not exists (select 1 from public.perfil where id = v_id and funcao = 'admin') then raise exception 'sem permissão'; end if;
  return coalesce((select jsonb_agg(jsonb_build_object(
      'id', p.id, 'nome', coalesce(nullif(btrim(p.nome), ''), p.email), 'email', p.email, 'cargo', c.nome,
      'admin', p.funcao = 'admin',
      'obras', jsonb_build_object('ind', coalesce(p.proj_obras_acesso, false), 'cargo', coalesce(c.nome = any("13 - projetos_obra".proj_obras_cargos()), false)),
      'eng',   jsonb_build_object('ind', coalesce(p.proj_sup_acesso, false), 'cargo', false),
      'qual',  jsonb_build_object('ind', coalesce(p.qualidade_acesso, false), 'cargo', coalesce(c.nome in ('Técnico de Qualidade','Coordenador de QSMSS'), false)))
    order by coalesce(nullif(btrim(p.nome), ''), p.email))
    from public.perfil p left join "9 - suprimentos".sup_cargo c on c.id = p.cargo_id
   where coalesce(p.ativo, true)), '[]'::jsonb);
end $$;
revoke all on function public.app_proj_acessos_listar() from public, anon;
grant execute on function public.app_proj_acessos_listar() to authenticated;

create or replace function public.app_proj_acessos_set(p_uuid uuid, p_papel text, p_on boolean)
returns void language plpgsql security definer set search_path to 'public' as $$
declare v_id uuid := auth.uid();
begin
  if v_id is null then raise exception 'nao autenticado'; end if;
  if not exists (select 1 from public.perfil where id = v_id and funcao = 'admin') then raise exception 'sem permissão'; end if;
  if p_papel = 'obras' then update public.perfil set proj_obras_acesso = coalesce(p_on, false) where id = p_uuid;
  elsif p_papel = 'eng' then update public.perfil set proj_sup_acesso = coalesce(p_on, false) where id = p_uuid;
  elsif p_papel = 'qual' then update public.perfil set qualidade_acesso = coalesce(p_on, false) where id = p_uuid;
  else raise exception 'papel inválido';
  end if;
  if not found then raise exception 'usuário não encontrado'; end if;
end $$;
revoke all on function public.app_proj_acessos_set(uuid, text, boolean) from public, anon;
grant execute on function public.app_proj_acessos_set(uuid, text, boolean) to authenticated;
