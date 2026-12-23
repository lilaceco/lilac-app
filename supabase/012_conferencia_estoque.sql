-- Lilac&Co · Conferência de estoque
-- Não é controle de estoque: guarda só os números da conferência (físico contado e número do Softcom).
-- Regras: a funcionária conta (físico) e o número fica travado; gerente ou administradoras preenchem o sistema.
-- A funcionária nunca recebe o número do sistema nem a diferença; quem preenche o sistema só vê o físico depois de salvar.
create table if not exists public.conf_itens (
  id             bigint generated always as identity primary key,
  semana         date not null,                 -- segunda-feira da semana do prazo
  prazo          date not null,
  origem         text not null check (origem in ('semana', 'escolhida', 'recontagem')),
  ref_id         bigint references public.conf_itens(id) on delete cascade,   -- recontagem: qual contagem deu diferença
  colaborador_id bigint references public.colaboradores(id) on delete set null,
  colab_nome     text not null,
  codigo         text not null,
  descricao      text not null,
  preco          numeric(10,2),
  fisico         int check (fisico >= 0),
  lido           boolean not null default false, -- confirmou o produto pelo leitor
  contado_em     timestamptz,
  sistema        int,
  sistema_por    text,
  sistema_em     timestamptz,
  motivo         text check (motivo in ('avaria', 'provador', 'troca', 'nao_encontrado', 'cadastro', 'outro')),
  obs            text,
  encerrado      text check (encerrado in ('prazo', 'retirado')),
  criado_por     bigint references public.colaboradores(id) on delete set null,
  criado_em      timestamptz not null default now()
);
create index if not exists conf_itens_semana_idx on public.conf_itens(semana);
create index if not exists conf_itens_colab_idx on public.conf_itens(colaborador_id);
-- um produto só pode estar numa lista aberta por vez
create unique index if not exists conf_itens_aberto_uq on public.conf_itens(codigo) where fisico is null and encerrado is null;

-- toda contagem liberada de novo fica registrada com os números antigos
create table if not exists public.conf_liberacoes (
  id         bigint generated always as identity primary key,
  item_id    bigint not null references public.conf_itens(id) on delete cascade,
  fisico     int, contado_em timestamptz, sistema int, sistema_por text,
  por        text not null,
  em         timestamptz not null default now()
);
alter table public.conf_itens enable row level security;
alter table public.conf_liberacoes enable row level security;
revoke all on public.conf_itens, public.conf_liberacoes from anon, authenticated;

-- as listas semanais começam nesta segunda-feira
insert into public.config(chave, valor) values ('conf_inicio', '"2026-12-28"'::jsonb) on conflict (chave) do nothing;

-- quem conta: conta ativa que não vê os resultados
create or replace function public._conf_conta(c public.colaboradores)
returns boolean language sql stable security definer set search_path = public as $$
  select c.ativo and c.aprovado and not public._ve_tudo(c)
$$;

-- encerra as listas vencidas e monta as da semana (roda sozinha no primeiro acesso do dia)
create or replace function public._conf_gerar()
returns void language plpgsql security definer set search_path = public as $$
declare hoje date := public._hoje(); seg date := date_trunc('week', public._hoje())::date; sab date := date_trunc('week', public._hoje())::date + 5;
  quem bigint[]; cota int; livres text[]; i int := 1; r int; q bigint;
