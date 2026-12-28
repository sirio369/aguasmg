-- Modo demonstração em todos os submódulos do Almoxarifado (2026-12-28): EPI/uniforme (pedido, troca, devolução),
-- devolução de ferramenta e Equipamentos. Complementa docs/migracao_almox_modo_demonstracao.sql (aplicar depois dela).
-- Para quem está em sup_demo, os avisos de grupo dos próprios registros vão só para a própria pessoa. Nada muda para os demais.
-- Base: definições de PRODUÇÃO lidas em 2026-12-28.
begin;

create or replace function "9 - suprimentos".sup_demo_destinos(p_uid uuid, p_destinos uuid[])
returns uuid[] language sql stable security definer set search_path to 'public' as $$
  select case when "9 - suprimentos".sup_demo_ativo(p_uid) then array[p_uid] else p_destinos end;
$$;
revoke all on function "9 - suprimentos".sup_demo_destinos(uuid, uuid[]) from public, anon, authenticated;

create or replace function "9 - suprimentos".sup_trg_epi_solicitacao()
 returns trigger language plpgsql security definer set search_path to 'public'
as $function$
declare v_ator uuid := auth.uid(); v_nome text; v_falta int; v_extra text;
begin
  if "9 - suprimentos".sup_demo_ativo(NEW.solicitante_uuid) then v_ator := null; end if;   -- na demonstração quem age também recebe o aviso
  if TG_OP='INSERT' then
    select nome into v_nome from public.perfil where id=NEW.solicitante_uuid;
    perform "9 - suprimentos".sup_notificar("9 - suprimentos".sup_demo_destinos(NEW.solicitante_uuid, "9 - suprimentos".sup_aprovadores_de(NEW.solicitante_uuid)),
      'solicitacao','Nova solicitação de EPI', coalesce(v_nome,'Colaborador')||' solicitou EPIs.','epi_aprovar', v_ator);
  elsif TG_OP='UPDATE' and NEW.status is distinct from OLD.status then
    if NEW.status='aprovada' then
      perform "9 - suprimentos".sup_notificar("9 - suprimentos".sup_demo_destinos(NEW.solicitante_uuid, "9 - suprimentos".sup_uuids_por_area('epi')),
        'aprovada','EPI a separar','Há uma solicitação de EPI aprovada para separar.','epi_segregar', v_ator);
      perform "9 - suprimentos".sup_notificar(array[NEW.solicitante_uuid],
        'aprovada','EPI aprovado','Seu pedido de EPI foi aprovado — aguarde a separação.','epi_pedidos');
    elsif NEW.status='segregada' then
      select count(*) into v_falta from "9 - suprimentos".sup_epi_solicitacao_item where solicitacao_id=NEW.id and situacao in ('falta','parcial');
      v_extra := case when v_falta>0 then ' (atenção: itens em falta/parcial — confira no pedido)' else '' end;
      perform "9 - suprimentos".sup_notificar(array[NEW.solicitante_uuid],
        'segregada','EPI pronto para retirada','Seu EPI está separado — retire no almoxarifado'||coalesce(' · código '||NEW.codigo,'')||v_extra||'.','epi_pedidos');
    elsif NEW.status='em_falta' then
      perform "9 - suprimentos".sup_notificar(array[NEW.solicitante_uuid],
        'em_falta','EPI em falta','Os EPIs do seu pedido não estão disponíveis no momento. Verifique em Meus pedidos.','epi_pedidos');
    elsif NEW.status='rejeitada' then
      perform "9 - suprimentos".sup_notificar(array[NEW.solicitante_uuid],
        'rejeitada','EPI rejeitado','Seu pedido de EPI foi rejeitado.','epi_pedidos');
    end if;
  end if;
  return null;
end;
$function$;

create or replace function "9 - suprimentos".sup_trg_epi_baixa()
 returns trigger language plpgsql security definer set search_path to 'public'
