-- Sinuca de Bar: registro de cada tacada das partidas online (replay e antitrapaça).
-- Guarda: ângulo, força, efeito, tempo de mira, quantos ajustes de mira, o que caiu e sinais do aparelho.
-- O painel do dono usa isso para apontar jogadores com padrão fora do humano.
-- Rode inteiro no SQL Editor. Pode rodar de novo sem problema.

create table if not exists public.tacadas (
  id bigserial primary key,
  partida uuid not null,
  jogador uuid not null references auth.users (id) on delete cascade,
  seq integer not null,
  dados jsonb not null,
  criado timestamptz not null default now(),
  unique (partida, jogador, seq)
);
create index if not exists tacadas_jog on public.tacadas (jogador, criado desc);
alter table public.tacadas enable row level security;
revoke all on public.tacadas from anon, authenticated;

create or replace function public.registrar_tacada(pid uuid, seq integer, dados jsonb) returns void
language plpgsql security definer set search_path = public as $$
declare me uuid := auth.uid(); m partidas%rowtype; n int;
begin
  if me is null or dados is null or length(dados::text) > 800 or seq < 0 or seq > 5000 then return; end if;
  select * into m from partidas where id = pid;
  if not found or (m.j1 <> me and m.j2 is distinct from me) then return; end if;
  if not (m.status = 'jogando' or (m.status = 'fim' and m.terminada_em > now() - interval '2 minutes')) then return; end if;
  select count(*) into n from tacadas where partida = pid and jogador = me;
  if n >= 300 then return; end if;
  insert into tacadas (partida, jogador, seq, dados) values (pid, me, registrar_tacada.seq, registrar_tacada.dados) on conflict do nothing;
end $$;
revoke all on function public.registrar_tacada(uuid, integer, jsonb) from public, anon;
grant execute on function public.registrar_tacada(uuid, integer, jsonb) to authenticated;

-- jogadores com padrão estranho nos últimos 14 dias (pelo menos 30 tacadas que não são saída)
create or replace function public.admin_suspeitos() returns jsonb
language plpgsql security definer set search_path = public stable as $$
declare r jsonb;
begin
  if not _eh_admin() then raise exception 'só o dono do bar'; end if;
  with base as (
    select t.jogador, t.partida,
           coalesce((t.dados->>'pot')::int,0) > 0 and coalesce((t.dados->>'sc')::int,0) = 0 as acertou,
           coalesce((t.dados->>'dt')::int, 0) as dt,
           coalesce((t.dados->>'mv')::int, 0) as mv,
           coalesce((t.dados->'cl'->>'x')::int, 0) as estranhos,
           coalesce((t.dados->'cl'->>'f')::int, 0) as mexidas,
           p.centavos > 0 as dinheiro
      from tacadas t join partidas p on p.id = t.partida
     where t.criado > now() - interval '14 days' and coalesce((t.dados->>'br')::int, 0) = 0
  ), por as (
    select jogador, count(*) as n,
           avg(case when acertou then 1 else 0 end) as acerto,
           avg(dt) as mira_ms,
           avg(case when acertou and mv <= 1 and dt < 2500 then 1 else 0 end) as diretas,
           sum(case when estranhos > 0 then 1 else 0 end) as com_estranhos,
           sum(case when mexidas > 0 then 1 else 0 end) as com_mexidas,
           bool_or(dinheiro) as jogou_dinheiro
      from base group by jogador having count(*) >= 30
  ), media as (select avg(acerto) as m, coalesce(nullif(stddev_pop(acerto), 0), 0.08) as d from por)
  select coalesce(jsonb_agg(x order by x.pontos desc), '[]'::jsonb) into r from (
    select pf.apelido, por.n, round(por.acerto::numeric, 3) as acerto, round(por.mira_ms) as mira_ms, round(por.diretas::numeric, 3) as diretas,
           por.com_estranhos, por.com_mexidas, por.jogou_dinheiro,
           round(((por.acerto - media.m) / media.d)::numeric, 2) as desvio,
           (case when por.acerto > 0.85 then 2 else 0 end
            + case when (por.acerto - media.m) / media.d > 2.5 then 2 else 0 end
            + case when por.diretas > 0.5 then 2 else 0 end
            + case when por.com_mexidas > 0 then 3 else 0 end
            + case when por.com_estranhos > 3 then 1 else 0 end) as pontos
      from por cross join media join perfis pf on pf.id = por.jogador
  ) x where x.pontos > 0;
  return r;
end $$;
revoke all on function public.admin_suspeitos() from public, anon;
grant execute on function public.admin_suspeitos() to authenticated;

-- replay de uma partida (todas as tacadas em ordem) para revisão
create or replace function public.admin_replay(pid uuid) returns jsonb
language plpgsql security definer set search_path = public stable as $$
begin
  if not _eh_admin() then raise exception 'só o dono do bar'; end if;
  return jsonb_build_object(
    'partida', (select to_jsonb(p) - 'pedido' from partidas p where id = pid),
    'tacadas', coalesce((select jsonb_agg(jsonb_build_object('quem', pf.apelido, 'seq', t.seq, 'dados', t.dados, 'criado', t.criado) order by t.seq, t.criado)
                         from tacadas t join perfis pf on pf.id = t.jogador where t.partida = pid), '[]'::jsonb));
end $$;
revoke all on function public.admin_replay(uuid) from public, anon;
grant execute on function public.admin_replay(uuid) to authenticated;
