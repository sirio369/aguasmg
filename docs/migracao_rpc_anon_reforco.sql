-- Segurança (auditoria 19/12/2026): 3 funções SECURITY DEFINER do public seguiam executáveis por `anon`
-- pelo EXECUTE padrão de PUBLIC (nunca foram revogadas). Não havia furo: as três recusam auth.uid() nulo
-- na 1ª linha. O reforço tira o anon do privilégio, para a proteção não depender só do corpo da função
-- (foi o corpo que falhou no HD, docs/migracao_hd_rpc_anon.sql).
--
--  * app_frota_veiculo_vincular / app_proj_troca_ramal_lista → o front chama: só `authenticated`.
--  * _nrw_fraude_gate → helper interno, chamado só por RPCs SECURITY DEFINER (rodam como postgres,
--    ex.: docs/migracao_sit_imoveis.sql). O front não chama: ninguém da API executa.
-- O `revoke ... from public` é o que tira o anon (e também o authenticated, por isso o grant logo abaixo).
-- Conferir depois com qa/auditoria_funcoes_anon.sql: deve sobrar só bi_dados + helpers invoker de cálculo.

revoke execute on function public.app_frota_veiculo_vincular(bigint, uuid, text[]) from public, anon;
grant  execute on function public.app_frota_veiculo_vincular(bigint, uuid, text[]) to authenticated;

revoke execute on function public.app_proj_troca_ramal_lista()                     from public, anon;
grant  execute on function public.app_proj_troca_ramal_lista()                     to authenticated;

revoke execute on function public._nrw_fraude_gate()                               from public, anon, authenticated;
