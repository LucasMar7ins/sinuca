-- Sinuca de Bar: nível dos jogadores, mesa com gente parecida, alertas, conluio e relatório do mês.
-- Rode inteiro no SQL Editor, depois do 21. Pode rodar de novo sem problema.

-- 1) nível de cada jogador (não zera toda semana como o ranking)
create table if not exists public.niveis (
  jogador uuid primary key references auth.users (id) on delete cascade,
  nivel integer not null default 1000,
  partidas integer not null default 0,
  atualizado timestamptz not null default now()
);
alter table public.niveis enable row level security;
revoke all on public.niveis from anon, authenticated;

create or replace function public._nivel(j uuid) returns integer language sql stable security definer set search_path = public as $$
  select coalesce((select nivel from niveis where jogador = j), 1000);
$$;

create or replace function public._nivelar(pid uuid) returns void language plpgsql security definer set search_path = public as $$
declare m partidas%rowtype; gw uuid; gl uuid; rw int; rl int; nw int; nl int; kw int; kl int; ex float;
begin
  select * into m from partidas where id = pid;
  if not found or m.status <> 'fim' or m.j2 is null or m.vencedor is null then return; end if;
  gw := case when m.vencedor = 0 then m.j1 else m.j2 end;
  gl := case when m.vencedor = 0 then m.j2 else m.j1 end;
  insert into niveis (jogador) values (gw), (gl) on conflict do nothing;
  select nivel, partidas into rw, nw from niveis where jogador = gw for update;
  select nivel, partidas into rl, nl from niveis where jogador = gl for update;
  ex := 1 / (1 + power(10, (rl - rw) / 400.0));
  kw := case when nw < 10 then 40 else 24 end;
  kl := case when nl < 10 then 40 else 24 end;
  update niveis set nivel = nivel + greatest(1, round(kw * (1 - ex)))::int, partidas = partidas + 1, atualizado = now() where jogador = gw;
  update niveis set nivel = greatest(100, nivel - greatest(1, round(kl * (1 - ex)))::int), partidas = partidas + 1, atualizado = now() where jogador = gl;
end $$;

-- quanto de diferença de nível aceita juntar: começa apertado e abre com o tempo de espera
create or replace function public._aceita(dif integer, espera_s double precision) returns boolean language sql immutable as $$
  select dif <= 150 + espera_s * 6;
$$;

-- pagar a partida também atualiza o nível
create or replace function public._pagar(pid uuid, v smallint) returns void language plpgsql security definer set search_path = public as $$
declare m partidas%rowtype; ganhador uuid; pote bigint; taxa bigint;
begin
  select * into m from partidas where id = pid for update;
  if not found or m.status <> 'jogando' or coalesce(m.centavos, 0) <= 0 then return; end if;
  ganhador := case when v = 0 then m.j1 else m.j2 end;
  pote := m.centavos * 2;
  taxa := round(pote * coalesce((_cfg('taxa'))::numeric, 0.10));
  perform _mover('mesa', null, 'jogador', ganhador, pote - taxa, 'premio', pid::text);
  if taxa > 0 then perform _mover('mesa', null, 'casa', null, taxa, 'taxa', pid::text); end if;
  update partidas set status = 'fim', vencedor = v, premio_cent = pote - taxa, pedido = null, terminada_em = now() where id = pid;
  if m.suspeita is not null then
    insert into revisoes (jogador, partida, motivo, dados) values (ganhador, pid, 'fiscal', jsonb_build_object('quem_avisou', m.suspeita));
  end if;
  perform _ranquear(pid);
  perform _nivelar(pid);
end $$;

