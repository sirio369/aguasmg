-- Gestão da Produção no AcquaHub: 3 páginas do Power BI "Dashboard Producao" (2026-12-07)
--   Base de O.S. · Realizado Diário dos Serviços · Detalhe por Atividade
-- Fontes:
--   • O.S. encerradas, avanço de redes e pesquisa de vazamento ... já no banco (views "17 - sigos".bi_producao_*), sem carga;
--   • Parametros_Modelo.xlsx (abas dContrato, dItemTR, dAcaoItem, dCodigo, Regras, dAcaoNome) ... carga "parametros";
--   • Produção - Reformulado.xlsx (aba Escopo = meta mensal por consórcio × ação; aba Calendario = dias úteis) ... carga "meta".
-- As planilhas sobem como estão (o app lê as abas no aparelho e grava as linhas); o arquivo novo SUBSTITUI o anterior do mesmo tipo.
-- Regra do realizado = consulta qRealizado do Power BI (consórcio pela empresa/endereço, código "999 99 99", de-para dCodigo,
-- fiscalização 152 05 00 até a data da aba Regras, status extra só na fiscalização, preço = valor do contrato ÷ fator × % ÷ divisor).
-- Fluxo da carga: app_prod_carga_iniciar → app_prod_carga_lote (por aba) → app_prod_carga_finalizar | app_prod_carga_falha.

alter table public.perfil add column if not exists prod_bi_acesso boolean not null default false;     -- vê a Gestão da Produção
alter table public.perfil add column if not exists prod_carga_acesso boolean not null default false;  -- sobe as planilhas

create or replace function "17 - sigos".prod_bi_pode(p_uid uuid) returns boolean
language sql stable security definer set search_path to 'public' as $$
  select exists (select 1 from public.perfil p where p.id = p_uid and p.ativo and (p.funcao = 'admin' or coalesce(p.aux_acesso, false) or p.prod_bi_acesso or p.prod_carga_acesso))
$$;
create or replace function "17 - sigos".prod_carga_pode(p_uid uuid) returns boolean
language sql stable security definer set search_path to 'public' as $$
  select exists (select 1 from public.perfil p where p.id = p_uid and p.ativo and (p.funcao = 'admin' or p.prod_carga_acesso))
$$;

-- ───────────── tabelas (app-only) ─────────────
create table if not exists "17 - sigos".prod_bi_carga (
  id bigserial primary key,
  tipo text not null constraint prod_bi_carga_tipo_check check (tipo in ('parametros','meta','faturado')),
  nome_original text, sha256 text, linhas int,
  status text not null default 'pendente' check (status in ('pendente','ok','erro')),
  ativa boolean not null default false, aviso text, erro text,
  enviado_por uuid default auth.uid(), enviado_em timestamptz not null default now(), concluido_em timestamptz
);
-- uma linha da planilha por registro (dados = cabeçalho → valor, datas em AAAA-MM-DD)
create table if not exists "17 - sigos".prod_bi_linha (
  carga_id bigint not null references "17 - sigos".prod_bi_carga(id) on delete cascade,
  tabela text not null, ordem int not null, dados jsonb not null
);
create index if not exists prod_bi_linha_c on "17 - sigos".prod_bi_linha (carga_id, tabela);
-- tipo 'faturado' (Faturado.xlsx) entrou depois: refaz o check se a tabela já existia
alter table "17 - sigos".prod_bi_carga drop constraint if exists prod_bi_carga_tipo_check;
alter table "17 - sigos".prod_bi_carga add constraint prod_bi_carga_tipo_check check (tipo in ('parametros','meta','faturado'));
alter table "17 - sigos".prod_bi_carga enable row level security;
alter table "17 - sigos".prod_bi_linha enable row level security;
revoke all on "17 - sigos".prod_bi_carga, "17 - sigos".prod_bi_linha from public, anon, authenticated;

-- linhas ativas de uma aba
create or replace function "17 - sigos".prod_tab(p_tabela text) returns setof jsonb
language sql stable security definer set search_path to 'public' as $$
  select l.dados from "17 - sigos".prod_bi_linha l join "17 - sigos".prod_bi_carga k on k.id = l.carga_id and k.ativa
   where l.tabela = p_tabela order by l.ordem
$$;
-- valor da aba Regras (texto)
create or replace function "17 - sigos".prod_regra(p_regra text) returns text
language sql stable security definer set search_path to 'public' as $$
  select d->>'valor' from "17 - sigos".prod_tab('Regras') d where btrim(d->>'regra') = p_regra limit 1
$$;

