-- Lilac&Co · Escala, folgas e metas por pessoa (nomes dos relatórios ligados às contas do app)
create table if not exists public.pessoas (
id bigint generated always as identity primary key,
nome text not null unique,
ativo boolean not null default true
);
alter table public.colaboradores add column if not exists pessoa_id bigint references public.pessoas(id) on delete set null;
alter table public.pessoas add column if not exists funcao text;
create unique index if not exists colaboradores_pessoa_uq on public.colaboradores(pessoa_id) where pessoa_id is not null;

create table if not exists public.escala (
pessoa_id bigint not null references public.pessoas(id) on delete cascade,
dia date not null,
folga boolean not null default false,
entrada time, int_ini time, int_fim time, saida time,
primary key (pessoa_id, dia)
);
create table if not exists public.metas_pessoa (
periodo text not null check (periodo ~ '^\d{4}-\d{2}$'),
pessoa_id bigint not null references public.pessoas(id) on delete cascade,
valor numeric(12,2) not null check (valor >= 0),
primary key (periodo, pessoa_id)
);
-- pessoa_id 0 = meta da loja
create table if not exists public.metas_semana (
ini date not null, fim date not null,
pessoa_id bigint not null default 0,
valor numeric(12,2) not null check (valor >= 0),
primary key (ini, pessoa_id)
);
alter table public.pessoas enable row level security;
alter table public.escala enable row level security;
alter table public.metas_pessoa enable row level security;
alter table public.metas_semana enable row level security;
revoke all on public.pessoas, public.escala, public.metas_pessoa, public.metas_semana from anon, authenticated;

-- a conta agora diz a qual nome da escala ela está ligada
create or replace function public._colab_json(c public.colaboradores)
returns jsonb language sql stable as $$
select jsonb_build_object('id', c.id, 'nome', c.nome, 'usuario', c.usuario, 'perfil', c.perfil,
'admin', c.perfil = 'admin', 'ativo', c.ativo, 'aprovado', c.aprovado,
'ultimo_acesso', c.ultimo_acesso, 'criado_em', c.criado_em,
'pessoa_id', c.pessoa_id, 'pessoa', (select nome from public.pessoas where id = c.pessoa_id))
$$;

