-- Sinuca de Bar: temporadas automáticas, sequência de dias, Hora da Sinuca e Copa de Sábado
-- Rode inteiro no SQL Editor do Supabase. Pode rodar de novo sem problema.

-- =====================================================================
-- 1) TEMPORADAS QUE EMENDAM SOZINHAS
-- Temporada 1: 22/10 a 20/11/2026. Da 2 em diante: do dia 20 de um mês ao dia 20 do mês seguinte.
-- =====================================================================
create or replace function public._tema_temporada(mes int) returns text
language sql immutable as $$
  select case mes
    when 11 then 'Fim de Ano no Bar'   when 12 then 'Verão na Calçada'   when 1 then 'Esquenta de Carnaval'
    when 2  then 'Bloco do Seu Zé'     when 3  then 'Outono no Salão'    when 4 then 'Feriadão no Boteco'
    when 5  then 'Arraiá do Seu Zé'    when 6  then 'Férias de Julho'    when 7 then 'Inverno no Balcão'
    when 8  then 'Agosto na Esquina'   when 9  then 'Primavera na Mesa'  else 'Aniversário do Bar' end;
$$;

create or replace function public._temporada_em(d date) returns table (id int, nome text, ini timestamptz, fim timestamptz)
language plpgsql stable as $$
declare m date; k int;
begin
  if d < date '2026-10-22' then return; end if;
  if d < date '2026-11-20' then
    return query select 1, 'Abertura do Bar'::text, '2026-10-22 00:00:00-03'::timestamptz, '2026-11-20 00:00:00-03'::timestamptz;
    return;
  end if;
  m := date_trunc('month', d - 19)::date;                       -- mês em que a temporada começou (no dia 20)
  k := 2 + (extract(year from m)::int - 2026) * 12 + extract(month from m)::int - 11;
  return query select k, _tema_temporada(extract(month from m)::int),
    ((m + 19)::timestamp at time zone 'America/Sao_Paulo'),
    (((m + interval '1 month')::date + 19)::timestamp at time zone 'America/Sao_Paulo');
end $$;

create or replace function public._temporada() returns table (id int, nome text, ini timestamptz, fim timestamptz)
language sql stable as $$
  select * from _temporada_em((now() at time zone 'America/Sao_Paulo')::date);
$$;

-- o taco exclusivo do nível 30 do Passe muda a cada temporada
create or replace function public._taco_temporada() returns text
language plpgsql stable as $$
declare t record;
begin
  select * into t from _temporada();
  if t.id is null or t.id = 1 then return 'abertura'; end if;
  return 'tm' || extract(month from (t.ini at time zone 'America/Sao_Paulo'))::int;
end $$;

create or replace function public._trilha() returns table (n int, g_tipo text, g_ref text, g_val int, p_tipo text, p_ref text, p_val int)
language sql stable as $$
  select * from (values
    (1,'pts',null,20,'pts',null,40),        (2,'icone','chope',0,'pano','petroleo',0),   (3,'pts',null,30,'taco','cromado',0),
    (4,'pano','laranja',0,'icone','jukebox',0),(5,'taco','praia',0,'pts',null,80),       (6,'pts',null,40,'taco','neon',0),
    (7,'icone','tampinha',0,'pano','dourado',0),(8,'pts',null,50,'taco','carbono',0),    (9,'taco','cafe',0,'icone','seuze',0),
    (10,'pano','grafite',0,'taco','carnaval',0),(11,'pts',null,60,'pts',null,100),       (12,'icone','tacada',0,'pano','chita',0),
    (13,'taco','azulejo',0,'pts',null,100),  (14,'pts',null,60,'taco','caipirinha',0),   (15,'pano','xadrez',0,'pts',null,100),
    (16,'pts',null,70,'pts',null,120),       (17,'icone','triangulo',0,'taco','macico',0),(18,'taco','cobre',0,'pts',null,120),
    (19,'pts',null,80,'pano','rosa',0),      (20,'pano','roxo',0,'taco','brasil',0),     (21,'pts',null,80,'pts',null,150),
    (22,'icone','domino',0,'taco','lendario',0),(23,'taco','ebano',0,'pts',null,150),    (24,'pts',null,90,'pano','noite',0),
    (25,'icone','espeto',0,'pts',null,200),  (26,'pts',null,100,'taco','marmore',0),     (27,'taco','perola',0,'pts',null,200),
    (28,'pts',null,120,'pano','mostarda',0), (29,'icone','neon',0,'pts',null,250),       (30,'taco','jabuticaba',0,'taco',_taco_temporada(),0)
  ) t(n, g_tipo, g_ref, g_val, p_tipo, p_ref, p_val);