-- sentar: junta com quem tem nível parecido; se ninguém serve, abre mesa e espera
create or replace function public.sentar(bar text, patente text default null, nova boolean default false) returns partidas
language plpgsql security definer set search_path = public as $$
declare me uuid := auth.uid(); cent int := valor_do_bar(bar); ap text; m partidas%rowtype; r record; meu int;
begin
  if me is null then raise exception 'sem login'; end if;
  if coalesce(cent, 0) <= 0 then raise exception 'mesa inválida'; end if;
  perform _limpar();
  m := minha_partida();
  if m.id is not null then return m; end if;
  select apelido into ap from perfis where id = me;
  perform _pode_dinheiro(me, cent);
  meu := _nivel(me);
  if not nova then
    for r in select p.id, abs(_nivel(p.j1) - meu) as dif, extract(epoch from now() - p.criada_em) as espera
               from partidas p
              where p.bar = sentar.bar and p.status = 'esperando' and p.j1 <> me
                and p.sinal1 > now() - interval '30 seconds'
              order by abs(_nivel(p.j1) - meu), p.criada_em
              for update of p skip locked loop
      continue when not _aceita(r.dif, r.espera);
      m := _comecar(r.id, me, ap, null);
      if m.id is not null then return m; end if;
    end loop;
  end if;
  insert into partidas (bar, centavos, j1, apelido1) values (bar, cent, me, ap) returning * into m;
  return m;
end $$;
revoke all on function public.sentar(text, text, boolean) from public, anon;
grant execute on function public.sentar(text, text, boolean) to authenticated;

-- batimento: quem está esperando é juntado com outra mesa assim que a diferença de nível couber
create or replace function public.sinal(pid uuid) returns partidas
language plpgsql security definer set search_path = public as $$
declare me uuid := auth.uid(); m partidas%rowtype; o record; n partidas%rowtype; ap text;
begin
  update partidas set sinal1 = case when j1 = me then now() else sinal1 end,
                      sinal2 = case when j2 = me then now() else sinal2 end
   where id = pid and (j1 = me or j2 = me) returning * into m;
  if m.status = 'jogando' and m.pedido is not null and m.pedido_em < now() - interval '90 seconds' then
    perform _disputa(pid, 'o adversário não confirmou o resultado');
    select * into m from partidas where id = pid;
  elsif m.status = 'esperando' and m.j1 = me then
    -- só a mesa mais nova vai até a mais antiga, para as duas não tentarem ao mesmo tempo
    for o in select p.id, abs(_nivel(p.j1) - _nivel(me)) as dif, extract(epoch from now() - p.criada_em) as espera
               from partidas p
              where p.bar = m.bar and p.status = 'esperando' and p.id <> m.id and p.j1 <> me
                and p.criada_em < m.criada_em and p.sinal1 > now() - interval '30 seconds'
              order by abs(_nivel(p.j1) - _nivel(me)), p.criada_em
              for update of p skip locked loop
      continue when not _aceita(o.dif, o.espera);
      select apelido into ap from perfis where id = me;
      update partidas set status = 'cancelada', terminada_em = now() where id = m.id and status = 'esperando';
      n := _comecar(o.id, me, ap, null);
      if n.id is not null then return n; end if;
      update partidas set status = 'esperando', terminada_em = null where id = m.id;
    end loop;
  end if;
  return m;
end $$;
revoke all on function public.sinal(uuid) from public, anon;
grant execute on function public.sinal(uuid) to authenticated;

-- 2) alerta para o dono: só diz se tem algo esperando (sem nenhum dado de jogador)
create or replace function public.alertas_resumo() returns jsonb
language plpgsql security definer set search_path = public stable as $$
declare ids text; caixa_ok boolean;
begin
  select coalesce(string_agg(x, ',' order by x), '') into ids from (
    select 's' || id::text as x from saques where status = 'pendente'
    union all select 'd' || id::text from partidas where status = 'disputa'
  ) t;
  select not exists (select 1 from (select grupo from lancamentos group by grupo having sum(valor) <> 0) g) into caixa_ok;
  if not caixa_ok then ids := ids || ',caixa'; end if;
  return jsonb_build_object('pendente', ids <> '', 'chave', md5(ids));
end $$;
revoke all on function public.alertas_resumo() from public;
grant execute on function public.alertas_resumo() to anon, authenticated;

