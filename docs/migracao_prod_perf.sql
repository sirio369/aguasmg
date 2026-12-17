-- Gestão da Produção · aba Performance (IRVP e Parcela 2), só administrador (2026-12-11). Rodar depois de migracao_prod_bi.sql.
-- Volumes: direto das tabelas do AcquaHub (macro por ponto das fronteiras de ZA e micromedição mensal), mesmo método dos CSVs do Power BI.
-- Parâmetros: Parametros_Performance.xlsx (abas Fatores, LinhaBase, Contrato), carga "performance".

alter table "17 - sigos".prod_bi_carga drop constraint if exists prod_bi_carga_tipo_check;
alter table "17 - sigos".prod_bi_carga add constraint prod_bi_carga_tipo_check check (tipo in ('parametros','meta','faturado','performance'));

create or replace function public.app_prod_carga_iniciar(p_tipo text, p_nome text, p_sha256 text default null)
returns jsonb language plpgsql security definer set search_path to 'public' as $$
declare v_id bigint; v_aviso text; v_ant timestamptz;
begin
  if not "17 - sigos".prod_carga_pode(auth.uid()) then raise exception 'sem permissão para carregar as planilhas da Produção'; end if;
  if p_tipo not in ('parametros','meta','faturado','performance') then raise exception 'tipo de arquivo inválido'; end if;
  select max(concluido_em) into v_ant from "17 - sigos".prod_bi_carga where tipo = p_tipo and status = 'ok' and sha256 is not null and sha256 = p_sha256;
  if v_ant is not null then v_aviso := 'idêntico ao já enviado em ' || to_char(v_ant at time zone 'America/Sao_Paulo', 'DD/MM/YYYY HH24:MI'); end if;
  insert into "17 - sigos".prod_bi_carga (tipo, nome_original, sha256, aviso) values (p_tipo, left(p_nome, 300), p_sha256, v_aviso) returning id into v_id;
  return jsonb_build_object('carga_id', v_id, 'aviso', v_aviso);
end $$;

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
       or (c.tipo = 'faturado' and p_tabela = 'faturado')
       or (c.tipo = 'performance' and p_tabela in ('tFatores','tLinhaBase','tContrato'))) then
    raise exception 'aba % não pertence a esse tipo de carga', p_tabela; end if;
  insert into "17 - sigos".prod_bi_linha (carga_id, tabela, ordem, dados)
    select p_carga, p_tabela, coalesce(p_inicio, 0) + x.o::int, x.d from jsonb_array_elements(p_linhas) with ordinality as x(d, o);
  get diagnostics n = row_count;
  return n;
end $$;

create or replace function public.app_prod_carga_finalizar(p_carga bigint)
returns jsonb language plpgsql security definer set search_path to 'public' as $$
declare c "17 - sigos".prod_bi_carga; n int; falta text;
begin
  if not "17 - sigos".prod_carga_pode(auth.uid()) then raise exception 'sem permissão'; end if;
  select * into c from "17 - sigos".prod_bi_carga where id = p_carga and status = 'pendente' for update;
  if not found then raise exception 'carga não encontrada ou já encerrada'; end if;
  select string_agg(t, ', ') into falta from unnest(case c.tipo when 'parametros' then array['dContrato','dItemTR','dAcaoItem','dCodigo','Regras','dAcaoNome']
                                                                when 'meta' then array['escopo','calendario']
                                                                when 'performance' then array['tFatores','tLinhaBase','tContrato']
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

create or replace function public.app_prod_perf()
returns jsonb language plpgsql stable security definer set search_path to 'public' as $$
begin
  if not exists (select 1 from public.perfil where id = auth.uid() and ativo and funcao = 'admin') then raise exception 'sem permissão'; end if;
  return jsonb_build_object(
    'tab', (select coalesce(jsonb_object_agg(t, (select coalesce(jsonb_agg(d), '[]'::jsonb) from "17 - sigos".prod_tab(t) d)), '{}'::jsonb)
              from unnest(array['tFatores','tLinhaBase','tContrato']) t),
    -- macro: za, competência, macromedidor, função, volume (m³); volume zero fica de fora, como no CSV
    'macro', coalesce((select jsonb_agg(jsonb_build_array(x.za, x.competencia, x.tag, x.funcao, x.v) order by x.za, x.competencia, x.tag) from (
        select m.consorcio::text za, m.competencia::text competencia, m.cd_no_agua::text tag, m.funcao::text funcao, sum(m.volume_total_m3) v
          from "11 - perdas_nrw".macro_mensal m
          join (select distinct cd_no_agua, consorcio from "2 - infra_agua".macro_fechamento where fechamento_za) f
            on f.cd_no_agua = m.cd_no_agua and f.consorcio = m.consorcio
         group by 1, 2, 3, 4 having sum(m.volume_total_m3) <> 0) x), '[]'::jsonb),
    'micro', coalesce((select jsonb_agg(jsonb_build_array(y.za, y.competencia, y.vc) order by y.za, y.competencia) from (
        select za::text za, competencia::text competencia, sum(coalesce(qt_volume_, 0)) + sum(coalesce(qt_vol_fac, 0)) vc
          from "5 - info_copasa".micromedicao_historico group by 1, 2) y), '[]'::jsonb));
end $$;

revoke all on function public.app_prod_perf() from public, anon;
grant execute on function public.app_prod_perf() to authenticated;
