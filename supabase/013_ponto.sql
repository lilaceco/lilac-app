-- Lilac&Co · Ponto (controle interno): local da loja + digital/rosto do celular cadastrado + escala
-- A digital e o rosto nunca saem do celular: ele só assina um desafio (WebAuthn) e o banco confere a assinatura.
-- Guardamos a distância até a loja e a precisão do GPS, nunca as coordenadas da colaboradora.
-- Quem bate: conta que não vê tudo (_ve_tudo). Gerente confere; só administradoras corrigem.
create table if not exists public.ponto_config (
  id            boolean primary key default true check (id),
  lat           double precision, lon double precision, precisao numeric(8,1),
  raio          int not null default 20 check (raio between 10 and 300),
  tolerancia    int not null default 10 check (tolerancia between 0 and 60),
  inicio        date,            -- vazio = ponto desligado
  participantes bigint[],        -- vazio = todas; na fase de teste, só as escolhidas
  origens       text[] not null default array['https://lilaceco.github.io'],
  gravado_por   text, gravado_em timestamptz
);
insert into public.ponto_config(id) values (true) on conflict do nothing;

create table if not exists public.ponto_aparelhos (
  id             bigint generated always as identity primary key,
  colaborador_id bigint not null references public.colaboradores(id) on delete cascade,
  cred_id        text not null unique,
  px             numeric not null, py numeric not null,   -- chave pública do celular
  nome           text not null,
  status         text not null default 'pendente' check (status in ('ativo', 'pendente', 'revogado')),
  criado_em      timestamptz not null default now(),
  decidido_por   text, decidido_em timestamptz, usado_em timestamptz
);
create unique index if not exists ponto_aparelhos_ativo_uq on public.ponto_aparelhos(colaborador_id) where status = 'ativo';

create table if not exists public.ponto_desafios (
  desafio        bytea primary key,
  colaborador_id bigint not null references public.colaboradores(id) on delete cascade,
  distancia      numeric(10,1) not null, precisao numeric(10,1) not null,
  expira_em      timestamptz not null default now() + interval '3 minutes'
);

create table if not exists public.ponto_batidas (
  id             bigint generated always as identity primary key,
  colaborador_id bigint references public.colaboradores(id) on delete set null,
  colab_nome     text not null,
  dia            date not null,
  tipo           text not null check (tipo in ('entrada', 'int_ini', 'int_fim', 'saida')),
  hora           time not null,
  origem         text not null check (origem in ('celular', 'pedido', 'correcao')),
  status         text not null default 'ok' check (status in ('ok', 'pendente', 'recusada', 'anulada')),
  motivo         text,
  distancia      numeric(10,1), precisao numeric(10,1),
  aparelho_id    bigint references public.ponto_aparelhos(id) on delete set null,
  decidido_por   text, decidido_em timestamptz,
  criado_em      timestamptz not null default now()
);
create unique index if not exists ponto_batidas_uq on public.ponto_batidas(colaborador_id, dia, tipo) where status in ('ok', 'pendente');
create index if not exists ponto_batidas_dia_idx on public.ponto_batidas(dia);

-- nenhuma correção apaga o horário original
create table if not exists public.ponto_ajustes (
  id        bigint generated always as identity primary key,
  batida_id bigint not null references public.ponto_batidas(id) on delete cascade,
  antes     time, depois time, motivo text not null, por text not null,
  em        timestamptz not null default now()
);
alter table public.ponto_config    enable row level security;
alter table public.ponto_aparelhos enable row level security;
alter table public.ponto_desafios  enable row level security;
alter table public.ponto_batidas   enable row level security;
alter table public.ponto_ajustes   enable row level security;
revoke all on public.ponto_config, public.ponto_aparelhos, public.ponto_desafios, public.ponto_batidas, public.ponto_ajustes from anon, authenticated;

-- ---------- conferência da assinatura do celular (ECDSA P-256 + SHA-256) ----------
create or replace function public._p256_num(b bytea) returns numeric language plpgsql immutable strict as $$
declare n numeric := 0; begin for i in 0..length(b) - 1 loop n := n * 256 + get_byte(b, i); end loop; return n; end $$;

