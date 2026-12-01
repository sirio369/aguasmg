-- Gestão Financeira (Custos), etapa 2b: consultas das telas e acesso (2026-11-30).
-- Rodar DEPOIS de migracao_fin_carga.sql e migracao_fin_bi_motor.sql.
-- Acesso "ver" (decisões de 01/12/2026, "por enquanto"), automático, sem marcar ninguém:
--   • quem é APROVADOR 2 de alguém ativo;
--   • quem é RESPONSÁVEL por alguma conta no Plano de Contas carregado (coluna Coordenação).
-- Admin e quem sobe arquivos (marcado pelo admin) também veem. Todos veem as telas completas.
-- Mão de Obra (Desc. Nível 4 = 'Mão de Obra' no Plano de Contas) NUNCA sai linha a linha: vem somada, sem credor,
-- histórico, título ou documento. Pode rodar mais de uma vez.
-- Plano de Contas ativo (uma linha por código de nível 4). Responsável = coluna Coordenação (como no BI).
create or replace function "20 - financeiro".plano()
returns table (n4 bigint, chave bigint, n1j text, n2j text, n3j text, n4j text, d4 text, resp text, mo boolean)
language sql stable set search_path to 'public' as $$
  select distinct on ("20 - financeiro".codigo(l.d ->> 'nivel 4'))
         "20 - financeiro".codigo(l.d ->> 'nivel 4'), "20 - financeiro".codigo(l.d ->> 'Chave'),
         (l.d ->> 'nivel 1') || ' - ' || (l.d ->> 'Desc. Nível 1'), (l.d ->> 'nivel 2') || ' - ' || (l.d ->> 'Desc. Nível 2'),
         (l.d ->> 'nivel 3') || ' - ' || (l.d ->> 'Desc. Nível 3'), (l.d ->> 'nivel 4') || ' - ' || (l.d ->> 'Desc. Nível 4'),
         l.d ->> 'Desc. Nível 4', l.d ->> 'Coordenação',
         lower(btrim(coalesce(l.d ->> 'Desc. Nível 4', ''))) = 'mão de obra'
    from "20 - financeiro".linhas('plano') l where "20 - financeiro".codigo(l.d ->> 'nivel 4') is not null
   order by 1, l.n
$$;

-- O plano traz o nome curto ('Heron Lima'); a conta tem o nome completo ('Heron dos Santos Lima'). Casa quando o primeiro
-- nome é igual e todas as palavras do plano estão no nome da conta, sem diferenciar acento. Só vale se o nome do plano
-- apontar para UMA conta ativa: se servir para duas, não libera nenhuma.
create or replace function "20 - financeiro".fin_palavras(t text) returns text[]
language sql immutable as $$
  select regexp_split_to_array(translate(lower(btrim(coalesce(t, ''))), 'áàâãäéèêëíìîïóòôõöúùûüç', 'aaaaaeeeeiiiiooooouuuuc'), '\s+')
$$;
create or replace function "20 - financeiro".fin_responsaveis() returns setof uuid
language sql stable security definer set search_path to 'public' as $$
  with nomes as (
    select distinct "20 - financeiro".fin_palavras(pl.resp) w from "20 - financeiro".plano() pl where btrim(coalesce(pl.resp, '')) not in ('', '(a definir)')
  ), contas as materialized (
    select a.id, "20 - financeiro".fin_palavras(a.nome) w from public.perfil a where a.ativo and a.nome is not null
  ), pares as (
    select n.w nome, c.id, count(*) over (partition by n.w) q from nomes n join contas c on c.w[1] = n.w[1] and c.w @> n.w
     where cardinality(n.w) >= 2
  )
  select distinct id from pares where q = 1
$$;

create or replace function "20 - financeiro".fin_aprovador2(p_uid uuid) returns boolean
language sql stable security definer set search_path to 'public' as $$
  select exists (select 1 from public.perfil s where s.ativo and s.id <> p_uid and s.aprovador2_uuid = p_uid)
