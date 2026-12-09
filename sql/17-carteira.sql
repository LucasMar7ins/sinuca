-- Sinuca de Bar: carteira em reais (livro-caixa), mesas a dinheiro, saque, jogo responsável e Pix pronto para ligar.
-- Enquanto o Pix não estiver ligado, o saldo só entra por "crédito de teste" dado pelo dono no painel.
-- Rode inteiro no SQL Editor. Pode rodar de novo sem problema.

-- ===================== configuração =====================
create table if not exists public.config (chave text primary key, valor jsonb not null);
alter table public.config enable row level security;
revoke all on public.config from anon, authenticated;
insert into public.config (chave, valor) values ('dinheiro',
  '{"ligado": true, "teste": true, "taxa": 0.10, "saque_min": 2000, "saque_max_dia": 500000, "saque_max_dia_novo": 20000, "mesa_max_novo": 1000, "dias_novo": 7, "espera_deposito_h": 24, "espera_mudanca_h": 48, "mesmo_adversario_dia": 3, "pedir_duas_etapas": true}')
on conflict (chave) do nothing;

create or replace function public._cfg(k text) returns jsonb
language sql stable security definer set search_path = public as $$
  select coalesce((select valor->k from config where chave = 'dinheiro'), 'null'::jsonb);
$$;

-- ===================== livro-caixa =====================
-- Cada operação grava duas ou mais linhas com o mesmo "grupo" que somam zero.
-- Contas: jogador (saldo de cada um), mesa (pote em jogo), casa (taxa), saque (saque pedido), externo (Pix entrando/saindo).
create table if not exists public.lancamentos (
  id bigserial primary key,
  grupo uuid not null,
  criado timestamptz not null default now(),
  conta text not null check (conta in ('jogador','mesa','casa','saque','externo')),
  jogador uuid references auth.users (id) on delete restrict,
  tipo text not null check (tipo in ('deposito','deposito_teste','entrada_mesa','premio','taxa','devolucao','saque_pedido','saque_pago','saque_recusado','ajuste')),
  ref text,
  valor bigint not null check (valor <> 0),       -- em centavos; positivo entra na conta, negativo sai
  nota text
);
create index if not exists lanc_jog on public.lancamentos (jogador, criado desc) where jogador is not null;
create index if not exists lanc_grupo on public.lancamentos (grupo);
create index if not exists lanc_ref on public.lancamentos (ref);
alter table public.lancamentos enable row level security;
revoke all on public.lancamentos from anon, authenticated;

-- ninguém edita nem apaga lançamento (nem por engano no painel do Supabase)
create or replace function public._lanc_imutavel() returns trigger language plpgsql as $$
begin raise exception 'lançamentos não podem ser alterados nem apagados'; end $$;
drop trigger if exists lanc_sem_mudar on public.lancamentos;
create trigger lanc_sem_mudar before update or delete on public.lancamentos for each row execute function public._lanc_imutavel();

-- todo grupo precisa fechar em zero (conferido no fim da transação)
create or replace function public._lanc_fecha() returns trigger language plpgsql security definer set search_path = public as $$
declare s bigint;
begin
  select coalesce(sum(valor), 0) into s from lancamentos where grupo = new.grupo;
  if s <> 0 then raise exception 'lançamento desbalanceado (grupo %)', new.grupo; end if;
  return null;
end $$;
drop trigger if exists lanc_soma_zero on public.lancamentos;
create constraint trigger lanc_soma_zero after insert on public.lancamentos deferrable initially deferred
  for each row execute function public._lanc_fecha();

create or replace function public._saldo(j uuid) returns bigint
language sql stable security definer set search_path = public as $$
  select coalesce(sum(valor), 0)::bigint from lancamentos where conta = 'jogador' and jogador = j;
$$;

-- move dinheiro entre duas contas num grupo só; trava o jogador e confere saldo quando sai dele
create or replace function public._mover(de_conta text, de_jog uuid, para_conta text, para_jog uuid, v bigint, t text, r text, n text default null, g uuid default null)
returns uuid language plpgsql security definer set search_path = public as $$
declare gr uuid := coalesce(g, gen_random_uuid());
begin
  if v <= 0 then raise exception 'valor inválido'; end if;
  if de_conta = 'jogador' then
    perform pg_advisory_xact_lock(hashtextextended('carteira:' || de_jog::text, 0));
    if _saldo(de_jog) < v then raise exception 'saldo insuficiente'; end if;
  end if;
  insert into lancamentos (grupo, conta, jogador, tipo, ref, valor, nota) values
    (gr, de_conta, de_jog, t, r, -v, n),
    (gr, para_conta, para_jog, t, r, v, n);
  return gr;
end $$;

-- ===================== jogo responsável =====================
create table if not exists public.limites (
  jogador uuid primary key references auth.users (id) on delete cascade,
  dep_dia bigint, dep_mes bigint, mesa_max bigint,          -- em centavos; nulo = sem limite próprio
  pendente jsonb, pendente_em timestamptz,                  -- aumento de limite só vale 24 h depois
  pausa_ate timestamptz,
  autoexcluido_em timestamptz,
  alterado timestamptz not null default now()
);
alter table public.limites enable row level security;
revoke all on public.limites from anon, authenticated;

