-- Ramais apartados das intervenções — fase 1 (2026-12-01, pedido do usuário)
--   * cada ramal vira uma linha (ramal) presa à intervenção; as etapas são feito/não feito, cada uma com foto (ramal_etapa; lançamento = fase 2);
--   * o bloco "Ramais" sai da árvore (intervencao_estado.arv) → sai do % da intervenção em todo lugar (proj_arv_pct, Consolidador, RDO, painéis);
--     o banco descarta o bloco em qualquer gravação (app antigo no aparelho regrava a árvore com ele);
--   * a intervenção pode encerrar com ramais pendentes (o % não entra em proj_calc);
--   * Consolidador: o hash da obra usa o %, então o que estava validado E em dia é realinhado (mesmo autor/data). O que já estava "mudou" continua.
-- Aplicar ANTES do merge do app. Na carga não havia lançamento, registro nem ensaio em ramal (conferido abaixo: aborta se houver).
-- Backups: "13 - projetos_obra"._bkp_proj_estado_ramais_20261201, "12 - retaguarda"._bkp_fisc_dia_ramais_20261201, _bkp_fisc_linha_val_ramais_20261201.

create table if not exists "13 - projetos_obra"._bkp_proj_estado_ramais_20261201 as select * from "13 - projetos_obra".intervencao_estado;
create table if not exists "12 - retaguarda"._bkp_fisc_dia_ramais_20261201 as select * from "12 - retaguarda".fisc_dia;
create table if not exists "12 - retaguarda"._bkp_fisc_linha_val_ramais_20261201 as select * from "12 - retaguarda".fisc_linha_val where chave like 'proj:%';
alter table "13 - projetos_obra"._bkp_proj_estado_ramais_20261201 enable row level security;
alter table "12 - retaguarda"._bkp_fisc_dia_ramais_20261201 enable row level security;
alter table "12 - retaguarda"._bkp_fisc_linha_val_ramais_20261201 enable row level security;

create table if not exists "13 - projetos_obra".ramal (
  id bigint generated always as identity primary key,
  kind text not null default 'linha' check (kind = 'linha'),
  gid bigint not null,
  num int not null check (num > 0),
  os_sigos text, hidrometro text, num_imovel text, matricula bigint,
  a1 text, a2 text, a3 text, p1 text,
  os_recomp text, os_recomp_em timestamptz, obs text,
  criado_em timestamptz not null default now(), criado_por uuid,
  atualizado_em timestamptz, atualizado_por uuid,
  unique (kind, gid, num));
create table if not exists "13 - projetos_obra".ramal_etapa (
  ramal_id bigint not null references "13 - projetos_obra".ramal(id) on delete restrict,
  etapa text not null check (etapa in ('escavacao','assentamento','ligacao','reaterro','recomposicao')),
  feito_em timestamptz not null default now(),
  fotos text[] not null check (cardinality(fotos) > 0),      -- toda etapa de todo ramal tem foto
  obs text, retroativo boolean not null default false,
  registrado_em timestamptz not null default now(), autor uuid, autor_nome text,
  primary key (ramal_id, etapa));
alter table "13 - projetos_obra".ramal enable row level security;
alter table "13 - projetos_obra".ramal_etapa enable row level security;
revoke all on "13 - projetos_obra".ramal, "13 - projetos_obra".ramal_etapa from public, anon, authenticated;

-- árvore sem o bloco Ramais (null/não-array passa direto)
create or replace function "13 - projetos_obra".proj_arv_sem_ramais(p_arv jsonb) returns jsonb
 language sql immutable set search_path to 'public' as $f$
  select case when jsonb_typeof(p_arv) = 'array' then
    coalesce((select jsonb_agg(x order by o) from jsonb_array_elements(p_arv) with ordinality q(x, o)
               where coalesce(x->>'c', '') <> 'av_ramais' and lower(btrim(coalesce(x->>'n', ''))) <> 'ramais'), '[]'::jsonb)
    else p_arv end;
$f$;

-- resumo por intervenção (fora do % da rede)
create or replace function public.app_proj_ramais_resumo() returns jsonb
 language plpgsql stable security definer set search_path to 'public' as $f$
