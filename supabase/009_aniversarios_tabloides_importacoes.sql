-- Lilac&Co · Aniversariantes do mês, tabloides, clientes do Softcom e histórico de importações

-- ---------- quem é gerente (vai junto com a sessão) ----------
create or replace function public._colab_json(c public.colaboradores)
returns jsonb language sql stable as $$
select jsonb_build_object('id', c.id, 'nome', c.nome, 'usuario', c.usuario, 'perfil', c.perfil,
'admin', c.perfil = 'admin', 'ativo', c.ativo, 'aprovado', c.aprovado,
'ultimo_acesso', c.ultimo_acesso, 'criado_em', c.criado_em,
'pessoa_id', c.pessoa_id, 'pessoa', (select nome from public.pessoas where id = c.pessoa_id),
'gerente', exists(select 1 from public.pessoas where id = c.pessoa_id and funcao = 'Gerente'))
$$;

-- ---------- clientes: CPF e endereço (vêm do Softcom) ----------
alter table public.clientes add column if not exists cpf text;
alter table public.clientes add column if not exists endereco text;
create unique index if not exists clientes_cpf_uq on public.clientes(cpf) where cpf is not null;

create or replace function public._cliente_json(c public.clientes)
returns jsonb language sql stable security definer set search_path = public as $$
select jsonb_build_object('id', c.id, 'nome', c.nome, 'whatsapp', c.whatsapp,
'dia', c.aniv_dia, 'mes', c.aniv_mes, 'ano', c.aniv_ano, 'tom', c.tom_pele, 'obs', c.obs,
'cpf', case when c.cpf is null then null else '***.' || substr(c.cpf, 4, 3) || '.' || substr(c.cpf, 7, 3) || '-**' end,
'endereco', c.endereco,
'compras', (select count(*) from public.pedidos p where p.cliente_id = c.id and p.status = 'venda'),
'gasto', (select coalesce(sum(total), 0) from public.pedidos p where p.cliente_id = c.id and p.status = 'venda'),
'ultima', (select max(criado_em) from public.pedidos p where p.cliente_id = c.id and p.status = 'venda'))
$$;

-- importação da lista de clientes do Softcom (administradora). Não mexe em aniversário, tom de pele nem observações.
-- p_itens: [{"nome":"...","cpf":"00011122233","endereco":"...","telefone":"(89) 9..."}]
create or replace function public.admin_importar_clientes(p_token uuid, p_itens jsonb)
returns jsonb language plpgsql security definer set search_path = public as $$
declare eu public.colaboradores; x jsonb; c text; w text; n text; idc bigint; novos int := 0; atual int := 0; ign int := 0;
begin
eu := public._sessao(p_token, true);
if jsonb_typeof(p_itens) <> 'array' or jsonb_array_length(p_itens) = 0 then raise exception 'LISTA_VAZIA'; end if;
for x in select * from jsonb_array_elements(p_itens) loop
n := trim(coalesce(x->>'nome', ''));
c := nullif(regexp_replace(coalesce(x->>'cpf', ''), '\D', '', 'g'), '');
if c is not null and length(c) <> 11 then c := null; end if;
w := public._whats(x->>'telefone');
if w is not null and length(w) not between 12 and 13 then w := null; end if;
if length(n) < 2 then ign := ign + 1; continue; end if;
idc := null;
if c is not null then select id into idc from public.clientes where cpf = c; end if;
if idc is null and w is not null then select id into idc from public.clientes where whatsapp = w and cpf is null and ativo order by id limit 1; end if;
if idc is null then
insert into public.clientes(nome, whatsapp, cpf, endereco, criado_por) values (n, w, c, nullif(trim(coalesce(x->>'endereco', '')), ''), eu.id);
novos := novos + 1;
else
update public.clientes set nome = n, cpf = coalesce(c, cpf), whatsapp = coalesce(w, whatsapp),
endereco = coalesce(nullif(trim(coalesce(x->>'endereco', '')), ''), endereco), ativo = true, atualizado_em = now() where id = idc;
atual := atual + 1;
end if;
end loop;
return jsonb_build_object('novos', novos, 'atualizados', atual, 'ignorados', ign);
end $$;