create or replace function public._limites(j uuid) returns limites
language plpgsql security definer set search_path = public as $$
declare l limites%rowtype;
begin
  select * into l from limites where jogador = j for update;
  if not found then insert into limites (jogador) values (j) returning * into l; end if;
  if l.pendente is not null and l.pendente_em <= now() then
    update limites set dep_dia = (l.pendente->>'dep_dia')::bigint, dep_mes = (l.pendente->>'dep_mes')::bigint,
           mesa_max = (l.pendente->>'mesa_max')::bigint, pendente = null, pendente_em = null, alterado = now()
     where jogador = j returning * into l;
  end if;
  return l;
end $$;

-- diminuir vale na hora; aumentar (ou tirar) só depois de 24 h
create or replace function public.definir_limites(dep_dia bigint, dep_mes bigint, mesa_max bigint) returns jsonb
language plpgsql security definer set search_path = public as $$
declare me uuid := auth.uid(); l limites%rowtype; sobe boolean;
begin
  if me is null then raise exception 'sem login'; end if;
  if coalesce(dep_dia,1) <= 0 or coalesce(dep_mes,1) <= 0 or coalesce(mesa_max,1) <= 0 then raise exception 'limite inválido'; end if;
  l := _limites(me);
  sobe := (l.dep_dia is not null and (dep_dia is null or dep_dia > l.dep_dia))
       or (l.dep_mes is not null and (dep_mes is null or dep_mes > l.dep_mes))
       or (l.mesa_max is not null and (mesa_max is null or mesa_max > l.mesa_max));
  if sobe then
    update limites set pendente = jsonb_build_object('dep_dia', definir_limites.dep_dia, 'dep_mes', definir_limites.dep_mes, 'mesa_max', definir_limites.mesa_max),
           pendente_em = now() + interval '24 hours', alterado = now() where jogador = me;
    return jsonb_build_object('ok', true, 'vale_em', now() + interval '24 hours');
  end if;
  update limites set dep_dia = definir_limites.dep_dia, dep_mes = definir_limites.dep_mes, mesa_max = definir_limites.mesa_max,
         pendente = null, pendente_em = null, alterado = now() where jogador = me;
  return jsonb_build_object('ok', true, 'vale_em', now());
end $$;

create or replace function public.pausar(dias integer) returns jsonb
language plpgsql security definer set search_path = public as $$
declare me uuid := auth.uid(); l limites%rowtype; ate timestamptz;
begin
  if me is null then raise exception 'sem login'; end if;
  if dias not in (1, 7, 30) then raise exception 'pausa inválida'; end if;
  l := _limites(me);
  ate := greatest(coalesce(l.pausa_ate, now()), now() + make_interval(days => dias));
  update limites set pausa_ate = ate, alterado = now() where jogador = me;
  return jsonb_build_object('pausa_ate', ate);
end $$;

