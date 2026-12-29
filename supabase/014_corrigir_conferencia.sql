-- Lilac&Co · Conferência de estoque: correção de números lançados errado
-- Só administradoras corrigem, e só depois que o sistema foi preenchido (o físico continua às cegas até lá).
create table if not exists public.conf_correcoes (
  id      bigint generated always as identity primary key,
  item_id bigint not null references public.conf_itens(id) on delete cascade,
  fisico_antes  int not null, sistema_antes  int not null,
  fisico_depois int not null, sistema_depois int not null,
  motivo_antes text, obs_antes text,
  por     text not null,
  em      timestamptz not null default now()
);
create index if not exists conf_correcoes_item_idx on public.conf_correcoes(item_id);
alter table public.conf_correcoes enable row level security;
revoke all on public.conf_correcoes from anon, authenticated;

-- igual à 012, mais a última correção (só as feitas depois da contagem atual)
create or replace function public._conf_json(r public.conf_itens)
returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object('id', r.id, 'semana', r.semana, 'prazo', r.prazo, 'origem', r.origem, 'ref_id', r.ref_id,
    'colab_id', r.colaborador_id, 'colab', r.colab_nome, 'codigo', r.codigo, 'descricao', r.descricao, 'preco', r.preco,
    'contado', r.fisico is not null, 'contado_em', r.contado_em, 'lido', r.lido,
    'fisico', case when r.sistema is not null then r.fisico end, 'sistema', r.sistema, 'sistema_por', r.sistema_por, 'sistema_em', r.sistema_em,
    'motivo', r.motivo, 'obs', r.obs, 'encerrado', r.encerrado,
    'liberacoes', (select count(*) from public.conf_liberacoes l where l.item_id = r.id),
    'correcao', case when r.sistema is not null then (select jsonb_build_object('por', c.por, 'em', c.em, 'fisico', c.fisico_antes, 'sistema', c.sistema_antes)
      from public.conf_correcoes c where c.item_id = r.id and c.em >= r.contado_em order by c.id desc limit 1) end,
    'recontagem', (select jsonb_build_object('id', x.id, 'colab', x.colab_nome, 'contado', x.fisico is not null, 'encerrado', x.encerrado,
        'fisico', case when x.sistema is not null then x.fisico end, 'sistema', x.sistema)
      from public.conf_itens x where x.ref_id = r.id order by x.id desc limit 1))
$$;

-- manda outra pessoa contar o produto que deu diferença (saiu de dentro da conf_sistema para servir também à correção)
create or replace function public._conf_recontar(r public.conf_itens, p_por bigint)
returns void language plpgsql security definer set search_path = public as $$
declare outra public.colaboradores; hoje date := public._hoje(); pz date;
begin
  if r.fisico = r.sistema or r.origem = 'recontagem'
     or exists(select 1 from public.conf_itens where codigo = r.codigo and fisico is null and encerrado is null) then return; end if;
  -- até quinta a recontagem é nesta semana; depois, passa para o sábado seguinte
  pz := date_trunc('week', hoje)::date + 5; if pz - hoje < 2 then pz := pz + 7; end if;
  select c.* into outra from public.colaboradores c
   where public._conf_conta(c) and c.id is distinct from r.colaborador_id
     and (not exists(select 1 from public.escala e where e.pessoa_id = c.pessoa_id and e.dia between hoje and pz)
          or exists(select 1 from public.escala e where e.pessoa_id = c.pessoa_id and e.dia between hoje and pz and not e.folga))
   order by (select count(*) from public.conf_itens x where x.colaborador_id = c.id and x.fisico is null and x.encerrado is null), random() limit 1;
  if outra.id is not null then
    insert into public.conf_itens(semana, prazo, origem, ref_id, colaborador_id, colab_nome, codigo, descricao, preco, criado_por)
    values (pz - 5, pz, 'recontagem', r.id, outra.id, outra.nome, r.codigo, r.descricao, r.preco, p_por);
  end if;
end $$;

create or replace function public.conf_sistema(p_token uuid, p_id bigint, p_sistema int)
returns jsonb language plpgsql security definer set search_path = public as $$
declare eu public.colaboradores; r public.conf_itens;
begin
  eu := public._sessao(p_token);
  if not public._ve_tudo(eu) then raise exception 'SEM_PERMISSAO'; end if;
  if p_sistema is null or p_sistema not between -99999 and 99999 then raise exception 'QTD_INVALIDA'; end if;
  select * into r from public.conf_itens where id = p_id for update;
  if not found then raise exception 'ITEM_NAO_ENCONTRADO'; end if;
  if r.fisico is null then raise exception 'CONTAGEM_PENDENTE'; end if;
  if r.sistema is not null then raise exception 'SISTEMA_PREENCHIDO'; end if;
  update public.conf_itens set sistema = p_sistema, sistema_por = eu.nome, sistema_em = now() where id = p_id returning * into r;
  perform public._conf_recontar(r, eu.id);
  return public._conf_json(r);
end $$;

-- só administradoras: corrige físico e/ou sistema. Passou a bater: cancela a recontagem não feita. Passou a dar diferença: pede recontagem.
create or replace function public.admin_conf_corrigir(p_token uuid, p_id bigint, p_fisico int, p_sistema int)
returns jsonb language plpgsql security definer set search_path = public as $$
declare eu public.colaboradores; a public.conf_itens; r public.conf_itens;
begin
  eu := public._sessao(p_token, true);
  if p_fisico is null or p_fisico not between 0 and 99999 or p_sistema is null or p_sistema not between -99999 and 99999 then raise exception 'QTD_INVALIDA'; end if;
  select * into a from public.conf_itens where id = p_id for update;
  if not found then raise exception 'ITEM_NAO_ENCONTRADO'; end if;
  if a.fisico is null then raise exception 'CONTAGEM_PENDENTE'; end if;
  if a.sistema is null then raise exception 'FALTA_SISTEMA'; end if;
  if a.fisico = p_fisico and a.sistema = p_sistema then return public._conf_json(a); end if;
  insert into public.conf_correcoes(item_id, fisico_antes, sistema_antes, fisico_depois, sistema_depois, motivo_antes, obs_antes, por)
  values (a.id, a.fisico, a.sistema, p_fisico, p_sistema, a.motivo, a.obs, eu.nome);
  update public.conf_itens set fisico = p_fisico, sistema = p_sistema,
    motivo = case when p_fisico <> p_sistema then motivo end, obs = case when p_fisico <> p_sistema then obs end
   where id = p_id returning * into r;
  if p_fisico = p_sistema then
    update public.conf_itens set encerrado = 'retirado' where ref_id = p_id and fisico is null and encerrado is null;
  elsif a.fisico = a.sistema and not exists(select 1 from public.conf_itens where ref_id = p_id and fisico is not null) then
    perform public._conf_recontar(r, eu.id);
  end if;
  return public._conf_json(r);
end $$;

revoke execute on function public._conf_json(public.conf_itens), public._conf_recontar(public.conf_itens, bigint) from public, anon, authenticated;
revoke execute on function public.admin_conf_corrigir(uuid, bigint, int, int) from public, anon, authenticated;
grant execute on function public.admin_conf_corrigir(uuid, bigint, int, int) to anon, authenticated;