begin
  if auth.uid() is null then raise exception 'nao autenticado'; end if;
  return coalesce((select jsonb_agg(to_jsonb(t)) from (
    select z.kind, z.gid, count(*)::int total, count(*) filter (where z.n = 5)::int feitos,
           count(*) filter (where z.n between 1 and 4)::int andamento, round(avg(z.n) * 20)::int pct
      from (select r.kind, r.gid, (select count(*) from "13 - projetos_obra".ramal_etapa e where e.ramal_id = r.id) n
              from "13 - projetos_obra".ramal r) z
     group by 1, 2) t), '[]'::jsonb);
end $f$;

-- quantidade prevista (Engenharia, na configuração): cria os que faltam; diminui pelos últimos, só se vazios
create or replace function public.app_proj_ramais_qtd(p_kind text, p_gid bigint, p_qtd int) returns jsonb
 language plpgsql security definer set search_path to 'public' as $f$
declare v_id uuid := auth.uid(); v_n int; v_tipo text; v_lock boolean; r record;
begin
  if v_id is null then raise exception 'nao autenticado'; end if;
  if not "13 - projetos_obra".proj_eng_pode(v_id) then raise exception 'sem permissão (Projetos · Engenharia)'; end if;
  if p_qtd is null or p_qtd < 0 or p_qtd > 500 then raise exception 'quantidade de ramais inválida (0 a 500)'; end if;
  select tipo into v_tipo from "13 - projetos_obra".vw_iv where kind = p_kind and gid = p_gid;
  if v_tipo is null or v_tipo not in ('hdd', 'vca') then raise exception 'só intervenção de rede tem ramais'; end if;
  select locked into v_lock from "13 - projetos_obra".intervencao_estado where kind = p_kind and gid = p_gid;
  if coalesce(v_lock, false) then raise exception 'reabra a configuração para mudar a quantidade de ramais'; end if;
  perform pg_advisory_xact_lock(hashtext('ramal|' || p_kind || '|' || p_gid));
  select count(*) into v_n from "13 - projetos_obra".ramal where kind = p_kind and gid = p_gid;
  if v_n < p_qtd then
    insert into "13 - projetos_obra".ramal (kind, gid, num, criado_por)
    select p_kind, p_gid, coalesce((select max(num) from "13 - projetos_obra".ramal where kind = p_kind and gid = p_gid), 0) + g, v_id
      from generate_series(1, p_qtd - v_n) g;
  else
    for r in select * from "13 - projetos_obra".ramal where kind = p_kind and gid = p_gid order by num desc limit v_n - p_qtd loop
      if exists (select 1 from "13 - projetos_obra".ramal_etapa e where e.ramal_id = r.id)
         or coalesce(r.os_sigos, r.hidrometro, r.num_imovel, r.matricula::text, r.a1, r.a2, r.a3, r.p1, r.os_recomp, r.obs) is not null then
        raise exception 'o Ramal % já tem dados lançados e não pode ser removido', r.num; end if;
      delete from "13 - projetos_obra".ramal where id = r.id;
    end loop;
  end if;
  return jsonb_build_object('ok', true, 'total', p_qtd);
end $f$;
revoke all on function public.app_proj_ramais_resumo() from public, anon;
revoke all on function public.app_proj_ramais_qtd(text, bigint, int) from public, anon;
grant execute on function public.app_proj_ramais_resumo() to authenticated;
grant execute on function public.app_proj_ramais_qtd(text, bigint, int) to authenticated;

