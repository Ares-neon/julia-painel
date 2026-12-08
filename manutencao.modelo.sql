-- ============================================================
-- LEMBRETE DE MANUTENCAO — versao 3 (2026-09-22)
-- Nao apaga dado nenhum. Pode rodar de novo sem medo.
--
-- A versao 1 adivinhava "cilios" pelo nome do servico. Com os nomes reais da
-- Julia (Classico, 3d, Gringo, Rimel, Manutencao 5d...) nunca ia avisar. Agora
-- cada servico tem uma marcacao explicita, que ela controla na tela Servicos.
-- ============================================================


-- ---------- 1. A MARCACAO ----------
alter table servicos add column if not exists avisa_manutencao boolean not null default false;

-- Primeira marcacao: os servicos que ELA mesma ja tinha posto com volta em 15
-- dias sao os de cilios. Fora o pacote de revitalizacao + limpeza de pele, que
-- tambem tem 15 mas nao e cilios. So roda se nada estiver marcado ainda, para
-- nunca desfazer o que ela ajustar depois.
update servicos
   set avisa_manutencao = true
 where retorno_dias = 15
   and translate(lower(nome), 'áàâãéêíóôõúç', 'aaaaeeiooouc') not like '%revitaliza%'
   and not exists (select 1 from servicos where avisa_manutencao);


-- ---------- 1b. QUANDO ELA AVISOU A CLIENTE ----------
-- Ela reclamou que toca em "mandar mensagem" e o nome continua igual na lista.
-- Com isto o painel mostra "avisada hoje / ha X dias" e joga quem ja foi avisada
-- para o fim -- sem sumir, porque a cliente ainda nao remarcou.
alter table clientes add column if not exists avisado_em timestamptz;


-- ---------- 2. QUEM PRECISA VOLTAR ----------
-- * Todos os servicos marcados sao UM ciclo so: a cliente que fez 3d e depois
--   manutencao de 5d renovou o cilios. Mudar de estilo nao zera nada.
-- * Servico sem marcacao conta sozinho, como antes.
-- * So esconde a cliente se ha um horario do MESMO ciclo DEPOIS do ultimo atendido --
--   marcado, confirmado ou ja feito, futuro ou passado. Antes so contava horario
--   FUTURO, entao a cliente que veio e cujo atendimento a Julia esqueceu de fechar
--   ficava presa na lista para sempre (eram 8 de 14 em 22/09). Se ela faltou de
--   verdade, o horario vira "faltou" e a cliente volta para a lista.
-- * Conta os dias no horario de Brasilia: o banco vive em UTC, e um atendimento
--   das 22h caia no dia seguinte e errava a conta por um.
-- * A coluna nova (avisa_manutencao) vai no FIM: view so aceita coluna nova la.
create or replace view clientes_para_retorno with (security_invoker = true) as
with atendidos as (
  select a.cliente_id,
         case when s.avisa_manutencao then 'manutencao' else s.id::text end as ciclo,
         s.nome, s.retorno_dias, s.avisa_manutencao,
         (a.inicio at time zone 'America/Sao_Paulo')::date as dia,
         a.inicio
    from agendamentos a
    join servicos s on s.id = a.servico_id
   where a.status = 'atendido'
),
ultimo_por_ciclo as (
  select distinct on (cliente_id, ciclo) *
    from atendidos
   order by cliente_id, ciclo, inicio desc
)
select c.id                                                      as cliente_id,
       c.nome,
       c.telefone,
       u.nome                                                    as ultimo_servico,
       u.dia                                                     as ultima_vez,
       ((now() at time zone 'America/Sao_Paulo')::date - u.dia)  as dias_atras,
       u.retorno_dias,
       u.avisa_manutencao,
       c.avisado_em
  from ultimo_por_ciclo u
  join clientes c on c.id = u.cliente_id
 where c.nao_contatar = false
   and u.retorno_dias is not null
   and (now() at time zone 'America/Sao_Paulo')::date - u.dia >= u.retorno_dias
   and not exists (
         select 1
           from agendamentos f
           join servicos fs on fs.id = f.servico_id
          where f.cliente_id = c.id
            and f.inicio > u.inicio
            and f.status not in ('cancelado','faltou')
            and (case when fs.avisa_manutencao then 'manutencao' else fs.id::text end) = u.ciclo)
 order by c.avisado_em asc nulls first, dias_atras desc;

