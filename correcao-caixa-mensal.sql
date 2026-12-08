-- ============================================================
-- CORRECAO DA REVISAO — grafico mensal no horario de Brasilia (2026-09-16)
-- Nao apaga nem altera dado. So troca como a consulta agrupa os meses.
-- ============================================================
-- O banco vive em UTC. Um atendimento no dia 31 as 22h de Santos ja e dia 1 em
-- UTC, e caia no mes seguinte no grafico -- enquanto os cartoes do painel, que
-- contam no horario do celular, punham no mes certo. Os dois numeros divergiam.
create or replace view caixa_mensal with (security_invoker = true) as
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

revoke all on caixa_mensal from anon;
