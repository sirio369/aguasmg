-- Validação gestor: colaboradores ativos no app que ainda NÃO estão na base do Kairos (ex.: recém-contratados).
-- O app não inventa ponto para eles: só avisa que falta incluí-los no Kairos. (2026-12-09)
-- Considera quem tem perfil ativo, modalidade CLT, admissão até hoje, e nenhum funcionário em "18 - rh" com o mesmo CPF (ou perfil_id).
-- RH (Carga RH) vê todos; aprovador/admin vê só a própria equipe (aprovador ou 2º aprovador).
create or replace function public.app_rh_sem_kairos()
returns jsonb language plpgsql stable security definer set search_path to 'public', '18 - rh' as $$
declare v_uid uuid := auth.uid(); v_rh boolean;
begin
  if v_uid is null then raise exception 'não autenticado'; end if;
  v_rh := public.rh_pode_carregar(v_uid);
  if not v_rh and not exists(select 1 from public.perfil where id = v_uid and funcao in ('aprovador','admin')) then
    raise exception 'sem permissão'; end if;
  return coalesce((select jsonb_agg(jsonb_build_object('nome', p.nome, 'cpf', p.cpf, 'admissao', p.admissao,
            'consorcio', p.consorcio, 'area', p.area) order by p.nome)
    from public.perfil p
   where p.ativo and p.modalidade = 'CLT' and p.admissao is not null and p.admissao <= current_date
     and (v_rh or p.aprovador_uuid = v_uid or p.aprovador2_uuid = v_uid)
     and not exists (select 1 from "18 - rh".funcionario f
                      where f.perfil_id = p.id
                         or (regexp_replace(coalesce(p.cpf,''), '\D', '', 'g') <> ''
                             and f.cpf = lpad(regexp_replace(p.cpf, '\D', '', 'g'), 11, '0')))), '[]'::jsonb);
end $$;
revoke all on function public.app_rh_sem_kairos() from public, anon;
grant execute on function public.app_rh_sem_kairos() to authenticated;
