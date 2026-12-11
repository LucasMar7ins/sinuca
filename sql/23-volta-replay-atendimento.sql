-- Sinuca de Bar: volta para a partida, replay das minhas partidas e atendimento "Falar com o bar".
-- Rode inteiro no SQL Editor, depois do 22. Pode rodar de novo sem problema.

-- 1) volta para a partida: cada jogador guarda a última mesa que viu (posição das bolas, vez, grupos)
alter table public.partidas add column if not exists est1 jsonb, add column if not exists est2 jsonb;

create or replace function public.guardar_estado(pid uuid, est jsonb) returns void
language plpgsql security definer set search_path = public as $$
declare me uuid := auth.uid();
begin
  if me is null or est is null or jsonb_typeof(est) <> 'object' or length(est::text) > 4000 then return; end if;
  update partidas
     set est1 = case when j1 = me and coalesce((est->>'n')::int, 0) >= coalesce((est1->>'n')::int, 0) then est else est1 end,
         est2 = case when j2 = me and coalesce((est->>'n')::int, 0) >= coalesce((est2->>'n')::int, 0) then est else est2 end
   where id = pid and status = 'jogando' and (j1 = me or j2 = me);
end $$;
revoke all on function public.guardar_estado(uuid, jsonb) from public, anon;
grant execute on function public.guardar_estado(uuid, jsonb) to authenticated;

-- 2) replay: a tacada agora guarda também onde as bolas estavam antes dela (cabe um pouco mais)
create or replace function public.registrar_tacada(pid uuid, seq integer, dados jsonb) returns void
language plpgsql security definer set search_path = public as $$
declare me uuid := auth.uid(); m partidas%rowtype; n int;
begin
  if me is null or dados is null or length(dados::text) > 1600 or seq < 0 or seq > 5000 then return; end if;
  select * into m from partidas where id = pid;
  if not found or (m.j1 <> me and m.j2 is distinct from me) then return; end if;
  if not (m.status = 'jogando' or (m.status = 'fim' and m.terminada_em > now() - interval '2 minutes')) then return; end if;
  select count(*) into n from tacadas where partida = pid and jogador = me;
  if n >= 300 then return; end if;
  insert into tacadas (partida, jogador, seq, dados) values (pid, me, registrar_tacada.seq, registrar_tacada.dados) on conflict do nothing;
end $$;
revoke all on function public.registrar_tacada(uuid, integer, jsonb) from public, anon;
grant execute on function public.registrar_tacada(uuid, integer, jsonb) to authenticated;

-- o jogador vê o replay só das partidas dele que já terminaram (sem os sinais de segurança); o dono vê qualquer uma
create or replace function public.meu_replay(pid uuid) returns jsonb
language plpgsql security definer set search_path = public stable as $$
declare me uuid := auth.uid(); m partidas%rowtype;
begin
  select * into m from partidas where id = pid;
  if not found or me is null or (m.j1 <> me and m.j2 is distinct from me and not _eh_admin()) then raise exception 'partida não encontrada'; end if;
  if m.status not in ('fim', 'cancelada', 'disputa') then raise exception 'a partida ainda não terminou'; end if;
  return jsonb_build_object(
    'id', m.id, 'apelido1', m.apelido1, 'apelido2', m.apelido2, 'centavos', m.centavos, 'status', m.status,
    'vencedor', m.vencedor, 'eu', case when m.j1 = me then 0 else 1 end, 'quando', coalesce(m.terminada_em, m.criada_em),
    'tacadas', coalesce((select jsonb_agg(jsonb_build_object('quem', case when t.jogador = m.j1 then 0 else 1 end, 'seq', t.seq,
                         'd', t.dados - 'cl' - 'dt' - 'mv') order by t.seq, t.criado)
                         from tacadas t where t.partida = pid), '[]'::jsonb));
end $$;
revoke all on function public.meu_replay(uuid) from public, anon;
grant execute on function public.meu_replay(uuid) to authenticated;

-- 3) atendimento: o jogador escreve, o dono responde no painel
create table if not exists public.chamados (
  id bigserial primary key,
  jogador uuid not null references auth.users (id) on delete cascade,
  assunto text not null check (assunto in ('partida', 'deposito', 'saque', 'conta', 'outro')),
  texto text not null check (length(texto) between 5 and 1000),
  partida uuid,
  status text not null default 'aberto' check (status in ('aberto', 'respondido', 'fechado')),
  resposta text check (resposta is null or length(resposta) <= 2000),
  criado timestamptz not null default now(),
  respondido_em timestamptz
);
create index if not exists chamados_jog on public.chamados (jogador, criado desc);
create index if not exists chamados_st on public.chamados (status, criado);
alter table public.chamados enable row level security;
revoke all on public.chamados from anon, authenticated;

