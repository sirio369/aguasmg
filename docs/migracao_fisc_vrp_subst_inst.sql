-- Consolidador — Substituição e Instalação de VRP em atividades próprias (2026-12-04, pedido do usuário)
-- Antes: toda OS de VRP (app ou SIGOS) caía em 'Manutenção de VRP' — a substituição VRP-OS-2026-0134 / SIGOS 00127948146401
-- (cód. 1638000 "VALVULA CONTROL.PRES SUBST.") aparecia como manutenção.
--   'Vistoria primária de VRP' = visita primária do app                                    → fisc_ordem 30 (sem mudança)
--   'Manutenção de VRP'        = OS do app preventiva/corretiva + SIGOS 1637900             → fisc_ordem 31
--   'Substituição de VRP'      = OS do app origem 'substituicao' + SIGOS 1638000            → fisc_ordem 32
--   'Instalação de VRP'        = OS do app origem 'instalacao' + SIGOS 1638200              → fisc_ordem 33
-- (instalação: a VRP nova é cadastrada antes pela gestão; a OS do app com origem 'instalacao' ainda não existe na tela —
--  quando existir, já cai aqui. SIGOS 1638200 ainda sem nenhuma OS.)
-- Só fisc_execucoes/fisc_ordem mudam (RDO/Vitrine não usam). A função é remendada a partir da definição em produção
-- (trechos conferidos 1 a 1; aborta se algum não for achado).
-- Validação (mesma regra da separação de 13/11, docs/migracao_fisc_vrp_separado.sql), só nos dias afetados:
--   * linha 'atv:Manutenção de VRP' validada e em dia → a que sobra e as linhas novas nascem validadas (mesmo autor/data/obs);
--   * dia validado que estava em dia → snapshot e hash refeitos (mesmo autor/data) — continua validado;
--   * o que já estava "mudou"/pendente continua assim.
-- APLICADA em produção 04/12/2026. Dias validados afetados: 20/10 ZA0200 (VRP-OS-2026-0012, substituição → linha passou
-- para 'Substituição de VRP') e 26/10 ZA0200 (só reconferido; nada mudou). Os dois seguem validados e em dia.
-- Backups: "12 - retaguarda"._bkp_funcdef_20261204, _bkp_fisc_linha_val_vrpsub_20261204, _bkp_fisc_dia_vrpsub_20261204.
-- Em 3 ETAPAS (rodar uma de cada vez): fisc_dia_dados/fisc_linhas levam ~5 s por dia e tudo junto passa do limite de
-- ~1 min de uma chamada do MCP. O estado "antes" fica guardado em _mig_vrpsub_* entre as etapas (apagadas na etapa 3).

set statement_timeout = '10min';

-- =============== ETAPA 1: backups + estado ANTES (dias afetados, dias validados em dia, linhas validadas em dia) ===============
create table if not exists "12 - retaguarda"._bkp_funcdef_20261204 as
  select p.proname nome, pg_get_functiondef(p.oid) def, now() em from pg_proc p
   where p.oid in ('public.fisc_execucoes(date,date)'::regprocedure, 'public.fisc_ordem(text)'::regprocedure);
create table if not exists "12 - retaguarda"._bkp_fisc_linha_val_vrpsub_20261204 as
  select * from "12 - retaguarda".fisc_linha_val where chave like 'atv:%VRP';
create table if not exists "12 - retaguarda"._bkp_fisc_dia_vrpsub_20261204 as select * from "12 - retaguarda".fisc_dia;
-- dias afetados direto nas tabelas (fisc_execucoes do período todo é lento demais; dia a mais aqui só custa tempo)
create table "12 - retaguarda"._mig_vrpsub_afet as
  select (o.executado_em at time zone 'America/Sao_Paulo')::date dia, o.consorcio za from "8 - coleta_campo".vrp_os o
   where o.origem in ('substituicao', 'instalacao') and o.executado_em is not null
  union
  select s.data_execucao::date, s.consorcio from "17 - sigos".vw_os_situacao s
   where s.cod_servico in ('1638000', '1638200') and s.data_execucao is not null;
-- em laço: numa junção o planejador calculava fisc_dia_dados p/ todos os dias validados (134), não só os afetados
create table "12 - retaguarda"._mig_vrpsub_dia_ok (dia date, za text);
create table "12 - retaguarda"._mig_vrpsub_lin_ok as select * from "12 - retaguarda".fisc_linha_val where false;
do $m$ declare k record; begin
  for k in select f.dia, f.za, f.hash from "12 - retaguarda".fisc_dia f join "12 - retaguarda"._mig_vrpsub_afet a using (dia, za) loop
    if k.hash = public.fisc_dia_hash(public.fisc_dia_dados(k.dia, k.za)) then insert into "12 - retaguarda"._mig_vrpsub_dia_ok values (k.dia, k.za); end if;
  end loop;
  for k in select v.* from "12 - retaguarda".fisc_linha_val v join "12 - retaguarda"._mig_vrpsub_afet a using (dia, za)
            where v.chave = 'atv:Manutenção de VRP' and v.status = 'validada' loop
    if k.hash = (select l.hash from public.fisc_linhas(k.dia, k.dia, k.za) l where l.chave = k.chave) then
      insert into "12 - retaguarda"._mig_vrpsub_lin_ok select * from "12 - retaguarda".fisc_linha_val v where v.dia = k.dia and v.za = k.za and v.chave = k.chave; end if;
  end loop;
