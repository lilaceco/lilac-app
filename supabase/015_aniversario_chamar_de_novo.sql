-- Lilac&Co · Aniversariantes: chamar de novo quem não veio (somente administradoras; a gerente também não vê)
alter table public.aniv_mes add column if not exists cupom_ate date;

-- quem comprou no mês, pelo relatório "Gerente Vendas - Clientes". Sem valores: aqui só importa se a cliente veio.
create table if not exists public.compras_softcom (
  periodo      text not null check (periodo ~ '^\d{4}-(0[1-9]|1[0-2])$'),
  cod_softcom  text not null,
  chave        text not null,          -- _nome_chave(nome)
  ate          date not null,          -- até que dia o relatório vai
  primary key (periodo, cod_softcom)
);
create table if not exists public.aniv_retorno (
  periodo    text not null check (periodo ~ '^\d{4}-(0[1-9]|1[0-2])$'),
  cliente_id bigint not null references public.clientes(id) on delete cascade,
  chamadas   int not null default 0 check (chamadas between 0 and 2),
  ultima_em  timestamptz, ultima_por text,
  usou_em    timestamptz, usou_por  text,
  nao_quer   boolean not null default false,   -- vale para os outros meses também
  primary key (periodo, cliente_id)
);
create index if not exists aniv_retorno_cliente_idx on public.aniv_retorno(cliente_id) where nao_quer;
alter table public.compras_softcom enable row level security;
alter table public.aniv_retorno enable row level security;
revoke all on public.compras_softcom, public.aniv_retorno from anon, authenticated;

-- comprou no mês? venda no app, código do Softcom ou nome igual (o relatório corta nomes compridos)
create or replace function public._comprou_no_mes(c public.clientes, p_periodo text)
returns boolean language sql stable security definer set search_path = public as $$
  select exists(select 1 from public.pedidos p where p.cliente_id = c.id and p.status = 'venda'
      and p.criado_em >= (p_periodo || '-01')::timestamp at time zone 'America/Fortaleza'
      and p.criado_em < ((p_periodo || '-01')::timestamp + interval '1 month') at time zone 'America/Fortaleza')
    or exists(select 1 from public.compras_softcom s where s.periodo = p_periodo and (s.cod_softcom = c.cod_softcom
      or ((s.chave = public._nome_chave(c.nome) or (length(s.chave) >= 36 and starts_with(public._nome_chave(c.nome), s.chave)))
        and not exists(select 1 from public.clientes o where o.cod_softcom = s.cod_softcom and o.ativo and o.id <> c.id))))
$$;

create or replace function public.admin_aniv_retorno(p_token uuid, p_periodo text)
returns jsonb language plpgsql security definer set search_path = public as $$
begin
  perform public._sessao(p_token, true);
  if coalesce(p_periodo, '') !~ '^\d{4}-(0[1-9]|1[0-2])$' then raise exception 'PERIODO_INVALIDO'; end if;
  return jsonb_build_object('hoje', public._hoje(),
    'cupom_ate', (select cupom_ate from public.aniv_mes where periodo = p_periodo),
    'compras_ate', (select max(ate) from public.compras_softcom where periodo = p_periodo),
    'itens', coalesce((select jsonb_agg(jsonb_build_object('id', c.id, 'nome', c.nome, 'whatsapp', c.whatsapp, 'dia', c.aniv_dia,
        'contatada_em', k.em, 'contatada_por', (select nome from public.colaboradores where id = k.por),
        'comprou', public._comprou_no_mes(c, p_periodo), 'chamadas', coalesce(r.chamadas, 0), 'ultima_em', r.ultima_em, 'ultima_por', r.ultima_por,
        'usou_em', r.usou_em, 'usou_por', r.usou_por,
        'nao_quer', exists(select 1 from public.aniv_retorno q where q.cliente_id = c.id and q.nao_quer)) order by c.aniv_dia, c.nome)
      from public.clientes c
        left join public.aniv_contatos k on k.cliente_id = c.id and k.periodo = p_periodo
        left join public.aniv_retorno r on r.cliente_id = c.id and r.periodo = p_periodo
      where c.ativo and c.aniv_mes = substr(p_periodo, 6, 2)::int), '[]'::jsonb));
end $$;

