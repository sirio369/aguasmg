-- Avisos: terceiros (perfil.modalidade = 'TERCEIRO') ficam fora do público de todos os avisos (2026-12-17; lista de pessoas em 2026-12-27).
-- aviso_no_publico é a regra única: vale para o pop-up, a contagem do visto, a prévia do público, o relatório e os lembretes.
-- app_aviso_opcoes: o terceiro sai também da lista "Pessoas" do formulário (escolhido pelo nome, não receberia nada).
-- Admin continua vendo. Quem já visualizou um aviso segue no relatório dele.
-- Só acrescenta a condição nas funções que estão no banco e PARA, sem alterar nenhuma das duas, se o trecho esperado não
-- estiver lá exatamente uma vez. Pode rodar mais de uma vez.
do $mig$
declare f text; d text; a text := 'coalesce(p.ativo,true)';
begin
  foreach f in array array['public.aviso_no_publico(jsonb,uuid)','public.app_aviso_opcoes()'] loop
    d := pg_get_functiondef(f::regprocedure);
    if position('TERCEIRO' in d) > 0 then raise notice '% já exclui terceiros', f; continue; end if;
    if (length(d) - length(replace(d, a, ''))) / length(a) <> 1 then
      raise exception '% diferente do esperado — nada foi alterado', f;
    end if;
    execute replace(d, a, a || E'\n      and (p.funcao = ''admin'' or upper(btrim(coalesce(p.modalidade,''''))) <> ''TERCEIRO'')');
  end loop;
end
$mig$;