create or replace function public.autoexcluir(confirmacao text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare me uuid := auth.uid();
begin
  if me is null then raise exception 'sem login'; end if;
  if upper(trim(confirmacao)) <> 'AUTOEXCLUIR' then raise exception 'confirmação inválida'; end if;
  perform _limites(me);
  update limites set autoexcluido_em = now(), alterado = now() where jogador = me;
  return jsonb_build_object('ok', true);
end $$;

-- ===================== eventos de segurança =====================
create table if not exists public.seg_eventos (
  id bigserial primary key,
  jogador uuid references auth.users (id) on delete cascade,
  tipo text not null,
  criado timestamptz not null default now(),
  dados jsonb
);
create index if not exists seg_jog on public.seg_eventos (jogador, criado desc);
alter table public.seg_eventos enable row level security;
revoke all on public.seg_eventos from anon, authenticated;

-- troca de senha, e-mail ou telefone trava saque por um tempo
create or replace function public._auth_mudou() returns trigger language plpgsql security definer set search_path = public as $$
begin
  if new.encrypted_password is distinct from old.encrypted_password then
    insert into public.seg_eventos (jogador, tipo) values (new.id, 'senha');
  end if;
  if new.email is distinct from old.email then
    insert into public.seg_eventos (jogador, tipo, dados) values (new.id, 'email', jsonb_build_object('antes', old.email));
  end if;
  if new.phone is distinct from old.phone then
    insert into public.seg_eventos (jogador, tipo) values (new.id, 'telefone');
  end if;
  return new;
end $$;
drop trigger if exists ao_mudar_conta on auth.users;
create trigger ao_mudar_conta after update on auth.users for each row execute function public._auth_mudou();

-- ===================== revisões (partida suspeita, conta marcada) =====================
create table if not exists public.revisoes (
  id bigserial primary key,
  jogador uuid not null references auth.users (id) on delete cascade,
  partida uuid,
  motivo text not null,
  dados jsonb,
  aberta boolean not null default true,
  criada timestamptz not null default now(),
  decisao text,
  decidida timestamptz
);
create index if not exists rev_abertas on public.revisoes (jogador) where aberta;
alter table public.revisoes enable row level security;
revoke all on public.revisoes from anon, authenticated;

-- ===================== mesas a dinheiro =====================
alter table public.partidas add column if not exists centavos integer not null default 0;
alter table public.partidas add column if not exists premio_cent integer;

-- mesas a dinheiro: r1, r2, r5, r10, r20, r50, r100 (valor da entrada em reais)
create or replace function public.valor_do_bar(bar text) returns integer language sql immutable as $$
  select case bar when 'r1' then 100 when 'r2' then 200 when 'r5' then 500 when 'r10' then 1000
                  when 'r20' then 2000 when 'r50' then 5000 when 'r100' then 10000 else 0 end;
$$;
create or replace function public.ficha_do_bar(bar text) returns integer language sql immutable as $$
  select case when bar in ('r1','r2','r5','r10','r20','r50','r100') then 0
              else (case bar when 'calcada' then 0 when 'boteco' then 10 when 'esquina' then 25 when 'centro' then 50 else null end) end;
$$;

-- tudo que precisa estar certo para sentar valendo dinheiro (avisa o motivo exato)
create or replace function public._pode_dinheiro(j uuid, cent integer) returns void
language plpgsql security definer set search_path = public as $$
declare l limites%rowtype; criado timestamptz; perdeu bigint;
begin
  if coalesce((_cfg('ligado'))::boolean, false) is not true then raise exception 'Mesas a dinheiro ainda estão fechadas.'; end if;
  if not exists (select 1 from cadastros where jogador = j) then raise exception 'Complete seu cadastro (CPF, nascimento e celular) para jogar valendo.'; end if;
  l := _limites(j);
  if l.autoexcluido_em is not null then raise exception 'Sua conta está autoexcluída das mesas a dinheiro.'; end if;
  if l.pausa_ate is not null and l.pausa_ate > now() then raise exception 'Você está em pausa até %.', to_char(l.pausa_ate at time zone 'America/Sao_Paulo', 'DD/MM HH24:MI'); end if;
  if l.mesa_max is not null and cent > l.mesa_max then raise exception 'Essa mesa passa do seu limite de entrada.'; end if;
  if exists (select 1 from revisoes where jogador = j and aberta and motivo like 'bloqueio%') then raise exception 'Sua conta está em revisão. Fale com o suporte.'; end if;
  select created_at into criado from auth.users where id = j;
  if criado > now() - make_interval(days => (_cfg('dias_novo'))::int) and cent > (_cfg('mesa_max_novo'))::int then
    raise exception 'Conta nova joga em mesas de até R$ %,00 na primeira semana.', ((_cfg('mesa_max_novo'))::int / 100);
  end if;
  if _saldo(j) < cent then raise exception 'saldo insuficiente'; end if;
end $$;

-- mesmo par de jogadores: no máximo N partidas valendo por dia
create or replace function public._par_estourou(a uuid, b uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select count(*) >= (_cfg('mesmo_adversario_dia'))::int from partidas
   where centavos > 0 and status in ('fim','jogando') and iniciada_em > now() - interval '24 hours'
     and ((j1 = a and j2 = b) or (j1 = b and j2 = a));
$$;

create or replace function public._comecar(pid uuid, me uuid, ap text, pat text) returns partidas
language plpgsql security definer set search_path = public as $$
declare m partidas%rowtype; s1 int; s2 int;
begin
  select * into m from partidas where id = pid for update;
  if m.centavos > 0 then
    if _mesma_origem(m.j1, me) or _par_estourou(m.j1, me) then return null; end if;
    perform _pode_dinheiro(me, m.centavos);
    begin
      perform _pode_dinheiro(m.j1, m.centavos);
    exception when others then
      update partidas set status = 'cancelada', terminada_em = now() where id = pid;
      return null;
    end;
    perform _mover('jogador', m.j1, 'mesa', null, m.centavos, 'entrada_mesa', pid::text);
    perform _mover('jogador', me, 'mesa', null, m.centavos, 'entrada_mesa', pid::text);
  elsif m.ficha > 0 then
    if _mesma_origem(m.j1, me) then return null; end if;
    select saldo into s1 from perfis where id = m.j1 for update;
    select saldo into s2 from perfis where id = me for update;
    if s2 < m.ficha then raise exception 'saldo insuficiente'; end if;
    if s1 < m.ficha then
      update partidas set status = 'cancelada', terminada_em = now() where id = pid;
      return null;
    end if;
    update perfis set saldo = saldo - m.ficha where id in (m.j1, me);
  end if;
  update partidas set j2 = me, apelido2 = ap, patente2 = pat, status = 'jogando',
         iniciada_em = now(), sinal1 = now(), sinal2 = now()
   where id = pid returning * into m;
  return m;
end $$;

create or replace function public._cancelar(pid uuid) returns void language plpgsql security definer set search_path = public as $$
declare m partidas%rowtype;
begin
  select * into m from partidas where id = pid for update;
  if not found or m.status in ('fim','cancelada') then return; end if;
  if m.status = 'jogando' and m.centavos > 0 then
    perform _mover('mesa', null, 'jogador', m.j1, m.centavos, 'devolucao', pid::text);
    perform _mover('mesa', null, 'jogador', m.j2, m.centavos, 'devolucao', pid::text);
  elsif m.status = 'jogando' and m.ficha > 0 then
    update perfis set saldo = saldo + m.ficha where id in (m.j1, m.j2);
  end if;
  update partidas set status = 'cancelada', terminada_em = now() where id = pid;
end $$;

create or replace function public._pagar(pid uuid, v smallint) returns void language plpgsql security definer set search_path = public as $$
declare m partidas%rowtype; ganhador uuid; perdedor uuid; valor int := 0; c jsonb; usado int; pote bigint; taxa bigint;
begin
  select * into m from partidas where id = pid for update;
  if not found or m.status <> 'jogando' then return; end if;
  ganhador := case when v = 0 then m.j1 else m.j2 end;
  perdedor := case when v = 0 then m.j2 else m.j1 end;
  if m.centavos > 0 then
    pote := m.centavos * 2;
    taxa := round(pote * coalesce((_cfg('taxa'))::numeric, 0.10));
    perform _mover('mesa', null, 'jogador', ganhador, pote - taxa, 'premio', pid::text);
    if taxa > 0 then perform _mover('mesa', null, 'casa', null, taxa, 'taxa', pid::text); end if;
    update partidas set status = 'fim', vencedor = v, premio = 0, premio_cent = pote - taxa, pedido = null, terminada_em = now() where id = pid;
    -- partida que o fiscal marcou: o prêmio fica segurado para revisão
    if m.suspeita is not null then
      insert into revisoes (jogador, partida, motivo, dados) values (ganhador, pid, 'fiscal', jsonb_build_object('quem_avisou', m.suspeita));
    end if;
  else
    if m.ficha > 0 then
      valor := m.ficha * 2 - (m.ficha * 2) / 10;
    else
      select _ctl_dia(ctl) into c from perfis where id = ganhador for update;
      usado := coalesce((c->>'calcada')::int, 0);
      if usado + 5 <= 100 then
        valor := 5;
        update perfis set ctl = c || jsonb_build_object('calcada', usado + 5) where id = ganhador;
      end if;
    end if;
    if valor > 0 then update perfis set saldo = saldo + valor where id = ganhador; end if;
    update partidas set status = 'fim', vencedor = v, premio = valor, pedido = null, terminada_em = now() where id = pid;
  end if;
  perform _dar_xp(ganhador, 40);
  perform _hist(ganhador, 'net', 1, 1, 0);
  perform _dar_giz(ganhador, 30);
  if perdedor is not null then
    perform _dar_xp(perdedor, 10);
    perform _hist(perdedor, 'net', 1, 0, 0);
    perform _dar_giz(perdedor, 15);
  end if;
  perform _ranquear(pid);
end $$;

create or replace function public.sentar(bar text, patente text default null, nova boolean default false)
returns partidas language plpgsql security definer set search_path = public as $$
declare me uuid := auth.uid(); f int := ficha_do_bar(bar); cent int := valor_do_bar(bar); ap text; sal int; m partidas%rowtype; r record; minha int;
begin
  if me is null then raise exception 'sem login'; end if;
  if f is null then raise exception 'bar inválido'; end if;
  perform _limpar();
  m := minha_partida();
  if m.id is not null then return m; end if;
  select apelido, saldo into ap, sal from perfis where id = me;
  if cent > 0 then perform _pode_dinheiro(me, cent);
  elsif sal < f then raise exception 'saldo insuficiente'; end if;
  select coalesce((select moral from ranking where semana = _semana() and jogador = me), 1000) into minha;
  if not nova then
    for r in select p.id from partidas p
              left join ranking rk on rk.semana = _semana() and rk.jogador = p.j1
              where p.bar = sentar.bar and p.status = 'esperando' and p.j1 <> me and not p.privada
                and p.sinal1 > now() - interval '30 seconds'
              order by case when p.criada_em < now() - interval '60 seconds' then 0 else abs(coalesce(rk.moral, 1000) - minha) / 100 end, p.criada_em
              for update of p skip locked loop
      m := _comecar(r.id, me, ap, patente);
      if m.id is not null then return m; end if;
    end loop;
  end if;
  insert into partidas (bar, ficha, centavos, j1, apelido1, patente1) values (bar, f, cent, me, ap, patente) returning * into m;
  return m;
end $$;

create or replace function public.abrir_particular(bar text, patente text default null)
returns partidas language plpgsql security definer set search_path = public as $$
declare me uuid := auth.uid(); f int := ficha_do_bar(bar); ap text; sal int; m partidas%rowtype; cod text; letras text := 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789'; i int;
begin
  if me is null then raise exception 'sem login'; end if;
  if f is null then raise exception 'bar inválido'; end if;
  if valor_do_bar(bar) > 0 then raise exception 'Mesa a dinheiro não tem mesa particular. Sente pela fila do salão.'; end if;
  perform _limpar();
  m := minha_partida();
  if m.id is not null then return m; end if;
  select apelido, saldo into ap, sal from perfis where id = me;
  if sal < f then raise exception 'saldo insuficiente'; end if;
  loop
    cod := '';
    for i in 1..5 loop cod := cod || substr(letras, 1 + floor(random() * length(letras))::int, 1); end loop;
    exit when not exists (select 1 from partidas where codigo = cod and status = 'esperando');
  end loop;
  insert into partidas (bar, ficha, j1, apelido1, patente1, privada, codigo)
  values (bar, f, me, ap, patente, true, cod) returning * into m;
  return m;
end $$;

create or replace function public.entrar(pid uuid, patente text default null)
returns partidas language plpgsql security definer set search_path = public as $$
declare me uuid := auth.uid(); m partidas%rowtype; ap text;
begin
  if me is null then raise exception 'sem login'; end if;
  perform _limpar();
  m := minha_partida();
  if m.id is not null then raise exception 'você já está numa mesa'; end if;
  select * into m from partidas where id = pid for update;
  if not found or m.status <> 'esperando' or m.j1 = me then raise exception 'mesa não está mais livre'; end if;
  if (m.ficha > 0 or m.centavos > 0) and _mesma_origem(m.j1, me) then raise exception 'Vocês estão no mesmo aparelho ou rede. Valendo ficha não pode; joguem na Mesa da Calçada.'; end if;
  if m.centavos > 0 and _par_estourou(m.j1, me) then raise exception 'Vocês já jogaram o máximo de partidas valendo hoje um contra o outro.'; end if;
  select apelido into ap from perfis where id = me;
  m := _comecar(pid, me, ap, patente);
  if m.id is null then raise exception 'mesa não está mais livre'; end if;
  return m;
end $$;

create or replace function public.revanche(pid uuid)
returns partidas language plpgsql security definer set search_path = public as $$
declare me uuid := auth.uid(); m partidas%rowtype; n partidas%rowtype; eu smallint; s1 int; s2 int;
begin
  select * into m from partidas where id = pid for update;
  if not found or (m.j1 <> me and m.j2 is distinct from me) then raise exception 'mesa inválida'; end if;
  if m.centavos > 0 then raise exception 'Na mesa a dinheiro a revanche é pela fila: sente de novo na mesma mesa.'; end if;
  if m.revanche is not null then select * into n from partidas where id = m.revanche; return n; end if;
  if m.status <> 'fim' or m.terminada_em < now() - interval '5 minutes' then raise exception 'revanche expirou'; end if;
  if exists (select 1 from partidas where (j1 = me or j2 = me) and status in ('esperando','jogando')) then raise exception 'você já está numa mesa'; end if;
  eu := case when m.j1 = me then 0 else 1 end;
  if m.rev_pedido is null or m.rev_pedido = eu then
    update partidas set rev_pedido = eu where id = pid returning * into m;
    return m;
  end if;
  if m.ficha > 0 then
    select saldo into s1 from perfis where id = m.j1 for update;
    select saldo into s2 from perfis where id = m.j2 for update;
    if s1 < m.ficha or s2 < m.ficha then raise exception 'saldo insuficiente'; end if;
    update perfis set saldo = saldo - m.ficha where id in (m.j1, m.j2);
  end if;
  insert into partidas (bar, ficha, j1, j2, apelido1, apelido2, patente1, patente2, privada, status, iniciada_em, sinal1, sinal2)
  values (m.bar, m.ficha, m.j2, m.j1, m.apelido2, m.apelido1, m.patente2, m.patente1, true, 'jogando', now(), now(), now())
  returning * into n;
  update partidas set revanche = n.id where id = pid;
  return n;
end $$;

-- ===================== saque =====================
create table if not exists public.saques (
  id bigserial primary key,
  jogador uuid not null references auth.users (id) on delete restrict,
  valor bigint not null check (valor > 0),
  cpf text not null,
  status text not null default 'pendente' check (status in ('pendente','pago','recusado')),
  criado timestamptz not null default now(),
  decidido timestamptz,
  motivo text,
  teste boolean not null default false
);
create index if not exists saques_pend on public.saques (status, criado) where status = 'pendente';
alter table public.saques enable row level security;
revoke all on public.saques from anon, authenticated;

-- quanto dá para sacar agora (o saldo menos o que entrou por Pix nas últimas horas)
create or replace function public._disponivel(j uuid) returns bigint
language sql stable security definer set search_path = public as $$
  select greatest(0, _saldo(j) - coalesce((select sum(valor) from lancamentos
     where conta = 'jogador' and jogador = j and tipo = 'deposito'
       and criado > now() - make_interval(hours => (_cfg('espera_deposito_h'))::int)), 0))::bigint;
$$;

-- dinheiro escrito do jeito brasileiro: R$ 1.234,56
create or replace function public._reais(c bigint) returns text language sql immutable set search_path = public as $$
  select 'R$ ' || replace(replace(replace(to_char(c / 100.0, 'FM999G999G990D00'), ',', '#'), '.', ','), '#', '.');
$$;

create or replace function public.pedir_saque(valor bigint) returns jsonb
language plpgsql security definer set search_path = public as $$
declare me uuid := auth.uid(); c cadastros%rowtype; conta_criada timestamptz; hoje bigint; lim bigint; s saques%rowtype; ult timestamptz;
begin
  if me is null then raise exception 'sem login'; end if;
  perform pg_advisory_xact_lock(hashtextextended('carteira:' || me::text, 0));
  select * into c from cadastros where jogador = me;
  if not found then raise exception 'Complete seu cadastro (CPF, nascimento e celular) para sacar.'; end if;
  if coalesce((_cfg('pedir_duas_etapas'))::boolean, true) and coalesce(auth.jwt()->>'aal', 'aal1') <> 'aal2' then
    raise exception 'duas etapas: confirme com o código do aplicativo autenticador para sacar.';
  end if;
  if valor < (_cfg('saque_min'))::bigint then raise exception 'O saque mínimo é R$ %,00.', ((_cfg('saque_min'))::bigint / 100); end if;
  if exists (select 1 from revisoes where jogador = me and aberta) then raise exception 'Seu saque está segurado: uma partida sua está em revisão. Fale com o suporte.'; end if;
  select max(criado) into ult from seg_eventos where jogador = me and tipo in ('senha','email','telefone');
  if ult is not null and ult > now() - make_interval(hours => (_cfg('espera_mudanca_h'))::int) then
    raise exception 'Por segurança, saques ficam travados por % h depois de trocar senha, e-mail ou telefone. Libera em %.',
      (_cfg('espera_mudanca_h'))::int, to_char((ult + make_interval(hours => (_cfg('espera_mudanca_h'))::int)) at time zone 'America/Sao_Paulo', 'DD/MM HH24:MI');
  end if;
  if valor > _disponivel(me) then
    if valor <= _saldo(me) then raise exception 'Parte do seu saldo é depósito recente e só pode ser sacada % h depois de entrar.', (_cfg('espera_deposito_h'))::int; end if;
    raise exception 'saldo insuficiente';
  end if;
  select created_at into conta_criada from auth.users where id = me;
  lim := case when conta_criada > now() - make_interval(days => (_cfg('dias_novo'))::int) then (_cfg('saque_max_dia_novo'))::bigint else (_cfg('saque_max_dia'))::bigint end;
  select coalesce(sum(saques.valor), 0) into hoje from saques where jogador = me and status <> 'recusado' and criado > now() - interval '24 hours';
  if hoje + valor > lim then raise exception 'Passa do limite de saque de 24 h (%).', _reais(lim); end if;
  insert into saques (jogador, valor, cpf, teste) values (me, valor, c.cpf, coalesce((_cfg('teste'))::boolean, true)) returning * into s;
  perform _mover('jogador', me, 'saque', me, valor, 'saque_pedido', 'saque:' || s.id);
  insert into seg_eventos (jogador, tipo, dados) values (me, 'saque_pedido', jsonb_build_object('id', s.id, 'valor', valor));
  return jsonb_build_object('id', s.id, 'status', s.status);
end $$;

-- ===================== Pix (pronto para ligar; só o servidor chama) =====================
create table if not exists public.pix_eventos (
  id text primary key,                 -- identificador único do Pix (endToEndId); o mesmo Pix nunca credita duas vezes
  recebido timestamptz not null default now(),
  jogador uuid,
  valor bigint,
  cpf_pagador text,
  situacao text not null,              -- creditado, devolver (CPF diferente, limite, conta bloqueada)
  dados jsonb
);
alter table public.pix_eventos enable row level security;
revoke all on public.pix_eventos from anon, authenticated;

-- o site pergunta antes de gerar a cobrança: dá para depositar esse valor?
create or replace function public.deposito_permitido(valor bigint) returns jsonb
language plpgsql security definer set search_path = public as $$
declare me uuid := auth.uid(); l limites%rowtype; dia bigint; mes bigint;
begin
  if me is null then raise exception 'sem login'; end if;
  if not exists (select 1 from cadastros where jogador = me) then raise exception 'Complete seu cadastro para depositar.'; end if;
  if valor < 1000 then raise exception 'O depósito mínimo é R$ 10,00.'; end if;
  l := _limites(me);
  if l.autoexcluido_em is not null then raise exception 'Sua conta está autoexcluída das mesas a dinheiro.'; end if;
  if l.pausa_ate is not null and l.pausa_ate > now() then raise exception 'Você está em pausa até %.', to_char(l.pausa_ate at time zone 'America/Sao_Paulo', 'DD/MM HH24:MI'); end if;
  select coalesce(sum(lancamentos.valor) filter (where criado > now() - interval '24 hours'), 0),
         coalesce(sum(lancamentos.valor) filter (where criado > now() - interval '30 days'), 0)
    into dia, mes from lancamentos where conta = 'jogador' and jogador = me and tipo = 'deposito';
  if l.dep_dia is not null and dia + valor > l.dep_dia then raise exception 'Passa do seu limite de depósito por dia.'; end if;
  if l.dep_mes is not null and mes + valor > l.dep_mes then raise exception 'Passa do seu limite de depósito por mês.'; end if;
  return jsonb_build_object('ok', true);
end $$;

-- chamado pelo servidor quando o provedor avisa que o Pix caiu (nunca pelo navegador)
create or replace function public.creditar_pix(e2e text, jogador uuid, valor bigint, cpf_pagador text, dados jsonb default null) returns text
language plpgsql security definer set search_path = public as $$
declare c cadastros%rowtype; sit text := 'creditado'; l limites%rowtype;
begin
  if exists (select 1 from pix_eventos where id = e2e) then return 'repetido'; end if;
  select * into c from cadastros where cadastros.jogador = creditar_pix.jogador;
  if not found or regexp_replace(coalesce(cpf_pagador,''), '\D', '', 'g') <> c.cpf then sit := 'devolver';
  else
    l := _limites(creditar_pix.jogador);
    if l.autoexcluido_em is not null or (l.pausa_ate is not null and l.pausa_ate > now()) then sit := 'devolver'; end if;
  end if;
  insert into pix_eventos (id, jogador, valor, cpf_pagador, situacao, dados) values (e2e, creditar_pix.jogador, valor, cpf_pagador, sit, dados);
  if sit = 'creditado' then perform _mover('externo', null, 'jogador', creditar_pix.jogador, valor, 'deposito', 'pix:' || e2e); end if;
  return sit;
end $$;

-- ===================== o que o jogador vê =====================
create or replace function public.minha_carteira() returns jsonb
language plpgsql security definer set search_path = public as $$
declare me uuid := auth.uid(); l limites%rowtype; ext jsonb; sq jsonb;
begin
  if me is null then raise exception 'sem login'; end if;
  l := _limites(me);
  select coalesce(jsonb_agg(x order by x.criado desc), '[]'::jsonb) into ext from (
    select criado, tipo, valor, ref from lancamentos where conta = 'jogador' and jogador = me order by criado desc limit 60) x;
  select coalesce(jsonb_agg(y order by y.criado desc), '[]'::jsonb) into sq from (
    select id, valor, status, criado, decidido, motivo from saques where jogador = me order by criado desc limit 10) y;
  return jsonb_build_object(
    'saldo', _saldo(me), 'disponivel', _disponivel(me),
    'em_saque', coalesce((select sum(valor) from saques where jogador = me and status = 'pendente'), 0),
    'extrato', ext, 'saques', sq,
    'limites', jsonb_build_object('dep_dia', l.dep_dia, 'dep_mes', l.dep_mes, 'mesa_max', l.mesa_max, 'pendente', l.pendente, 'pendente_em', l.pendente_em,
                                  'pausa_ate', l.pausa_ate, 'autoexcluido', l.autoexcluido_em is not null),
    'cadastro', exists (select 1 from cadastros where jogador = me),
    'em_revisao', exists (select 1 from revisoes where jogador = me and aberta),
    'teste', coalesce((_cfg('teste'))::boolean, true), 'ligado', coalesce((_cfg('ligado'))::boolean, false),
    'pix', false);
end $$;

-- ===================== painel do dono =====================
create or replace function public.admin_credito_teste(apelido text, valor bigint) returns jsonb
language plpgsql security definer set search_path = public as $$
declare j uuid;
begin
  if not _eh_admin() then raise exception 'só o dono do bar'; end if;
  if coalesce((_cfg('teste'))::boolean, true) is not true then raise exception 'crédito de teste só no modo teste'; end if;
  if valor <= 0 or valor > 100000 then raise exception 'valor de teste entre R$ 0,01 e R$ 1.000,00'; end if;
  select id into j from perfis where lower(perfis.apelido) = lower(trim(admin_credito_teste.apelido));
  if j is null then raise exception 'apelido não encontrado'; end if;
  perform _mover('externo', null, 'jogador', j, valor, 'deposito_teste', 'teste', 'crédito de teste pelo painel');
  insert into seg_eventos (jogador, tipo, dados) values (auth.uid(), 'admin_credito_teste', jsonb_build_object('para', j, 'valor', valor));
  return jsonb_build_object('saldo', _saldo(j));
end $$;

create or replace function public.admin_saques() returns jsonb
language plpgsql security definer set search_path = public stable as $$
begin
  if not _eh_admin() then raise exception 'só o dono do bar'; end if;
  return coalesce((select jsonb_agg(jsonb_build_object('id', s.id, 'apelido', p.apelido, 'valor', s.valor, 'cpf', '***.' || substr(s.cpf,4,3) || '.***-' || right(s.cpf,2),
      'criado', s.criado, 'teste', s.teste, 'revisao', exists (select 1 from revisoes r where r.jogador = s.jogador and r.aberta)) order by s.criado)
    from saques s join perfis p on p.id = s.jogador where s.status = 'pendente'), '[]'::jsonb);
end $$;

create or replace function public.admin_decidir_saque(id bigint, pagar boolean, motivo text default null) returns jsonb
language plpgsql security definer set search_path = public as $$
declare s saques%rowtype;
begin
  if not _eh_admin() then raise exception 'só o dono do bar'; end if;
  select * into s from saques where saques.id = admin_decidir_saque.id for update;
  if not found or s.status <> 'pendente' then raise exception 'saque não está pendente'; end if;
  if pagar then
    if not s.teste then raise exception 'saque real é pago pelo provedor de Pix, não pelo painel'; end if;
    perform _mover('saque', s.jogador, 'externo', null, s.valor, 'saque_pago', 'saque:' || s.id, 'pago em modo teste');
    update saques set status = 'pago', decidido = now(), motivo = admin_decidir_saque.motivo where saques.id = s.id;
  else
    perform _mover('saque', s.jogador, 'jogador', s.jogador, s.valor, 'saque_recusado', 'saque:' || s.id, motivo);
    update saques set status = 'recusado', decidido = now(), motivo = coalesce(admin_decidir_saque.motivo, 'recusado') where saques.id = s.id;
  end if;
  insert into seg_eventos (jogador, tipo, dados) values (auth.uid(), 'admin_saque', jsonb_build_object('saque', s.id, 'pagar', pagar));
  return jsonb_build_object('ok', true);
end $$;

-- conferência do caixa: tudo tem que bater
create or replace function public.admin_conferencia() returns jsonb
language plpgsql security definer set search_path = public stable as $$
declare r jsonb; desb int; mesas_ruins int; saque_ruim int;
begin
  if not _eh_admin() then raise exception 'só o dono do bar'; end if;
  select count(*) into desb from (select grupo from lancamentos group by grupo having sum(valor) <> 0) x;
  -- partida encerrada não pode deixar dinheiro preso na mesa
  select count(*) into mesas_ruins from (
    select l.ref from lancamentos l join partidas p on p.id::text = l.ref
     where l.conta = 'mesa' and p.status in ('fim','cancelada') group by l.ref having sum(l.valor) <> 0) y;
  -- dinheiro na conta "saque" tem que ser igual aos saques pendentes
  select case when coalesce((select sum(valor) from lancamentos where conta = 'saque'), 0)
                 = coalesce((select sum(valor) from saques where status = 'pendente'), 0) then 0 else 1 end into saque_ruim;
  r := jsonb_build_object(
    'jogadores', coalesce((select sum(valor) from lancamentos where conta = 'jogador'), 0),
    'em_mesa', coalesce((select sum(valor) from lancamentos where conta = 'mesa'), 0),
    'casa', coalesce((select sum(valor) from lancamentos where conta = 'casa'), 0),
    'saques_pendentes', coalesce((select sum(valor) from lancamentos where conta = 'saque'), 0),
    'externo', coalesce((select sum(valor) from lancamentos where conta = 'externo'), 0),
    'grupos_desbalanceados', desb, 'mesas_com_dinheiro_preso', mesas_ruins, 'saque_nao_bate', saque_ruim,
    'ok', desb = 0 and mesas_ruins = 0 and saque_ruim = 0);
  return r;
end $$;

create or replace function public.admin_revisoes() returns jsonb
language plpgsql security definer set search_path = public stable as $$
begin
  if not _eh_admin() then raise exception 'só o dono do bar'; end if;
  return coalesce((select jsonb_agg(jsonb_build_object('id', r.id, 'apelido', p.apelido, 'partida', r.partida, 'motivo', r.motivo, 'dados', r.dados, 'criada', r.criada) order by r.criada)
    from revisoes r join perfis p on p.id = r.jogador where r.aberta), '[]'::jsonb);
end $$;

create or replace function public.admin_fechar_revisao(id bigint, decisao text) returns jsonb
language plpgsql security definer set search_path = public as $$
begin
  if not _eh_admin() then raise exception 'só o dono do bar'; end if;
  update revisoes set aberta = false, decisao = admin_fechar_revisao.decisao, decidida = now() where revisoes.id = admin_fechar_revisao.id and aberta;
  insert into seg_eventos (jogador, tipo, dados) values (auth.uid(), 'admin_revisao', jsonb_build_object('revisao', id, 'decisao', decisao));
  return jsonb_build_object('ok', true);
end $$;

create or replace function public.admin_bloquear(apelido text, motivo text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare j uuid;
begin
  if not _eh_admin() then raise exception 'só o dono do bar'; end if;
  select id into j from perfis where lower(perfis.apelido) = lower(trim(admin_bloquear.apelido));
  if j is null then raise exception 'apelido não encontrado'; end if;
  insert into revisoes (jogador, motivo, dados) values (j, 'bloqueio: ' || coalesce(motivo, 'sem motivo'), jsonb_build_object('por', auth.uid()));
  return jsonb_build_object('ok', true);
end $$;

-- ===================== permissões =====================
revoke all on function public._cfg(text) from public, anon, authenticated;
revoke all on function public._saldo(uuid) from public, anon, authenticated;
revoke all on function public._mover(text, uuid, text, uuid, bigint, text, text, text, uuid) from public, anon, authenticated;
revoke all on function public._limites(uuid) from public, anon, authenticated;
revoke all on function public._pode_dinheiro(uuid, integer) from public, anon, authenticated;
revoke all on function public._par_estourou(uuid, uuid) from public, anon, authenticated;
revoke all on function public._disponivel(uuid) from public, anon, authenticated;
revoke all on function public._comecar(uuid, uuid, text, text) from public, anon, authenticated;
revoke all on function public._cancelar(uuid) from public, anon, authenticated;
revoke all on function public._pagar(uuid, smallint) from public, anon, authenticated;
revoke all on function public.creditar_pix(text, uuid, bigint, text, jsonb) from public, anon, authenticated;
grant execute on function public.creditar_pix(text, uuid, bigint, text, jsonb) to service_role;
revoke all on function public.definir_limites(bigint, bigint, bigint) from public, anon;
revoke all on function public.pausar(integer) from public, anon;
revoke all on function public.autoexcluir(text) from public, anon;
revoke all on function public.pedir_saque(bigint) from public, anon;
revoke all on function public.deposito_permitido(bigint) from public, anon;
revoke all on function public.minha_carteira() from public, anon;
grant execute on function public.definir_limites(bigint, bigint, bigint) to authenticated;
grant execute on function public.pausar(integer) to authenticated;
grant execute on function public.autoexcluir(text) to authenticated;
grant execute on function public.pedir_saque(bigint) to authenticated;
grant execute on function public.deposito_permitido(bigint) to authenticated;
grant execute on function public.minha_carteira() to authenticated;
grant execute on function public.sentar(text, text, boolean) to authenticated;
grant execute on function public.abrir_particular(text, text) to authenticated;
grant execute on function public.entrar(uuid, text) to authenticated;
grant execute on function public.revanche(uuid) to authenticated;
revoke all on function public.admin_credito_teste(text, bigint) from public, anon;
revoke all on function public.admin_saques() from public, anon;
revoke all on function public.admin_decidir_saque(bigint, boolean, text) from public, anon;
revoke all on function public.admin_conferencia() from public, anon;
revoke all on function public.admin_revisoes() from public, anon;
revoke all on function public.admin_fechar_revisao(bigint, text) from public, anon;
revoke all on function public.admin_bloquear(text, text) from public, anon;
grant execute on function public.admin_credito_teste(text, bigint) to authenticated;
grant execute on function public.admin_saques() to authenticated;
grant execute on function public.admin_decidir_saque(bigint, boolean, text) to authenticated;
grant execute on function public.admin_conferencia() to authenticated;
grant execute on function public.admin_revisoes() to authenticated;
grant execute on function public.admin_fechar_revisao(bigint, text) to authenticated;
grant execute on function public.admin_bloquear(text, text) to authenticated;