create or replace function public.pessoas_listar(p_token uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
begin
perform public._sessao(p_token, true);
return coalesce((select jsonb_agg(jsonb_build_object('id', p.id, 'nome', p.nome, 'funcao', p.funcao,
'colab_id', (select id from public.colaboradores where pessoa_id = p.id),
'colab', (select nome from public.colaboradores where pessoa_id = p.id)) order by p.nome)
from public.pessoas p where p.ativo), '[]'::jsonb);
end $$;

create or replace function public.admin_vincular(p_token uuid, p_colab_id bigint, p_pessoa_id bigint)
returns void language plpgsql security definer set search_path = public as $$
begin
perform public._sessao(p_token, true);
if not exists(select 1 from public.colaboradores where id = p_colab_id) then raise exception 'NAO_ENCONTRADO'; end if;
if p_pessoa_id is not null then
if not exists(select 1 from public.pessoas where id = p_pessoa_id) then raise exception 'NAO_ENCONTRADO'; end if;
update public.colaboradores set pessoa_id = null where pessoa_id = p_pessoa_id and id <> p_colab_id;
end if;
update public.colaboradores set pessoa_id = p_pessoa_id where id = p_colab_id;
end $$;

-- escala de quem está logado: do dia anterior até 35 dias à frente
create or replace function public.minha_escala(p_token uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
declare eu public.colaboradores; hoje date := public._hoje();
begin
eu := public._sessao(p_token);
if eu.pessoa_id is null then return jsonb_build_object('pessoa', null, 'dias', '[]'::jsonb); end if;
return jsonb_build_object('pessoa', (select nome from public.pessoas where id = eu.pessoa_id),
'dias', coalesce((select jsonb_agg(jsonb_build_object('dia', e.dia, 'folga', e.folga, 'entrada', to_char(e.entrada, 'HH24:MI'),
'int_ini', to_char(e.int_ini, 'HH24:MI'), 'int_fim', to_char(e.int_fim, 'HH24:MI'), 'saida', to_char(e.saida, 'HH24:MI')) order by e.dia)
from public.escala e where e.pessoa_id = eu.pessoa_id and e.dia between hoje - 1 and hoje + 35), '[]'::jsonb));
end $$;

-- quem trabalha num dia (toda a equipe vê)
create or replace function public.escala_dia(p_token uuid, p_dia date)
returns jsonb language plpgsql security definer set search_path = public as $$
begin
perform public._sessao(p_token);
return coalesce((select jsonb_agg(jsonb_build_object('pessoa_id', p.id, 'nome', p.nome, 'funcao', p.funcao, 'tem', e.dia is not null, 'folga', coalesce(e.folga, false),
'entrada', to_char(e.entrada, 'HH24:MI'), 'int_ini', to_char(e.int_ini, 'HH24:MI'), 'int_fim', to_char(e.int_fim, 'HH24:MI'), 'saida', to_char(e.saida, 'HH24:MI'))
order by (e.dia is null), coalesce(e.folga, false), e.entrada nulls last, p.nome)
from public.pessoas p left join public.escala e on e.pessoa_id = p.id and e.dia = p_dia where p.ativo), '[]'::jsonb);
end $$;

-- administradora ajusta um dia (sem horário e sem folga = tira da escala)
create or replace function public.admin_escala_salvar(p_token uuid, p_pessoa_id bigint, p_dia date, p_folga boolean,
p_entrada time, p_int_ini time, p_int_fim time, p_saida time)
returns void language plpgsql security definer set search_path = public as $$
begin
perform public._sessao(p_token, true);
if not exists(select 1 from public.pessoas where id = p_pessoa_id) or p_dia is null then raise exception 'NAO_ENCONTRADO'; end if;
if p_folga is null then
delete from public.escala where pessoa_id = p_pessoa_id and dia = p_dia;
return;
end if;
if not p_folga and (p_entrada is null) <> (p_saida is null) then raise exception 'HORARIO_INVALIDO'; end if;
if not p_folga and p_entrada is not null and (p_saida <= p_entrada
or (p_int_ini is not null and (p_int_fim is null or p_int_ini <= p_entrada or p_int_fim <= p_int_ini or p_int_fim >= p_saida))) then
raise exception 'HORARIO_INVALIDO'; end if;
insert into public.escala(pessoa_id, dia, folga, entrada, int_ini, int_fim, saida)
values (p_pessoa_id, p_dia, p_folga, case when p_folga then null else p_entrada end, case when p_folga then null else p_int_ini end,
case when p_folga then null else p_int_fim end, case when p_folga then null else p_saida end)
on conflict (pessoa_id, dia) do update set folga = excluded.folga, entrada = excluded.entrada, int_ini = excluded.int_ini,
int_fim = excluded.int_fim, saida = excluded.saida;
end $$;

-- painel de vendas: agora com a meta da semana e a meta de cada pessoa (pelo nome da escala)
create or replace function public.painel_vendas(p_token uuid, p_periodo text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare eu public.colaboradores; hoje date := public._hoje(); ini date; fim date; s public.metas_semana;
begin
eu := public._sessao(p_token);
if p_periodo !~ '^\d{4}-\d{2}$' then p_periodo := to_char(hoje, 'YYYY-MM'); end if;
ini := (p_periodo || '-01')::date; fim := (ini + interval '1 month')::date;
select * into s from public.metas_semana where pessoa_id = 0 and hoje between metas_semana.ini and metas_semana.fim;
return jsonb_build_object(
'periodo', p_periodo,
'hoje', (select jsonb_build_object('total', coalesce(sum(total), 0), 'qtd', count(*))
from public.pedidos where status = 'venda' and (criado_em at time zone 'America/Fortaleza')::date = hoje),
'mes', (select jsonb_build_object('total', coalesce(sum(total), 0), 'qtd', count(*))
from public.pedidos where status = 'venda' and criado_em >= ini::timestamp at time zone 'America/Fortaleza'
and criado_em < fim::timestamp at time zone 'America/Fortaleza'),
'meta', (select valor from public.metas where periodo = p_periodo and colaborador_id = 0),
'dias', (select coalesce(jsonb_agg(jsonb_build_object('dia', d, 'total', t) order by d), '[]'::jsonb) from (
select g::date d, coalesce((select sum(total) from public.pedidos p where p.status = 'venda'
and (p.criado_em at time zone 'America/Fortaleza')::date = g::date), 0) t
from generate_series(hoje - 6, hoje, interval '1 day') g) x),
'vendedoras', (select coalesce(jsonb_agg(jsonb_build_object('id', c.id, 'nome', c.nome, 'total', v.total, 'qtd', v.qtd,
'meta', coalesce((select valor from public.metas m where m.periodo = p_periodo and m.colaborador_id = c.id),
(select valor from public.metas_pessoa mp where mp.periodo = p_periodo and mp.pessoa_id = c.pessoa_id))) order by v.total desc, c.nome), '[]'::jsonb)
from public.colaboradores c
cross join lateral (select coalesce(sum(total), 0) total, count(*) qtd from public.pedidos p
where p.vendedora_id = c.id and p.status = 'venda'
and p.criado_em >= ini::timestamp at time zone 'America/Fortaleza'
and p.criado_em < fim::timestamp at time zone 'America/Fortaleza') v
where c.aprovado and (c.ativo or v.qtd > 0)),
'semana', case when s.ini is null then null else jsonb_build_object('ini', s.ini, 'fim', s.fim, 'meta', s.valor,
'vendido', (select coalesce(sum(total), 0) from public.pedidos where status = 'venda'
and (criado_em at time zone 'America/Fortaleza')::date between s.ini and s.fim),
'minha_meta', (select valor from public.metas_semana m where m.ini = s.ini and m.pessoa_id = eu.pessoa_id),
'meu_vendido', (select coalesce(sum(total), 0) from public.pedidos where status = 'venda' and vendedora_id = eu.id
and (criado_em at time zone 'America/Fortaleza')::date between s.ini and s.fim)) end);
end $$;

-- ---------- dados de dezembro/2026 (documentos enviados pela loja) ----------
-- Os dados de cada mês (nomes, escala, metas) ficam em supabase/privado/, fora do GitHub.
revoke execute on function public.pessoas_listar(uuid), public.admin_vincular(uuid, bigint, bigint), public.minha_escala(uuid),
public.escala_dia(uuid, date), public.admin_escala_salvar(uuid, bigint, date, boolean, time, time, time, time) from public, anon, authenticated;
grant execute on function public.pessoas_listar(uuid), public.admin_vincular(uuid, bigint, bigint), public.minha_escala(uuid),
public.escala_dia(uuid, date), public.admin_escala_salvar(uuid, bigint, date, boolean, time, time, time, time) to anon, authenticated;
