-- Suprimentos: admin deixa de receber avisos por área (2026-12-02).
-- Antes: sup_uuids_por_area devolvia quem tem acesso à área OU todo funcao='admin'. Agora só quem tem acesso à área
-- (sup_acesso_area). Só os triggers de notificação usam essa função (sup_trg_solicitacao, _epi_solicitacao, _epi_baixa,
-- _equip_solic, _termo, _ferramenta_devolucao). JÁ APLICADO em produção em 02/12/2026.
-- Não mexe em sup_aprovadores_de (fallback aprovador/admin quando a pessoa não tem aprovador ativo).
-- Para voltar atrás: acrescentar "p.funcao = 'admin' or" antes do exists(...).
CREATE OR REPLACE FUNCTION "9 - suprimentos".sup_uuids_por_area(p_area text) RETURNS uuid[] LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO 'public' AS $function$ select coalesce(array_agg(distinct p.id), '{}') from public.perfil p where coalesce(p.ativo,true) and exists(select 1 from "9 - suprimentos".sup_acesso_area a where a.colaborador_uuid=p.id and a.area=p_area); $function$;
