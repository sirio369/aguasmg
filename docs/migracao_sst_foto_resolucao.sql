-- QSMS campo › Inspeção: foto da resolução na não conformidade "Corrigida na hora" (2026-12-01).
-- O app manda a chave do anexo em itens[].foto_resolucao; grava em sst_inspecao_item.trat_foto (a mesma coluna da
-- "Foto da tratativa" que a gestão já mostra). Foto opcional.
-- Só acrescenta a coluna ao insert da função que já está no banco. Pode rodar mais de uma vez.
-- Aplicar ANTES de publicar o app: sem isso a foto sobe, mas não é ligada ao item.
do $mig$
declare
  d text;
  cols text := 'trat_status, trat_obs, trat_em,';
  val text := 'case when v_res = ''NC'' and v_trat then nullif(btrim(it->>''tratativa''),'''') end,';
  novo text := 'case when v_res = ''NC'' and v_trat and nullif(it->>''foto_resolucao'','''') is not null then v_anx->>(it->>''foto_resolucao'') end,';
begin
  d := pg_get_functiondef('public.app_sst_inspecao_registrar(uuid,jsonb,jsonb)'::regprocedure);
  if position('foto_resolucao' in d) > 0 then raise notice 'já grava a foto da resolução'; return; end if;
  if position(cols in d) = 0 or position(val in d) = 0 then raise exception 'app_sst_inspecao_registrar diferente do esperado — nada foi alterado'; end if;
  d := replace(d, cols, 'trat_status, trat_obs, trat_foto, trat_em,');
  d := replace(d, val, val || E'\n      ' || novo);
  execute d;
end
$mig$;