$$;

-- =====================================================================
-- 2) HORA DA SINUCA: todo dia das 21h às 22h (Brasília) o giz vale em dobro
-- =====================================================================
create or replace function public._hora_sinuca(t timestamptz default now()) returns boolean
language sql stable as $$
  select extract(hour from (t at time zone 'America/Sao_Paulo')) = 21;
$$;

create or replace function public._dar_giz(quem uuid, n integer) returns void
language plpgsql security definer set search_path = public as $$
declare t record; p temporada_prog%rowtype; novo int; k int; r record;
begin
  if quem is null or n <= 0 then return; end if;
  if _hora_sinuca() then n := n * 2; end if;
  select * into t from _temporada(); if t.id is null then return; end if;
  insert into temporada_prog (jogador, temp) values (quem, t.id) on conflict do nothing;
  select * into p from temporada_prog where jogador = quem and temp = t.id for update;
  novo := least(30, (p.giz + n) / 200);
  update temporada_prog set giz = least(giz + n, 6000), nivel = greatest(nivel, novo) where jogador = quem and temp = t.id;
  for k in p.nivel + 1 .. novo loop
    select * into r from _trilha() where _trilha.n = k;
    if r.g_tipo = 'pts' then update perfis set saldo = saldo + r.g_val where id = quem;
    else perform _dar_item(quem, r.g_tipo, r.g_ref); end if;
    if p.passe then
      if r.p_tipo = 'pts' then update perfis set saldo = saldo + r.p_val where id = quem;
      else perform _dar_item(quem, r.p_tipo, r.p_ref); end if;
    end if;
  end loop;
end $$;

-- =====================================================================
-- 3) SEQUÊNCIA DE DIAS: jogue pelo menos 1 partida no dia e pegue o prêmio.
-- Ciclo de 7 dias; pular um dia volta pro dia 1. Primeira semana completa dá o Taco Freguês Fiel.
-- =====================================================================
create or replace function public._premio_dia(n int) returns table (pts int, giz int)
language sql immutable as $$
  select (array[10,15,20,25,30,40,60])[n], (array[0,0,25,0,25,0,100])[n];
$$;

create or replace function public._jogos(quem uuid) returns int
language sql stable security definer set search_path = public as $$
  select coalesce((hist->'cpu'->>'j')::int,0) + coalesce((hist->'net'->>'j')::int,0) from perfis where id = quem;
$$;

create or replace function public.sequencia() returns jsonb
language plpgsql security definer set search_path = public stable as $$
declare me uuid := auth.uid(); s jsonb; hoje date := (now() at time zone 'America/Sao_Paulo')::date; ult date; n int; prox int; jogou boolean;
begin
  if me is null then return null; end if;
  select coalesce(ctl->'seq','{}'::jsonb) into s from perfis where id = me;
  ult := nullif(s->>'dia','')::date; n := coalesce((s->>'n')::int, 0);
  if ult = hoje then prox := n;                           -- já pegou hoje
  elsif ult = hoje - 1 then prox := (n % 7) + 1;          -- continua a sequência
  else prox := 1; end if;                                 -- começa de novo
  jogou := _jogos(me) > coalesce((s->>'j')::int, -1);
  return jsonb_build_object('hoje_pego', ult = hoje, 'dia', prox, 'pode', ult is distinct from hoje and jogou,
    'jogou_hoje', jogou or ult = hoje, 'perdeu', ult is not null and ult < hoje - 1 and n > 1,
    'fiel', coalesce((s->>'fiel')::boolean, false),
    'premios', (select jsonb_agg(jsonb_build_object('dia', g, 'pts', p.pts, 'giz', p.giz) order by g)
                  from generate_series(1,7) g, lateral _premio_dia(g) p));