create or replace function public._p256_inv(a numeric, m numeric) returns numeric language plpgsql immutable strict as $$
declare r0 numeric := m; r1 numeric := ((a % m) + m) % m; t0 numeric := 0; t1 numeric := 1; q numeric; x numeric;
begin
  while r1 <> 0 loop q := div(r0, r1); x := r0 - q * r1; r0 := r1; r1 := x; x := t0 - q * t1; t0 := t1; t1 := x; end loop;
  if r0 <> 1 then return null; end if;
  return ((t0 % m) + m) % m;
end $$;

create or replace function public._p256_na_curva(x numeric, y numeric) returns boolean language sql immutable strict as $$
  with k as (select public._p256_num('\xffffffff00000001000000000000000000000000ffffffffffffffffffffffff') p, public._p256_num('\x5ac635d8aa3a93e7b3ebbd55769886bc651d06b0cc53b0f63bce3c3e27d2604b') b)
  select x >= 0 and y >= 0 and x < p and y < p and (y * y - (((x * x) % p) * x - 3 * x + b)) % p = 0 from k
$$;

create or replace function public._p256_confere(msg bytea, sig bytea, qx numeric, qy numeric) returns boolean language plpgsql immutable strict as $$
declare
  p constant numeric := public._p256_num('\xffffffff00000001000000000000000000000000ffffffffffffffffffffffff');
  n constant numeric := public._p256_num('\xffffffff00000000ffffffffffffffffbce6faada7179e84f3b9cac2fc632551');
  gx constant numeric := public._p256_num('\x6b17d1f2e12c4247f8bce6e563a440f277037d812deb33a0f4a13945d898c296');
  gy constant numeric := public._p256_num('\x4fe342e2fe1a7f9b8ee7eb4a7c0f9e162bce33576b315ececbb6406837bf51f5');
  rl int; sl int; r numeric; s numeric; w numeric; u1 numeric; u2 numeric; sx numeric; sy numeric; l numeric;
  b1 int[]; b2 int[]; x numeric := 0; y numeric := 1; z numeric := 0; ax numeric; ay numeric;
  d numeric; g numeric; b numeric; a numeric; x3 numeric; h numeric; t numeric; h2 numeric; h3 numeric; v numeric; k int;
begin
  -- assinatura em DER: 30 len 02 len r 02 len s
  if length(sig) not between 8 and 72 or get_byte(sig, 0) <> 48 or get_byte(sig, 1) <> length(sig) - 2 or get_byte(sig, 2) <> 2 then return false; end if;
  rl := get_byte(sig, 3); if rl not between 1 and 33 or 6 + rl > length(sig) or get_byte(sig, 4 + rl) <> 2 then return false; end if;
  sl := get_byte(sig, 5 + rl); if sl not between 1 and 33 or 6 + rl + sl <> length(sig) then return false; end if;
  r := public._p256_num(substring(sig from 5 for rl)); s := public._p256_num(substring(sig from 7 + rl for sl));
  if r <= 0 or s <= 0 or r >= n or s >= n or not public._p256_na_curva(qx, qy) then return false; end if;
  w := public._p256_inv(s, n); u1 := (public._p256_num(sha256(msg)) * w) % n; u2 := (r * w) % n;
  -- soma G + Q, usada quando os dois bits são 1
  if qx = gx then return false; end if;
  l := ((qy - gy) * public._p256_inv(qx - gx, p)) % p; sx := (l * l - gx - qx) % p; sy := (l * (gx - sx) - gy) % p;
  for i in 1..256 loop b1[i] := (u1 % 2)::int; u1 := div(u1, 2); b2[i] := (u2 % 2)::int; u2 := div(u2, 2); end loop;
  for i in reverse 256..1 loop
    if z <> 0 then   -- dobra
      d := (z * z) % p; g := (y * y) % p; b := (x * g) % p; a := (3 * (x - d) * (x + d)) % p;
      x3 := (a * a - 8 * b) % p; z := (2 * y * z) % p; y := (a * (4 * b - x3) - 8 * g * g) % p; x := x3;
    end if;
    k := b1[i] + 2 * b2[i]; if k = 0 then continue; end if;
    if k = 1 then ax := gx; ay := gy; elsif k = 2 then ax := qx; ay := qy; else ax := sx; ay := sy; end if;
    if z = 0 then x := ax; y := ay; z := 1; continue; end if;
    d := (z * z) % p; h := (ax * d - x) % p; t := (ay * ((d * z) % p) - y) % p;
    if h = 0 then
      if t <> 0 then x := 0; y := 1; z := 0; continue; end if;
      d := (z * z) % p; g := (y * y) % p; b := (x * g) % p; a := (3 * (x - d) * (x + d)) % p;
      x3 := (a * a - 8 * b) % p; z := (2 * y * z) % p; y := (a * (4 * b - x3) - 8 * g * g) % p; x := x3; continue;
    end if;
    h2 := (h * h) % p; h3 := (h * h2) % p; v := (x * h2) % p;
    x3 := (t * t - h3 - 2 * v) % p; y := (t * (v - x3) - y * h3) % p; z := (z * h) % p; x := x3;
  end loop;
  if z = 0 then return false; end if;
  l := public._p256_inv(z, p); x := (((x * ((l * l) % p)) % p) + p) % p;
  return x % n = r;
