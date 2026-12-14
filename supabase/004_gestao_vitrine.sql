-- Lilac&Co · Fase 4: vendas e metas, caixa do dia, configurações e vitrine pública

alter table public.produtos add column if not exists na_vitrine boolean not null default false;

create table if not exists public.metas (
  periodo        text not null check (periodo ~ '^\d{4}-\d{2}$'),
  colaborador_id bigint not null default 0,   -- 0 = meta da loja
  valor          numeric(12,2) not null check (valor >= 0),
  primary key (periodo, colaborador_id)
);

create table if not exists public.caixa (
  data         date primary key,
  pix          numeric(10,2) not null default 0,
  cartao       numeric(10,2) not null default 0,
  dinheiro     numeric(10,2) not null default 0,
  sis_pix      numeric(10,2) not null default 0,
  sis_cartao   numeric(10,2) not null default 0,
  sis_dinheiro numeric(10,2) not null default 0,
  obs          text,
  fechado_por  bigint references public.colaboradores(id) on delete set null,
  fechado_em   timestamptz not null default now()
);

alter table public.metas enable row level security;
alter table public.caixa enable row level security;
revoke all on public.metas, public.caixa from anon, authenticated;

create or replace function public._hoje()
returns date language sql stable as $$ select (now() at time zone 'America/Fortaleza')::date $$;

