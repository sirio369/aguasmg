-- Gestão Financeira · abas Reembolsos, Fora das Contas e Adiantamentos (ocultas no Custos 3.0: só administrador, 2026-12-11).
-- Entrega a Consulta de Parcelas e o Extrato como foram carregados; as regras do Power BI rodam no aparelho.
-- A Consulta de Parcelas precisa ser enviada de novo depois do app atualizado (passa a levar a "Data de cadastro").
create or replace function public.app_fin_bi_aux()
returns jsonb language plpgsql stable security definer set search_path to 'public' as $$
begin
  if not exists (select 1 from public.perfil where id = auth.uid() and ativo and funcao = 'admin') then raise exception 'sem permissão'; end if;
  return jsonb_build_object(
    -- título, parcela, credor, documento, nº documento, líquido, bruto, baixa, pagamento, cadastro, status, conta, cód. item, item, observação
    'parc', coalesce((select jsonb_agg(jsonb_build_array(l.d ->> 'Título', l.d ->> 'Parcela', l.d ->> 'Credor', l.d ->> 'Documento', l.d ->> 'N° documento',
              l.d ->> 'Valor líquido', l.d ->> 'Valor bruto', l.d ->> 'Valor da baixa', l.d ->> 'Data do pagamento', l.d ->> 'Data de cadastro',
              l.d ->> 'Status da parcela', l.d ->> 'Conta corrente', "20 - financeiro".codigo(l.d ->> 'Cód. Item orçamento'), l.d ->> 'Item orçamento',
              l.d ->> 'Observação do título') order by l.n) from "20 - financeiro".linhas('parcelas') l where l.d ->> 'Título' is not null), '[]'::jsonb),
    -- conta, data, documento, título, saídas
    'ext', coalesce((select jsonb_agg(jsonb_build_array(l.d ->> 'Conta', l.d ->> 'Data', l.d ->> 'Documento', l.d ->> 'Titulo', l.d ->> 'Saidas') order by l.n)
              from "20 - financeiro".linhas('extrato') l where l.d ->> 'Documento' is not null and l.d ->> 'Titulo' is not null), '[]'::jsonb));
end $$;

revoke all on function public.app_fin_bi_aux() from public, anon;
grant execute on function public.app_fin_bi_aux() to authenticated;
