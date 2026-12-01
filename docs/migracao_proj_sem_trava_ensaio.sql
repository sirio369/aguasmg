-- Projetos: o ensaio de compactação do reaterro deixa de TRAVAR a recomposição de pavimento (2026-12-01, sw v511).
-- O pedido, a fila da Qualidade, o resultado e os avisos continuam iguais; só as 2 recusas do servidor saem:
--   app_proj_avanco_registrar (lançar a Recomposição) e app_proj_estado_set (gravar a árvore com a Recomposição maior).
-- Mesmas assinaturas e ACL (create or replace). Aplicar ANTES do merge: o front novo mostra o "＋ Lançar".
-- Edita a definição viva e aborta se não achar os trechos. Rodar uma vez só.
do $mig$
declare d text; a int; b int;
begin
  d := pg_get_functiondef('public.app_proj_avanco_registrar(text,bigint,text,text,text,text,text,text,text,numeric,text,text,text[],text,timestamptz)'::regprocedure);
  a := position('  v_segs := string_to_array' in d); b := position('  select coalesce(nome,email) into v_nome' in d);
  if a = 0 or b <= a or position('falta o ensaio' in substr(d, a, b - a)) = 0 then raise exception 'app_proj_avanco_registrar: trecho da trava não encontrado'; end if;
  execute left(d, a - 1) || substr(d, b);

  d := pg_get_functiondef('public.app_proj_estado_set(text,bigint,jsonb,boolean,text)'::regprocedure);
  a := position('  select b.rotulo into v_bloq' in d); b := position('  -- valas de perfuração (HDD)' in d);
  if a = 0 or b <= a or position('falta o ensaio' in substr(d, a, b - a)) = 0 then raise exception 'app_proj_estado_set: trecho da trava não encontrado'; end if;
  execute left(d, a - 1) || substr(d, b);
end $mig$;
