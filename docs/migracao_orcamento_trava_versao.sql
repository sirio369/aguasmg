-- Orçamento: trava de versão do organograma — 01/12/2026, sw v505. Aplicado como orc_32_trava_versao.
-- Aba desatualizada não grava por cima: cada gravação diz a versão que a tela leu; se o organograma mudou depois, é recusada.
-- A versão sobe uma vez por transação em qualquer mudança (tela, outra aba, SQL direto). Sem DROP. Idempotente.
-- As RPCs antigas continuam valendo (abas abertas antes do v505 ainda gravam sem trava até recarregar).
alter table "19 - orcamento".orc_quadro add column if not exists versao bigint not null default 1;

create or replace function "19 - orcamento".orc_trg_versao() returns trigger
language plpgsql security definer set search_path to '19 - orcamento', 'public' as $$
declare v_q uuid; k text;
begin
  if TG_TABLE_NAME = 'orc_equipe_membro' then
    select e.quadro_id into v_q from orc_equipe e where e.id = case when TG_OP = 'DELETE' then old.equipe_id else new.equipe_id end;
  elsif TG_OP = 'DELETE' then v_q := old.quadro_id;
  else v_q := new.quadro_id;
  end if;
  if v_q is null then return null; end if;
  k := txid_current()::text || ':' || v_q::text;
  if current_setting('orc.versao_tx', true) is distinct from k then
    perform set_config('orc.versao_tx', k, true);
    update orc_quadro set versao = versao + 1 where id = v_q;
  end if;
  return null;
end $$;

create or replace function "19 - orcamento".orc_trg_versao_quadro() returns trigger
language plpgsql security definer set search_path to '19 - orcamento', 'public' as $$
begin
  if new.versao = old.versao and (new.desenho, new.titulo) is distinct from (old.desenho, old.titulo) then new.versao := old.versao + 1; end if;
  return new;
end $$;

create or replace trigger trg_versao after insert or update or delete on "19 - orcamento".orc_pessoa for each row execute function "19 - orcamento".orc_trg_versao();
create or replace trigger trg_versao after insert or update or delete on "19 - orcamento".orc_equipe for each row execute function "19 - orcamento".orc_trg_versao();
create or replace trigger trg_versao after insert or update or delete on "19 - orcamento".orc_equipe_membro for each row execute function "19 - orcamento".orc_trg_versao();
create or replace trigger trg_versao after insert or update or delete on "19 - orcamento".orc_vinculo for each row execute function "19 - orcamento".orc_trg_versao();
create or replace trigger trg_versao before update on "19 - orcamento".orc_quadro for each row execute function "19 - orcamento".orc_trg_versao_quadro();

create or replace function public.app_orc_quadro_versao(p_id uuid) returns bigint
language plpgsql stable security definer set search_path to '19 - orcamento', 'public' as $$
declare v_uid uuid := "19 - orcamento".orc_exige();
begin
  if not "19 - orcamento".orc_quadro_pode(p_id, v_uid) then raise exception 'sem acesso a este organograma'; end if;
  return (select versao from orc_quadro where id = p_id);
end $$;

create or replace function public.app_orc_gravar(p_quadro uuid, p_versao bigint, p_fn text, p_args jsonb) returns jsonb
language plpgsql security definer set search_path to '19 - orcamento', 'public' as $$
declare v_uid uuid := "19 - orcamento".orc_exige(); v bigint; r jsonb; a uuid := nullif(p_args->>'p_id','')::uuid; pl jsonb := p_args->'p';
begin
  if not "19 - orcamento".orc_quadro_pode(p_quadro, v_uid) then raise exception 'sem acesso a este organograma'; end if;
  select versao into v from orc_quadro where id = p_quadro for update;
  if v is null then raise exception 'organograma não encontrado'; end if;
  if v is distinct from p_versao then raise exception 'ORC_DESATUALIZADO'; end if;
  case p_fn
    when 'app_orc_quadro_salvar'   then
      if (pl->>'id') is distinct from p_quadro::text then raise exception 'organograma diferente do aberto'; end if;
      r := to_jsonb(public.app_orc_quadro_salvar(pl));
    when 'app_orc_pessoa_salvar'   then r := public.app_orc_pessoa_salvar(pl);
    when 'app_orc_pessoas_pos'     then r := to_jsonb(public.app_orc_pessoas_pos(pl));
    when 'app_orc_pessoa_excluir'  then perform public.app_orc_pessoa_excluir(a);
    when 'app_orc_equipe_salvar'   then r := to_jsonb(public.app_orc_equipe_salvar(pl));
    when 'app_orc_equipe_excluir'  then perform public.app_orc_equipe_excluir(a);
    when 'app_orc_vinculo_salvar'  then r := public.app_orc_vinculo_salvar(pl);
    when 'app_orc_vinculo_excluir' then perform public.app_orc_vinculo_excluir(a);
    else raise exception 'gravação desconhecida: %', p_fn;
  end case;
  select versao into v from orc_quadro where id = p_quadro;
  return jsonb_build_object('r', r, 'v', v);
end $$;

revoke all on function public.app_orc_quadro_versao(uuid) from public, anon;
revoke all on function public.app_orc_gravar(uuid, bigint, text, jsonb) from public, anon;
revoke all on function "19 - orcamento".orc_trg_versao() from public;
revoke all on function "19 - orcamento".orc_trg_versao_quadro() from public;
grant execute on function public.app_orc_quadro_versao(uuid) to authenticated;
grant execute on function public.app_orc_gravar(uuid, bigint, text, jsonb) to authenticated;
