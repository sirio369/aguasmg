-- BI Almoxarifado (2026-11-30). Só leitura dos dados que o app já grava; nada é carregado por arquivo
-- (o saldo em estoque vem da carga "Posições de Estoque Atual" do SIENGE, que já existe: sup_bi_estoque).
-- Acesso (pedido da usuária): admin, assistentes, supervisores, coordenadores, engenheiros, QSMS, analistas e gestores.
-- "QSMS" = cargos de QSMS, Segurança do Trabalho e Qualidade; "gestores" = cargo Gestor/Gerente ou quem é Aprovador 1 ou 2 de alguém.
-- Posse de itens usa a mesma regra da tela "Itens em posse por colaborador" (app_sup_controle_posse). Pode rodar mais de uma vez.

create or replace function "9 - suprimentos".almox_bi_pode(p_uid uuid) returns boolean
language sql stable security definer set search_path to 'public' as $$
  select exists (
    select 1 from public.perfil p left join "9 - suprimentos".sup_cargo c on c.id = p.cargo_id
     where p.id = p_uid and p.ativo and (
       p.funcao = 'admin'
       or p.funcao = 'almoxarife'
       or lower(btrim(coalesce(c.nome, p.cargo, ''))) like 'almoxarife%'
       or lower(btrim(coalesce(c.nome, p.cargo, ''))) ~ '^(assistente|supervisor|coordenador|engenheir|analista|gestor|gerente)'
       or lower(coalesce(c.nome, p.cargo, '')) ~ '(qsms|segurança do trabalho|seguranca do trabalho|qualidade)'
       or exists (select 1 from public.perfil s where s.ativo and (s.aprovador_uuid = p.id or s.aprovador2_uuid = p.id))))
$$;
revoke all on function "9 - suprimentos".almox_bi_pode(uuid) from public, anon, authenticated;

create or replace function public.app_almox_acesso()
returns jsonb language sql stable security definer set search_path to 'public' as $$
  select jsonb_build_object('ver', coalesce("9 - suprimentos".almox_bi_pode(auth.uid()), false))
$$;

