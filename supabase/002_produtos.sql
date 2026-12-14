-- Lilac&Co · Fase 2: produtos, fotos e promoções
-- Regras: o app mostra o CÓDIGO; a REFERÊNCIA fica guardada só para a busca
-- e o leitor acharem o produto (nunca aparece na tela).
-- Preço de compra e estoque NÃO entram no banco.

create table if not exists public.produtos (
  codigo        text primary key,
  referencia    text,
  descricao     text not null,
  preco         numeric(10,2),
  promo         numeric(10,2),
  promo_ini     date,
  promo_fim     date,
  tem_foto      boolean not null default false,
  ativo         boolean not null default true,
  atualizado_em timestamptz not null default now()
);
create index if not exists produtos_ref_idx on public.produtos(referencia);

create table if not exists public.produto_fotos (
  codigo        text primary key references public.produtos(codigo) on delete cascade,
  img           text not null,          -- foto JPEG reduzida (data URL)
  enviada_por   bigint references public.colaboradores(id) on delete set null,
  atualizado_em timestamptz not null default now()
);

create table if not exists public.config (
  chave text primary key,
  valor jsonb
);

alter table public.produtos      enable row level security;
alter table public.produto_fotos enable row level security;
alter table public.config        enable row level security;
revoke all on public.produtos, public.produto_fotos, public.config from anon, authenticated;

-- marca que a base mudou: os celulares baixam a nova sozinhos
create or replace function public._base_mudou()
returns text language sql security definer set search_path = public as $$
  insert into public.config(chave, valor) values ('baseAt', to_jsonb(now()::text))
  on conflict (chave) do update set valor = excluded.valor
  returning valor #>> '{}'
$$;