create or replace function public.abrir_chamado(assunto text, texto text, partida uuid default null) returns jsonb
language plpgsql security definer set search_path = public as $$
declare me uuid := auth.uid(); t text := btrim(coalesce(texto, '')); n int; novo bigint;
begin
  if me is null then raise exception 'entre na sua conta'; end if;
  if assunto not in ('partida', 'deposito', 'saque', 'conta', 'outro') then raise exception 'escolha o assunto'; end if;
  if length(t) < 5 then raise exception 'conte um pouco mais do que aconteceu'; end if;
  if length(t) > 1000 then raise exception 'a mensagem passou de 1000 letras'; end if;
  select count(*) into n from chamados c where c.jogador = me and c.status = 'aberto';
  if n >= 3 then raise exception 'você já tem 3 mensagens esperando resposta'; end if;
  select count(*) into n from chamados c where c.jogador = me and c.criado > now() - interval '1 day';
  if n >= 8 then raise exception 'muitas mensagens hoje, tente amanhã'; end if;
  if partida is not null and not exists (select 1 from partidas p where p.id = abrir_chamado.partida and (p.j1 = me or p.j2 = me)) then
    partida := null;
  end if;
  insert into chamados (jogador, assunto, texto, partida) values (me, abrir_chamado.assunto, t, abrir_chamado.partida) returning id into novo;
  return jsonb_build_object('id', novo);
end $$;
revoke all on function public.abrir_chamado(text, text, uuid) from public, anon;
grant execute on function public.abrir_chamado(text, text, uuid) to authenticated;

create or replace function public.meus_chamados() returns jsonb
language sql security definer set search_path = public stable as $$
  select coalesce(jsonb_agg(jsonb_build_object('id', id, 'assunto', assunto, 'texto', texto, 'status', status,
         'resposta', resposta, 'criado', criado, 'respondido_em', respondido_em) order by criado desc), '[]'::jsonb)
    from (select * from chamados where jogador = auth.uid() order by criado desc limit 20) c;
$$;
revoke all on function public.meus_chamados() from public, anon;
grant execute on function public.meus_chamados() to authenticated;

create or replace function public.admin_chamados() returns jsonb
language plpgsql security definer set search_path = public stable as $$
begin
  if not _eh_admin() then raise exception 'só o dono do bar'; end if;
  return coalesce((select jsonb_agg(x order by x->>'ordem', x->>'criado') from (
    select jsonb_build_object('id', c.id, 'apelido', pf.apelido, 'assunto', c.assunto, 'texto', c.texto, 'partida', c.partida,
           'status', c.status, 'resposta', c.resposta, 'criado', c.criado, 'ordem', case c.status when 'aberto' then '0' else '1' end) as x
      from chamados c left join perfis pf on pf.id = c.jogador
     where c.status = 'aberto' or c.criado > now() - interval '14 days'
     order by c.criado desc limit 60) t), '[]'::jsonb);
end $$;
revoke all on function public.admin_chamados() from public, anon;
grant execute on function public.admin_chamados() to authenticated;

create or replace function public.admin_responder(cid bigint, resposta text, fechar boolean default false) returns void
language plpgsql security definer set search_path = public as $$
declare r text := nullif(btrim(coalesce(resposta, '')), '');
begin
  if not _eh_admin() then raise exception 'só o dono do bar'; end if;
  if r is null and not fechar then raise exception 'escreva a resposta'; end if;
  update chamados set resposta = coalesce(r, chamados.resposta),
                      status = case when fechar then 'fechado' else 'respondido' end,
                      respondido_em = case when r is not null then now() else respondido_em end
   where id = cid;
  if not found then raise exception 'mensagem não encontrada'; end if;
end $$;
revoke all on function public.admin_responder(bigint, text, boolean) from public, anon;
grant execute on function public.admin_responder(bigint, text, boolean) to authenticated;

-- 4) o alerta por e-mail também avisa quando chega mensagem nova de jogador
create or replace function public.alertas_resumo() returns jsonb
language plpgsql security definer set search_path = public stable as $$
declare ids text; caixa_ok boolean;
begin
  select coalesce(string_agg(x, ',' order by x), '') into ids from (
    select 's' || id::text as x from saques where status = 'pendente'
    union all select 'd' || id::text from partidas where status = 'disputa'
    union all select 'c' || id::text from chamados where status = 'aberto'
  ) t;
  select not exists (select 1 from (select grupo from lancamentos group by grupo having sum(valor) <> 0) g) into caixa_ok;
  if not caixa_ok then ids := ids || ',caixa'; end if;
  return jsonb_build_object('pendente', ids <> '', 'chave', md5(ids));
end $$;
revoke all on function public.alertas_resumo() from public;
grant execute on function public.alertas_resumo() to anon, authenticated;
