-- Lilac&Co · Pré-vencidos (Validades)
-- Contagem do que está perto de vencer (não é controle de estoque).
create table if not exists public.validades (
  id bigint generated always as identity primary key,
  codigo text not null,
  descricao text not null,
  preco numeric(10,2),
  validade date not null,
  so_mes boolean not null default true,
  lote text,
  qtd int not null check (qtd >= 0),
  qtd_inicial int not null,
  criado_por bigint references public.colaboradores(id) on delete set null,
  criado_em timestamptz not null default now(),
  atualizado_em timestamptz not null default now()
);
create index if not exists validades_ativas_idx on public.validades(validade) where qtd > 0;

create table if not exists public.validade_baixas (
  id bigint generated always as identity primary key,
  validade_id bigint not null references public.validades(id) on delete cascade,
  qtd int not null check (qtd > 0),
  motivo text not null check (motivo in ('vendido','trocado','transferido','descartado')),
  preco numeric(10,2),
  feito_por bigint references public.colaboradores(id) on delete set null,
  feito_em timestamptz not null default now()
);
create index if not exists validade_baixas_em_idx on public.validade_baixas(feito_em);

alter table public.validades enable row level security;
alter table public.validade_baixas enable row level security;
revoke all on public.validades, public.validade_baixas from anon, authenticated;

create or replace function public._validade_json(v public.validades)
returns jsonb language sql stable security definer set search_path = public as $$
select jsonb_build_object('id', v.id, 'codigo', v.codigo, 'descricao', v.descricao,
'preco', coalesce((select preco from public.produtos where codigo = v.codigo), v.preco),
'validade', v.validade, 'so_mes', v.so_mes, 'lote', v.lote, 'qtd', v.qtd, 'qtd_inicial', v.qtd_inicial,
'em', v.criado_em, 'por_id', v.criado_por, 'por', (select nome from public.colaboradores where id = v.criado_por))
$$;

