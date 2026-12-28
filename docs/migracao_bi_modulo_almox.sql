-- Módulo BI (public/bi.html), etapa 5 (2026-12-28): Estoque e Almoxarifado, que junta o BI Almoxarifado e a área Estoque da Gestão de Suprimentos.
-- Entra no catálogo com 9 subtelas. Seed: telas do almoxarifado → quem já abre o BI Almoxarifado; telas do estoque → quem já abre a Gestão de
-- Suprimentos. "Estoque" existe hoje nos dois, então começa com os dois grupos.
-- Não muda as telas atuais nem as funções delas: as duas novas nascem da definição que está no banco, sem a checagem antiga.
-- PARA, sem alterar nada, se alguma dessas funções não estiver como o esperado. Pode rodar mais de uma vez (não refaz o seed).
-- Depende de: migracao_bi_modulo.sql, migracao_almox_bi.sql, migracao_sup_estoque.sql.
begin;

with novas as (
  insert into "21 - admin".bi_tela (chave, bi, nome, ordem, so_admin) values
    ('almox.ger', 'almox', 'Visão Geral', 1, false), ('almox.cons', 'almox', 'Consumo', 2, false), ('almox.epi', 'almox', 'EPI', 3, false),
    ('almox.eq', 'almox', 'Equipamentos e Ferramentas', 4, false), ('almox.pend', 'almox', 'Pendências', 5, false), ('almox.est', 'almox', 'Estoque', 6, false),
    ('almox.conc', 'almox', 'Concentração e Obras', 7, false), ('almox.itens', 'almox', 'Itens em estoque', 8, false), ('almox.qual', 'almox', 'Qualidade do estoque', 9, false)
  on conflict (chave) do nothing returning chave
)
insert into "21 - admin".bi_acesso (tela, perfil_id)
select n.chave, p.id from novas n cross join public.perfil p
 where coalesce(p.ativo, true) and p.funcao <> 'admin'
   and ((n.chave in ('almox.ger', 'almox.cons', 'almox.epi', 'almox.eq', 'almox.pend', 'almox.est') and coalesce("9 - suprimentos".almox_bi_pode(p.id), false))
     or (n.chave in ('almox.est', 'almox.conc', 'almox.itens', 'almox.qual') and coalesce("9 - suprimentos".sup_bi_pode(p.id), false)))
on conflict do nothing;

-- mesmas consultas das telas atuais, com a checagem de acesso fora
do $mig$
declare d text; f record; n int; cab text;
begin
  for f in select * from (values
      ('app_almox_bi',       'almox_bi_dados',   'if not "9 - suprimentos".almox_bi_pode(auth.uid()) then raise exception ''sem permissão''; end if;'),
      ('app_sup_bi_estoque', 'estoque_bi_dados', 'if not "9 - suprimentos".sup_bi_pode(auth.uid()) then raise exception ''sem permissão''; end if;')) v(de, para, trava) loop
    d := pg_get_functiondef(format('public.%I()', f.de)::regprocedure);
    cab := 'FUNCTION public.' || f.de || '(';
    n := (length(d) - length(replace(d, f.trava, ''))) / length(f.trava);
    if n <> 1 or position(cab in d) = 0 then raise exception '% diferente do esperado — nada foi alterado', f.de; end if;
    execute replace(replace(d, f.trava, ''), cab, 'FUNCTION "9 - suprimentos".' || f.para || '(');
    execute format('revoke all on function "9 - suprimentos".%I() from public, anon, authenticated', f.para);
  end loop;
end
$mig$;

-- cada subtela recebe só as listas que mostra; a Visão Geral não mostra nomes e por isso não os recebe
create or replace function public.app_bi_almox(p_tela text, p_pecas text[]) returns jsonb
language plpgsql stable security definer set search_path to 'public' as $$
declare chaves text[]; d jsonb; pes jsonb;
begin
  if not coalesce("21 - admin".bi_pode(auth.uid(), p_tela), false) or p_tela not like 'almox.%' then raise exception 'sem permissão para esta tela'; end if;
  chaves := case p_tela when 'almox.ger' then array['pedidos','faltas'] when 'almox.cons' then array['entregas'] when 'almox.epi' then array['entregas','posse_epi']
                        when 'almox.eq' then array['posse_mat','posse_eq','equipamentos'] when 'almox.pend' then array['pedidos','faltas','entregas'] end;
  if chaves is null then
    if 'est' = any(p_pecas) then return jsonb_build_object('hoje', (now() at time zone 'America/Sao_Paulo')::date, 'est', "9 - suprimentos".estoque_bi_dados()); end if;
    return '{}'::jsonb;
  end if;
  if not split_part(p_tela, '.', 2) = any(p_pecas) then return '{}'::jsonb; end if;
  d := "9 - suprimentos".almox_bi_dados();
  pes := d -> 'pessoas';
  if p_tela = 'almox.ger' then pes := coalesce((select jsonb_agg(x - 'nome' - 'cargo') from jsonb_array_elements(pes) x), '[]'::jsonb); end if;
  return jsonb_build_object('hoje', d -> 'hoje',
    'app', (select jsonb_object_agg(k, d -> k) from unnest(chaves) k) || jsonb_build_object('pessoas', pes));
end $$;
revoke all on function public.app_bi_almox(text, text[]) from public, anon;
grant execute on function public.app_bi_almox(text, text[]) to authenticated;

commit;
