-- Sinuca de Bar: resultado contestado não devolve mais o dinheiro sozinho.
-- Antes: se os dois diziam que ganharam, a partida era cancelada e as entradas voltavam.
-- Um jogo adulterado podia usar isso para nunca perder. Agora a partida vai para disputa:
-- o pote fica guardado na mesa, os dois ficam com saque segurado e o dono decide pelo replay das tacadas.
-- Também vira disputa quem diz que ganhou e o outro não confirma em 60 segundos estando conectado.
-- Rode inteiro no SQL Editor. Pode rodar de novo sem problema.

alter table public.partidas add column if not exists pedido_em timestamptz;

create or replace function public._disputa(pid uuid, motivo text) returns void
language plpgsql security definer set search_path = public as $$
declare m partidas%rowtype;
begin
  select * into m from partidas where id = pid for update;
  if not found or m.status <> 'jogando' then return; end if;
  update partidas set status = 'disputa', terminada_em = now() where id = pid;
  insert into revisoes (jogador, partida, motivo, dados)
  select j, pid, 'disputa: ' || motivo, jsonb_build_object('pedido', m.pedido) from unnest(array[m.j1, m.j2]) j where j is not null;
end $$;

create or replace function public.resultado(pid uuid, vencedor integer) returns partidas
language plpgsql security definer set search_path = public as $$
declare me uuid := auth.uid(); m partidas%rowtype; eu smallint; sinal_outro timestamptz;
begin
  select * into m from partidas where id = pid for update;
  if not found or (m.j1 <> me and m.j2 is distinct from me) then raise exception 'mesa inválida'; end if;
  if m.status <> 'jogando' then return m; end if;
  if vencedor not in (0, 1) then raise exception 'resultado inválido'; end if;
  eu := case when m.j1 = me then 0 else 1 end;
  sinal_outro := case when eu = 0 then m.sinal2 else m.sinal1 end;
  if vencedor <> eu then
    perform _pagar(pid, vencedor::smallint);                       -- quem admite a derrota fecha na hora
  elsif m.pedido is not null and m.pedido <> eu then
    perform _disputa(pid, 'os dois disseram que ganharam');
  elsif sinal_outro < now() - interval '60 seconds' then
    perform _pagar(pid, eu);                                        -- o outro sumiu
  elsif m.pedido = eu and m.pedido_em < now() - interval '60 seconds' then
    perform _disputa(pid, 'o adversário não confirmou o resultado');
  elsif m.pedido is null then
    update partidas set pedido = eu, pedido_em = now() where id = pid;
  end if;
  select * into m from partidas where id = pid;
  return m;
end $$;
revoke all on function public.resultado(uuid, integer) from public, anon;
grant execute on function public.resultado(uuid, integer) to authenticated;

-- batimento do jogador: também resolve pedido de vitória parado
create or replace function public.sinal(pid uuid) returns partidas
language plpgsql security definer set search_path = public as $$
declare me uuid := auth.uid(); m partidas%rowtype;
begin
  update partidas set sinal1 = case when j1 = me then now() else sinal1 end,
                      sinal2 = case when j2 = me then now() else sinal2 end
   where id = pid and (j1 = me or j2 = me) returning * into m;
  if m.status = 'jogando' and m.pedido is not null and m.pedido_em < now() - interval '90 seconds' then
    perform _disputa(pid, 'o adversário não confirmou o resultado');
    select * into m from partidas where id = pid;
  end if;
  return m;
end $$;
revoke all on function public.sinal(uuid) from public, anon;
grant execute on function public.sinal(uuid) to authenticated;

-- limpeza: partida abandonada com pedido de vitória vira disputa em vez de devolver
create or replace function public._limpar() returns void language plpgsql security definer set search_path = public as $$
declare r record;
begin
  update partidas set status = 'cancelada', terminada_em = now()
   where status = 'esperando' and sinal1 < now() - interval '45 seconds';
  for r in select id, pedido from partidas
            where status = 'jogando'
              and sinal1 < now() - interval '5 minutes'
              and coalesce(sinal2, iniciada_em) < now() - interval '5 minutes' loop
    if r.pedido is not null then perform _disputa(r.id, 'partida abandonada com pedido de vitória');
    else perform _cancelar(r.id); end if;
  end loop;
end $$;
revoke all on function public._limpar() from public, anon, authenticated;
revoke all on function public._disputa(uuid, text) from public, anon, authenticated;

-- painel do dono: disputas abertas e decisão
create or replace function public.admin_disputas() returns jsonb
language plpgsql security definer set search_path = public stable as $$
begin
  if not _eh_admin() then raise exception 'só o dono do bar'; end if;
  return coalesce((select jsonb_agg(jsonb_build_object('id', p.id, 'bar', p.bar, 'centavos', p.centavos, 'apelido1', p.apelido1, 'apelido2', p.apelido2,
      'pedido', p.pedido, 'quando', p.terminada_em, 'tacadas', (select count(*) from tacadas t where t.partida = p.id)) order by p.terminada_em)
    from partidas p where p.status = 'disputa'), '[]'::jsonb);
end $$;

create or replace function public.admin_resolver_disputa(pid uuid, vencedor integer) returns jsonb
language plpgsql security definer set search_path = public as $$
declare m partidas%rowtype;
begin
  if not _eh_admin() then raise exception 'só o dono do bar'; end if;
  select * into m from partidas where id = pid for update;
  if not found or m.status <> 'disputa' then raise exception 'essa partida não está em disputa'; end if;
  update partidas set status = 'jogando', pedido = null where id = pid;
  if vencedor in (0, 1) then perform _pagar(pid, vencedor::smallint);
  else perform _cancelar(pid); end if;
  update revisoes set aberta = false, decidida = now(),
         decisao = case when vencedor in (0, 1) then 'vitória de ' || case when vencedor = 0 then m.apelido1 else m.apelido2 end else 'anulada, entradas devolvidas' end
   where partida = pid and aberta and motivo like 'disputa:%';
  insert into seg_eventos (jogador, tipo, dados) values (auth.uid(), 'admin_disputa', jsonb_build_object('partida', pid, 'vencedor', vencedor));
  return jsonb_build_object('ok', true);
end $$;
revoke all on function public.admin_disputas() from public, anon;
revoke all on function public.admin_resolver_disputa(uuid, integer) from public, anon;
grant execute on function public.admin_disputas() to authenticated;
grant execute on function public.admin_resolver_disputa(uuid, integer) to authenticated;