create or replace function public.validades_listar(p_token uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
begin
perform public._sessao(p_token);
return coalesce((select jsonb_agg(public._validade_json(v) order by v.validade, v.descricao)
from public.validades v where v.qtd > 0), '[]'::jsonb);
end $$;

-- mesmo produto + mesma validade + mesmo lote: soma a quantidade
create or replace function public.validade_lancar(p_token uuid, p_codigo text, p_validade date, p_so_mes boolean, p_qtd int, p_lote text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare eu public.colaboradores; p public.produtos; d date; l text := nullif(upper(trim(coalesce(p_lote, ''))), ''); v public.validades;
begin
eu := public._sessao(p_token);
select * into p from public.produtos where codigo = p_codigo;
if not found then raise exception 'PRODUTO_NAO_ENCONTRADO'; end if;
if p_qtd is null or p_qtd < 1 or p_qtd > 9999 then raise exception 'QTD_INVALIDA'; end if;
if p_validade is null then raise exception 'VALIDADE_INVALIDA'; end if;
d := case when coalesce(p_so_mes, true) then (date_trunc('month', p_validade) + interval '1 month - 1 day')::date else p_validade end;
if d < public._hoje() - 3650 or d > public._hoje() + 7300 then raise exception 'VALIDADE_INVALIDA'; end if;
select * into v from public.validades where codigo = p_codigo and validade = d and coalesce(lote, '') = coalesce(l, '') and qtd > 0 order by id limit 1 for update;
if found then
update public.validades set qtd = qtd + p_qtd, qtd_inicial = qtd_inicial + p_qtd, atualizado_em = now() where id = v.id returning * into v;
return public._validade_json(v) || jsonb_build_object('somou', true);
end if;
insert into public.validades(codigo, descricao, preco, validade, so_mes, lote, qtd, qtd_inicial, criado_por)
values (p.codigo, p.descricao, p.preco, d, coalesce(p_so_mes, true), l, p_qtd, p_qtd, eu.id) returning * into v;
return public._validade_json(v) || jsonb_build_object('somou', false);
end $$;

create or replace function public.validade_baixa(p_token uuid, p_id bigint, p_qtd int, p_motivo text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare eu public.colaboradores; v public.validades;
begin
eu := public._sessao(p_token);
select * into v from public.validades where id = p_id for update;
if not found then raise exception 'VALIDADE_NAO_ENCONTRADA'; end if;
if p_motivo not in ('vendido', 'trocado', 'transferido', 'descartado') then raise exception 'MOTIVO_INVALIDO'; end if;
if p_qtd is null or p_qtd < 1 or p_qtd > v.qtd then raise exception 'QTD_INVALIDA'; end if;
insert into public.validade_baixas(validade_id, qtd, motivo, preco, feito_por)
values (v.id, p_qtd, p_motivo, coalesce((select preco from public.produtos where codigo = v.codigo), v.preco), eu.id);
update public.validades set qtd = qtd - p_qtd, atualizado_em = now() where id = v.id returning * into v;
return public._validade_json(v);
end $$;

-- apagar um lançamento errado: administradora ou quem lançou, e só se não teve baixa
create or replace function public.validade_excluir(p_token uuid, p_id bigint)
returns void language plpgsql security definer set search_path = public as $$
declare eu public.colaboradores; v public.validades;
begin
eu := public._sessao(p_token);
select * into v from public.validades where id = p_id;
if not found then raise exception 'VALIDADE_NAO_ENCONTRADA'; end if;
if eu.perfil <> 'admin' and v.criado_por is distinct from eu.id then raise exception 'SEM_PERMISSAO'; end if;
if exists(select 1 from public.validade_baixas where validade_id = p_id) then raise exception 'TEM_BAIXAS'; end if;
delete from public.validades where id = p_id;
end $$;

-- relatório do mês (administradora): baixas por motivo e o que vence no mês
create or replace function public.validades_relatorio(p_token uuid, p_periodo text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare ini date; fim date;
begin
perform public._sessao(p_token, true);
if p_periodo !~ '^\d{4}-\d{2}$' then raise exception 'PERIODO_INVALIDO'; end if;
ini := (p_periodo || '-01')::date; fim := (ini + interval '1 month')::date;
return jsonb_build_object('periodo', p_periodo,
'motivos', coalesce((select jsonb_object_agg(motivo, jsonb_build_object('qtd', q, 'valor', vl)) from (
select b.motivo, sum(b.qtd) q, sum(b.qtd * coalesce(b.preco, 0)) vl from public.validade_baixas b
where b.feito_em >= ini::timestamp at time zone 'America/Fortaleza' and b.feito_em < fim::timestamp at time zone 'America/Fortaleza'
group by b.motivo) x), '{}'::jsonb),
'baixas', coalesce((select jsonb_agg(jsonb_build_object('em', b.feito_em, 'codigo', v.codigo, 'descricao', v.descricao, 'validade', v.validade,
'so_mes', v.so_mes, 'qtd', b.qtd, 'motivo', b.motivo, 'valor', b.qtd * coalesce(b.preco, 0),
'por', (select nome from public.colaboradores where id = b.feito_por)) order by b.feito_em desc)
from public.validade_baixas b join public.validades v on v.id = b.validade_id
where b.feito_em >= ini::timestamp at time zone 'America/Fortaleza' and b.feito_em < fim::timestamp at time zone 'America/Fortaleza'), '[]'::jsonb),
'vencem', (select jsonb_build_object('itens', count(*), 'qtd', coalesce(sum(v.qtd), 0), 'valor', coalesce(sum(v.qtd * coalesce(p.preco, v.preco, 0)), 0))
from public.validades v left join public.produtos p on p.codigo = v.codigo where v.qtd > 0 and v.validade >= ini and v.validade < fim));
end $$;

-- Início: agora também conta as validades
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
'aguardando', (select count(*) from public.encomendas where status = 'pedido'),
'val_vencidos', (select count(*) from public.validades where qtd > 0 and validade < hoje),
'val_mes', (select count(*) from public.validades where qtd > 0 and validade >= hoje
and validade <= (date_trunc('month', hoje) + interval '1 month - 1 day')::date));
end $$;

revoke execute on function public._validade_json(public.validades), public.validades_listar(uuid),
public.validade_lancar(uuid, text, date, boolean, int, text), public.validade_baixa(uuid, bigint, int, text),
public.validade_excluir(uuid, bigint), public.validades_relatorio(uuid, text) from public, anon, authenticated;
grant execute on function public.validades_listar(uuid), public.validade_lancar(uuid, text, date, boolean, int, text),
public.validade_baixa(uuid, bigint, int, text), public.validade_excluir(uuid, bigint), public.validades_relatorio(uuid, text)
to anon, authenticated;
