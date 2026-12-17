-- Avisos: terceiros (perfil.modalidade = 'TERCEIRO') ficam fora do público de todos os avisos (2026-12-17).
-- aviso_no_publico é a regra única: vale para o pop-up, a contagem do visto, a prévia do público, o relatório e os lembretes.
-- Admin continua vendo. Quem já visualizou um aviso segue no relatório dele.
-- Só acrescenta a condição na função que está no banco e PARA, sem alterar nada, se o trecho esperado não estiver lá
-- exatamente uma vez. Pode rodar mais de uma vez.
do $mig$
declare d text; a text := 'coalesce(p.ativo,true)';
begin
  d := pg_get_functiondef('public.aviso_no_publico(jsonb,uuid)'::regprocedure);
  if position('TERCEIRO' in d) > 0 then raise notice 'aviso_no_publico já exclui terceiros'; return; end if;
  if (length(d) - length(replace(d, a, ''))) / length(a) <> 1 then
    raise exception 'aviso_no_publico diferente do esperado — nada foi alterado';
  end if;
  execute replace(d, a, a || E'\n      and (p.funcao = ''admin'' or upper(btrim(coalesce(p.modalidade,''''))) <> ''TERCEIRO'')');
end
$mig$;
