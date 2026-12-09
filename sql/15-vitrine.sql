-- Sinuca de Bar: vitrine da página inicial (quem ainda não tem conta vê as mesas ao vivo).
-- Mostra só números e o top 5 da semana (apelido e moral, que já são públicos no jogo).
-- Nada de e-mail, id ou saldo. Rode inteiro no SQL Editor. Pode rodar de novo sem problema.

create or replace function public.vitrine() returns jsonb
language sql stable security definer set search_path = public as $$
  select jsonb_build_object(
    'bares', coalesce((
      select jsonb_object_agg(bar, jsonb_build_object('esperando', e, 'jogando', j))
        from (select bar,
                     count(*) filter (where status = 'esperando' and not coalesce(privada, false)
                                        and coalesce(sinal1, criada_em) > now() - interval '3 minutes') as e,
                     count(*) filter (where status = 'jogando' and iniciada_em > now() - interval '40 minutes') as j
                from partidas
               where status in ('esperando', 'jogando')
               group by bar) x), '{}'::jsonb),
    'hoje', (select count(*) from partidas
              where status = 'fim'
                and terminada_em >= (date_trunc('day', now() at time zone 'America/Sao_Paulo') at time zone 'America/Sao_Paulo')),
    'top', coalesce((
      select jsonb_agg(jsonb_build_object('apelido', apelido, 'moral', moral, 'v', v) order by pos)
        from (select p.apelido, r.moral, r.v,
                     row_number() over (order by r.moral desc, r.v desc, r.atualizado asc) as pos
                from ranking r join perfis p on p.id = r.jogador
               where r.semana = _semana()) t
       where pos <= 5), '[]'::jsonb)
  );
$$;
revoke all on function public.vitrine() from public;
grant execute on function public.vitrine() to anon, authenticated;
