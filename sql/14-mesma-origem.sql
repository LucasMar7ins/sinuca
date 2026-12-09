-- Sinuca de Bar: contas do mesmo aparelho ou da mesma rede não se enfrentam em mesa que vale ficha.
-- (Na Mesa da Calçada, que é grátis, continua liberado: amigos no mesmo Wi-Fi do bar podem jogar.)
-- Rode inteiro no SQL Editor do Supabase. Pode rodar de novo sem problema.

-- de onde cada conta joga: guardamos só um resumo embaralhado (hash), nunca o IP em texto
create table if not exists public.origens (
  jogador uuid not null references auth.users (id) on delete cascade,
  tipo text not null check (tipo in ('aparelho','rede')),
  marca text not null,
  visto timestamptz not null default now(),
  primary key (jogador, tipo, marca)
);
alter table public.origens enable row level security;
revoke all on public.origens from anon, authenticated;
create index if not exists origens_marca on public.origens (tipo, marca);

create or replace function public.minha_origem(aparelho text) returns void
language plpgsql security definer set search_path = public as $$
declare me uuid := auth.uid(); ip text; h jsonb;
begin
  if me is null then return; end if;
  if aparelho is not null and aparelho ~ '^[A-Za-z0-9-]{16,64}$' then
    insert into origens (jogador, tipo, marca) values (me, 'aparelho', md5('sinuca-ap:' || aparelho))
    on conflict (jogador, tipo, marca) do update set visto = now();
  end if;
  begin
    h := nullif(current_setting('request.headers', true), '')::jsonb;
  exception when others then h := null; end;
  ip := trim(split_part(coalesce(h->>'cf-connecting-ip', h->>'x-real-ip', h->>'x-forwarded-for', ''), ',', 1));
  if ip <> '' then
    insert into origens (jogador, tipo, marca) values (me, 'rede', md5('sinuca-ip:' || ip))
    on conflict (jogador, tipo, marca) do update set visto = now();
  end if;
end $$;
grant execute on function public.minha_origem(text) to authenticated;

-- as duas contas dividem aparelho (em 60 dias) ou rede (em 7 dias)?
create or replace function public._mesma_origem(a uuid, b uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (
    select 1 from origens x join origens y on y.tipo = x.tipo and y.marca = x.marca
     where x.jogador = a and y.jogador = b
       and ((x.tipo = 'aparelho' and x.visto > now() - interval '60 days' and y.visto > now() - interval '60 days')
         or (x.tipo = 'rede' and x.visto > now() - interval '7 days' and y.visto > now() - interval '7 days')));
$$;

-- começar partida: em mesa com ficha, recusa quem divide aparelho ou rede com o dono da mesa
create or replace function public._comecar(pid uuid, me uuid, ap text, pat text) returns partidas
language plpgsql security definer set search_path = public as $$
declare m partidas%rowtype; s1 int; s2 int;
begin
  select * into m from partidas where id = pid for update;
  if m.ficha > 0 then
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
revoke execute on function public._comecar(uuid, uuid, text, text) from public, anon, authenticated;
revoke execute on function public._mesma_origem(uuid, uuid) from public, anon, authenticated;

-- entrar numa mesa específica: explica quando a recusa é por aparelho ou rede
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
  if m.ficha > 0 and _mesma_origem(m.j1, me) then raise exception 'Vocês estão no mesmo aparelho ou rede. Valendo ficha não pode; joguem na Mesa da Calçada.'; end if;
  select apelido into ap from perfis where id = me;
  m := _comecar(pid, me, ap, patente);
  if m.id is null then raise exception 'mesa não está mais livre'; end if;
  return m;
end $$;

create or replace function public.entrar_codigo(cod text, patente text default null)
returns partidas language plpgsql security definer set search_path = public as $$
declare me uuid := auth.uid(); m partidas%rowtype; ap text;
begin
  if me is null then raise exception 'sem login'; end if;
  perform _limpar();
  m := minha_partida();
  if m.id is not null then raise exception 'você já está numa mesa'; end if;
  select * into m from partidas where codigo = upper(trim(cod)) and status = 'esperando' order by criada_em desc limit 1 for update;
  if not found then raise exception 'código não encontrado'; end if;
  if m.j1 = me then raise exception 'essa mesa é sua'; end if;
  if m.ficha > 0 and _mesma_origem(m.j1, me) then raise exception 'Vocês estão no mesmo aparelho ou rede. Valendo ficha não pode; joguem na Mesa da Calçada.'; end if;
  select apelido into ap from perfis where id = me;
  m := _comecar(m.id, me, ap, patente);
  if m.id is null then raise exception 'código não encontrado'; end if;
  return m;
end $$;

-- painel: pares de contas que dividem aparelho (possível conta duplicada)
create or replace function public.contas_mesmo_aparelho() returns jsonb
language plpgsql security definer set search_path = public stable as $$
begin
  if not _eh_admin() then raise exception 'só o dono do bar'; end if;
  return coalesce((select jsonb_agg(jsonb_build_object('a', pa.apelido, 'b', pb.apelido, 'visto', greatest(x.visto, y.visto)) order by greatest(x.visto, y.visto) desc)
    from origens x join origens y on y.tipo = x.tipo and y.marca = x.marca and y.jogador > x.jogador
    join perfis pa on pa.id = x.jogador join perfis pb on pb.id = y.jogador
   where x.tipo = 'aparelho'), '[]'::jsonb);
end $$;
grant execute on function public.contas_mesmo_aparelho() to authenticated;
