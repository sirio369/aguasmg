-- Projetos › ramais — FASE 7 (2026-12-03): ramais vêm da rede antiga substituída.
-- Depende de migracao_proj_ramais_1 a _6.
--
-- Toda rede de intervenção é substituição: a rede nova entra e a antiga (cadastro COPASA, "2 - infra_agua".rede) sai.
-- Quem estava ligado na antiga precisa ter o ramal trocado para a nova.
--   1) iv_rede_antiga: trechos antigos que a rede nova substitui (sobreposição até 5 m).
--   2) Ramais afetados: ligações Reais e Inativas cujo trecho de rede (ligacoes.nu_trecho, = NU_TRECHO_ da COPASA)
--      está na relação E cujo ponto de tomada provável (ponto do trecho antigo mais perto do imóvel) fica a até 5 m da rede nova.
--   3) A Engenharia não digita mais a quantidade: só liga "Haverá troca de ramal?" (iv_troca_ramal).
--      Ligado → 1 ramal por matrícula afetada, numerados na ordem ao longo da rede nova. Desligado → sem ramais.
--   4) Obras não adiciona nem troca matrícula: a lista é a da relação. Se a relação mudar (traçado novo, cadastro novo),
--      entram as matrículas novas e saem as que não têm nada lançado; as que têm dado ficam.
-- Regras da relação (ajustáveis nas constantes de proj_rede_antiga_calc):
--   trecho antigo da mesma ZA a até 5 m; parte dentro da faixa ≥ 30 m, ou ≥ 10 m e ≥ 30% do trecho;
--   rede grossa (Ø ≥ 150) só entra se a rede nova também for Ø ≥ 150 (rede de DN 63/110 corre ao lado da adutora, não a substitui).

-- 1) relação rede nova × rede antiga -------------------------------------------------------------------------------
create table if not exists "13 - projetos_obra".iv_rede_antiga (
  kind text not null default 'linha' check (kind = 'linha'),
  gid bigint not null,
  consorcio text not null,
  nu_trecho bigint not null,
  sobre_m numeric,      -- quanto do trecho antigo fica na faixa de 5 m da rede nova
  comp_m numeric,       -- comprimento do trecho antigo
  diametro numeric,
  calc_em timestamptz not null default now(),
  primary key (kind, gid, consorcio, nu_trecho));
alter table "13 - projetos_obra".iv_rede_antiga enable row level security;
grant select on "13 - projetos_obra".iv_rede_antiga to gis_editor, gis_visualizacao, gis_editor_2s;

create or replace function "13 - projetos_obra".proj_rede_antiga_calc(p_gid bigint) returns int
 language plpgsql security definer set search_path to 'public', 'extensions' as $f$
declare tol constant numeric := 5; g geometry; v_cons text; v_dn numeric; n int;
begin
  delete from "13 - projetos_obra".iv_rede_antiga where kind = 'linha' and gid = p_gid;
  select l.geom, v.consorcio, l.dn into g, v_cons, v_dn
    from "7 - setorizacao".intervencoes_lineares l join "13 - projetos_obra".vw_iv v on v.kind = 'linha' and v.gid = l.gid where l.gid = p_gid;
  if g is null or v_cons is null then return 0; end if;
  insert into "13 - projetos_obra".iv_rede_antiga (kind, gid, consorcio, nu_trecho, sobre_m, comp_m, diametro)
  select 'linha', p_gid, r.consorcio, r.nu_trecho, round(s.sobre::numeric, 1), round(st_length(r.geom)::numeric, 1), r.diametro
    from "2 - infra_agua".rede r
    cross join lateral (select st_length(st_intersection(r.geom, st_buffer(g, tol))) sobre) s
   where r.consorcio = v_cons and st_dwithin(r.geom, g, tol)
     and (s.sobre >= 30 or (s.sobre >= 10 and s.sobre >= 0.3 * st_length(r.geom)))
     and (coalesce(r.diametro, 0) < 150 or coalesce(v_dn, 0) >= 150)
  on conflict do nothing;
  get diagnostics n = row_count;
  return n;
end $f$;
revoke all on function "13 - projetos_obra".proj_rede_antiga_calc(bigint) from public, anon, authenticated;