end $$;
grant execute on function public.sequencia() to authenticated;

create or replace function public.pegar_dia() returns jsonb
language plpgsql security definer set search_path = public as $$
declare me uuid := auth.uid(); s jsonb; hoje date := (now() at time zone 'America/Sao_Paulo')::date; ult date; n int; prox int; j int; pr record; fiel boolean;
begin
  if me is null then return jsonb_build_object('ok', false); end if;
  select coalesce(ctl->'seq','{}'::jsonb) into s from perfis where id = me for update;
  ult := nullif(s->>'dia','')::date; n := coalesce((s->>'n')::int, 0);
  if ult = hoje then return jsonb_build_object('ok', false, 'motivo', 'ja'); end if;
  j := _jogos(me);
  if j <= coalesce((s->>'j')::int, -1) then return jsonb_build_object('ok', false, 'motivo', 'jogar'); end if;
  prox := case when ult = hoje - 1 then (n % 7) + 1 else 1 end;
  select * into pr from _premio_dia(prox);
  fiel := coalesce((s->>'fiel')::boolean, false);
  update perfis set saldo = saldo + pr.pts,
         ctl = ctl || jsonb_build_object('seq', jsonb_build_object('dia', hoje, 'n', prox, 'j', j, 'fiel', fiel or prox = 7))
   where id = me;
  if pr.giz > 0 then perform _dar_giz(me, pr.giz); end if;
  if prox = 7 and not fiel then perform _dar_item(me, 'taco', 'fiel'); end if;
  return jsonb_build_object('ok', true, 'dia', prox, 'pts', pr.pts, 'giz', pr.giz, 'taco', case when prox = 7 and not fiel then 'fiel' end);
end $$;
grant execute on function public.pegar_dia() to authenticated;

-- a sequência começa contando as partidas que a pessoa já tem (quem nunca pegou precisa jogar 1 partida nova)
-- (feito pela regra: na primeira vez, 'j' é -1, então qualquer histórico libera o primeiro prêmio)

-- =====================================================================
-- 4) COPA DE SÁBADO: sábado das 21h às 23h (Brasília), quem ganhar mais partidas online leva.
-- Contra o mesmo adversário só valem as 3 primeiras vitórias. Empate: quem jogou menos partidas, depois quem chegou antes.
-- 1º: Taco da Copa (exclusivo) + 300 pontos. 2º: 150. 3º: 75. Precisa de pelo menos 2 vitórias.
-- =====================================================================
create table if not exists public.copas (
  dia date primary key,
  pago boolean not null default false,
  podio jsonb
);
alter table public.copas enable row level security;
revoke all on public.copas from anon, authenticated;

create or replace function public._copa_janela(d date) returns table (ini timestamptz, fim timestamptz)
language sql immutable as $$
  select (d + time '21:00')::timestamp at time zone 'America/Sao_Paulo', (d + time '23:00')::timestamp at time zone 'America/Sao_Paulo';
$$;