$$;
create or replace function "20 - financeiro".fin_bi_pode(p_uid uuid) returns boolean
language sql stable security definer set search_path to 'public' as $$
  select exists (select 1 from public.perfil p where p.id = p_uid and p.ativo
    and (p.funcao = 'admin' or p.fin_carga_acesso or "20 - financeiro".fin_aprovador2(p.id)
         or p.id in (select "20 - financeiro".fin_responsaveis())))
$$;

create or replace function public.app_fin_acesso()
returns jsonb language sql stable security definer set search_path to 'public' as $$
  select jsonb_build_object('ver', coalesce("20 - financeiro".fin_bi_pode(auth.uid()), false),
    'carregar', coalesce("20 - financeiro".fin_carga_pode(auth.uid()), false),
    'admin', exists (select 1 from public.perfil p where p.id = auth.uid() and p.ativo and p.funcao = 'admin'))
$$;

create or replace function public.app_fin_acesso_listar()
returns jsonb language plpgsql stable security definer set search_path to 'public' as $$
begin
  if not exists (select 1 from public.perfil where id = auth.uid() and ativo and funcao = 'admin') then raise exception 'sem permissão'; end if;
  return coalesce((select jsonb_agg(jsonb_build_object('id', p.id, 'nome', coalesce(p.nome, p.email), 'email', p.email, 'funcao', p.funcao,
      'cargo', c.nome, 'ap2', "20 - financeiro".fin_aprovador2(p.id), 'resp', p.id in (select "20 - financeiro".fin_responsaveis()),
      'ver', "20 - financeiro".fin_bi_pode(p.id),
      'carregar', p.fin_carga_acesso, 'admin', p.funcao = 'admin')
      order by "20 - financeiro".fin_bi_pode(p.id) desc, lower(coalesce(p.nome, p.email)))
    from public.perfil p left join "9 - suprimentos".sup_cargo c on c.id = p.cargo_id where p.ativo), '[]'::jsonb);
end $$;

-- Aqui o admin só marca quem SOBE arquivos. Quem vê sai da regra, por isso p_ver não é gravado.
create or replace function public.app_fin_acesso_set(p_uuid uuid, p_ver boolean, p_carregar boolean)
returns void language plpgsql security definer set search_path to 'public' as $$
begin
  if not exists (select 1 from public.perfil where id = auth.uid() and ativo and funcao = 'admin') then raise exception 'sem permissão'; end if;
  update public.perfil set fin_carga_acesso = coalesce(p_carregar, false) where id = p_uuid;
  if not found then raise exception 'usuário não encontrado'; end if;
end $$;

