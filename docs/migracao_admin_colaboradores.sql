-- Módulo Administração › Colaboradores (2026-11-30): o admin gere o cadastro pelo app.
-- Só admin ATIVO lê ou grava. Cada alteração fica em "21 - admin".colab_log (quem, quando, antes e depois).
-- Conta de login (criar, senha, e-mail, bloqueio) é feita pela Edge Function admin-usuarios; aqui só o cadastro (public.perfil).
-- Não grava senha. Pode rodar mais de uma vez.
create schema if not exists "21 - admin";
create table if not exists "21 - admin".colab_log (
  id bigserial primary key, quando timestamptz not null default now(), por uuid, alvo uuid not null,
  acao text not null, antes jsonb, depois jsonb
);
alter table "21 - admin".colab_log enable row level security;

create or replace function "21 - admin".adm_pode(p_uid uuid) returns boolean
language sql stable security definer set search_path to 'public' as $$
  select exists (select 1 from public.perfil p where p.id = p_uid and p.ativo and p.funcao = 'admin')
$$;
revoke all on function "21 - admin".adm_pode(uuid) from public, anon, authenticated;

create or replace function public.app_adm_sou_admin() returns boolean
language sql stable security definer set search_path to 'public' as $$
  select coalesce("21 - admin".adm_pode(auth.uid()), false)
$$;

create or replace function public.app_adm_colaboradores() returns jsonb
language plpgsql stable security definer set search_path to 'public' as $$
begin
  if not "21 - admin".adm_pode(auth.uid()) then raise exception 'apenas admin'; end if;
  return jsonb_build_object(
    'eu', auth.uid(),
    'colaboradores', coalesce((select jsonb_agg(jsonb_build_object(
        'id', p.id, 'email', p.email, 'nome', p.nome, 'cpf', p.cpf, 'data_nascimento', p.data_nascimento,
        'cargo_id', p.cargo_id, 'cargo', c.nome, 'consorcio', p.consorcio, 'funcao', p.funcao, 'frota_admin', coalesce(p.frota_admin, false), 'fisc_acesso', coalesce(p.fisc_acesso, false),
        'aprovador_uuid', p.aprovador_uuid, 'aprovador2_uuid', p.aprovador2_uuid, 'ativo', coalesce(p.ativo, true),
        'codigo_area', p.codigo_area, 'area', p.area, 'matricula', p.matricula, 'modalidade', p.modalidade,
        'admissao', p.admissao, 'demissao', p.demissao, 'genero', p.genero, 'projeto', p.projeto,
        'custo_direto_indireto', p.custo_direto_indireto, 'frente_empresa', p.frente_empresa)
        order by lower(coalesce(p.nome, p.email)))
      from public.perfil p left join "9 - suprimentos".sup_cargo c on c.id = p.cargo_id), '[]'::jsonb),
    'cargos', coalesce((select jsonb_agg(jsonb_build_object('id', c.id, 'nome', c.nome) order by lower(c.nome)) from "9 - suprimentos".sup_cargo c), '[]'::jsonb));
end $$;

-- p = só os campos que mudaram. Texto vazio = limpar o campo.
create or replace function public.app_adm_colaborador_salvar(p_id uuid, p jsonb) returns jsonb
language plpgsql security definer set search_path to 'public' as $$
declare
  v_eu uuid := auth.uid(); v_old public.perfil; v_new public.perfil; k text; v text; v_cpf text; v_uid uuid;
  v_ok text[] := array['nome','email','cpf','data_nascimento','cargo_id','consorcio','funcao','aprovador_uuid','aprovador2_uuid','ativo',
    'codigo_area','area','matricula','modalidade','admissao','demissao','genero','projeto','custo_direto_indireto','frente_empresa','fisc_acesso'];
  v_antes jsonb; v_depois jsonb;