create or replace function public._copa_tabela(d date) returns table (jogador uuid, apelido text, vitorias int, jogos int, primeira timestamptz)
language sql stable security definer set search_path = public as $$
  with w as (select * from _copa_janela(d)),
  pts as (
    select case when m.vencedor = 0 then m.j1 else m.j2 end as quem,
           case when m.vencedor = 0 then m.j2 else m.j1 end as contra, m.terminada_em
      from partidas m, w where m.status = 'fim' and m.vencedor is not null and m.j2 is not null
       and m.terminada_em >= w.ini and m.terminada_em < w.fim),
  lim as (select quem, terminada_em, row_number() over (partition by quem, contra order by terminada_em) as k from pts),
  vit as (select quem, count(*)::int as v, min(terminada_em) as primeira from lim where k <= 3 group by quem),
  jog as (select j as quem, count(*)::int as n from partidas m, w, lateral (values (m.j1), (m.j2)) x(j)
           where m.status = 'fim' and m.j2 is not null and m.terminada_em >= w.ini and m.terminada_em < w.fim group by j)
  select v.quem, p.apelido, v.v, coalesce(j.n, v.v), v.primeira
    from vit v join perfis p on p.id = v.quem left join jog j on j.quem = v.quem
   order by v.v desc, coalesce(j.n, v.v) asc, v.primeira asc;
$$;

-- paga as copas que já terminaram e ainda não foram pagas (roda sozinho quando alguém abre a copa)
create or replace function public._fechar_copas() returns void
language plpgsql security definer set search_path = public as $$
declare d date; r record; pos int; pod jsonb;
begin
  for d in select g::date from generate_series(date '2026-11-21', (now() at time zone 'America/Sao_Paulo')::date, interval '7 days') g loop
    continue when now() < (select fim from _copa_janela(d));
    insert into copas (dia) values (d) on conflict do nothing;
    continue when (select pago from copas where dia = d for update);
    pos := 0; pod := '[]'::jsonb;
    for r in select * from _copa_tabela(d) where vitorias >= 2 limit 3 loop
      pos := pos + 1;
      pod := pod || jsonb_build_object('pos', pos, 'apelido', r.apelido, 'vitorias', r.vitorias);
      update perfis set saldo = saldo + (array[300,150,75])[pos] where id = r.jogador;
      if pos = 1 then perform _dar_item(r.jogador, 'taco', 'copa'); end if;
    end loop;
    update copas set pago = true, podio = pod where dia = d;
  end loop;
end $$;

create or replace function public.copa() returns jsonb
language plpgsql security definer set search_path = public as $$
declare me uuid := auth.uid(); agora timestamp := now() at time zone 'America/Sao_Paulo'; d date; w record; ao_vivo boolean; ult record;
begin
  perform _fechar_copas();
  d := agora::date + ((6 - extract(dow from agora)::int + 7) % 7);        -- este sábado (ou hoje, se for sábado)
  select * into w from _copa_janela(d);
  if now() >= w.fim then d := d + 7; select * into w from _copa_janela(d); end if;
  ao_vivo := now() >= w.ini and now() < w.fim;
  select * into ult from copas where pago and podio is not null order by dia desc limit 1;
  return jsonb_build_object(
    'ini', w.ini, 'fim', w.fim, 'agora', now(), 'ao_vivo', ao_vivo,
    'tabela', case when ao_vivo then (select coalesce(jsonb_agg(jsonb_build_object('apelido', apelido, 'vitorias', vitorias, 'eu', jogador = me)), '[]'::jsonb)
                                      from (select * from _copa_tabela(d) limit 10) t) else '[]'::jsonb end,
    'minhas', case when ao_vivo then coalesce((select vitorias from _copa_tabela(d) where jogador = me), 0) else 0 end,
    'ultima', case when ult.dia is null then null else jsonb_build_object('dia', ult.dia, 'podio', ult.podio) end,
    'hora_sinuca', _hora_sinuca());
end $$;
grant execute on function public.copa() to authenticated;

-- o jogo pergunta o relógio do bar: Hora da Sinuca e Copa
create or replace function public.agenda() returns jsonb
language sql security definer set search_path = public stable as $$
  select jsonb_build_object('agora', now(), 'hora_sinuca', _hora_sinuca(),
    'copa_ao_vivo', extract(dow from (now() at time zone 'America/Sao_Paulo')) = 6
                    and extract(hour from (now() at time zone 'America/Sao_Paulo')) between 21 and 22);
$$;
grant execute on function public.agenda() to authenticated;