-- versão da base (o app compara com a que tem guardada)
create or replace function public.base_versao(p_token uuid)
returns text language plpgsql security definer set search_path = public as $$
begin
  perform public._sessao(p_token);
  return (select valor #>> '{}' from public.config where chave = 'baseAt');
end $$;

-- base inteira, compacta: [codigo, referencia, descricao, preco, promo, promo_ini, promo_fim, tem_foto]
create or replace function public.get_base(p_token uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
begin
  perform public._sessao(p_token);
  return jsonb_build_object(
    'baseAt', (select valor #>> '{}' from public.config where chave = 'baseAt'),
    'itens', coalesce((select jsonb_agg(jsonb_build_array(codigo, referencia, descricao, preco, promo, promo_ini, promo_fim, tem_foto) order by descricao)
                         from public.produtos where ativo), '[]'::jsonb));
end $$;

create or replace function public.get_foto(p_token uuid, p_codigo text)
returns text language plpgsql security definer set search_path = public as $$
begin
  perform public._sessao(p_token);
  return (select img from public.produto_fotos where codigo = p_codigo);
end $$;

-- qualquer pessoa da equipe pode fotografar um produto
create or replace function public.salvar_foto(p_token uuid, p_codigo text, p_img text)
returns void language plpgsql security definer set search_path = public as $$
declare c public.colaboradores;
begin
  c := public._sessao(p_token);
  if not exists(select 1 from public.produtos where codigo = p_codigo) then raise exception 'PRODUTO_NAO_ENCONTRADO'; end if;
  if p_img is null or p_img = '' then
    delete from public.produto_fotos where codigo = p_codigo;
    update public.produtos set tem_foto = false where codigo = p_codigo;
  else
    if p_img !~ '^data:image/(jpeg|webp|png);base64,' or length(p_img) > 400000 then raise exception 'FOTO_INVALIDA'; end if;
    insert into public.produto_fotos(codigo, img, enviada_por) values (p_codigo, p_img, c.id)
    on conflict (codigo) do update set img = excluded.img, enviada_por = excluded.enviada_por, atualizado_em = now();
    update public.produtos set tem_foto = true where codigo = p_codigo;
  end if;
  perform public._base_mudou();
end $$;

-- importação da lista (só administradora)
-- p_itens: [{"c":"773","r":"789860099258","d":"BASE ...","p":68.99}, ...]
-- Produtos que não vierem na lista ficam desativados (somem da consulta, mas guardam foto e promoção).
create or replace function public.admin_importar_produtos(p_token uuid, p_itens jsonb)
returns jsonb language plpgsql security definer set search_path = public as $$
declare n_novos int; n_atual int; n_desat int; n_total int;
begin
  perform public._sessao(p_token, true);
  if jsonb_typeof(p_itens) <> 'array' or jsonb_array_length(p_itens) = 0 then raise exception 'LISTA_VAZIA'; end if;

  drop table if exists _imp;
  create temp table _imp on commit drop as
    select distinct on (trim(x->>'c'))
           trim(x->>'c') codigo, nullif(trim(x->>'r'), '') referencia,
           trim(x->>'d') descricao, (x->>'p')::numeric(10,2) preco
      from jsonb_array_elements(p_itens) x
     where coalesce(trim(x->>'c'), '') <> '' and coalesce(trim(x->>'d'), '') <> '';
  select count(*) into n_total from _imp;

  select count(*) into n_novos from _imp i where not exists (select 1 from public.produtos p where p.codigo = i.codigo);
  select count(*) into n_atual from _imp i join public.produtos p on p.codigo = i.codigo
   where p.referencia is distinct from i.referencia or p.descricao <> i.descricao or p.preco is distinct from i.preco or not p.ativo;

  insert into public.produtos(codigo, referencia, descricao, preco, ativo, atualizado_em)
  select codigo, referencia, descricao, preco, true, now() from _imp
  on conflict (codigo) do update set
    referencia = excluded.referencia, descricao = excluded.descricao, preco = excluded.preco, ativo = true,
    atualizado_em = case when produtos.referencia is distinct from excluded.referencia or produtos.descricao <> excluded.descricao
                           or produtos.preco is distinct from excluded.preco or not produtos.ativo
                         then now() else produtos.atualizado_em end;

  update public.produtos p set ativo = false, atualizado_em = now()
   where p.ativo and not exists (select 1 from _imp i where i.codigo = p.codigo);
  get diagnostics n_desat = row_count;

  perform public._base_mudou();
  return jsonb_build_object('total', n_total, 'novos', n_novos, 'alterados', n_atual, 'desativados', n_desat);
end $$;

-- promoção de um produto (só administradora); p_promo null = tira a promoção
create or replace function public.admin_salvar_promo(p_token uuid, p_codigo text, p_promo numeric, p_ini date, p_fim date)
returns void language plpgsql security definer set search_path = public as $$
begin
  perform public._sessao(p_token, true);
  if p_promo is not null and (p_promo <= 0 or p_ini is null or p_fim is null or p_fim < p_ini) then raise exception 'PROMO_INVALIDA'; end if;
  update public.produtos set promo = p_promo,
         promo_ini = case when p_promo is null then null else p_ini end,
         promo_fim = case when p_promo is null then null else p_fim end,
         atualizado_em = now()
   where codigo = p_codigo;
  if not found then raise exception 'PRODUTO_NAO_ENCONTRADO'; end if;
  perform public._base_mudou();
end $$;

-- a sessão também conta quando a base mudou
create or replace function public.minha_sessao(p_token uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
declare c public.colaboradores;
begin
  c := public._sessao(p_token);
  update public.colaboradores set ultimo_acesso = now() where id = c.id;
  return public._colab_json(c) || jsonb_build_object(
    'pendentes', case when c.perfil = 'admin'
                      then (select count(*) from public.colaboradores where not aprovado) else 0 end,
    'baseAt', (select valor #>> '{}' from public.config where chave = 'baseAt'));
end $$;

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
  public.admin_aprovar(uuid, bigint, boolean),
  public.base_versao(uuid),
  public.get_base(uuid),
  public.get_foto(uuid, text),
  public.salvar_foto(uuid, text, text),
  public.admin_importar_produtos(uuid, jsonb),
  public.admin_salvar_promo(uuid, text, numeric, date, date)
to anon, authenticated;
