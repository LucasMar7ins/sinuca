-- Sinuca de Bar: apaga do banco tudo que era do jogo antigo.
-- Sai: pontos, fichas, XP, patentes, giz, Seu Zé, loja, tacos, panos, ícones, caixas, missões,
-- temporada, copa, Passe, patrocínio, convites, amigos, mesa particular, revanche e o painel antigo.
-- Fica: contas, cadastro, carteira (livro-caixa), mesas a dinheiro, tacadas, disputas, ranking, painel do dono.
-- NÃO TEM VOLTA. Rode inteiro no SQL Editor, depois do 20. Pode rodar de novo sem problema.

-- 1) funções da mesa só com dinheiro (antes tinham o caminho dos pontos)
create or replace function public._comecar(pid uuid, me uuid, ap text, pat text) returns partidas
language plpgsql security definer set search_path = public as $$
declare m partidas%rowtype;
begin
  select * into m from partidas where id = pid for update;
  if not found or m.status <> 'esperando' or coalesce(m.centavos, 0) <= 0 then return null; end if;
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
  update partidas set j2 = me, apelido2 = ap, status = 'jogando', iniciada_em = now(), sinal1 = now(), sinal2 = now()
   where id = pid returning * into m;
  return m;
end $$;

create or replace function public._cancelar(pid uuid) returns void language plpgsql security definer set search_path = public as $$
declare m partidas%rowtype;
begin
  select * into m from partidas where id = pid for update;
  if not found or m.status in ('fim', 'cancelada') then return; end if;
  if m.status in ('jogando', 'disputa') and m.centavos > 0 and m.j2 is not null then
    perform _mover('mesa', null, 'jogador', m.j1, m.centavos, 'devolucao', pid::text);
    perform _mover('mesa', null, 'jogador', m.j2, m.centavos, 'devolucao', pid::text);
  end if;
  update partidas set status = 'cancelada', terminada_em = now() where id = pid;
end $$;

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
  -- partida que o fiscal marcou: o prêmio fica segurado para revisão
  if m.suspeita is not null then
    insert into revisoes (jogador, partida, motivo, dados) values (ganhador, pid, 'fiscal', jsonb_build_object('quem_avisou', m.suspeita));
  end if;
  perform _ranquear(pid);
end $$;

create or replace function public.sentar(bar text, patente text default null, nova boolean default false) returns partidas
language plpgsql security definer set search_path = public as $$
declare me uuid := auth.uid(); cent int := valor_do_bar(bar); ap text; m partidas%rowtype; r record; minha int;
begin
  if me is null then raise exception 'sem login'; end if;
  if coalesce(cent, 0) <= 0 then raise exception 'mesa inválida'; end if;
  perform _limpar();
  m := minha_partida();
  if m.id is not null then return m; end if;
  select apelido into ap from perfis where id = me;
  perform _pode_dinheiro(me, cent);
  select coalesce((select moral from ranking where semana = _semana() and jogador = me), 1000) into minha;
  if not nova then
    for r in select p.id from partidas p
              left join ranking rk on rk.semana = _semana() and rk.jogador = p.j1
              where p.bar = sentar.bar and p.status = 'esperando' and p.j1 <> me
                and p.sinal1 > now() - interval '30 seconds'
              order by case when p.criada_em < now() - interval '60 seconds' then 0 else abs(coalesce(rk.moral, 1000) - minha) / 100 end, p.criada_em
              for update of p skip locked loop
      m := _comecar(r.id, me, ap, null);
      if m.id is not null then return m; end if;
    end loop;
  end if;
  insert into partidas (bar, centavos, j1, apelido1) values (bar, cent, me, ap) returning * into m;
  return m;
end $$;
revoke all on function public.sentar(text, text, boolean) from public, anon;
grant execute on function public.sentar(text, text, boolean) to authenticated;

create or replace function public.vitrine() returns jsonb
language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'bares', coalesce((
      select jsonb_object_agg(bar, jsonb_build_object('esperando', e, 'jogando', j))
        from (select bar,
                     count(*) filter (where status = 'esperando' and coalesce(sinal1, criada_em) > now() - interval '3 minutes') as e,
                     count(*) filter (where status = 'jogando' and iniciada_em > now() - interval '40 minutes') as j
                from partidas where status in ('esperando', 'jogando') group by bar) x), '{}'::jsonb),
    'hoje', (select count(*) from partidas where status = 'fim'
              and terminada_em >= (date_trunc('day', now() at time zone 'America/Sao_Paulo') at time zone 'America/Sao_Paulo')),
    'top', coalesce((
      select jsonb_agg(jsonb_build_object('apelido', apelido, 'moral', moral, 'v', v) order by pos)
        from (select p.apelido, r.moral, r.v, row_number() over (order by r.moral desc, r.v desc, r.atualizado asc) as pos
                from ranking r join perfis p on p.id = r.jogador where r.semana = _semana()) t
       where pos <= 5), '[]'::jsonb));
$$;
grant execute on function public.vitrine() to anon, authenticated;

