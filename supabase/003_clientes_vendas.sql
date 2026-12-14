-- Lilac&Co · Fase 3: clientes, sacolas/vendas e encomendas
-- Mesmo modelo: tabelas fechadas, tudo passa por funções que conferem o token.

create table if not exists public.clientes (
  id            bigint generated always as identity primary key,
  nome          text not null,
  whatsapp      text,                 -- só números, com 55 na frente
  aniv_dia      int check (aniv_dia between 1 and 31),
  aniv_mes      int check (aniv_mes between 1 and 12),
  aniv_ano      int,
  tom_pele      text,
  obs           text,
  ativo         boolean not null default true,
  criado_por    bigint references public.colaboradores(id) on delete set null,
  criado_em     timestamptz not null default now(),
  atualizado_em timestamptz not null default now()
);
create index if not exists clientes_whats_idx on public.clientes(whatsapp);

create table if not exists public.pedidos (
  id           bigint generated always as identity primary key,
  cliente_id   bigint references public.clientes(id) on delete set null,
  itens        jsonb not null,        -- [{c, d, q, p}]
  subtotal     numeric(10,2) not null,
  desconto     numeric(10,2) not null default 0,
  total        numeric(10,2) not null,
  pagamento    text check (pagamento in ('pix','cartao','dinheiro')),
  status       text not null default 'venda' check (status in ('orcamento','venda')),
  vendedora_id bigint references public.colaboradores(id) on delete set null,
  criado_em    timestamptz not null default now()
);
create index if not exists pedidos_cliente_idx on public.pedidos(cliente_id);
create index if not exists pedidos_data_idx on public.pedidos(criado_em);

create table if not exists public.encomendas (
  id          bigint generated always as identity primary key,
  cliente_id  bigint references public.clientes(id) on delete set null,
  codigo      text,
  produto     text not null,
  qtd         int not null default 1 check (qtd > 0),
  fornecedor  text,
  obs         text,
  status      text not null default 'pedido' check (status in ('pedido','chegou','entregue','cancelada')),
  criado_por  bigint references public.colaboradores(id) on delete set null,
  criado_em   timestamptz not null default now(),
  chegou_em   timestamptz,
  avisado_em  timestamptz,
  entregue_em timestamptz
);
create index if not exists encomendas_status_idx on public.encomendas(status);

alter table public.clientes   enable row level security;
alter table public.pedidos    enable row level security;
alter table public.encomendas enable row level security;
revoke all on public.clientes, public.pedidos, public.encomendas from anon, authenticated;

create or replace function public._whats(p text)
returns text language sql immutable as $$
  select case
    when d = '' then null
    when length(d) in (10, 11) then '55' || d
    else d end
  from (select regexp_replace(coalesce(p, ''), '\D', '', 'g') d) x
$$;

create or replace function public._cliente_json(c public.clientes)
returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object('id', c.id, 'nome', c.nome, 'whatsapp', c.whatsapp,
    'dia', c.aniv_dia, 'mes', c.aniv_mes, 'ano', c.aniv_ano, 'tom', c.tom_pele, 'obs', c.obs,
    'compras', (select count(*) from public.pedidos p where p.cliente_id = c.id and p.status = 'venda'),
    'gasto', (select coalesce(sum(total), 0) from public.pedidos p where p.cliente_id = c.id and p.status = 'venda'),
    'ultima', (select max(criado_em) from public.pedidos p where p.cliente_id = c.id and p.status = 'venda'))
$$;

