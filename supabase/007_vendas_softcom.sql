-- Lilac&Co · Vendas do Softcom (relatório "Gerente Vendas - Vendedor")
-- Cada importação guarda um retrato do mês até aquele dia (um por dia; a do mesmo dia substitui).
-- Mês = último retrato. Semana/dia = diferença entre dois retratos.
alter table public.pessoas add column if not exists nome_softcom text;
create unique index if not exists pessoas_softcom_uq on public.pessoas(upper(nome_softcom)) where nome_softcom is not null;

create table if not exists public.vendas_softcom (
periodo text not null check (periodo ~ '^\d{4}-\d{2}$'),
data date not null,
nome text not null,
pessoa_id bigint references public.pessoas(id) on delete set null,
qtd int not null default 0,
valor numeric(12,2) not null,
emitido_em timestamp,
importado_por bigint references public.colaboradores(id) on delete set null,
importado_em timestamptz not null default now(),
primary key (periodo, data, nome)
);
alter table public.vendas_softcom enable row level security;
revoke all on public.vendas_softcom from anon, authenticated;

create or replace function public._sc_data(p_periodo text, p_ate date)
returns date language sql stable security definer set search_path = public as $$
select max(data) from public.vendas_softcom where periodo = p_periodo and data <= p_ate
$$;
create or replace function public._sc_total(p_periodo text, p_data date, p_pessoa bigint)
returns numeric language sql stable security definer set search_path = public as $$
select case when p_data is null then null else coalesce((select sum(valor) from public.vendas_softcom
where periodo = p_periodo and data = p_data and (p_pessoa is null or pessoa_id = p_pessoa)), 0) end
$$;
-- vendido entre dois dias (inclusive) pelos retratos; null se faltar o retrato de antes
create or replace function public._sc_entre(p_ini date, p_fim date, p_pessoa bigint)
returns numeric language plpgsql stable security definer set search_path = public as $$
declare per text := to_char(p_ini, 'YYYY-MM'); d1 date; d0 date; base numeric;
begin
d1 := public._sc_data(per, p_fim);
if d1 is null then return null; end if;
if extract(day from p_ini) = 1 then base := 0;
else d0 := public._sc_data(per, p_ini - 1); if d0 is null then return null; end if; base := public._sc_total(per, d0, p_pessoa); end if;
return public._sc_total(per, d1, p_pessoa) - base;
end $$;