-- ligações afetadas de uma rede nova (pos = metros ao longo da rede nova, para numerar os ramais)
create or replace function "13 - projetos_obra".proj_ramais_afetados(p_gid bigint)
 returns table (matricula bigint, situacao text, nu_trecho bigint, d_nova numeric, pos numeric)
 language sql stable security definer set search_path to 'public', 'extensions' as $f$
  with iv as (select l.geom g, case when st_geometrytype(st_linemerge(l.geom)) = 'ST_LineString' then st_linemerge(l.geom) end lm
                from "7 - setorizacao".intervencoes_lineares l where l.gid = p_gid)
  select distinct on (c.matricula) c.matricula, c.situacao, c.nu_trecho,
         round(st_distance(st_closestpoint(r.geom, c.geom), iv.g)::numeric, 1),
         round((case when iv.lm is not null then st_linelocatepoint(iv.lm, c.geom) * st_length(iv.lm) else 0 end)::numeric, 1)
    from iv
    join "13 - projetos_obra".iv_rede_antiga a on a.kind = 'linha' and a.gid = p_gid
    join "2 - infra_agua".rede r on r.consorcio = a.consorcio and r.nu_trecho = a.nu_trecho
    join "3 - comercial".ligacoes c on c.consorcio = a.consorcio and c.nu_trecho = a.nu_trecho and c.situacao in ('R', 'I')
   where st_dwithin(st_closestpoint(r.geom, c.geom), iv.g, 5)
   order by c.matricula;
$f$;
revoke all on function "13 - projetos_obra".proj_ramais_afetados(bigint) from public, anon, authenticated;

-- 2) chave "Haverá troca de ramal?" -----------------------------------------------------------------------------------
create table if not exists "13 - projetos_obra".iv_troca_ramal (
  kind text not null check (kind = 'linha'),
  gid bigint not null,
  ativo boolean not null default false,
  em timestamptz not null default now(),
  por uuid,
  primary key (kind, gid));
alter table "13 - projetos_obra".iv_troca_ramal enable row level security;

-- ramal com algo lançado (não sai na sincronização). A matrícula não conta (vem da relação) e o nº do imóvel só conta
-- em ramal sem matrícula (o da lista vem preenchido do cadastro)
create or replace function "13 - projetos_obra".ramal_tem_dado(p_r "13 - projetos_obra".ramal) returns boolean
 language sql stable security definer set search_path to 'public' as $f$
  select exists (select 1 from "13 - projetos_obra".ramal_etapa e where e.ramal_id = p_r.id)
      or exists (select 1 from "13 - projetos_obra".proj_reaterro q where q.kind = p_r.kind and q.gid = p_r.gid and q.bloco = 'av_ramais › Ramal ' || p_r.num)
      or p_r.cad_em is not null
      or nullif(btrim(concat(p_r.os_sigos, p_r.os_recomp, p_r.hidrometro, case when p_r.matricula is null then p_r.num_imovel end,
                             p_r.a1, p_r.a2, p_r.a3, p_r.p1, p_r.obs, p_r.foto_fachada, p_r.foto_cavalete, p_r.foto_hd)), '') is not null;
$f$;
revoke all on function "13 - projetos_obra".ramal_tem_dado("13 - projetos_obra".ramal) from public, anon, authenticated;

-- deixa os ramais da rede iguais à relação. Devolve {total, entraram, sairam, ficaram_fora} (ficaram_fora = têm dado mas não estão mais na relação)
create or replace function "13 - projetos_obra".proj_ramais_sync(p_gid bigint) returns jsonb
 language plpgsql security definer set search_path to 'public' as $f$
declare v_on boolean; v_in int := 0; v_out int := 0; v_fora int := 0; v_m int; r "13 - projetos_obra".ramal;
begin
  perform pg_advisory_xact_lock(hashtext('ramal|linha|' || p_gid));
  select ativo into v_on from "13 - projetos_obra".iv_troca_ramal where kind = 'linha' and gid = p_gid;
  create temp table if not exists _afet (matricula bigint primary key, pos numeric) on commit drop;
  delete from _afet;
  if coalesce(v_on, false) then
    insert into _afet select a.matricula, a.pos from "13 - projetos_obra".proj_ramais_afetados(p_gid) a;
  end if;
  -- sai: sem matrícula ou fora da relação, sem nada lançado
  for r in select * from "13 - projetos_obra".ramal x where x.kind = 'linha' and x.gid = p_gid
             and (x.matricula is null or x.matricula not in (select matricula from _afet)) loop
    if "13 - projetos_obra".ramal_tem_dado(r) then v_fora := v_fora + 1;
    else
      if r.matricula is not null then perform "13 - projetos_obra".ramal_log(r, 'removido', jsonb_build_object('motivo', 'fora da rede antiga substituída')); end if;
      delete from "13 - projetos_obra".ramal where id = r.id; v_out := v_out + 1;
    end if;
  end loop;
  -- entra: matrícula afetada que ainda não tem ramal nesta rede, numerada depois do maior número em uso
  select coalesce(max(num), 0) into v_m from "13 - projetos_obra".ramal where kind = 'linha' and gid = p_gid;
  insert into "13 - projetos_obra".ramal (kind, gid, num, matricula, num_imovel, criado_por)
  select 'linha', p_gid, v_m + row_number() over (order by a.pos, c.num_imovel, a.matricula), a.matricula, nullif(c.num_imovel, 0)::text, auth.uid()
    from _afet a left join "3 - comercial".ligacoes c on c.matricula = a.matricula
   where a.matricula not in (select x.matricula from "13 - projetos_obra".ramal x where x.kind = 'linha' and x.gid = p_gid and x.matricula is not null);
  get diagnostics v_in = row_count;
  return jsonb_build_object('total', (select count(*) from "13 - projetos_obra".ramal where kind = 'linha' and gid = p_gid),
                            'entraram', v_in, 'sairam', v_out, 'ficaram_fora', v_fora);
