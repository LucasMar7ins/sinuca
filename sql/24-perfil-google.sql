-- Sinuca de Bar: perfil público do jogador e apelido para quem entra com Google.
-- Rode inteiro no SQL Editor, depois do 23. Pode rodar de novo sem problema.

-- 1) perfil público: qualquer pessoa vê apelido, desde quando joga, partidas, vitórias, nível e a semana.
--    Não mostra valores, saldo, CPF nem nada da carteira.
create or replace function public.perfil_publico(ap text) returns jsonb
language plpgsql security definer set search_path = public stable as $$
declare p perfis%rowtype; n int; vit int; nv int; np int; rk record;
begin
  select * into p from perfis where lower(apelido) = lower(btrim(coalesce(ap, ''))) and apelido not like 'excl-%' limit 1;
  if not found then return null; end if;
  select count(*), count(*) filter (where (vencedor = 0 and j1 = p.id) or (vencedor = 1 and j2 = p.id)) into n, vit
    from partidas where status = 'fim' and centavos > 0 and (j1 = p.id or j2 = p.id);
  select nivel, partidas into nv, np from niveis where jogador = p.id;
  select r.moral, r.j, r.v, r.pos into rk from (
    select k.jogador, k.moral, k.j, k.v, row_number() over (order by k.moral desc, k.v desc, k.atualizado asc) as pos
      from ranking k where k.semana = _semana()) r where r.jogador = p.id;
  return jsonb_build_object(
    'apelido', p.apelido,
    'desde', p.criado_em,
    'partidas', n, 'vitorias', vit,
    'nivel', coalesce(nv, 1000), 'nivel_partidas', coalesce(np, 0),
    'semana', case when rk.pos is null then null else jsonb_build_object('pos', rk.pos, 'moral', rk.moral, 'j', rk.j, 'v', rk.v) end,
    'ultimas', coalesce((select jsonb_agg(x order by x->>'quando' desc) from (
        select jsonb_build_object('r', case when (m.vencedor = 0 and m.j1 = p.id) or (m.vencedor = 1 and m.j2 = p.id) then 'v' else 'd' end,
               'adv', case when m.j1 = p.id then m.apelido2 else m.apelido1 end,
               'quando', m.terminada_em) as x
          from partidas m
         where m.status = 'fim' and m.centavos > 0 and (m.j1 = p.id or m.j2 = p.id)
         order by m.terminada_em desc limit 10) t), '[]'::jsonb));
end $$;
revoke all on function public.perfil_publico(text) from public;
grant execute on function public.perfil_publico(text) to anon, authenticated;

-- 2) quem entra com Google ganha um apelido provisório (Jogador1a2b); aqui ele escolhe o definitivo, uma vez
create or replace function public.precisa_apelido() returns boolean
language sql security definer set search_path = public stable as $$
  select coalesce((select apelido ~ '^Jogador[0-9a-f]{4}$' from perfis where id = auth.uid()), false);
$$;
revoke all on function public.precisa_apelido() from public, anon;
grant execute on function public.precisa_apelido() to authenticated;

create or replace function public.escolher_apelido(nome text) returns text
language plpgsql security definer set search_path = public as $$
declare me uuid := auth.uid(); a text := btrim(coalesce(nome, ''));
begin
  if me is null then raise exception 'entre na sua conta'; end if;
  if not exists (select 1 from perfis where id = me and apelido ~ '^Jogador[0-9a-f]{4}$') then
    raise exception 'seu apelido já foi escolhido';
  end if;
  if a !~ '^[[:alnum:] _.-]{3,16}$' then raise exception 'apelido inválido'; end if;
  if _apelido_proibido(a) then raise exception 'apelido não permitido'; end if;
  if a ~* '^jogador[0-9a-f]{4}$' or a ~* '^excl-' then raise exception 'apelido não permitido'; end if;
  if exists (select 1 from perfis where lower(apelido) = lower(a) and id <> me) then raise exception 'apelido já tem dono'; end if;
  update perfis set apelido = a, atualizado_em = now() where id = me;
  return a;
end $$;
revoke all on function public.escolher_apelido(text) from public, anon;
grant execute on function public.escolher_apelido(text) to authenticated;