revoke all on clientes_para_retorno from anon;


-- ---------- 3. O AVISO DIARIO NO CELULAR DELA ----------
create extension if not exists pg_net;
create extension if not exists pg_cron;

-- SECURITY DEFINER: roda com permissao do dono, senao a trava de acesso nao
-- deixaria o agendamento enxergar as clientes nem as inscricoes do celular.
create or replace function avisar_manutencao() returns void
language plpgsql security definer set search_path = public as $$
declare
  qtd       int;
  nomes     text;
  primeira  record;
  aparelhos jsonb;
begin
  -- So servicos marcados com "avisa manutencao". Os outros continuam na lista
  -- "Hora de voltar" do painel, so nao tocam o celular.
  -- ponytail: avisa uma vez, no dia exato em que o prazo vence. Se o agendamento
  -- falhar naquele dia, o aviso daquela cliente se perde -- mas ela continua na
  -- lista "Hora de voltar" do painel, que e onde a Julia age de qualquer jeito.
  select count(*), string_agg(split_part(nome, ' ', 1), ', ' order by nome)
    into qtd, nomes
    from clientes_para_retorno
   where dias_atras = retorno_dias and avisa_manutencao
     -- avisada nos ultimos 7 dias nao vira notificacao de novo
     and (avisado_em is null or avisado_em < now() - interval '7 days');
  if qtd = 0 then return; end if;

  select split_part(nome, ' ', 1) as nome, ultimo_servico as servico, dias_atras
    into primeira
    from clientes_para_retorno
   where dias_atras = retorno_dias and avisa_manutencao
     and (avisado_em is null or avisado_em < now() - interval '7 days')
   order by nome limit 1;

  select coalesce(jsonb_agg(jsonb_build_object(
           'endpoint', endpoint, 'p256dh', p256dh, 'auth', auth)), '[]'::jsonb)
    into aparelhos
    from push_subs;
  if aparelhos = '[]'::jsonb then return; end if;

  perform net.http_post(
    url     := 'https://julia-avila-beauty.netlify.app/.netlify/functions/avisar',
    headers := jsonb_build_object('Content-Type', 'application/json',
                                  'x-segredo', '__SEGREDO__'),
    body    := jsonb_build_object(
      'aviso', jsonb_build_object(
        -- Texto sem o nome do servico no meio da frase: com "Classico" ou "3d"
        -- a gramatica quebra ("15 dias da classico").
        'titulo', case when qtd = 1
                    then primeira.nome || ' precisa marcar a manutenção'
                    else qtd || ' clientes precisam marcar a manutenção' end,
        'corpo',  case when qtd = 1
                    then primeira.dias_atras || ' dias desde o último atendimento (' || primeira.servico
                         || '). Toque para mandar o recadinho no WhatsApp.'
                    else nomes || '. Toque para mandar o recadinho no WhatsApp.' end,
        'tag',    'manutencao-' || (now() at time zone 'America/Sao_Paulo')::date,
        'url',    '/?retorno'),
      'subs', aparelhos)
  );
end $$;

-- Sem isto, qualquer um poderia chamar a funcao pela internet e encher o
-- celular da Julia de notificacao. So o agendamento (dono do banco) chama.
revoke all on function avisar_manutencao() from public, anon, authenticated;

-- Todo dia, 9h de Brasilia (12h UTC).
select cron.unschedule('avisar-manutencao')
 where exists (select 1 from cron.job where jobname = 'avisar-manutencao');
select cron.schedule('avisar-manutencao', '0 12 * * *', 'select avisar_manutencao()');

-- A adivinhacao pelo nome da versao 1 nao e mais usada por nada.
drop function if exists familia_servico(text);
