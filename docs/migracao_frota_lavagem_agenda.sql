-- Frota › Lavagem: aviso de conclusão, lembretes até levar o carro e histórico para a equipe de frotas (2026-12-22).
-- O fluxo (solicitada → agendada → realizada) não muda. Acrescenta:
--   * trigger: ao virar 'realizada', avisa a equipe de frotas; o aviso de agendada pede a confirmação no app
--   * lavagem_lembretes_run (dias úteis, 08h BRT): cobra quem tem lavagem agendada (véspera, dia e todo dia depois, até confirmar)
--     e lembra a equipe de frotas dos pedidos ainda sem agendamento. Na sexta avisa também as de sábado, domingo e segunda.
--     Só cobra quem ainda está vinculado ao veículo: quem devolveu o carro não consegue abrir a tela para confirmar
--   * app_frota_lavagem_reagendar / app_frota_lavagem_cancelar: só a equipe de frotas; a pessoa é avisada
--   * app_frota_lavagem_historico: agendadas e concluídas, para a tela "Lavagens" da equipe de frotas
-- Pode rodar mais de uma vez.

-- 'cancelada' já é um status previsto na tela; se o CHECK da tabela não o aceitar, troca o CHECK
do $mig$
declare c record; v_tem boolean := false;
begin
  for c in select conname, pg_get_constraintdef(oid) as def from pg_constraint
            where conrelid = '"10 - Frotas".frota_lavagem'::regclass and contype = 'c' and pg_get_constraintdef(oid) like '%realizada%'
  loop
    if c.def like '%cancelada%' then continue; end if;
    execute format('alter table "10 - Frotas".frota_lavagem drop constraint %I', c.conname);
    v_tem := true;
  end loop;
  if v_tem then
    alter table "10 - Frotas".frota_lavagem add constraint frota_lavagem_status_check
      check (status in ('solicitada','agendada','realizada','cancelada'));
  end if;
end $mig$;

create or replace function "10 - Frotas".trg_frota_lavagem()
returns trigger language plpgsql security definer set search_path to 'public' as $function$
declare v_ator uuid := auth.uid(); v_placa text; v_nome text;
begin
  select placa into v_placa from "10 - Frotas".frota_veiculo where id=NEW.veiculo_id;
  select nome into v_nome from public.perfil where id=NEW.condutor_id;
  if TG_OP='INSERT' then
    perform "9 - suprimentos".sup_notificar("10 - Frotas".frota_responsaveis(),
      'frota','Lavagem solicitada — veículo '||coalesce(v_placa,''),
      coalesce(v_nome,'Colaborador')||' solicitou lavagem.', 'frota_lavagem_agendar', v_ator);
    return NEW;
  end if;
  if TG_OP='UPDATE' and NEW.status is distinct from OLD.status then
    if NEW.status='agendada' then
      perform "9 - suprimentos".sup_notificar(array[NEW.condutor_id], 'frota',
        'Lavagem agendada — veículo '||coalesce(v_placa,''),
        'Leve o carro em '||to_char(NEW.data_agendada,'DD/MM/YYYY')||coalesce(' às '||to_char(NEW.horario_agendado,'HH24:MI'),'')
          ||coalesce(' — '||NEW.local_agendado,'')||'. Depois confirme em Frota › Lavagem.',
        'frota_minhas_lavagens');
    elsif NEW.status='realizada' then
      perform "9 - suprimentos".sup_notificar("10 - Frotas".frota_responsaveis(), 'frota',
        'Lavagem concluída — veículo '||coalesce(v_placa,''),
        coalesce(v_nome,'Colaborador')||' levou o carro e confirmou a lavagem.', 'frota_lavagem_agendar', v_ator);
    elsif NEW.status='cancelada' then
      perform "9 - suprimentos".sup_notificar(array[NEW.condutor_id], 'frota',
        'Lavagem cancelada — veículo '||coalesce(v_placa,''),
        'A equipe de frotas cancelou a lavagem'||coalesce(' marcada para '||to_char(NEW.data_agendada,'DD/MM/YYYY'),'')||'.',
        'frota_minhas_lavagens');
    end if;
  elsif TG_OP='UPDATE' and NEW.status='agendada'
    and (NEW.data_agendada, NEW.horario_agendado, NEW.local_agendado) is distinct from (OLD.data_agendada, OLD.horario_agendado, OLD.local_agendado) then
    perform "9 - suprimentos".sup_notificar(array[NEW.condutor_id], 'frota',
      'Lavagem reagendada — veículo '||coalesce(v_placa,''),
      'Leve o carro em '||to_char(NEW.data_agendada,'DD/MM/YYYY')||coalesce(' às '||to_char(NEW.horario_agendado,'HH24:MI'),'')
        ||coalesce(' — '||NEW.local_agendado,'')||'. Depois confirme em Frota › Lavagem.',
      'frota_minhas_lavagens');
  end if;
  return NEW;
end; $function$;

create or replace function "10 - Frotas".lavagem_lembretes_run()
returns int language plpgsql security definer set search_path to 'public' as $$
declare r record; v_hoje date := (now() at time zone 'America/Sao_Paulo')::date; v_n int := 0; v_pend int;
  v_ate date := v_hoje + case when extract(isodow from v_hoje) = 5 then 3 else 1 end;   -- sexta cobre até segunda
