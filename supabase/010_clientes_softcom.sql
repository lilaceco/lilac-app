-- Lilac&Co · Importação de clientes do Softcom (relatório "Clientes Listagem")
-- Liga pelo CPF; sem CPF, pelo código do Softcom; depois pelo WhatsApp.
-- Cliente que já existe no app só ganha o que falta: nome, aniversário, tom de pele e observações nunca são trocados.
alter table public.clientes add column if not exists cod_softcom text;
create unique index if not exists clientes_cod_softcom_uq on public.clientes(cod_softcom) where cod_softcom is not null;

-- p_itens: [{"codigo":"123","nome":"...","cpf":"00011122233","endereco":"Cidade - PI","telefone":"89900000000"}]
create or replace function public.admin_importar_clientes(p_token uuid, p_itens jsonb)
returns jsonb language plpgsql security definer set search_path = public as $$
declare eu public.colaboradores; x jsonb; c text; w text; n text; k text; e text; idc bigint; novos int := 0; atual int := 0; ign int := 0;
begin
eu := public._sessao(p_token, true);
if jsonb_typeof(p_itens) <> 'array' or jsonb_array_length(p_itens) = 0 then raise exception 'LISTA_VAZIA'; end if;
for x in select * from jsonb_array_elements(p_itens) loop
n := trim(coalesce(x->>'nome', ''));
k := nullif(trim(coalesce(x->>'codigo', '')), '');
e := nullif(trim(coalesce(x->>'endereco', '')), '');
c := nullif(regexp_replace(coalesce(x->>'cpf', ''), '\D', '', 'g'), '');
if c is not null and length(c) <> 11 then c := null; end if;
w := public._whats(x->>'telefone');
if w is not null and length(w) not between 12 and 13 then w := null; end if;
if length(n) < 2 then ign := ign + 1; continue; end if;
idc := null;
if c is not null then select id into idc from public.clientes where cpf = c; end if;
if idc is null and k is not null then select id into idc from public.clientes where cod_softcom = k; end if;
if idc is null and w is not null then select id into idc from public.clientes where whatsapp = w and ativo order by id limit 1; end if;
if idc is null then
insert into public.clientes(nome, whatsapp, cpf, cod_softcom, endereco, criado_por) values (n, w, c, k, e, eu.id);
novos := novos + 1;
else
update public.clientes set
cpf = coalesce(cpf, case when not exists(select 1 from public.clientes o where o.cpf = c and o.id <> idc) then c end),
cod_softcom = coalesce(cod_softcom, case when not exists(select 1 from public.clientes o where o.cod_softcom = k and o.id <> idc) then k end),
whatsapp = coalesce(whatsapp, w), endereco = coalesce(e, endereco), ativo = true, atualizado_em = now()
where id = idc;
atual := atual + 1;
end if;
end loop;
return jsonb_build_object('novos', novos, 'atualizados', atual, 'ignorados', ign);
end $$;

revoke execute on function public.admin_importar_clientes(uuid, jsonb) from public, anon, authenticated;
grant execute on function public.admin_importar_clientes(uuid, jsonb) to anon, authenticated;
