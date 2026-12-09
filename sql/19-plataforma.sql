-- Sinuca de Bar: ajustes da plataforma só a dinheiro.
-- 1) o navegador não grava mais nada direto no perfil (o jogo antigo salvava progresso ali)
-- 2) excluir conta com dinheiro: não apaga o histórico financeiro (a lei manda guardar), só desliga e anonimiza a conta
-- Rode inteiro no SQL Editor. Pode rodar de novo sem problema.

revoke insert, update, delete on public.perfis from anon, authenticated;

-- dinheiro escrito do jeito brasileiro: R$ 1.234,56
create or replace function public._reais(c bigint) returns text language sql immutable set search_path = public as $$
  select 'R$ ' || replace(replace(replace(to_char(c / 100.0, 'FM999G999G990D00'), ',', '#'), '.', ','), '#', '.');
$$;

-- mensagem de limite de saque com o valor no formato brasileiro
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

drop function if exists public.excluir_conta();
create or replace function public.excluir_conta() returns jsonb
language plpgsql security definer set search_path = public, auth as $$
declare me uuid := auth.uid(); m partidas%rowtype; s bigint; novo text;
begin
  if me is null then raise exception 'sem login'; end if;
  perform pg_advisory_xact_lock(hashtextextended('carteira:' || me::text, 0));
  if exists (select 1 from partidas where (j1 = me or j2 = me) and status = 'jogando') then
    raise exception 'Termine a partida em andamento antes de excluir a conta.';
  end if;
  for m in select * from partidas where (j1 = me or j2 = me) and status = 'esperando' loop
    perform _cancelar(m.id);
  end loop;
  s := _saldo(me);
  if s > 0 then
    raise exception 'Você ainda tem % na carteira. Saque o saldo antes de excluir a conta.', _reais(s);
  end if;
  if exists (select 1 from saques where jogador = me and status = 'pendente') then
    raise exception 'Você tem um saque em andamento. Espere ele terminar para excluir a conta.';
  end if;
  -- apelido some do salão; CPF e movimentações ficam guardados pelo prazo legal, sem uso para mais nada
  novo := 'excl-' || left(md5(me::text || clock_timestamp()::text), 8);
  update perfis set apelido = novo, dados = '{}'::jsonb, atualizado_em = now() where id = me;
  perform _limites(me);
  update limites set autoexcluido_em = coalesce(autoexcluido_em, now()), alterado = now() where jogador = me;
  update auth.users set email = 'excluida+' || me::text || '@invalido.local', phone = null, raw_user_meta_data = '{}'::jsonb,
         encrypted_password = '' where id = me;
  begin execute 'update auth.users set banned_until = ''infinity'' where id = $1' using me; exception when others then null; end;
  begin execute 'delete from auth.sessions where user_id = $1' using me; exception when others then null; end;
  begin execute 'delete from auth.refresh_tokens where user_id = $1::text' using me; exception when others then null; end;
  begin execute 'delete from auth.identities where user_id = $1' using me; exception when others then null; end;
  insert into seg_eventos (jogador, tipo, dados) values (me, 'conta_excluida', '{}'::jsonb);
  return jsonb_build_object('ok', true);
end $$;
revoke all on function public.excluir_conta() from public, anon;
grant execute on function public.excluir_conta() to authenticated;
