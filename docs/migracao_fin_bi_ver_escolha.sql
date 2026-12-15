-- Gestão Financeira: o admin passa a escolher quem VÊ o BI, além de quem sobe arquivos (2026-12-15).
-- Antes: "ver" saía só da regra (admin, quem sobe arquivos, aprovador 2 de alguém, responsável no plano) e o admin só marcava "subir".
-- Agora: perfil.fin_bi_acesso = liberação manual de "ver"; a regra continua valendo (quem entra por ela segue entrando).
--   fin_bi_pode            → acrescenta "or p.fin_bi_acesso"
--   app_fin_acesso_set     → grava também fin_bi_acesso = p_ver (junto de fin_carga_acesso)
-- Só acrescenta trechos nas funções que já estão no banco e PARA, sem alterar nada, se algum trecho esperado não estiver lá
-- exatamente uma vez. Pode rodar mais de uma vez. Pode ser aplicado antes do app novo (o app atual ignora a coluna).

alter table public.perfil add column if not exists fin_bi_acesso boolean not null default false;

do $mig$
declare d text; a text; cnt int;
begin
  -- 1) regra de quem vê
  d := pg_get_functiondef('"20 - financeiro".fin_bi_pode(uuid)'::regprocedure);
  if position('fin_bi_acesso' in d) = 0 then
    a := 'p.fin_carga_acesso or';
    cnt := (length(d) - length(replace(d, a, ''))) / length(a);
    if cnt <> 1 then raise exception 'fin_bi_pode diferente do esperado — nada foi alterado'; end if;
    execute replace(d, a, 'p.fin_carga_acesso or p.fin_bi_acesso or');
  else raise notice 'fin_bi_pode já considera fin_bi_acesso'; end if;

  -- 2) salvar acesso: grava "ver" manual
  d := pg_get_functiondef('public.app_fin_acesso_set(uuid,boolean,boolean)'::regprocedure);
  if position('fin_bi_acesso' in d) = 0 then
    a := 'set fin_carga_acesso = coalesce(p_carregar, false) where id = p_uuid;';
    cnt := (length(d) - length(replace(d, a, ''))) / length(a);
    if cnt <> 1 then raise exception 'app_fin_acesso_set diferente do esperado — nada foi alterado'; end if;
    execute replace(d, a, 'set fin_carga_acesso = coalesce(p_carregar, false), fin_bi_acesso = coalesce(p_ver, false) where id = p_uuid;');
  else raise notice 'app_fin_acesso_set já grava fin_bi_acesso'; end if;
end
$mig$;