-- ───────────── carga ─────────────
create or replace function public.app_prod_carga_iniciar(p_tipo text, p_nome text, p_sha256 text default null)
returns jsonb language plpgsql security definer set search_path to 'public' as $$
declare v_id bigint; v_aviso text; v_ant timestamptz;
begin
  if not "17 - sigos".prod_carga_pode(auth.uid()) then raise exception 'sem permissão para carregar as planilhas da Produção'; end if;
  if p_tipo not in ('parametros','meta','faturado') then raise exception 'tipo de arquivo inválido'; end if;
  select max(concluido_em) into v_ant from "17 - sigos".prod_bi_carga where tipo = p_tipo and status = 'ok' and sha256 is not null and sha256 = p_sha256;
  if v_ant is not null then v_aviso := 'idêntico ao já enviado em ' || to_char(v_ant at time zone 'America/Sao_Paulo', 'DD/MM/YYYY HH24:MI'); end if;
  insert into "17 - sigos".prod_bi_carga (tipo, nome_original, sha256, aviso) values (p_tipo, left(p_nome, 300), p_sha256, v_aviso) returning id into v_id;
  return jsonb_build_object('carga_id', v_id, 'aviso', v_aviso);
end $$;

-- p_tabela: parametros → dContrato | dItemTR | dAcaoItem | dCodigo | Regras | dAcaoNome ; meta → escopo | calendario
create or replace function public.app_prod_carga_lote(p_carga bigint, p_tabela text, p_inicio int, p_linhas jsonb)
returns int language plpgsql security definer set search_path to 'public' as $$
declare c "17 - sigos".prod_bi_carga; n int;
begin
  if not "17 - sigos".prod_carga_pode(auth.uid()) then raise exception 'sem permissão'; end if;
  select * into c from "17 - sigos".prod_bi_carga where id = p_carga and status = 'pendente';
  if not found then raise exception 'carga não encontrada ou já encerrada'; end if;
  if jsonb_typeof(p_linhas) <> 'array' then raise exception 'lote inválido'; end if;
  if not ((c.tipo = 'parametros' and p_tabela in ('dContrato','dItemTR','dAcaoItem','dCodigo','Regras','dAcaoNome'))
       or (c.tipo = 'meta' and p_tabela in ('escopo','calendario'))
       or (c.tipo = 'faturado' and p_tabela = 'faturado')) then
    raise exception 'aba % não pertence a esse tipo de carga', p_tabela; end if;
  insert into "17 - sigos".prod_bi_linha (carga_id, tabela, ordem, dados)
    select p_carga, p_tabela, coalesce(p_inicio, 0) + x.o::int, x.d from jsonb_array_elements(p_linhas) with ordinality as x(d, o);
  get diagnostics n = row_count;
  return n;
end $$;

-- troca de uma vez: vale só se chegou inteiro e com todas as abas; o anterior do mesmo tipo sai
create or replace function public.app_prod_carga_finalizar(p_carga bigint)
returns jsonb language plpgsql security definer set search_path to 'public' as $$
declare c "17 - sigos".prod_bi_carga; n int; falta text;
begin
  if not "17 - sigos".prod_carga_pode(auth.uid()) then raise exception 'sem permissão'; end if;
  select * into c from "17 - sigos".prod_bi_carga where id = p_carga and status = 'pendente' for update;
  if not found then raise exception 'carga não encontrada ou já encerrada'; end if;
  select string_agg(t, ', ') into falta from unnest(case c.tipo when 'parametros' then array['dContrato','dItemTR','dAcaoItem','dCodigo','Regras','dAcaoNome']
                                                                when 'meta' then array['escopo','calendario']
                                                                else array[]::text[] end) t   -- Faturado.xlsx pode vir sem lançamento (só o cabeçalho)
   where not exists (select 1 from "17 - sigos".prod_bi_linha l where l.carga_id = p_carga and l.tabela = t);
  if falta is not null then
    update "17 - sigos".prod_bi_carga set status = 'erro', erro = 'faltam abas: ' || falta, concluido_em = now() where id = p_carga;
    raise exception 'faltam abas no arquivo (%) — nada foi alterado', falta;
  end if;
  select count(*) into n from "17 - sigos".prod_bi_linha where carga_id = p_carga;
  update "17 - sigos".prod_bi_carga set ativa = false where tipo = c.tipo and ativa;
  delete from "17 - sigos".prod_bi_linha where carga_id in (select id from "17 - sigos".prod_bi_carga where tipo = c.tipo and id <> p_carga);
  update "17 - sigos".prod_bi_carga set status = 'ok', ativa = true, linhas = n, concluido_em = now() where id = p_carga;
  return jsonb_build_object('carga_id', p_carga, 'tipo', c.tipo, 'linhas', n, 'aviso', c.aviso);