begin
  if not "21 - admin".adm_pode(v_eu) then raise exception 'apenas admin'; end if;
  if p is null or jsonb_typeof(p) <> 'object' then raise exception 'dados inválidos'; end if;
  for k in select jsonb_object_keys(p) loop
    if not k = any(v_ok) then raise exception 'campo não permitido: %', k; end if;
  end loop;
  select * into v_old from public.perfil where id = p_id for update;
  if not found then raise exception 'colaborador não encontrado'; end if;
  v_new := v_old;

  if p ? 'nome' then v_new.nome := nullif(btrim(p->>'nome'), ''); if v_new.nome is null then raise exception 'o nome é obrigatório'; end if; end if;
  if p ? 'email' then
    v := lower(btrim(coalesce(p->>'email', '')));
    if not exists (select 1 from auth.users u where u.id = p_id and lower(u.email) = v) then
      raise exception 'o e-mail do cadastro precisa ser o mesmo do login'; end if;
    v_new.email := v;
  end if;
  if p ? 'cpf' then
    v_cpf := regexp_replace(coalesce(p->>'cpf', ''), '[^0-9]', '', 'g');
    if v_cpf = '' then v_new.cpf := null;
    else
      if length(v_cpf) <> 11 then raise exception 'o CPF precisa ter 11 números'; end if;
      if exists (select 1 from public.perfil o where o.id <> p_id and o.ativo and regexp_replace(coalesce(o.cpf, ''), '[^0-9]', '', 'g') = v_cpf) then
        raise exception 'esse CPF já é de outro colaborador ativo'; end if;
      v_new.cpf := substr(v_cpf, 1, 3) || '.' || substr(v_cpf, 4, 3) || '.' || substr(v_cpf, 7, 3) || '-' || substr(v_cpf, 10, 2);
    end if;
  end if;
  if p ? 'cargo_id' then
    v_new.cargo_id := nullif(p->>'cargo_id', '')::bigint;
    if v_new.cargo_id is not null and not exists (select 1 from "9 - suprimentos".sup_cargo c where c.id = v_new.cargo_id) then raise exception 'cargo não encontrado'; end if;
  end if;
  if p ? 'consorcio' then v_new.consorcio := nullif(p->>'consorcio', '');
    if v_new.consorcio is not null and v_new.consorcio not in ('ZA1004', 'ZA0200') then raise exception 'consórcio inválido'; end if; end if;
  if p ? 'funcao' and (p->>'funcao') is distinct from v_old.funcao then
    v := p->>'funcao';
    if v is null or v not in ('campo', 'aprovador', 'almoxarife', 'admin', 'fiscal') then raise exception 'tipo de acesso inválido'; end if;
    if p_id = v_eu then raise exception 'você não pode mudar o seu próprio tipo de acesso'; end if;
    if v_old.funcao = 'admin' and (select count(*) from public.perfil a where a.funcao = 'admin' and a.ativo) <= 1 then raise exception 'não é possível remover o último admin'; end if;
    v_new.funcao := v;
    -- deixou de ser Fiscal: sai da Fiscalização, a não ser que o admin marque o acesso
    if v_old.funcao = 'fiscal' then v_new.fisc_acesso := false; end if;
  end if;
  if p ? 'fisc_acesso' then v_new.fisc_acesso := coalesce((p->>'fisc_acesso')::boolean, false); end if;
  if v_new.funcao = 'fiscal' and (p ? 'funcao' or p ? 'fisc_acesso') then v_new.fisc_acesso := true; end if;
  if p ? 'ativo' then
    v_new.ativo := (p->>'ativo')::boolean;
    if v_new.ativo is null then raise exception 'status inválido'; end if;
    if p_id = v_eu and not v_new.ativo then raise exception 'você não pode desativar a sua própria conta'; end if;
  end if;
  foreach k in array array['aprovador_uuid', 'aprovador2_uuid'] loop
    if p ? k then
      v_uid := nullif(p->>k, '')::uuid;
      if v_uid is not null then
        if v_uid = p_id then raise exception 'a pessoa não pode ser aprovadora dela mesma'; end if;
        if v_uid is distinct from (case k when 'aprovador_uuid' then v_old.aprovador_uuid else v_old.aprovador2_uuid end)
           and not exists (select 1 from public.perfil a where a.id = v_uid and a.ativo) then raise exception 'o aprovador escolhido não está ativo'; end if;
      end if;
      if k = 'aprovador_uuid' then v_new.aprovador_uuid := v_uid; else v_new.aprovador2_uuid := v_uid; end if;
    end if;
  end loop;
  if (p ? 'aprovador_uuid' or p ? 'aprovador2_uuid') and v_new.aprovador_uuid is not null and v_new.aprovador_uuid = v_new.aprovador2_uuid then
    raise exception 'os dois aprovadores precisam ser pessoas diferentes'; end if;
  if p ? 'codigo_area' then v_new.codigo_area := nullif(btrim(p->>'codigo_area'), ''); end if;
  if p ? 'area' then v_new.area := nullif(btrim(p->>'area'), ''); end if;
  if p ? 'matricula' then v_new.matricula := nullif(btrim(p->>'matricula'), ''); end if;
  if p ? 'modalidade' then v_new.modalidade := nullif(upper(btrim(p->>'modalidade')), ''); end if;
  if p ? 'genero' then v_new.genero := nullif(upper(btrim(p->>'genero')), ''); end if;
  if p ? 'projeto' then v_new.projeto := nullif(btrim(p->>'projeto'), ''); end if;
  if p ? 'custo_direto_indireto' then v_new.custo_direto_indireto := nullif(btrim(p->>'custo_direto_indireto'), ''); end if;
  if p ? 'frente_empresa' then v_new.frente_empresa := nullif(btrim(p->>'frente_empresa'), ''); end if;
  if p ? 'data_nascimento' then v_new.data_nascimento := nullif(p->>'data_nascimento', '')::date;
    if v_new.data_nascimento is not null and (v_new.data_nascimento > current_date or v_new.data_nascimento < date '1920-01-01') then raise exception 'data de nascimento inválida'; end if; end if;
  if p ? 'admissao' then v_new.admissao := nullif(p->>'admissao', '')::date; end if;
  if p ? 'demissao' then v_new.demissao := nullif(p->>'demissao', '')::date; end if;
  if (p ? 'admissao' or p ? 'demissao') and v_new.admissao is not null and v_new.demissao < v_new.admissao then
    raise exception 'a demissão não pode ser antes da admissão'; end if;

  -- CPF único entre ativos também quando a pessoa é reativada (o CPF casa o cadastro com o ponto)
  if v_new.ativo and not coalesce(v_old.ativo, false) and coalesce(v_new.cpf, '') <> ''
     and exists (select 1 from public.perfil o where o.id <> p_id and o.ativo
                  and regexp_replace(coalesce(o.cpf, ''), '[^0-9]', '', 'g') = regexp_replace(v_new.cpf, '[^0-9]', '', 'g')) then
    raise exception 'não dá para reativar: o CPF já é de outro colaborador ativo'; end if;

  update public.perfil set
    nome = v_new.nome, email = v_new.email, cpf = v_new.cpf, data_nascimento = v_new.data_nascimento, cargo_id = v_new.cargo_id,
    consorcio = v_new.consorcio, funcao = v_new.funcao, fisc_acesso = v_new.fisc_acesso, ativo = v_new.ativo,
    aprovador_uuid = v_new.aprovador_uuid, aprovador2_uuid = v_new.aprovador2_uuid, codigo_area = v_new.codigo_area, area = v_new.area,
    matricula = v_new.matricula, modalidade = v_new.modalidade, admissao = v_new.admissao, demissao = v_new.demissao, genero = v_new.genero,
    projeto = v_new.projeto, custo_direto_indireto = v_new.custo_direto_indireto, frente_empresa = v_new.frente_empresa
  where id = p_id;

  select coalesce(jsonb_object_agg(a.key, a.value), '{}'::jsonb), coalesce(jsonb_object_agg(a.key, b.value), '{}'::jsonb) into v_antes, v_depois
    from jsonb_each(to_jsonb(v_old)) a join jsonb_each(to_jsonb(v_new)) b using (key) where a.value is distinct from b.value;
  if v_depois <> '{}'::jsonb then
    insert into "21 - admin".colab_log (por, alvo, acao, antes, depois) values (v_eu, p_id, 'cadastro', v_antes, v_depois);
  end if;
  return jsonb_build_object('id', p_id, 'mudou', (select coalesce(jsonb_agg(key), '[]'::jsonb) from jsonb_object_keys(v_depois) key));
