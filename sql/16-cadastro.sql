-- Sinuca de Bar: passo 2 do cadastro (CPF, nascimento e celular).
-- Os dados ficam numa tabela que o navegador não consegue ler nem alterar direto:
-- só pelas funções abaixo, e cada pessoa só mexe no próprio cadastro.
-- Rode inteiro no SQL Editor. Pode rodar de novo sem problema.

create table if not exists public.cadastros (
  jogador uuid primary key references auth.users (id) on delete cascade,
  cpf text not null unique,
  nascimento date not null,
  celular text not null,
  criado_em timestamptz not null default now()
);
alter table public.cadastros enable row level security;
revoke all on public.cadastros from anon, authenticated;

-- confere os dígitos verificadores do CPF
create or replace function public._cpf_ok(c text) returns boolean
language plpgsql immutable as $$
declare d int[]; s int; r int; i int;
begin
  if c !~ '^\d{11}$' or c ~ '^(\d)\1{10}$' then return false; end if;
  d := array(select substr(c, g, 1)::int from generate_series(1, 11) g);
  s := 0; for i in 1..9 loop s := s + d[i] * (11 - i); end loop;
  r := (s * 10) % 11; if r = 10 then r := 0; end if;
  if r <> d[10] then return false; end if;
  s := 0; for i in 1..10 loop s := s + d[i] * (12 - i); end loop;
  r := (s * 10) % 11; if r = 10 then r := 0; end if;
  return r = d[11];
end $$;

create or replace function public.salvar_cadastro(cpf text, nascimento date, celular text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare me uuid := auth.uid(); c text := regexp_replace(coalesce(cpf, ''), '\D', '', 'g');
        cel text := regexp_replace(coalesce(celular, ''), '\D', '', 'g');
begin
  if me is null then raise exception 'sem login'; end if;
  if exists (select 1 from cadastros where jogador = me) then raise exception 'cadastro já feito'; end if;
  if not _cpf_ok(c) then raise exception 'CPF inválido'; end if;
  if nascimento is null or nascimento > (now() at time zone 'America/Sao_Paulo')::date - interval '18 years' then raise exception 'menor de 18'; end if;
  if nascimento < date '1900-01-01' then raise exception 'data de nascimento inválida'; end if;
  if cel !~ '^\d{2}9\d{8}$' then raise exception 'celular inválido'; end if;
  if exists (select 1 from cadastros x where x.cpf = c) then raise exception 'CPF já cadastrado'; end if;
  insert into cadastros (jogador, cpf, nascimento, celular) values (me, c, nascimento, cel);
  return jsonb_build_object('ok', true);
end $$;

-- o navegador só fica sabendo se o cadastro está completo, nunca o CPF inteiro
create or replace function public.meu_cadastro() returns jsonb
language sql stable security definer set search_path = public as $$
  select coalesce((select jsonb_build_object('feito', true, 'cpf', '***.' || substr(cpf, 4, 3) || '.***-**')
                     from cadastros where jogador = auth.uid()), jsonb_build_object('feito', false));
$$;

revoke all on function public._cpf_ok(text) from public, anon, authenticated;
revoke all on function public.salvar_cadastro(text, date, text) from public, anon;
revoke all on function public.meu_cadastro() from public, anon;
grant execute on function public.salvar_cadastro(text, date, text) to authenticated;
grant execute on function public.meu_cadastro() to authenticated;
