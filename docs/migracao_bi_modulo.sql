-- Módulo BI (public/bi.html), etapa 2 (2026-12-28): quem vê cada subtela (⚙️ só do admin) + dados da Gestão Financeira por subtela.
--   "21 - admin".bi_tela        catálogo das subtelas (as dos outros BIs entram com o PR de cada um)
--   "21 - admin".bi_acesso      quem foi liberado em cada subtela; admin ativo vê tudo
--   "21 - admin".bi_acesso_log  quem mudou, quando, quem e qual subtela
-- A trava também é do banco: app_bi_fin só devolve o que a subtela liberada usa.
-- Seed: nas subtelas que não são só de admin, entra quem já abre a Gestão Financeira hoje (regra atual + acesso ao módulo BI).
-- Não muda a tela atual nem as funções dela: as três novas nascem da definição que está no banco, sem a checagem antiga.
-- PARA, sem alterar nada, se alguma dessas funções não estiver como o esperado. Pode rodar mais de uma vez (não refaz o seed).
-- Depende de: fin_bi_paginas, fin_bi_ver_escolha, fin_bi_ocultas, parametros_calculo. A foto mensal (bi_foto_mensal) é opcional.
begin;

create table if not exists "21 - admin".bi_tela (
  chave text primary key, bi text not null, nome text not null, ordem int not null, so_admin boolean not null default false
);
create table if not exists "21 - admin".bi_acesso (
  tela text not null references "21 - admin".bi_tela(chave) on delete cascade,
  perfil_id uuid not null references public.perfil(id) on delete cascade, primary key (tela, perfil_id)
);
create index if not exists bi_acesso_perfil_ix on "21 - admin".bi_acesso (perfil_id);
create table if not exists "21 - admin".bi_acesso_log (
  id bigserial primary key, quando timestamptz not null default now(), por uuid, perfil_id uuid not null, tela text not null, liberado boolean not null
);
alter table "21 - admin".bi_tela enable row level security;
alter table "21 - admin".bi_acesso enable row level security;
alter table "21 - admin".bi_acesso_log enable row level security;
revoke all on "21 - admin".bi_tela, "21 - admin".bi_acesso, "21 - admin".bi_acesso_log from public, anon, authenticated;

-- catálogo + seed: só a subtela que acabou de entrar no catálogo recebe o seed
with novas as (
  insert into "21 - admin".bi_tela (chave, bi, nome, ordem, so_admin) values
    ('fin.vg', 'fin', 'Visão Geral', 1, false), ('fin.orx', 'fin', 'Orçado × Realizado', 2, false), ('fin.fc', 'fin', 'Fluxo de Caixa', 3, false),
    ('fin.cp', 'fin', 'Contas a Pagar', 4, false), ('fin.prev', 'fin', 'Previsão de Pagamento', 5, false), ('fin.eco', 'fin', 'Econômico', 6, false),
    ('fin.verif', 'fin', 'Verificação de Apropriações', 7, true), ('fin.detorc', 'fin', 'Detalhe Orçado', 8, true), ('fin.detreal', 'fin', 'Detalhe Realizado', 9, true),
    ('fin.reemb', 'fin', 'Reembolsos', 10, true), ('fin.forac', 'fin', 'Fora das Contas', 11, true), ('fin.adt', 'fin', 'Adiantamentos', 12, true)
  on conflict (chave) do nothing returning chave, so_admin
)
insert into "21 - admin".bi_acesso (tela, perfil_id)
select n.chave, p.id from novas n cross join public.perfil p
 where not n.so_admin and coalesce(p.ativo, true) and p.funcao <> 'admin' and coalesce(p.dev_acesso, false) and "20 - financeiro".fin_bi_pode(p.id)
on conflict do nothing;

create or replace function "21 - admin".bi_admin(p_uid uuid) returns boolean
language sql stable security definer set search_path to 'public' as $$
  select exists (select 1 from public.perfil where id = p_uid and funcao = 'admin' and coalesce(ativo, true))