end $$;

create or replace function public.app_prod_carga_falha(p_carga bigint, p_erro text)
returns void language plpgsql security definer set search_path to 'public' as $$
begin
  if not "17 - sigos".prod_carga_pode(auth.uid()) then raise exception 'sem permissão'; end if;
  update "17 - sigos".prod_bi_carga set status = 'erro', erro = left(p_erro, 500), concluido_em = now() where id = p_carga and status = 'pendente';
  if not found then return; end if;
  delete from "17 - sigos".prod_bi_linha where carga_id = p_carga;
end $$;

create or replace function public.app_prod_cargas_listar(p_limite int default 30)
returns jsonb language plpgsql stable security definer set search_path to 'public' as $$
begin
  if not "17 - sigos".prod_bi_pode(auth.uid()) then raise exception 'sem permissão'; end if;
  return jsonb_build_object('pode_carregar', "17 - sigos".prod_carga_pode(auth.uid()),
    'ativas', coalesce((select jsonb_agg(jsonb_build_object('id', k.id, 'tipo', k.tipo, 'nome', k.nome_original, 'linhas', k.linhas, 'em', k.concluido_em) order by k.tipo)
        from "17 - sigos".prod_bi_carga k where k.ativa), '[]'::jsonb),
    'historico', coalesce((select jsonb_agg(to_jsonb(h) order by h.enviado_em desc) from (
        select k.id, k.tipo, k.nome_original as nome, k.linhas, k.status, k.aviso, k.erro, k.enviado_em, (select nome from public.perfil p where p.id = k.enviado_por) as por
        from "17 - sigos".prod_bi_carga k order by k.enviado_em desc limit greatest(p_limite, 1)) h), '[]'::jsonb));
end $$;

-- ───────────── realizado = qRealizado do Power BI (SIGOS + avanço de redes + pesquisa) ─────────────
create or replace function "17 - sigos".prod_realizado()
returns table (n_os text, consorcio_id text, codigo text, categoria text, acao_id text, item_tr text, status text, executada int,
               quantidade numeric, conta_medicao int, data date, matricula text, endereco text, ocorrencia text, pasta_origem text,
               origem text, preco_unitario numeric, valor_produzido numeric)
language sql stable security definer set search_path to 'public' as $$
with rg as (
  select coalesce("17 - sigos".prod_regra('status_realizado'), 'EXECUTADA') st,
         nullif("17 - sigos".prod_regra('fiscalizacao_152_gerada_ate'), '')::date c152,
         upper(coalesce("17 - sigos".prod_regra('fiscalizacao_status_extra'), '#')) extra,
         nullif("17 - sigos".prod_regra('fator_vc_rem_basica'), '')::numeric fator),
ct as (select btrim(d->>'consorcio_id') consorcio_id, btrim(d->>'consorcio') consorcio, (d->>'valor_contrato')::numeric vc
         from "17 - sigos".prod_tab('dContrato') d where nullif(btrim(d->>'consorcio_id'), '') is not null),
itr as (select btrim(i->>'consorcio_id') consorcio_id, btrim(i->>'item_tr') item_tr,
              ct.vc / rg.fator * (i->>'pct_rem_basica')::numeric / nullif((i->>'divisor_formula')::numeric, 0) preco
         from "17 - sigos".prod_tab('dItemTR') i join ct on ct.consorcio_id = btrim(i->>'consorcio_id') cross join rg
        where nullif(btrim(i->>'consorcio_id'), '') is not null),
cod as (select distinct on (btrim(d->>'codigo')) btrim(d->>'codigo') codigo, d->>'categoria' categoria,
               nullif(btrim(d->>'acao_id'), '') acao_id, nullif(btrim(d->>'item_tr'), '') item_tr, d->>'unidade_qtd' unidade_qtd
          from "17 - sigos".prod_tab('dCodigo') d where nullif(btrim(d->>'codigo'), '') is not null),
s0 as (
  select o.*, case when upper(coalesce(o.empresa, '')) like '%INTEGRADAS%' then 'AI' when upper(coalesce(o.empresa, '')) like '%EFICI%' then 'EH'
                   when btrim(coalesce(o.empresa, '')) = '' and upper(coalesce(o.endereco, '')) like '%BETIM%' then 'EH'
                   when btrim(coalesce(o.empresa, '')) = '' and upper(coalesce(o.endereco, '')) like '%CONTAGEM%' then 'AI' end cons,
         regexp_replace(coalesce(o.codigo_bruto, ''), '[^0-9]', '', 'g') dig
    from "17 - sigos".bi_producao_os o where o.n_os is not null),
