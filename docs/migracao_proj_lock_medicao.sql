-- Projetos: intervenção que entrou numa medição não reabre o cadeado (2026-12-16, sw v639) — APLICADA 16/12 (migração proj_lock_medicao)
-- Motivo: a BET-02-SUB-01 (206 m na Medição 1) teve a configuração reaberta em 14/12 e sumiu do Resumo › Medição (que esconde as
-- intervenções em configuração), embora a metragem congelada continuasse no banco. Trigger cobre app_proj_liberar e app_proj_estado_set.
-- Para reabrir, primeiro tira-se o nº da medição (o que também descongela a metragem).
create or replace function "13 - projetos_obra".proj_trg_lock_medicao() returns trigger language plpgsql as $$
declare v_med int;
begin
  if coalesce(old.locked,false) and not coalesce(new.locked,false) then
    select medicao into v_med from "13 - projetos_obra".intervencao_medicao where kind = new.kind and gid = new.gid and medicao is not null;
    if found then raise exception 'Esta intervenção já entrou na Medição % — o cadeado não pode ser reaberto', v_med; end if;
  end if;
  return new;
end $$;
drop trigger if exists trg_lock_medicao on "13 - projetos_obra".intervencao_estado;
create trigger trg_lock_medicao before update of locked on "13 - projetos_obra".intervencao_estado
  for each row execute function "13 - projetos_obra".proj_trg_lock_medicao();
-- dado corrigido na mesma data: cadeado da BET-02-SUB-01 (linha gid 79) fechado de novo (evento 'liberado').