begin
  if exists(select 1 from public.conf_itens where fisico is null and encerrado is null and prazo < hoje) then
    update public.conf_itens set encerrado = 'prazo' where fisico is null and encerrado is null and prazo < hoje;
  end if;
  if hoje > sab or seg < coalesce((select (valor #>> '{}')::date from public.config where chave = 'conf_inicio'), seg) then return; end if;
  if not exists(select 1 from public.colaboradores c where public._conf_conta(c)
     and not exists(select 1 from public.conf_itens x where x.colaborador_id = c.id and x.semana = seg and x.origem = 'semana')) then return; end if;
  perform pg_advisory_xact_lock(hashtext('conf_gerar'));
  -- quem está de folga ou férias até sábado fica de fora
  select array_agg(c.id order by random()) into quem from public.colaboradores c
   where public._conf_conta(c)
     and not exists(select 1 from public.conf_itens x where x.colaborador_id = c.id and x.semana = seg and x.origem = 'semana')
     and (not exists(select 1 from public.escala e where e.pessoa_id = c.pessoa_id and e.dia between hoje and sab)
          or exists(select 1 from public.escala e where e.pessoa_id = c.pessoa_id and e.dia between hoje and sab and not e.folga));
  if quem is null then return; end if;
  cota := least(15, 3 * (sab - hoje + 1));   -- quem entra no fim da semana recebe menos
  -- primeiro os menos contados; entre eles, quem já deu diferença, promoção e os mais caros
  select array_agg(codigo) into livres from (
    select p.codigo from public.produtos p
      left join (select codigo, count(*) filter (where origem <> 'recontagem') n, bool_or(sistema is not null and sistema <> fisico) dif
                   from public.conf_itens where fisico is not null group by codigo) h on h.codigo = p.codigo
     where p.ativo and not exists(select 1 from public.conf_itens a where a.codigo = p.codigo and a.fisico is null and a.encerrado is null)
     order by coalesce(h.n, 0), coalesce(h.dif, false) desc,
       (p.promo is not null and (p.promo_ini is null or p.promo_ini <= hoje) and (p.promo_fim is null or p.promo_fim >= hoje)) desc,
       p.preco desc nulls last, random()
     limit cota * cardinality(quem)) t;
  for r in 1..cota loop
    foreach q in array quem loop
      exit when i > coalesce(cardinality(livres), 0);
      insert into public.conf_itens(semana, prazo, origem, colaborador_id, colab_nome, codigo, descricao, preco)
      select seg, sab, 'semana', q, c.nome, p.codigo, p.descricao, p.preco
        from public.colaboradores c, public.produtos p where c.id = q and p.codigo = livres[i];
      i := i + 1;
    end loop;
  end loop;
end $$;

-- avisos do Início: cada uma recebe só o que é dela
create or replace function public.conf_resumo(p_token uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
declare eu public.colaboradores; hoje date := public._hoje(); ab int; pz date; ve boolean; ult boolean;
begin
  eu := public._sessao(p_token);
  perform public._conf_gerar();
  ve := public._ve_tudo(eu);
  select count(*), min(prazo) into ab, pz from public.conf_itens where colaborador_id = eu.id and fisico is null and encerrado is null;
  ult := case when pz is null then false when pz <= hoje then true
    when exists(select 1 from public.escala where pessoa_id = eu.pessoa_id and dia > hoje and dia <= pz)
    then not exists(select 1 from public.escala where pessoa_id = eu.pessoa_id and dia > hoje and dia <= pz and not folga) else false end;
  return jsonb_build_object(
    'abertas', ab, 'prazo', pz, 'ultimo_dia', ult,
    'hoje', (select count(*) from public.conf_itens where colaborador_id = eu.id and (contado_em at time zone 'America/Fortaleza')::date = hoje),
    've_tudo', ve,
    'sistema', case when ve then (select jsonb_build_object(
        'hoje', count(*) filter (where (contado_em at time zone 'America/Fortaleza')::date = hoje),
        'antigas', count(*) filter (where (contado_em at time zone 'America/Fortaleza')::date < hoje),
        'desde', min((contado_em at time zone 'America/Fortaleza')::date))
      from public.conf_itens where fisico is not null and sistema is null) end,
    -- sem horário próprio hoje, vale a saída da última pessoa da loja
    'saida', case when ve then to_char(coalesce(
      (select saida from public.escala where pessoa_id = eu.pessoa_id and dia = hoje and not folga),
      (select max(saida) from public.escala where dia = hoje and not folga)), 'HH24:MI') end);
end $$;

-- a lista de quem está logada (sem dizer se é recontagem nem se bateu)
create or replace function public.conf_minha(p_token uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
declare eu public.colaboradores; seg date := date_trunc('week', public._hoje())::date;
begin
  eu := public._sessao(p_token);
  perform public._conf_gerar();
  return coalesce((select jsonb_agg(jsonb_build_object('id', id, 'codigo', codigo, 'descricao', descricao, 'prazo', prazo,
      'fisico', fisico, 'contado_em', contado_em) order by (fisico is not null), prazo, descricao)
    from public.conf_itens where colaborador_id = eu.id
      and ((fisico is null and encerrado is null) or (fisico is not null and semana >= seg))), '[]'::jsonb);
end $$;

create or replace function public.conf_contar(p_token uuid, p_id bigint, p_fisico int, p_lido boolean default false)
returns void language plpgsql security definer set search_path = public as $$
declare eu public.colaboradores; r public.conf_itens;
begin
  eu := public._sessao(p_token);
  if p_fisico is null or p_fisico not between 0 and 99999 then raise exception 'QTD_INVALIDA'; end if;
  select * into r from public.conf_itens where id = p_id and colaborador_id = eu.id for update;
  if not found or r.encerrado is not null then raise exception 'ITEM_NAO_ENCONTRADO'; end if;
  if r.fisico is not null then raise exception 'JA_CONTADO'; end if;
  if r.prazo < public._hoje() then raise exception 'PRAZO_VENCIDO'; end if;
  update public.conf_itens set fisico = p_fisico, lido = coalesce(p_lido, false), contado_em = now() where id = p_id;
end $$;

-- gerente e administradoras: o físico só vai junto depois que o sistema foi preenchido
create or replace function public._conf_json(r public.conf_itens)
returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object('id', r.id, 'semana', r.semana, 'prazo', r.prazo, 'origem', r.origem, 'ref_id', r.ref_id,
    'colab_id', r.colaborador_id, 'colab', r.colab_nome, 'codigo', r.codigo, 'descricao', r.descricao, 'preco', r.preco,
    'contado', r.fisico is not null, 'contado_em', r.contado_em, 'lido', r.lido,
    'fisico', case when r.sistema is not null then r.fisico end, 'sistema', r.sistema, 'sistema_por', r.sistema_por, 'sistema_em', r.sistema_em,
    'motivo', r.motivo, 'obs', r.obs, 'encerrado', r.encerrado,
    'liberacoes', (select count(*) from public.conf_liberacoes l where l.item_id = r.id),
    'recontagem', (select jsonb_build_object('id', x.id, 'colab', x.colab_nome, 'contado', x.fisico is not null, 'encerrado', x.encerrado,
        'fisico', case when x.sistema is not null then x.fisico end, 'sistema', x.sistema)
      from public.conf_itens x where x.ref_id = r.id order by x.id desc limit 1))
$$;

create or replace function public.conf_gestao(p_token uuid, p_semana date default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare eu public.colaboradores; seg date;
begin
  eu := public._sessao(p_token);
  if not public._ve_tudo(eu) then raise exception 'SEM_PERMISSAO'; end if;
  perform public._conf_gerar();
  seg := date_trunc('week', coalesce(p_semana, public._hoje()))::date;
  return jsonb_build_object('semana', seg, 'hoje', public._hoje(),
    'inicio', (select valor #>> '{}' from public.config where chave = 'conf_inicio'),
    'pendentes', coalesce((select jsonb_agg(public._conf_json(i) order by i.contado_em) from public.conf_itens i where i.fisico is not null and i.sistema is null), '[]'::jsonb),
    'itens', coalesce((select jsonb_agg(public._conf_json(i) order by i.colab_nome, i.descricao) from public.conf_itens i where i.semana = seg and i.encerrado is distinct from 'retirado'), '[]'::jsonb),
    'pessoas', case when eu.perfil = 'admin' then coalesce((select jsonb_agg(jsonb_build_object('id', c.id, 'nome', c.nome) order by c.nome)
      from public.colaboradores c where public._conf_conta(c)), '[]'::jsonb) end);
end $$;

-- salva o número do Softcom; se não bater, outra pessoa recebe o produto para contar de novo
create or replace function public.conf_sistema(p_token uuid, p_id bigint, p_sistema int)
returns jsonb language plpgsql security definer set search_path = public as $$
declare eu public.colaboradores; r public.conf_itens; outra public.colaboradores; hoje date := public._hoje(); pz date;
begin
  eu := public._sessao(p_token);
  if not public._ve_tudo(eu) then raise exception 'SEM_PERMISSAO'; end if;
  if p_sistema is null or p_sistema not between -99999 and 99999 then raise exception 'QTD_INVALIDA'; end if;
  select * into r from public.conf_itens where id = p_id for update;
  if not found then raise exception 'ITEM_NAO_ENCONTRADO'; end if;
  if r.fisico is null then raise exception 'CONTAGEM_PENDENTE'; end if;
  if r.sistema is not null then raise exception 'SISTEMA_PREENCHIDO'; end if;
  update public.conf_itens set sistema = p_sistema, sistema_por = eu.nome, sistema_em = now() where id = p_id returning * into r;
  if r.fisico <> r.sistema and r.origem <> 'recontagem'
     and not exists(select 1 from public.conf_itens where codigo = r.codigo and fisico is null and encerrado is null) then
    -- até quinta a recontagem é nesta semana; depois, passa para o sábado seguinte
    pz := date_trunc('week', hoje)::date + 5; if pz - hoje < 2 then pz := pz + 7; end if;
    select c.* into outra from public.colaboradores c
     where public._conf_conta(c) and c.id is distinct from r.colaborador_id
       and (not exists(select 1 from public.escala e where e.pessoa_id = c.pessoa_id and e.dia between hoje and pz)
            or exists(select 1 from public.escala e where e.pessoa_id = c.pessoa_id and e.dia between hoje and pz and not e.folga))
     order by (select count(*) from public.conf_itens x where x.colaborador_id = c.id and x.fisico is null and x.encerrado is null), random() limit 1;
    if outra.id is not null then
      insert into public.conf_itens(semana, prazo, origem, ref_id, colaborador_id, colab_nome, codigo, descricao, preco, criado_por)
      values (pz - 5, pz, 'recontagem', r.id, outra.id, outra.nome, r.codigo, r.descricao, r.preco, eu.id);
    end if;
  end if;
  return public._conf_json(r);
end $$;

create or replace function public.conf_motivo(p_token uuid, p_id bigint, p_motivo text, p_obs text)
returns void language plpgsql security definer set search_path = public as $$
begin
  if not public._ve_tudo(public._sessao(p_token)) then raise exception 'SEM_PERMISSAO'; end if;
  if p_motivo is not null and p_motivo not in ('avaria', 'provador', 'troca', 'nao_encontrado', 'cadastro', 'outro') then raise exception 'MOTIVO_INVALIDO'; end if;
  update public.conf_itens set motivo = p_motivo, obs = nullif(left(trim(coalesce(p_obs, '')), 300), '') where id = p_id and sistema is not null;
  if not found then raise exception 'ITEM_NAO_ENCONTRADO'; end if;
end $$;

-- lançaram errado: libera nova contagem e guarda os números antigos
create or replace function public.conf_liberar(p_token uuid, p_id bigint)
returns void language plpgsql security definer set search_path = public as $$
declare eu public.colaboradores; r public.conf_itens; hoje date := public._hoje(); pz date;
begin
  eu := public._sessao(p_token);
  if not public._ve_tudo(eu) then raise exception 'SEM_PERMISSAO'; end if;
  select * into r from public.conf_itens where id = p_id for update;
  if not found or r.fisico is null then raise exception 'ITEM_NAO_ENCONTRADO'; end if;
  if not exists(select 1 from public.colaboradores c where c.id = r.colaborador_id and public._conf_conta(c)) then raise exception 'PESSOA_INDISPONIVEL'; end if;
  if exists(select 1 from public.conf_itens where ref_id = p_id and fisico is not null) then raise exception 'JA_RECONTADO'; end if;
  update public.conf_itens set encerrado = 'retirado' where ref_id = p_id and fisico is null and encerrado is null;
  if exists(select 1 from public.conf_itens where codigo = r.codigo and fisico is null and encerrado is null) then raise exception 'PRODUTO_EM_LISTA'; end if;
  insert into public.conf_liberacoes(item_id, fisico, contado_em, sistema, sistema_por, por) values (r.id, r.fisico, r.contado_em, r.sistema, r.sistema_por, eu.nome);
  pz := greatest(r.prazo, date_trunc('week', hoje)::date + 5); if pz < hoje then pz := pz + 7; end if;
  update public.conf_itens set fisico = null, lido = false, contado_em = null, sistema = null, sistema_por = null, sistema_em = null,
    motivo = null, obs = null, encerrado = null, prazo = pz, semana = date_trunc('week', pz)::date where id = p_id;
end $$;

-- só administradoras: lista com produtos escolhidos para uma pessoa
create or replace function public.admin_conf_lista(p_token uuid, p_colab_id bigint, p_codigos text[], p_prazo date)
returns jsonb language plpgsql security definer set search_path = public as $$
declare eu public.colaboradores; c public.colaboradores; cod text; p public.produtos; dona text; n int := 0; ocup jsonb := '[]'::jsonb; hoje date := public._hoje();
begin
  eu := public._sessao(p_token, true);
  if coalesce(cardinality(p_codigos), 0) = 0 then raise exception 'LISTA_VAZIA'; end if;
  if cardinality(p_codigos) > 200 then raise exception 'LISTA_GRANDE'; end if;
  if p_prazo is null or p_prazo < hoje or p_prazo > hoje + 60 then raise exception 'PRAZO_INVALIDO'; end if;
  select * into c from public.colaboradores where id = p_colab_id;
  if not found or not public._conf_conta(c) then raise exception 'PESSOA_INDISPONIVEL'; end if;
  perform public._conf_gerar();
  perform pg_advisory_xact_lock(hashtext('conf_gerar'));
  for cod in select distinct unnest(p_codigos) loop
    select * into p from public.produtos where codigo = cod and ativo;
    if not found then continue; end if;
    select colab_nome into dona from public.conf_itens where codigo = cod and fisico is null and encerrado is null;
    if found then ocup := ocup || jsonb_build_object('codigo', cod, 'descricao', p.descricao, 'com', dona); continue; end if;
    insert into public.conf_itens(semana, prazo, origem, colaborador_id, colab_nome, codigo, descricao, preco, criado_por)
    values (date_trunc('week', p_prazo)::date, p_prazo, 'escolhida', c.id, c.nome, p.codigo, p.descricao, p.preco, eu.id);
    n := n + 1;
  end loop;
  return jsonb_build_object('criados', n, 'ocupados', ocup);
end $$;

-- só administradoras: tira da lista um produto que ainda não foi contado
create or replace function public.admin_conf_retirar(p_token uuid, p_id bigint)
returns void language plpgsql security definer set search_path = public as $$
begin
  perform public._sessao(p_token, true);
  update public.conf_itens set encerrado = 'retirado' where id = p_id and fisico is null and encerrado is null;
  if not found then raise exception 'ITEM_NAO_ENCONTRADO'; end if;
end $$;

revoke execute on function public._conf_conta(public.colaboradores), public._conf_gerar(), public._conf_json(public.conf_itens) from public, anon, authenticated;
revoke execute on function public.conf_resumo(uuid), public.conf_minha(uuid), public.conf_contar(uuid, bigint, int, boolean), public.conf_gestao(uuid, date),
  public.conf_sistema(uuid, bigint, int), public.conf_motivo(uuid, bigint, text, text), public.conf_liberar(uuid, bigint),
  public.admin_conf_lista(uuid, bigint, text[], date), public.admin_conf_retirar(uuid, bigint) from public, anon, authenticated;
grant execute on function public.conf_resumo(uuid), public.conf_minha(uuid), public.conf_contar(uuid, bigint, int, boolean), public.conf_gestao(uuid, date),
  public.conf_sistema(uuid, bigint, int), public.conf_motivo(uuid, bigint, text, text), public.conf_liberar(uuid, bigint),
  public.admin_conf_lista(uuid, bigint, text[], date), public.admin_conf_retirar(uuid, bigint) to anon, authenticated;
