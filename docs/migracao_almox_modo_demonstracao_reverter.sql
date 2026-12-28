-- Desfaz docs/migracao_almox_modo_demonstracao.sql e _todos.sql: volta as 7 funções ao texto de produção de 2026-12-28
-- e remove o modo demonstração. Não apaga os pedidos feitos na demonstração.
-- Só desligar, mantendo o recurso: delete from "9 - suprimentos".sup_demo;
begin;

create or replace function "9 - suprimentos".sup_e_aprovador_de(p_aprovador uuid, p_solicitante uuid)
returns boolean language sql stable security definer set search_path to 'public' as $$
  select p_aprovador is not null and p_solicitante is not null
     and p_aprovador <> p_solicitante   -- nunca autoaprovação (ver migracao_bloqueia_autoaprovacao.sql)
     and p_aprovador = any("9 - suprimentos".sup_aprovadores_de(p_solicitante));
$$;

create or replace function "9 - suprimentos".sup_trg_solicitacao()
 returns trigger language plpgsql security definer set search_path to 'public'
as $function$
declare v_ator uuid := auth.uid(); v_nome text; v_fer boolean;
begin
  v_fer := exists(select 1 from "9 - suprimentos".sup_solicitacao_item i join "9 - suprimentos".sup_material m on m.id=i.material_id
                  where i.solicitacao_id=NEW.id and m.ferramenta);
  if TG_OP='INSERT' then
    select nome into v_nome from public.perfil where id=NEW.solicitante_uuid;
    perform "9 - suprimentos".sup_notificar("9 - suprimentos".sup_aprovadores_de(NEW.solicitante_uuid),
      'solicitacao', case when v_fer then 'Nova solicitação de ferramenta' else 'Nova solicitação de material' end,
      coalesce(v_nome,'Colaborador')||case when v_fer then ' enviou uma solicitação de ferramentas.' else ' enviou uma solicitação de insumos.' end,
      case when v_fer then 'ferramenta_aprovar' else 'aprovar' end, v_ator);
  elsif TG_OP='UPDATE' and NEW.status is distinct from OLD.status then
    if NEW.status='aprovada' then
      perform "9 - suprimentos".sup_notificar("9 - suprimentos".sup_uuids_por_area(case when v_fer then 'ferramenta' else 'insumo' end),
        'aprovada', case when v_fer then 'Ferramenta a separar' else 'Material a separar' end,
        case when v_fer then 'Há uma solicitação de ferramenta aprovada para separação.' else 'Há uma solicitação aprovada para separação.' end,
        case when v_fer then 'ferramenta_almox' else 'almox' end, v_ator);
      perform "9 - suprimentos".sup_notificar(array[NEW.solicitante_uuid],
        'aprovada','Solicitação aprovada', case when v_fer then 'Seu pedido de ferramenta foi aprovado.' else 'Seu pedido de material foi aprovado.' end,
        case when v_fer then 'ferramenta_pedidos' else 'pedidos' end);
    elsif NEW.status='segregada' then
      perform "9 - suprimentos".sup_notificar(array[NEW.solicitante_uuid],
        'segregada', case when v_fer then 'Ferramenta separada — pode retirar' else 'Material separado — pode retirar' end,
        case when v_fer then 'Sua ferramenta está separada no almoxarifado' else 'Seu material está separado no almoxarifado' end||coalesce(' · código '||NEW.codigo_retirada,'')||'.',
        case when v_fer then 'ferramenta_pedidos' else 'pedidos' end);
    elsif NEW.status='em_falta' then
      perform "9 - suprimentos".sup_notificar(array[NEW.solicitante_uuid],
        'em_falta', case when v_fer then 'Ferramenta em falta' else 'Material em falta' end,'Sua solicitação está sem estoque no almoxarifado.',
        case when v_fer then 'ferramenta_pedidos' else 'pedidos' end);
    elsif NEW.status='rejeitada' then
      perform "9 - suprimentos".sup_notificar(array[NEW.solicitante_uuid],
        'rejeitada','Solicitação rejeitada', case when v_fer then 'Seu pedido de ferramenta foi rejeitado.' else 'Seu pedido de material foi rejeitado.' end,
        case when v_fer then 'ferramenta_pedidos' else 'pedidos' end);
    end if;
  end if;
  return null;
end; $function$;

-- Demais submódulos (migracao_almox_modo_demonstracao_todos.sql)
create or replace function "9 - suprimentos".sup_trg_epi_solicitacao()
 returns trigger language plpgsql security definer set search_path to 'public'
as $function$
declare v_ator uuid := auth.uid(); v_nome text; v_falta int; v_extra text;
begin
  if TG_OP='INSERT' then
    select nome into v_nome from public.perfil where id=NEW.solicitante_uuid;
    perform "9 - suprimentos".sup_notificar("9 - suprimentos".sup_aprovadores_de(NEW.solicitante_uuid),
      'solicitacao','Nova solicitação de EPI', coalesce(v_nome,'Colaborador')||' solicitou EPIs.','epi_aprovar', v_ator);
  elsif TG_OP='UPDATE' and NEW.status is distinct from OLD.status then
    if NEW.status='aprovada' then
      perform "9 - suprimentos".sup_notificar("9 - suprimentos".sup_uuids_por_area('epi'),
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
  if TG_OP='INSERT' then
    if NEW.tipo='troca' then
      perform "9 - suprimentos".sup_notificar("9 - suprimentos".sup_uuids_por_funcao(array['aprovador','admin']),
        'troca','Troca de EPI a avaliar','Um colaborador solicitou troca de EPI (com foto e motivo).','epi_aprovar', v_ator);
    else
      perform "9 - suprimentos".sup_notificar("9 - suprimentos".sup_uuids_por_area('epi'),
        'devolucao','Devolução de EPI solicitada','Um colaborador solicitou devolução de EPI.','epi_baixa', v_ator);
    end if;
  elsif TG_OP='UPDATE' and NEW.status is distinct from OLD.status then
    if OLD.status='aguardando_aprovacao' and NEW.status='solicitada' then
      perform "9 - suprimentos".sup_notificar("9 - suprimentos".sup_uuids_por_area('epi'),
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
  if TG_OP='INSERT' then
    select nome into v_nome from public.perfil where id=NEW.colaborador_uuid;
    perform "9 - suprimentos".sup_notificar("9 - suprimentos".sup_uuids_por_area('ferramenta'),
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
  if TG_OP='INSERT' then
    select nome into v_nome from public.perfil where id=NEW.colaborador_uuid;
    perform "9 - suprimentos".sup_notificar("9 - suprimentos".sup_uuids_por_area('equip'),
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
    perform "9 - suprimentos".sup_notificar("9 - suprimentos".sup_uuids_por_area('equip'),
      'devolucao','Devolução de equipamento','Um colaborador solicitou a devolução de um equipamento.','eq_entregar', auth.uid());
  end if;
  return null;
end;
$function$;

drop function if exists "9 - suprimentos".sup_demo_destinos(uuid, uuid[]);
drop function if exists "9 - suprimentos".sup_demo_ativo(uuid);
drop table if exists "9 - suprimentos".sup_demo;
commit;
notify pgrst, 'reload schema';
