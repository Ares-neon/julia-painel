-- ============================================================
-- JULIA AVILA BEAUTY — instalacao do banco
-- Rode uma vez, num projeto Supabase novo. Pode rodar de novo sem medo:
-- tudo aqui e "se nao existir" ou "substitui".
-- ============================================================


-- ---------- 1. TABELAS ----------

create table if not exists clientes (
  id           uuid primary key default gen_random_uuid(),
  nome         text not null,
  telefone     text,
  origem       text check (origem in
                 ('instagram_ads','instagram','indicacao','google',
                  'whatsapp','passou_na_frente','outro')),
  ficha        text,                    -- alergia, gestante, uso de acido, etc.
  observacoes  text,
  nao_contatar boolean default false,   -- pediu pra nao receber mensagem (LGPD)
  criado_em    timestamptz default now()
);

create table if not exists servicos (
  id           uuid primary key default gen_random_uuid(),
  nome         text not null,
  duracao_min  int  not null default 60,
  preco        numeric(10,2) not null default 0,
  retorno_dias int,                     -- cilios ~21, sobrancelha ~30, limpeza ~45.
                                        -- e o que faz o painel avisar "ta na hora dela voltar"
  cor          text default '#C9A227',  -- cor do bloco na agenda
  ativo        boolean default true,
  ordem        int default 0
);

create table if not exists agendamentos (
  id             uuid primary key default gen_random_uuid(),
  cliente_id     uuid not null references clientes on delete restrict,
  servico_id     uuid references servicos on delete set null,
  -- ponytail: uma profissional so hoje (a Julia). A coluna existe porque studio
  -- vizinho tem 2 ou 3 cadeiras -- sem ela, o segundo cliente do SaaS nao entra.
  profissional_id uuid references auth.users default auth.uid(),

  inicio         timestamptz not null,
  fim            timestamptz not null,  -- preenchido sozinho pelo gatilho

  status         text not null default 'agendado'
                 check (status in ('agendado','confirmado','atendido','faltou','cancelado')),

  -- o atendimento E o lancamento de entrada. Nao existe "lancar receita"
  -- em outra tela: marcar como atendido ja e o dinheiro entrando.
  valor          numeric(10,2),         -- puxa do servico, da pra mudar (promo, pacote)
  forma_pagamento text check (forma_pagamento in
                     ('pix','dinheiro','debito','credito','transferencia','cortesia')),

  observacoes    text,
  criado_em      timestamptz default now(),
  confirmado_em  timestamptz
);

create table if not exists despesas (
  id        uuid primary key default gen_random_uuid(),
  descricao text not null,
  categoria text not null default 'outro'
            check (categoria in ('produto','material','aluguel','anuncio',
                                 'equipamento','curso','imposto','outro')),
  valor     numeric(10,2) not null,
  data      date not null default current_date,
  criado_em timestamptz default now()
);

-- O Supabase guarda os usuarios numa area protegida que o navegador nao le.
create table if not exists perfis (
  id       uuid primary key references auth.users on delete cascade,
  nome     text not null,
  telefone text,
  ativo    boolean default true
);

create table if not exists push_subs (
  endpoint  text primary key,
  user_id   uuid not null references auth.users on delete cascade,
  p256dh    text not null,
  auth      text not null,
  criado_em timestamptz default now()
);

create index if not exists agenda_do_dia   on agendamentos (inicio);
create index if not exists agenda_cliente  on agendamentos (cliente_id, inicio desc);


-- ---------- 2. GATILHOS ----------

-- Preco e horario de fim vem do servico. Quem marca digita a hora de inicio
-- e mais nada -- e o valor continua editavel depois.
create or replace function completar_agendamento() returns trigger
language plpgsql as $$
declare s servicos%rowtype;
begin
  select * into s from servicos where id = new.servico_id;
  if found then
    if new.fim is null then
      new.fim := new.inicio + make_interval(mins => s.duracao_min);
    end if;
    if new.valor is null then
      new.valor := s.preco;
    end if;
  end if;
  if new.fim is null then
    new.fim := new.inicio + interval '60 minutes';
  end if;

  if new.status = 'confirmado' and coalesce(old.status, '') <> 'confirmado' then
    new.confirmado_em := now();
  end if;
  return new;
end $$;

drop trigger if exists agendamento_completo on agendamentos;
create trigger agendamento_completo before insert or update on agendamentos
for each row execute function completar_agendamento();


-- Duas clientes no mesmo horario e o erro que estraga o dia dela de verdade.
-- Barrado no banco, entao nenhuma tela consegue criar isso por engano.
create extension if not exists btree_gist;