end $m$;

-- =============== ETAPA 2: fisc_ordem + fisc_execucoes ===============
create or replace function public.fisc_ordem(p_atividade text)
 returns integer language sql immutable as $f$
  select case p_atividade
    when 'Pesquisa de vazamento' then 10 when 'Correção de vazamento' then 12
    when 'Logger temporário — instalação' then 20 when 'Logger temporário — remoção' then 21
    when 'Logger fixo — instalação' then 22 when 'Logger fixo — remoção' then 23
    when 'Loggers de pressão' then 20 when 'Mapeamento de pressão' then 25
    when 'Ramais das redes' then 46
    when 'Vistoria primária de VRP' then 30 when 'Manutenção de VRP' then 31
    when 'Substituição de VRP' then 32 when 'Instalação de VRP' then 33
    else public.rdo_familia_ordem(p_atividade) end;
$f$;

do $mig$
declare d text; a text; b text;
begin
  d := pg_get_functiondef('public.fisc_execucoes(date,date)'::regprocedure);
  if position('Substituição de VRP' in d) > 0 then return; end if;
  -- (1) OS do app: atividade pela origem da OS
  a := $x$o.consorcio z, 'VRP'::text atv, 'app:vrp_os:' || o.id eid,$x$;
  b := $x$o.consorcio z,
           case o.origem when 'substituicao' then 'Substituição de VRP' when 'instalacao' then 'Instalação de VRP' else 'VRP' end::text atv,
           'app:vrp_os:' || o.id eid,$x$;
  if (length(d) - length(replace(d, a, ''))) / length(a) <> 1 then raise exception 'trecho 1 não achado'; end if;
  d := replace(d, a, b);
  -- (2) OS do app: nome do serviço
  a := $x$'Manutenção de VRP'::text srv,$x$;
  b := $x$case o.origem when 'substituicao' then 'Substituição de VRP' when 'instalacao' then 'Instalação de VRP' else 'Manutenção de VRP' end::text srv,$x$;
  if (length(d) - length(replace(d, a, ''))) / length(a) <> 1 then raise exception 'trecho 2 não achado'; end if;
  d := replace(d, a, b);
  -- (3) OS SIGOS sem app: atividade pelo código
  a := $x$case when s.cod = '2807900' then 'Logger fixo — instalação' else s.fam end, 'sigos:' || s.numero,$x$;
  b := $x$case when s.cod = '2807900' then 'Logger fixo — instalação'
                when s.cod = '1638000' then 'Substituição de VRP' when s.cod = '1638200' then 'Instalação de VRP'
                else s.fam end, 'sigos:' || s.numero,$x$;
  if (length(d) - length(replace(d, a, ''))) / length(a) <> 1 then raise exception 'trecho 3 não achado'; end if;
  execute replace(d, a, b);
end $mig$;

-- =============== ETAPA 3: validações (linhas e dias que estavam em dia continuam validados) ===============
do $mig$
declare k record; dd jsonb;
begin
  -- linha 'Manutenção de VRP' validada em dia → a que sobra e as novas nascem validadas (mesmo autor/data/obs)
  for k in select * from "12 - retaguarda"._mig_vrpsub_lin_ok loop
    delete from "12 - retaguarda".fisc_linha_val where dia = k.dia and za = k.za and chave = 'atv:Manutenção de VRP';
    insert into "12 - retaguarda".fisc_linha_val(dia, za, chave, status, hash, obs, por, por_nome, em)
    select k.dia, k.za, l.chave, 'validada', l.hash, k.obs, k.por, k.por_nome, k.em
      from public.fisc_linhas(k.dia, k.dia, k.za) l
     where l.chave in ('atv:Manutenção de VRP', 'atv:Substituição de VRP', 'atv:Instalação de VRP')
    on conflict (dia, za, chave) do update set status = 'validada', hash = excluded.hash, obs = excluded.obs,
      por = excluded.por, por_nome = excluded.por_nome, em = excluded.em;
  end loop;
  -- dia validado em dia: snapshot e hash refeitos (mesma regra do app_fisc_dia_validar), autor/data mantidos
  for k in select * from "12 - retaguarda"._mig_vrpsub_dia_ok loop
    dd := public.fisc_dia_dados(k.dia, k.za);
    update "12 - retaguarda".fisc_dia f set hash = public.fisc_dia_hash(dd),
      snapshot = jsonb_build_object('dia', f.dia, 'za', f.za,
        'linhas', coalesce((select jsonb_agg(x - 'val' - 'hash') from jsonb_array_elements(dd->'linhas') x where x->'val'->>'status' = 'validada'), '[]'::jsonb),
        'projetos', coalesce((select jsonb_agg(x - 'val' - 'hash') from jsonb_array_elements(dd->'projetos') x where x->'val'->>'status' = 'validada' or public.fisc_sem_avanco(x)), '[]'::jsonb))
     where f.dia = k.dia and f.za = k.za;
  end loop;
end $mig$;
drop table "12 - retaguarda"._mig_vrpsub_afet, "12 - retaguarda"._mig_vrpsub_dia_ok, "12 - retaguarda"._mig_vrpsub_lin_ok;