-- ---------- base de produtos: agora diz se o produto está na vitrine ----------
create or replace function public.get_base(p_token uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
begin
  perform public._sessao(p_token);
  return jsonb_build_object(
    'baseAt', (select valor #>> '{}' from public.config where chave = 'baseAt'),
    'itens', coalesce((select jsonb_agg(jsonb_build_array(codigo, referencia, descricao, preco, promo, promo_ini, promo_fim, tem_foto, na_vitrine) order by descricao)
                         from public.produtos where ativo), '[]'::jsonb));
end $$;

-- ---------- vendas e metas ----------
create or replace function public.painel_vendas(p_token uuid, p_periodo text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare hoje date := public._hoje(); ini date; fim date;
begin
  perform public._sessao(p_token);
  if p_periodo !~ '^\d{4}-\d{2}$' then p_periodo := to_char(hoje, 'YYYY-MM'); end if;
  ini := (p_periodo || '-01')::date; fim := (ini + interval '1 month')::date;
  return jsonb_build_object(
    'periodo', p_periodo,
    'hoje', (select jsonb_build_object('total', coalesce(sum(total), 0), 'qtd', count(*))
               from public.pedidos where status = 'venda' and (criado_em at time zone 'America/Fortaleza')::date = hoje),
    'mes', (select jsonb_build_object('total', coalesce(sum(total), 0), 'qtd', count(*))
              from public.pedidos where status = 'venda' and criado_em >= ini::timestamp at time zone 'America/Fortaleza'
                                                     and criado_em <  fim::timestamp at time zone 'America/Fortaleza'),
    'meta', (select valor from public.metas where periodo = p_periodo and colaborador_id = 0),
    'dias', (select coalesce(jsonb_agg(jsonb_build_object('dia', d, 'total', t) order by d), '[]'::jsonb) from (
               select g::date d, coalesce((select sum(total) from public.pedidos p where p.status = 'venda'
                        and (p.criado_em at time zone 'America/Fortaleza')::date = g::date), 0) t
                 from generate_series(hoje - 6, hoje, interval '1 day') g) x),
    'vendedoras', (select coalesce(jsonb_agg(jsonb_build_object('id', c.id, 'nome', c.nome, 'total', v.total, 'qtd', v.qtd,
                       'meta', (select valor from public.metas m where m.periodo = p_periodo and m.colaborador_id = c.id)) order by v.total desc, c.nome), '[]'::jsonb)
                     from public.colaboradores c
                     cross join lateral (select coalesce(sum(total), 0) total, count(*) qtd from public.pedidos p
                                          where p.vendedora_id = c.id and p.status = 'venda'
                                            and p.criado_em >= ini::timestamp at time zone 'America/Fortaleza'
                                            and p.criado_em <  fim::timestamp at time zone 'America/Fortaleza') v
                    where c.aprovado and (c.ativo or v.qtd > 0)));
end $$;

create or replace function public.admin_salvar_meta(p_token uuid, p_periodo text, p_colaborador_id bigint, p_valor numeric)
returns void language plpgsql security definer set search_path = public as $$
begin
  perform public._sessao(p_token, true);
  if p_periodo !~ '^\d{4}-\d{2}$' then raise exception 'PERIODO_INVALIDO'; end if;
  if p_valor is null or p_valor <= 0 then
    delete from public.metas where periodo = p_periodo and colaborador_id = coalesce(p_colaborador_id, 0);
  else
    insert into public.metas(periodo, colaborador_id, valor) values (p_periodo, coalesce(p_colaborador_id, 0), p_valor)
    on conflict (periodo, colaborador_id) do update set valor = excluded.valor;
  end if;
end $$;

-- ---------- caixa do dia ----------
create or replace function public.caixa_dia(p_token uuid, p_data date)
returns jsonb language plpgsql security definer set search_path = public as $$
declare d date := coalesce(p_data, public._hoje()); f public.caixa;
begin
  perform public._sessao(p_token);
  select * into f from public.caixa where data = d;
  return jsonb_build_object('data', d,
    'sistema', (select jsonb_build_object(
        'pix',      coalesce(sum(total) filter (where pagamento = 'pix'), 0),
        'cartao',   coalesce(sum(total) filter (where pagamento = 'cartao'), 0),
        'dinheiro', coalesce(sum(total) filter (where pagamento = 'dinheiro'), 0),
        'sem',      coalesce(sum(total) filter (where pagamento is null), 0),
        'qtd', count(*))
      from public.pedidos where status = 'venda' and (criado_em at time zone 'America/Fortaleza')::date = d),
    'fechamento', case when f.data is null then null else jsonb_build_object(
        'pix', f.pix, 'cartao', f.cartao, 'dinheiro', f.dinheiro, 'obs', f.obs, 'em', f.fechado_em,
        'por', (select nome from public.colaboradores where id = f.fechado_por)) end);
end $$;

create or replace function public.caixa_fechar(p_token uuid, p_data date, p_pix numeric, p_cartao numeric, p_dinheiro numeric, p_obs text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare eu public.colaboradores; d date := coalesce(p_data, public._hoje()); s record;
begin
  eu := public._sessao(p_token);
  if d > public._hoje() then raise exception 'DATA_INVALIDA'; end if;
  if coalesce(p_pix, 0) < 0 or coalesce(p_cartao, 0) < 0 or coalesce(p_dinheiro, 0) < 0 then raise exception 'VALOR_INVALIDO'; end if;
  select coalesce(sum(total) filter (where pagamento = 'pix'), 0) pix,
         coalesce(sum(total) filter (where pagamento = 'cartao'), 0) cartao,
         coalesce(sum(total) filter (where pagamento = 'dinheiro'), 0) dinheiro
    into s from public.pedidos where status = 'venda' and (criado_em at time zone 'America/Fortaleza')::date = d;
  insert into public.caixa(data, pix, cartao, dinheiro, sis_pix, sis_cartao, sis_dinheiro, obs, fechado_por, fechado_em)
  values (d, coalesce(p_pix, 0), coalesce(p_cartao, 0), coalesce(p_dinheiro, 0), s.pix, s.cartao, s.dinheiro,
          nullif(trim(coalesce(p_obs, '')), ''), eu.id, now())
  on conflict (data) do update set pix = excluded.pix, cartao = excluded.cartao, dinheiro = excluded.dinheiro,
    sis_pix = excluded.sis_pix, sis_cartao = excluded.sis_cartao, sis_dinheiro = excluded.sis_dinheiro,
    obs = excluded.obs, fechado_por = excluded.fechado_por, fechado_em = now();
  return public.caixa_dia(p_token, d);
end $$;

create or replace function public.caixa_historico(p_token uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
begin
  perform public._sessao(p_token, true);
  return coalesce((select jsonb_agg(jsonb_build_object('data', data, 'pix', pix, 'cartao', cartao, 'dinheiro', dinheiro,
      'informado', pix + cartao + dinheiro, 'sistema', sis_pix + sis_cartao + sis_dinheiro,
      'diferenca', (pix + cartao + dinheiro) - (sis_pix + sis_cartao + sis_dinheiro), 'obs', obs,
      'por', (select nome from public.colaboradores where id = fechado_por)) order by data desc)
    from (select * from public.caixa order by data desc limit 31) c), '[]'::jsonb);
end $$;

-- ---------- configurações da loja (WhatsApp da vitrine) ----------
create or replace function public.config_loja(p_token uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
begin
  perform public._sessao(p_token);
  return jsonb_build_object('whatsLoja', (select valor #>> '{}' from public.config where chave = 'whatsLoja'));
end $$;

create or replace function public.admin_salvar_whats_loja(p_token uuid, p_whatsapp text)
returns text language plpgsql security definer set search_path = public as $$
declare w text := public._whats(p_whatsapp);
begin
  perform public._sessao(p_token, true);
  if w is not null and length(w) not between 12 and 13 then raise exception 'WHATSAPP_INVALIDO'; end if;
  if w is null then delete from public.config where chave = 'whatsLoja';
  else insert into public.config(chave, valor) values ('whatsLoja', to_jsonb(w)) on conflict (chave) do update set valor = excluded.valor;
  end if;
  return w;
end $$;

-- ---------- vitrine ----------
create or replace function public.admin_vitrine(p_token uuid, p_codigo text, p_na_vitrine boolean)
returns void language plpgsql security definer set search_path = public as $$
begin
  perform public._sessao(p_token, true);
  update public.produtos set na_vitrine = coalesce(p_na_vitrine, false) where codigo = p_codigo;
  if not found then raise exception 'PRODUTO_NAO_ENCONTRADO'; end if;
  perform public._base_mudou();
end $$;

-- públicas (sem login): só o que a administradora marcou para a vitrine
create or replace function public.vitrine_listar()
returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'whatsLoja', (select valor #>> '{}' from public.config where chave = 'whatsLoja'),
    'hoje', public._hoje(),
    'itens', coalesce((select jsonb_agg(jsonb_build_object('c', codigo, 'd', descricao, 'p', preco,
        'pp', case when promo is not null and public._hoje() between coalesce(promo_ini, public._hoje()) and coalesce(promo_fim, public._hoje()) then promo end,
        'pf', case when promo is not null and public._hoje() between coalesce(promo_ini, public._hoje()) and coalesce(promo_fim, public._hoje()) then promo_fim end,
        'f', tem_foto) order by descricao)
      from public.produtos where ativo and na_vitrine and preco is not null), '[]'::jsonb))
$$;

create or replace function public.vitrine_foto(p_codigo text)
returns text language sql stable security definer set search_path = public as $$
  select f.img from public.produto_fotos f join public.produtos p on p.codigo = f.codigo
   where f.codigo = p_codigo and p.ativo and p.na_vitrine
$$;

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
  public.resumo_inicio(uuid),
  public.painel_vendas(uuid, text),
  public.admin_salvar_meta(uuid, text, bigint, numeric),
  public.caixa_dia(uuid, date),
  public.caixa_fechar(uuid, date, numeric, numeric, numeric, text),
  public.caixa_historico(uuid),
  public.config_loja(uuid),
  public.admin_salvar_whats_loja(uuid, text),
  public.admin_vitrine(uuid, text, boolean),
  public.vitrine_listar(),
  public.vitrine_foto(text)
to anon, authenticated;