alter table agendamentos drop constraint if exists sem_sobreposicao;
alter table agendamentos add constraint sem_sobreposicao
  exclude using gist (
    profissional_id with =,
    tstzrange(inicio, fim) with &&
  ) where (status not in ('cancelado','faltou'));


create or replace function criar_perfil() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  insert into perfis (id, nome) values (new.id, split_part(new.email, '@', 1))
  on conflict (id) do nothing;
  return new;
end $$;

drop trigger if exists novo_usuario_vira_perfil on auth.users;
create trigger novo_usuario_vira_perfil after insert on auth.users
for each row execute function criar_perfil();


-- ---------- 3. DINHEIRO ----------

-- Faturamento, despesa e lucro por mes, num lugar so.
-- Cortesia nao conta como receita; falta e cancelamento tambem nao.
create or replace view caixa_mensal as
  select mes, sum(receita) as receita, sum(despesa) as despesa,
         sum(receita) - sum(despesa) as lucro
  from (
    select date_trunc('month', inicio at time zone 'America/Sao_Paulo')::date as mes,
           coalesce(sum(valor), 0) as receita, 0::numeric as despesa
      from agendamentos
     where status = 'atendido'
       and coalesce(forma_pagamento, '') <> 'cortesia'
     group by 1
    union all
    select date_trunc('month', data)::date, 0, coalesce(sum(valor), 0)
      from despesas group by 1
  ) t
  group by mes;


-- Quanto cada anuncio devolveu. Ela gasta em trafego pago e hoje nao sabe
-- o que voltou -- este numero e o que decide manter ou cortar a verba.
create or replace view retorno_por_origem as
  select coalesce(c.origem, 'nao_informado') as origem,
         count(distinct c.id)                as clientes,
         count(a.id) filter (where a.status = 'atendido') as atendimentos,
         coalesce(sum(a.valor) filter (where a.status = 'atendido'), 0) as receita
    from clientes c
    left join agendamentos a on a.cliente_id = c.id
   group by 1
   order by receita desc;


-- ---------- 4. QUEM TA NA HORA DE VOLTAR ----------
-- Cilios cai, sobrancelha cresce, limpeza vence. A cliente nao lembra,
-- e nenhuma agenda avisa. Este e o cruzamento que traz dinheiro de volta
-- sem gastar um centavo de anuncio.
create or replace view clientes_para_retorno as
  select c.id as cliente_id, c.nome, c.telefone,
         s.nome as ultimo_servico,
         ultima.inicio::date as ultima_vez,
         (current_date - ultima.inicio::date) as dias_atras,
         s.retorno_dias
    from clientes c
    join lateral (
      select a.* from agendamentos a
       where a.cliente_id = c.id and a.status = 'atendido'
       order by a.inicio desc limit 1
    ) ultima on true
    join servicos s on s.id = ultima.servico_id
   where c.nao_contatar = false
     and s.retorno_dias is not null
     and current_date - ultima.inicio::date >= s.retorno_dias
     -- e nao tem nada marcado daqui pra frente
     and not exists (
       select 1 from agendamentos f
        where f.cliente_id = c.id
          and f.inicio > now()
          and f.status not in ('cancelado','faltou')
     )
   order by dias_atras desc;


-- ---------- 5. REGRAS DE ACESSO ----------
-- Studio pequeno: quem tem login e a equipe, e a equipe ve tudo.
-- Quem nao tem login nao ve absolutamente nada -- inclusive a ficha da cliente.

alter table clientes     enable row level security;
alter table servicos     enable row level security;
alter table agendamentos enable row level security;
alter table despesas     enable row level security;
alter table perfis       enable row level security;
alter table push_subs    enable row level security;

drop policy if exists "equipe" on clientes;
create policy "equipe" on clientes     for all to authenticated using (true) with check (true);

drop policy if exists "equipe" on servicos;
create policy "equipe" on servicos     for all to authenticated using (true) with check (true);

drop policy if exists "equipe" on agendamentos;
create policy "equipe" on agendamentos for all to authenticated using (true) with check (true);

drop policy if exists "equipe" on despesas;
create policy "equipe" on despesas     for all to authenticated using (true) with check (true);

drop policy if exists "equipe ve perfis" on perfis;
create policy "equipe ve perfis" on perfis for select to authenticated using (true);