create or replace function public.excluir_conta() returns jsonb
language plpgsql security definer set search_path = public, auth as $$
declare me uuid := auth.uid(); m partidas%rowtype; s bigint; novo text;
begin
  if me is null then raise exception 'sem login'; end if;
  perform pg_advisory_xact_lock(hashtextextended('carteira:' || me::text, 0));
  if exists (select 1 from partidas where (j1 = me or j2 = me) and status in ('jogando', 'disputa')) then
    raise exception 'Termine a partida em andamento antes de excluir a conta.';
  end if;
  for m in select * from partidas where (j1 = me or j2 = me) and status = 'esperando' loop perform _cancelar(m.id); end loop;
  s := _saldo(me);
  if s > 0 then raise exception 'Você ainda tem % na carteira. Saque o saldo antes de excluir a conta.', _reais(s); end if;
  if exists (select 1 from saques where jogador = me and status = 'pendente') then
    raise exception 'Você tem um saque em andamento. Espere ele terminar para excluir a conta.';
  end if;
  novo := 'excl-' || left(md5(me::text || clock_timestamp()::text), 8);
  update perfis set apelido = novo, atualizado_em = now() where id = me;
  perform _limites(me);
  update limites set autoexcluido_em = coalesce(autoexcluido_em, now()), alterado = now() where jogador = me;
  update auth.users set email = 'excluida+' || me::text || '@invalido.local', phone = null, raw_user_meta_data = '{}'::jsonb, encrypted_password = '' where id = me;
  begin execute 'update auth.users set banned_until = ''infinity'' where id = $1' using me; exception when others then null; end;
  begin execute 'delete from auth.sessions where user_id = $1' using me; exception when others then null; end;
  begin execute 'delete from auth.refresh_tokens where user_id = $1::text' using me; exception when others then null; end;
  begin execute 'delete from auth.identities where user_id = $1' using me; exception when others then null; end;
  insert into seg_eventos (jogador, tipo, dados) values (me, 'conta_excluida', '{}'::jsonb);
  return jsonb_build_object('ok', true);
end $$;
revoke all on function public.excluir_conta() from public, anon;
grant execute on function public.excluir_conta() to authenticated;

-- 2) apaga todas as outras funções (as do jogo antigo), menos as de extensões como pgcrypto
do $$
declare r record;
  fica text[] := array['_apelido_limpo','_apelido_proibido','_auth_mudou','_cancelar','_cfg','_comecar','_cpf_ok','_disponivel','_disputa',
    '_eh_admin','_lanc_fecha','_lanc_imutavel','_limites','_limpar','_mesma_origem','_mover','_pagar','_par_estourou','_pode_dinheiro',
    '_ranquear','_reais','_saldo','_semana','admin_bloquear','admin_conferencia','admin_credito_teste','admin_decidir_saque','admin_disputas',
    'admin_fechar_revisao','admin_replay','admin_resolver_disputa','admin_revisoes','admin_saques','admin_suspeitos','apelido_livre',
    'apelido_permitido','autoexcluir','creditar_pix','definir_limites','deposito_permitido','excluir_conta','levantar','meu_cadastro',
    'minha_carteira','minha_origem','minha_partida','novo_jogador','pausar','pedir_saque','registrar_tacada','resultado','salvar_cadastro',
    'sentar','sinal','sou_admin','suspeita','valor_do_bar','vitrine'];
begin
  for r in select p.oid::regprocedure as f from pg_proc p join pg_namespace n on n.oid = p.pronamespace
            where n.nspname = 'public' and p.prokind = 'f' and not (p.proname = any (fica))
              and not exists (select 1 from pg_depend d where d.objid = p.oid and d.deptype = 'e') loop
    execute 'drop function if exists ' || r.f || ' cascade';
  end loop;
end $$;

-- 3) tabelas do jogo antigo
drop table if exists public.amigos, public.compras, public.copas, public.patro_vistas, public.patrocinios,
  public.temporada_prog, public.acessos, public.itens, public.icones, public.missoes_prog, public.convites cascade;

-- 4) colunas do jogo antigo
alter table public.partidas drop column if exists ficha, drop column if exists premio, drop column if exists privada,
  drop column if exists codigo, drop column if exists patente1, drop column if exists patente2, drop column if exists rev_pedido,
  drop column if exists revanche, drop column if exists bolas1, drop column if exists bolas2;
alter table public.perfis drop column if exists dados, drop column if exists saldo, drop column if exists ctl,
  drop column if exists saldo_migrado, drop column if exists xp, drop column if exists xp_migrado, drop column if exists hist,
  drop column if exists hist_migrado, drop column if exists convite, drop column if exists convidado_por, drop column if exists convite_pago;
delete from public.config where chave not in ('dinheiro');

-- 5) leitura direta pelo navegador: cada um vê só o próprio perfil e as próprias partidas
drop policy if exists "atualizar o proprio perfil" on public.perfis;
drop policy if exists "criar o proprio perfil" on public.perfis;
drop policy if exists "ver mesas" on public.partidas;
drop policy if exists "ver minhas partidas" on public.partidas;
create policy "ver minhas partidas" on public.partidas for select to authenticated using (auth.uid() = j1 or auth.uid() = j2);
drop policy if exists "ver ranking" on public.ranking;
revoke all on public.ranking from anon, authenticated;
revoke insert, update, delete on public.partidas from anon, authenticated;