create or replace function public.app_almox_bi()
returns jsonb language plpgsql stable security definer set search_path to 'public' as $$
declare r jsonb;
begin
  if not "9 - suprimentos".almox_bi_pode(auth.uid()) then raise exception 'sem permissão'; end if;
  with
  -- pedidos (material/ferramenta e EPI)
  ped as (
    select 'M' || s.id as id, s.solicitante_uuid as p,
           case when count(i.id) > 0 and bool_and(coalesce(m.ferramenta, false)) then 'Ferramenta' else 'Material' end as tipo,
           s.status::text as st, (s.criado_em at time zone 'America/Sao_Paulo')::date as d,
           case when s.status::text = 'entregue' and s.entregue_em is not null then round((extract(epoch from s.entregue_em - s.criado_em) / 86400)::numeric, 2) end as dias,
           count(i.id) as itens
      from "9 - suprimentos".sup_solicitacao s
      left join "9 - suprimentos".sup_solicitacao_item i on i.solicitacao_id = s.id
      left join "9 - suprimentos".sup_material m on m.id = i.material_id
     group by s.id, s.solicitante_uuid, s.status, s.criado_em, s.entregue_em
    union all
    select 'E' || s.id, s.solicitante_uuid, 'EPI', s.status::text, (s.criado_em at time zone 'America/Sao_Paulo')::date,
           case when s.status::text = 'entregue' and e.em is not null then round((extract(epoch from e.em - s.criado_em) / 86400)::numeric, 2) end,
           (select count(*) from "9 - suprimentos".sup_epi_solicitacao_item i where i.solicitacao_id = s.id)
      from "9 - suprimentos".sup_epi_solicitacao s
      left join lateral (select min(x.entregue_em) as em from "9 - suprimentos".sup_epi_entrega x where x.solicitacao_id = s.id and x.tipo::text <> 'devolucao') e on true
  ),
  -- itens em falta ou parciais dos pedidos ainda em aberto
  falta as (
    select 'M' || s.id as ped, s.solicitante_uuid as p, case when m.ferramenta then 'Ferramenta' else 'Material' end as tipo, m.descricao as item, null::text as tam,
           i.qt_solicitada::numeric as qtd, i.situacao::text as sit, (s.criado_em at time zone 'America/Sao_Paulo')::date as d
      from "9 - suprimentos".sup_solicitacao s
      join "9 - suprimentos".sup_solicitacao_item i on i.solicitacao_id = s.id
      join "9 - suprimentos".sup_material m on m.id = i.material_id
     where s.status::text in ('solicitada','aprovada','segregada','em_falta') and i.situacao::text in ('falta','parcial')
    union all
    select 'E' || s.id, s.solicitante_uuid, 'EPI', ep.nome, i.tamanho, i.qt_solicitada::numeric, i.situacao::text, (s.criado_em at time zone 'America/Sao_Paulo')::date
      from "9 - suprimentos".sup_epi_solicitacao s
      join "9 - suprimentos".sup_epi_solicitacao_item i on i.solicitacao_id = s.id
      join "9 - suprimentos".sup_epi ep on ep.id = i.epi_id
     where s.status::text in ('solicitada','aprovada','segregada','em_falta') and i.situacao::text in ('falta','parcial')
  ),
  -- o que foi entregue
  ent as (
    select s.solicitante_uuid as p, case when m.ferramenta then 'Ferramenta' else 'Material' end as tipo, m.descricao as item, null::text as tam, m.unidade as un,
           i.qt_entregue::numeric as qtd, (s.entregue_em at time zone 'America/Sao_Paulo')::date as d, 'entrega'::text as mov, i.baixa_sienge as baixa
      from "9 - suprimentos".sup_solicitacao s
      join "9 - suprimentos".sup_solicitacao_item i on i.solicitacao_id = s.id
      join "9 - suprimentos".sup_material m on m.id = i.material_id
     where coalesce(i.qt_entregue, 0) > 0 and s.entregue_em is not null
    union all
    select e.colaborador_uuid, 'EPI', ep.nome, it.tamanho, 'un', it.quantidade::numeric, (e.entregue_em at time zone 'America/Sao_Paulo')::date, e.tipo::text, it.baixa_sienge
      from "9 - suprimentos".sup_epi_entrega e
      join "9 - suprimentos".sup_epi_entrega_item it on it.entrega_id = e.id
      join "9 - suprimentos".sup_epi ep on ep.id = it.epi_id
     where e.tipo::text <> 'devolucao'
  ),
  -- em posse hoje
  pepi as (
    select e.colaborador_uuid as p, ep.nome as item, it.tamanho as tam, it.quantidade::numeric as qtd,
           (e.entregue_em at time zone 'America/Sao_Paulo')::date as d, it.vence_em::date as vence
      from "9 - suprimentos".sup_epi_entrega_item it
      join "9 - suprimentos".sup_epi_entrega e on e.id = it.entrega_id
      join "9 - suprimentos".sup_epi ep on ep.id = it.epi_id
     where it.substituido_em is null and it.devolvido_em is null
  ),
  pmat as (
    select s.colaborador_uuid as p, case when m.ferramenta then 'Ferramenta' else 'Material' end as tipo, m.descricao as item, m.unidade as un, s.saldo::numeric as qtd,
           (select (max(mv.criado_em) at time zone 'America/Sao_Paulo')::date from "9 - suprimentos".sup_movimento mv
             where mv.colaborador_uuid = s.colaborador_uuid and mv.material_id = m.id and mv.quantidade > 0) as d
      from "9 - suprimentos".sup_saldo s join "9 - suprimentos".sup_material m on m.id = s.material_id
     where s.saldo > 0
  ),
  peq as (
    select t.colaborador_uuid as p, q.nome as item, coalesce(tp.nome, q.tipo::text) as tipo, q.num_serie as serie, q.consorcio as cons,
           (coalesce(t.aceito_em, t.emitido_em) at time zone 'America/Sao_Paulo')::date as d, t.status::text as st
      from "9 - suprimentos".sup_termo t
      join "9 - suprimentos".sup_equipamento q on q.id = t.equipamento_id
      left join "9 - suprimentos".sup_equip_tipo tp on tp.id = q.tipo_id
     where t.status::text in ('pendente','ativo')
  ),
  ids as (
    select p from ped union select p from falta union select p from ent union select p from pepi union select p from pmat union select p from peq
  )
  select jsonb_build_object(
    'hoje', (now() at time zone 'America/Sao_Paulo')::date,
    'pessoas', coalesce((select jsonb_agg(jsonb_build_object('id', x.id, 'nome', coalesce(x.nome, '(sem nome)'), 'cargo', coalesce(c.nome, x.cargo), 'area', x.area,
                 'cons', x.consorcio, 'empresa', x.frente_empresa, 'ativo', coalesce(x.ativo, true)))
               from public.perfil x left join "9 - suprimentos".sup_cargo c on c.id = x.cargo_id where x.id in (select p from ids)), '[]'::jsonb),
    'pedidos', coalesce((select jsonb_agg(to_jsonb(ped)) from ped), '[]'::jsonb),
    'faltas', coalesce((select jsonb_agg(to_jsonb(falta)) from falta), '[]'::jsonb),
    'entregas', coalesce((select jsonb_agg(to_jsonb(ent)) from ent), '[]'::jsonb),
    'posse_epi', coalesce((select jsonb_agg(to_jsonb(pepi)) from pepi), '[]'::jsonb),
    'posse_mat', coalesce((select jsonb_agg(to_jsonb(pmat)) from pmat), '[]'::jsonb),
    'posse_eq', coalesce((select jsonb_agg(to_jsonb(peq)) from peq), '[]'::jsonb),
    'equipamentos', coalesce((select jsonb_agg(jsonb_build_object('item', q.nome, 'tipo', coalesce(tp.nome, q.tipo::text), 'serie', q.num_serie, 'cons', q.consorcio,
                 'st', q.status::text, 'prev_dias', q.preventiva_dias, 'prev_ultima', q.ultima_preventiva))
               from "9 - suprimentos".sup_equipamento q left join "9 - suprimentos".sup_equip_tipo tp on tp.id = q.tipo_id), '[]'::jsonb),
    'estoque', coalesce((select jsonb_agg(jsonb_build_object('cons', e."Consórcio", 'data', e."Data da Posição", 'codigo', e."Código", 'item', e."Descrição",
                 'familia', e."Família", 'un', e."Unidade", 'qtd', e."Quantidade", 'custo_medio', e."Custo Médio", 'custo', e."Custo Total"))
               from "9 - suprimentos".sup_bi_estoque e where e."Mais Recente" = 'Sim'), '[]'::jsonb)
  ) into r;
  return r;
end $$;

revoke all on function public.app_almox_acesso() from public, anon;
revoke all on function public.app_almox_bi() from public, anon;
grant execute on function public.app_almox_acesso() to authenticated;
grant execute on function public.app_almox_bi() to authenticated;
