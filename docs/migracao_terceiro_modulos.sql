-- Terceiro só com os módulos de Execução e Fiscalização (2026-11-30).
-- Terceiro = perfil.modalidade = 'TERCEIRO' (mesma regra do ponto e do organograma).
-- Exceção "por enquanto": quem JÁ ESTÁ com material em posse mantém o Almoxarifado (para devolver, a pessoa precisa do código
-- que aparece no app dela). Posse = saldo de material/ferramenta maior que zero ou termo de equipamento aberto; EPI não conta.
-- Devolveu tudo, perde o módulo no próximo acesso.
-- Só acrescenta chaves no app_me que já está no banco, sem reescrever o resto. Pode rodar mais de uma vez.
create or replace function "9 - suprimentos".terceiro_com_material(p_uid uuid) returns boolean
language sql stable security definer set search_path to 'public' as $$
  select exists (select 1 from "9 - suprimentos".sup_saldo s where s.colaborador_uuid = p_uid and s.saldo > 0)
      or exists (select 1 from "9 - suprimentos".sup_termo t where t.colaborador_uuid = p_uid and t.status in ('pendente', 'ativo'))
$$;
revoke all on function "9 - suprimentos".terceiro_com_material(uuid) from public, anon, authenticated;

do $mig$
declare d text; marca text := '''equipes'',''[]''::jsonb';
begin
  d := pg_get_functiondef('public.app_me()'::regprocedure);
  if position('''terceiro_almox''' in d) > 0 then raise notice 'app_me já informa terceiro'; return; end if;
  if position(marca in d) = 0 or position('v_p public.perfil' in d) = 0 or position('''terceiro''' in d) > 0 then
    raise exception 'app_me diferente do esperado — nada foi alterado'; end if;
  execute replace(d, marca, '''terceiro'', upper(btrim(coalesce(v_p.modalidade, ''''))) = ''TERCEIRO'', ''terceiro_almox'', upper(btrim(coalesce(v_p.modalidade, ''''))) = ''TERCEIRO'' and "9 - suprimentos".terceiro_com_material(v_id), ' || marca);
end
$mig$;
