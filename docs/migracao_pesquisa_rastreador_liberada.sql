-- Pesquisa pelo rastreador liberada para todos (2026-12-28, sw v665)
-- A tela "Pesquisa" (ex-"Pesquisa - Rastreador") virou a única pesquisa do app; o traçado manual saiu da tela.
-- app_pesquisa_rota_iniciar e app_pesquisa_rota_atual só aceitavam admin/dev_acesso: tira essa trava das duas.
-- Continuam exigindo login e, para iniciar, um aparelho com o AcquaHub Suporte vinculado à pessoa.
-- Aplicada em produção em 27/12/2026 (antes do merge): sem ela, quem não tem dev_acesso abre a Pesquisa e não consegue iniciar.
-- Edita a definição que está no banco (não recria a partir do repositório), então não desfaz ajuste feito direto lá.
-- Os grants são mantidos. Idempotente. Não mexe em dado nenhum: trechos já gravados pelo traçado ficam como estão.
do $mig$
declare
  v_nome text; v_oid oid; v_def text; v_novo text;
begin
  foreach v_nome in array array['app_pesquisa_rota_iniciar', 'app_pesquisa_rota_atual'] loop
    select p.oid into strict v_oid from pg_proc p
     where p.pronamespace = 'public'::regnamespace and p.proname = v_nome;   -- strict: falha se faltar ou houver overload
    v_def := pg_get_functiondef(v_oid);
    if v_def !~ 'dev_acesso' then
      raise notice '%: já estava liberada', v_nome;
      continue;
    end if;
    v_novo := regexp_replace(v_def,
      '(\n[ \t]*--[^\n]*dev_acesso[^\n]*)?\n[ \t]*if not exists \(select 1 from public\.perfil where id = v_uid and \(funcao = ''admin'' or coalesce\(dev_acesso, false\)\)\) then\s+raise exception ''sem permissão'';\s+end if;',
      '');
    if v_novo ~ 'dev_acesso' then
      raise exception '%: a trava no banco está diferente da esperada; nada foi alterado', v_nome;
    end if;
    execute v_novo;
    raise notice '%: liberada', v_nome;
  end loop;
end $mig$;

-- conferência: as duas linhas devem vir com trava = false, authenticated = true e anon = false
select p.proname, p.prosrc ~ 'dev_acesso' as trava,
       has_function_privilege('authenticated', p.oid, 'execute') as authenticated,
       has_function_privilege('anon', p.oid, 'execute') as anon
  from pg_proc p
 where p.pronamespace = 'public'::regnamespace and p.proname in ('app_pesquisa_rota_iniciar', 'app_pesquisa_rota_atual')
 order by 1;
