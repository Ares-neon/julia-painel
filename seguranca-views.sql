-- ============================================================
-- CORRECAO DE SEGURANCA — views liam os dados sem login
-- Nao apaga nem altera nenhum dado. So muda QUEM pode ler as 3 views.
-- ============================================================

-- Por padrao, view roda com a permissao de quem a criou e ignora a trava das
-- tabelas. "security_invoker" faz a view obedecer a trava de quem esta lendo:
-- sem login -> nada; a Julia logada -> tudo, como antes.
alter view clientes_para_retorno set (security_invoker = true);
alter view caixa_mensal          set (security_invoker = true);
alter view retorno_por_origem    set (security_invoker = true);

-- Segunda tranca: quem nao tem login nem tem permissao de consultar as views.
revoke all on clientes_para_retorno from anon;
revoke all on caixa_mensal          from anon;
revoke all on retorno_por_origem    from anon;