end $f$;
revoke all on function "13 - projetos_obra".proj_ramais_sync(bigint) from public, anon, authenticated;

-- traçado novo (ou DN) → recalcula a relação e, se a troca estiver ligada, os ramais
create or replace function "13 - projetos_obra".iv_linha_trg_rede_antiga() returns trigger
 language plpgsql security definer set search_path to 'public' as $f$
begin
  perform "13 - projetos_obra".proj_rede_antiga_calc(new.gid);
  if exists (select 1 from "13 - projetos_obra".iv_troca_ramal where kind = 'linha' and gid = new.gid and ativo) then
    perform "13 - projetos_obra".proj_ramais_sync(new.gid); end if;
  return null;
end $f$;
drop trigger if exists z_rede_antiga on "7 - setorizacao".intervencoes_lineares;
create trigger z_rede_antiga after insert or update of geom, dn, cidade on "7 - setorizacao".intervencoes_lineares
  for each row execute function "13 - projetos_obra".iv_linha_trg_rede_antiga();

-- 3) RPCs do app ------------------------------------------------------------------------------------------------------
-- por rede: chave + quantos ramais a relação dá + quantos trechos antigos
create or replace function public.app_proj_troca_ramal_lista() returns jsonb
 language plpgsql stable security definer set search_path to 'public' as $f$
begin
  if auth.uid() is null then raise exception 'nao autenticado'; end if;
  return coalesce((select jsonb_agg(jsonb_build_object('kind', 'linha', 'gid', l.gid, 'ativo', coalesce(t.ativo, false),
                          'afetados', (select count(*) from "13 - projetos_obra".proj_ramais_afetados(l.gid)),
                          'trechos', (select count(*) from "13 - projetos_obra".iv_rede_antiga a where a.kind = 'linha' and a.gid = l.gid),
                          'em', t.em, 'por', (select coalesce(p.nome, p.email) from public.perfil p where p.id = t.por)))
                     from "7 - setorizacao".intervencoes_lineares l
                     left join "13 - projetos_obra".iv_troca_ramal t on t.kind = 'linha' and t.gid = l.gid), '[]'::jsonb);
end $f$;

-- liga/desliga a troca de ramal (Engenharia, configuração aberta). Desligar com ramal lançado é recusado.
create or replace function public.app_proj_troca_ramal_set(p_kind text, p_gid bigint, p_ativo boolean) returns jsonb
 language plpgsql security definer set search_path to 'public' as $f$
declare v_id uuid := auth.uid(); v_tipo text; v_lock boolean; v_n int; s jsonb;
begin
  if v_id is null then raise exception 'nao autenticado'; end if;
  if not "13 - projetos_obra".proj_eng_pode(v_id) then raise exception 'sem permissão (Projetos · Engenharia)'; end if;
  select tipo into v_tipo from "13 - projetos_obra".vw_iv where kind = p_kind and gid = p_gid;
  if v_tipo is null or v_tipo not in ('hdd', 'vca') then raise exception 'só intervenção de rede tem ramais'; end if;
  select locked into v_lock from "13 - projetos_obra".intervencao_estado where kind = p_kind and gid = p_gid;
  if coalesce(v_lock, false) then raise exception 'reabra a configuração para mudar a troca de ramal'; end if;
  if not coalesce(p_ativo, false) then
    select count(*) into v_n from "13 - projetos_obra".ramal r where r.kind = p_kind and r.gid = p_gid and "13 - projetos_obra".ramal_tem_dado(r);
    if v_n > 0 then raise exception '% ramal(is) desta rede já têm dado lançado; a troca de ramal não pode ser desligada', v_n; end if;
  end if;
  insert into "13 - projetos_obra".iv_troca_ramal (kind, gid, ativo, em, por) values (p_kind, p_gid, coalesce(p_ativo, false), now(), v_id)
  on conflict (kind, gid) do update set ativo = excluded.ativo, em = excluded.em, por = excluded.por;
  s := "13 - projetos_obra".proj_ramais_sync(p_gid);
  return s || jsonb_build_object('ok', true, 'ativo', coalesce(p_ativo, false));
