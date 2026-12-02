-- Terceiro com acesso ao Suprimentos (2026-12-02): marca "terceiro_suprimentos" no cadastro.
-- Antes: terceiro só abre o Suprimentos enquanto tem material em posse (terceiro_com_material).
-- Agora: também abre quando perfil.terceiro_suprimentos = true. Nada muda no front: app_me já usa terceiro_com_material.
-- As contas @pavitha.com.br (terceiros da PAVITHA, HDD, ZA1004) entram com a marca ligada. Pode rodar mais de uma vez.
alter table public.perfil add column if not exists terceiro_suprimentos boolean not null default false;

create or replace function "9 - suprimentos".terceiro_com_material(p_uid uuid) returns boolean
language sql stable security definer set search_path to 'public' as $$
  select exists (select 1 from "9 - suprimentos".sup_saldo s where s.colaborador_uuid = p_uid and s.saldo > 0)
      or exists (select 1 from "9 - suprimentos".sup_termo t where t.colaborador_uuid = p_uid and t.status in ('pendente', 'ativo'))
      or exists (select 1 from public.perfil x where x.id = p_uid and x.terceiro_suprimentos)
$$;
revoke all on function "9 - suprimentos".terceiro_com_material(uuid) from public, anon, authenticated;

update public.perfil set terceiro_suprimentos = true where email like '%@pavitha.com.br';
