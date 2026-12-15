-- Rastreio: tempo entre pulsos a partir de 2 s (2026-12-15, sw v630, app AcquaHub Suporte 1.6).
-- O app 1.6 aceita 2–3600 s, pede GPS a cada 1 s e, com pulso abaixo de 10 s, envia a fila em lotes a cada 10 s.
-- App ≤ 1.5 ignora valores abaixo de 10 s e segue no tempo anterior.
alter table "22 - rastreio".aparelho drop constraint if exists aparelho_intervalo_s_check;
alter table "22 - rastreio".aparelho add constraint aparelho_intervalo_s_check check (intervalo_s between 2 and 3600);

create or replace function public.app_rastreio_intervalo_salvar(p_aparelho text, p_intervalo_s integer)
 returns void language plpgsql security definer set search_path to 'public'
as $function$
declare v_de int; v_perfil uuid;
begin
  if auth.uid() is null then raise exception 'nao autenticado'; end if;
  if not public.rastreio_pode() then raise exception 'sem permissão'; end if;
  if p_intervalo_s is null or p_intervalo_s not between 2 and 3600 then
    raise exception 'O tempo entre pulsos vai de 2 s a 60 min.';
  end if;
  select intervalo_s, perfil_id into v_de, v_perfil from "22 - rastreio".aparelho where id = p_aparelho for update;
  if not found then raise exception 'Aparelho não encontrado'; end if;
  if v_de = p_intervalo_s then return; end if;
  update "22 - rastreio".aparelho set intervalo_s = p_intervalo_s, alterado_por = auth.uid(), alterado_em = now() where id = p_aparelho;
  insert into "22 - rastreio".evento (aparelho, ts, origem, tipo, detalhe, perfil_id, autor)
  values (p_aparelho, clock_timestamp(), 'acquahub', 'intervalo_alterado', jsonb_build_object('de', v_de, 'para', p_intervalo_s), v_perfil, auth.uid());
end $function$;

-- rastreio_app_sync: com trajeto de pesquisa aberto devolve 10 s, ou o pulso do aparelho se ele for menor (2 s).
do $$
declare d text;
begin
  select pg_get_functiondef('public.rastreio_app_sync(text,jsonb,jsonb,text)'::regprocedure) into d;
  if position('case when v_aberto then 10 else v_int end' in d) = 0 then raise exception 'rastreio_app_sync mudou; revisar'; end if;
  execute replace(d, 'case when v_aberto then 10 else v_int end', 'case when v_aberto then least(10, v_int) else v_int end');
end $$;