create or replace function public.admin_aniv_acao(p_token uuid, p_periodo text, p_cliente_id bigint, p_acao text)
returns void language plpgsql security definer set search_path = public as $$
declare eu public.colaboradores; r public.aniv_retorno; pz date;
begin
  eu := public._sessao(p_token, true);
  if coalesce(p_periodo, '') !~ '^\d{4}-(0[1-9]|1[0-2])$' then raise exception 'PERIODO_INVALIDO'; end if;
  if p_acao is null or p_acao not in ('chamar', 'desfazer', 'usou', 'nao_usou', 'nao_quer', 'quer') then raise exception 'ACAO_INVALIDA'; end if;
  if not exists(select 1 from public.clientes where id = p_cliente_id and ativo and aniv_mes = substr(p_periodo, 6, 2)::int) then raise exception 'CLIENTE_FORA_DO_MES'; end if;
  insert into public.aniv_retorno(periodo, cliente_id) values (p_periodo, p_cliente_id) on conflict do nothing;
  select * into r from public.aniv_retorno where periodo = p_periodo and cliente_id = p_cliente_id for update;
  if p_acao = 'chamar' then
    if exists(select 1 from public.aniv_retorno where cliente_id = p_cliente_id and nao_quer) then raise exception 'NAO_QUER_CONTATO'; end if;
    if r.usou_em is not null then raise exception 'CUPOM_USADO'; end if;
    if r.chamadas >= 2 then raise exception 'LIMITE_CHAMADAS'; end if;
    select cupom_ate into pz from public.aniv_mes where periodo = p_periodo;
    if pz < public._hoje() then raise exception 'CUPOM_VENCIDO'; end if;
    update public.aniv_retorno set chamadas = chamadas + 1, ultima_em = now(), ultima_por = eu.nome where periodo = p_periodo and cliente_id = p_cliente_id;
  elsif p_acao = 'desfazer' then
    update public.aniv_retorno set chamadas = greatest(chamadas - 1, 0), ultima_em = case when chamadas > 1 then ultima_em end, ultima_por = case when chamadas > 1 then ultima_por end
     where periodo = p_periodo and cliente_id = p_cliente_id;
  elsif p_acao = 'usou' then
    update public.aniv_retorno set usou_em = now(), usou_por = eu.nome where periodo = p_periodo and cliente_id = p_cliente_id and usou_em is null;
  elsif p_acao = 'nao_usou' then
    update public.aniv_retorno set usou_em = null, usou_por = null where periodo = p_periodo and cliente_id = p_cliente_id;
  elsif p_acao = 'nao_quer' then
    update public.aniv_retorno set nao_quer = true where periodo = p_periodo and cliente_id = p_cliente_id;
  else
    update public.aniv_retorno set nao_quer = false where cliente_id = p_cliente_id and nao_quer;
  end if;
end $$;

create or replace function public.admin_aniv_prazo(p_token uuid, p_periodo text, p_ate date)
returns void language plpgsql security definer set search_path = public as $$
declare ini date;
begin
  perform public._sessao(p_token, true);
  if coalesce(p_periodo, '') !~ '^\d{4}-(0[1-9]|1[0-2])$' then raise exception 'PERIODO_INVALIDO'; end if;
  ini := (p_periodo || '-01')::date;
  if p_ate is not null and (p_ate < ini or p_ate > ini + 400) then raise exception 'PRAZO_CUPOM_INVALIDO'; end if;
  insert into public.aniv_mes(periodo, cupom_ate) values (p_periodo, p_ate) on conflict (periodo) do update set cupom_ate = excluded.cupom_ate;
end $$;

-- o relatório do mês substitui o anterior. p_itens: [{"cod":"10","nome":"..."}]
create or replace function public.admin_importar_compras(p_token uuid, p_periodo text, p_ate date, p_itens jsonb)
returns jsonb language plpgsql security definer set search_path = public as $$
declare n int;
begin
  perform public._sessao(p_token, true);
  if coalesce(p_periodo, '') !~ '^\d{4}-(0[1-9]|1[0-2])$' or p_ate is null or to_char(p_ate, 'YYYY-MM') <> p_periodo then raise exception 'PERIODO_INVALIDO'; end if;
  if p_itens is null or jsonb_typeof(p_itens) <> 'array' or jsonb_array_length(p_itens) = 0 then raise exception 'LISTA_VAZIA'; end if;
  if jsonb_array_length(p_itens) > 5000 then raise exception 'LISTA_GRANDE'; end if;
  if p_ate < (select max(ate) from public.compras_softcom where periodo = p_periodo) then raise exception 'RELATORIO_ANTIGO'; end if;
  perform pg_advisory_xact_lock(hashtext('compras_softcom'));
  delete from public.compras_softcom where periodo = p_periodo;
  insert into public.compras_softcom(periodo, cod_softcom, chave, ate)
  select distinct on (trim(x->>'cod')) p_periodo, trim(x->>'cod'), public._nome_chave(x->>'nome'), p_ate from jsonb_array_elements(p_itens) x
   where trim(coalesce(x->>'cod', '')) ~ '^\d{1,12}$' and length(public._nome_chave(x->>'nome')) between 2 and 200 and public._nome_chave(x->>'nome') <> 'CONSUMIDOR';
  get diagnostics n = row_count;
  return jsonb_build_object('gravados', n, 'aniversariantes', (select count(*) from public.clientes c
    where c.ativo and c.aniv_mes = substr(p_periodo, 6, 2)::int and public._comprou_no_mes(c, p_periodo)));
end $$;

revoke execute on function public._comprou_no_mes(public.clientes, text) from public, anon, authenticated;
revoke execute on function public.admin_aniv_retorno(uuid, text), public.admin_aniv_acao(uuid, text, bigint, text), public.admin_aniv_prazo(uuid, text, date),
  public.admin_importar_compras(uuid, text, date, jsonb) from public, anon, authenticated;
grant execute on function public.admin_aniv_retorno(uuid, text), public.admin_aniv_acao(uuid, text, bigint, text), public.admin_aniv_prazo(uuid, text, date),
  public.admin_importar_compras(uuid, text, date, jsonb) to anon, authenticated;
