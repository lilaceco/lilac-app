-- Lilac&Co · Fase 1: equipe e login
-- Rodar uma vez no projeto novo do Supabase (SQL Editor ou migração).
-- Mesmo modelo da Farmácia Mais Popular: tabelas fechadas (RLS sem políticas)
-- e o app só conversa com funções que conferem o token de login.

create extension if not exists pgcrypto with schema extensions;

-- ---------------------------------------------------------------
-- Tabelas
-- ---------------------------------------------------------------
create table if not exists public.colaboradores (
  id            bigint generated always as identity primary key,
  nome          text not null,
  usuario       text not null unique,
  senha_hash    text not null,
  perfil        text not null default 'vendedora' check (perfil in ('admin','vendedora')),
  ativo         boolean not null default true,
  aprovado      boolean not null default true,
  criado_em     timestamptz not null default now(),
  ultimo_acesso timestamptz
);

create table if not exists public.sessoes (
  token          uuid primary key default gen_random_uuid(),
  colaborador_id bigint not null references public.colaboradores(id) on delete cascade,
  criado_em      timestamptz not null default now(),
  expira_em      timestamptz not null default now() + interval '30 days'
);
create index if not exists sessoes_colab_idx on public.sessoes(colaborador_id);

alter table public.colaboradores enable row level security;
alter table public.sessoes       enable row level security;
revoke all on public.colaboradores, public.sessoes from anon, authenticated;

-- ---------------------------------------------------------------
-- Funções internas
-- ---------------------------------------------------------------
create or replace function public._sessao(p_token uuid, p_admin boolean default false)
returns public.colaboradores
language plpgsql security definer set search_path = public, extensions as $$
declare c public.colaboradores;
begin
  select col.* into c
    from public.sessoes s join public.colaboradores col on col.id = s.colaborador_id
   where s.token = p_token and s.expira_em > now() and col.ativo and col.aprovado;
  if not found then raise exception 'SESSAO_INVALIDA'; end if;
  if p_admin and c.perfil <> 'admin' then raise exception 'SEM_PERMISSAO'; end if;
  return c;
end $$;

create or replace function public._colab_json(c public.colaboradores)
returns jsonb language sql stable as $$
  select jsonb_build_object('id', c.id, 'nome', c.nome, 'usuario', c.usuario, 'perfil', c.perfil,
                            'admin', c.perfil = 'admin', 'ativo', c.ativo, 'aprovado', c.aprovado,
                            'ultimo_acesso', c.ultimo_acesso, 'criado_em', c.criado_em)
$$;

create or replace function public._usuario_ok(p text)
returns text language plpgsql immutable as $$
declare u text := lower(trim(coalesce(p, '')));
begin
  if u !~ '^[a-z0-9._-]{3,30}$' then raise exception 'USUARIO_INVALIDO'; end if;
  return u;
end $$;

-- ---------------------------------------------------------------
-- Funções públicas (chamadas pelo app)
-- ---------------------------------------------------------------
create or replace function public.tem_colaboradores()
returns boolean language sql security definer set search_path = public as $$
  select exists(select 1 from public.colaboradores)
$$;

create or replace function public.login(p_usuario text, p_senha text)
returns jsonb language plpgsql security definer set search_path = public, extensions as $$
declare c public.colaboradores; t uuid;
begin
  select * into c from public.colaboradores where usuario = lower(trim(p_usuario));
  if not found or c.senha_hash <> crypt(coalesce(p_senha, ''), c.senha_hash) then
    perform pg_sleep(0.8);
    raise exception 'LOGIN_INVALIDO';
  end if;
  if not c.aprovado then raise exception 'AGUARDANDO_APROVACAO'; end if;
  if not c.ativo then raise exception 'USUARIO_DESATIVADO'; end if;
  delete from public.sessoes where expira_em < now();
  insert into public.sessoes(colaborador_id) values (c.id) returning token into t;
  update public.colaboradores set ultimo_acesso = now() where id = c.id;
  return public._colab_json(c) || jsonb_build_object('token', t);
end $$;

create or replace function public.criar_primeira_admin(p_nome text, p_usuario text, p_senha text)
returns jsonb language plpgsql security definer set search_path = public, extensions as $$
declare u text;
begin
  -- trava para duas pessoas não criarem a primeira conta ao mesmo tempo
  perform pg_advisory_xact_lock(424242);
  if exists(select 1 from public.colaboradores) then raise exception 'JA_EXISTE_ADMIN'; end if;
  if length(trim(coalesce(p_nome, ''))) < 2 then raise exception 'NOME_INVALIDO'; end if;
  u := public._usuario_ok(p_usuario);
  if length(coalesce(p_senha, '')) < 6 then raise exception 'SENHA_CURTA'; end if;
  insert into public.colaboradores(nome, usuario, senha_hash, perfil)
  values (trim(p_nome), u, crypt(p_senha, gen_salt('bf')), 'admin');
  return public.login(u, p_senha);
end $$;