end $$;

-- registra ações de login feitas pela Edge Function (conta criada, senha redefinida, bloqueio). Nunca recebe a senha.
create or replace function public.app_adm_registrar(p_alvo uuid, p_acao text) returns void
language plpgsql security definer set search_path to 'public' as $$
begin
  if not "21 - admin".adm_pode(auth.uid()) then raise exception 'apenas admin'; end if;
  if p_acao not in ('conta criada', 'senha redefinida', 'login bloqueado', 'login liberado', 'e-mail do login alterado') then raise exception 'ação inválida'; end if;
  insert into "21 - admin".colab_log (por, alvo, acao) values (auth.uid(), p_alvo, p_acao);
end $$;

revoke all on function public.app_adm_sou_admin() from public, anon;
revoke all on function public.app_adm_colaboradores() from public, anon;
revoke all on function public.app_adm_colaborador_salvar(uuid, jsonb) from public, anon;
revoke all on function public.app_adm_registrar(uuid, text) from public, anon;
grant execute on function public.app_adm_sou_admin() to authenticated;
grant execute on function public.app_adm_colaboradores() to authenticated;
grant execute on function public.app_adm_colaborador_salvar(uuid, jsonb) to authenticated;
grant execute on function public.app_adm_registrar(uuid, text) to authenticated;