$$;
create or replace function "21 - admin".bi_pode(p_uid uuid, p_tela text) returns boolean
language sql stable security definer set search_path to 'public' as $$
  select "21 - admin".bi_admin(p_uid) or exists (
    select 1 from "21 - admin".bi_acesso a join public.perfil p on p.id = a.perfil_id
     where a.perfil_id = p_uid and a.tela = p_tela and coalesce(p.ativo, true)
       and coalesce(p.dev_acesso, false))  -- módulo "Em desenvolvimento": quando sair de lá, tirar só esta linha (e o gate do homeBiGate)
$$;

-- menu: só as subtelas liberadas para quem está logado
create or replace function public.app_bi_menu() returns jsonb
language plpgsql stable security definer set search_path to 'public' as $$
begin
  if auth.uid() is null then raise exception 'não autenticado'; end if;
  return jsonb_build_object('admin', "21 - admin".bi_admin(auth.uid()), 'telas', coalesce((
    select jsonb_agg(jsonb_build_object('k', t.chave, 'bi', t.bi, 'nome', t.nome, 'so_admin', t.so_admin) order by t.bi, t.ordem)
      from "21 - admin".bi_tela t where "21 - admin".bi_pode(auth.uid(), t.chave)), '[]'::jsonb));
end $$;

-- ⚙️ de uma subtela: pessoas (ativas, ou inativas que ainda têm acesso) e se podem ver
create or replace function public.app_bi_acesso_listar(p_tela text) returns jsonb
language plpgsql stable security definer set search_path to 'public' as $$
begin
  if not "21 - admin".bi_admin(auth.uid()) then raise exception 'sem permissão'; end if;
  if not exists (select 1 from "21 - admin".bi_tela where chave = p_tela) then raise exception 'subtela inválida'; end if;
  return coalesce((select jsonb_agg(jsonb_build_object('id', p.id, 'nome', coalesce(nullif(btrim(p.nome), ''), p.email), 'cargo', coalesce(c.nome, p.cargo),
           'admin', p.funcao = 'admin', 'ativo', coalesce(p.ativo, true), 'dev', p.funcao = 'admin' or coalesce(p.dev_acesso, false), 've', p.funcao = 'admin' or a.perfil_id is not null) order by lower(coalesce(nullif(btrim(p.nome), ''), p.email)))
      from public.perfil p left join "9 - suprimentos".sup_cargo c on c.id = p.cargo_id
      left join "21 - admin".bi_acesso a on a.perfil_id = p.id and a.tela = p_tela
     where coalesce(p.ativo, true) or a.perfil_id is not null), '[]'::jsonb);
end $$;

-- libera ou bloqueia uma lista de pessoas em uma ou mais subtelas; grava só o que mudou
create or replace function public.app_bi_acesso_set(p_telas text[], p_pessoas uuid[], p_ver boolean) returns int
language plpgsql security definer set search_path to 'public' as $$
declare n int;
begin
  if not "21 - admin".bi_admin(auth.uid()) then raise exception 'sem permissão'; end if;
  if p_ver is null then raise exception 'informe se libera ou bloqueia'; end if;
  if exists (select 1 from unnest(p_telas) t where t not in (select chave from "21 - admin".bi_tela)) then raise exception 'subtela inválida'; end if;
  if p_ver then
    with m as (insert into "21 - admin".bi_acesso (tela, perfil_id)
      select t, p.id from unnest(p_telas) t cross join public.perfil p where p.id = any(p_pessoas) and p.funcao <> 'admin' and coalesce(p.ativo, true)
      on conflict do nothing returning tela, perfil_id)
    insert into "21 - admin".bi_acesso_log (por, perfil_id, tela, liberado) select auth.uid(), perfil_id, tela, true from m;
  else
    with m as (delete from "21 - admin".bi_acesso where tela = any(p_telas) and perfil_id = any(p_pessoas) returning tela, perfil_id)
    insert into "21 - admin".bi_acesso_log (por, perfil_id, tela, liberado) select auth.uid(), perfil_id, tela, false from m;
  end if;
  get diagnostics n = row_count;
  return n;
end $$;