-- ---------- clientes ----------
create or replace function public.clientes_listar(p_token uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
begin
  perform public._sessao(p_token);
  return coalesce((select jsonb_agg(public._cliente_json(c) order by lower(c.nome))
                     from public.clientes c where c.ativo), '[]'::jsonb);
end $$;

create or replace function public.cliente_salvar(p_token uuid, p_id bigint, p_nome text, p_whatsapp text,
  p_dia int, p_mes int, p_ano int, p_tom text, p_obs text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare eu public.colaboradores; w text := public._whats(p_whatsapp); r public.clientes;
begin
  eu := public._sessao(p_token);
  if length(trim(coalesce(p_nome, ''))) < 2 then raise exception 'NOME_INVALIDO'; end if;
  if w is not null and length(w) not between 12 and 13 then raise exception 'WHATSAPP_INVALIDO'; end if;
  if (p_dia is null) <> (p_mes is null) then raise exception 'ANIVERSARIO_INVALIDO'; end if;
  if p_dia is not null then
    begin perform make_date(2000, p_mes, p_dia); exception when others then raise exception 'ANIVERSARIO_INVALIDO'; end;
  end if;
  if w is not null and exists(select 1 from public.clientes where whatsapp = w and ativo and id is distinct from p_id) then
    raise exception 'WHATSAPP_EXISTE';
  end if;
  if p_id is null then
    insert into public.clientes(nome, whatsapp, aniv_dia, aniv_mes, aniv_ano, tom_pele, obs, criado_por)
    values (trim(p_nome), w, p_dia, p_mes, p_ano, nullif(trim(coalesce(p_tom, '')), ''), nullif(trim(coalesce(p_obs, '')), ''), eu.id)
    returning * into r;
  else
    update public.clientes set nome = trim(p_nome), whatsapp = w, aniv_dia = p_dia, aniv_mes = p_mes, aniv_ano = p_ano,
      tom_pele = nullif(trim(coalesce(p_tom, '')), ''), obs = nullif(trim(coalesce(p_obs, '')), ''), atualizado_em = now()
    where id = p_id and ativo returning * into r;
    if not found then raise exception 'CLIENTE_NAO_ENCONTRADA'; end if;
  end if;
  return public._cliente_json(r);
end $$;

-- só a administradora tira uma cliente da lista (o histórico fica guardado)
create or replace function public.cliente_excluir(p_token uuid, p_id bigint)
returns void language plpgsql security definer set search_path = public as $$
begin
  perform public._sessao(p_token, true);
  update public.clientes set ativo = false, atualizado_em = now() where id = p_id;
end $$;

create or replace function public.cliente_detalhe(p_token uuid, p_id bigint)
returns jsonb language plpgsql security definer set search_path = public as $$
declare c public.clientes;
begin
  perform public._sessao(p_token);
  select * into c from public.clientes where id = p_id and ativo;
  if not found then raise exception 'CLIENTE_NAO_ENCONTRADA'; end if;
  return public._cliente_json(c) || jsonb_build_object(
    'pedidos', coalesce((select jsonb_agg(jsonb_build_object('id', p.id, 'em', p.criado_em, 'total', p.total, 'status', p.status,
                 'pagamento', p.pagamento, 'itens', p.itens,
                 'vendedora', (select nome from public.colaboradores where id = p.vendedora_id)) order by p.criado_em desc)
                 from (select * from public.pedidos where cliente_id = p_id order by criado_em desc limit 30) p), '[]'::jsonb),
    'encomendas', coalesce((select jsonb_agg(jsonb_build_object('id', e.id, 'produto', e.produto, 'qtd', e.qtd, 'status', e.status,
                 'fornecedor', e.fornecedor, 'em', e.criado_em) order by e.criado_em desc)
                 from (select * from public.encomendas where cliente_id = p_id and status <> 'cancelada' order by criado_em desc limit 30) e), '[]'::jsonb));
end $$;

-- ---------- sacola: orçamento enviado ou venda registrada ----------
-- p_itens: [{"c":"773","d":"BASE ...","q":1,"p":68.99}]
create or replace function public.pedido_salvar(p_token uuid, p_cliente_id bigint, p_itens jsonb,
  p_desconto numeric, p_pagamento text, p_status text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare eu public.colaboradores; sub numeric(10,2); des numeric(10,2); novo bigint; itens jsonb;
begin
  eu := public._sessao(p_token);
  if jsonb_typeof(p_itens) <> 'array' or jsonb_array_length(p_itens) = 0 then raise exception 'SACOLA_VAZIA'; end if;
  if p_status not in ('orcamento', 'venda') then raise exception 'STATUS_INVALIDO'; end if;
  if p_pagamento is not null and p_pagamento not in ('pix', 'cartao', 'dinheiro') then raise exception 'PAGAMENTO_INVALIDO'; end if;
  if p_cliente_id is not null and not exists(select 1 from public.clientes where id = p_cliente_id) then raise exception 'CLIENTE_NAO_ENCONTRADA'; end if;
  select jsonb_agg(jsonb_build_object('c', nullif(trim(x->>'c'), ''), 'd', trim(x->>'d'),
           'q', greatest(1, (x->>'q')::int), 'p', round((x->>'p')::numeric, 2))),
         round(sum(greatest(1, (x->>'q')::int) * (x->>'p')::numeric), 2)
    into itens, sub
    from jsonb_array_elements(p_itens) x
   where coalesce(trim(x->>'d'), '') <> '' and (x->>'p') is not null and (x->>'p')::numeric >= 0;
  if itens is null then raise exception 'SACOLA_VAZIA'; end if;
  des := least(greatest(coalesce(p_desconto, 0), 0), sub);
  insert into public.pedidos(cliente_id, itens, subtotal, desconto, total, pagamento, status, vendedora_id)
  values (p_cliente_id, itens, sub, des, sub - des, p_pagamento, p_status, eu.id)
  returning id into novo;
  return jsonb_build_object('id', novo, 'subtotal', sub, 'desconto', des, 'total', sub - des);
end $$;

-- ---------- encomendas ao fornecedor ----------
create or replace function public.encomendas_listar(p_token uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
begin
  perform public._sessao(p_token);
  return coalesce((select jsonb_agg(jsonb_build_object('id', e.id, 'cliente_id', e.cliente_id,
      'cliente', c.nome, 'whatsapp', c.whatsapp, 'codigo', e.codigo, 'produto', e.produto, 'qtd', e.qtd,
      'fornecedor', e.fornecedor, 'obs', e.obs, 'status', e.status, 'em', e.criado_em,
      'chegou_em', e.chegou_em, 'avisado_em', e.avisado_em, 'entregue_em', e.entregue_em,
      'por', (select nome from public.colaboradores where id = e.criado_por))
      order by e.criado_em desc)
    from public.encomendas e left join public.clientes c on c.id = e.cliente_id
   where e.status in ('pedido', 'chegou') or e.criado_em > now() - interval '60 days'), '[]'::jsonb);
end $$;

create or replace function public.encomenda_salvar(p_token uuid, p_id bigint, p_cliente_id bigint, p_codigo text,
  p_produto text, p_qtd int, p_fornecedor text, p_obs text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare eu public.colaboradores; novo bigint;
begin
  eu := public._sessao(p_token);
  if length(trim(coalesce(p_produto, ''))) < 2 then raise exception 'PRODUTO_INVALIDO'; end if;
  if p_cliente_id is not null and not exists(select 1 from public.clientes where id = p_cliente_id) then raise exception 'CLIENTE_NAO_ENCONTRADA'; end if;
  if p_id is null then
    insert into public.encomendas(cliente_id, codigo, produto, qtd, fornecedor, obs, criado_por)
    values (p_cliente_id, nullif(trim(coalesce(p_codigo, '')), ''), trim(p_produto), greatest(1, coalesce(p_qtd, 1)),
            nullif(trim(coalesce(p_fornecedor, '')), ''), nullif(trim(coalesce(p_obs, '')), ''), eu.id)
    returning id into novo;
  else
    update public.encomendas set cliente_id = p_cliente_id, codigo = nullif(trim(coalesce(p_codigo, '')), ''),
      produto = trim(p_produto), qtd = greatest(1, coalesce(p_qtd, 1)),
      fornecedor = nullif(trim(coalesce(p_fornecedor, '')), ''), obs = nullif(trim(coalesce(p_obs, '')), '')
    where id = p_id returning id into novo;
    if novo is null then raise exception 'ENCOMENDA_NAO_ENCONTRADA'; end if;
  end if;
  return jsonb_build_object('id', novo);
end $$;

-- p_status: pedido | chegou | entregue | cancelada | avisada (marca que a cliente foi avisada)
create or replace function public.encomenda_status(p_token uuid, p_id bigint, p_status text)
returns void language plpgsql security definer set search_path = public as $$
begin
  perform public._sessao(p_token);
  if p_status = 'avisada' then
    update public.encomendas set avisado_em = now() where id = p_id;
  elsif p_status in ('pedido', 'chegou', 'entregue', 'cancelada') then
    update public.encomendas set status = p_status,
      chegou_em   = case when p_status = 'chegou' then coalesce(chegou_em, now()) when p_status = 'pedido' then null else chegou_em end,
      avisado_em  = case when p_status = 'pedido' then null else avisado_em end,
      entregue_em = case when p_status = 'entregue' then now() else null end
    where id = p_id;
  else
    raise exception 'STATUS_INVALIDO';
  end if;
  if not found then raise exception 'ENCOMENDA_NAO_ENCONTRADA'; end if;
end $$;

-- ---------- resumo para o Início ----------
create or replace function public.resumo_inicio(p_token uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
declare hoje date := (now() at time zone 'America/Fortaleza')::date;
begin
  perform public._sessao(p_token);
  return jsonb_build_object(
    'aniversariantes', coalesce((select jsonb_agg(jsonb_build_object('id', id, 'nome', nome, 'whatsapp', whatsapp, 'dia', aniv_dia, 'mes', aniv_mes, 'em', d) order by d)
       from (select c.*, (select min(x) from (values
               (make_date(extract(year from hoje)::int, aniv_mes, case when aniv_mes = 2 and aniv_dia = 29 then 28 else aniv_dia end)),
               (make_date(extract(year from hoje)::int + 1, aniv_mes, case when aniv_mes = 2 and aniv_dia = 29 then 28 else aniv_dia end))) v(x) where x >= hoje) d
             from public.clientes c where ativo and aniv_dia is not null) t
      where d <= hoje + 6), '[]'::jsonb),
    'chegaram', (select count(*) from public.encomendas where status = 'chegou' and avisado_em is null),
    'aguardando', (select count(*) from public.encomendas where status = 'pedido'));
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
  public.admin_salvar_promo(uuid, text, numeric, date, date),
  public.clientes_listar(uuid),
  public.cliente_salvar(uuid, bigint, text, text, int, int, int, text, text),
  public.cliente_excluir(uuid, bigint),
  public.cliente_detalhe(uuid, bigint),
  public.pedido_salvar(uuid, bigint, jsonb, numeric, text, text),
  public.encomendas_listar(uuid),
  public.encomenda_salvar(uuid, bigint, bigint, text, text, int, text, text),
  public.encomenda_status(uuid, bigint, text),
  public.resumo_inicio(uuid)
to anon, authenticated;