-- Views rodam com a permissao de quem as criou e PULAM a trava das tabelas.
-- Sem isto, qualquer um com a chave publica (que fica no HTML) lia nome e
-- telefone de cliente e o caixa do mes. Achado em producao em 2026-09-16.
alter view clientes_para_retorno set (security_invoker = true);
alter view caixa_mensal          set (security_invoker = true);
alter view retorno_por_origem    set (security_invoker = true);
revoke all on clientes_para_retorno from anon;
revoke all on caixa_mensal          from anon;
revoke all on retorno_por_origem    from anon;

drop policy if exists "cada um cuida da sua inscricao" on push_subs;
create policy "cada um cuida da sua inscricao" on push_subs
  for all to authenticated using (user_id = auth.uid()) with check (user_id = auth.uid());


-- ---------- 6. OS SERVICOS DELA ----------
-- Preco e duracao chutados: troque na tela de Servicos depois.
insert into servicos (nome, duracao_min, preco, retorno_dias, cor, ordem)
select * from (values
  ('Limpeza de pele',       90, 150.00, 45, '#7FB3A6', 1),
  ('Extensao de cilios',   120, 180.00, 21, '#C9A227', 2),
  ('Manutencao de cilios',  60,  90.00, 21, '#D9BC63', 3),
  ('Design de sobrancelha', 45,  60.00, 30, '#B08968', 4),
  ('Microagulhamento',      75, 250.00, 30, '#9C6B8E', 5)
) as v(nome, duracao_min, preco, retorno_dias, cor, ordem)
where not exists (select 1 from servicos);


-- ---------- 7. LINK DE CONFIRMACAO PARA A CLIENTE ----------
-- A Julia manda um link no WhatsApp, a cliente toca em "confirmo" e a agenda
-- dela muda sozinha. A cliente NAO tem login.
--
-- Como isso e feito sem abrir o banco para estranho:
--   * cada agendamento ganha um token sorteado, impossivel de adivinhar;
--   * a tabela continua fechada para quem nao tem login (RLS intacta);
--   * quem nao tem login so alcanca as duas funcoes abaixo, e elas devolvem
--     apenas primeiro nome, servico e horario -- nunca telefone, valor ou ficha.

alter table agendamentos add column if not exists token uuid not null default gen_random_uuid();
create unique index if not exists agendamento_token on agendamentos (token);

create or replace function ver_convite(p_token uuid) returns json
language sql security definer set search_path = public stable as $$
  select json_build_object(
    'nome',    split_part(c.nome, ' ', 1),
    'servico', coalesce(s.nome, 'atendimento'),
    'inicio',  a.inicio,
    'status',  a.status
  )
  from agendamentos a
  join clientes c on c.id = a.cliente_id
  left join servicos s on s.id = a.servico_id
  where a.token = p_token
    and a.inicio > now() - interval '1 day';
$$;

create or replace function confirmar_presenca(p_token uuid, p_vou boolean)
returns json language plpgsql security definer set search_path = public as $$
declare linha agendamentos%rowtype;
begin
  select * into linha from agendamentos
   where token = p_token and inicio > now() - interval '1 day';
  if not found then
    return json_build_object('ok', false, 'motivo', 'nao_encontrado');
  end if;
  -- a cliente so mexe em horario ainda em aberto: nao desfaz o que a Julia ja fechou
  if linha.status not in ('agendado','confirmado') then
    return json_build_object('ok', false, 'motivo', 'ja_fechado');
  end if;

  update agendamentos
     set status = case when p_vou then 'confirmado' else 'cancelado' end
   where id = linha.id;

  return json_build_object('ok', true, 'confirmado', p_vou);
end $$;

revoke all on function ver_convite(uuid)                from public;
revoke all on function confirmar_presenca(uuid,boolean) from public;
grant execute on function ver_convite(uuid)                to anon, authenticated;
grant execute on function confirmar_presenca(uuid,boolean) to anon, authenticated;


-- ---------- 8. AGENDA AO VIVO ----------
-- Sem isto a confirmacao da cliente so apareceria quando a Julia recarregasse
-- a tela. Com isto, o bloco muda de cor na frente dela.
do $$ begin
  alter publication supabase_realtime add table agendamentos;
exception when duplicate_object then null;
end $$;


-- ============================================================
-- DEPOIS DE RODAR, FALTA SO:
--   1. Authentication -> Add user, marcando "Auto Confirm User"
--   2. Table Editor -> perfis: trocar o nome
-- ============================================================

-- ============================================================
-- DEPOIS DESTE ARQUIVO, RODE TAMBEM: manutencao.modelo.sql
-- (trocando __SEGREDO__ pelo conteudo de segredo-push.txt). Ele cria o aviso de
-- manutencao, a marcacao "avisa manutencao" dos servicos e a versao certa da
-- consulta "quem precisa voltar".
-- ============================================================