end $f$;
revoke all on function public.app_proj_troca_ramal_set(text, bigint, boolean) from public, anon;
grant execute on function public.app_proj_troca_ramal_lista() to authenticated;
grant execute on function public.app_proj_troca_ramal_set(text, bigint, boolean) to authenticated;

-- Obras: atualiza a lista com o cadastro do dia (ligação nova na rede antiga, ligação que saiu)
create or replace function public.app_proj_ramais_sync(p_kind text, p_gid bigint) returns jsonb
 language plpgsql security definer set search_path to 'public' as $f$
begin
  if auth.uid() is null then raise exception 'nao autenticado'; end if;
  if not ("13 - projetos_obra".proj_obras_pode(auth.uid()) or "13 - projetos_obra".proj_eng_pode(auth.uid())) then raise exception 'sem permissão (Projetos)'; end if;
  if p_kind <> 'linha' then raise exception 'só intervenção de rede tem ramais'; end if;
  return "13 - projetos_obra".proj_ramais_sync(p_gid);
end $f$;
revoke all on function public.app_proj_ramais_sync(text, bigint) from public, anon;
grant execute on function public.app_proj_ramais_sync(text, bigint) to authenticated;

-- quantidade digitada e ramal avulso saem (o app novo não chama; o antigo recebe a mensagem)
create or replace function public.app_proj_ramais_qtd(p_kind text, p_gid bigint, p_qtd integer) returns jsonb
 language plpgsql security definer set search_path to 'public' as $f$
begin raise exception 'a quantidade de ramais agora vem da rede antiga substituída: atualize o app e use "Haverá troca de ramal?"'; end $f$;
create or replace function public.app_proj_ramal_add(p_kind text, p_gid bigint, p_qtd integer default 1) returns jsonb
 language plpgsql security definer set search_path to 'public' as $f$
begin raise exception 'os ramais agora vêm da rede antiga substituída: atualize o app'; end $f$;
create or replace function public.app_proj_ramal_matricula(p_id bigint, p_matricula bigint, p_confirma boolean default false) returns jsonb
 language plpgsql security definer set search_path to 'public' as $f$
begin raise exception 'a matrícula do ramal vem da rede antiga substituída e não pode ser trocada: atualize o app'; end $f$;

-- mapa da tela de ramais: rede nova, trechos antigos substituídos, demais redes existentes do cadastro técnico até 80 m
-- (para julgar a relação, ex.: rede da outra calçada) e só as ligações afetadas
create or replace function public.app_proj_ramal_ligacoes(p_kind text, p_gid bigint) returns jsonb
 language plpgsql stable security definer set search_path to 'public', 'extensions' as $f$