-- nomes do Softcom já ligados a pessoas (para a tela de importação sugerir)
create or replace function public.softcom_nomes(p_token uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
begin
perform public._sessao(p_token, true);
return jsonb_build_object(
'pessoas', coalesce((select jsonb_agg(jsonb_build_object('id', id, 'nome', nome, 'funcao', funcao, 'softcom', nome_softcom) order by nome) from public.pessoas where ativo), '[]'::jsonb),
'ultima', (select jsonb_build_object('data', data, 'emitido_em', max(emitido_em)) from public.vendas_softcom group by data order by data desc limit 1));
end $$;

-- p_itens: [{"nome":"MARIA VIRNA","pessoa_id":1,"qtd":1896,"valor":28116.04}] (pessoa_id null = venda sem vendedora / loja)
create or replace function public.admin_importar_vendas(p_token uuid, p_periodo text, p_data date, p_emitido timestamp, p_itens jsonb)
returns jsonb language plpgsql security definer set search_path = public as $$
declare eu public.colaboradores; x jsonb; n int := 0; tot numeric := 0;
begin
eu := public._sessao(p_token, true);
if p_periodo !~ '^\d{4}-\d{2}$' or to_char(p_data, 'YYYY-MM') <> p_periodo then raise exception 'PERIODO_INVALIDO'; end if;
if p_data > public._hoje() then raise exception 'DATA_INVALIDA'; end if;
if jsonb_typeof(p_itens) <> 'array' or jsonb_array_length(p_itens) = 0 then raise exception 'LISTA_VAZIA'; end if;
delete from public.vendas_softcom where periodo = p_periodo and data = p_data;
for x in select * from jsonb_array_elements(p_itens) loop
if coalesce(trim(x->>'nome'), '') = '' or (x->>'valor') is null then raise exception 'LISTA_VAZIA'; end if;
insert into public.vendas_softcom(periodo, data, nome, pessoa_id, qtd, valor, emitido_em, importado_por)
values (p_periodo, p_data, upper(trim(x->>'nome')), nullif(x->>'pessoa_id', '')::bigint, coalesce((x->>'qtd')::int, 0), (x->>'valor')::numeric, p_emitido, eu.id)
on conflict (periodo, data, nome) do update set valor = public.vendas_softcom.valor + excluded.valor, qtd = public.vendas_softcom.qtd + excluded.qtd;
if nullif(x->>'pessoa_id', '') is not null then
update public.pessoas set nome_softcom = null where upper(nome_softcom) = upper(trim(x->>'nome')) and id <> (x->>'pessoa_id')::bigint;
update public.pessoas set nome_softcom = upper(trim(x->>'nome')) where id = (x->>'pessoa_id')::bigint;
end if;
n := n + 1; tot := tot + (x->>'valor')::numeric;
end loop;
return jsonb_build_object('itens', n, 'total', tot);
end $$;

-- painel: quando há vendas do Softcom no mês, elas valem para o mês, a semana, o dia e as metas por pessoa
create or replace function public.painel_vendas(p_token uuid, p_periodo text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare eu public.colaboradores; hoje date := public._hoje(); ini date; fim date; s public.metas_semana; dsc date; tem_sc boolean;
begin
eu := public._sessao(p_token);
if p_periodo !~ '^\d{4}-\d{2}$' then p_periodo := to_char(hoje, 'YYYY-MM'); end if;
ini := (p_periodo || '-01')::date; fim := (ini + interval '1 month')::date;
dsc := public._sc_data(p_periodo, least(hoje, fim - 1)); tem_sc := dsc is not null;
select * into s from public.metas_semana where pessoa_id = 0 and hoje between metas_semana.ini and metas_semana.fim;
return jsonb_build_object(
'periodo', p_periodo,
'fonte', case when tem_sc then 'softcom' else 'app' end,
'softcom', case when tem_sc then jsonb_build_object('data', dsc, 'emitido_em', (select max(emitido_em) from public.vendas_softcom where periodo = p_periodo and data = dsc)) end,
'hoje', case when tem_sc then jsonb_build_object('total', case when dsc = hoje then public._sc_entre(hoje, hoje, null) end, 'qtd', null)
else (select jsonb_build_object('total', coalesce(sum(total), 0), 'qtd', count(*))
from public.pedidos where status = 'venda' and (criado_em at time zone 'America/Fortaleza')::date = hoje) end,
'mes', case when tem_sc then jsonb_build_object('total', public._sc_total(p_periodo, dsc, null), 'qtd', null)
else (select jsonb_build_object('total', coalesce(sum(total), 0), 'qtd', count(*))
from public.pedidos where status = 'venda' and criado_em >= ini::timestamp at time zone 'America/Fortaleza'
and criado_em < fim::timestamp at time zone 'America/Fortaleza') end,
'meta', (select valor from public.metas where periodo = p_periodo and colaborador_id = 0),
'dias', case when tem_sc then (select coalesce(jsonb_agg(jsonb_build_object('dia', g::date, 'total',
case when exists(select 1 from public.vendas_softcom v where v.periodo = p_periodo and v.data = g::date) then public._sc_entre(g::date, g::date, null) end) order by g), '[]'::jsonb)
from generate_series(hoje - 6, hoje, interval '1 day') g)
else (select coalesce(jsonb_agg(jsonb_build_object('dia', d, 'total', t) order by d), '[]'::jsonb) from (
select g::date d, coalesce((select sum(total) from public.pedidos p where p.status = 'venda'
and (p.criado_em at time zone 'America/Fortaleza')::date = g::date), 0) t
from generate_series(hoje - 6, hoje, interval '1 day') g) x) end,
'vendedoras', case when tem_sc then (select coalesce(jsonb_agg(jsonb_build_object('id', (select id from public.colaboradores where pessoa_id = p.id), 'pessoa_id', p.id,
'nome', p.nome, 'funcao', p.funcao, 'total', public._sc_total(p_periodo, dsc, p.id), 'qtd', (select sum(qtd) from public.vendas_softcom v where v.periodo = p_periodo and v.data = dsc and v.pessoa_id = p.id),
'meta', (select valor from public.metas_pessoa mp where mp.periodo = p_periodo and mp.pessoa_id = p.id))
order by public._sc_total(p_periodo, dsc, p.id) desc, p.nome), '[]'::jsonb)
from public.pessoas p where p.ativo and (exists(select 1 from public.metas_pessoa mp where mp.periodo = p_periodo and mp.pessoa_id = p.id)
or exists(select 1 from public.vendas_softcom v where v.periodo = p_periodo and v.data = dsc and v.pessoa_id = p.id)))
else (select coalesce(jsonb_agg(jsonb_build_object('id', c.id, 'pessoa_id', c.pessoa_id, 'nome', c.nome, 'total', v.total, 'qtd', v.qtd,
'meta', coalesce((select valor from public.metas m where m.periodo = p_periodo and m.colaborador_id = c.id),
(select valor from public.metas_pessoa mp where mp.periodo = p_periodo and mp.pessoa_id = c.pessoa_id))) order by v.total desc, c.nome), '[]'::jsonb)
from public.colaboradores c
cross join lateral (select coalesce(sum(total), 0) total, count(*) qtd from public.pedidos p
where p.vendedora_id = c.id and p.status = 'venda'
and p.criado_em >= ini::timestamp at time zone 'America/Fortaleza'
and p.criado_em < fim::timestamp at time zone 'America/Fortaleza') v
where c.aprovado and (c.ativo or v.qtd > 0)) end,
'semana', case when s.ini is null then null else jsonb_build_object('ini', s.ini, 'fim', s.fim, 'meta', s.valor,
'vendido', case when tem_sc then public._sc_entre(s.ini, least(hoje, s.fim), null)
else (select coalesce(sum(total), 0) from public.pedidos where status = 'venda'
and (criado_em at time zone 'America/Fortaleza')::date between s.ini and s.fim) end,
'minha_meta', (select valor from public.metas_semana m where m.ini = s.ini and m.pessoa_id = eu.pessoa_id),
'meu_vendido', case when tem_sc then (case when eu.pessoa_id is null then null else public._sc_entre(s.ini, least(hoje, s.fim), eu.pessoa_id) end)
else (select coalesce(sum(total), 0) from public.pedidos where status = 'venda' and vendedora_id = eu.id
and (criado_em at time zone 'America/Fortaleza')::date between s.ini and s.fim) end) end);
end $$;

revoke execute on function public._sc_data(text, date), public._sc_total(text, date, bigint), public._sc_entre(date, date, bigint),
public.softcom_nomes(uuid), public.admin_importar_vendas(uuid, text, date, timestamp, jsonb) from public, anon, authenticated;
grant execute on function public.softcom_nomes(uuid), public.admin_importar_vendas(uuid, text, date, timestamp, jsonb) to anon, authenticated;
