-- Projetos · HDD: Relatório de Furo e Relatório de Solda deixam de passar pela Qualidade (pedido do usuário, 2026-12-02)
-- Tira do etapa_modelo as aprovações `aprov_rel_furo` e `aprov_rel_solda` (fase 5). O pipeline é todo dirigido pelo modelo:
-- sem a aprovação, proj_calc conta o relatório como feito assim que a Obra anexa (status 'enviado'), proj_etapa_envio não
-- cria mais pedido na fila da Qualidade e a troca do PDF não reabre nada. Os pedidos 'aguardando' que estavam na fila (28 em
-- 02/12: 15 furo + 13 solda) são apagados; os 'aprovado' (5) e os eventos ficam como histórico (proj_calc ignora chave fora
-- do modelo). Simulado com rollback em 02/12: nenhuma intervenção HDD muda de status.
delete from "13 - projetos_obra".etapa_modelo
 where tipo = 'hdd' and chave in ('aprov_rel_furo', 'aprov_rel_solda');
delete from "13 - projetos_obra".intervencao_etapa
 where chave in ('aprov_rel_furo', 'aprov_rel_solda') and status in ('aguardando', 'correcao');