declare g geometry;
begin
  if auth.uid() is null then raise exception 'nao autenticado'; end if;
  if p_kind <> 'linha' then raise exception 'só intervenção de rede tem ramais'; end if;
  select geom into g from "7 - setorizacao".intervencoes_lineares where gid = p_gid;
  if g is null then raise exception 'a rede não tem traçado no mapa'; end if;
  return jsonb_build_object(
    'linha', st_asgeojson(st_transform(g, 4326), 6)::jsonb,
    'antiga', (select jsonb_build_object('type', 'FeatureCollection', 'features', coalesce(jsonb_agg(jsonb_build_object('type', 'Feature',
                  'geometry', st_asgeojson(st_transform(r.geom, 4326), 6)::jsonb,
                  'properties', jsonb_build_object('t', r.nu_trecho, 'd', r.diametro, 'mat', r.material))), '[]'::jsonb))
                 from "13 - projetos_obra".iv_rede_antiga a join "2 - infra_agua".rede r on r.consorcio = a.consorcio and r.nu_trecho = a.nu_trecho
                where a.kind = 'linha' and a.gid = p_gid),
    'existente', (select jsonb_build_object('type', 'FeatureCollection', 'features', coalesce(jsonb_agg(jsonb_build_object('type', 'Feature',
                  'geometry', st_asgeojson(st_transform(r.geom, 4326), 6)::jsonb,
                  'properties', jsonb_build_object('t', r.nu_trecho, 'd', r.diametro, 'mat', r.material,
                                                   'dist', round(st_distance(r.geom, g)::numeric, 1)))), '[]'::jsonb))
                 from "2 - infra_agua".rede r
                where st_dwithin(r.geom, g, 80)
                  and not exists (select 1 from "13 - projetos_obra".iv_rede_antiga a
                                   where a.kind = 'linha' and a.gid = p_gid and a.consorcio = r.consorcio and a.nu_trecho = r.nu_trecho)),
    'lig', coalesce((
      select jsonb_agg(jsonb_build_object('m', c.matricula, 'end', c.endereco, 'num', c.numero, 'comp', nullif(btrim(c.complemento), ''), 'sit', c.situacao,
               'hd', (select nullif(btrim(h.num_hidr), '') from "11 - perdas_nrw".hd_cadastro h where h.matricula = c.matricula limit 1),
               'd', round(st_distance(c.geom, g)::numeric, 1), 'pos', a.pos,
               'lat', st_y(st_transform(c.geom, 4326)), 'lon', st_x(st_transform(c.geom, 4326))) order by a.pos, c.numero, c.matricula)
        from "13 - projetos_obra".proj_ramais_afetados(p_gid) a
        join "0 - vitrine_gis".vw_gis_cadastro_comercial c on c.matricula = a.matricula), '[]'::jsonb));
end $f$;

-- 4) carga inicial ----------------------------------------------------------------------------------------------------
-- relação de todas as redes
select "13 - projetos_obra".proj_rede_antiga_calc(gid) from "7 - setorizacao".intervencoes_lineares;
-- chave ligada onde a Engenharia já tinha previsto ramal (71 redes); nas outras fica desligada até a Engenharia decidir
insert into "13 - projetos_obra".iv_troca_ramal (kind, gid, ativo, em)
select distinct 'linha', r.gid, true, now() from "13 - projetos_obra".ramal r where r.kind = 'linha'
on conflict (kind, gid) do nothing;
-- os ramais previstos eram só quantidade (nenhum com matrícula, etapa, ensaio, OS ou cadastro em 03/12/2026):
-- saem os sem dado e entram as matrículas afetadas, numeradas a partir de 1. Os 2 que têm só "nº do imóvel"
-- (gid 2 nº 483, gid 17 nº 142) seguem e entram no fim como "fora da relação" se não casarem — conferir na tela.
delete from "13 - projetos_obra".ramal r
 where r.kind = 'linha' and r.matricula is null and not "13 - projetos_obra".ramal_tem_dado(r);
select gid, "13 - projetos_obra".proj_ramais_sync(gid) from "13 - projetos_obra".iv_troca_ramal where ativo order by gid;

-- 5) campo × painel (2026-12-03) -------------------------------------------------------------------------------------
-- O cadastro do imóvel (fotos, nº do HD) passa a ser feito no Ramal de intervenções (campo), que lista TODOS os ramais
-- ativos das redes com troca ligada (cadastro pendente incluído). Projetos › Ramais vira painel: acompanha, liga/desliga
-- a troca (Engenharia) e desativa/reativa um ramal com motivo obrigatório (Engenharia e Obras).

-- 5a) nome do cliente — tabela RESTRITA (LGPD): só o 1º e o 2º nome, gravados pelo script de carga
--     (scripts/atualizacao_cadastro/15_carga_nomes.py, a partir do NO_CLIENTE do cliente.dbf da COPASA; o nome completo
--     não sai da máquina). Sem acesso direto de ninguém (RLS sem política, sem grant); o app só vê o nome do imóvel de
--     um ramal de rede com troca ligada, e só para Obras/Engenharia (ramal_json).
create table if not exists "13 - projetos_obra".cliente_nome (
  matricula bigint primary key,
  nome text not null check (length(nome) between 1 and 60),
  fonte date not null,                     -- data do arquivo da COPASA de onde veio
  carregado_em timestamptz not null default now()
);
alter table "13 - projetos_obra".cliente_nome enable row level security;
revoke all on "13 - projetos_obra".cliente_nome from public, anon, authenticated;
do $$ declare g text; begin
  for g in select rolname from pg_roles where rolname like 'gis\_%' loop
    execute format('revoke all on "13 - projetos_obra".cliente_nome from %I', g); end loop; end $$;

