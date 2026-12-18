-- Consolidador · obra em configuração com avanço aparece no dia do avanço (2026-12-17)
--
-- fisc_projetos só listava obra em andamento/concluída (status run/done ou concluida_em). Obra que voltou para
-- "em configuração" (cadeado fechado, status cfg) sumia do Consolidador junto com os avanços já feitos em campo:
-- CON-08-AL-13-F06, CON-06-AL-14-F02 e CON-06-AL-14-F05 deixavam 13/10, 14/10, 16/10 e 20/10 (ZA1004) em
-- "mudou depois de validado" com a linha validada "não aparece mais".
--
-- Agora obra fora de andamento entra só nos dias em que tem avanço (não aparece como "sem avanço" nos outros dias).
-- Para sem alterar nada se fisc_projetos não tiver os trechos esperados. Pode rodar de novo.
-- APLICADO em produção em 17/12/2026 (20/10 ZA1004 voltou a validado; 26 → 25 dias "mudou").

do $$
declare d text; n text;
        a1 text := 'select e.kind, e.gid, e.concluida_em, v.id cod,';
        b1 text := 'select e.kind, e.gid, e.concluida_em, (e.status in (''run'', ''done'') or e.concluida_em is not null) ativa, v.id cod,';
        a2 text := 'where e.status in (''run'', ''done'') or e.concluida_em is not null';
        b2 text := 'where e.status in (''run'', ''done'') or e.concluida_em is not null
        or exists (select 1 from "13 - projetos_obra".intervencao_avanco a where a.kind = e.kind and a.gid = e.gid)   -- em configuração com avanço';
        a3 text := 'where iv.ini <= p_ate and iv.z = p_za';
        b3 text := 'where iv.ini <= p_ate and iv.z = p_za
       and (iv.ativa or exists (select 1 from "13 - projetos_obra".intervencao_avanco a   -- fora de andamento: só no dia do avanço
                                 where a.kind = iv.kind and a.gid = iv.gid and (a.ts at time zone ''America/Sao_Paulo'')::date = d::date))';
begin
  d := pg_get_functiondef('public.fisc_projetos(date,date,text)'::regprocedure);
  if position(b1 in d) > 0 then raise notice 'fisc_projetos já inclui obra em configuração com avanço'; return; end if;
  if (length(d) - length(replace(d, a1, ''))) / length(a1) <> 1
     or (length(d) - length(replace(d, a2, ''))) / length(a2) <> 1
     or (length(d) - length(replace(d, a3, ''))) / length(a3) <> 1 then
    raise exception 'fisc_projetos não tem os trechos esperados: nada foi alterado';
  end if;
  n := replace(replace(replace(d, a1, b1), a2, b2), a3, b3);
  execute n;
end $$;
