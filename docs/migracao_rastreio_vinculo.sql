-- Piloto de rastreamento — aparelho vinculado a uma pessoa do AcquaHub + retenção de 48 h (2026-12-03, sw v540).
-- O aparelho (identificador do Traccar Client) passa a ser vinculado a um perfil: nome, cargo, área (perfil.area),
-- apropriação (perfil.codigo_area) e projeto/consórcio vêm da pessoa. Vincular e desvincular têm telas próprias
-- (piloto_vinc / piloto_desv). Uma pessoa tem no máximo 1 aparelho e o aparelho, no máximo 1 pessoa.
-- O histórico de vínculos fica em vinculo (quem vinculou/desvinculou e quando).
-- Retenção: as posições valem 48 h; o job diário rastreio_retencao_48h apaga as mais antigas e os aparelhos
-- nunca vinculados que pararam de enviar há 48 h (substitui o job de 90 dias).
-- Compatibilidade com o app em cache (v539): app_rastreio_mapa continua devolvendo nome/za/ativo
-- (nome = nome da pessoa, ativo = vinculado) e app_rastreio_aparelho_salvar continua existindo.

alter table "22 - rastreio".aparelho
  add column if not exists perfil_id uuid references public.perfil(id) on delete set null,
  add column if not exists vinculado_em timestamptz,
  add column if not exists vinculado_por uuid;
create unique index if not exists aparelho_perfil_unico on "22 - rastreio".aparelho (perfil_id) where perfil_id is not null;

create table if not exists "22 - rastreio".vinculo (
  id          bigserial primary key,
  aparelho    text not null,
  perfil_id   uuid not null,
  inicio      timestamptz not null default now(),
  inicio_por  uuid,
  fim         timestamptz,
  fim_por     uuid,
  motivo_fim  text
);
create index if not exists vinculo_aparelho on "22 - rastreio".vinculo (aparelho, inicio desc);
alter table "22 - rastreio".vinculo enable row level security;
grant select, insert, update on "22 - rastreio".vinculo to service_role;
grant usage, select on sequence "22 - rastreio".vinculo_id_seq to service_role;

-- Pessoas ativas para o seletor da vinculação (com o aparelho atual, se houver).
create or replace function public.app_rastreio_pessoas()
returns jsonb language plpgsql stable security definer set search_path = public as $$
begin
  if auth.uid() is null then raise exception 'nao autenticado'; end if;
  if not public.rastreio_pode() then raise exception 'sem permissão'; end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', p.id, 'nome', p.nome, 'cargo', p.cargo, 'area', p.area, 'apropriacao', p.codigo_area,
                                        'projeto', p.projeto, 'consorcio', p.consorcio, 'empresa', p.frente_empresa, 'aparelho', a.id)
                     order by p.nome)
      from public.perfil p left join "22 - rastreio".aparelho a on a.perfil_id = p.id
     where coalesce(p.ativo, true) and p.nome is not null), '[]'::jsonb);
end $$;
revoke all on function public.app_rastreio_pessoas() from public, anon;
grant execute on function public.app_rastreio_pessoas() to authenticated;

create or replace function public.app_rastreio_vincular(p_aparelho text, p_perfil uuid)
returns void language plpgsql security definer set search_path = public as $$
declare v_atual uuid; v_outro text;
begin
  if auth.uid() is null then raise exception 'nao autenticado'; end if;
  if not public.rastreio_pode() then raise exception 'sem permissão'; end if;
  select perfil_id into v_atual from "22 - rastreio".aparelho where id = p_aparelho for update;
  if not found then raise exception 'Aparelho não encontrado'; end if;
  if v_atual is not null then raise exception 'Este aparelho já está vinculado. Desvincule antes.'; end if;
  if not exists (select 1 from public.perfil where id = p_perfil and coalesce(ativo, true)) then raise exception 'Pessoa não encontrada ou inativa'; end if;
  select id into v_outro from "22 - rastreio".aparelho where perfil_id = p_perfil;
  if v_outro is not null then raise exception 'Esta pessoa já tem o aparelho % vinculado. Desvincule antes.', v_outro; end if;
  update "22 - rastreio".aparelho
     set perfil_id = p_perfil, vinculado_em = now(), vinculado_por = auth.uid(), ativo = true, alterado_por = auth.uid(), alterado_em = now()
   where id = p_aparelho;
  insert into "22 - rastreio".vinculo (aparelho, perfil_id, inicio_por) values (p_aparelho, p_perfil, auth.uid());
