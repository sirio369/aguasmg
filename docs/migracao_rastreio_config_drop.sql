-- Piloto de rastreamento — remove a configuração única da v554 (aplicar DEPOIS que a sw v555 estiver no ar).
-- O tempo entre pulsos passou a ser por aparelho ("22 - rastreio".aparelho.intervalo_s, docs/migracao_rastreio_aparelhos_historico.sql).
drop function if exists public.app_rastreio_config();
drop function if exists public.app_rastreio_config_salvar(int);
drop function if exists public.rastreio_config();
drop table if exists "22 - rastreio".config;