do $mig$
declare d text; a text; v_n int; v_m int;
begin
  -- 0) a carga pressupõe ramal sem dado nenhum
  if exists (select 1 from "13 - projetos_obra".intervencao_avanco where etapa = 'av_ramais' or caminho ~* '^ramais( ›|$)')
     or exists (select 1 from "13 - projetos_obra".proj_reaterro where bloco like 'av_ramais%' or rotulo ~* '^ramais')
     or exists (select 1 from "13 - projetos_obra".intervencao_estado e, jsonb_array_elements(case when jsonb_typeof(e.arv) = 'array' then e.arv else '[]'::jsonb end) x
                 where (x->>'c' = 'av_ramais' or lower(x->>'n') = 'ramais')
                   and (jsonb_path_exists(x, '$.** ? ((@.k == "%" && @.p > 0) || (@.k == "reg" && @.v != "—" && @.v != "" && @.v != null))')
                        or jsonb_path_exists(x, '$.**.sgos'))) then
    raise exception 'há ramal com lançamento, registro ou ensaio: a carga precisa tratar esses dados antes'; end if;

  -- 1) Consolidador ANTES
  create temp table _l on commit drop as
    select z.za, l.chave, l.dia, l.hash from (values ('ZA0200'), ('ZA1004')) z(za), lateral public.fisc_linhas('2026-09-01', current_date, z.za) l;
  create temp table _p0 on commit drop as
    select z.za, p.chave, p.dia, p.hash, p.pct, p.pct_ant from (values ('ZA0200'), ('ZA1004')) z(za), lateral public.fisc_projetos('2026-09-01', current_date, z.za) p;
  create temp table _dia_ok on commit drop as
    select f.dia, f.za from "12 - retaguarda".fisc_dia f
     where f.hash = md5(coalesce((select string_agg(x.chave || ':' || x.hash, '§' order by x.chave) from (
             select l.chave, l.hash from _l l where l.dia = f.dia and l.za = f.za
             union all select p.chave, p.hash from _p0 p where p.dia = f.dia and p.za = f.za) x), ''));

  -- 2) carga dos ramais ativos
  insert into "13 - projetos_obra".ramal (kind, gid, num)
  select e.kind, e.gid, row_number() over (partition by e.kind, e.gid order by y.o)
    from "13 - projetos_obra".intervencao_estado e,
         jsonb_array_elements(case when jsonb_typeof(e.arv) = 'array' then e.arv else '[]'::jsonb end) x,
         jsonb_array_elements(x->'f') with ordinality y(v, o)
   where e.kind = 'linha' and (x->>'c' = 'av_ramais' or lower(x->>'n') = 'ramais')
     and coalesce(x->>'ativo', 'true') <> 'false' and coalesce(y.v->>'ativo', 'true') <> 'false'
  on conflict do nothing;

  -- 3) o bloco não entra mais na árvore
  create or replace function "13 - projetos_obra".proj_trg_estado_pct() returns trigger
   language plpgsql security definer set search_path to 'public' as $f$
  begin
    new.arv := "13 - projetos_obra".proj_arv_sem_ramais(new.arv);   -- ramais têm tabela própria (2026-12-01)
    new.exec_pct := "13 - projetos_obra".proj_arv_pct(new.arv);
    return new;
  end $f$;
  update "13 - projetos_obra".intervencao_estado set arv = "13 - projetos_obra".proj_arv_sem_ramais(arv)
   where arv is distinct from "13 - projetos_obra".proj_arv_sem_ramais(arv);

  -- 4) app antigo: lançamento em "Ramais › …" é recusado; rede com ramal lançado não é excluída
  d := pg_get_functiondef('public.app_proj_avanco_registrar(text,bigint,text,text,text,text,text,text,text,numeric,text,text,text[],text,timestamptz)'::regprocedure);
  if position('tela própria' in d) = 0 then
    a := $x$  c := "13 - projetos_obra".proj_calc(p_kind, p_gid);$x$;
    if (length(d) - length(replace(d, a, ''))) / length(a) <> 1 then raise exception 'registrar: trecho não achado'; end if;
    execute replace(d, a, $x$  if coalesce(p_caminho, '') ~* '^ramais( ›|$)' then raise exception 'Os ramais agora têm tela própria — atualize o aplicativo'; end if;
$x$ || a);
  end if;
  d := pg_get_functiondef('public.app_proj_intervencao_excluir(text,bigint)'::regprocedure);
  if position('ramal_etapa' in d) = 0 then
    a := $x$  select to_jsonb(e) into v_est from "13 - projetos_obra".intervencao_estado e where kind=p_kind and gid=p_gid;$x$;
    if (length(d) - length(replace(d, a, ''))) / length(a) <> 1 then raise exception 'excluir: trecho 1 não achado'; end if;
    d := replace(d, a, $x$  if exists (select 1 from "13 - projetos_obra".ramal_etapa e join "13 - projetos_obra".ramal r on r.id = e.ramal_id where r.kind=p_kind and r.gid=p_gid) then
    raise exception 'Intervenção com ramal executado não pode ser excluída';
  end if;

$x$ || a);
    a := $x$  delete from "13 - projetos_obra".intervencao_estado where kind=p_kind and gid=p_gid;$x$;
    if (length(d) - length(replace(d, a, ''))) / length(a) <> 1 then raise exception 'excluir: trecho 2 não achado'; end if;
    d := replace(d, a, $x$  delete from "13 - projetos_obra".ramal where kind=p_kind and gid=p_gid;
$x$ || a);
    a := $x$'etapas',v_etapas,'excluido_por'$x$;
    if (length(d) - length(replace(d, a, ''))) / length(a) <> 1 then raise exception 'excluir: trecho 3 não achado'; end if;
    d := replace(d, a, $x$'etapas',v_etapas,'ramais',v_ram,'excluido_por'$x$);
    d := replace(d, 'v_tab text; v_n int;', 'v_tab text; v_n int; v_ram jsonb;');
    a := $x$  if p_kind='ponto' then delete from$x$;
    if (length(d) - length(replace(d, a, ''))) / length(a) <> 1 then raise exception 'excluir: trecho 4 não achado'; end if;
    d := replace(d, a, $x$  select coalesce(jsonb_agg(to_jsonb(r)),'[]'::jsonb) into v_ram from "13 - projetos_obra".ramal r where r.kind=p_kind and r.gid=p_gid;

$x$ || a);
    execute d;
  end if;

  -- 5) Consolidador DEPOIS: só o que estava em dia é realinhado
  create temp table _p1 on commit drop as
    select z.za, p.chave, p.dia, p.hash, p.pct, p.pct_ant from (values ('ZA0200'), ('ZA1004')) z(za), lateral public.fisc_projetos('2026-09-01', current_date, z.za) p;
  if exists (select 1 from _p0 full join _p1 using (za, dia, chave) where _p0.hash is null or _p1.hash is null) then
    raise exception 'a lista de obras do Consolidador mudou com a carga'; end if;

  update "12 - retaguarda".fisc_linha_val v
     set hash = n.hash, antes = case when v.antes ? 'pct' then jsonb_set(v.antes, '{pct}', to_jsonb(n.pct)) else v.antes end
    from _p0 o join _p1 n using (za, dia, chave)
   where v.dia = o.dia and v.za = o.za and v.chave = o.chave and v.hash = o.hash and o.hash <> n.hash;
  get diagnostics v_n = row_count; raise notice 'linhas de obra realinhadas: %', v_n;

  update "12 - retaguarda".fisc_dia f
     set hash = md5(coalesce((select string_agg(x.chave || ':' || x.hash, '§' order by x.chave) from (
             select l.chave, l.hash from _l l where l.dia = f.dia and l.za = f.za
             union all select p.chave, p.hash from _p1 p where p.dia = f.dia and p.za = f.za) x), ''))
    from _dia_ok k where k.dia = f.dia and k.za = f.za;
  get diagnostics v_n = row_count; select count(*) into v_m from "12 - retaguarda".fisc_dia; raise notice 'dias validados em dia: % de %', v_n, v_m;

  -- snapshot (o que a fiscalização vê): só o % da obra, e só onde ele era o % corrente; o resto do snapshot não muda
  update "12 - retaguarda".fisc_dia f
     set snapshot = jsonb_set(f.snapshot, '{projetos}', s.j)
    from (select f2.dia, f2.za, jsonb_agg(case when n.chave is null then p.x else p.x || jsonb_build_object('pct', n.pct, 'pct_ant', n.pct_ant) end order by p.ord) j,
                 bool_or(n.chave is not null) mudou
            from "12 - retaguarda".fisc_dia f2 cross join lateral jsonb_array_elements(f2.snapshot->'projetos') with ordinality p(x, ord)
            left join _p0 o on o.dia = f2.dia and o.za = f2.za and o.chave = p.x->>'chave' and o.pct = (p.x->>'pct')::numeric
            left join _p1 n on n.dia = o.dia and n.za = o.za and n.chave = o.chave and (n.pct, n.pct_ant) is distinct from (o.pct, o.pct_ant)
           group by 1, 2) s
   where s.dia = f.dia and s.za = f.za and s.mudou;
  get diagnostics v_n = row_count; raise notice 'snapshots com o %% refeito: %', v_n;
end $mig$;