end $$;
revoke all on function public.app_rastreio_vincular(text, uuid) from public, anon;
grant execute on function public.app_rastreio_vincular(text, uuid) to authenticated;

-- Desvincular; com p_apagar = true também apaga o aparelho e as posições dele (celular que saiu do piloto).
create or replace function public.app_rastreio_desvincular(p_aparelho text, p_motivo text default null, p_apagar boolean default false)
returns void language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is null then raise exception 'nao autenticado'; end if;
  if not public.rastreio_pode() then raise exception 'sem permissão'; end if;
  update "22 - rastreio".vinculo set fim = now(), fim_por = auth.uid(), motivo_fim = nullif(btrim(p_motivo), '')
   where aparelho = p_aparelho and fim is null;
  if coalesce(p_apagar, false) then
    delete from "22 - rastreio".aparelho where id = p_aparelho;
  else
    update "22 - rastreio".aparelho
       set perfil_id = null, vinculado_em = null, vinculado_por = null, ativo = false, nome = null, alterado_por = auth.uid(), alterado_em = now()
     where id = p_aparelho;
  end if;
  if not found then raise exception 'Aparelho não encontrado'; end if;
end $$;
revoke all on function public.app_rastreio_desvincular(text, text, boolean) from public, anon;
grant execute on function public.app_rastreio_desvincular(text, text, boolean) to authenticated;

-- Mapa: + dados da pessoa vinculada. nome/za/ativo seguem para o app em cache (v539).
create or replace function public.app_rastreio_mapa(p_dia date default null)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare v_dia date := coalesce(p_dia, (now() at time zone 'America/Sao_Paulo')::date);
begin
  if auth.uid() is null then raise exception 'nao autenticado'; end if;
  if not public.rastreio_pode() then raise exception 'sem permissão'; end if;
  return jsonb_build_object(
    'agora', now(), 'dia', v_dia,
    'aparelhos', coalesce((
      select jsonb_agg(jsonb_build_object(
        'id', a.id, 'nome', coalesce(p.nome, a.nome), 'za', coalesce(p.consorcio, a.za), 'ativo', a.perfil_id is not null or a.ativo,
        'obs', a.obs, 'criado_em', a.criado_em, 'visto_em', a.visto_em,
        'perfil_id', a.perfil_id, 'vinculado_em', a.vinculado_em, 'cargo', p.cargo, 'area', p.area, 'apropriacao', p.codigo_area,
        'projeto', p.projeto, 'empresa', p.frente_empresa, 'vinculado_por', vp.nome,
        'ult', (select jsonb_build_object('ts', u.ts, 'lat', u.lat, 'lon', u.lon, 'precisao_m', u.precisao_m, 'vel_kmh', u.vel_kmh,
                                          'bateria', u.bateria, 'carregando', u.carregando, 'em_movimento', u.em_movimento)
                  from "22 - rastreio".posicao u where u.aparelho = a.id order by u.ts desc limit 1),
        'traj', (select coalesce(jsonb_agg(jsonb_build_array(round(t.lat::numeric, 6), round(t.lon::numeric, 6), to_char(t.ts at time zone 'America/Sao_Paulo', 'HH24:MI')) order by t.ts), '[]'::jsonb)
                   from "22 - rastreio".posicao t
                  where t.aparelho = a.id and (t.ts at time zone 'America/Sao_Paulo')::date = v_dia
                    and coalesce(t.precisao_m, 0) <= 150)
      ) order by (a.perfil_id is null), p.nome nulls last, a.id)
      from "22 - rastreio".aparelho a
      left join public.perfil p on p.id = a.perfil_id
      left join public.perfil vp on vp.id = a.vinculado_por), '[]'::jsonb));
end $$;

-- Retenção de 48 h (diária, 03:15 UTC = 00:15 em Brasília).
select cron.unschedule('rastreio_retencao_90d') where exists (select 1 from cron.job where jobname = 'rastreio_retencao_90d');
select cron.schedule('rastreio_retencao_48h', '15 3 * * *', $c$
  delete from "22 - rastreio".posicao where ts < now() - interval '48 hours';
  delete from "22 - rastreio".aparelho where perfil_id is null and coalesce(visto_em, criado_em) < now() - interval '48 hours';
$c$);