end $$;

-- ---------- regras ----------
create or replace function public._ponto_bate(c public.colaboradores)
returns boolean language sql stable security definer set search_path = public as $$
  select c.ativo and c.aprovado and not public._ve_tudo(c) and exists(select 1 from public.ponto_config k
    where k.lat is not null and k.inicio <= public._hoje() and (k.participantes is null or c.id = any(k.participantes)))
$$;
create or replace function public._ponto_agora() returns time language sql stable as $$ select date_trunc('minute', now() at time zone 'America/Fortaleza')::time $$;
create or replace function public._ponto_ordem(p_tipo text) returns int language sql immutable as $$ select array_position(array['entrada', 'int_ini', 'int_fim', 'saida'], p_tipo) $$;

-- a batida precisa caber entre a anterior e a seguinte do mesmo dia
create or replace function public._ponto_cabe(p_colab bigint, p_dia date, p_tipo text, p_hora time, p_fora bigint default null)
returns void language plpgsql security definer set search_path = public as $$
begin
  if exists(select 1 from public.ponto_batidas b where b.colaborador_id = p_colab and b.dia = p_dia and b.status in ('ok', 'pendente') and b.id is distinct from p_fora
     and ((public._ponto_ordem(b.tipo) < public._ponto_ordem(p_tipo) and b.hora > p_hora) or (public._ponto_ordem(b.tipo) > public._ponto_ordem(p_tipo) and b.hora < p_hora)))
  then raise exception 'HORA_FORA_ORDEM'; end if;
end $$;

create or replace function public._ponto_batida_json(b public.ponto_batidas)
returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object('id', b.id, 'colab_id', b.colaborador_id, 'colab', b.colab_nome, 'dia', b.dia, 'tipo', b.tipo, 'hora', to_char(b.hora, 'HH24:MI'),
    'origem', b.origem, 'status', b.status, 'motivo', b.motivo, 'distancia', b.distancia, 'precisao', b.precisao, 'decidido_por', b.decidido_por,
    'ajustes', coalesce((select jsonb_agg(jsonb_build_object('antes', to_char(a.antes, 'HH24:MI'), 'depois', to_char(a.depois, 'HH24:MI'), 'motivo', a.motivo, 'por', a.por, 'em', a.em) order by a.id)
      from public.ponto_ajustes a where a.batida_id = b.id), '[]'::jsonb))
$$;
create or replace function public._ponto_escala(p_pessoa bigint, p_ini date, p_fim date)
returns jsonb language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_agg(jsonb_build_object('dia', e.dia, 'folga', e.folga, 'entrada', to_char(e.entrada, 'HH24:MI'), 'int_ini', to_char(e.int_ini, 'HH24:MI'),
    'int_fim', to_char(e.int_fim, 'HH24:MI'), 'saida', to_char(e.saida, 'HH24:MI')) order by e.dia), '[]'::jsonb) from public.escala e where e.pessoa_id = p_pessoa and e.dia between p_ini and p_fim
