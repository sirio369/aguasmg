-- Piloto de rastreamento — gestor e tipo de equipe (2026-12-03, sw v541).
-- Gestor = Aprovador 1 / Aprovador 2 do perfil da pessoa vinculada (perfil.aprovador_uuid / aprovador2_uuid), o mesmo
-- "gestor direto" do resto do app. Tipo de equipe não existe no cadastro de pessoas: é escolhido no vínculo do aparelho
-- (aparelho.equipe_tipo, lista fixa no front RT_EQUIPES, sugerida pela área) e pode ser trocado no Gerenciar.
-- app_rastreio_vincular ganha p_equipe com default (o app em cache v540 chama com 2 argumentos e continua funcionando).

alter table "22 - rastreio".aparelho add column if not exists equipe_tipo text;
alter table "22 - rastreio".vinculo  add column if not exists equipe_tipo text;

drop function if exists public.app_rastreio_vincular(text, uuid);
create or replace function public.app_rastreio_vincular(p_aparelho text, p_perfil uuid, p_equipe text default null)
returns void language plpgsql security definer set search_path = public as $$
declare v_atual uuid; v_outro text; v_eq text := nullif(btrim(p_equipe), '');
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
     set perfil_id = p_perfil, vinculado_em = now(), vinculado_por = auth.uid(), ativo = true, equipe_tipo = v_eq,
         alterado_por = auth.uid(), alterado_em = now()
   where id = p_aparelho;
  insert into "22 - rastreio".vinculo (aparelho, perfil_id, inicio_por, equipe_tipo) values (p_aparelho, p_perfil, auth.uid(), v_eq);
end $$;
revoke all on function public.app_rastreio_vincular(text, uuid, text) from public, anon;
grant execute on function public.app_rastreio_vincular(text, uuid, text) to authenticated;

-- Trocar o tipo de equipe de um aparelho vinculado (tela Gerenciar).
create or replace function public.app_rastreio_equipe_salvar(p_aparelho text, p_equipe text)
returns void language plpgsql security definer set search_path = public as $$
declare v_eq text := nullif(btrim(p_equipe), '');
begin
  if auth.uid() is null then raise exception 'nao autenticado'; end if;
  if not public.rastreio_pode() then raise exception 'sem permissão'; end if;
  update "22 - rastreio".aparelho set equipe_tipo = v_eq, alterado_por = auth.uid(), alterado_em = now() where id = p_aparelho;
  if not found then raise exception 'Aparelho não encontrado'; end if;
  update "22 - rastreio".vinculo set equipe_tipo = v_eq where aparelho = p_aparelho and fim is null;
end $$;
revoke all on function public.app_rastreio_equipe_salvar(text, text) from public, anon;
grant execute on function public.app_rastreio_equipe_salvar(text, text) to authenticated;

-- Mapa: + gestor (Aprovador 1/2) e tipo de equipe.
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
        'projeto', p.projeto, 'empresa', p.frente_empresa, 'vinculado_por', vp.nome, 'equipe_tipo', a.equipe_tipo,
        'gestor_id', p.aprovador_uuid, 'gestor', g1.nome, 'gestor2_id', p.aprovador2_uuid, 'gestor2', g2.nome,
        'ult', (select jsonb_build_object('ts', u.ts, 'lat', u.lat, 'lon', u.lon, 'precisao_m', u.precisao_m, 'vel_kmh', u.vel_kmh,
                                          'bateria', u.bateria, 'carregando', u.carregando, 'em_movimento', u.em_movimento)
                  from "22 - rastreio".posicao u where u.aparelho = a.id order by u.ts desc limit 1),
        'traj', (select coalesce(jsonb_agg(jsonb_build_array(round(t.lat::numeric, 6), round(t.lon::numeric, 6), to_char(t.ts at time zone 'America/Sao_Paulo', 'HH24:MI')) order by t.ts), '[]'::jsonb)
                   from "22 - rastreio".posicao t
                  where t.aparelho = a.id and (t.ts at time zone 'America/Sao_Paulo')::date = v_dia
                    and coalesce(t.precisao_m, 0) <= 150)
      ) order by (a.perfil_id is null), p.nome nulls last, a.id)
      from "22 - rastreio".aparelho a
      left join public.perfil p  on p.id  = a.perfil_id
      left join public.perfil g1 on g1.id = p.aprovador_uuid
      left join public.perfil g2 on g2.id = p.aprovador2_uuid
      left join public.perfil vp on vp.id = a.vinculado_por), '[]'::jsonb));
end $$;

-- Seletor de pessoas da vinculação: + gestor (Aprovador 1).
create or replace function public.app_rastreio_pessoas()
returns jsonb language plpgsql stable security definer set search_path = public as $$
begin
  if auth.uid() is null then raise exception 'nao autenticado'; end if;
  if not public.rastreio_pode() then raise exception 'sem permissão'; end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object('id', p.id, 'nome', p.nome, 'cargo', p.cargo, 'area', p.area, 'apropriacao', p.codigo_area,
                                        'projeto', p.projeto, 'consorcio', p.consorcio, 'empresa', p.frente_empresa, 'aparelho', a.id,
                                        'gestor', g.nome)
                     order by p.nome)
      from public.perfil p
      left join "22 - rastreio".aparelho a on a.perfil_id = p.id
      left join public.perfil g on g.id = p.aprovador_uuid
     where coalesce(p.ativo, true) and p.nome is not null), '[]'::jsonb);
end $$;
