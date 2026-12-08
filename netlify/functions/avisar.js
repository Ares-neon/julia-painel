// Dispara a notificação no celular da Julia.
//
// Quem chama isto é o agendamento diário dentro do Postgres, que já manda o aviso
// pronto e as inscrições de push no corpo. De propósito: assim esta função não
// precisa de nenhuma credencial do banco, e não existe chave do Supabase fora do
// Supabase. Mesmo desenho do painel da JR.
const webpush = require("web-push");

exports.handler = async (event) => {
  if (event.httpMethod !== "POST") {
    return { statusCode: 405, body: "use POST" };
  }
  // Sem isto, qualquer um que descobrisse a URL mandaria notificação pro celular
  // dela. O "!segredo" importa: sem a variável configurada, undefined === undefined
  // deixaria a porta aberta.
  const segredo = process.env.PUSH_SEGREDO;
  if (!segredo || event.headers["x-segredo"] !== segredo) {
    return { statusCode: 401, body: "nao autorizado" };
  }

  let corpo;
  try { corpo = JSON.parse(event.body || "{}"); }
  catch (e) { return { statusCode: 400, body: "json invalido" }; }

  const aviso = corpo.aviso;
  const subs = Array.isArray(corpo.subs) ? corpo.subs : [];
  if (!aviso || !aviso.titulo) return { statusCode: 400, body: "sem aviso" };
  // Nenhum aparelho não é erro: ela só ainda não tocou em "Ativar avisos".
  if (!subs.length) return { statusCode: 200, body: "nenhum aparelho inscrito" };

  webpush.setVapidDetails(
    "mailto:" + (process.env.VAPID_EMAIL || "contato@juliaavila.com.br"),
    process.env.VAPID_PUBLIC,
    process.env.VAPID_PRIVATE
  );

  const resultados = await Promise.all(subs.map(async (s) => {
    try {
      await webpush.sendNotification(
        { endpoint: s.endpoint, keys: { p256dh: s.p256dh, auth: s.auth } },
        JSON.stringify(aviso)
      );
      return { ok: true };
    } catch (e) {
      // 404/410 = aparelho desinstalou o app. A inscrição morta fica no banco
      // (esta função não tem acesso a ele) e é regravada quando ela reabre o app.
      return { ok: false, status: e.statusCode || 0 };
    }
  }));

  const enviadas = resultados.filter(r => r.ok).length;
  return {
    // 502 quando nenhum aparelho recebeu, para o banco não achar que deu certo.
    statusCode: enviadas ? 200 : 502,
    body: JSON.stringify({ enviadas, falhas: resultados.length - enviadas })
  };
};
