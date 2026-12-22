-- Projetos › ramais — FASE 8 (2026-12-22): a lista de ramais se atualiza sozinha na carga diária de ligações.
-- Depende de migracao_proj_ramais_7. Chamada por app_ligacoes_pos_sync (fim do 9_sync_ligacoes.py; só service_role).

-- 1) ramal DESATIVADO não sai na sincronização: a decisão (e o motivo) não pode se perder se a ligação sair e voltar do cadastro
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
  -- sai: sem matrícula ou fora da relação, sem nada lançado (o desativado fica enquanto a troca estiver ligada)
  for r in select * from "13 - projetos_obra".ramal x where x.kind = 'linha' and x.gid = p_gid
             and (x.matricula is null or x.matricula not in (select matricula from _afet)) loop
    if "13 - projetos_obra".ramal_tem_dado(r) or (coalesce(v_on, false) and not r.ativo) then v_fora := v_fora + 1;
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

-- 2) todas as redes com a troca ligada. TRAVA: se a carga fizesse sair mais de 10% dos ramais (e mais de 20), é sinal de arquivo
--    com problema (ex.: NU_TRECHO_ vazio): não mexe em nada e devolve o aviso. O botão "Atualizar com o cadastro" segue por rede.
create or replace function "13 - projetos_obra".proj_ramais_sync_todas() returns jsonb
 language plpgsql security definer set search_path to 'public' as $f$
declare g bigint; j jsonb; v_in int := 0; v_out int := 0; v_red int := 0; v_tot int;
begin
  perform "13 - projetos_obra".proj_rede_antiga_calc(gid) from "7 - setorizacao".intervencoes_lineares;
  select count(*) into v_tot from "13 - projetos_obra".ramal where kind = 'linha';
  for g in select t.gid from "13 - projetos_obra".iv_troca_ramal t join "7 - setorizacao".intervencoes_lineares l on l.gid = t.gid
            where t.kind = 'linha' and t.ativo order by t.gid loop
    j := "13 - projetos_obra".proj_ramais_sync(g);
    v_in := v_in + (j->>'entraram')::int; v_out := v_out + (j->>'sairam')::int;
    if (j->>'entraram')::int + (j->>'sairam')::int > 0 then v_red := v_red + 1; end if;
  end loop;
  if v_out > 20 and v_out > v_tot * 0.10 then
    raise exception 'sairiam % de % ramais: confira o NU_TRECHO_ e a situação no arquivo de clientes. Nada foi alterado nos ramais', v_out, v_tot; end if;
  return jsonb_build_object('entraram', v_in, 'sairam', v_out, 'redes_alteradas', v_red);
end $f$;
revoke all on function "13 - projetos_obra".proj_ramais_sync_todas() from public, anon, authenticated;

-- 3) fim da carga diária: situação dos HD (como já era) + ramais. Erro nos ramais não desfaz nem derruba o resto da carga
create or replace function public.app_ligacoes_pos_sync() returns jsonb
 language plpgsql security definer set search_path to 'public' set statement_timeout to '0' as $f$
declare n int; j jsonb;
begin
  n := public.app_nrw_hd_sync_situacao();
  begin
    j := "13 - projetos_obra".proj_ramais_sync_todas();
  exception when others then
    j := jsonb_build_object('erro', sqlerrm);
  end;
  return jsonb_build_object('hd_atualizadas', n, 'ramais', j);
end $f$;
revoke all on function public.app_ligacoes_pos_sync() from public, anon, authenticated;
grant execute on function public.app_ligacoes_pos_sync() to service_role;