s1 as (
  select s0.*, case when length(dig) >= 7 then dig else lpad(dig, 7, '0') end p from s0 where cons is not null),
s2 as (
  select s1.*, left(p, 3) || ' ' || substr(p, 4, 2) || ' ' || right(p, 2) cod7 from s1),
s3 as (
  select s2.*, cod.unidade_qtd, cod.item_tr it,
         (s2.cod7 = '152 05 00' and rg.c152 is not null and s2.data_geracao is not null and s2.data_geracao::date <= rg.c152) e152,
         cod.acao_id ac0, coalesce(cod.categoria, 'Fora da lista') cat0, rg.st, rg.extra
    from s2 left join cod on cod.codigo = s2.cod7 cross join rg),
s4 as (
  select s3.*, case when e152 then '4.2.7' else ac0 end ac, case when e152 then 'Comprovação' else cat0 end cat from s3),
s5 as (
  select s4.*, case when upper(coalesce(s4.status, '')) = upper(s4.st)
                     or (s4.ac = '4.2.7' and s4.cod7 in ('676 79 00', '152 05 00') and upper(coalesce(s4.status, '')) = s4.extra) then 1 else 0 end exe from s4),
sig as (
  select s5.n_os, s5.cons, s5.cod7, s5.cat, s5.ac, s5.it, s5.status, s5.exe,
         case when s5.exe = 1 then (case when s5.unidade_qtd = 'm' then null else 1 end) else 0 end::numeric qtd,
         case when s5.exe = 1 and s5.cat = 'Medição' and s5.it is not null then 1 else 0 end med,
         s5.data_execucao::date dt, s5.matricula, s5.endereco, s5.ocorrencia, s5.pasta_origem, 'SIGOS'::text org, coalesce(itr.preco, 0) preco
    from s5 left join itr on itr.consorcio_id = s5.cons and itr.item_tr = s5.it),
red as (
  select r."Codigo" n_os, ct.consorcio_id cons, null::text cod7, 'Medição'::text cat,
         case when upper(coalesce(r."Tipo", '')) ~ '(HDD|MND|DESTRUTIV)' then '2.1.3' when upper(coalesce(r."Tipo", '')) ~ '(VCA|VALA|CÉU|CEU)' then '2.1.1' end ac,
         'REDE'::text it, rg.st status, 1 exe, r."Avanco"::numeric qtd, 1 med, r."Data" dt, null::text matricula, r."Intervencao" endereco, r."Observacao" ocorrencia,
         to_char(r."Data", 'YYYY-MM') pasta_origem, 'Avanço de obra'::text org
    from "17 - sigos".bi_producao_redes r join ct on ct.consorcio = r."Consorcio" cross join rg
   where lower(btrim(coalesce(r."Unidade", ''))) = 'm' and lower(coalesce(r."Atividade", '')) like '%tubula%'),
red2 as (select red.*, coalesce(itr.preco, 0) preco from red left join itr on itr.consorcio_id = red.cons and itr.item_tr = 'REDE' where red.ac is not null),
pq as (
  select 'PESQ-' || btrim(q."Consorcio_id") || '-' || to_char(q."Data", 'DD/MM/YYYY') || '-' || q."Colaborador" n_os, btrim(q."Consorcio_id") cons, null::text cod7,
         'Medição'::text cat, '4.2.6'::text ac, null::text it, rg.st status, 1 exe, coalesce(q.km_rede_pesquisado, 0)::numeric qtd, 0 med, q."Data" dt,
         null::text matricula, null::text endereco,
         'km andado ' || coalesce(q.km_andado, 0)::float8::text || ' · vazamentos ' || coalesce(q.vazamentos, 0)::text ocorrencia,
         to_char(q."Data", 'YYYY-MM') pasta_origem, 'AcquaHub pesquisa'::text org, 0::numeric preco
    from "17 - sigos".bi_producao_pesquisa q cross join rg)
select n_os, cons, cod7, cat, ac, it, status, exe, qtd, med, dt, matricula, endereco, ocorrencia, pasta_origem, org, preco,
       case when med = 1 then preco * coalesce(qtd, 0) else 0 end
  from (select * from sig union all select n_os, cons, cod7, cat, ac, it, status, exe, qtd, med, dt, matricula, endereco, ocorrencia, pasta_origem, org, preco from red2
        union all select * from pq) u
$$;
revoke all on function "17 - sigos".prod_realizado() from public, anon, authenticated;