-- carga (só service_role): p_rows = [{"m": matrícula, "n": "Primeiro Segundo"}]. Arquivo mais antigo não sobrescreve o mais novo.
create or replace function public.app_cliente_nome_carga(p_rows jsonb, p_fonte date) returns jsonb
 language plpgsql security definer set search_path to 'public' as $f$
declare v_ins int; v_upd int;
begin
  if p_fonte is null or p_fonte > current_date then raise exception 'data do arquivo inválida'; end if;
  drop table if exists _cn;
  create temp table _cn on commit drop as
  select distinct on ((x->>'m')::bigint) (x->>'m')::bigint matricula, left(nullif(btrim(x->>'n'), ''), 60) nome
    from jsonb_array_elements(p_rows) x where (x->>'m') ~ '^\d{1,12}$';
  delete from _cn where nome is null;
  update "13 - projetos_obra".cliente_nome c set nome = t.nome, fonte = p_fonte, carregado_em = now()
    from _cn t where t.matricula = c.matricula and c.fonte <= p_fonte and c.nome is distinct from t.nome;
  get diagnostics v_upd = row_count;
  insert into "13 - projetos_obra".cliente_nome (matricula, nome, fonte)
  select matricula, nome, p_fonte from _cn on conflict (matricula) do nothing;
  get diagnostics v_ins = row_count;
  return jsonb_build_object('inseridos', v_ins, 'atualizados', v_upd);
end $f$;
revoke all on function public.app_cliente_nome_carga(jsonb, date) from public, anon, authenticated;
grant execute on function public.app_cliente_nome_carga(jsonb, date) to service_role;

-- 5b) ramal ativo / desativado (com motivo). Desativado não aparece no campo nem conta no resumo; a sincronização não o
--     recria (a matrícula continua na lista, só desativada). Só sem etapa nem ensaio.
alter table "13 - projetos_obra".ramal add column if not exists ativo boolean not null default true,
  add column if not exists desat_motivo text, add column if not exists desat_em timestamptz, add column if not exists desat_por uuid;
alter table "13 - projetos_obra".ramal_evento drop constraint if exists ramal_evento_acao_check;
alter table "13 - projetos_obra".ramal_evento add constraint ramal_evento_acao_check
  check (acao = any (array['criado', 'removido', 'dados', 'etapa', 'desfeita', 'desativado', 'reativado']));

create or replace function public.app_proj_ramal_ativo(p_id bigint, p_ativo boolean, p_motivo text) returns jsonb
 language plpgsql security definer set search_path to 'public' as $f$
declare v_id uuid := auth.uid(); r "13 - projetos_obra".ramal; n "13 - projetos_obra".ramal; v_m text := btrim(coalesce(p_motivo, ''));
begin
  if v_id is null then raise exception 'nao autenticado'; end if;
  if not ("13 - projetos_obra".proj_obras_pode(v_id) or "13 - projetos_obra".proj_eng_pode(v_id)) then raise exception 'sem permissão (Projetos · Engenharia ou Obras)'; end if;
  if p_ativo is null then raise exception 'informe se ativa ou desativa'; end if;
  if length(v_m) < 5 then raise exception 'informe o motivo'; end if;
  if length(v_m) > 300 then raise exception 'motivo longo demais'; end if;
  select * into r from "13 - projetos_obra".ramal where id = p_id for update;
  if not found then raise exception 'ramal não encontrado — atualize a tela'; end if;
  if r.ativo = p_ativo then return "13 - projetos_obra".ramal_json(r); end if;
  if not p_ativo then
    if exists (select 1 from "13 - projetos_obra".ramal_etapa where ramal_id = p_id) then raise exception 'o Ramal % já tem etapa executada e não pode ser desativado', r.num; end if;
    if exists (select 1 from "13 - projetos_obra".proj_reaterro q where q.kind = r.kind and q.gid = r.gid and q.bloco = 'av_ramais › Ramal ' || r.num) then
      raise exception 'o Ramal % já tem ensaio e não pode ser desativado', r.num; end if;
  end if;
  update "13 - projetos_obra".ramal set ativo = p_ativo,
         desat_motivo = case when p_ativo then null else v_m end, desat_em = case when p_ativo then null else now() end,
         desat_por = case when p_ativo then null else v_id end, atualizado_em = now(), atualizado_por = v_id
   where id = p_id returning * into n;
  perform "13 - projetos_obra".ramal_log(n, case when p_ativo then 'reativado' else 'desativado' end, jsonb_build_object('motivo', v_m));
  return "13 - projetos_obra".ramal_json(n);
