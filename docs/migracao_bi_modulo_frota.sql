-- Módulo BI (public/bi.html), etapa 7 (2026-12-28): Gestão de Frotas.
-- Entra no catálogo com 5 subtelas. Seed: quem já abre o BI de Frotas; Qualidade dos Dados continua só do admin.
-- Não muda a tela atual nem a função dela: a nova nasce da definição que está no banco, sem a checagem antiga.
-- PARA, sem alterar nada, se a função não estiver como o esperado. Pode rodar mais de uma vez (não refaz o seed).
-- Depende de: migracao_bi_modulo.sql, migracao_frota_bi.sql, migracao_frota_ticket_log.sql.
begin;

with novas as (
  insert into "21 - admin".bi_tela (chave, bi, nome, ordem, so_admin) values
    ('frota.res', 'frota', 'Resumo', 1, false), ('frota.orc', 'frota', 'Orçado × Realizado', 2, false), ('frota.frota', 'frota', 'Frota', 3, false),
    ('frota.comb', 'frota', 'Combustível', 4, false), ('frota.qual', 'frota', 'Qualidade dos Dados', 5, true)
  on conflict (chave) do nothing returning chave, so_admin
)
insert into "21 - admin".bi_acesso (tela, perfil_id)
select n.chave, p.id from novas n cross join public.perfil p
 where not n.so_admin and coalesce(p.ativo, true) and p.funcao <> 'admin' and coalesce("10 - Frotas".frota_bi_pode(p.id), false)
on conflict do nothing;

-- mesmas consultas da tela atual, com a checagem de acesso fora
do $mig$
declare d text := pg_get_functiondef('public.app_frota_bi()'::regprocedure); n int; cab text := 'FUNCTION public.app_frota_bi(';
  trava text := 'if not "10 - Frotas".frota_bi_pode(auth.uid()) then raise exception ''sem permissão''; end if;';
begin
  n := (length(d) - length(replace(d, trava, ''))) / length(trava);
  if n <> 1 or position(cab in d) = 0 then raise exception 'app_frota_bi diferente do esperado — nada foi alterado'; end if;
  execute replace(replace(d, trava, ''), cab, 'FUNCTION "10 - Frotas".frota_bi_dados(');
  revoke all on function "10 - Frotas".frota_bi_dados() from public, anon, authenticated;
end
$mig$;

-- cada subtela recebe só as listas que mostra; Resumo e Orçado × Realizado não mostram pessoa, placa nem posto e por isso não os recebem
create or replace function public.app_bi_frota(p_tela text) returns jsonb
language plpgsql stable security definer set search_path to 'public' as $$
declare chaves text[]; d jsonb; r jsonb; k text; fora text[] := '{}';
begin
  if not coalesce("21 - admin".bi_pode(auth.uid(), p_tela), false) or p_tela not like 'frota.%' then raise exception 'sem permissão para esta tela'; end if;
  chaves := case p_tela when 'frota.res' then array['itens','orc','areas','grupos','abast'] when 'frota.orc' then array['itens','orc','areas','grupos']
                        when 'frota.frota' then array['itens','grupos'] when 'frota.comb' then array['abast'] when 'frota.qual' then array['itens','depara','grupos'] end;
  if chaves is null then return '{}'::jsonb; end if;
  if p_tela in ('frota.res', 'frota.orc') then fora := array['Colaborador','ID','Descrição','Setor','Pendências','Motorista','Placa','Posto','Alerta'];
  elsif p_tela = 'frota.qual' then fora := array['Colaborador']; end if;
  d := "10 - Frotas".frota_bi_dados();
  r := jsonb_build_object('hoje', d -> 'hoje', 'cargas', coalesce((select jsonb_agg(x - 'nome') from jsonb_array_elements(d -> 'cargas') x), '[]'::jsonb));
  foreach k in array chaves loop
    r := r || jsonb_build_object(k, coalesce((select jsonb_agg(x - fora) from jsonb_array_elements(d -> k) x), '[]'::jsonb));
  end loop;
  return r;
end $$;
revoke all on function public.app_bi_frota(text) from public, anon;
grant execute on function public.app_bi_frota(text) to authenticated;

commit;