-- ───────────── dados da tela (o resto das medidas é calculado no aparelho, como o DAX do Power BI) ─────────────
create or replace function public.app_prod_bi()
returns jsonb language plpgsql stable security definer set search_path to 'public' as $$
begin
  if not "17 - sigos".prod_bi_pode(auth.uid()) then raise exception 'sem permissão'; end if;
  return jsonb_build_object(
    'hoje', (now() at time zone 'America/Sao_Paulo')::date,
    'sigos_em', (select max(carregado_em) from "17 - sigos".bi_producao_os),
    'tab', (select coalesce(jsonb_object_agg(t, (select coalesce(jsonb_agg(d), '[]'::jsonb) from "17 - sigos".prod_tab(t) d)), '{}'::jsonb)
              from unnest(array['dContrato','dItemTR','dAcaoItem','dCodigo','Regras','dAcaoNome','escopo','calendario','faturado']) t),
    -- colunas: n_os, consórcio, código, categoria, ação, item TR, status, executada, quantidade, conta medição, data, matrícula, endereço, ocorrência, pasta, origem, preço, valor
    'real', coalesce((select jsonb_agg(jsonb_build_array(r.n_os, r.consorcio_id, r.codigo, r.categoria, r.acao_id, r.item_tr, r.status, r.executada, r.quantidade,
                       r.conta_medicao, r.data, r.matricula, r.endereco, r.ocorrencia, r.pasta_origem, r.origem, r.preco_unitario, r.valor_produzido))
                      from "17 - sigos".prod_realizado() r), '[]'::jsonb),
    'cargas', coalesce((select jsonb_agg(jsonb_build_object('tipo', k.tipo, 'nome', k.nome_original, 'linhas', k.linhas, 'em', k.concluido_em) order by k.tipo)
        from "17 - sigos".prod_bi_carga k where k.ativa), '[]'::jsonb));
end $$;

-- ───────────── acesso ─────────────
create or replace function public.app_prod_bi_acesso()
returns jsonb language sql stable security definer set search_path to 'public' as $$
  select jsonb_build_object('ver', "17 - sigos".prod_bi_pode(auth.uid()), 'carregar', "17 - sigos".prod_carga_pode(auth.uid()),
    'admin', exists (select 1 from public.perfil p where p.id = auth.uid() and p.ativo and p.funcao = 'admin'))
$$;
create or replace function public.app_prod_acesso_listar()
returns jsonb language plpgsql stable security definer set search_path to 'public' as $$
begin
  if not exists (select 1 from public.perfil where id = auth.uid() and ativo and funcao = 'admin') then raise exception 'sem permissão'; end if;
  return coalesce((select jsonb_agg(jsonb_build_object('id', p.id, 'nome', coalesce(p.nome, p.email), 'email', p.email, 'funcao', p.funcao, 'cargo', c.nome,
      'ver', coalesce(p.prod_bi_acesso, false), 'carregar', coalesce(p.prod_carga_acesso, false), 'admin', p.funcao = 'admin') order by coalesce(p.nome, p.email))
    from public.perfil p left join "9 - suprimentos".sup_cargo c on c.id = p.cargo_id where coalesce(p.ativo, true)), '[]'::jsonb);
end $$;
create or replace function public.app_prod_acesso_set(p_uuid uuid, p_ver boolean, p_carregar boolean)
returns void language plpgsql security definer set search_path to 'public' as $$
begin
  if not exists (select 1 from public.perfil where id = auth.uid() and ativo and funcao = 'admin') then raise exception 'sem permissão'; end if;
  update public.perfil set prod_bi_acesso = coalesce(p_ver, false), prod_carga_acesso = coalesce(p_carregar, false) where id = p_uuid;
end $$;

revoke all on function public.app_prod_carga_iniciar(text, text, text), public.app_prod_carga_lote(bigint, text, int, jsonb), public.app_prod_carga_finalizar(bigint),
  public.app_prod_carga_falha(bigint, text), public.app_prod_cargas_listar(int), public.app_prod_bi(), public.app_prod_bi_acesso(),
  public.app_prod_acesso_listar(), public.app_prod_acesso_set(uuid, boolean, boolean) from public, anon;
grant execute on function public.app_prod_carga_iniciar(text, text, text), public.app_prod_carga_lote(bigint, text, int, jsonb), public.app_prod_carga_finalizar(bigint),
  public.app_prod_carga_falha(bigint, text), public.app_prod_cargas_listar(int), public.app_prod_bi(), public.app_prod_bi_acesso(),
  public.app_prod_acesso_listar(), public.app_prod_acesso_set(uuid, boolean, boolean) to authenticated;