-- ---------- aniversariantes do mês ----------
create table if not exists public.aniv_mes (
periodo text primary key check (periodo ~ '^\d{4}-\d{2}$'),
colaborador_id bigint references public.colaboradores(id) on delete set null,
mimo text,
mensagem text,
definido_por bigint references public.colaboradores(id) on delete set null,
definido_em timestamptz not null default now()
);
create table if not exists public.aniv_contatos (
periodo text not null,
cliente_id bigint not null references public.clientes(id) on delete cascade,
por bigint references public.colaboradores(id) on delete set null,
em timestamptz not null default now(),
primary key (periodo, cliente_id)
);
alter table public.aniv_mes enable row level security;
alter table public.aniv_contatos enable row level security;
revoke all on public.aniv_mes, public.aniv_contatos from anon, authenticated;

create or replace function public._pode_aniv(c public.colaboradores, p_periodo text)
returns boolean language sql stable security definer set search_path = public as $$
select public._ve_tudo(c) or exists(select 1 from public.aniv_mes where periodo = p_periodo and colaborador_id = c.id)
$$;

create or replace function public.aniv_config(p_token uuid, p_periodo text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare eu public.colaboradores; a public.aniv_mes;
begin
eu := public._sessao(p_token);
if p_periodo !~ '^\d{4}-\d{2}$' then raise exception 'PERIODO_INVALIDO'; end if;
if not public._pode_aniv(eu, p_periodo) then return jsonb_build_object('periodo', p_periodo, 'pode_ver', false, 'pode_editar', false); end if;
select * into a from public.aniv_mes where periodo = p_periodo;
return jsonb_build_object('periodo', p_periodo, 'pode_ver', true, 'pode_editar', public._ve_tudo(eu),
'responsavel', case when a.colaborador_id is null then null else jsonb_build_object('id', a.colaborador_id, 'nome', (select nome from public.colaboradores where id = a.colaborador_id)) end,
'mimo', a.mimo, 'mensagem', a.mensagem,
'equipe', case when public._ve_tudo(eu) then coalesce((select jsonb_agg(jsonb_build_object('id', id, 'nome', nome) order by nome) from public.colaboradores where aprovado and ativo), '[]'::jsonb) end);
end $$;

create or replace function public.aniv_definir(p_token uuid, p_periodo text, p_colab_id bigint, p_mimo text, p_mensagem text)
returns void language plpgsql security definer set search_path = public as $$
declare eu public.colaboradores;
begin
eu := public._sessao(p_token);
if not public._ve_tudo(eu) then raise exception 'SEM_PERMISSAO'; end if;
if p_periodo !~ '^\d{4}-\d{2}$' then raise exception 'PERIODO_INVALIDO'; end if;
if p_colab_id is not null and not exists(select 1 from public.colaboradores where id = p_colab_id and aprovado and ativo) then raise exception 'NAO_ENCONTRADO'; end if;
insert into public.aniv_mes(periodo, colaborador_id, mimo, mensagem, definido_por, definido_em)
values (p_periodo, p_colab_id, nullif(trim(coalesce(p_mimo, '')), ''), nullif(trim(coalesce(p_mensagem, '')), ''), eu.id, now())
on conflict (periodo) do update set colaborador_id = excluded.colaborador_id, mimo = excluded.mimo, mensagem = excluded.mensagem,
definido_por = excluded.definido_por, definido_em = now();
end $$;

create or replace function public.aniv_listar(p_token uuid, p_periodo text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare eu public.colaboradores; m int; ini date; fim date;
begin
eu := public._sessao(p_token);
if p_periodo !~ '^\d{4}-\d{2}$' then raise exception 'PERIODO_INVALIDO'; end if;
if not public._pode_aniv(eu, p_periodo) then raise exception 'SEM_PERMISSAO'; end if;
m := substr(p_periodo, 6, 2)::int; ini := (p_periodo || '-01')::date; fim := (ini + interval '1 month')::date;
return coalesce((select jsonb_agg(jsonb_build_object('id', c.id, 'nome', c.nome, 'whatsapp', c.whatsapp, 'dia', c.aniv_dia, 'ano', c.aniv_ano,
'contatada_em', k.em, 'contatada_por', (select nome from public.colaboradores where id = k.por),
'comprou', exists(select 1 from public.pedidos p where p.cliente_id = c.id and p.status = 'venda'
and p.criado_em >= ini::timestamp at time zone 'America/Fortaleza' and p.criado_em < fim::timestamp at time zone 'America/Fortaleza'))
order by c.aniv_dia, c.nome)
from public.clientes c left join public.aniv_contatos k on k.cliente_id = c.id and k.periodo = p_periodo
where c.ativo and c.aniv_mes = m), '[]'::jsonb);
end $$;

create or replace function public.aniv_marcar(p_token uuid, p_periodo text, p_cliente_id bigint, p_contatada boolean)
returns void language plpgsql security definer set search_path = public as $$
declare eu public.colaboradores;
begin
eu := public._sessao(p_token);
if not public._pode_aniv(eu, p_periodo) then raise exception 'SEM_PERMISSAO'; end if;
if p_contatada then
insert into public.aniv_contatos(periodo, cliente_id, por) values (p_periodo, p_cliente_id, eu.id)
on conflict (periodo, cliente_id) do update set por = excluded.por, em = now();
else
delete from public.aniv_contatos where periodo = p_periodo and cliente_id = p_cliente_id;
end if;
end $$;

-- Início: aniversariantes só para quem pode (responsável do mês, administradoras e gerente)
create or replace function public.resumo_inicio(p_token uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
declare eu public.colaboradores; hoje date := (now() at time zone 'America/Fortaleza')::date; per text := to_char(hoje, 'YYYY-MM'); pode boolean; resp boolean;
begin
eu := public._sessao(p_token);
pode := public._pode_aniv(eu, per);
resp := exists(select 1 from public.aniv_mes where periodo = per and colaborador_id = eu.id);
return jsonb_build_object(
'aniversariantes', case when not pode then '[]'::jsonb else coalesce((select jsonb_agg(jsonb_build_object('id', id, 'nome', nome, 'whatsapp', whatsapp, 'dia', aniv_dia, 'mes', aniv_mes, 'em', d) order by d)
from (select c.*, (select min(x) from (values
(make_date(extract(year from hoje)::int, aniv_mes, case when aniv_mes = 2 and aniv_dia = 29 then 28 else aniv_dia end)),
(make_date(extract(year from hoje)::int + 1, aniv_mes, case when aniv_mes = 2 and aniv_dia = 29 then 28 else aniv_dia end))) v(x) where x >= hoje) d
from public.clientes c where ativo and aniv_dia is not null) t
where d <= hoje + 6), '[]'::jsonb) end,
'aniv_mes', case when not pode then null else jsonb_build_object('responsavel', resp,
'total', (select count(*) from public.clientes where ativo and aniv_mes = extract(month from hoje)::int),
'contatadas', (select count(*) from public.aniv_contatos k join public.clientes c on c.id = k.cliente_id where k.periodo = per and c.ativo and c.aniv_mes = extract(month from hoje)::int)) end,
'chegaram', (select count(*) from public.encomendas where status = 'chegou' and avisado_em is null),
'aguardando', (select count(*) from public.encomendas where status = 'pedido'),
'val_vencidos', (select count(*) from public.validades where qtd > 0 and validade < hoje),
'val_mes', (select count(*) from public.validades where qtd > 0 and validade >= hoje
and validade <= (date_trunc('month', hoje) + interval '1 month - 1 day')::date));
end $$;

-- ---------- tabloides: cada promoção sabe de qual tabloide veio ----------
alter table public.produtos add column if not exists promo_nome text;

create or replace function public.get_base(p_token uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
begin
perform public._sessao(p_token);
return jsonb_build_object(
'baseAt', (select valor #>> '{}' from public.config where chave = 'baseAt'),
'itens', coalesce((select jsonb_agg(jsonb_build_array(codigo, referencia, descricao, preco, promo, promo_ini, promo_fim, tem_foto, na_vitrine, promo_nome) order by descricao)
from public.produtos where ativo), '[]'::jsonb));
end $$;

-- p_itens: [{"codigo":"5402","promo":24.90}]
create or replace function public.admin_importar_tabloide(p_token uuid, p_nome text, p_ini date, p_fim date, p_itens jsonb)
returns jsonb language plpgsql security definer set search_path = public as $$
declare x jsonb; n int := 0; ign jsonb := '[]'::jsonb;
begin
perform public._sessao(p_token, true);
if length(trim(coalesce(p_nome, ''))) < 2 then raise exception 'NOME_INVALIDO'; end if;
if p_ini is null or p_fim is null or p_fim < p_ini then raise exception 'PROMO_INVALIDA'; end if;
if jsonb_typeof(p_itens) <> 'array' or jsonb_array_length(p_itens) = 0 then raise exception 'LISTA_VAZIA'; end if;
for x in select * from jsonb_array_elements(p_itens) loop
update public.produtos set promo = (x->>'promo')::numeric, promo_ini = p_ini, promo_fim = p_fim, promo_nome = trim(p_nome), atualizado_em = now()
where codigo = x->>'codigo' and ativo and preco is not null and (x->>'promo')::numeric > 0 and (x->>'promo')::numeric < preco;
if found then n := n + 1; else ign := ign || to_jsonb(x->>'codigo'); end if;
end loop;
perform public._base_mudou();
return jsonb_build_object('aplicados', n, 'ignorados', ign);
end $$;

-- promoção avulsa (tela do produto) deixa de pertencer a um tabloide
create or replace function public.admin_salvar_promo(p_token uuid, p_codigo text, p_promo numeric, p_ini date, p_fim date)
returns void language plpgsql security definer set search_path = public as $$
begin
perform public._sessao(p_token, true);
if p_promo is not null and (p_promo <= 0 or p_ini is null or p_fim is null or p_fim < p_ini) then raise exception 'PROMO_INVALIDA'; end if;
update public.produtos set promo = p_promo,
promo_ini = case when p_promo is null then null else p_ini end,
promo_fim = case when p_promo is null then null else p_fim end,
promo_nome = case when p_promo is null then null else promo_nome end,
atualizado_em = now()
where codigo = p_codigo;
if not found then raise exception 'PRODUTO_NAO_ENCONTRADO'; end if;
perform public._base_mudou();
end $$;

-- ---------- escala, folgas e metas pelo app (mesmos modelos de PDF) ----------
create or replace function public._pessoa_por_nome(p_nome text)
returns bigint language plpgsql security definer set search_path = public as $$
declare i bigint; n text := trim(p_nome);
begin
select id into i from public.pessoas where lower(nome) = lower(n);
if i is null then select id into i from public.pessoas where translate(lower(nome), 'áàâãéêíóôõúç', 'aaaaeeiooouc') = translate(lower(n), 'áàâãéêíóôõúç', 'aaaaeeiooouc'); end if;
if i is null then insert into public.pessoas(nome) values (n) returning id into i; end if;
return i;
end $$;

-- p_itens: [{"nome":"Rita","dia":"2026-12-01","folga":false,"entrada":"08:00","int_ini":"11:00","int_fim":"13:00","saida":"18:24"}]
create or replace function public.admin_importar_escala(p_token uuid, p_itens jsonb)
returns jsonb language plpgsql security definer set search_path = public as $$
declare x jsonb; n int := 0; f int := 0;
begin
perform public._sessao(p_token, true);
if jsonb_typeof(p_itens) <> 'array' or jsonb_array_length(p_itens) = 0 then raise exception 'LISTA_VAZIA'; end if;
for x in select * from jsonb_array_elements(p_itens) loop
insert into public.escala(pessoa_id, dia, folga, entrada, int_ini, int_fim, saida)
values (public._pessoa_por_nome(x->>'nome'), (x->>'dia')::date, coalesce((x->>'folga')::boolean, false),
nullif(x->>'entrada', '')::time, nullif(x->>'int_ini', '')::time, nullif(x->>'int_fim', '')::time, nullif(x->>'saida', '')::time)
on conflict (pessoa_id, dia) do update set folga = excluded.folga, entrada = excluded.entrada, int_ini = excluded.int_ini, int_fim = excluded.int_fim, saida = excluded.saida;
if coalesce((x->>'folga')::boolean, false) then f := f + 1; else n := n + 1; end if;
end loop;
return jsonb_build_object('trabalho', n, 'folgas', f);
end $$;

-- p_semanas: [{"ini":"2026-12-01","fim":"2026-12-05","loja":47500,"pessoas":{"Virna":13062.5}}]; p_pessoas_mes: {"Virna":68750}
create or replace function public.admin_importar_metas(p_token uuid, p_periodo text, p_loja numeric, p_semanas jsonb, p_pessoas_mes jsonb)
returns jsonb language plpgsql security definer set search_path = public as $$
declare w jsonb; k text; v text; ns int := 0; np int := 0;
begin
perform public._sessao(p_token, true);
if p_periodo !~ '^\d{4}-\d{2}$' then raise exception 'PERIODO_INVALIDO'; end if;
if p_loja is not null and p_loja > 0 then
insert into public.metas(periodo, colaborador_id, valor) values (p_periodo, 0, p_loja) on conflict (periodo, colaborador_id) do update set valor = excluded.valor;
end if;
for w in select * from jsonb_array_elements(coalesce(p_semanas, '[]'::jsonb)) loop
if (w->>'loja') is not null then
insert into public.metas_semana(ini, fim, pessoa_id, valor) values ((w->>'ini')::date, (w->>'fim')::date, 0, (w->>'loja')::numeric)
on conflict (ini, pessoa_id) do update set fim = excluded.fim, valor = excluded.valor;
end if;
for k, v in select * from jsonb_each_text(coalesce(w->'pessoas', '{}'::jsonb)) loop
insert into public.metas_semana(ini, fim, pessoa_id, valor) values ((w->>'ini')::date, (w->>'fim')::date, public._pessoa_por_nome(k), v::numeric)
on conflict (ini, pessoa_id) do update set fim = excluded.fim, valor = excluded.valor;
end loop;
ns := ns + 1;
end loop;
for k, v in select * from jsonb_each_text(coalesce(p_pessoas_mes, '{}'::jsonb)) loop
insert into public.metas_pessoa(periodo, pessoa_id, valor) values (p_periodo, public._pessoa_por_nome(k), v::numeric)
on conflict (periodo, pessoa_id) do update set valor = excluded.valor;
np := np + 1;
end loop;
return jsonb_build_object('semanas', ns, 'pessoas', np);
end $$;

-- ---------- histórico de importações ----------
create table if not exists public.importacoes (
id bigint generated always as identity primary key,
tipo text not null,
arquivo text,
resumo text,
por bigint references public.colaboradores(id) on delete set null,
em timestamptz not null default now()
);
alter table public.importacoes enable row level security;
revoke all on public.importacoes from anon, authenticated;

create or replace function public.admin_log_importacao(p_token uuid, p_tipo text, p_arquivo text, p_resumo text)
returns void language plpgsql security definer set search_path = public as $$
declare eu public.colaboradores;
begin
eu := public._sessao(p_token, true);
insert into public.importacoes(tipo, arquivo, resumo, por) values (left(p_tipo, 40), left(p_arquivo, 200), left(p_resumo, 500), eu.id);
end $$;

create or replace function public.importacoes_listar(p_token uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
begin
perform public._sessao(p_token, true);
return coalesce((select jsonb_agg(jsonb_build_object('tipo', tipo, 'arquivo', arquivo, 'resumo', resumo, 'em', em,
'por', (select nome from public.colaboradores where id = i.por)) order by em desc)
from (select * from public.importacoes order by em desc limit 40) i), '[]'::jsonb);
end $$;

revoke execute on function public._pode_aniv(public.colaboradores, text), public._pessoa_por_nome(text),
public.admin_importar_clientes(uuid, jsonb), public.aniv_config(uuid, text), public.aniv_definir(uuid, text, bigint, text, text),
public.aniv_listar(uuid, text), public.aniv_marcar(uuid, text, bigint, boolean), public.admin_importar_tabloide(uuid, text, date, date, jsonb),
public.admin_importar_escala(uuid, jsonb), public.admin_importar_metas(uuid, text, numeric, jsonb, jsonb),
public.admin_log_importacao(uuid, text, text, text), public.importacoes_listar(uuid) from public, anon, authenticated;
grant execute on function public.admin_importar_clientes(uuid, jsonb), public.aniv_config(uuid, text), public.aniv_definir(uuid, text, bigint, text, text),
public.aniv_listar(uuid, text), public.aniv_marcar(uuid, text, bigint, boolean), public.admin_importar_tabloide(uuid, text, date, date, jsonb),
public.admin_importar_escala(uuid, jsonb), public.admin_importar_metas(uuid, text, numeric, jsonb, jsonb),
public.admin_log_importacao(uuid, text, text, text), public.importacoes_listar(uuid) to anon, authenticated;
