-- Administração › Colaboradores: as marcas do terceiro passam a ser editadas na tela (2026-12-07).
--   terceiro_cadastro    (migracao_terceiro_cadastro.sql)    → terceiro vê o Cadastro técnico sem a Fiscalização
--   terceiro_suprimentos (migracao_terceiro_suprimentos.sql) → terceiro vê o Almoxarifado mesmo sem material em posse
-- Antes: só por SQL. Agora app_adm_colaboradores devolve as duas e app_adm_colaborador_salvar aceita as duas
-- (o colab_log registra a mudança como os outros campos). Criar colaborador também passa por app_adm_colaborador_salvar
-- (Edge Function admin-usuarios), então vale para o cadastro novo.
-- Só acrescenta trechos nas funções que já estão no banco (não recria a partir de outra versão). Para se algum trecho
-- esperado não estiver lá exatamente uma vez. Pode rodar mais de uma vez. Pode ser aplicado antes do app novo:
-- o app atual não manda essas chaves e ignora as chaves novas da lista.
do $mig$
declare d text;
begin
  -- 1) lista: devolve as duas marcas
  d := pg_get_functiondef('public.app_adm_colaboradores()'::regprocedure);
  if position('''terceiro_cadastro''' in d) = 0 then
    if (length(d) - length(replace(d, '''fisc_acesso'', coalesce(p.fisc_acesso, false),', ''))) / length('''fisc_acesso'', coalesce(p.fisc_acesso, false),') <> 1 then
      raise exception 'app_adm_colaboradores diferente do esperado — nada foi alterado'; end if;
    execute replace(d, '''fisc_acesso'', coalesce(p.fisc_acesso, false),',
      '''fisc_acesso'', coalesce(p.fisc_acesso, false), ''terceiro_cadastro'', coalesce(p.terceiro_cadastro, false), ''terceiro_suprimentos'', coalesce(p.terceiro_suprimentos, false),');
  else raise notice 'app_adm_colaboradores já devolve as marcas do terceiro'; end if;

  -- 2) salvar: aceita, grava e registra as duas marcas
  d := pg_get_functiondef('public.app_adm_colaborador_salvar(uuid,jsonb)'::regprocedure);
  if position('''terceiro_cadastro''' in d) = 0 then
    if (length(d) - length(replace(d, '''frente_empresa'',''fisc_acesso''];', ''))) / length('''frente_empresa'',''fisc_acesso''];') <> 1
       or (length(d) - length(replace(d, 'if p ? ''fisc_acesso'' then v_new.fisc_acesso := coalesce((p->>''fisc_acesso'')::boolean, false); end if;', '')))
          / length('if p ? ''fisc_acesso'' then v_new.fisc_acesso := coalesce((p->>''fisc_acesso'')::boolean, false); end if;') <> 1
       or (length(d) - length(replace(d, 'frente_empresa = v_new.frente_empresa', ''))) / length('frente_empresa = v_new.frente_empresa') <> 1 then
      raise exception 'app_adm_colaborador_salvar diferente do esperado — nada foi alterado'; end if;
    d := replace(d, '''frente_empresa'',''fisc_acesso''];', '''frente_empresa'',''fisc_acesso'',''terceiro_cadastro'',''terceiro_suprimentos''];');
    d := replace(d, 'if p ? ''fisc_acesso'' then v_new.fisc_acesso := coalesce((p->>''fisc_acesso'')::boolean, false); end if;',
      'if p ? ''fisc_acesso'' then v_new.fisc_acesso := coalesce((p->>''fisc_acesso'')::boolean, false); end if;'
      || E'\n  if p ? ''terceiro_cadastro'' then v_new.terceiro_cadastro := coalesce((p->>''terceiro_cadastro'')::boolean, false); end if;'
      || E'\n  if p ? ''terceiro_suprimentos'' then v_new.terceiro_suprimentos := coalesce((p->>''terceiro_suprimentos'')::boolean, false); end if;');
    d := replace(d, 'frente_empresa = v_new.frente_empresa',
      'frente_empresa = v_new.frente_empresa,' || E'\n    terceiro_cadastro = v_new.terceiro_cadastro, terceiro_suprimentos = v_new.terceiro_suprimentos');
    execute d;
  else raise notice 'app_adm_colaborador_salvar já aceita as marcas do terceiro'; end if;
end
$mig$;