end $f$;
revoke all on function public.app_proj_ramal_ativo(bigint, boolean, text) from public, anon;
grant execute on function public.app_proj_ramal_ativo(bigint, boolean, text) to authenticated;

-- desativado não recebe lançamento (cadastro, OS, etapas)
create or replace function "13 - projetos_obra".ramal_abre(p_id bigint, p_exec boolean) returns "13 - projetos_obra".ramal
 language plpgsql security definer set search_path to 'public' as $f$
declare v_id uuid := auth.uid(); r "13 - projetos_obra".ramal; c jsonb;
begin
  if v_id is null then raise exception 'nao autenticado'; end if;
  if not "13 - projetos_obra".proj_obras_pode(v_id) then raise exception 'sem permissão (Projetos · responsáveis de obras)'; end if;
  select * into r from "13 - projetos_obra".ramal where id = p_id for update;
  if not found then raise exception 'ramal não encontrado — atualize a tela'; end if;
  if not r.ativo then raise exception 'o Ramal % está desativado (%) — reative em Projetos › Ramais', r.num, r.desat_motivo; end if;
  if p_exec then
    c := "13 - projetos_obra".proj_calc(r.kind, r.gid);
    if c is null then raise exception 'intervenção não encontrada'; end if;
    if not coalesce((c->'aberta'->>'4')::boolean, false) then raise exception 'a execução desta intervenção ainda não foi liberada'; end if;
  end if;
  return r;
end $f$;

-- 5c) ficha do ramal: + ativo/desativado e nome do cliente (só Obras/Engenharia; tabela restrita)
create or replace function "13 - projetos_obra".ramal_json(p_r "13 - projetos_obra".ramal) returns jsonb
 language sql stable security definer set search_path to 'public' as $f$
  select jsonb_build_object('id', r.id, 'kind', r.kind, 'gid', r.gid, 'num', r.num, 'os_sigos', r.os_sigos, 'hidrometro', r.hidrometro,
      'num_imovel', r.num_imovel, 'matricula', r.matricula, 'a1', r.a1, 'a2', r.a2, 'a3', r.a3, 'p1', r.p1,
      'os_recomp', r.os_recomp, 'os_recomp_em', r.os_recomp_em, 'obs', r.obs,
      'foto_fachada', r.foto_fachada, 'foto_cavalete', r.foto_cavalete, 'foto_hd', r.foto_hd,
      'ativo', r.ativo,
      'desat', case when not r.ativo then jsonb_build_object('motivo', r.desat_motivo, 'em', r.desat_em,
                 'por', (select coalesce(p.nome, p.email) from public.perfil p where p.id = r.desat_por)) end,
      'cli', case when r.matricula is not null and ("13 - projetos_obra".proj_obras_pode(auth.uid()) or "13 - projetos_obra".proj_eng_pode(auth.uid()))
                  then (select jsonb_build_object('nome', n.nome, 'fonte', n.fonte) from "13 - projetos_obra".cliente_nome n where n.matricula = r.matricula) end,
      'cad_gps', case when r.cad_lat is not null then jsonb_build_array(r.cad_lat, r.cad_lon) end,
      'cad_em', r.cad_em, 'cad_nome', (select coalesce(p.nome, p.email) from public.perfil p where p.id = r.cad_por),
      'cad_falta', "13 - projetos_obra".ramal_cad_falta(p_r),
      'sg', jsonb_build_object('os', "13 - projetos_obra".ramal_sg(r.os_sigos), 'rec', "13 - projetos_obra".ramal_sg(r.os_recomp)),
      'lig', (select jsonb_build_object('m', c.matricula, 'end', c.endereco, 'sit', c.situacao, 'bairro', c.bairro, 'comp', nullif(btrim(c.complemento), ''),
                       'lat', st_y(st_transform(c.geom, 4326)), 'lon', st_x(st_transform(c.geom, 4326)),
                       'hd', (select nullif(btrim(h.num_hidr), '') from "11 - perdas_nrw".hd_cadastro h where h.matricula = c.matricula limit 1))
                from "0 - vitrine_gis".vw_gis_cadastro_comercial c where c.matricula = r.matricula limit 1),
      'gps', (select jsonb_build_array(e.lat, e.lon) from "13 - projetos_obra".ramal_etapa e
               where e.ramal_id = r.id and e.lat is not null and e.lon is not null order by e.gps_precisao nulls last, e.feito_em desc limit 1),
      'etapas', coalesce((select jsonb_object_agg(e.etapa, jsonb_build_object('em', e.feito_em, 'fotos', to_jsonb(e.fotos), 'obs', e.obs,
                   'ret', e.retroativo, 'reg', e.registrado_em, 'por', e.autor_nome, 'meu', e.autor = auth.uid()))
                   from "13 - projetos_obra".ramal_etapa e where e.ramal_id = r.id), '{}'::jsonb),
      'ensaio', (select jsonb_build_object('id', q.id, 'rotulo', q.rotulo, 'status', q.status, 'status_em', q.status_em, 'pedido_nome', q.pedido_nome,
                   'hist', "13 - projetos_obra".proj_reat_hist(q.id))
                   from "13 - projetos_obra".proj_reaterro q where q.kind = r.kind and q.gid = r.gid and q.bloco = 'av_ramais › Ramal ' || r.num))
  from (select p_r.*) r;