-- Tudo o que as 4 telas usam. Linhas em formato de lista para o pacote ficar leve:
--   orc: [empresa, n4, mês, valor]
--   ext: [empresa, n4, data, 'E'|'S', valor, título, histórico, documento, conta, observação]
--   apg: [empresa, n4, data status, vencimento, valor, título, parcela, documento, credor, observação, origem, % obra, valor bruto]
create or replace function public.app_fin_bi()
returns jsonb language plpgsql stable security definer set search_path to 'public' as $$
declare r jsonb;
begin
  if not coalesce("20 - financeiro".fin_bi_pode(auth.uid()), false) then raise exception 'sem permissão'; end if;
  with pl as materialized (select * from "20 - financeiro".plano()),
  porchave as materialized (select distinct on (chave) chave, n4, mo from pl where chave is not null order by chave, n4),
  parc as materialized (select * from "20 - financeiro".parcelas()),
  orc as (select o.cod_empresa e, o.n4, o.data d, sum(o.valor) v from "20 - financeiro".orcamento('orcamento') o group by 1, 2, 3),
  e0 as materialized (
    select x.cod_empresa e, x.item n4, x.data d, case x.tipo when 'Entrada' then 'E' else 'S' end t, x.valor v, x.titulo, x.historico,
           x.documento, split_part(coalesce(x.conta, ''), ' ', 1) conta, x.observacao, coalesce(pl.mo, false) mo
      from "20 - financeiro".extrato_de(array(select row(q.ord, q.item, q.pct, q.observacao, q.chave_parcela, q.chave_juros)::"20 - financeiro".parcela_ligacao from parc q)) x
      left join pl on pl.n4 = x.item where x.tipo is not null
  ), ext as (
    select jsonb_build_array(e, n4, d, t, v, titulo, historico, documento, conta, observacao) j, d from e0 where not mo
    union all
    select jsonb_build_array(e, n4, d, t, sum(v), null, null, null, null, null), d from e0 where mo group by e, n4, d, t
  ), p0 as materialized (
    select p.cod_empresa e, c.n4, p.data_status ds, p.vencimento, p.prorateado v, p.titulo, p.parcela,
           coalesce(p.documento, '') || coalesce('.' || p.num_documento, '') doc, p.credor, p.observacao, p.origem, p.pct, p.bruto, coalesce(c.mo, false) mo
      from parc p left join porchave c on c.chave = p.item where p.situacao = 'A Pagar'
  ), apg as (
    select jsonb_build_array(e, n4, ds, vencimento, v, titulo, parcela, doc, credor, observacao, origem, pct, bruto) j, ds from p0 where not mo
    union all
    select jsonb_build_array(e, n4, ds, vencimento, sum(v), null, null, null, null, null, null, null, null), ds from p0 where mo group by e, n4, ds, vencimento
  )
  select jsonb_build_object(
    'hoje', (now() at time zone 'America/Sao_Paulo')::date,
    'plano', coalesce((select jsonb_agg(jsonb_build_array(n4, n1j, n2j, n3j, n4j, d4, resp, mo) order by n4) from pl), '[]'::jsonb),
    'orc', coalesce((select jsonb_agg(jsonb_build_array(e, n4, d, v)) from orc), '[]'::jsonb),
    'ext', coalesce((select jsonb_agg(j order by d desc) from ext), '[]'::jsonb),
    'apg', coalesce((select jsonb_agg(j order by ds) from apg), '[]'::jsonb),
    'atualizado', (select max(d) from e0 where v <> 0),
    'cargas', coalesce((select jsonb_agg(jsonb_build_object('tipo', k.tipo, 'em', k.concluido_em) order by k.tipo) from "20 - financeiro".fin_carga k where k.ativa), '[]'::jsonb)
  ) into r;
  return r;
end $$;

-- Detalhe do orçado (Orçamento Detalhado): [empresa, n4, mês, tipo de custo, descrição, atributo, valor]
create or replace function public.app_fin_bi_det()
returns jsonb language plpgsql stable security definer set search_path to 'public' as $$
declare r jsonb;
begin
  if not coalesce("20 - financeiro".fin_bi_pode(auth.uid()), false) then raise exception 'sem permissão'; end if;
  with pl as materialized (select * from "20 - financeiro".plano()),
  d as (
    select o.cod_empresa e, o.n4, o.data, case when pl.mo then null else o.tipo_custo end tc, case when pl.mo then null else o.descricao end ds,
           case when pl.mo then null else o.atributo end atr, sum(o.valor) v
      from "20 - financeiro".orcamento('orcamento_det') o left join pl on pl.n4 = o.n4 group by 1, 2, 3, 4, 5, 6
  )
  select coalesce(jsonb_agg(jsonb_build_array(e, n4, data, tc, ds, atr, v)), '[]'::jsonb) into r from d;
  return r;
end $$;

revoke all on function "20 - financeiro".fin_aprovador2(uuid), "20 - financeiro".fin_palavras(text), "20 - financeiro".fin_responsaveis(), "20 - financeiro".fin_bi_pode(uuid), "20 - financeiro".plano() from public, anon, authenticated;
revoke all on function public.app_fin_acesso(), public.app_fin_acesso_listar(), public.app_fin_acesso_set(uuid, boolean, boolean),
  public.app_fin_bi(), public.app_fin_bi_det() from public, anon;
grant execute on function public.app_fin_acesso(), public.app_fin_acesso_listar(), public.app_fin_acesso_set(uuid, boolean, boolean),
  public.app_fin_bi(), public.app_fin_bi_det() to authenticated;