-- ===== Gestão Financeira: mesmas consultas da tela atual, com a checagem de acesso fora =====
do $mig$
declare d text; f record; n int;
begin
  for f in select * from (values
      ('app_fin_bi', 'fin_bi_dados', 'if not coalesce("20 - financeiro".fin_bi_pode(auth.uid()), false) then raise exception ''sem permissão''; end if;'),
      ('app_fin_bi_det', 'fin_bi_det_dados', 'if not coalesce("20 - financeiro".fin_bi_pode(auth.uid()), false) then raise exception ''sem permissão''; end if;'),
      ('app_fin_bi_aux', 'fin_bi_aux_dados', 'if not exists (select 1 from public.perfil where id = auth.uid() and ativo and funcao = ''admin'') then raise exception ''sem permissão''; end if;')) v(de, para, trava) loop
    d := pg_get_functiondef(('public.' || f.de || '()')::regprocedure);
    n := (length(d) - length(replace(d, f.trava, ''))) / length(f.trava);
    if n <> 1 or position('FUNCTION public.' || f.de || '()' in d) = 0 then raise exception '% diferente do esperado — nada foi alterado', f.de; end if;
    execute replace(replace(d, f.trava, ''), 'FUNCTION public.' || f.de || '()', 'FUNCTION "20 - financeiro".' || f.para || '()');
    execute 'revoke all on function "20 - financeiro".' || f.para || '() from public, anon, authenticated';
  end loop;
end
$mig$;

-- p_pecas = o que o aparelho ainda não tem; só sai o que a subtela usa
create or replace function public.app_bi_fin(p_tela text, p_pecas text[]) returns jsonb
language plpgsql stable security definer set search_path to 'public' as $$
declare perm text[]; pede text[]; d jsonb; r jsonb := '{}'::jsonb; k text;
begin
  if not coalesce("21 - admin".bi_pode(auth.uid(), p_tela), false) then raise exception 'sem permissão para esta tela'; end if;
  perm := case p_tela
    when 'fin.vg' then array['orc','ext','apg','det','foto'] when 'fin.orx' then array['orc','ext','apg','det'] when 'fin.fc' then array['ext','apg']
    when 'fin.cp' then array['ext','apg','foto'] when 'fin.prev' then array['apg','foto'] when 'fin.eco' then array['orc','eco']
    when 'fin.verif' then array['orc','ext','apg'] when 'fin.detorc' then array['det'] when 'fin.detreal' then array['ext','apg']
    when 'fin.reemb' then array['aux'] when 'fin.forac' then array['aux'] when 'fin.adt' then array['aux'] else '{}'::text[] end;
  pede := array(select x from unnest(p_pecas) x where x = any(perm));
  if pede && array['orc','ext','apg','eco'] or 'base' = any(p_pecas) then
    d := "20 - financeiro".fin_bi_dados();
    r := jsonb_build_object('base', jsonb_build_object('hoje', d -> 'hoje', 'plano', d -> 'plano', 'atualizado', d -> 'atualizado', 'cargas', d -> 'cargas'));
    foreach k in array array['orc','ext','apg','eco'] loop if k = any(pede) then r := r || jsonb_build_object(k, d -> k); end if; end loop;
  end if;
  if 'det' = any(pede) then r := r || jsonb_build_object('det', "20 - financeiro".fin_bi_det_dados()); end if;
  if 'aux' = any(pede) then r := r || jsonb_build_object('aux', "20 - financeiro".fin_bi_aux_dados()); end if;
  if 'foto' = any(pede) and to_regclass('"21 - admin".bi_foto') is not null then
    execute $q$select $1 || jsonb_build_object('foto', coalesce((select jsonb_agg(jsonb_build_array(mes, indicador, consorcio, dimensao, chave, valor)) from "21 - admin".bi_foto
      where bi = 'financeiro' and dimensao in ('', 'prazo')), '[]'::jsonb))$q$ into r using r;
  end if;
  return r;
end $$;

revoke all on function "21 - admin".bi_admin(uuid), "21 - admin".bi_pode(uuid, text) from public, anon, authenticated;
revoke all on function public.app_bi_menu(), public.app_bi_acesso_listar(text), public.app_bi_acesso_set(text[], uuid[], boolean), public.app_bi_fin(text, text[]) from public, anon;
grant execute on function public.app_bi_menu(), public.app_bi_acesso_listar(text), public.app_bi_acesso_set(text[], uuid[], boolean), public.app_bi_fin(text, text[]) to authenticated;

commit;
