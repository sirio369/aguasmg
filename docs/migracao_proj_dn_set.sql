-- Projetos: corrigir o DN (diâmetro) de uma intervenção pelo app (2026-12-16, sw v637)
-- Usado no Resumo › Medição (tabela "Medido por DN" → "Não informado"). Engenharia ou Obras.
-- O histórico fica no trigger a_audit das tabelas de intervenção (intervencoes_audit, dados_anteriores).
create or replace function public.app_proj_dn_set(p_kind text, p_gid bigint, p_dn int)
returns jsonb language plpgsql security definer set search_path to 'public' as $$
declare v_id uuid := auth.uid(); v_old bigint;
begin
  if v_id is null then raise exception 'nao autenticado'; end if;
  if not ("13 - projetos_obra".proj_ator_pode(v_id,'eng') or "13 - projetos_obra".proj_ator_pode(v_id,'obra')) then
    raise exception 'sem permissão (Projetos · Engenharia ou responsáveis de obras)'; end if;
  if p_dn is not null and (p_dn < 15 or p_dn > 2000) then raise exception 'DN inválido (15 a 2000)'; end if;
  if p_kind = 'linha' then
    select dn into v_old from "7 - setorizacao".intervencoes_lineares where gid = p_gid for update;
    if not found then raise exception 'intervenção não encontrada'; end if;
    update "7 - setorizacao".intervencoes_lineares set dn = p_dn where gid = p_gid and dn is distinct from p_dn;
  elsif p_kind = 'ponto' then
    select dn into v_old from "7 - setorizacao".intervencoes_pontuais where gid = p_gid for update;
    if not found then raise exception 'intervenção não encontrada'; end if;
    update "7 - setorizacao".intervencoes_pontuais set dn = p_dn where gid = p_gid and dn is distinct from p_dn;
  else raise exception 'kind inválido'; end if;
  return jsonb_build_object('ok',true,'dn',p_dn,'anterior',v_old);
end $$;
revoke all on function public.app_proj_dn_set(text,bigint,int) from public, anon;
grant execute on function public.app_proj_dn_set(text,bigint,int) to authenticated;