as $function$
declare v_ator uuid := auth.uid();
begin
  if "9 - suprimentos".sup_demo_ativo(NEW.colaborador_uuid) then v_ator := null; end if;   -- na demonstração quem age também recebe o aviso
  if TG_OP='INSERT' then
    if NEW.tipo='troca' then
      perform "9 - suprimentos".sup_notificar("9 - suprimentos".sup_demo_destinos(NEW.colaborador_uuid, "9 - suprimentos".sup_uuids_por_funcao(array['aprovador','admin'])),
        'troca','Troca de EPI a avaliar','Um colaborador solicitou troca de EPI (com foto e motivo).','epi_aprovar', v_ator);
    else
      perform "9 - suprimentos".sup_notificar("9 - suprimentos".sup_demo_destinos(NEW.colaborador_uuid, "9 - suprimentos".sup_uuids_por_area('epi')),
        'devolucao','Devolução de EPI solicitada','Um colaborador solicitou devolução de EPI.','epi_baixa', v_ator);
    end if;
  elsif TG_OP='UPDATE' and NEW.status is distinct from OLD.status then
    if OLD.status='aguardando_aprovacao' and NEW.status='solicitada' then
      perform "9 - suprimentos".sup_notificar("9 - suprimentos".sup_demo_destinos(NEW.colaborador_uuid, "9 - suprimentos".sup_uuids_por_area('epi')),
        'troca','Troca de EPI aprovada','Há uma troca de EPI aprovada para processar.','epi_baixa', v_ator);
      perform "9 - suprimentos".sup_notificar(array[NEW.colaborador_uuid],
        'troca','Troca aprovada','Sua troca de EPI foi aprovada — leve o EPI ao almoxarife.','epi_meus');
    elsif NEW.status='rejeitada' then
      perform "9 - suprimentos".sup_notificar(array[NEW.colaborador_uuid],
        'rejeitada','Troca recusada','Sua solicitação de troca de EPI foi recusada.','epi_meus');
    end if;
  end if;
  return null;
end;
$function$;

create or replace function "9 - suprimentos".sup_trg_ferramenta_devolucao()
 returns trigger language plpgsql security definer set search_path to 'public'
as $function$
declare v_ator uuid := auth.uid(); v_nome text;
begin
  if "9 - suprimentos".sup_demo_ativo(NEW.colaborador_uuid) then v_ator := null; end if;   -- na demonstração quem age também recebe o aviso
  if TG_OP='INSERT' then
    select nome into v_nome from public.perfil where id=NEW.colaborador_uuid;
    perform "9 - suprimentos".sup_notificar("9 - suprimentos".sup_demo_destinos(NEW.colaborador_uuid, "9 - suprimentos".sup_uuids_por_area('ferramenta')),
      'ferramenta_devolucao','Devolução de ferramenta a receber',
      coalesce(v_nome,'Colaborador')||' solicitou devolução de ferramenta.','ferramenta_recebimento', v_ator);
  elsif TG_OP='UPDATE' and NEW.status is distinct from OLD.status then
    if NEW.status='confirmada' then
      perform "9 - suprimentos".sup_notificar(array[NEW.colaborador_uuid],
        'ferramenta_devolucao_confirmada','Devolução confirmada','O almoxarifado confirmou o recebimento da(s) ferramenta(s).','ferramenta_pedidos');
    end if;
  end if;
  return null;
end;
$function$;

create or replace function "9 - suprimentos".sup_trg_equip_solic()
 returns trigger language plpgsql security definer set search_path to 'public'
as $function$
declare v_ator uuid := auth.uid(); v_nome text;
begin
  if "9 - suprimentos".sup_demo_ativo(NEW.colaborador_uuid) then v_ator := null; end if;   -- na demonstração quem age também recebe o aviso
  if TG_OP='INSERT' then
    select nome into v_nome from public.perfil where id=NEW.colaborador_uuid;
    perform "9 - suprimentos".sup_notificar("9 - suprimentos".sup_demo_destinos(NEW.colaborador_uuid, "9 - suprimentos".sup_uuids_por_area('equip')),
      'equip','Solicitação de equipamento', coalesce(v_nome,'Colaborador')||' solicitou um equipamento.','eq_entregar', v_ator);
  end if;
  return null;
end;
$function$;

create or replace function "9 - suprimentos".sup_trg_termo()
 returns trigger language plpgsql security definer set search_path to 'public'
as $function$
begin
  if TG_OP='INSERT' and NEW.status='pendente' then
    perform "9 - suprimentos".sup_notificar(array[NEW.colaborador_uuid],
      'equip','Aceite o termo do equipamento','Um equipamento foi emitido em seu nome — aceite o termo de responsabilidade.','eq_meus');
  elsif TG_OP='UPDATE' and NEW.devolucao_solicitada_em is not null and OLD.devolucao_solicitada_em is null then
    perform "9 - suprimentos".sup_notificar("9 - suprimentos".sup_demo_destinos(NEW.colaborador_uuid, "9 - suprimentos".sup_uuids_por_area('equip')),
      'devolucao','Devolução de equipamento','Um colaborador solicitou a devolução de um equipamento.','eq_entregar',
      case when "9 - suprimentos".sup_demo_ativo(NEW.colaborador_uuid) then null else auth.uid() end);
  end if;
  return null;
end;
$function$;

commit;
notify pgrst, 'reload schema';
