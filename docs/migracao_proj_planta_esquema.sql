-- Projetos · "Mapeamento de interferências" passa a se chamar "Planta de Esquema Hidráulico" (2026-12-10)
-- Só o nome exibido da etapa (etapa_modelo.nome, hoje só no tipo HDD). A chave 'mapeamento' fica igual: anexos, eventos,
-- aprovações e o PDF consolidado (que lê o nome do modelo) passam a mostrar o nome novo sem mexer em mais nada.
update "13 - projetos_obra".etapa_modelo
   set nome = 'Planta de Esquema Hidráulico'
 where chave = 'mapeamento' and nome = 'Mapeamento de interferências';
