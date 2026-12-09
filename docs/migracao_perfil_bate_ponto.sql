-- Cadastro › "Bate ponto (Kairos)?" (2026-12-09).
-- Quem não bate ponto (ex.: administrativo, diretoria) fica fora do aviso "não está no Kairos" da Validação gestor.
--   public.perfil.bate_ponto boolean not null default true  (sim = comportamento de antes)
-- app_adm_colaboradores devolve a marca; app_adm_colaborador_salvar aceita, grava e registra (como os outros campos);
-- app_rh_sem_kairos ignora quem tem bate_ponto = false.
-- Só acrescenta trechos nas funções que já estão no banco e PARA se algum trecho esperado não estiver lá exatamente uma vez
-- (nada é alterado nesse caso). Funciona com ou sem a migracao_adm_colab_terceiro.sql aplicada. Pode rodar mais de uma vez.
-- Pode ser aplicado antes do app novo: o app atual não manda a chave e ignora a marca nova da lista.

alter table public.perfil add column if not exists bate_ponto boolean not null default true;

do $mig$
declare d text; a text; n int;
  -- conta quantas vezes o trecho aparece
  cnt int;
begin
  -- 1) lista: devolve a marca
  d := pg_get_functiondef('public.app_adm_colaboradores()'::regprocedure);
  if position('''bate_ponto''' in d) = 0 then
    a := '''fisc_acesso'', coalesce(p.fisc_acesso, false),';
    cnt := (length(d) - length(replace(d, a, ''))) / length(a);
    if cnt <> 1 then raise exception 'app_adm_colaboradores diferente do esperado — nada foi alterado'; end if;
    execute replace(d, a, a || ' ''bate_ponto'', coalesce(p.bate_ponto, true),');
  else raise notice 'app_adm_colaboradores já devolve bate_ponto'; end if;

  -- 2) salvar: aceita, grava e registra
  d := pg_get_functiondef('public.app_adm_colaborador_salvar(uuid,jsonb)'::regprocedure);
  if position('''bate_ponto''' in d) = 0 then
    -- lista de campos aceitos: termina em 'fisc_acesso'] (sem a migração do terceiro) ou 'terceiro_suprimentos'] (com ela)
    n := 0;
    foreach a in array array['''frente_empresa'',''fisc_acesso''];', '''terceiro_cadastro'',''terceiro_suprimentos''];'] loop
      cnt := (length(d) - length(replace(d, a, ''))) / length(a);
      if cnt = 1 then d := replace(d, a, replace(a, '];', ',''bate_ponto''];')); n := n + 1; end if;
    end loop;
    if n <> 1 then raise exception 'app_adm_colaborador_salvar: lista de campos diferente do esperado — nada foi alterado'; end if;

    a := 'if p ? ''fisc_acesso'' then v_new.fisc_acesso := coalesce((p->>''fisc_acesso'')::boolean, false); end if;';
    cnt := (length(d) - length(replace(d, a, ''))) / length(a);
    if cnt <> 1 then raise exception 'app_adm_colaborador_salvar: trecho de fisc_acesso diferente do esperado — nada foi alterado'; end if;
    d := replace(d, a, a || E'\n  if p ? ''bate_ponto'' then v_new.bate_ponto := coalesce((p->>''bate_ponto'')::boolean, true); end if;');

    a := 'frente_empresa = v_new.frente_empresa';
    cnt := (length(d) - length(replace(d, a, ''))) / length(a);
    if cnt <> 1 then raise exception 'app_adm_colaborador_salvar: UPDATE diferente do esperado — nada foi alterado'; end if;
    d := replace(d, a, a || ', bate_ponto = v_new.bate_ponto');
    execute d;
  else raise notice 'app_adm_colaborador_salvar já aceita bate_ponto'; end if;
end
$mig$;

-- 3) aviso "não está no Kairos": ignora quem não bate ponto
create or replace function public.app_rh_sem_kairos()
returns jsonb language plpgsql stable security definer set search_path to 'public', '18 - rh' as $$
declare v_uid uuid := auth.uid(); v_rh boolean;
begin
  if v_uid is null then raise exception 'não autenticado'; end if;
  v_rh := public.rh_pode_carregar(v_uid);
  if not v_rh and not exists(select 1 from public.perfil where id = v_uid and funcao in ('aprovador','admin')) then
    raise exception 'sem permissão'; end if;
  return coalesce((select jsonb_agg(jsonb_build_object('nome', p.nome, 'cpf', p.cpf, 'admissao', p.admissao,
            'consorcio', p.consorcio, 'area', p.area) order by p.nome)
    from public.perfil p
   where p.ativo and coalesce(p.bate_ponto, true) and p.modalidade = 'CLT' and p.admissao is not null and p.admissao <= current_date
     and (v_rh or p.aprovador_uuid = v_uid or p.aprovador2_uuid = v_uid)
     and not exists (select 1 from "18 - rh".funcionario f
                      where f.perfil_id = p.id
                         or (regexp_replace(coalesce(p.cpf,''), '\D', '', 'g') <> ''
                             and f.cpf = lpad(regexp_replace(p.cpf, '\D', '', 'g'), 11, '0')))), '[]'::jsonb);
end $$;
revoke all on function public.app_rh_sem_kairos() from public, anon;
grant execute on function public.app_rh_sem_kairos() to authenticated;

-- (opcional) marcar de uma vez quem não bate ponto, pelo CPF ou e-mail, depois de conferir os nomes:
-- update public.perfil set bate_ponto = false where email in ('...');
