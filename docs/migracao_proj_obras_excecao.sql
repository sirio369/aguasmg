-- Projetos: exceção por pessoa para a permissão de Obras (2026-12-01).
-- A permissão de Obras é por cargo (proj_obras_cargos). Quem precisa lançar sem ter um desses cargos recebe a marca
-- perfil.proj_obras_acesso, sem mudar o cargo (que também define a cesta de EPI e o cadastro).
-- ATENÇÃO: é a permissão de Obras COMPLETA (VCA e HDD, os dois consórcios: avanço, puxamento, documentos, etapas e
-- decisões de reaterro). Os avisos de grupo continuam só por cargo (proj_obras_uuids não muda).
-- Só acrescenta a condição na função que já está no banco. Pode rodar mais de uma vez.
-- Se migracao_proj_pipeline.sql for rodada de novo, rode este arquivo em seguida.
alter table public.perfil add column if not exists proj_obras_acesso boolean not null default false;

do $mig$
declare d text; marca text := 'p.funcao = ''admin'' or c.nome = any(';
begin
  d := pg_get_functiondef('"13 - projetos_obra".proj_obras_pode(uuid)'::regprocedure);
  if position('proj_obras_acesso' in d) > 0 then raise notice 'a exceção por pessoa já existe'; return; end if;
  if position(marca in d) = 0 then raise exception 'proj_obras_pode diferente do esperado — nada foi alterado'; end if;
  execute replace(d, marca, 'p.funcao = ''admin'' or p.proj_obras_acesso or c.nome = any(');
end
$mig$;