create or replace function public.solicitar_cadastro(p_nome text, p_usuario text, p_senha text)
returns jsonb language plpgsql security definer set search_path = public, extensions as $$
declare u text;
begin
  if not exists(select 1 from public.colaboradores) then raise exception 'SEM_ADMIN'; end if;
  if length(trim(coalesce(p_nome, ''))) < 2 then raise exception 'NOME_INVALIDO'; end if;
  u := public._usuario_ok(p_usuario);
  if length(coalesce(p_senha, '')) < 6 then raise exception 'SENHA_CURTA'; end if;
  if exists(select 1 from public.colaboradores where usuario = u) then raise exception 'USUARIO_EXISTE'; end if;
  if (select count(*) from public.colaboradores where not aprovado) >= 20 then raise exception 'MUITOS_PEDIDOS'; end if;
  insert into public.colaboradores(nome, usuario, senha_hash, perfil, ativo, aprovado)
  values (trim(p_nome), u, crypt(p_senha, gen_salt('bf')), 'vendedora', false, false);
  return jsonb_build_object('ok', true);
end $$;

create or replace function public.minha_sessao(p_token uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
declare c public.colaboradores;
begin
  c := public._sessao(p_token);
  update public.colaboradores set ultimo_acesso = now() where id = c.id;
  return public._colab_json(c) || jsonb_build_object(
    'pendentes', case when c.perfil = 'admin'
                      then (select count(*) from public.colaboradores where not aprovado) else 0 end);
end $$;

create or replace function public.logout(p_token uuid)
returns void language sql security definer set search_path = public as $$
  delete from public.sessoes where token = p_token
$$;

create or replace function public.alterar_senha(p_token uuid, p_atual text, p_nova text)
returns void language plpgsql security definer set search_path = public, extensions as $$
declare c public.colaboradores;
begin
  c := public._sessao(p_token);
  if c.senha_hash <> crypt(coalesce(p_atual, ''), c.senha_hash) then
    perform pg_sleep(0.8);
    raise exception 'SENHA_ATUAL_ERRADA';
  end if;
  if length(coalesce(p_nova, '')) < 6 then raise exception 'SENHA_CURTA'; end if;
  update public.colaboradores set senha_hash = crypt(p_nova, gen_salt('bf')) where id = c.id;
  delete from public.sessoes where colaborador_id = c.id and token <> p_token;
end $$;

-- ----- Administração da equipe (só perfil admin) -----
create or replace function public.admin_listar_equipe(p_token uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
begin
  perform public._sessao(p_token, true);
  return coalesce((select jsonb_agg(public._colab_json(c) order by c.aprovado, c.ativo desc, c.nome)
                     from public.colaboradores c), '[]'::jsonb);
end $$;

create or replace function public.admin_salvar_colaborador(
  p_token uuid, p_id bigint, p_nome text, p_usuario text, p_senha text, p_perfil text, p_ativo boolean)
returns jsonb language plpgsql security definer set search_path = public, extensions as $$
declare eu public.colaboradores; novo_id bigint; u text; perf text;
begin
  eu := public._sessao(p_token, true);
  perf := case when p_perfil in ('admin','vendedora') then p_perfil else null end;
  if p_id is null then
    if length(trim(coalesce(p_nome, ''))) < 2 then raise exception 'NOME_INVALIDO'; end if;
    u := public._usuario_ok(p_usuario);
    if length(coalesce(p_senha, '')) < 6 then raise exception 'SENHA_CURTA'; end if;
    if exists(select 1 from public.colaboradores where usuario = u) then raise exception 'USUARIO_EXISTE'; end if;
    insert into public.colaboradores(nome, usuario, senha_hash, perfil, ativo)
    values (trim(p_nome), u, crypt(p_senha, gen_salt('bf')), coalesce(perf, 'vendedora'), coalesce(p_ativo, true))
    returning id into novo_id;
  else
    if p_id = eu.id and (p_ativo is false or perf = 'vendedora') then raise exception 'NAO_PODE_SE_DESATIVAR'; end if;
    if p_senha is not null and p_senha <> '' and length(p_senha) < 6 then raise exception 'SENHA_CURTA'; end if;
    update public.colaboradores set
      nome   = coalesce(nullif(trim(p_nome), ''), nome),
      perfil = coalesce(perf, perfil),
      ativo  = coalesce(p_ativo, ativo),
      senha_hash = case when length(coalesce(p_senha, '')) >= 6 then crypt(p_senha, gen_salt('bf')) else senha_hash end
    where id = p_id and aprovado;
    if not found then raise exception 'NAO_ENCONTRADO'; end if;
    novo_id := p_id;
    if p_ativo is false or length(coalesce(p_senha, '')) >= 6 or perf is not null then
      delete from public.sessoes where colaborador_id = p_id and p_id <> eu.id;
    end if;
  end if;
  return jsonb_build_object('id', novo_id);
end $$;

create or replace function public.admin_aprovar(p_token uuid, p_id bigint, p_aprovar boolean)
returns void language plpgsql security definer set search_path = public as $$
begin
  perform public._sessao(p_token, true);
  if p_aprovar then
    update public.colaboradores set aprovado = true, ativo = true where id = p_id and not aprovado;
  else
    delete from public.colaboradores where id = p_id and not aprovado;
  end if;
end $$;

-- ---------------------------------------------------------------
-- Permissões: o app (anon) só executa as funções públicas
-- ---------------------------------------------------------------
revoke execute on all functions in schema public from public, anon, authenticated;
grant execute on function
  public.tem_colaboradores(),
  public.login(text, text),
  public.criar_primeira_admin(text, text, text),
  public.solicitar_cadastro(text, text, text),
  public.minha_sessao(uuid),
  public.logout(uuid),
  public.alterar_senha(uuid, text, text),
  public.admin_listar_equipe(uuid),
  public.admin_salvar_colaborador(uuid, bigint, text, text, text, text, boolean),
  public.admin_aprovar(uuid, bigint, boolean)
to anon, authenticated;
