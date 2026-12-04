-- Família "Implantação de DMC" no SIGOS (2026-12-03) — APLICADA em 03/12/2026.
-- Código 521 79 00 "MELHORIAS OPERACIONAIS CONTRATO PERFORMANCE COMBATE PERDAS" passa a ser o serviço de
-- implantação de DMC (Werneck · Setorização · DMC e VRP; ver migracao_sigos_codigos.sql). Antes caía no "else"
-- das funções e apareceria no Consolidador/Validação/RDO/Vitrine com o texto cru do SIGOS, no fim da lista.
-- Usado por fisc_execucoes (Consolidador e Validação), rdo_eventos, app_vitrine_feed, app_vitrine_sigos.
-- Em 03/12 não havia nenhuma OS 521 no SIGOS → nenhum dia já validado muda.
-- Editado por substituição de texto nas funções atuais (preserva o resto da regra); idempotente.
do $mig$
declare d text; n text;
begin
  -- grupo (família)
  d := pg_get_functiondef('public.sigos_servico_grupo(text)'::regprocedure);
  if d !~ 'MELHORIAS OPERACIONAIS' then
    n := replace(d, $x$when p_desc ~* 'REDE AGUA' then$x$,
                    $x$when p_desc ~* '^MELHORIAS OPERACIONAIS' then 'Implantação de DMC'   -- 521 79 00 (2026-12-03)
    when p_desc ~* 'REDE AGUA' then$x$);
    if n = d then raise exception 'âncora não encontrada em sigos_servico_grupo'; end if;
    execute n;
  end if;
  -- ordem da família (logo depois de VRP 30, antes de Telemetria 35)
  d := pg_get_functiondef('public.rdo_familia_ordem(text)'::regprocedure);
  if d !~ 'DMC' then
    n := replace(d, $x$when 'VRP' then 30$x$,
                    $x$when 'VRP' then 30 when 'Implantação de DMC' then 32$x$);
    if n = d then raise exception 'âncora não encontrada em rdo_familia_ordem'; end if;
    execute n;
  end if;
  -- nome legível do serviço
  d := pg_get_functiondef('public.sigos_servico_nome(text)'::regprocedure);
  if d !~ 'MELHORIAS OPERACIONAIS' then
    n := replace(d, $x$when d ~ 'VISTORIA' then$x$,
                    $x$when d ~ '^MELHORIAS OPERACIONAIS' then 'implantação de DMC'
    when d ~ 'VISTORIA' then$x$);
    if n = d then raise exception 'âncora não encontrada em sigos_servico_nome'; end if;
    execute n;
  end if;
end $mig$;
