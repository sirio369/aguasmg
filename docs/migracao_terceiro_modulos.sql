-- Terceiro só com os módulos de Execução e Fiscalização (2026-11-30).
-- Terceiro = perfil.modalidade = 'TERCEIRO' (mesma regra do ponto e do organograma).
-- Só acrescenta a chave 'terceiro' no app_me que já está no banco, sem reescrever o resto. Pode rodar mais de uma vez.
do $mig$
declare d text; marca text := '''equipes'',''[]''::jsonb';
begin
  d := pg_get_functiondef('public.app_me()'::regprocedure);
  if position('''terceiro''' in d) > 0 then raise notice 'app_me já informa terceiro'; return; end if;
  if position(marca in d) = 0 or position('v_p public.perfil' in d) = 0 then
    raise exception 'app_me diferente do esperado — nada foi alterado'; end if;
  execute replace(d, marca, '''terceiro'', upper(btrim(coalesce(v_p.modalidade, ''''))) = ''TERCEIRO'', ' || marca);
end
$mig$;