$f$;

-- 5d) campo: todos os ramais ATIVOS das redes com troca ligada (cadastro pendente incluído). Antes: só os de cadastro completo.
create or replace function public.app_proj_ramais_exec() returns jsonb
 language plpgsql stable security definer set search_path to 'public' as $f$
begin
  if auth.uid() is null then raise exception 'nao autenticado'; end if;
  return coalesce((select jsonb_agg("13 - projetos_obra".ramal_json(r) || jsonb_build_object('iv', v.id, 'cons', v.consorcio, 'tipo', v.tipo)
                                    order by v.id, r.num)
                     from "13 - projetos_obra".ramal r
                     join "13 - projetos_obra".iv_troca_ramal t on t.kind = r.kind and t.gid = r.gid and t.ativo
                     left join "13 - projetos_obra".vw_iv v on v.kind = r.kind and v.gid = r.gid
                    where r.ativo), '[]'::jsonb);
end $f$;

-- 5e) resumo por rede: só ramais ativos (+ quantos desativados)
create or replace function public.app_proj_ramais_resumo() returns jsonb
 language plpgsql stable security definer set search_path to 'public' as $f$
begin
  if auth.uid() is null then raise exception 'nao autenticado'; end if;
  return coalesce((select jsonb_agg(to_jsonb(t)) from (
    select z.kind, z.gid, count(*) filter (where z.ativo)::int total, count(*) filter (where z.ativo and z.n = 5)::int feitos,
           count(*) filter (where z.ativo and z.n between 1 and 4)::int andamento, coalesce(round(avg(z.n) filter (where z.ativo) * 20), 0)::int pct,
           count(*) filter (where z.ativo and z.os)::int com_os,
           count(*) filter (where z.ativo and z.cad)::int habil,
           count(*) filter (where z.ativo and z.fim)::int final,
           count(*) filter (where not z.ativo)::int desativados,
           jsonb_build_object('escavacao', coalesce(sum(z.e1) filter (where z.ativo), 0)::int, 'assentamento', coalesce(sum(z.e2) filter (where z.ativo), 0)::int,
                              'ligacao', coalesce(sum(z.e3) filter (where z.ativo), 0)::int, 'reaterro', coalesce(sum(z.e4) filter (where z.ativo), 0)::int,
                              'recomposicao', coalesce(sum(z.e5) filter (where z.ativo), 0)::int) etapas,
           count(*) filter (where z.ativo and z.e4 = 1 and z.e5 = 0 and z.st is null)::int ens_definir,
           count(*) filter (where z.ativo and z.st = 'aguardando')::int ens_aguardando,
           count(*) filter (where z.ativo and z.st = 'reprovado')::int ens_reprovado
      from (select r.kind, r.gid, r.ativo, coalesce(btrim(r.os_sigos), '') <> '' os, r.cad_em is not null cad,
                   coalesce(("13 - projetos_obra".ramal_sg(r.os_sigos)->>'sit') = 'executada'
                        and ("13 - projetos_obra".ramal_sg(r.os_recomp)->>'sit') = 'executada', false) fim,
                   q.status st, e.*
              from "13 - projetos_obra".ramal r
              left join "13 - projetos_obra".proj_reaterro q on q.kind = r.kind and q.gid = r.gid and q.bloco = 'av_ramais › Ramal ' || r.num
              cross join lateral (
                select count(*) n, count(*) filter (where x.etapa = 'escavacao') e1, count(*) filter (where x.etapa = 'assentamento') e2,
                       count(*) filter (where x.etapa = 'ligacao') e3, count(*) filter (where x.etapa = 'reaterro') e4,
                       count(*) filter (where x.etapa = 'recomposicao') e5
                  from "13 - projetos_obra".ramal_etapa x where x.ramal_id = r.id) e) z
     group by 1, 2) t), '[]'::jsonb);
end $f$;