-- 3) conluio: duplas que jogam muito entre si com o dinheiro indo sempre para o mesmo lado
create or replace function public.admin_conluio() returns jsonb
language plpgsql security definer set search_path = public stable as $$
declare r jsonb;
begin
  if not _eh_admin() then raise exception 'só o dono do bar'; end if;
  with p as (
    select least(j1, j2) as a, greatest(j1, j2) as b,
           case when vencedor = 0 then j1 else j2 end as ganhou, centavos,
           extract(epoch from terminada_em - iniciada_em) as dur
      from partidas
     where status = 'fim' and centavos > 0 and j2 is not null and terminada_em > now() - interval '30 days'
  ), d as (
    select a, b, count(*) as n,
           count(*) filter (where ganhou = a) as va, count(*) filter (where ganhou = b) as vb,
           sum(case when ganhou = a then centavos else -centavos end) as saldo_a,
           count(*) filter (where dur < 120) as curtas
      from p group by a, b
  )
  select coalesce(jsonb_agg(x order by x.pontos desc, x.n desc), '[]'::jsonb) into r from (
    select pa.apelido as apelido_a, pb.apelido as apelido_b, d.n, d.va, d.vb, d.saldo_a, d.curtas,
           _mesma_origem(d.a, d.b) as mesma_origem,
           (case when d.n >= 4 and greatest(d.va, d.vb)::float / d.n >= 0.8 then 2 else 0 end
            + case when d.curtas >= 2 then 2 else 0 end
            + case when _mesma_origem(d.a, d.b) then 3 else 0 end
            + case when d.n >= 10 then 1 else 0 end) as pontos
      from d join perfis pa on pa.id = d.a join perfis pb on pb.id = d.b
     where d.n >= 3
  ) x where x.pontos > 0;
  return r;
end $$;
revoke all on function public.admin_conluio() from public, anon;
grant execute on function public.admin_conluio() to authenticated;

-- 4) relatório financeiro dos últimos 6 meses (horário de Brasília)
create or replace function public.admin_relatorio() returns jsonb
language plpgsql security definer set search_path = public stable as $$
declare r jsonb;
begin
  if not _eh_admin() then raise exception 'só o dono do bar'; end if;
  with meses as (
    select generate_series(date_trunc('month', (now() at time zone 'America/Sao_Paulo')) - interval '5 months',
                           date_trunc('month', (now() at time zone 'America/Sao_Paulo')), interval '1 month') as ini
  ), l as (
    select date_trunc('month', criado at time zone 'America/Sao_Paulo') as mes, tipo, conta, valor from lancamentos
  ), pt as (
    select date_trunc('month', terminada_em at time zone 'America/Sao_Paulo') as mes, j1, j2 from partidas
     where status = 'fim' and centavos > 0 and j2 is not null
  )
  select coalesce(jsonb_agg(jsonb_build_object(
      'mes', to_char(m.ini, 'YYYY-MM'),
      'depositos', coalesce((select sum(valor) from l where l.mes = m.ini and tipo = 'deposito' and conta = 'jogador'), 0),
      'depositos_teste', coalesce((select sum(valor) from l where l.mes = m.ini and tipo = 'deposito_teste' and conta = 'jogador'), 0),
      'saques', coalesce((select sum(valor) from l where l.mes = m.ini and tipo = 'saque_pago' and conta = 'externo'), 0),
      'apostado', coalesce((select sum(valor) from l where l.mes = m.ini and tipo = 'entrada_mesa' and conta = 'mesa'), 0),
      'premios', coalesce((select sum(valor) from l where l.mes = m.ini and tipo = 'premio' and conta = 'jogador'), 0),
      'taxa', coalesce((select sum(valor) from l where l.mes = m.ini and tipo = 'taxa' and conta = 'casa'), 0),
      'partidas', (select count(*) from pt where pt.mes = m.ini),
      'jogadores', (select count(distinct j) from (select j1 j from pt where pt.mes = m.ini union select j2 from pt where pt.mes = m.ini) u),
      'cadastros', (select count(*) from cadastros c where date_trunc('month', c.criado_em at time zone 'America/Sao_Paulo') = m.ini)
    ) order by m.ini desc), '[]'::jsonb) into r from meses m;
  return r;
end $$;
revoke all on function public.admin_relatorio() from public, anon;
grant execute on function public.admin_relatorio() to authenticated;