begin
  for r in select l.condutor_id, l.data_agendada, l.horario_agendado, l.local_agendado, v.placa
             from "10 - Frotas".frota_lavagem l
             join "10 - Frotas".frota_veiculo v on v.id = l.veiculo_id
             join public.perfil p on p.id = l.condutor_id and coalesce(p.ativo,true)
            where l.status = 'agendada' and l.data_agendada <= v_ate
              and exists (select 1 from "10 - Frotas".frota_veiculo_vinculo vv
                           where vv.veiculo_id = l.veiculo_id and vv.condutor_id = l.condutor_id and vv.desvinculado_em is null)
  loop
    perform "9 - suprimentos".sup_notificar(array[r.condutor_id], 'frota',
      'Lembrete de lavagem — veículo '||coalesce(r.placa,''),
      case when r.data_agendada = v_hoje + 1 then 'Amanhã é dia de levar o carro para lavar'
           when r.data_agendada > v_hoje then 'Dia '||to_char(r.data_agendada,'DD/MM')||' é dia de levar o carro para lavar'
           when r.data_agendada = v_hoje then 'Hoje é dia de levar o carro para lavar'
           else 'Lavagem marcada para '||to_char(r.data_agendada,'DD/MM')||' ainda não confirmada: leve o carro' end
        ||coalesce(' às '||to_char(r.horario_agendado,'HH24:MI'),'')||coalesce(' — '||r.local_agendado,'')
        ||'. Depois confirme em Frota › Lavagem.',
      'frota_minhas_lavagens');
    v_n := v_n + 1;
  end loop;
  select count(*) into v_pend from "10 - Frotas".frota_lavagem where status = 'solicitada';
  if v_pend > 0 then
    perform "9 - suprimentos".sup_notificar("10 - Frotas".frota_responsaveis(), 'frota', 'Lavagens a agendar',
      v_pend||' pedido(s) de lavagem aguardando agendamento.', 'frota_lavagem_agendar');
  end if;
  return v_n;
end $$;
revoke all on function "10 - Frotas".lavagem_lembretes_run() from public, anon, authenticated;

create or replace function public.app_frota_lavagem_historico()
returns jsonb language plpgsql stable security definer set search_path to 'public' as $$
begin
  if not exists (select 1 from public.perfil where id = auth.uid() and (funcao in ('frotas','admin') or coalesce(frota_admin,false))) then
    raise exception 'sem permissão';
  end if;
  return coalesce((select jsonb_agg(to_jsonb(x) order by (x.status = 'agendada') desc, x.ord desc) from (
    select l.id, v.placa, p.nome as condutor, l.status, l.solicitado_em, l.data_agendada, l.horario_agendado, l.local_agendado,
           l.data, l.realizado_em, l.valor, l.foto, a.nome as agendado_por,
           coalesce(l.realizado_em, l.solicitado_em, l.criado_em) as ord
      from "10 - Frotas".frota_lavagem l
      join "10 - Frotas".frota_veiculo v on v.id = l.veiculo_id
      left join public.perfil p on p.id = l.condutor_id
      left join public.perfil a on a.id = l.agendado_por
     where l.status <> 'solicitada'
     order by (l.status = 'agendada') desc, ord desc limit 300) x), '[]'::jsonb);
end $$;
revoke all on function public.app_frota_lavagem_historico() from public, anon;
grant execute on function public.app_frota_lavagem_historico() to authenticated;

create or replace function public.app_frota_lavagem_reagendar(p_id bigint, p_data date, p_horario time, p_local text)
returns jsonb language plpgsql security definer set search_path to 'public' as $$
begin
  if not exists (select 1 from public.perfil where id = auth.uid() and (funcao in ('frotas','admin') or coalesce(frota_admin,false))) then
    raise exception 'sem permissão';
  end if;
  if p_data is null or nullif(btrim(p_local),'') is null then raise exception 'Informe data e local'; end if;
  update "10 - Frotas".frota_lavagem
     set status = 'agendada', data_agendada = p_data, horario_agendado = p_horario, local_agendado = btrim(p_local), agendado_por = auth.uid()
   where id = p_id and status = 'agendada';
  if not found then raise exception 'Esta lavagem não está mais agendada'; end if;
  return jsonb_build_object('id', p_id);
end $$;
revoke all on function public.app_frota_lavagem_reagendar(bigint,date,time,text) from public, anon;
grant execute on function public.app_frota_lavagem_reagendar(bigint,date,time,text) to authenticated;

create or replace function public.app_frota_lavagem_cancelar(p_id bigint)
returns jsonb language plpgsql security definer set search_path to 'public' as $$
begin
  if not exists (select 1 from public.perfil where id = auth.uid() and (funcao in ('frotas','admin') or coalesce(frota_admin,false))) then
    raise exception 'sem permissão';
  end if;
  update "10 - Frotas".frota_lavagem set status = 'cancelada' where id = p_id and status in ('solicitada','agendada');
  if not found then raise exception 'Esta lavagem já foi concluída ou cancelada'; end if;
  return jsonb_build_object('id', p_id);
end $$;
revoke all on function public.app_frota_lavagem_cancelar(bigint) from public, anon;
grant execute on function public.app_frota_lavagem_cancelar(bigint) to authenticated;

-- 11h UTC = 08h em Brasília, de segunda a sexta (mesmo nome = atualiza o agendamento)
select cron.schedule('frota-lavagem-lembretes', '0 11 * * 1-5', 'select "10 - Frotas".lavagem_lembretes_run()');
