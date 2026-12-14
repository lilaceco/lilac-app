-- Lilac&Co · Privacidade das vendas
-- Vendedora vê só as próprias vendas e a própria meta. Vendas da loja, meta da loja, vendas das outras
-- e o caixa do dia: só administradoras e a gerente (pessoas.funcao = 'Gerente').
create or replace function public._ve_tudo(c public.colaboradores)
returns boolean language sql stable security definer set search_path = public as $$
select c.perfil = 'admin' or exists(select 1 from public.pessoas p where p.id = c.pessoa_id and p.funcao = 'Gerente')
$$;

-- o painel completo vira função interna; o público passa a filtrar
do $$ begin
if exists(select 1 from pg_proc where proname = 'painel_vendas' and pronamespace = 'public'::regnamespace)
and not exists(select 1 from pg_proc where proname = '_painel_vendas_loja' and pronamespace = 'public'::regnamespace) then
alter function public.painel_vendas(uuid, text) rename to _painel_vendas_loja;
end if;
if exists(select 1 from pg_proc where proname = 'caixa_dia' and pronamespace = 'public'::regnamespace)
and not exists(select 1 from pg_proc where proname = '_caixa_dia_loja' and pronamespace = 'public'::regnamespace) then
alter function public.caixa_dia(uuid, date) rename to _caixa_dia_loja;
end if;
if exists(select 1 from pg_proc where proname = 'caixa_fechar' and pronamespace = 'public'::regnamespace)
and not exists(select 1 from pg_proc where proname = '_caixa_fechar_loja' and pronamespace = 'public'::regnamespace) then
alter function public.caixa_fechar(uuid, date, numeric, numeric, numeric, text) rename to _caixa_fechar_loja;
end if;
end $$;

create or replace function public.painel_vendas(p_token uuid, p_periodo text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare eu public.colaboradores; hoje date := public._hoje(); ini date; fim date; s public.metas_semana; dsc date; tem_sc boolean;
begin
eu := public._sessao(p_token);
if public._ve_tudo(eu) then return public._painel_vendas_loja(p_token, p_periodo) || jsonb_build_object('restrito', false); end if;
if p_periodo !~ '^\d{4}-\d{2}$' then p_periodo := to_char(hoje, 'YYYY-MM'); end if;
ini := (p_periodo || '-01')::date; fim := (ini + interval '1 month')::date;
dsc := public._sc_data(p_periodo, least(hoje, fim - 1)); tem_sc := dsc is not null;
select * into s from public.metas_semana where pessoa_id = 0 and hoje between metas_semana.ini and metas_semana.fim;
return jsonb_build_object('restrito', true, 'periodo', p_periodo,
'fonte', case when tem_sc then 'softcom' else 'app' end,
'softcom', case when tem_sc then jsonb_build_object('data', dsc, 'emitido_em', (select max(emitido_em) from public.vendas_softcom where periodo = p_periodo and data = dsc)) end,
'eu', jsonb_build_object(
'meta', coalesce((select valor from public.metas where periodo = p_periodo and colaborador_id = eu.id),
(select valor from public.metas_pessoa where periodo = p_periodo and pessoa_id = eu.pessoa_id)),
'total', case when tem_sc then (case when eu.pessoa_id is null then null else public._sc_total(p_periodo, dsc, eu.pessoa_id) end)
else (select coalesce(sum(total), 0) from public.pedidos where status = 'venda' and vendedora_id = eu.id
and criado_em >= ini::timestamp at time zone 'America/Fortaleza' and criado_em < fim::timestamp at time zone 'America/Fortaleza') end,
'hoje', case when tem_sc then (case when dsc = hoje and eu.pessoa_id is not null then public._sc_entre(hoje, hoje, eu.pessoa_id) end)
else (select coalesce(sum(total), 0) from public.pedidos where status = 'venda' and vendedora_id = eu.id
and (criado_em at time zone 'America/Fortaleza')::date = hoje) end),
'semana', case when s.ini is null then null else jsonb_build_object('ini', s.ini, 'fim', s.fim,
'minha_meta', (select valor from public.metas_semana m where m.ini = s.ini and m.pessoa_id = eu.pessoa_id),
'meu_vendido', case when tem_sc then (case when eu.pessoa_id is null then null else public._sc_entre(s.ini, least(hoje, s.fim), eu.pessoa_id) end)
else (select coalesce(sum(total), 0) from public.pedidos where status = 'venda' and vendedora_id = eu.id
and (criado_em at time zone 'America/Fortaleza')::date between s.ini and s.fim) end) end);
end $$;

create or replace function public.caixa_dia(p_token uuid, p_data date)
returns jsonb language plpgsql security definer set search_path = public as $$
begin
if not public._ve_tudo(public._sessao(p_token)) then raise exception 'SEM_PERMISSAO'; end if;
return public._caixa_dia_loja(p_token, p_data);
end $$;

create or replace function public.caixa_fechar(p_token uuid, p_data date, p_pix numeric, p_cartao numeric, p_dinheiro numeric, p_obs text)
returns jsonb language plpgsql security definer set search_path = public as $$
begin
if not public._ve_tudo(public._sessao(p_token)) then raise exception 'SEM_PERMISSAO'; end if;
return public._caixa_fechar_loja(p_token, p_data, p_pix, p_cartao, p_dinheiro, p_obs);
end $$;

revoke execute on function public._ve_tudo(public.colaboradores), public._painel_vendas_loja(uuid, text), public._caixa_dia_loja(uuid, date),
public._caixa_fechar_loja(uuid, date, numeric, numeric, numeric, text) from public, anon, authenticated;
revoke execute on function public.painel_vendas(uuid, text), public.caixa_dia(uuid, date), public.caixa_fechar(uuid, date, numeric, numeric, numeric, text) from public;
grant execute on function public.painel_vendas(uuid, text), public.caixa_dia(uuid, date), public.caixa_fechar(uuid, date, numeric, numeric, numeric, text) to anon, authenticated;
