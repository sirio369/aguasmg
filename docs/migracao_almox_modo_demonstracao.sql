-- Almoxarifado: modo demonstração (2026-12-28).
-- Uma pessoa, por tempo limitado, faz sozinha o fluxo de Insumos/Ferramentas: solicita, recebe TODOS os avisos do
-- próprio pedido (aprovador, almoxarife e solicitante), aprova o próprio pedido, separa e entrega.
-- Enquanto estiver ligado, os avisos dos pedidos dessa pessoa vão SÓ para ela (aprovadores e almoxarifes não são avisados).
-- Para todos os outros nada muda, e a autoaprovação continua bloqueada.
-- Não há RPC nem tela: liga com insert e desliga com delete em sup_demo; vence sozinho em "ate".
-- Base: definições de PRODUÇÃO lidas em 2026-12-28 (sup_e_aprovador_de em produção não tem a cláusula de admin
-- que está em migracao_aprovacao_por_aprovador.sql).
begin;

create table if not exists "9 - suprimentos".sup_demo (
  colaborador_uuid uuid primary key,
  inicio timestamptz not null default now(),
  ate timestamptz not null,
  check (ate > inicio and ate <= inicio + interval '15 days')
);
alter table "9 - suprimentos".sup_demo enable row level security;
revoke all on "9 - suprimentos".sup_demo from public, anon, authenticated;

create or replace function "9 - suprimentos".sup_demo_ativo(p_uid uuid)
returns boolean language sql stable security definer set search_path to 'public' as $$
  select exists(select 1 from "9 - suprimentos".sup_demo d
                where d.colaborador_uuid = p_uid and now() >= d.inicio and now() < d.ate);
$$;
revoke all on function "9 - suprimentos".sup_demo_ativo(uuid) from public, anon, authenticated;

create or replace function "9 - suprimentos".sup_e_aprovador_de(p_aprovador uuid, p_solicitante uuid)
returns boolean language sql stable security definer set search_path to 'public' as $$
  select p_aprovador is not null and p_solicitante is not null
     and case when p_aprovador = p_solicitante
              then "9 - suprimentos".sup_demo_ativo(p_solicitante)   -- autoaprovação só no modo demonstração
              else p_aprovador = any("9 - suprimentos".sup_aprovadores_de(p_solicitante)) end;
$$;

create or replace function "9 - suprimentos".sup_trg_solicitacao()
 returns trigger language plpgsql security definer set search_path to 'public'
as $function$
declare v_ator uuid := auth.uid(); v_nome text; v_fer boolean; v_demo boolean;
begin
  v_fer := exists(select 1 from "9 - suprimentos".sup_solicitacao_item i join "9 - suprimentos".sup_material m on m.id=i.material_id
                  where i.solicitacao_id=NEW.id and m.ferramenta);
  v_demo := "9 - suprimentos".sup_demo_ativo(NEW.solicitante_uuid);
  if v_demo then v_ator := null; end if;   -- na demonstração quem age também recebe o aviso
  if TG_OP='INSERT' then
    select nome into v_nome from public.perfil where id=NEW.solicitante_uuid;
    perform "9 - suprimentos".sup_notificar(
      case when v_demo then array[NEW.solicitante_uuid] else "9 - suprimentos".sup_aprovadores_de(NEW.solicitante_uuid) end,
      'solicitacao', case when v_fer then 'Nova solicitação de ferramenta' else 'Nova solicitação de material' end,
      coalesce(v_nome,'Colaborador')||case when v_fer then ' enviou uma solicitação de ferramentas.' else ' enviou uma solicitação de insumos.' end,
      case when v_fer then 'ferramenta_aprovar' else 'aprovar' end, v_ator);
  elsif TG_OP='UPDATE' and NEW.status is distinct from OLD.status then
    if NEW.status='aprovada' then
      perform "9 - suprimentos".sup_notificar(
        case when v_demo then array[NEW.solicitante_uuid]
             else "9 - suprimentos".sup_uuids_por_area(case when v_fer then 'ferramenta' else 'insumo' end) end,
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

commit;
notify pgrst, 'reload schema';
