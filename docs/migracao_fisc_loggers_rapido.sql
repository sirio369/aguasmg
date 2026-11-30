-- Consolidador: "Não foi possível carregar o dia" (30/11/2026) — app_fisc_dia estourava os 8 s.
-- Em fisc_execucoes o cruzamento logger × OS SIGOS (sg_txt) virou nested loop e recalculava sigos_os_base (plpgsql) a cada par
-- (364 registros × 6.732 OS ≈ 6,3 s). Agora a base da OS é calculada uma vez por logger (CTE materializada lg).
-- Só desempenho: mesmas linhas (5.753 de jul a nov/2026 comparadas, 0 diferença), hash das validações não muda.
-- APLICADO em produção em 30/11/2026 (migração fisc_loggers_rapido).
-- Backup da definição anterior: "12 - retaguarda"._bkp_funcdef_20261130.
create table if not exists "12 - retaguarda"._bkp_funcdef_20261130 (nome text, def text, em timestamptz default now());
revoke all on "12 - retaguarda"._bkp_funcdef_20261130 from public, anon, authenticated;

do $mig$
declare d0 text; d text; d1 text;
begin
  d0 := pg_get_functiondef('public.fisc_execucoes(date,date)'::regprocedure);

  d := replace(d0, E'  e_log as (\n', E'  -- base da OS calculada uma vez por logger (dentro do join era recalculada a cada par logger × OS)\n  lg as materialized (\n    select l.*, public.sigos_os_base(coalesce(nullif(trim(l.os_sigos), \'\'), l.os_copasa_instalacao)) bi,\n           public.sigos_os_base(l.os_copasa_remocao) br\n      from "8 - coleta_campo".instalacao_logger_calibracao l\n  ),\n  e_log as (\n');
  if d = d0 then raise exception 'fisc_execucoes: trecho 1 não encontrado'; end if;

  d1 := d;
  d := replace(d, E'from "8 - coleta_campo".instalacao_logger_calibracao l\n      left join sg_txt t on t.base = public.sigos_os_base(coalesce(nullif(trim(l.os_sigos), \'\'), l.os_copasa_instalacao))', E'from lg l\n      left join sg_txt t on t.base = l.bi');
  if d = d1 then raise exception 'fisc_execucoes: trecho 2 não encontrado'; end if;

  d1 := d;
  d := replace(d, E'from "8 - coleta_campo".instalacao_logger_calibracao l\n      left join sg_txt t on t.base = public.sigos_os_base(l.os_copasa_remocao)', E'from lg l\n      left join sg_txt t on t.base = l.br');
  if d = d1 then raise exception 'fisc_execucoes: trecho 3 não encontrado'; end if;

  insert into "12 - retaguarda"._bkp_funcdef_20261130(nome, def) values ('fisc_execucoes', d0);
  execute d;
end $mig$;
