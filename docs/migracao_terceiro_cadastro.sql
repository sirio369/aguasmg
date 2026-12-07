-- Terceiro com Cadastro técnico (2026-12-07): marca "terceiro_cadastro" no cadastro da pessoa.
-- Antes: terceiro só abria o Cadastro técnico com fisc_acesso, que libera a Fiscalização inteira.
-- Agora: perfil.terceiro_cadastro = true libera só o Cadastro técnico. O app_me passa a devolver a chave.
-- Liga para Luciano Miranda Pereira (2s). Pode rodar mais de uma vez. Aplicar antes de publicar o app
-- (sem a chave no app_me o app novo segue como antes, sem o Cadastro técnico para o terceiro).
alter table public.perfil add column if not exists terceiro_cadastro boolean not null default false;

do $mig$
declare d text; marca text := '''terceiro'', upper(';
begin
  d := pg_get_functiondef('public.app_me()'::regprocedure);
  if position('''terceiro_cadastro''' in d) > 0 then raise notice 'app_me já informa terceiro_cadastro'; return; end if;
  if (length(d) - length(replace(d, marca, ''))) / length(marca) <> 1 then
    raise exception 'app_me diferente do esperado — nada foi alterado'; end if;
  execute replace(d, marca, '''terceiro_cadastro'', coalesce(v_p.terceiro_cadastro, false), ' || marca);
end
$mig$;

update public.perfil set terceiro_cadastro = true
 where email like '%@2s.com.br' and nome = 'Luciano Miranda Pereira' and upper(btrim(coalesce(modalidade, ''))) = 'TERCEIRO';
