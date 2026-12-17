-- Lilac&Co · Importação de aniversários do Softcom (relatório "Clientes Data Nascimento")
-- Liga pelo WhatsApp; sem WhatsApp, pelo nome (sem acento e sem diferença de maiúsculas),
-- desde que a cliente do app ainda não tenha aniversário ou tenha o mesmo dia e mês.
-- Cliente que já existe só ganha o aniversário (se não tiver) e o WhatsApp (se não tiver). Nunca troca nome, tom ou observações.
create or replace function public._nome_chave(p text) returns text language sql immutable as $$
  select regexp_replace(upper(translate(trim(coalesce(p, '')),
    'áàâãäéèêëíìîïóòôõöúùûüçÁÀÂÃÄÉÈÊËÍÌÎÏÓÒÔÕÖÚÙÛÜÇ',
    'aaaaaeeeeiiiiooooouuuucAAAAAEEEEIIIIOOOOOUUUUC')), '\s+', ' ', 'g')
$$;

create index if not exists clientes_nome_chave_idx on public.clientes(public._nome_chave(nome));

-- p_itens: [{"nome":"...","telefone":"89900000000","dia":1,"mes":12,"ano":1990}]
create or replace function public.admin_importar_aniversarios(p_token uuid, p_itens jsonb)
returns jsonb language plpgsql security definer set search_path = public as $$
declare eu public.colaboradores; x jsonb; w text; n text; d int; m int; a int; idc bigint; r public.clientes;
  novos int := 0; ganharam int := 0; ja int := 0; ign int := 0;
begin
eu := public._sessao(p_token, true);
if jsonb_typeof(p_itens) <> 'array' or jsonb_array_length(p_itens) = 0 then raise exception 'LISTA_VAZIA'; end if;
for x in select * from jsonb_array_elements(p_itens) loop
  n := trim(coalesce(x->>'nome', ''));
  d := nullif(x->>'dia', '')::int; m := nullif(x->>'mes', '')::int; a := nullif(x->>'ano', '')::int;
  if a is not null and (a < 1900 or a > extract(year from now())::int) then a := null; end if;
  if length(n) < 2 or d is null or m is null or m not between 1 and 12 or d not between 1 and 31
     or d > extract(day from (make_date(2000, m, 1) + interval '1 month - 1 day'))::int then
    ign := ign + 1; continue;
  end if;
  w := public._whats(x->>'telefone');
  if w is not null and length(w) not between 12 and 13 then w := null; end if;
  idc := null;
  if w is not null then select id into idc from public.clientes where whatsapp = w and ativo order by id limit 1; end if;
  if idc is null then
    select id into idc from public.clientes
     where ativo and public._nome_chave(nome) = public._nome_chave(n)
       and (aniv_dia is null or (aniv_dia = d and aniv_mes = m))
     order by (aniv_dia is not null) desc, id limit 1;
  end if;
  if idc is null then
    insert into public.clientes(nome, whatsapp, aniv_dia, aniv_mes, aniv_ano, criado_por) values (n, w, d, m, a, eu.id);
    novos := novos + 1;
  else
    select * into r from public.clientes where id = idc;
    update public.clientes set
      aniv_dia = coalesce(aniv_dia, d),
      aniv_mes = case when aniv_dia is null then m else aniv_mes end,
      aniv_ano = case when aniv_dia is null then a when aniv_dia = d and aniv_mes = m then coalesce(aniv_ano, a) else aniv_ano end,
      whatsapp = coalesce(whatsapp, case when w is not null and not exists(select 1 from public.clientes o where o.whatsapp = w and o.ativo and o.id <> idc) then w end),
      atualizado_em = now()
    where id = idc;
    if r.aniv_dia is null then ganharam := ganharam + 1; else ja := ja + 1; end if;
  end if;
end loop;
return jsonb_build_object('novos', novos, 'ganharam', ganharam, 'ja_tinham', ja, 'ignorados', ign);
end $$;

revoke execute on function public.admin_importar_aniversarios(uuid, jsonb) from public, anon, authenticated;
grant execute on function public.admin_importar_aniversarios(uuid, jsonb) to anon, authenticated;