$$;

-- ---------- colaboradora: só o próprio ponto ----------
create or replace function public.ponto_meu(p_token uuid, p_periodo text default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare eu public.colaboradores; hoje date := public._hoje(); ini date; fim date; k public.ponto_config;
begin
  eu := public._sessao(p_token);
  select * into k from public.ponto_config;
  if not public._ponto_bate(eu) then
    return jsonb_build_object('bate', false, 've_tudo', public._ve_tudo(eu), 'pendentes', case when public._ve_tudo(eu) then
      (select count(*) from public.ponto_batidas where status = 'pendente') + (select count(*) from public.ponto_aparelhos where status = 'pendente') else 0 end);
  end if;
  if p_periodo is null or p_periodo !~ '^\d{4}-(0[1-9]|1[0-2])$' then p_periodo := to_char(hoje, 'YYYY-MM'); end if;
  ini := (p_periodo || '-01')::date; fim := (ini + interval '1 month')::date - 1;
  return jsonb_build_object('bate', true, 've_tudo', false, 'hoje', hoje, 'periodo', p_periodo, 'inicio', k.inicio, 'raio', k.raio, 'tolerancia', k.tolerancia,
    'aparelhos', coalesce((select jsonb_agg(jsonb_build_object('cred', a.cred_id, 'nome', a.nome, 'status', a.status) order by a.id desc)
      from public.ponto_aparelhos a where a.colaborador_id = eu.id and a.status <> 'revogado'), '[]'::jsonb),
    'escala', public._ponto_escala(eu.pessoa_id, least(ini, hoje), greatest(fim, hoje)),
    'batidas', coalesce((select jsonb_agg(public._ponto_batida_json(b) order by b.dia, b.hora) from public.ponto_batidas b
      where b.colaborador_id = eu.id and (b.dia between ini and fim or b.dia = hoje) and b.status <> 'anulada'), '[]'::jsonb));
end $$;

-- o primeiro celular vale na hora; trocar de celular depende da administradora
create or replace function public.ponto_aparelho_cadastrar(p_token uuid, p_cred text, p_x text, p_y text, p_nome text)
returns text language plpgsql security definer set search_path = public as $$
declare eu public.colaboradores; st text; x numeric; y numeric;
begin
  eu := public._sessao(p_token);
  if not public._ponto_bate(eu) then raise exception 'PONTO_DESLIGADO'; end if;
  if p_cred is null or p_x is null or p_y is null or p_cred !~ '^[A-Za-z0-9_-]+$' or length(p_cred) not between 16 and 1400 or p_x !~ '^[0-9a-f]{64}$' or p_y !~ '^[0-9a-f]{64}$' then raise exception 'APARELHO_INVALIDO'; end if;
  x := public._p256_num(decode(p_x, 'hex')); y := public._p256_num(decode(p_y, 'hex'));
  if not public._p256_na_curva(x, y) then raise exception 'APARELHO_INVALIDO'; end if;
  perform pg_advisory_xact_lock(hashtext('ponto_aparelho'), eu.id::int);
  st := case when exists(select 1 from public.ponto_aparelhos where colaborador_id = eu.id) then 'pendente' else 'ativo' end;
  update public.ponto_aparelhos set status = 'revogado', decidido_em = now() where colaborador_id = eu.id and status = 'pendente';
  insert into public.ponto_aparelhos(colaborador_id, cred_id, px, py, nome, status) values (eu.id, p_cred, x, y, left(coalesce(nullif(trim(p_nome), ''), 'Celular'), 60), st);
  return st;
exception when unique_violation then raise exception 'APARELHO_INVALIDO';
end $$;

-- confere o local e entrega um desafio de uso único para o celular assinar
create or replace function public.ponto_iniciar(p_token uuid, p_lat double precision, p_lon double precision, p_precisao double precision)
returns jsonb language plpgsql security definer set search_path = public as $$
declare eu public.colaboradores; k public.ponto_config; d double precision; ap public.ponto_aparelhos; ch bytea; sit text;
begin
  eu := public._sessao(p_token);
  if not public._ponto_bate(eu) then raise exception 'PONTO_DESLIGADO'; end if;
  if p_lat is null or p_lon is null or p_precisao is null or abs(p_lat) > 90 or abs(p_lon) > 180 or p_precisao < 0 then raise exception 'LOCAL_INVALIDO'; end if;
  select * into ap from public.ponto_aparelhos where colaborador_id = eu.id and status = 'ativo';
  if not found then raise exception 'APARELHO_NAO_CADASTRADO'; end if;
  select * into k from public.ponto_config;
  d := 12742000 * asin(least(1, sqrt(power(sin(radians(p_lat - k.lat) / 2), 2) + cos(radians(k.lat)) * cos(radians(p_lat)) * power(sin(radians(p_lon - k.lon) / 2), 2))));
  sit := case when p_precisao > 60 then 'sinal_fraco' when d > k.raio then 'longe' else 'ok' end;
  if sit = 'ok' then
    delete from public.ponto_desafios where colaborador_id = eu.id or expira_em < now();
    ch := uuid_send(gen_random_uuid()) || uuid_send(gen_random_uuid());
    insert into public.ponto_desafios(desafio, colaborador_id, distancia, precisao) values (ch, eu.id, d, p_precisao);
  end if;
  return jsonb_build_object('situacao', sit, 'distancia', round(least(d, 99999)::numeric), 'raio', k.raio, 'desafio', encode(ch, 'hex'), 'cred', ap.cred_id);
end $$;

create or replace function public.ponto_bater(p_token uuid, p_tipo text, p_cred text, p_auth text, p_cliente text, p_assinatura text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare eu public.colaboradores; k public.ponto_config; ap public.ponto_aparelhos; ds public.ponto_desafios; b public.ponto_batidas;
  au bytea; cl bytea; cj jsonb; ch text; agora time := public._ponto_agora(); hoje date := public._hoje();
begin
  eu := public._sessao(p_token);
  if not public._ponto_bate(eu) then raise exception 'PONTO_DESLIGADO'; end if;
  if public._ponto_ordem(p_tipo) is null then raise exception 'TIPO_INVALIDO'; end if;
  select * into ap from public.ponto_aparelhos where colaborador_id = eu.id and cred_id = p_cred and status = 'ativo';
  if not found then raise exception 'APARELHO_NAO_CADASTRADO'; end if;
  select * into k from public.ponto_config;
  begin
    au := decode(p_auth, 'hex'); cl := decode(p_cliente, 'hex'); cj := convert_from(cl, 'UTF8')::jsonb;
    ch := translate(cj->>'challenge', '-_', '+/'); ch := ch || repeat('=', (4 - length(ch) % 4) % 4);
    select * into ds from public.ponto_desafios where desafio = decode(ch, 'base64') and colaborador_id = eu.id for update;
  exception when others then raise exception 'ASSINATURA_INVALIDA'; end;
  if ds.desafio is null or ds.expira_em < now() then raise exception 'DESAFIO_VENCIDO'; end if;
  if cj->>'type' is distinct from 'webauthn.get' or not (coalesce(cj->>'origin', '') = any(k.origens)) or length(au) < 37
     or substring(au from 1 for 32) <> sha256(convert_to(regexp_replace(cj->>'origin', '^https?://([^:/]+).*$', '\1'), 'UTF8'))
     or (get_byte(au, 32) & 5) <> 5   -- presença e digital/rosto confirmados
     or not public._p256_confere(au || sha256(cl), decode(p_assinatura, 'hex'), ap.px, ap.py) then raise exception 'ASSINATURA_INVALIDA'; end if;
  delete from public.ponto_desafios where desafio = ds.desafio;
  if exists(select 1 from public.ponto_batidas where colaborador_id = eu.id and dia = hoje and tipo = p_tipo and status in ('ok', 'pendente')) then raise exception 'JA_BATIDO'; end if;
  if exists(select 1 from public.ponto_batidas where colaborador_id = eu.id and dia = hoje and origem = 'celular' and status = 'ok' and criado_em > now() - interval '3 minutes') then raise exception 'BATIDA_RECENTE'; end if;
  perform public._ponto_cabe(eu.id, hoje, p_tipo, agora);
  insert into public.ponto_batidas(colaborador_id, colab_nome, dia, tipo, hora, origem, distancia, precisao, aparelho_id)
  values (eu.id, eu.nome, hoje, p_tipo, agora, 'celular', ds.distancia, ds.precisao, ap.id) returning * into b;
  update public.ponto_aparelhos set usado_em = now() where id = ap.id;
  return public._ponto_batida_json(b);
exception when unique_violation then raise exception 'JA_BATIDO';
end $$;

-- sem GPS, sem digital ou esqueceu: vira pedido e só vale depois da administradora aprovar
create or replace function public.ponto_pedir(p_token uuid, p_dia date, p_tipo text, p_hora time, p_motivo text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare eu public.colaboradores; b public.ponto_batidas; hoje date := public._hoje(); h time := date_trunc('minute', p_hora::interval)::time;
begin
  eu := public._sessao(p_token);
  if not public._ponto_bate(eu) then raise exception 'PONTO_DESLIGADO'; end if;
  if public._ponto_ordem(p_tipo) is null then raise exception 'TIPO_INVALIDO'; end if;
  if length(trim(coalesce(p_motivo, ''))) < 3 then raise exception 'MOTIVO_OBRIGATORIO'; end if;
  if h is null or p_dia is null or p_dia > hoje or p_dia < hoje - 3 or p_dia < (select inicio from public.ponto_config) or (p_dia = hoje and h > public._ponto_agora()) then raise exception 'HORA_INVALIDA'; end if;
  if exists(select 1 from public.ponto_batidas where colaborador_id = eu.id and dia = p_dia and tipo = p_tipo and status in ('ok', 'pendente')) then raise exception 'JA_BATIDO'; end if;
  perform public._ponto_cabe(eu.id, p_dia, p_tipo, h);
  insert into public.ponto_batidas(colaborador_id, colab_nome, dia, tipo, hora, origem, status, motivo)
  values (eu.id, eu.nome, p_dia, p_tipo, h, 'pedido', 'pendente', left(trim(p_motivo), 200)) returning * into b;
  return public._ponto_batida_json(b);
exception when unique_violation then raise exception 'JA_BATIDO';
end $$;

-- ---------- gerente e administradoras ----------
create or replace function public.ponto_gestao(p_token uuid, p_periodo text default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare eu public.colaboradores; k public.ponto_config; hoje date := public._hoje(); ini date; fim date; adm boolean;
begin
  eu := public._sessao(p_token);
  if not public._ve_tudo(eu) then raise exception 'SEM_PERMISSAO'; end if;
  adm := eu.perfil = 'admin';
  if p_periodo is null or p_periodo !~ '^\d{4}-(0[1-9]|1[0-2])$' then p_periodo := to_char(hoje, 'YYYY-MM'); end if;
  ini := (p_periodo || '-01')::date; fim := (ini + interval '1 month')::date - 1;
  select * into k from public.ponto_config;
  return jsonb_build_object('periodo', p_periodo, 'hoje', hoje, 'agora', to_char(public._ponto_agora(), 'HH24:MI'),
    'config', jsonb_build_object('tem_local', k.lat is not null, 'raio', k.raio, 'tolerancia', k.tolerancia, 'inicio', k.inicio, 'participantes', k.participantes,
      'gravado_por', k.gravado_por, 'gravado_em', k.gravado_em, 'precisao', k.precisao, 'lat', case when adm then k.lat end, 'lon', case when adm then k.lon end),
    'pessoas', coalesce((select jsonb_agg(jsonb_build_object('id', c.id, 'nome', c.nome, 'na_escala', c.pessoa_id is not null,
        'bate', k.participantes is null or c.id = any(k.participantes), 'escala', public._ponto_escala(c.pessoa_id, ini, fim),
        'aparelho', (select jsonb_build_object('id', a.id, 'nome', a.nome, 'usado_em', a.usado_em) from public.ponto_aparelhos a where a.colaborador_id = c.id and a.status = 'ativo')) order by c.nome)
      from public.colaboradores c where c.aprovado and not public._ve_tudo(c)
        and (c.ativo or exists(select 1 from public.ponto_batidas b where b.colaborador_id = c.id and b.dia between ini and fim))), '[]'::jsonb),
    'batidas', coalesce((select jsonb_agg(public._ponto_batida_json(b) order by b.dia, b.hora) from public.ponto_batidas b where b.dia between ini and fim), '[]'::jsonb),
    'pedidos', coalesce((select jsonb_agg(public._ponto_batida_json(b) order by b.dia, b.hora) from public.ponto_batidas b where b.status = 'pendente'), '[]'::jsonb),
    'aparelhos', coalesce((select jsonb_agg(jsonb_build_object('id', a.id, 'colab', c.nome, 'nome', a.nome, 'em', a.criado_em) order by a.id)
      from public.ponto_aparelhos a join public.colaboradores c on c.id = a.colaborador_id where a.status = 'pendente'), '[]'::jsonb));
end $$;

create or replace function public.admin_ponto_local(p_token uuid, p_lat double precision, p_lon double precision, p_precisao double precision)
returns void language plpgsql security definer set search_path = public as $$
declare eu public.colaboradores;
begin
  eu := public._sessao(p_token, true);
  if p_lat is null or p_lon is null or p_precisao is null or abs(p_lat) > 90 or abs(p_lon) > 180 then raise exception 'LOCAL_INVALIDO'; end if;
  if p_precisao > 30 then raise exception 'SINAL_FRACO'; end if;
  update public.ponto_config set lat = p_lat, lon = p_lon, precisao = p_precisao, gravado_por = eu.nome, gravado_em = now() where id;
end $$;

create or replace function public.admin_ponto_regras(p_token uuid, p_raio int, p_tolerancia int, p_inicio date, p_participantes bigint[])
returns void language plpgsql security definer set search_path = public as $$
begin
  perform public._sessao(p_token, true);
  if p_raio is null or p_raio not between 10 and 300 or p_tolerancia is null or p_tolerancia not between 0 and 60 then raise exception 'REGRA_INVALIDA'; end if;
  if p_inicio is not null and (select lat from public.ponto_config) is null then raise exception 'SEM_LOCAL'; end if;
  if p_participantes is not null and cardinality(p_participantes) = 0 then raise exception 'SEM_PARTICIPANTES'; end if;
  update public.ponto_config set raio = p_raio, tolerancia = p_tolerancia, inicio = p_inicio, participantes = p_participantes where id;
end $$;

create or replace function public.admin_ponto_aparelho(p_token uuid, p_id bigint, p_aprovar boolean)
returns void language plpgsql security definer set search_path = public as $$
declare eu public.colaboradores; a public.ponto_aparelhos;
begin
  eu := public._sessao(p_token, true);
  select * into a from public.ponto_aparelhos where id = p_id and status <> 'revogado' for update;
  if not found then raise exception 'ITEM_NAO_ENCONTRADO'; end if;
  if p_aprovar then
    update public.ponto_aparelhos set status = 'revogado', decidido_por = eu.nome, decidido_em = now() where colaborador_id = a.colaborador_id and status = 'ativo' and id <> p_id;
  end if;
  update public.ponto_aparelhos set status = case when p_aprovar then 'ativo' else 'revogado' end, decidido_por = eu.nome, decidido_em = now() where id = p_id;
end $$;

create or replace function public.admin_ponto_decidir(p_token uuid, p_id bigint, p_aprovar boolean)
returns void language plpgsql security definer set search_path = public as $$
declare eu public.colaboradores;
begin
  eu := public._sessao(p_token, true);
  update public.ponto_batidas set status = case when p_aprovar then 'ok' else 'recusada' end, decidido_por = eu.nome, decidido_em = now() where id = p_id and status = 'pendente';
  if not found then raise exception 'ITEM_NAO_ENCONTRADO'; end if;
end $$;

-- corrige, lança ou anula (hora vazia) uma batida; o motivo e o horário original ficam guardados
create or replace function public.admin_ponto_corrigir(p_token uuid, p_colab_id bigint, p_dia date, p_tipo text, p_hora time, p_motivo text)
returns void language plpgsql security definer set search_path = public as $$
declare eu public.colaboradores; c public.colaboradores; b public.ponto_batidas; m text := left(trim(coalesce(p_motivo, '')), 200); h time := date_trunc('minute', p_hora::interval)::time;
begin
  eu := public._sessao(p_token, true);
  if length(m) < 3 then raise exception 'MOTIVO_OBRIGATORIO'; end if;
  if public._ponto_ordem(p_tipo) is null then raise exception 'TIPO_INVALIDO'; end if;
  if p_dia is null or p_dia > public._hoje() or (p_dia = public._hoje() and h > public._ponto_agora()) then raise exception 'HORA_INVALIDA'; end if;
  select * into c from public.colaboradores where id = p_colab_id;
  if not found or public._ve_tudo(c) then raise exception 'PESSOA_INDISPONIVEL'; end if;
  select * into b from public.ponto_batidas where colaborador_id = c.id and dia = p_dia and tipo = p_tipo and status in ('ok', 'pendente') for update;
  if h is null and b.id is null then raise exception 'ITEM_NAO_ENCONTRADO'; end if;
  if h is not null then perform public._ponto_cabe(c.id, p_dia, p_tipo, h, b.id); end if;
  if b.id is null then
    insert into public.ponto_batidas(colaborador_id, colab_nome, dia, tipo, hora, origem, motivo, decidido_por, decidido_em)
    values (c.id, c.nome, p_dia, p_tipo, h, 'correcao', m, eu.nome, now()) returning * into b;
    insert into public.ponto_ajustes(batida_id, antes, depois, motivo, por) values (b.id, null, h, m, eu.nome);
  else
    insert into public.ponto_ajustes(batida_id, antes, depois, motivo, por) values (b.id, b.hora, h, m, eu.nome);
    update public.ponto_batidas set hora = coalesce(h, hora), status = case when h is null then 'anulada' else 'ok' end, decidido_por = eu.nome, decidido_em = now() where id = b.id;
  end if;
end $$;

revoke execute on function public._p256_num(bytea), public._p256_inv(numeric, numeric), public._p256_na_curva(numeric, numeric), public._p256_confere(bytea, bytea, numeric, numeric),
  public._ponto_bate(public.colaboradores), public._ponto_agora(), public._ponto_ordem(text), public._ponto_cabe(bigint, date, text, time, bigint),
  public._ponto_batida_json(public.ponto_batidas), public._ponto_escala(bigint, date, date) from public, anon, authenticated;
revoke execute on function public.ponto_meu(uuid, text), public.ponto_aparelho_cadastrar(uuid, text, text, text, text), public.ponto_iniciar(uuid, double precision, double precision, double precision),
  public.ponto_bater(uuid, text, text, text, text, text), public.ponto_pedir(uuid, date, text, time, text), public.ponto_gestao(uuid, text),
  public.admin_ponto_local(uuid, double precision, double precision, double precision), public.admin_ponto_regras(uuid, int, int, date, bigint[]),
  public.admin_ponto_aparelho(uuid, bigint, boolean), public.admin_ponto_decidir(uuid, bigint, boolean), public.admin_ponto_corrigir(uuid, bigint, date, text, time, text) from public;
grant execute on function public.ponto_meu(uuid, text), public.ponto_aparelho_cadastrar(uuid, text, text, text, text), public.ponto_iniciar(uuid, double precision, double precision, double precision),
  public.ponto_bater(uuid, text, text, text, text, text), public.ponto_pedir(uuid, date, text, time, text), public.ponto_gestao(uuid, text),
  public.admin_ponto_local(uuid, double precision, double precision, double precision), public.admin_ponto_regras(uuid, int, int, date, bigint[]),
  public.admin_ponto_aparelho(uuid, bigint, boolean), public.admin_ponto_decidir(uuid, bigint, boolean), public.admin_ponto_corrigir(uuid, bigint, date, text, time, text) to anon, authenticated;
