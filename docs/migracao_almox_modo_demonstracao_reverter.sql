-- Desfaz docs/migracao_almox_modo_demonstracao.sql: volta as 2 funções ao texto de produção de 2026-12-28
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

drop function if exists "9 - suprimentos".sup_demo_ativo(uuid);
drop table if exists "9 - suprimentos".sup_demo;
commit;
notify pgrst, 'reload schema';
